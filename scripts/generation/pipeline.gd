class_name GenerationPipeline
extends Node

## Staged, cancellable location-generation pipeline. Stage 0 fetches a
## real DEM mosaic (DemFetcher 3x3 z14, z12 fallback), else a deterministic
## procedural DEM; both normalise into the same LocationData (T1.3).
## Fetcher fallbacks log with print (a push_warning backtrace read as an
## engine error) and land in `degraded` -> LocationData.data_notes.

signal stage_changed(index: int, label: String, state: String)
signal progress_changed(fraction: float, label: String)
## Work done inside a stage (`done` of `total` units), for its loading row.
signal stage_progress(index: int, done: int, total: int)
## How long an overlapped layer's fetch really took, from its own start.
signal stage_took(index: int, seconds: float)
signal finished(data: LocationData)
signal cancelled
signal degraded_layer(layer: String)
## A layer arrived from a saved/reduced source: `detail` is its row text;
## when `partial` it is also noted degraded, after this signal.
signal layer_detail(layer: String, detail: String, partial: bool)
## Data as it stands after a stage, for the loading preview. Read-only.
signal stage_data(index: int, data: LocationData)

## One stage per live data source, named as the design system names
## them. The fetches all run at once, so every stage is in progress from
## the start and each finishes when its own layer lands, in any order.
## "Building the scene" follows the pipeline, in the threaded build.
const STAGES: Array[String] = [
	"Elevation",
	"Imagery",
	"Buildings & landmarks",
	"Weather",
]

var _cancelled := false
var _stages_left := 0
## False while a run's elevation stage is still landing: the ground
## build reads its near heights (not far rings/drapes), so it only waits
## for _near_elevation_landed.
var _elevation_landed := true
var _near_elevation_landed := true
var _ground_model_started := false
var _ground_model_helsinki := false
var _ground_model_national := ""
## Stage index -> its credit line, joined in stage order once all have
## landed (arrival order must not reorder the attribution).
var _credits := {}
const IMAGERY_CREDIT := "Imagery: Esri, Vantor, Earthstar Geographics"
const EOX_IMAGERY_CREDIT := "Imagery: EOxCloudless (EOX IT Services GmbH), Copernicus Sentinel data 2025"
const NASA_IMAGERY_CREDIT := "Imagery: NASA Blue Marble (GIBS)"

static func imagery_credit_for(data: LocationData) -> String:
	var providers: Array[String] = []
	if data.satellite_texture != null:
		var p := str(data.satellite_source.get("provider", SatelliteFetcher.PROVIDER_ESRI))
		if not providers.has(p):
			providers.append(p)
	for drape in data.far_drapes:
		if drape is Dictionary:
			var dp := str((drape as Dictionary).get("provider", SatelliteFetcher.PROVIDER_ESRI))
			if not providers.has(dp):
				providers.append(dp)
	var parts: Array[String] = []
	for p in providers:
		match p:
			SatelliteFetcher.PROVIDER_EOX:
				parts.append(EOX_IMAGERY_CREDIT)
			SatelliteFetcher.PROVIDER_NASA:
				parts.append(NASA_IMAGERY_CREDIT)
			_:
				parts.append(IMAGERY_CREDIT)
	var ortho := OrthoSource.credit(str(data.satellite_inner_source.get("src", "")))
	if ortho != "":
		parts.append(ortho)
	return " · ".join(parts)
var _sat_tiles := Vector2i.ZERO  # latest tile_progress (done, total)
var used_real_dem := false
## A/B switch (T1.3; the squash path is deleted in T3.1, contract §7 V1):
## while true, _fetch_dem/_apply_far restore the v1 adaptive squash
## (relief remapped to ~30 units around 3.0, water at -3.0) instead of
## true-metre heights. Default OFF: heights are source metres ASL.
var legacy_squash := false
var _fetcher: DemFetcher
var _dem_heights: PackedFloat32Array = PackedFloat32Array()
var _dem_done := false
var _far_fetcher: DemFetcher
var _ground_fetcher: HelsinkiDemFetcher
var _model_fetcher: GroundModelFetcher
var _ground_raster: Dictionary = {}
var _ground_done := false
## DemRelief's finer window (High / Ultra in the Helsinki model).
var _relief_fetcher: HelsinkiDemFetcher
var _relief_raster: Dictionary = {}
var _relief_done := true
var _far_heights_m: PackedFloat32Array = PackedFloat32Array()
var _far_done := false
## T3.7 far-field DEM rings + imagery drapes (FarFieldFetcher), started
## with the other fetches in run() and applied in stage 0 (_apply_far).
var _farfield: FarFieldFetcher
var _farfield_rings: Array = []
var _farfield_drapes: Array = []
var _farfield_done := true
## Budget for the far-field wait; layers still missing degrade to the
## z8 grid / colour ramp (register fallback order), never block.
const FARFIELD_WAIT_S := 45.0
var _dem_centre_m := 0.0
var _dem_vscale := 0.1
## A background run (the streamer's way ahead, set before run()): its
## worker tasks queue at low priority and its main-thread pumps stay small.
var background := false
## Fetch only (the streamer warming the caches for a stretch it will build
## later): every layer is fetched and cached, nothing is prepared to build
## (no world-cache prefetch, build prewarm or ground model).
var warm_only := false
var used_osm := false
var degraded: Array[String] = []
var _osm: OsmFetcher
## City registers (buildings, trees) where a city publishes them.
var _city: CityOpenData
var _city_credits: Array[String] = []
var _osm_buildings: Array = []
## Closure W2: the unfrozen OSM payload — §2.5 attributed road dicts plus
## the §2.6 extras — lands on LocationData in _await_osm. The v1 bare
## centreline arg on the frozen signal is ignored here (RoadBuilder's T4.4
## flip consumes the v2 shape; until then see LocationData.roads).
var _osm_roads_v2: Array = []
var _osm_land: Array = []
var _osm_landmarks: Array = []
var _osm_waterways: Array = []
var _osm_trees: Array = []
var _osm_barriers: Array = []
var _osm_done := false
## T5.4 far city ring query (FarCityFetcher): one cached Overpass call,
## overlapped with everything, awaited (bounded) after the OSM stage.
var _farcity: FarCityFetcher
var _farcity_landuse: Array = []
var _farcity_towers: Array = []
var _farcity_done := true
const FARCITY_WAIT_S := 30.0
## A background (streamed) run's map-data wait: the camera is moving
## toward the edge meanwhile (OsmFetcher.retry_budget_seconds is minutes).
const STREAM_OSM_WAIT_S := 30.0
## The same wait once the vector-map tier (OsmFetcher.has_omt) has the
## stretch's water, buildings and roads in hand: Overpass gets a short
## head start, then the stretch builds on the vector map.
const STREAM_OMT_WAIT_S := 8.0
## A fetch-ahead (warm_only) run's map-data wait: no camera waits on it,
## and an answer given up on is never cached (OsmFetcher.give_up), so the
## stretch it was fetched for asked for its map all over again.
const WARM_OSM_WAIT_S := 60.0
const WARM_FARCITY_MIN_S := 10.0
## A late streamed run (`hurry`) holds this long for the layers around
## the detailed one (the ring's far roads, bridge outlines, POIs, the far
## city, the sharper inner mosaic), then builds without them; the
## fetch-ahead of the next stretch fills their caches.
const HURRY_EXTRAS_S := 4.0
## On a live streamed run, cap how long to wait for non-essential OSM extras
## (ring, bridges, POIs) after the detailed layer has landed.
const STREAM_EXTRAS_WAIT_S := 2.0
const HURRY_OSM_EXTRAS_S := 1.0
## On a live streamed run, how long to wait for the sharper inner mosaic once
## the main satellite mosaic is in hand (the ortho finishes caching in background).
const STREAM_INNER_WAIT_S := 3.0
## On a live streamed run that carries the previous centre's far city as a
## fallback, how long to wait for a fresh far-city query once map + registers
## have landed before reusing the remapped far city.
const STREAM_FARCITY_FALLBACK_S := 1.5
## Optional fallback far city from the live streamed world:
## {"landuse": Array, "towers": Array, "offset": Vector2}.
var fallback_far_city: Dictionary = {}
## Set by WorldStreamer while the camera is about to run out of ground.
var hurry := false
## When true (the live app), places without an explicit season/date in `view`
## build in the place's real current season instead of hardcoded Summer.
var default_live_season := false
## Seconds from the run's start to each step landing (stream.log).
var timings := {}
var _climate: ClimateFetcher
var _climate_data: Dictionary = {}
var _climate_done := true
var _fetch_started_msec := 0
var _sat_took := 0.0  # seconds from run start to the mosaic settling
var _climate_took := 0.0
## CHELSA reads are three ~2–3 s round trips cold, overlapped with the
## other fetches; past ClimateFetcher.CHELSA_BUDGET_S the ERA5 fallback
## takes the rest of this wait. Cached revisits read one JSON.
const CLIMATE_WAIT_S := 25.0
var _sat: SatelliteFetcher
var _landcover: LandcoverFetcher
var _landcover_done := true
var _landcover_image: Image = null
var _canopy_image: Image = null
var _hsy_cover_image: Image = null
## The optional rasters overlap other fetches and never extend Imagery
## beyond this many seconds from the start of a place.
const LANDCOVER_WAIT_S := 45.0
## A streamed build's land-cover wait, from the run's start: whatever
## layers landed by then are used, the rest go without (WorldCover, OSM).
const STREAM_LANDCOVER_WAIT_S := 15.0
var _sat_texture: Texture2D
var _sat_image: Image
var _sat_origin := Vector2.ZERO
var _sat_zoom := 16
var _sat_done := false
## The sharper inner mosaic: a city orthophoto, else desktop Ultra's z18.
var _inner: InnerImagery
var used_satellite := false
## GroundTruth built on WorkerThreadPool as soon as DEM + OSM are in
## (it reads nothing the far-city and climate stages write), so its
## seconds overlap those waits instead of opening the world build.
var _ground_task := -1
## BuildPrewarm on WorkerThreadPool during the fetch (skipped when a
## cached world is on its way); waited for before `finished`.
var _prewarm_task := -1
var _ground_data: LocationData = null
var _ground: GroundTruth = null
var _ground_abort: BuildAbort = null
var _promoted := false
var _warm_landed := false
var _run_preset := RenderSettings.Preset.HIGH

func _ready() -> void:
	_fetcher = DemFetcher.new()
	add_child(_fetcher)
	_fetcher.succeeded.connect(func(h: PackedFloat32Array, _g: int) -> void:
		_dem_heights = h
		_dem_done = true)
	_fetcher.failed.connect(func(reason: String) -> void:
		print("DEM fetch failed, using procedural fallback: %s" % reason)
		_dem_done = true)
	_ground_fetcher = HelsinkiDemFetcher.new()
	add_child(_ground_fetcher)
	_ground_fetcher.finished.connect(func(raster: Dictionary) -> void:
		_ground_raster = raster
		_ground_done = true)
	_relief_fetcher = HelsinkiDemFetcher.new()
	_relief_fetcher.half_m = DemRelief.HALF_M
	_relief_fetcher.cells = DemRelief.CELLS
	_relief_fetcher.variant = DemRelief.VARIANT
	_relief_fetcher.max_missing = DemRelief.MAX_MISSING
	add_child(_relief_fetcher)
	_relief_fetcher.finished.connect(func(raster: Dictionary) -> void:
		_relief_raster = raster
		_relief_done = true)
	_model_fetcher = GroundModelFetcher.new()
	add_child(_model_fetcher)
	_model_fetcher.finished.connect(func(raster: Dictionary) -> void:
		_ground_raster = raster
		_ground_done = true)
	_far_fetcher = DemFetcher.new()
	add_child(_far_fetcher)
	_far_fetcher.succeeded.connect(func(h: PackedFloat32Array, _g: int) -> void:
		_far_heights_m = h
		_far_done = true)
	_far_fetcher.failed.connect(func(reason: String) -> void:
		print("Far DEM fetch failed, using procedural backdrop: %s" % reason)
		_far_done = true)
	_farfield = FarFieldFetcher.new()
	add_child(_farfield)
	_farfield.finished.connect(func(rings: Array, drapes: Array) -> void:
		_farfield_rings = rings
		_farfield_drapes = drapes
		_farfield_done = true)
	_osm = OsmFetcher.new()
	add_child(_osm)
	_city = CityOpenData.new()
	add_child(_city)
	_osm.succeeded.connect(func(b: Array, _r: Array, l: Array, lm: Array) -> void:
		_osm_buildings = b
		_osm_land = l
		_osm_landmarks = lm
		_osm_done = true)
	_osm.fallback_used.connect(func(detail: String, partial: bool) -> void:
		layer_detail.emit("map", detail, partial)
		if partial:
			_note("map"))
	_osm.succeeded_v2.connect(func(r2: Array, w: Array, t: Array, br: Array) -> void:
		_osm_roads_v2 = r2
		_osm_waterways = w
		_osm_trees = t
		_osm_barriers = br)
	_osm.failed.connect(func(reason: String) -> void:
		print("OSM fetch failed, using procedural dressing: %s" % reason)
		if DataNotes.osm_outage(reason):
			_note("map")
		_osm_done = true)
	_climate = ClimateFetcher.new()
	add_child(_climate)
	_climate.finished.connect(func(c: Dictionary) -> void:
		_climate_data = c
		_climate_took = (Time.get_ticks_msec() - _fetch_started_msec) / 1000.0
		_climate_done = true)
	_farcity = FarCityFetcher.new()
	add_child(_farcity)
	_farcity.finished.connect(func(lu: Array, tw: Array) -> void:
		_farcity_landuse = lu
		_farcity_towers = tw
		_farcity_done = true)
	_landcover = LandcoverFetcher.new()
	add_child(_landcover)
	_landcover.layer_finished.connect(func(kind: String, image: Image) -> void:
		if kind == "landcover":
			_landcover_image = image
		elif kind == "canopy":
			_canopy_image = image
		elif kind == "hsy_cover":
			_hsy_cover_image = image)
	_landcover.finished.connect(func(_cover: Image, _canopy: Image) -> void:
		_landcover_done = true)
	_sat = SatelliteFetcher.new()
	add_child(_sat)
	_sat.succeeded.connect(func(tex: Texture2D, img: Image, origin: Vector2, zoom: int) -> void:
		_sat_texture = tex
		_sat_image = img
		_sat_origin = origin
		_sat_zoom = zoom
		_sat_took = (Time.get_ticks_msec() - _fetch_started_msec) / 1000.0
		_sat_done = true)
	_sat.tile_progress.connect(func(done: int, total: int) -> void:
		_sat_tiles = Vector2i(done, total)
		stage_progress.emit(1, done, total))
	_sat.failed.connect(func(reason: String) -> void:
		print("Satellite fetch failed, using colour dressing: %s" % reason)
		_sat_done = true)
	_inner = InnerImagery.new()
	add_child(_inner)

func _note(layer: String) -> void:
	if not degraded.has(layer):
		degraded.append(layer)
		degraded_layer.emit(layer)

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		# Both tasks may wait on main-thread render flushes (the prewarm's
		# texture saves): serve them while waiting, or freeing a pipeline
		# mid-run (a cancelled streamed build) deadlocks.
		for task in [_ground_task, _prewarm_task]:
			while task >= 0 and not WorkerThreadPool.is_task_completed(task):
				RenderingServer.force_sync()
				OS.delay_msec(1)
		_join_ground()
		_join_prewarm()

func _join_prewarm() -> void:
	if _prewarm_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_prewarm_task)
		_prewarm_task = -1

func _join_ground() -> void:
	if _ground_task >= 0:
		FrameTask.join_pumped(_ground_task)
		_ground_task = -1

var _ground_ms := {}

## The GroundTruth built early for `data`, waiting (frame by frame) for
## the task if it is still running; null when none was built for it.
func ground_for(data: LocationData) -> GroundTruth:
	if data != _ground_data:
		return null
	while _ground_task >= 0 and not WorkerThreadPool.is_task_completed(_ground_task):
		await get_tree().process_frame
	_join_ground()
	_mark("ground")
	timings["ground ms"] = _ground_ms
	var g := _ground
	_ground = null
	_ground_data = null
	return g

func _start_ground(data: LocationData) -> void:
	_join_ground()
	_ground = null
	_ground_data = data
	_ground_abort = BuildAbort.new()
	var ground_abort := _ground_abort
	_ground_ms = {}
	var ms := _ground_ms  # written by the task alone, read once it is joined
	var build := func() -> void:
		var t := Time.get_ticks_msec()
		var lap := func(what: String) -> void:
			ms[what] = Time.get_ticks_msec() - t
			t = Time.get_ticks_msec()
		CoastalDem.correct(data)
		lap.call("coastal")
		HelsinkiDem.apply(data)
		lap.call("hki dem")
		GroundModel.apply(data)
		lap.call("model")
		_ground = GroundTruth.new(data, ground_abort)
		lap.call("truth")
	_ground_task = WorkerThreadPool.add_task(build, not background, "GroundTruth")

func _mark(what: String) -> void:
	timings[what] = snappedf((Time.get_ticks_msec() - _fetch_started_msec) / 1000.0, 0.1)

## A background run starts its fetchers a frame apart: each reads its
## cache and decodes a little on the main thread, ~30 ms all in one frame.
## True when the run was cancelled meanwhile (it has said so).
func _spread() -> bool:
	if not background:
		return false
	await get_tree().process_frame
	if _cancelled:
		cancelled.emit()
		return true
	return false

## Main-thread share a frame for a prefetched world loading meanwhile.
func _load_pump_us() -> int:
	return WorldCache.BG_LOAD_PUMP_US if background else WorldCache.LOAD_PUMP_US

func cancel() -> void:
	_cancelled = true
	if not warm_only:
		PostpassGate.release_low()
	if _ground_abort != null:
		_ground_abort.requested = true
	for f: Object in [_osm, _farcity, _city, _climate, _landcover]:
		if f != null:
			f.cancel()

## Promotes an in-flight warm_only fetch-ahead pipeline to a live streamed run
## so WorldStreamer adopts its network progress instead of re-fetching.
func promote_to_live(fallback_far: Dictionary = {}) -> bool:
	if _cancelled or not warm_only or _warm_landed:
		return false
	warm_only = false
	_promoted = true
	fallback_far_city = fallback_far
	set_meta(PostpassGate.LOW_META, false)
	PostpassGate.hold_low()
	PostpassGate.promote_subtree(self)
	if _osm != null:
		_osm.cache_parsed = false
	if _farcity != null:
		_farcity.warm_only = false
	if _prewarm_task < 0:
		var preset := _run_preset
		_prewarm_task = WorkerThreadPool.add_task(func() -> void: BuildPrewarm.run(preset), false, "BuildPrewarm")
	return true

## Frees a finished streamed pipeline immediately unless an optional layer
## (_inner orthophoto or _farcity) broke out early and is still downloading
## into the disk cache; in that case drops heavy data and waits (bounded)
## before freeing so the in-flight response reaches user://cache.
func retire_when_settled(max_s: float = 25.0) -> void:
	if _cancelled or ((_inner == null or _inner.done) and _farcity_done) or not is_inside_tree():
		queue_free()
		return
	if _inner != null:
		_inner.set_textures(false)
	set_meta(PostpassGate.LOW_META, true)
	_sat_texture = null
	_sat_image = null
	_landcover_image = null
	_canopy_image = null
	_hsy_cover_image = null
	_osm_buildings = []
	_osm_roads_v2 = []
	_osm_land = []
	_farfield_rings = []
	_farfield_drapes = []
	var waited := 0.0
	while is_inside_tree() and not _cancelled and waited < max_s \
			and not ((_inner == null or _inner.done) and _farcity_done):
		await get_tree().create_timer(0.25).timeout
		waited += 0.25
	if is_instance_valid(self):
		cancel()
		queue_free()

## `focus`: the landmark the viewer came to see (LandmarkVisit site);
## the view aims at it (LocationData.focus). `view`: a saved camera or
## shared link (ViewLink.to_view) that reopens instead of the opening
## view, and sets the season the world is built in.
func run(lat: float, lon: float, place_name_override: String = "",
		quality_preset: int = RenderSettings.Preset.HIGH, focus: Dictionary = {},
		view: Dictionary = {}) -> void:
	_cancelled = false
	_promoted = false
	_warm_landed = false
	_run_preset = quality_preset
	var data := LocationData.new()
	data.focus = focus
	# A quick-pick preset's pin opens on its curated view, whichever
	# screen (picker, History, Retry, search) started the run.
	if not view.is_empty():
		data.view = view
		if view.has("season"):
			data.season = LocationData.clamp_season(int(view["season"]))
		elif view.has("date"):
			data.season = ViewLink.season_for_date(view["date"], lat)
		elif default_live_season:
			data.season = ViewLink.season_for_date(ViewConditions.place_today_at(lat, lon), lat)
	else:
		if focus.is_empty():
			data.view = PresetViews.for_pin(lat, lon)
		if default_live_season:
			data.season = ViewLink.season_for_date(ViewConditions.place_today_at(lat, lon), lat)
	# The preset sizes the DEM grids before any fetch, so Fast really
	# downloads/builds less and High really samples finer terrain.
	RenderSettings.apply_preset(data, quality_preset)
	data.latitude = lat
	data.longitude = lon
	data.place_name = place_name_override if place_name_override != "" \
		else LocationData.known_place(lat, lon)
	var landmark := LocationData.landmark_entry(lat, lon, data.place_name)
	data.landmark_type = str(landmark.get("type", "none")) if not landmark.is_empty() else "none"
	data.has_landmark_site = not landmark.is_empty()
	if data.has_landmark_site:
		data.landmark_lat = float(landmark["lat"])
		data.landmark_lon = float(landmark["lon"])
	data.seed_value = int(abs(sin(lat * 12.9898 + lon * 78.233) * 43758.5453)) % 100000
	_sat.textures = not warm_only
	_inner.set_textures(not warm_only)
	_farfield.textures = not warm_only
	# A streamed stretch has no world on disk to load (WorldCache.pack_wanted).
	if not warm_only and (background or not WorldCache.prefetch(lat, lon, data.quality_preset, data.season)):
		# Previous prewarm may hold the pool: wait by frames, never a blocking join.
		while _prewarm_task >= 0 and not WorkerThreadPool.is_task_completed(_prewarm_task):
			WorldCache.pump_prefetch(_load_pump_us())
			await get_tree().process_frame
		_join_prewarm()
		var preset := data.quality_preset
		_prewarm_task = WorkerThreadPool.add_task(func() -> void: BuildPrewarm.run(preset),
			not background, "BuildPrewarm")
	# Start OSM fetch now so it overlaps the staged timers below.
	degraded.clear()
	used_osm = false
	_osm_done = false
	_osm_buildings = []
	_osm_roads_v2 = []
	_osm_land = []
	_osm_landmarks = []
	_osm_waterways = []
	_osm_trees = []
	_osm_barriers = []
	_fetch_started_msec = Time.get_ticks_msec()
	timings = {}
	set_meta(PostpassGate.LOW_META, warm_only)
	if not warm_only:
		PostpassGate.hold_low()  # released once its layers are in (_await_far_city)
	_farcity.coarse = background
	_farcity.warm_only = warm_only
	_sat_took = 0.0
	_climate_took = 0.0
	_osm.cache_parsed = warm_only
	_osm.fetch(lat, lon, RenderSettings.Preset.HIGH, data.quality_preset > RenderSettings.Preset.FAST)
	_city.offline = _osm.offline_mode
	_city_credits = []
	_city.fetch(lat, lon)
	if await _spread():
		return
	_farcity_done = false
	_farcity_landuse = []
	_farcity_towers = []
	_farcity.fetch(lat, lon)
	_climate_done = false
	_climate_data = {}
	_climate.fetch(lat, lon)
	_landcover_image = null
	_canopy_image = null
	_hsy_cover_image = null
	_landcover_done = quality_preset <= RenderSettings.Preset.FAST
	if not _landcover_done:
		_landcover.fetch(lat, lon, CityDetail.boosted(quality_preset, lat, lon))
	# Satellite drape overlaps the stages too; Fast skips it (the
	# vertex-colour dressing is its whole point: less data, less time).
	# Higher presets fetch finer mosaics (T2.2: z16s3 Balanced, z17s7
	# High, z18s13 Ultra) over the same ground window.
	if await _spread():
		return
	used_satellite = false
	_sat_done = false
	_sat_tiles = Vector2i.ZERO
	_sat_texture = null
	_sat_image = null
	if quality_preset > RenderSettings.Preset.FAST:
		_sat.fetch(lat, lon, RenderSettings.satellite_zoom_for(quality_preset),
			RenderSettings.satellite_span_for(quality_preset, lat))
	else:
		_sat_done = true
	_inner.set_offline(_osm.offline_mode)
	_inner.fetch(lat, lon, quality_preset)
	# Far backdrop fetch overlaps everything else; converted in stage 0
	# once the detailed centre/scale are known.
	if await _spread():
		return
	_far_done = false
	_far_heights_m = PackedFloat32Array()
	_far_fetcher.fetch_far(lat, lon, data.far_grid_size)
	# T3.7 far-field rings/drapes (drapes skipped on Fast, like the
	# near drape); also overlapped, applied in stage 0.
	if await _spread():
		return
	_farfield_done = false
	_farfield_rings = []
	_farfield_drapes = []
	_farfield.fetch(lat, lon, quality_preset > RenderSettings.Preset.FAST)

	# Start bare-earth elevation model fetch now alongside Terrarium DEM so
	# national/Helsinki DEM downloads never serialize behind Terrarium.
	_ground_model_started = false
	_ground_model_helsinki = false
	_ground_model_national = ""
	if not legacy_squash:
		_ground_model_helsinki = HelsinkiDem.covers(lat, lon) \
			and not HelsinkiDemFetcher.known_miss(lat, lon)
		_ground_model_national = "" if _ground_model_helsinki else GroundModel.source_for(lat, lon)
		if _ground_model_helsinki or not _ground_model_national.is_empty():
			_ground_model_started = true
			_ground_done = false
			_ground_raster = {}
			var relief := _ground_model_helsinki and CityDetail.for_data(data)
			_relief_done = not relief
			_relief_raster = {}
			if _ground_model_helsinki:
				_ground_fetcher.fetch(lat, lon)
				if relief:
					_relief_fetcher.fetch(lat, lon)
			else:
				_model_fetcher.fetch(_ground_model_national, lat, lon)
	# Every layer is on its way: all rows start now, and each stage waits
	# for its own layer alongside the others (not awaited one by one).
	_credits.clear()
	_elevation_landed = false
	_near_elevation_landed = false
	_stages_left = STAGES.size()
	for i in STAGES.size():
		stage_changed.emit(i, STAGES[i], "in_progress")
	# One frame so the loading screen draws the stages; no fixed pause
	# (T7.5: real work only, no fake timers).
	await get_tree().process_frame
	if _cancelled:
		cancelled.emit()
		return
	for i in STAGES.size():
		_run_stage(i, data)
	while _stages_left > 0:
		WorldCache.pump_prefetch(_load_pump_us())  # the cached world loads meanwhile
		await get_tree().process_frame
	if _cancelled:
		cancelled.emit()
		return
	if _promoted:
		if data.quality_preset > RenderSettings.Preset.FAST and not used_satellite:
			_sat.textures = true
			_inner.set_textures(true)
			_sat_done = false
			_sat_texture = null
			_sat_image = null
			_sat.fetch(data.latitude, data.longitude, RenderSettings.satellite_zoom_for(data.quality_preset),
				RenderSettings.satellite_span_for(data.quality_preset, data.latitude))
			_inner.fetch(data.latitude, data.longitude, data.quality_preset)
			await _await_satellite(data)
		if used_real_dem and not legacy_squash and data.dem_rings.is_empty():
			_farfield.textures = true
			_farfield_done = false
			_farfield_rings = []
			_farfield_drapes = []
			_farfield.fetch(data.latitude, data.longitude, data.quality_preset > RenderSettings.Preset.FAST)
			await _apply_far_field(data)
		if _ground_task < 0 and _ground == null and not _cancelled:
			_start_ground(data)
		if _cancelled:
			cancelled.emit()
			return
	# T3.7: credit whichever imagery providers actually landed.
	if used_satellite or not data.far_drapes.is_empty():
		var ic := imagery_credit_for(data)
		if ic != "":
			_credits[1] = ic
	data.attribution = PipelineData.build_attribution(data, STAGES.size(), _credits,
		_city_credits, _landcover.canopy_source)

	# The prewarm must be done before the build thread reads those caches;
	# waited frame by frame (its TerrainTextures save needs main flushes).
	_mark("stages")
	while _prewarm_task >= 0 and not WorkerThreadPool.is_task_completed(_prewarm_task):
		WorldCache.pump_prefetch(_load_pump_us())
		await get_tree().process_frame
	_join_prewarm()
	_mark("prewarm")
	if _cancelled:
		cancelled.emit()
		return
	_warm_landed = true
	if not warm_only:
		PostpassGate.release_low()
	progress_changed.emit(1.0, "Done")
	data.data_notes = DataNotes.describe(degraded, data.quality_preset > RenderSettings.Preset.FAST)
	finished.emit(data)

## One stage, started by run() beside the others: waits for its layer,
## lands it on `data` and finishes its row, however long the rest take.
func _run_stage(i: int, data: LocationData) -> void:
	match i:
		0:
			await _fetch_dem(data)
			_elevation_landed = true
		1:
			await _await_satellite(data)
		2:
			await _await_osm(data)
		3:
			await _await_climate(data)
	if not _cancelled:
		stage_data.emit(i, data)
		if i == 1 and _sat_took > 0.0:
			stage_took.emit(i, _sat_took)
		elif i == 2:
			# Map data and the far-city query both started with the run.
			stage_took.emit(i, (Time.get_ticks_msec() - _fetch_started_msec) / 1000.0)
		elif i == 3 and _climate_took > 0.0:
			stage_took.emit(i, _climate_took)
		stage_changed.emit(i, STAGES[i], "done")
	_stages_left -= 1

## Pure vertical conversion (T1.3); see DemConversion.convert_dem_heights.
static func convert_dem_heights(raw_metres: PackedFloat32Array, grid: int,
		use_legacy_squash: bool) -> Dictionary:
	return DemConversion.convert_dem_heights(raw_metres, grid, use_legacy_squash)

func _fetch_dem(data: LocationData) -> void:
	used_real_dem = false
	_dem_done = false
	_dem_heights = PackedFloat32Array()
	_fetcher.fetch(data.latitude, data.longitude, data.grid_size)
	var waited := 0.0
	while not _dem_done and waited < 16.0 and not _cancelled:
		await get_tree().process_frame
		waited += get_process_delta_time()
	if _dem_heights.size() == data.grid_size * data.grid_size:
		used_real_dem = true
		data.dem_source = _fetcher.dem_source
		_credits[0] = "Elevation: AWS Terrain Tiles — EU-DEM / Copernicus, USGS 3DEP, SRTM and other sources (see docs/data-source-register.md)"
		var conv := convert_dem_heights(_dem_heights, data.grid_size, legacy_squash)
		data.heights = conv["heights"]
		data.centre_elevation_m = conv["centre_elevation_m"]
		data.relief_metres = conv["relief_metres"]
		data.water_level = conv["water_level"]
		_dem_centre_m = conv["centre_elevation_m"]
		_dem_vscale = conv["legacy_vscale"]
		await _fetch_ground_model(data)
	else:
		data.dem_source = {"source_zoom": 0, "procedural": true}
		_note("elevation")
		_build_dem(data)
	_near_elevation_landed = true
	await _apply_far(data)

## Where a bare-earth elevation model covers the place it replaces the
## Terrarium heights: the City of Helsinki's (HelsinkiDem), or a national
## one (GroundModel: Japan, France, the Netherlands). The raster waits on
## `data` until the ground build applies it, and dem_source records it
## for the world key.
func _fetch_ground_model(data: LocationData) -> void:
	data.ground_model = {}
	data.ground_detail = {}
	if legacy_squash:
		return
	var helsinki := _ground_model_helsinki if _ground_model_started else (HelsinkiDem.covers(data.latitude, data.longitude) \
		and not HelsinkiDemFetcher.known_miss(data.latitude, data.longitude))
	var national := _ground_model_national if _ground_model_started else ("" if helsinki else GroundModel.source_for(data.latitude, data.longitude))
	if not helsinki and national.is_empty():
		return
	if not _ground_model_started:
		_ground_done = false
		_ground_raster = {}
		var relief := helsinki and CityDetail.for_data(data)
		_relief_done = not relief
		_relief_raster = {}
		if helsinki:
			_ground_fetcher.fetch(data.latitude, data.longitude)
			if relief:
				_relief_fetcher.fetch(data.latitude, data.longitude)
		else:
			_model_fetcher.fetch(national, data.latitude, data.longitude)
	var waited := 0.0
	var limit := HelsinkiDemFetcher.TIMEOUT_S if helsinki else GroundModelFetcher.timeout_for(national)
	while not _ground_done and waited < limit and not _cancelled:
		await get_tree().process_frame
		waited += get_process_delta_time()
	if _ground_raster.is_empty():
		# A window the bare-earth model does not cover well enough (past a
		# border, mostly sea) keeps the Terrarium heights: real elevation,
		# not an outage. Only a failed or timed-out fetch is one.
		if not _ground_done or (_ground_fetcher.outage if helsinki else _model_fetcher.outage):
			_note("elevation")
		return
	data.ground_model = _ground_raster
	data.dem_source["ground_model"] = "helsinki_2021_1m" if helsinki else national
	while not _relief_done and waited < limit and not _cancelled:
		await get_tree().process_frame
		waited += get_process_delta_time()
	if not _relief_raster.is_empty():
		data.ground_detail = _relief_raster
		data.dem_source["ground_detail"] = DemRelief.SOURCE
	_credits[0] = HelsinkiDem.CREDIT if helsinki else GroundModel.SOURCES[national]

func _apply_far(data: LocationData) -> void:
	var waited := 0.0
	while not _far_done and waited < 12.0 and not _cancelled:
		await get_tree().process_frame
		waited += get_process_delta_time()
	var grid := data.far_grid_size
	# True metre span of the z8 far tile (contract §2.2), the span the
	# far rings already use (T7.0 metre cutover).
	data.far_extent_m = FarTerrainBuilder.far_span_m(data)
	if used_real_dem and _far_heights_m.size() == grid * grid:
		data.far_centre_frac = _far_fetcher.far_centre_frac
		if legacy_squash:
			data.far_heights.resize(_far_heights_m.size())
			for idx in _far_heights_m.size():
				data.far_heights[idx] = (_far_heights_m[idx] - _dem_centre_m) * _dem_vscale + 3.0
		else:
			data.far_heights = _far_heights_m.duplicate()
	else:
		_build_far_procedural(data)
	await _apply_far_field(data)

## T3.7: waits (bounded, cancellable) for the far-field fetch started in
## run() and lands its layers on LocationData. Real DEM only, and not
## under legacy_squash (rings are true metres): a procedural near grid
## must not meet real far geometry.
func _apply_far_field(data: LocationData) -> void:
	if _farfield.is_busy():
		var waited := 0.0
		while not _farfield_done and waited < FARFIELD_WAIT_S and not _cancelled:
			await get_tree().process_frame
			waited += get_process_delta_time()
	if not _farfield_done:
		print("Far-field fetch over budget, using z8 far grid + colour ramp")
		return
	if not used_real_dem or legacy_squash:
		return
	data.dem_rings = _farfield_rings
	data.far_drapes = _farfield_drapes
	data.far_water_mask = _farfield.water_mask
	if not warm_only:
		print("FAR-FIELD fetch: %s rings=%d drapes=%d water=%s" % [str(_farfield.timings),
			data.dem_rings.size(), data.far_drapes.size(), not data.far_water_mask.is_empty()])

func _build_far_procedural(data: LocationData) -> void:
	PipelineData.build_far_procedural(data)

func _await_satellite(data: LocationData) -> void:
	# Wait budget scales with mosaic size (9/49/169 tiles); cancel still
	# interrupts. Fits the §3.1 tier budgets (High ≤75 s, Ultra ≤150 s).
	var budget := clampf(12.0 + float(_sat.pending_tile_count()) * 0.6, 20.0, 120.0)
	var waited := 0.0
	var inner_held := 0.0  # with the main mosaic in hand, the inner one still out
	# Tiles already settled while the earlier stage ran (cache hits).
	if not _sat_done:
		stage_progress.emit(1, _sat_tiles.x, maxi(_sat_tiles.y, _sat.pending_tile_count()))
	while not (_sat_done and _inner.done) and waited < budget and not _cancelled:
		await get_tree().process_frame
		waited += get_process_delta_time()
		if _sat_done and not timings.has("satellite"):
			_mark("satellite")
		if _inner.done and not timings.has("inner imagery"):
			_mark("inner imagery")
		inner_held = inner_held + get_process_delta_time() if _sat_done and not _inner.done else 0.0
		var inner_cap := HURRY_EXTRAS_S if hurry else (STREAM_INNER_WAIT_S if background and not warm_only else INF)
		if inner_held >= inner_cap:
			print("Streamed build: ground photo without waiting for the sharper inner mosaic (%.1f s)" % inner_held)
			break
	if _sat_texture == null and data.quality_preset > RenderSettings.Preset.FAST:
		_note("imagery")
	if _sat_texture != null:
		used_satellite = true
		data.satellite_texture = _sat_texture
		data.satellite_image = _sat_image
		data.satellite_origin_px = _sat_origin
		data.satellite_zoom = _sat_zoom
		data.satellite_source = _sat.satellite_source
		data.satellite_metres_per_px = float(data.satellite_source.get("metres_per_px", 0.0))
		_inner.land(data)
		_credits[1] = imagery_credit_for(data)
	var cover_wait := STREAM_LANDCOVER_WAIT_S if background and not warm_only else LANDCOVER_WAIT_S
	while not _landcover_done and not _cancelled \
			and Time.get_ticks_msec() - _fetch_started_msec < int(cover_wait * 1000.0):
		await get_tree().process_frame
	if not _landcover_done:
		print("Land cover over its wait (%d s): the layers in hand only" % int(cover_wait))
		_landcover.cancel()
		_landcover_done = true
	_mark("landcover")
	data.landcover_image = _landcover_image
	data.canopy_image = _canopy_image
	data.hsy_cover_image = _hsy_cover_image

static func rank_landmarks(cands: Array) -> Array:
	return PipelineData.rank_landmarks(cands)

## Whether the run's map data came from the network or a copy of this
## spot on disk: not the vector map or a neighbour's copy (both noted as
## partial), which leave nothing on disk for the stretch itself.
func map_landed() -> bool:
	return used_osm and not _osm.used_omt and not degraded.has("map")

## Seconds a run waits on the network for its map data.
static func osm_wait_s(bg: bool, warm: bool) -> float:
	return (WARM_OSM_WAIT_S if warm else STREAM_OSM_WAIT_S) if bg else OsmFetcher.retry_budget_seconds()

func _await_osm(data: LocationData) -> void:
	# OsmFetcher retries across Overpass endpoints; this wait must
	# outlast the whole chain or a rescued fetch is dropped.
	var waited := 0.0
	var held := 0.0  # with the detailed layer in hand, the rest still out
	var budget := osm_wait_s(background, warm_only)
	while not _osm_done and waited < budget and not _cancelled:
		if background and not warm_only and waited >= STREAM_OMT_WAIT_S and _osm.has_omt():
			break
		await get_tree().process_frame
		waited += get_process_delta_time()
		held = held + get_process_delta_time() if _osm.waiting_on_extras() else 0.0
		var extras_cap := HURRY_OSM_EXTRAS_S if hurry else (STREAM_EXTRAS_WAIT_S if background and not warm_only else INF)
		if held >= extras_cap:
			print("Streamed build: map data without waiting for ring, bridge outlines and POIs (%.1f s)" % held)
			_osm.settle()
	if not _osm_done and background and not _cancelled:
		# The way ahead cannot wait minutes on a slow Overpass: a saved
		# copy, the vector map, or the stretch goes on without map data.
		_osm.give_up("map data over the streamed wait (%d s)" % int(waited))
		waited = 0.0
		while not _osm_done and waited < 10.0 and not _cancelled:
			await get_tree().process_frame  # a nearby copy still parses
			waited += get_process_delta_time()
	if not _osm_done:
		_note("map")
	_mark("map")
	if PipelineData.apply_osm_layers(data, _osm, _osm_buildings, _osm_roads_v2, _osm_land,
			_osm_waterways, _osm_trees, _osm_barriers, _osm_landmarks, warm_only):
		used_osm = true
		_credits[2] = "Map data: © OpenStreetMap contributors" + (" · © OpenMapTiles" if _osm.used_omt else "")
	# The ground build reads only the near elevation heights + ground_model,
	# not the far-field rings/drapes, so it overlaps _apply_far and _await_far_city.
	while not _near_elevation_landed and not _cancelled:
		await get_tree().process_frame
	if _cancelled:
		return
	# City registers fill the map's buildings and trees before the ground
	# build reads them.
	if used_osm:
		_city_credits = await _city.land(data,
			CityOpenData.STREAM_LAND_WAIT_S if background else CityOpenData.LAND_WAIT_S, not warm_only)
		if _cancelled:
			return
	_mark("registers")
	if not warm_only:
		while _ground_task >= 0 and not WorkerThreadPool.is_task_completed(_ground_task):
			await get_tree().process_frame
		_start_ground(data)
	await _await_far_city(data)
	_mark("far city")

## Climate normals, CHELSA or ERA5 (bounded wait; absent → latitude fallbacks).
func _await_climate(data: LocationData) -> void:
	var waited := 0.0
	while not _climate_done and waited < CLIMATE_WAIT_S and not _cancelled:
		await get_tree().process_frame
		waited += get_process_delta_time()
	if _climate_data.is_empty():
		print("Climate (CHELSA, ERA5) unavailable; latitude fallbacks")
		_note("weather")
		return
	data.climate = _climate_data
	if default_live_season and not data.view.has("season") and not data.view.has("date"):
		data.season = ViewLink.season_for_date(ViewConditions.place_today_at(data.latitude, data.longitude), data.latitude, data)
	elif data.view.has("date") and not data.view.has("season"):
		data.season = ViewLink.season_for_date(data.view["date"], data.latitude, data)
	_credits[3] = ClimateFetcher.credit_for(_climate_data)
	print("CLIMATE: %s %s" % [str(_climate_data), str(_climate.timings)])

## T5.4: far built-up landuse + real towers (bounded wait; absent →
## the far city continues from imagery alone). Over budget, the fetch
## keeps running and caches for the next visit.
func _await_far_city(data: LocationData) -> void:
	# A streamed run counts the wait from its start, not from here (a
	# fetch-ahead keeps WARM_FARCITY_MIN_S of it: its map may have used
	# the whole wait already).
	var waited := (Time.get_ticks_msec() - _fetch_started_msec) / 1000.0 if background else 0.0
	if warm_only:
		waited = minf(waited, FARCITY_WAIT_S - WARM_FARCITY_MIN_S)
	var held := 0.0
	var has_fallback := background and not warm_only and not fallback_far_city.is_empty()
	while not _farcity_done and waited < FARCITY_WAIT_S and not _cancelled:
		await get_tree().process_frame
		waited += get_process_delta_time()
		held += get_process_delta_time()
		if hurry and held >= HURRY_EXTRAS_S:
			break  # a late streamed build: the far city from imagery alone
		if has_fallback and held >= STREAM_FARCITY_FALLBACK_S:
			break  # reuse the live centre's remapped far city without stalling on Postpass
	if not warm_only:
		PostpassGate.release_low()  # the live layers are in: a fetch-ahead may go
	if not _farcity_done:
		if has_fallback:
			var remapped := FarCityFetcher.remap_far(
				fallback_far_city.get("landuse", []),
				fallback_far_city.get("towers", []),
				fallback_far_city.get("offset", Vector2.ZERO))
			data.far_landuse = remapped["landuse"]
			data.far_towers = remapped["towers"]
			data.far_city_loaded = bool(fallback_far_city.get("loaded", not data.far_landuse.is_empty()))
			data.buildings = FarCityFetcher.complete_buildings(data.buildings, data.far_towers)
			print("FAR-CITY fetch: reused remapped live far city (%.1f s wait)" % held)
			return
		print("Far-city fetch over budget; far city from imagery only")
		return
	data.far_landuse = _farcity_landuse
	data.far_towers = _farcity_towers
	data.far_city_loaded = _farcity.succeeded
	data.buildings = FarCityFetcher.complete_buildings(data.buildings, data.far_towers)
	print("FAR-CITY fetch: %s" % str(_farcity.timings))

func _build_dem(data: LocationData) -> void:
	PipelineData.build_dem(data)
