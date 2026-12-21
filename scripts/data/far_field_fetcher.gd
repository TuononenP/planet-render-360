class_name FarFieldFetcher
extends Node

## Far-field data for the DEM rings past the detailed extent (T3.7,
## contract docs/world-model-contract.md §2.2 dem_rings / §2.3
## far_drapes): Terrarium DEM windows and Esri World Imagery windows
## sized by REACH in metres around the viewpoint, not by a fixed tile
## span, so coverage is guaranteed at every latitude.
## - DEM rings: ~12.5 m/px (z13 at mid latitudes) to 4 km, ~25 m/px
##   (z12) to 9.5 km, ~100 m/px (z10) to 33 km. Decoded into
##   Mercator-pixel height windows (valley walls 1-4 km need z13: at
##   z12 the river imagery smeared up the Harder cliff at Interlaken).
## - Drapes: ~12 m/px (z13) to 9.5 km, ~50 m/px (z11) to 33 km,
##   ~200 m/px (z9) to 60 km, stitched into mipmapped textures.
## Zoom per layer = the finest zoom whose pixel is no smaller than the
## target metres-per-pixel at the viewpoint latitude, which keeps tile
## counts bounded (~3-7 per axis) from the equator to the Arctic.
## Same sources, cache keys (CacheStore.dem_path / sat_path, shared
## with DemFetcher / SatelliteFetcher tiles) and register rows as the
## near fetchers. Per layer, all-or-nothing: an incomplete window drops
## that layer (never mixed zooms), and builders fall back to the next
## coarser ring, then the z8 far grid / colour ramp.

signal finished(dem_rings: Array, drapes: Array)

const DEM_LAYERS: Array = [
	{"target_mpp": 12.5, "reach_m": 4000.0},
	{"target_mpp": 25.0, "reach_m": 9500.0},
	{"target_mpp": 100.0, "reach_m": 33000.0},
]
const DRAPE_LAYERS: Array = [
	{"target_mpp": 12.0, "reach_m": 9500.0},
	{"target_mpp": 50.0, "reach_m": 33000.0},
	{"target_mpp": 200.0, "reach_m": 60000.0},
]
const TILE_PX := 256
const POOL_SIZE := 12
const TILE_TIMEOUT := 15.0
const USER_AGENT := Brand.USER_AGENT
## Extra pixels around each window so bilinear + edge fades never
## read outside it at the exact reach.
const MARGIN_PX := 4

## Seconds the water mask may take before the far field lands without it.
const WATER_TIMEOUT_S := 15.0

## Bounded in-memory LRU caches for assembled far-field layers across
## consecutive streamed stretches (outer windows span 20–120 km so 1 km steps
## hit the exact same tile rectangles repeatedly).
const DRAPE_CACHE_MAX := 8
const DEM_CACHE_MAX := 6
const WATER_CACHE_MAX := 4
static var _cache_mutex := Mutex.new()
static var _drape_cache: Dictionary = {}
static var _drape_order: Array[String] = []
static var _dem_cache: Dictionary = {}
static var _dem_order: Array[String] = []
static var _water_cache: Dictionary = {}
static var _water_order: Array[String] = []

static func clear_static_caches() -> void:
	_cache_mutex.lock()
	_drape_cache.clear()
	_drape_order.clear()
	_dem_cache.clear()
	_dem_order.clear()
	_water_cache.clear()
	_water_order.clear()
	_cache_mutex.unlock()

static func _lru_get(cache: Dictionary, order: Array[String], key: String) -> Dictionary:
	_cache_mutex.lock()
	var val: Dictionary = {}
	if cache.has(key):
		val = cache[key]
		order.erase(key)
		order.append(key)
	_cache_mutex.unlock()
	return val

static func _lru_put(cache: Dictionary, order: Array[String], key: String, val: Dictionary, cap: int) -> void:
	if key.is_empty() or val.is_empty():
		return
	_cache_mutex.lock()
	cache[key] = val
	order.erase(key)
	order.append(key)
	while order.size() > cap:
		var evict := str(order.pop_front())
		cache.erase(evict)
	_cache_mutex.unlock()

static func _dem_key(zoom: int, rect: Rect2i) -> String:
	return "%d:%d:%d:%d:%d" % [zoom, rect.position.x, rect.position.y, rect.size.x, rect.size.y]

static func _tiles_key(zoom: int, tiles: Array[Vector2i], provider: String = "") -> String:
	if tiles.is_empty():
		return ""
	var first := tiles[0]
	var last := tiles[tiles.size() - 1]
	var base := "%d:%d:%d:%d:%d" % [zoom, first.x, first.y, last.x, last.y]
	return "%s:%s" % [provider, base] if provider != "" else base

## False for a fetch-only run (the streamer warming caches): the drapes'
## GPU textures, made on the main thread, would only be thrown away.
var textures := true
## Test hook: serve the on-device cache only (cache miss = layer absent).
var offline_mode := false
## FarWaterMask of the last fetch; {} when its tiles were not all there.
var water_mask: Dictionary = {}
## {fetch_ms, assemble_ms, tiles, cached, failed} of the last fetch.
var timings: Dictionary = {}

var _pool: Array[HTTPRequest] = []
var _queue: Array = []  # [{layer, kind, zoom, tile}]
var _layers: Array = []  # [{kind, zoom, rect, tiles, images, reach_m}]
var _remaining := 0
var _busy := false
var _with_drapes := true
var _lat := 0.0
var _lon := 0.0
var _t0 := 0
var _cached := 0
var _failed := 0
var _water: VectorTileFetcher
var _water_gen := 0
var _water_zoom := 0
var _water_tiles: Array[Vector2i] = []
var _water_bodies: Dictionary = {}
var _water_left := 0
var _water_cached: Dictionary = {}
var _water_cache_key := ""
## Bumped per fetch: an assembly still running for an older fetch lands
## nothing.
var _fetch_gen := 0
## True while cached tiles that failed to decode are fetched again (once).
var _repairing := false

func _ready() -> void:
	for i in POOL_SIZE:
		var http := HTTPRequest.new()
		http.timeout = TILE_TIMEOUT
		add_child(http)
		_pool.append(http)
	_water = VectorTileFetcher.new(VectorTileFetcher.Kind.VECTOR)
	add_child(_water)
	_water.tile_ready.connect(_on_water_tile)
	_water.tile_failed.connect(func(z: int, x: int, y: int) -> void:
		_on_water_tile(z, x, y, PackedByteArray(), false))

func is_busy() -> bool:
	return _busy

## Finest zoom whose pixel is >= target_mpp at this latitude.
static func zoom_for(lat: float, target_mpp: float, max_zoom: int) -> int:
	var eq := DemFetcher.M_PX_Z0 * cos(deg_to_rad(lat))
	var z := int(floor(log(eq / maxf(target_mpp, 0.01)) / log(2.0)))
	return clampi(z, 1, max_zoom)

## Global-pixel window (at zoom) covering +-reach_m around (lat, lon),
## computed from the true corner coordinates (exact Mercator).
static func window_px(lat: float, lon: float, zoom: int, reach_m: float) -> Rect2i:
	var nw := WorldScale.latlon_from_xz(-reach_m, -reach_m, lat, lon)
	var se := WorldScale.latlon_from_xz(reach_m, reach_m, lat, lon)
	var a := TileFetcher.global_pixel(nw.x, nw.y, zoom)
	var b := TileFetcher.global_pixel(se.x, se.y, zoom)
	var limit := (1 << zoom) * TILE_PX
	var x0 := clampi(int(floor(a.x)) - MARGIN_PX, 0, limit - 1)
	var y0 := clampi(int(floor(a.y)) - MARGIN_PX, 0, limit - 1)
	var x1 := clampi(int(ceil(b.x)) + MARGIN_PX, 0, limit - 1)
	var y1 := clampi(int(ceil(b.y)) + MARGIN_PX, 0, limit - 1)
	return Rect2i(x0, y0, x1 - x0 + 1, y1 - y0 + 1)

static func window_tiles(rect: Rect2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for ty in range(rect.position.y / TILE_PX, (rect.end.y - 1) / TILE_PX + 1):
		for tx in range(rect.position.x / TILE_PX, (rect.end.x - 1) / TILE_PX + 1):
			out.append(Vector2i(tx, ty))
	return out

## Every cache key this fetch touches for a place (offline warm-up and
## cache-status callers): {"dem": [...], "sat": [...]}.
static func cache_keys(lat: float, lon: float, with_drapes: bool = true) -> Dictionary:
	var dem: Array[String] = []
	var sat: Array[String] = []
	for spec in DEM_LAYERS:
		var z := zoom_for(lat, spec["target_mpp"], 15)
		for t in window_tiles(window_px(lat, lon, z, spec["reach_m"])):
			dem.append(CacheStore.dem_path(z, t.x, t.y))
	if with_drapes:
		for spec in DRAPE_LAYERS:
			var z := zoom_for(lat, spec["target_mpp"], 18)
			for t in window_tiles(window_px(lat, lon, z, spec["reach_m"])):
				sat.append(CacheStore.sat_path(z, t.x, t.y))
	return {"dem": dem, "sat": sat}

func fetch(lat: float, lon: float, with_drapes: bool = true) -> void:
	_fetch_gen += 1
	_repairing = false
	_busy = true
	_with_drapes = with_drapes
	_lat = lat
	_lon = lon
	_t0 = Time.get_ticks_msec()
	_cached = 0
	_failed = 0
	_layers.clear()
	_queue.clear()
	water_mask = {}
	_water_cached = {}
	_water_cache_key = ""
	for spec in DEM_LAYERS:
		_add_layer("dem", zoom_for(lat, spec["target_mpp"], 15), lat, lon, spec["reach_m"])
	if with_drapes:
		for spec in DRAPE_LAYERS:
			_add_layer("sat", zoom_for(lat, spec["target_mpp"], 18), lat, lon, spec["reach_m"])
	_remaining = _queue.size() + 1  # + the water mask
	for job in _queue.duplicate():
		_load(job)
	_fetch_water(lat, lon)

## The water mask's vector tiles, through the vector map's fetcher and
## cache. Counts as one job: done when every tile answered, one failed,
## or WATER_TIMEOUT_S passed.
func _fetch_water(lat: float, lon: float) -> void:
	_water_gen += 1
	var gen := _water_gen
	_water_zoom = FarWaterMask.zoom_for(lat)
	_water_tiles = FarWaterMask.tiles_for(lat, lon, _water_zoom)
	_water_bodies = {}
	_water_left = _water_tiles.size()
	if _water_left == 0:
		_water_done()
		return
	_water_cache_key = _tiles_key(_water_zoom, _water_tiles)
	if textures and not offline_mode:
		var hit := _lru_get(_water_cache, _water_order, _water_cache_key)
		if not hit.is_empty():
			_water_cached = hit
			_water_left = 0
			_water_done()
			return
	if is_inside_tree():
		get_tree().create_timer(WATER_TIMEOUT_S).timeout.connect(func() -> void:
			if gen == _water_gen and _water_left > 0:
				print("Far water mask: timed out (%d/%d tiles)" % [_water_bodies.size(), _water_tiles.size()])
				_water_left = 0
				_water_done())
	for t in _water_tiles.duplicate():
		if gen != _water_gen or _water_left <= 0:
			return
		if offline_mode and not _water._cached(_water_zoom, t.x, t.y):
			_on_water_tile(_water_zoom, t.x, t.y, PackedByteArray(), false)
		else:
			_water.request_tile(_water_zoom, t.x, t.y)

func _on_water_tile(z: int, x: int, y: int, body: PackedByteArray, ok: bool = true) -> void:
	var t := Vector2i(x, y)
	if _water_left <= 0 or z != _water_zoom or not _water_tiles.has(t) or _water_bodies.has(t):
		return
	# An empty body is open sea only when the server said so outright (the
	# fetcher then leaves a sea marker); otherwise it may be a dropped
	# download, and a whole tile of invented sea is worse than no mask.
	if not ok or (body.is_empty() and not FileAccess.file_exists(_water.sea_path(z, x, y))):
		_water_left = 0
		_water_done()
		return
	_water_bodies[t] = body
	_water_left -= 1
	if _water_left == 0:
		_water_done()

func _water_done() -> void:
	_water_gen += 1
	_remaining -= 1
	if _remaining <= 0:
		_finish()

func _add_layer(kind: String, zoom: int, lat: float, lon: float, reach_m: float,
		provider: String = SatelliteFetcher.PROVIDER_ESRI) -> void:
	var rect := window_px(lat, lon, zoom, reach_m)
	var tiles := window_tiles(rect)
	var key := _dem_key(zoom, rect) if kind == "dem" else _tiles_key(zoom, tiles, provider)
	if textures and not offline_mode:
		var hit := _lru_get(_dem_cache, _dem_order, key) if kind == "dem" \
			else _lru_get(_drape_cache, _drape_order, key)
		if not hit.is_empty() and (kind == "dem" or hit.get("texture") != null):
			_layers.append({"kind": kind, "zoom": zoom, "rect": rect, "tiles": tiles,
				"images": {}, "reach_m": reach_m, "cache_key": key, "provider": provider, "cached_result": hit})
			return
	_layers.append({"kind": kind, "zoom": zoom, "rect": rect, "tiles": tiles,
		"images": {}, "reach_m": reach_m, "cache_key": key, "provider": provider})
	for t in tiles:
		_queue.append({"layer": _layers.size() - 1, "kind": kind, "zoom": zoom,
			"tile": t, "attempt": 0, "provider": provider})

func _path(job: Dictionary) -> String:
	var t: Vector2i = job["tile"]
	if job["kind"] == "dem":
		return CacheStore.dem_path(job["zoom"], t.x, t.y)
	return CacheStore.sat_provider_path(str(job.get("provider", SatelliteFetcher.PROVIDER_ESRI)),
		job["zoom"], t.x, t.y)

func _url(job: Dictionary) -> String:
	var t: Vector2i = job["tile"]
	if job["kind"] == "dem":
		return DemFetcher.URL_TEMPLATE % [job["zoom"], t.x, t.y]
	return SatelliteFetcher.url_for(str(job.get("provider", SatelliteFetcher.PROVIDER_ESRI)),
		job["zoom"], t.x, t.y)

func _load(job: Dictionary) -> void:
	var path := _path(job)
	if FileAccess.file_exists(path):
		# Decoded in _finish's worker task with the rest: a cached window
		# is a hundred-odd tiles landing in one frame.
		CacheStore.note_read(path)
		_cached += 1
		_done(job, path)
		return
	if offline_mode:
		_done(job, null)
		return
	var http := _free_http()
	if http == null:
		get_tree().create_timer(0.1).timeout.connect(func() -> void: _load(job))
		return
	var cb := func(result: int, code: int, _h: PackedStringArray, body: PackedByteArray) -> void:
		http.set_meta("busy", false)
		var not_jpeg := false
		if result == HTTPRequest.RESULT_SUCCESS and code == 200 and not body.is_empty():
			if job["kind"] == "sat" and not SatelliteFetcher._looks_like_jpeg(body):
				# Skip retry on non-JPEG placeholders (e.g. EOX open-ocean PNG).
				not_jpeg = true
			else:
				var img := Image.new()
				var err := img.load_png_from_buffer(body) if job["kind"] == "dem" \
					else img.load_jpg_from_buffer(body)
				if err == OK:
					var f := FileAccess.open(path, FileAccess.WRITE)
					if f != null:
						f.store_buffer(body)
						f.close()
						CacheStore.note_written(path)
					_done(job, img)
					return
		if int(job["attempt"]) < 1 and not not_jpeg:
			job["attempt"] = 1
			get_tree().create_timer(0.5).timeout.connect(func() -> void: _load(job))
		else:
			_done(job, null)
	http.request_completed.connect(cb, CONNECT_ONE_SHOT)
	if http.request(_url(job), ["User-Agent: %s" % USER_AGENT]) != OK:
		http.request_completed.disconnect(cb)
		http.set_meta("busy", false)
		_done(job, null)

func _free_http() -> HTTPRequest:
	for http in _pool:
		if not http.get_meta("busy", false):
			http.set_meta("busy", true)
			return http
	return null

## `img` is the decoded Image, a cached tile's path (decoded later), or
## null when the tile failed.
func _done(job: Dictionary, img: Variant) -> void:
	if img != null:
		_layers[int(job["layer"])]["images"][job["tile"]] = img
	else:
		_failed += 1
	_remaining -= 1
	if _remaining <= 0:
		_finish()

## Assembles the windows, despikes the DEM and builds the water mask on
## a worker thread (seconds of per-pixel work that froze frames while
## the camera moved); only the textures are made here.
func _finish() -> void:
	if _retry_drape_fallbacks():
		return
	var fetch_ms := Time.get_ticks_msec() - _t0
	if not textures:
		_water_bodies = {}
		water_mask = {}
		timings = {"fetch_ms": fetch_ms, "assemble_ms": 0,
			"tiles": _queue.size(), "cached": _cached, "failed": _failed}
		_busy = false
		finished.emit([], [])
		return
	var t1 := Time.get_ticks_msec()
	var gen := _fetch_gen
	var out := {}
	var has_water_hit := not _water_cached.is_empty()
	var need_worker := not has_water_hit
	if not need_worker:
		for layer in _layers:
			if not (layer as Dictionary).has("cached_result"):
				need_worker = true
				break
	if not need_worker:
		var rings: Array = []
		var drapes: Array = []
		for layer in _layers:
			var l: Dictionary = layer
			if l["kind"] == "dem":
				rings.append(l["cached_result"])
			else:
				drapes.append(l["cached_result"])
		_water_bodies = {}
		water_mask = _water_cached
		timings = {"fetch_ms": fetch_ms, "assemble_ms": Time.get_ticks_msec() - t1,
			"tiles": _queue.size(), "cached": _cached, "failed": _failed, "reused": true}
		_busy = false
		finished.emit(rings, drapes)
		return
	# Copies: a new fetch() refills _layers on this thread meanwhile.
	var work := _assemble_all.bind(_layers.duplicate(true), _lat, _water_zoom,
		_water_tiles.duplicate(), _water_bodies.duplicate(), _water_cached, out)
	if is_inside_tree():
		await FrameTask.run(work, "FarField assemble", get_tree())
	else:
		work.call()
	if gen != _fetch_gen:
		return
	if not (out["bad"] as Array).is_empty() and not _repairing:
		_repair(out["bad"])
		return
	_water_bodies = {}
	if textures:
		for i in (out["drapes"] as Array).size():
			var d: Dictionary = out["drapes"][i]
			if d.get("texture", null) == null:
				d["texture"] = ImageTexture.create_from_image(d["image"])
				var dkey := str(d.get("_cache_key", ""))
				if not dkey.is_empty() and not offline_mode:
					_lru_put(_drape_cache, _drape_order, dkey, d, DRAPE_CACHE_MAX)
				if is_inside_tree() and i + 1 < (out["drapes"] as Array).size():
					await get_tree().process_frame
					if gen != _fetch_gen:
						return
		for r: Dictionary in (out["rings"] as Array):
			var rkey := str(r.get("_cache_key", ""))
			if not rkey.is_empty() and not offline_mode:
				_lru_put(_dem_cache, _dem_order, rkey, r, DEM_CACHE_MAX)
	water_mask = out["water"]
	if not water_mask.is_empty() and not has_water_hit and not _water_cache_key.is_empty() and not offline_mode:
		_lru_put(_water_cache, _water_order, _water_cache_key, water_mask, WATER_CACHE_MAX)
	timings = {"fetch_ms": fetch_ms, "assemble_ms": Time.get_ticks_msec() - t1,
		"tiles": _queue.size(), "cached": _cached, "failed": _failed}
	_busy = false
	finished.emit(out["rings"], out["drapes"])

## Advances any incomplete drape layer to its next fallback provider
## (esri → eox_s2_2025 z≤14 → nasa_bluemarble z≤8). Returns true when
## new fallback jobs were queued and _finish() will be called again.
func _retry_drape_fallbacks() -> bool:
	var jobs: Array = []
	for i in _layers.size():
		var l: Dictionary = _layers[i]
		if l["kind"] != "sat" or l.has("cached_result"):
			continue
		if (l["images"] as Dictionary).size() >= (l["tiles"] as Array).size():
			continue
		var cur_provider := str(l.get("provider", SatelliteFetcher.PROVIDER_ESRI))
		var next_provider := SatelliteFetcher.fallback_provider_for(cur_provider)
		if next_provider == "":
			continue
		var next_zoom := mini(int(l["zoom"]), SatelliteFetcher.max_zoom_for(next_provider))
		var reach_m := float(l["reach_m"])
		var rect := window_px(_lat, _lon, next_zoom, reach_m)
		var tiles := window_tiles(rect)
		var key := _tiles_key(next_zoom, tiles, next_provider)
		print("Far-field sat %s z%d incomplete (%d/%d tiles): falling back to %s z%d" % [
			cur_provider, l["zoom"], (l["images"] as Dictionary).size(), (l["tiles"] as Array).size(),
			next_provider, next_zoom])
		if textures and not offline_mode:
			var hit := _lru_get(_drape_cache, _drape_order, key)
			if not hit.is_empty() and hit.get("texture") != null:
				_layers[i] = {"kind": "sat", "zoom": next_zoom, "rect": rect, "tiles": tiles,
					"images": {}, "reach_m": reach_m, "cache_key": key, "provider": next_provider,
					"cached_result": hit}
				continue
		_layers[i] = {"kind": "sat", "zoom": next_zoom, "rect": rect, "tiles": tiles,
			"images": {}, "reach_m": reach_m, "cache_key": key, "provider": next_provider}
		for t in tiles:
			jobs.append({"layer": i, "kind": "sat", "zoom": next_zoom,
				"tile": t, "attempt": 0, "provider": next_provider})
	if jobs.is_empty():
		return false
	_repairing = false
	_remaining = jobs.size()
	for job in jobs:
		_load(job)
	return true

## Cached tiles that would not decode (truncated, damaged): dropped from
## the cache and fetched again, as a failed cache read always was; then
## the windows are assembled again.
func _repair(bad: Array) -> void:
	_repairing = true
	_remaining = bad.size()
	for b in bad:
		var layer: Dictionary = _layers[int(b[0])]
		(layer["images"] as Dictionary).erase(b[1])
		DirAccess.remove_absolute(ProjectSettings.globalize_path(str(b[2])))
		_cached -= 1
		_load({"layer": int(b[0]), "kind": layer["kind"], "zoom": layer["zoom"],
			"tile": b[1], "attempt": 0, "provider": layer.get("provider", SatelliteFetcher.PROVIDER_ESRI)})

## Worker-thread half of _finish: fills `out` with rings, drapes (no
## texture yet) and the water mask.
static func _assemble_all(layers: Array, lat: float, water_zoom: int,
		water_tiles: Array[Vector2i], water_bodies: Dictionary, water_cached: Dictionary, out: Dictionary) -> void:
	var rings: Array = []
	var drapes: Array = []
	var bad: Array = []  # [layer index, tile, path] of cached tiles that would not decode
	var jobs: Array = []
	for li in layers.size():
		if (layers[li] as Dictionary).has("cached_result"):
			continue
		var images: Dictionary = (layers[li] as Dictionary)["images"]
		for t in images.keys():
			if images[t] is String:
				jobs.append([li, t, str(images[t])])
	var jn := jobs.size()
	if jn > 0:
		var decoded: Array = []
		decoded.resize(jn)
		var chunks := mini(jn, 2 if OS.is_debug_build() else 8)
		if chunks <= 1 or OS.get_processor_count() <= 2:
			for k in jn:
				var img := Image.new()
				decoded[k] = img if img.load(str(jobs[k][2])) == OK else null
		else:
			var grp := WorkerThreadPool.add_group_task(func(c: int) -> void:
				for k in range(jn * c / chunks, jn * (c + 1) / chunks):
					var img := Image.new()
					decoded[k] = img if img.load(str(jobs[k][2])) == OK else null,
				chunks, -1, true, "FarFieldDecode")
			FrameTask.join_group_pumped(grp)
		for k in jn:
			var job: Array = jobs[k]
			var images: Dictionary = (layers[int(job[0])] as Dictionary)["images"]
			if decoded[k] != null:
				images[job[1]] = decoded[k]
			else:
				bad.append(job)
				images.erase(job[1])
	out["bad"] = bad
	if not bad.is_empty():
		return  # _finish fetches those tiles again first
	var valid_layers: Array = []
	for layer in layers:
		var ld: Dictionary = layer
		if ld.has("cached_result"):
			valid_layers.append(ld)
			continue
		var images: Dictionary = ld["images"]
		if images.size() < (ld["tiles"] as Array).size():
			print("Far-field %s z%d incomplete (%d/%d tiles): layer dropped" % [
				ld["kind"], ld["zoom"], images.size(), (ld["tiles"] as Array).size()])
			continue
		valid_layers.append(ld)
	var vn := valid_layers.size()
	var results: Array = []
	results.resize(vn)
	var lchunks := mini(vn, 2 if OS.is_debug_build() else vn)
	if lchunks <= 1 or OS.get_processor_count() <= 2:
		for i in vn:
			var l: Dictionary = valid_layers[i]
			if l.has("cached_result"):
				results[i] = l["cached_result"]
			else:
				var r: Dictionary = _assemble_dem(l) if l["kind"] == "dem" else _assemble_drape(l)
				r["_cache_key"] = str(l.get("cache_key", ""))
				results[i] = r
	else:
		var lgrp := WorkerThreadPool.add_group_task(func(c: int) -> void:
			for i in range(vn * c / lchunks, vn * (c + 1) / lchunks):
				var l: Dictionary = valid_layers[i]
				if l.has("cached_result"):
					results[i] = l["cached_result"]
				else:
					var r: Dictionary = _assemble_dem(l) if l["kind"] == "dem" else _assemble_drape(l)
					r["_cache_key"] = str(l.get("cache_key", ""))
					results[i] = r,
			lchunks, -1, true, "FarFieldLayers")
		FrameTask.join_group_pumped(lgrp)
	var fresh_rings: Array = []
	for i in vn:
		var l: Dictionary = valid_layers[i]
		if l["kind"] == "dem":
			rings.append(results[i])
			if not l.has("cached_result"):
				fresh_rings.append(results[i])
		else:
			drapes.append(results[i])
	if not fresh_rings.is_empty():
		var t2 := Time.get_ticks_msec()
		var despiked := DemDespike.clean_rings(fresh_rings, lat)
		var t3 := Time.get_ticks_msec()
		if despiked > 0:
			print("Far-field DEM: %d spike pixels replaced in %d ms" % [despiked, t3 - t2])
	var t4 := Time.get_ticks_msec()
	var water: Dictionary = water_cached if not water_cached.is_empty() \
		else FarWaterMask.build(water_zoom, water_tiles, water_bodies)
	if water_cached.is_empty():
		print("Far water mask: %s in %d ms" % ["%d tiles z%d" % [water_tiles.size(), water_zoom]
			if not water.is_empty() else "absent", Time.get_ticks_msec() - t4])
	out["rings"] = rings
	out["drapes"] = drapes
	out["water"] = water

static var _native_img := ClassDB.class_exists("ImageKernels")

## Decodes the window's Terrarium pixels straight from each tile's byte
## buffer (no per-pixel Color allocation) into metres ASL.
static func _assemble_dem(layer: Dictionary) -> Dictionary:
	var rect: Rect2i = layer["rect"]
	var w := rect.size.x
	var h := rect.size.y
	if _native_img:
		var tiles: Array = layer["tiles"]
		var imgs: Array = []
		imgs.resize(tiles.size())
		for ti in tiles.size():
			imgs[ti] = layer["images"][tiles[ti]]
		var nh: PackedFloat32Array = ClassDB.class_call_static("ImageKernels", "terrarium_assemble",
			tiles, imgs, rect, TILE_PX)
		return {"zoom": layer["zoom"], "origin_px": Vector2(rect.position),
			"width": w, "height": h, "heights": nh,
			"reach_m": layer["reach_m"]}
	var heights := PackedFloat32Array()
	heights.resize(w * h)
	for t in layer["tiles"]:
		var img: Image = layer["images"][t]
		if img.get_format() != Image.FORMAT_RGB8:
			img.convert(Image.FORMAT_RGB8)
		var bytes := img.get_data()
		var tw := img.get_width()
		var tile_rect := Rect2i(t.x * TILE_PX, t.y * TILE_PX, TILE_PX, TILE_PX)
		var inter := tile_rect.intersection(rect)
		for gy in range(inter.position.y, inter.end.y):
			var row_src := (gy - tile_rect.position.y) * tw
			var row_dst := (gy - rect.position.y) * w - rect.position.x
			for gx in range(inter.position.x, inter.end.x):
				var i := (row_src + gx - tile_rect.position.x) * 3
				heights[row_dst + gx] = float(bytes[i]) * 256.0 + float(bytes[i + 1]) \
					+ float(bytes[i + 2]) / 256.0 - 32768.0
	return {"zoom": layer["zoom"], "origin_px": Vector2(rect.position),
		"width": w, "height": h, "heights": heights,
		"reach_m": layer["reach_m"]}

static func _assemble_drape(layer: Dictionary) -> Dictionary:
	var tiles: Array = layer["tiles"]
	var first: Vector2i = tiles[0]
	var last: Vector2i = tiles[tiles.size() - 1]
	var nx := last.x - first.x + 1
	var ny := last.y - first.y + 1
	var img := Image.create(nx * TILE_PX, ny * TILE_PX, false, Image.FORMAT_RGB8)
	for t in tiles:
		var src: Image = layer["images"][t]
		if src.get_format() != Image.FORMAT_RGB8:
			src.convert(Image.FORMAT_RGB8)
		img.blit_rect(src, Rect2i(0, 0, TILE_PX, TILE_PX),
			Vector2i((t.x - first.x) * TILE_PX, (t.y - first.y) * TILE_PX))
	img.generate_mipmaps()
	return {"zoom": layer["zoom"], "origin_px": Vector2(first * TILE_PX),
		"size_px": Vector2i(nx * TILE_PX, ny * TILE_PX),
		"texture": null, "image": img,  # the texture is made on the main thread
		"reach_m": layer["reach_m"],
		"provider": str(layer.get("provider", SatelliteFetcher.PROVIDER_ESRI))}
