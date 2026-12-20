class_name WorldCache
extends RefCounted

## Built-world cache (T7.5): a cached revisit loads the finished world and
## its GroundTruth instead of rebuilding them (Paris High: ~31 s of build
## → ~1.5 s threaded load on the capture machine). The first visit pays a
## background save after the view opens. Worlds live apart from the data
## cache (user://worlds). There is no size limit and nothing evicts them
## automatically; the person clears them per place or all at once. On save,
## superseded same-place variants are deleted (an older key can never be
## loaded again), so dev-loop key churn cannot pile up dead worlds.
## enforce_budget() remains only as an explicit utility for tests.
##
## Key: place (quantized lat/lon) + preset + season + a fingerprint of the
## LocationData the world was built from + BUILD_VERSION. The opening eye
## is not in the key: near layers (cars, boats, wires, ground cover) are
## centred on it, so the entry records the eye it was built around and a
## reopen reuses it while its eye could have been walked to (eye_fits), so
## reopening at the last camera looks as if the person had walked there.
## Farther, it rebuilds. Bump
## BUILD_VERSION whenever a generation builder changes its output; debug
## builds also hash the generator sources, so a stale world can never be
## shown while developing. Headless runs (dummy renderer, no mesh data to
## save) bypass the cache entirely.

const BUILD_VERSION := 347
const DIR := "user://worlds"
## Sources whose output a cached world freezes (debug-build fingerprint).
const SOURCE_DIRS := ["res://scripts/generation", "res://scripts/render", "res://scripts/data"]
## Files in SOURCE_DIRS that only carry bytes (connections, requests),
## serve the map/search/weather/thumbnail screens, or manage downloads,
## and never run inside a world build, so editing them must not throw
## every cached world away (world_cache_key_test guards that no builder
## names them). Code that decodes data a world is built from stays in.
const SOURCE_SKIP := ["res://scripts/data/tile_connection.gd",
	"res://scripts/data/search_fetcher.gd", "res://scripts/data/weather_fetcher.gd",
	"res://scripts/data/wiki_fetcher.gd", "res://scripts/data/wiki_parse.gd",
	"res://scripts/data/host_policy.gd", "res://scripts/data/remote_config.gd",
	"res://scripts/data/offline_downloader.gd", "res://scripts/data/place_thumb.gd",
	"res://scripts/data/map_pack.gd", "res://scripts/data/horizon_fetcher.gd",
	"res://scripts/render/haze_rig.gd", "res://scripts/render/godray_shader.gd",
	"res://scripts/render/quality_governor.gd", "res://scripts/render/altitude_reach.gd",
	"res://scripts/render/weather_dressing.gd"]

static var _source_hash := ""
static var _bytes := -1  # -1 = unknown, rescan on next total_bytes()
## bytes_by_place() cache, valid only for _by_place_dir; dropped
## wherever _bytes is (see _invalidate_bytes).
static var _by_place_cache: Dictionary = {}
static var _by_place_dir := ""
static var _by_place_valid := false  # an empty result is a valid result

static func _invalidate_bytes() -> void:
	_bytes = -1
	_by_place_cache = {}
	_by_place_dir = ""
	_by_place_valid = false
## Only one worker may write a given scene and its ground file at a time.
static var _save_threads: Dictionary = {}
## Test hook: keep cache eviction checks away from the person's worlds.
static var dir_override := ""

static func base_dir() -> String:
	return dir_override if not dir_override.is_empty() else DIR

static func enabled() -> bool:
	return DisplayServer.get_name() != "headless" and OS.get_environment("PR360_DISABLE_WORLD_CACHE") != "1"

static func key(data: LocationData) -> String:
	var fp := [BUILD_VERSION, data.quality_preset, data.season, data.grid_size,
		data.heights.size(), data.buildings.size(), data.roads.size(),
		data.land_polygons.size(), data.waterways.size(), data.trees.size(),
		data.landmark_type, data.has_landmark_site, data.landmark_lat, data.landmark_lon,
		data.seed_value, data.country, str(data.dem_source), str(data.satellite_source), str(data.satellite_inner_source),
		data.focus.is_empty(),
		hash(var_to_bytes(data.landmark_candidates)),
		hash(var_to_bytes([data.shore_structures, data.land_polygons, data.waterways, data.buildings, data.roads])),
		hash(var_to_bytes([data.trees, data.paved_areas, data.barriers, data.railways, data.street_furniture, data.piers, data.pois,
			data.tram_stops, data.bus_stops, data.rail_platforms, data.rail_stations, data.bridge_areas, data.aeroways])),
		hash(var_to_bytes(data.far_landuse)), hash(var_to_bytes(data.far_towers)),
		# Sorted keys: a fetched climate and the same one read back from the
		# cache list their keys in different orders, and str() keeps that
		# order, so the first revisit of every place missed its saved world.
		FarCityFetcher.QUERY_VERSION, CityDetail.VERSION, JSON.stringify(data.climate, "", true),
		CacheStore.LANDCOVER_VERSION, LandcoverSource.WORLDCOVER_BASE, LandcoverSource.CANOPY_BASE,
		_image_fingerprint(data.landcover_image), _image_fingerprint(data.canopy_image),
		_image_fingerprint(data.hsy_cover_image),
		data.far_heights.size(), data.dem_rings.size(), data.far_drapes.size(),
		str([data.far_water_mask.get("zoom", 0), data.far_water_mask.get("origin_px", Vector2.ZERO),
			hash(data.far_water_mask.get("bytes", PackedByteArray()))]), _sources()]
	if data.origin_m != Vector2.ZERO or data.detail_reach != Vector2.ZERO:
		# A streamed world's far city stands on its origin (grid and hashes)
		# and its near detail on its reach: a world built on others is not it.
		fp.append(str([data.origin_m, data.detail_reach]))
	if str(data.dem_source.get("ground_model", "")) == "mml":
		fp.append(GroundModelFetcher.MML_CACHE_VERSION)
	if not RenderQuality.is_forward_plus() or OS.has_feature("mobile"):
		# Invalidate pre-optimization mobile worlds without touching desktop caches.
		fp.append("mobile_opt_v1")
	return "world_%d_%d_p%d_s%d_%08x" % [CacheStore.quant(data.latitude),
		CacheStore.quant(data.longitude), data.quality_preset, data.season,
		hash(str(fp)) & 0xffffffff]

## Whether a world built around `built_eye` (metres from the world origin)
## can be shown for `data`, whose eye stands at View360.spawn_xz(data):
## when a walk could have taken the camera there. That is within
## View360.IN_PLACE_M of the built eye, and no farther from the scene
## centre than a walk may go (can_move_in_place), or than the built eye
## itself stood (an off-centre preset eye). Near layers (cover, props)
## thin out towards that edge just as on a walk, which costs far less
## than a full rebuild.
static func eye_fits(built_eye: Vector2, data: LocationData) -> bool:
	var eye := View360.spawn_xz(data)
	return built_eye.distance_to(eye) <= View360.IN_PLACE_M \
		and eye.length() <= maxf(View360.IN_PLACE_M, built_eye.length())

## The saved ground state at `path`, or {} when absent or unreadable.
## New grounds are DEFLATE containers (open_compressed writes a "GCPF"
## header); raw grounds from older builds still read back unchanged.
static func _read_ground_state(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var head_f := FileAccess.open(path, FileAccess.READ)
	if head_f == null:
		return {}
	var head := head_f.get_buffer(4)
	head_f.close()
	var payload := PackedByteArray()
	if head.size() >= 4 and head[0] == 0x47 and head[1] == 0x43 and head[2] == 0x50 and head[3] == 0x46:
		var f := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_DEFLATE)
		if f == null:
			return {}
		payload = f.get_buffer(f.get_length())
		f.close()
	else:
		payload = FileAccess.get_file_as_bytes(path)
	var state: Variant = bytes_to_var(payload)
	return state if state is Dictionary else {}

## Writes one ground payload compressed; false when the file cannot open.
static func _write_ground(path: String, payload: PackedByteArray) -> bool:
	var f := FileAccess.open_compressed(path, FileAccess.WRITE, FileAccess.COMPRESSION_DEFLATE)
	if f == null:
		return false
	f.store_buffer(payload)
	f.close()
	return true

## Whether a saved ground state records an eye this data can reuse.
static func _state_fits(state: Dictionary, data: LocationData) -> bool:
	return state.get("eye") is Vector2 and eye_fits(state["eye"], data)

static func _image_fingerprint(img: Image) -> int:
	return hash(var_to_bytes([img.get_width(), img.get_height(), img.get_format(), img.get_data()])) \
		if img != null and not img.is_empty() else 0

static func _sources() -> String:
	if not OS.is_debug_build():
		return ""
	if _source_hash == "":
		var acc := ""
		for d in SOURCE_DIRS:
			for f in _source_files(d):
				acc += f + ":" + str(hash(FileAccess.get_file_as_string(f)))
		_source_hash = str(hash(acc))
	return _source_hash

static func _source_files(dir: String) -> Array[String]:
	var files: Array[String] = []
	for file in DirAccess.get_files_at(dir):
		if file.ends_with(".gd") and not dir.path_join(file) in SOURCE_SKIP:
			files.append(dir.path_join(file))
	for child in DirAccess.get_directories_at(dir):
		files.append_array(_source_files(dir.path_join(child)))
	files.sort()
	return files

## Scene path a threaded load was started for ahead of time ("" none).
static var _prefetched := ""

## Starts loading the newest cached world for this place, preset and
## season while the pipeline still reads its data: the full key needs
## the finished LocationData, but its prefix is known up front. When
## load_world later asks for the same file it is already loading (or
## loaded); a different key just drops it. True when a world was found.
static func prefetch(lat: float, lon: float, preset: int, season: int) -> bool:
	var dir := base_dir()
	if not enabled() or not DirAccess.dir_exists_absolute(dir):
		return false
	var prefix := "world_%d_%d_p%d_s%d_" % [CacheStore.quant(lat), CacheStore.quant(lon),
		preset, season]
	var best := ""
	var best_t := -1
	for f in DirAccess.get_files_at(dir):
		if f.begins_with(prefix) and f.ends_with(".scn") and not f.ends_with(".tmp.scn"):
			var t := FileAccess.get_modified_time(dir + "/" + f)
			if t > best_t:
				best = dir + "/" + f
				best_t = t
	if best == "":
		return false
	if best == _prefetched or best in _dropped:
		return true
	if not deps_present(best):
		_remove({"scene": best, "ground": best.get_basename() + ".ground"})
		return false
	_drop_prefetch()
	if ResourceLoader.load_threaded_request(best, "PackedScene", true,
			ResourceLoader.CACHE_MODE_IGNORE) == OK:
		_prefetched = best
	return true

## Main-thread microseconds a frame gives a loading world. Each mesh the
## loader thread creates waits for the main thread's next flush, so a
## cached Ultra world (~2850 meshes) took one frame per mesh to load:
## 24 s at 120 fps for Paris, 3 s with this share of each frame.
const LOAD_PUMP_US := 8000

## A background load (the streamer's way ahead, built while the camera
## moves) gets this much instead: slower to land, but no stutter.
const BG_LOAD_PUMP_US := 1500

## Call once a frame while `path` loads on its thread.
static func pump_load(path: String, budget_us := LOAD_PUMP_US) -> void:
	var t := Time.get_ticks_usec()
	while Time.get_ticks_usec() - t < budget_us and ResourceLoader.load_threaded_get_status(path) \
			== ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		RenderingServer.force_sync()

## Call once a frame while a prefetch may be loading (the pipeline's wait).
static func pump_prefetch(budget_us := LOAD_PUMP_US) -> void:
	if _prefetched != "":
		pump_load(_prefetched, budget_us)

## Unused prefetches still loading; collected once done, so their
## scenes are released without blocking the main thread on them.
static var _dropped: Array[String] = []

static func _drop_prefetch() -> void:
	if _prefetched != "":
		_dropped.append(_prefetched)
		_prefetched = ""
	for path in _dropped.duplicate():
		if ResourceLoader.load_threaded_get_status(path) != ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			ResourceLoader.load_threaded_get(path)
			_dropped.erase(path)

## Whether every user:// file the saved world at `path` names still
## exists. Shared textures of an older SharedTexture tag are deleted, and
## a world that names them can never load again (it would only print a
## failed open for each one); reads the file's header, not the world.
static func deps_present(path: String) -> bool:
	for dep in ResourceLoader.get_dependencies(path):
		var file := dep.get_slice("::", dep.get_slice_count("::") - 1)
		if file.begins_with("user://") and not FileAccess.file_exists(file):
			return false
	return true

static func _paths(data: LocationData) -> Dictionary:
	var k := key(data)
	return {"scene": "%s/%s.scn" % [base_dir(), k], "ground": "%s/%s.ground" % [base_dir(), k]}

## Whether a world for this data, built near its eye, is already saved.
static func has_world(data: LocationData) -> bool:
	if not enabled():
		return false
	var p := _paths(data)
	return FileAccess.file_exists(p["scene"]) \
		and _state_fits(_read_ground_state(p["ground"]), data)

## [ground, world] from the cache, or [] when absent/unreadable. Loads on
## a worker thread while `view` keeps drawing; a known `ground` (season
## rebuild) is reused instead of the saved one. The world is instanced
## on a Thread too (detached nodes), tracked in `threads` so the view
## joins it if it is freed meanwhile.
static func load_world(view: Node, threads: Array, data: LocationData,
		ground: GroundTruth, background := false) -> Array:
	if not enabled():
		return []
	var p := _paths(data)
	if not FileAccess.file_exists(p["scene"]) or not FileAccess.file_exists(p["ground"]):
		_drop_prefetch()
		return []
	if _prefetched != p["scene"] and not p["scene"] in _dropped and not deps_present(p["scene"]):
		_drop_prefetch()
		_remove(p)
		return []
	var t0 := Time.get_ticks_msec()
	var state := _read_ground_state(p["ground"])
	var eye_m := View360.spawn_xz(data).distance_to(state.get("eye", Vector2.INF)) \
		if state.get("eye") is Vector2 else INF
	if not _state_fits(state, data):
		# Its near layers stand around another eye: rebuild here instead.
		print("WORLD CACHE eye miss %s (eye %s m from build)" % [p["scene"].get_file(),
			"?" if is_inf(eye_m) else str(roundi(eye_m))])
		_drop_prefetch()
		return []
	if _prefetched == p["scene"]:
		_prefetched = ""  # already loading: collect it below
	elif p["scene"] in _dropped:
		_dropped.erase(p["scene"])  # an earlier prefetch of this file: reuse it
		_drop_prefetch()
	else:
		_drop_prefetch()
		if ResourceLoader.load_threaded_request(p["scene"], "PackedScene", true,
				ResourceLoader.CACHE_MODE_IGNORE) != OK:
			return []
	while ResourceLoader.load_threaded_get_status(p["scene"]) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		pump_load(p["scene"], BG_LOAD_PUMP_US if background else LOAD_PUMP_US)
		await view.get_tree().process_frame
	var ps := ResourceLoader.load_threaded_get(p["scene"]) as PackedScene
	var g := ground if ground != null else _ground_from_state(state, data)
	if ps == null or g == null:
		push_warning("WorldCache: unreadable entry %s; rebuilding" % p["scene"])
		_remove(p)
		return []
	# Past the walking reach its cover was laid with, the reopen eye would
	# stand on bare ground: lay the cover again around it (seconds, not a
	# rebuild). Props stay where they were, as after a walk.
	var recover := eye_m > GroundCover.spare_m(data.quality_preset)
	var th := Thread.new()
	threads.append(th)
	th.start(func() -> Node3D:
		var w := ps.instantiate() as Node3D
		if w != null:
			LandmarkImpostor.restore_cached(w)
		if w != null and recover:
			var t := Time.get_ticks_msec()
			GroundCover.recentre(w, data, g)
			print("WORLD CACHE cover re-laid around the reopen eye in %d ms" % (Time.get_ticks_msec() - t))
		return w)
	while th.is_alive():
		await view.get_tree().process_frame
	threads.erase(th)
	var world: Node3D = th.wait_to_finish()
	if world == null:
		_remove(p)
		return []
	_touch(p)
	print("WORLD CACHE hit %s (eye %d m from build) in %d ms" % [p["scene"].get_file(),
		roundi(eye_m), Time.get_ticks_msec() - t0])
	return [g, world]

## Saves a freshly built [ground, world] in the background. The scene is
## packed now (cheap, before the world enters the tree). Writing it reads
## every mesh back from the server, and each read from a worker thread
## waits for a main-thread flush (one per frame: minutes for a city), so
## while the save runs the main thread services the queue each frame.
## A mesh costs the main thread ~1.2 ms of servicing whatever the frame
## rate, so a fixed slice made the save last frames / fps (Helsinki on
## Ultra: 5 s at 135 fps, 18 s at 35, 56 s at 9). The slice is PUMP_US at
## least, and PUMP_FRAME_SHARE of the frame when frames are slow, up to
## PUMP_MAX_US; while quitting nothing is drawn, so it takes HURRY_US.
## The view joins the thread on exit like its build threads.
const PUMP_US := 4000
const PUMP_FRAME_SHARE := 0.25
const PUMP_MAX_US := 33000
const HURRY_US := 40000
## A background build or save (the streamer's way ahead, while the camera
## moves) takes a modest share so frames stay smooth without starving
## landmark/shader RenderingServer flushes.
const BG_PUMP_US := 2500
const BG_FRAME_SHARE := 0.14
const BG_MAX_US := 6000
## A background build the camera is about to run out of ground for
## (BuildAbort.urgent) takes a foreground build's share, up to this.
const BG_URGENT_MAX_US := 12000
## Set when the app is quitting: finish the save as fast as possible.
static var hurry := false

## Main-thread microseconds to service the save's mesh reads in a frame
## that took `frame_us`.
static func pump_budget_us(frame_us: int, background := false, urgent := false) -> int:
	if hurry:
		return HURRY_US
	if background and urgent:
		return clampi(int(frame_us * PUMP_FRAME_SHARE), PUMP_US, BG_URGENT_MAX_US)
	if background:
		return clampi(int(frame_us * BG_FRAME_SHARE), BG_PUMP_US, BG_MAX_US)
	return clampi(int(frame_us * PUMP_FRAME_SHARE), PUMP_US, PUMP_MAX_US)

## Answers `thread`'s rendering-server calls for this frame's share (a
## build's stages and merge wait on the main thread for every texture and
## mesh read). `last_us`: when the previous frame's share began; returns
## this one's.
static func pump_thread(thread: Thread, last_us: int, background := false, urgent := false) -> int:
	var t := Time.get_ticks_usec()
	var budget := pump_budget_us(t - last_us, background, urgent)
	while thread.is_alive() and Time.get_ticks_usec() - t < budget:
		RenderingServer.force_sync()
	return t

static func _save_in_progress(path: String) -> bool:
	var previous: Variant = _save_threads.get(path)
	if previous is Thread and previous.is_alive():
		return true
	_save_threads.erase(path)
	return false

## True while any background WorldCache save thread is actively writing.
static func saving_any() -> bool:
	for path in _save_threads.keys():
		if _save_in_progress(str(path)):
			return true
	return false

## Whether a build packs its world for a save. A place opened in the
## foreground does (on the build thread, while the world is still
## pristine; its save may wait for memory). A streamed stretch never: its
## key holds the path flown to it (origin_m, detail_reach), so its file
## (hundreds of MB, seconds to pack and to write) was never loaded again.
static func pack_wanted(background: bool) -> bool:
	return enabled() and not background

## Seconds a save waits for MemoryGuard to allow it before it is dropped.
const SAVE_WAIT_S := 120.0
## Grace period before an automatic foreground save starts, so immediately
## launching into drone flight defers the heavy ResourceSaver.save instead of
## competing with the first streamed stretch.
const OPEN_SAVE_DELAY_S := 5.0

## True while the view is actively streaming or flying fast in drone mode.
static func _flight_busy(view: Node) -> bool:
	if not is_instance_valid(view) or not (view is View360):
		return false
	var v := view as View360
	return (v._streamer != null and v._streamer.is_busy()) \
		or (v._drone != null and v._drone.on and v._drone._vel.length() > 15.0)

## `asked`: the person asked for this save (Save for offline): it does not
## wait for memory, only an EMERGENCY drops it.
static func save_async(view: Node, threads: Array, data: LocationData, built: Array,
		packed: PackedScene = null, background := false, asked := false) -> void:
	# A packed world needs only its ground (the world itself may have gone).
	if not enabled() or built.is_empty() \
			or (packed == null and (built.size() < 2 or not (built[1] is Node3D))):
		return
	var p := _paths(data)
	if _save_in_progress(p["scene"]):
		return
	var name: String = p["scene"].get_file()
	if not background and not asked and not hurry and is_instance_valid(view) and view.is_inside_tree():
		await view.get_tree().create_timer(OPEN_SAVE_DELAY_S).timeout
		if not is_instance_valid(view) or not view.is_inside_tree():
			return
		if view is View360 and (view as View360)._data != data:
			return
		if _save_in_progress(p["scene"]):
			return
		if packed == null and not is_instance_valid(built[1]):
			return
	# Memory short (MemoryGuard): a save copies the whole world, so it
	# waits for room, and is dropped if none comes (the world is built
	# again next visit instead of ending the app).
	var waited := 0.0
	while true:
		var mem_ok := MemoryGuard.save_allowed() or (asked and not MemoryGuard.save_dropped())
		var flight_busy := not background and not asked and not hurry and _flight_busy(view)
		if mem_ok and not flight_busy:
			break
		if (not mem_ok and (MemoryGuard.save_dropped() or waited >= SAVE_WAIT_S)) \
				or not is_instance_valid(view) or not view.is_inside_tree():
			if not mem_ok:
				print("WORLD CACHE save of %s skipped: memory short" % name)
			return
		if flight_busy and view is View360 and (view as View360)._data != data:
			return  # flew on to a new stretch while deferred; drop stale save
		await view.get_tree().create_timer(1.0).timeout
		if not mem_ok:
			waited += 1.0
	if waited > 0.0:
		# Another save of this world may have started meanwhile.
		if _save_in_progress(p["scene"]):
			return
		if packed == null and not is_instance_valid(built[1]):
			return  # the world left while the save waited
	MemoryLog.mark("cache save %s start" % name)
	var ps := packed if packed != null else pack(built[1])
	if ps == null:
		return
	MemoryLog.mark("cache save %s packed" % name)
	var state := _ground_state(built[0] as GroundTruth)
	# The eye the near layers were centred on (see eye_fits).
	state["eye"] = View360.spawn_xz(data)
	var ground_bytes := var_to_bytes(state)
	var th := Thread.new()
	threads.append(th)
	var err := th.start(func() -> Array:
		DirAccess.make_dir_recursive_absolute(p["scene"].get_base_dir())
		var tmp: String = p["scene"] + ".tmp.scn"
		var t0 := Time.get_ticks_msec()
		SharedTexture.flush()  # the scene then names them, not holds them
		if ResourceSaver.save(ps, tmp, ResourceSaver.FLAG_COMPRESS) != OK:
			DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp))
			return []
		if not _write_ground(p["ground"], ground_bytes):
			return []
		DirAccess.rename_absolute(ProjectSettings.globalize_path(tmp),
			ProjectSettings.globalize_path(p["scene"]))
		print("WORLD CACHE saved %s in %d ms" % [p["scene"].get_file(), Time.get_ticks_msec() - t0])
		return [])
	if err != OK:
		threads.erase(th)
		push_warning("WorldCache: could not start save thread: %s" % err)
		return
	_save_threads[p["scene"]] = th
	var tree := view.get_tree()
	var last_us := [Time.get_ticks_usec()]
	var pump := func() -> void:
		var t := Time.get_ticks_usec()
		if not background and not asked and not hurry and _flight_busy(view):
			last_us[0] = t
			return
		var budget := pump_budget_us(t - last_us[0], background)
		while th.is_alive() and Time.get_ticks_usec() - t < budget:
			RenderingServer.force_sync()
		last_us[0] = t
	tree.process_frame.connect(pump)
	while th.is_alive():
		await tree.process_frame
	tree.process_frame.disconnect(pump)
	if threads.has(th):
		threads.erase(th)
		th.wait_to_finish()
	if _save_threads.get(p["scene"]) == th:
		_save_threads.erase(p["scene"])
	MemoryLog.mark("cache save %s done" % name)
	_gc_superseded(p["scene"])
	# On the main thread: CacheStore's LRU state is not thread-safe.
	_invalidate_bytes()
	if dir_override.is_empty():
		CacheStore.reconcile_index()

## Place+preset+season combo of a world filename ("1_2_p3_s1" from
## "world_1_2_p3_s1_ab12cd34.scn" / ".ground" / ".scn.tmp.scn"), "" when
## the name is not a world file.
static func _combo_of(file_name: String) -> String:
	var n := file_name.get_file()
	if n.ends_with(".tmp.scn"):
		n = n.trim_suffix(".tmp.scn").trim_suffix(".scn")
	elif n.ends_with(".scn"):
		n = n.trim_suffix(".scn")
	elif n.ends_with(".ground"):
		n = n.trim_suffix(".ground")
	else:
		return ""
	var parts := n.split("_")
	if parts.size() != 6 or parts[0] != "world":
		return ""
	return "_".join(parts.slice(1, 5))

## Deletes every superseded same-combo file once `scene_path` has landed:
## older hash variants can never be the exact key load_world asks for, so
## they are dead weight. Files being saved or prefetched now are spared.
## Returns the number of files removed.
static func _gc_superseded(scene_path: String) -> int:
	var dir := scene_path.get_base_dir()
	var combo := _combo_of(scene_path)
	if combo.is_empty() or not DirAccess.dir_exists_absolute(dir):
		return 0
	var keep_stem := scene_path.get_basename()
	var removed := 0
	for f in DirAccess.get_files_at(dir):
		if f == scene_path.get_file() or _combo_of(f) != combo:
			continue
		var path := dir + "/" + f
		if f.ends_with(".tmp.scn"):
			var scene := path.trim_suffix(".tmp.scn")
			if not _save_in_progress(scene) and not _save_in_progress(path):
				DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
				removed += 1
		elif f.ends_with(".scn") or f.ends_with(".ground"):
			if path.get_basename() == keep_stem:
				continue  # the just-saved pair (scene skipped above, ground here)
			var paired := path.trim_suffix(".ground") + ".scn" if f.ends_with(".ground") else path
			if not _save_in_progress(paired) and not _save_in_progress(path) \
					and path != _prefetched and paired != _prefetched \
					and not path in _dropped and not paired in _dropped:
				DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
				removed += 1
	if removed > 0:
		print("WORLD CACHE gc: removed %d superseded file(s) for %s" % [removed, combo])
		_invalidate_bytes()
	return removed

## Removes interrupted-save debris no load can use: stale .tmp.scn files
## and .ground files whose .scn never landed. Unpaired .scn files stay
## (they still count in totals until the person clears them).
static func _sweep_orphans(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for f in DirAccess.get_files_at(dir):
		var path := dir + "/" + f
		if f.ends_with(".tmp.scn"):
			var scene := path.trim_suffix(".tmp.scn")
			if not _save_in_progress(scene) and not _save_in_progress(path):
				DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		elif f.ends_with(".ground"):
			var scene := path.trim_suffix(".ground") + ".scn"
			if not FileAccess.file_exists(scene) and not _save_in_progress(scene):
				DirAccess.remove_absolute(ProjectSettings.globalize_path(path))

## The world packed for saving, or null (cache off, or pack failed).
## Packing walks every node, so build_location runs it on the build
## thread while the world is still detached and pristine, not on the
## main thread before the view can show.
static func pack(world: Node3D) -> PackedScene:
	if not enabled() or world == null:
		return null
	_own(world, world)
	var ps := PackedScene.new()
	return ps if ps.pack(world) == OK else null

static func _own(n: Node, owner_node: Node) -> void:
	for c in n.get_children():
		c.owner = owner_node
		_own(c, owner_node)

## GroundTruth state (everything _init computes; the polygon/building
## arrays come back from `data`).
const GROUND_FIELDS := ["extent_m", "water_level_m", "surface_min", "surface_max",
	"datum_m", "_y_scale", "_surface", "_size", "_step_units", "_half_units", "_level", "steps"]

static func _ground_state(g: GroundTruth) -> Dictionary:
	var out := {}
	for k in GROUND_FIELDS:
		out[k] = g.get(k)
	out["shoreline"] = g.shoreline.state() if g.shoreline != null and g.shoreline.ready else {}
	out["shoreline_empty"] = g.shoreline != null and g.shoreline.empty()
	return out

static func _load_ground(path: String, data: LocationData) -> GroundTruth:
	return _ground_from_state(_read_ground_state(path), data)

static func _ground_from_state(state: Dictionary, data: LocationData) -> GroundTruth:
	if not state.has_all(GROUND_FIELDS) or not (state.get("shoreline") is Dictionary):
		return null
	var g := GroundTruth.new(null)
	for k in GROUND_FIELDS:
		g.set(k, state[k])
	g._buildings = data.buildings
	g.set_land(data.land_polygons)
	if not (state["shoreline"] as Dictionary).is_empty():
		g.shoreline = ShorelineModel.from_state(state["shoreline"])
		if g.shoreline == null:
			return null
	elif bool(state.get("shoreline_empty", false)):
		# Explicit absence is authoritative too: a cached dry valley must
		# not revert to the old below-global-datum flooding heuristic.
		g.shoreline = ShorelineModel.new()
	else:
		return null
	return g

static func _remove(p: Dictionary) -> void:
	_invalidate_bytes()
	for k in p:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(p[k]))

## Marks an entry used (eviction is oldest-modified first).
static func _touch(p: Dictionary) -> void:
	var f := FileAccess.open(p["ground"], FileAccess.READ_WRITE)
	if f != null and f.get_length() > 0:
		var b := f.get_8()
		f.seek(0)
		f.store_8(b)  # same byte back: refreshes the mtime only

## Filename prefix of every world saved for a place (any preset/season).
static func place_prefix(lat: float, lon: float) -> String:
	return "world_%d_%d_" % [CacheStore.quant(lat), CacheStore.quant(lon)]

## Bytes of one place's built worlds (.scn + .ground + stray .tmp.scn).
static func bytes_for_place(lat: float, lon: float) -> int:
	return int(bytes_by_place().get("%d_%d" % [CacheStore.quant(lat), CacheStore.quant(lon)], 0))

## One directory listing: "lat_q_lon_q" -> bytes of that place's worlds.
## Cached until the next save/remove invalidates it, so per-entry size
## lookups (History badges) do not relist the directory for every place.
static func bytes_by_place() -> Dictionary:
	var dir := base_dir()
	if _by_place_valid and _by_place_dir == dir:
		return _by_place_cache
	var out := {}
	if DirAccess.dir_exists_absolute(dir):
		for f in DirAccess.get_files_at(dir):
			if not f.begins_with("world_"):
				continue
			var parts := f.split("_")
			if parts.size() < 3:
				continue
			var pk := parts[1] + "_" + parts[2]
			out[pk] = int(out.get(pk, 0)) + _size(dir + "/" + f)
	_by_place_cache = out
	_by_place_dir = dir
	_by_place_valid = true
	return out

## Deletes one place's built worlds. Returns {"files", "bytes"}.
static func remove_for_place(lat: float, lon: float) -> Dictionary:
	var res := {"files": 0, "bytes": 0}
	var dir := base_dir()
	if not DirAccess.dir_exists_absolute(dir):
		return res
	var prefix := place_prefix(lat, lon)
	if _prefetched.begins_with(dir + "/" + prefix):
		_drop_prefetch()
	for f in DirAccess.get_files_at(dir):
		if f.begins_with(prefix):
			var path := dir + "/" + f
			res["bytes"] = int(res["bytes"]) + _size(path)
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
			res["files"] = int(res["files"]) + 1
	if int(res["files"]) > 0:
		_invalidate_bytes()
	return res

## A world for this place is being saved or prefetched right now, so its
## files must not be deleted from under the writer/loader.
static func is_place_busy(lat: float, lon: float) -> bool:
	var prefix := place_prefix(lat, lon)
	if _prefetched != "" and _prefetched.get_file().begins_with(prefix):
		return true
	for path in _save_threads.keys():
		if str(path).get_file().begins_with(prefix) and _save_in_progress(str(path)):
			return true
	return false

## Bytes the built worlds hold (cached; rescanned after a change).
static func total_bytes() -> int:
	if _bytes < 0:
		enforce_budget(1 << 62)
	return _bytes

## Explicit-only utility (tests, recounts): evicts the least recently
## used worlds until the directory fits max_bytes. With the default
## max_bytes it only recounts and evicts nothing — no caller applies a
## budget automatically any more. `keep_newest` spares the most recent
## world even when it alone is over an explicit max_bytes.
static func enforce_budget(max_bytes: int = -1, keep_newest: bool = true) -> int:
	if max_bytes < 0:
		max_bytes = 1 << 62
	var dir := base_dir()
	if not DirAccess.dir_exists_absolute(dir):
		_bytes = 0
		_by_place_cache = {}
		_by_place_dir = ""
		_by_place_valid = false
		return 0
	var entries: Array = []
	var total := 0
	for f in DirAccess.get_files_at(dir):
		if not f.ends_with(".scn") or f.ends_with(".tmp.scn"):
			continue
		var k := f.get_basename()
		var scene := dir + "/" + f
		var ground := dir + "/" + k + ".ground"
		var bytes := _size(scene) + _size(ground)
		total += bytes
		entries.append({"p": {"scene": scene, "ground": ground}, "bytes": bytes,
			"t": FileAccess.get_modified_time(ground if FileAccess.file_exists(ground) else scene)})
	_sweep_orphans(dir)
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["t"] < b["t"])
	if keep_newest and not entries.is_empty():
		entries.pop_back()
	var removed := 0
	for e in entries:
		if total <= max_bytes:
			break
		_remove(e["p"])
		total -= int(e["bytes"])
		removed += 1
	_bytes = total
	_by_place_cache = {}
	_by_place_dir = ""
	_by_place_valid = false
	return removed

static func _size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_length() if f != null else 0
