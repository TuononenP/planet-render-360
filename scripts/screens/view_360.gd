class_name View360
extends Control

signal back_requested
## Attribution tapped: open Settings → Data sources.
signal data_sources_requested
## Data-quality badge tapped: reopen the DataNotice.
signal data_quality_requested
## Go there for a landmark outside the built area: render a new scene
## at (lat, lon), its standoff, facing `site` (main runs the pipeline).
signal visit_requested(site: Dictionary, lat: float, lon: float)
## A viewer preference changed (horizon labels, mini-map): main saves it.
signal pref_changed(key: String, value: Variant)
## The view settled after opening: its picture for History and Recents.
signal snapshot_ready(lat: float, lon: float, image: Image)
## A message for the user while the view is hidden (a video finishing
## after they left): main shows it on the screen they are on.
signal toast_requested(title: String, message: String, tone: String)
## Emitted when the user accepts an in-view quality prompt (e.g. Switch to High).
signal preset_change_requested(preset: int)

var _viewport: SubViewport
var _container: SubViewportContainer
var _haze: HazeRig
var _rig: CameraRig
var _world_root: Node3D
var _sun: DirectionalLight3D
var _atmos: AtmosphereRig
var _governor: QualityGovernor
var _weather: WeatherFetcher
## The Conditions sheet's weather segment (DatePicker.WEATHER, 0 = Live)
## and the place's last live reading [temp_c, label, cover, code].
var _weather_pick := 0
var _live_weather: Array = []
## Landmark details (callout taps) and nearby articles for callouts.
var _wiki: WikiFetcher
var _landmark_panel: LandmarkPanel
var _visit_tween: Tween
# HUD (built and laid out by ViewChrome).
var _hud: Control
var _fade: Control
var _callouts: ViewCallouts
var _top: VBoxContainer
var _top_right: HBoxContainer
var _tape_row: HBoxContainer
var _place_box: PanelContainer
var _place_pill: Label
var _place_coords: Label
var _compass: CompassDial
var _weather_chip: PanelContainer
var _weather_icon: TextureRect
var _weather_value: Label
var _weather_label: Label
var _quality_badge: Button
var _sheet_grip: Button
var _sheet_tab: Button
var _zoom_stack: VBoxContainer
var _sheet: PanelContainer
var _sheet_scroll: ScrollContainer
var _sun_arc: SunArc
var _time_label: Label
var _fullscreen_btn: Button
var _gyro_btn: Button
var _gyro_on := false
var _nearby_btn: Button
## The nearby articles for this place have not answered yet (the list
## says it is looking, not that it found none).
var _nearby_pending := false
var _exit_btn: Button
var _attribution: Button
var _hint: PanelContainer
var _hint_label: Label
var _hint_timer: Timer
var _idle_timer: Timer
var _fade_tween: Tween
var _hud_hidden := false
var _announcer: Announcer
var _scrims: Array = []
var _inspector_open := true
var _sun_times_key: Array = []
var _sun_times := Vector2(390.0, 1170.0)
var _live_time := true
var _time_hour := 12.0
## Still on the spawn's golden hour (no hour picked since opening).
var _spawn_golden := false
var _touches: Dictionary = {}
var _quality_preset: int = RenderSettings.Preset.HIGH
var _data: LocationData
var _generated: Node3D
var _ground: GroundTruth
## Season rebuild in flight on its thread / another season picked
## meanwhile (coalesced into one follow-up build).
var _season_building := false
var _season_dirty := false
## Live build_location threads, joined before the view is freed.
var _threads: Array[Thread] = []
var _season_btn: SegmentedControl
## Tools (ViewTools): date, photo, link, labels, mini-map buttons by key.
var _tool_btns: Dictionary = {}
var _horizon: HorizonLabels
var _minimap: MiniMap
var _fps: FpsCounter
var _date_picker: DatePicker
var _toast: Toast
var _toast_action: Callable = Callable()
var _high_suggested := false
var _stream_badge: StreamBadge
var _photo_busy := false
## Records the view as a video (ViewTools); null where that can't be done.
var _recorder: VideoRecorder
## Picked calendar day ({} = the season's own day) and the sun arc's
## time-lapse.
var _date: Dictionary = {}
var _lapse := TimeLapse.new()
var _walk := ViewWalk.new()
var _near_window: NearGroundWindow
var _carpet: GrassCarpet
var _near_world := 0
## The next of the four near attaches after a world change (4 = all done).
var _near_step := 4
## Tree LOD rings that follow the camera (TreeLodWindow).
var _tree_lod: TreeLodWindow
var _mover: VehicleMover
var _drone := ViewDrone.new()
## Endless walk & fly (WorldStreamer): Main enables it for the live app;
## tests and captures keep the bounded movement they were written for.
var _streamer := WorldStreamer.new()
## More distant detail while the drone flies high (AltitudeReach).
var _reach := AltitudeReach.new()
## Spreads the preset-switch LodRing walk over frames (one slice per frame).
var _lod_spread := LodSpread.new()
## A place opens in drone mode (the app sets this; tests and captures
## open on foot).
var start_flying := false
## A place opens in full Live mode (real clock, today's date, current season
## and live weather): the app sets this; tests and captures keep golden hour.
var open_live := false
var _precip: GPUParticles3D
## Stillness tracking for the governor's idle fps cap: eye/look at the
## last frame and how long neither has moved (no touches either).
var _last_eye := Vector3.INF
var _last_look := Vector2.INF
var _still_accum := 0.0
var _pinch_base := 0.0
var _magnify_accum := 1.0

## Eye height above ground in metres (PRD §3.3: 25–35 m, ≈8 m above the
## mean roofline). v1's 9.5 units were ≈38 m on the 4 m-unit world.
const EYE_HEIGHT_M := 30.0
## T5.2 framing: a viewpoint closer than FRAME_MIN_M to its landmark
## (e.g. picked on the Eiffel itself) spawns FRAME_READ_M back from it
## (PRD §4.1: the tower is judged from ≈700–900 m), so the camera moves
## — never the landmark.
const FRAME_MIN_M := 400.0
const FRAME_READ_M := 800.0
## Multiplies the landmark framing distance; only capture runs change it
## (tools/capture_presets.gd --frame_scale), the app always frames at 1.
static var frame_scale := 1.0
const FRAME_SCALED_MAX_M := 1000.0
## Generic eye clearance: the eye stays CLEAR_ABOVE_M over every roof
## within CLEAR_RADIUS_M (CLEAR_REACH_M bounds a footprint's centroid-
## to-edge span for the pre-check).
const CLEAR_RADIUS_M := 25.0
const CLEAR_ABOVE_M := 6.0
const CLEAR_REACH_M := 400.0
## Opening-look clearance: within VIEW_CLEAR_M and VIEW_WEDGE (radians
## either side of the look), no roof or mapped forest canopy (CANOPY_M
## tall) may rise above the look line; the eye lifts until none does,
## at most VIEW_LIFT_MAX_M over its ground.
const VIEW_CLEAR_M := 80.0
const VIEW_WEDGE := 0.3
const CANOPY_M := 25.0
const VIEW_LIFT_MAX_M := 150.0
## An opening look never tilts below the horizon (radians, +pitch up): a
## level or rising look frames the place; a downward one stares at the
## ground (an aim at a landmark below a lifted eye, a preset's dip, the
## generic default). The viewer can still drag down.
const OPEN_PITCH_MIN := 0.0
## Generic opening heading: built mass within this radius, in sectors.
const HEADING_RADIUS_M := 600.0
const HEADING_SECTORS := 16
## Far plane past the 30 km outer terrain ring's corners.
const CAMERA_FAR_M := 45000.0
## Go there moves the camera within the built world while its target is
## this close to the centre (half the ±1200 m detailed extent: the
## buildings and trees still surround it); past it a new scene is built.
const IN_PLACE_M := 600.0
const NEARBY_RADIUS_M := 10000

func _ready() -> void:
	_container = SubViewportContainer.new()
	_container.set_anchors_preset(Control.PRESET_FULL_RECT)
	# With stretch enabled the container owns the SubViewport size and
	# resizes it with the window. Setting _viewport.size manually is
	# exactly what triggers the engine warning, so it is never done here.
	_container.stretch = true
	add_child(_container)
	_viewport = SubViewport.new()
	_container.add_child(_viewport)
	_build_3d()
	_haze = HazeRig.new()
	add_child(_haze)
	_haze.attach_view(_viewport, _container, _rig.get_node("Camera3D") as Camera3D, _atmos)
	_governor = QualityGovernor.new()
	add_child(_governor)
	_governor.viewport = _viewport
	_governor.sun = _sun
	_governor.environment = _atmos.environment
	_governor.haze = _haze
	if not RenderQuality.is_forward_plus():
		# Mobile renderer: thermal detail layer + early frame budget.
		_governor.detail_enabled = true
		_governor.display_hz = DisplayServer.screen_get_refresh_rate()
	_governor.set_preset(_quality_preset)
	_governor.pause_down = func() -> bool:
		return (_streamer != null and _streamer.is_busy()) or WorldCache.saving_any()
	_governor.suggest_high.connect(func() -> void: ViewTools.suggest_high_quality(self))
	sync_haze()
	_weather = WeatherFetcher.new()
	add_child(_weather)
	_weather.succeeded.connect(_on_weather)
	_weather.failed.connect(func(_r: String) -> void: ViewChrome.weather_failed(self))
	_wiki = WikiFetcher.new()
	add_child(_wiki)
	_wiki.nearby_ready.connect(func(lat: float, lon: float, _r: int, sites: Array) -> void:
		if _data != null and is_equal_approx(lat, _data.latitude) and is_equal_approx(lon, _data.longitude):
			_callouts.add_sites(sites)
			_nearby_pending = false
			ViewChrome.refresh_nearby(self))

	_build_hud()

	var clock := Timer.new()
	clock.wait_time = 15.0
	clock.autostart = true
	clock.timeout.connect(func() -> void:
		if _live_time:
			_apply_current_time())
	add_child(clock)
	use_live_time()

	resized.connect(_on_resized)
	_on_resized()

## Heads-up layer: the design system's viewer HUD (see ViewChrome).
func _build_hud() -> void:
	ViewChrome.build(self)

# --- Delegators: implementation in ViewChrome / ViewConditions. ---
func refresh_theme() -> void:
	ViewChrome.refresh_theme(self)

func _dismiss_hint() -> void:
	ViewHint.dismiss(self)

func _show_hint() -> void:
	ViewHint.show(self)

func _on_look_changed() -> void:
	ViewChrome._on_look_changed(self)

func _on_resized() -> void:
	ViewChrome._on_resized(self)

func _on_season_selected(index: int) -> void:
	ViewConditions._on_season_selected(self, index)

func _build_precip() -> void:
	ViewConditions._build_precip(self)

func _apply_precip(code: int) -> void:
	ViewConditions._apply_precip(self, code)

func _on_weather(temp_c: float, label: String, cloud_cover: float, code: int) -> void:
	ViewConditions._on_weather(self, temp_c, label, cloud_cover, code)

func set_time_of_day(hour: int) -> void:
	ViewConditions.set_time_of_day(self, hour)

func use_live_time() -> void:
	ViewConditions.use_live_time(self)

func _apply_current_time() -> void:
	ViewConditions._apply_current_time(self)

func _sync_time_ui() -> void:
	ViewConditions._sync_time_ui(self)

func _apply_time(hour_f: float) -> void:
	ViewConditions._apply_time(self, hour_f)

func _build_3d() -> void:
	_world_root = Node3D.new()
	_viewport.add_child(_world_root)
	# Sun, sky, haze and clouds live in the AtmosphereRig (T6.1); the
	# view only feeds it time, weather, season and quality.
	_atmos = AtmosphereRig.new(_quality_preset)
	_world_root.add_child(_atmos)
	_sun = _atmos.sun
	_rig = CameraRig.new()
	var cam := Camera3D.new()
	cam.name = "Camera3D"
	cam.far = CAMERA_FAR_M
	cam.near = 0.25
	_rig.add_child(cam)
	_rig.position = Vector3(0, EYE_HEIGHT_M, 0)
	_world_root.add_child(_rig)
	_build_precip()

## Caps the FPS governor at the user's preset; terrain accuracy for a
## place is fixed when it was generated, so this only moves the live
## render scale / shadow ceiling.
func set_quality_preset(preset_value: int) -> void:
	_quality_preset = RenderSettings.clamp_preset(preset_value)
	if _quality_preset == RenderSettings.Preset.ULTRA:
		_high_suggested = false
	if _atmos != null:
		_atmos.set_quality(_quality_preset)
	Precipitation.set_quality(_precip, _quality_preset)
	if _governor != null:
		_governor.set_preset(_quality_preset)
	sync_haze()
	# LOD rings re-range in place: nothing rebuilds or moves (AC-12).
	_reach.reset(self, false)
	if _generated != null and is_instance_valid(_generated):
		LodRing.city_boost = _data != null and CityDetail.city_at(_data.latitude, _data.longitude) != ""
		_lod_spread.begin(_generated, _quality_preset)
	ViewConditions.sync_quality_fx(self)

## Replace the generated world in place. The old world is tracked by
## reference: same-named siblings get auto-renamed by the engine, so
## the previous name-based cleanup leaked a world per place visited.
func _rebuild_world(prebuilt: Node3D = null, pre_ranged := false) -> void:
	if _data == null or _world_root == null:
		return
	if _generated != null and is_instance_valid(_generated):
		_world_root.remove_child(_generated)
		_generated.queue_free()
	if prebuilt != null:
		_generated = prebuilt
	else:
		if _ground == null:
			_ground = GroundTruth.new(_data)
		_streamer._detail.halt()  # a main-thread build, never beside a detail pass
		_generated = make_world(_data, _ground)
	# Range the near/mid rings for the current preset (a streamed or freshly
	# built world arrives already ranged on its worker thread).
	LodRing.city_boost = CityDetail.city_at(_data.latitude, _data.longitude) != ""
	var already_ranged := prebuilt != null and (pre_ranged
		or int(prebuilt.get_meta(&"pre_ranged_preset", -1)) == _quality_preset)
	if not already_ranged:
		LodRing.apply(_generated, _quality_preset)
	_world_root.add_child(_generated)
	ViewConditions.apply_surface_state(self)  # climate snow, rain, ice

## Detached world build: touches no scene tree, so it may run off the
## main thread (see build_location).
static func make_world(data: LocationData, ground: GroundTruth,
		abort: BuildAbort = null) -> Node3D:
	MeshArrays.defer_buildings = true
	var world := TerrainBuilder.build_world(data, ground, abort)
	_merge(world, abort)
	MeshArrays.defer_buildings = false
	return world

## T7.1: merge building masses per material/cell (preset-independent).
static func _merge(world: Node3D, abort: BuildAbort) -> void:
	BuildAbort.mark(abort, BuildAbort.Step.MERGE)
	LodRing.merge_buildings(world)

## Builds [ground, world] for `data` on a worker thread. The build takes
## seconds on dense cities; run on the main thread it froze the loading
## screen (macOS beachball), so the caller's screen keeps drawing here.
## Pass the result to show_location. A known `ground` is reused.
## `wait_save` returns only once the world is written to the cache.
## Returns [] when `abort` was requested (timeout / cancel).
func build_location(data: LocationData, ground: GroundTruth = null,
		abort: BuildAbort = null, wait_save := false) -> Array:
	var bg := abort != null and abort.background  # the streamer's way ahead
	if not bg:
		var cached := await WorldCache.load_world(self, _threads, data, ground, false)
		if not cached.is_empty():
			return cached
	# Never beside the altitude far rebuild: they share static caches.
	await _reach.yield_build(self)
	await _streamer._detail.enter_build(self, abort)  # nor a stretch's detail pass
	# Warm the bundled-texture caches on this thread first: a lane asking
	# for an undecoded map readbacks (get_image), and that sync RenderingServer
	# command waits for a flush only the render pump task runs — a pump
	# task captured by a yielding lane that parks in a readback never
	# flushes, deadlocking the build on a one-thread pool.
	for set_name in MaterialLibrary.PBR_SETS:
		for map_name in ["diff", "nor", "rough"]:
			PbrTextures._set_tex(set_name, map_name, false)
			PbrTextures._set_tex(set_name, map_name, true)
		await get_tree().process_frame
	for kind in FoliageTextures.LEAF_KINDS:
		FoliageTextures.leaf(kind)
	for kind in FoliageTextures.BARK_KINDS:
		FoliageTextures.bark_albedo(kind)
		FoliageTextures.bark_normal(kind)
	# Impostor PNGs load through a get_image read-back too; warm every
	# species here so vegetation lanes only hit the cache (a lane miss now
	# paints on CPU instead of reading back, but that paint is slower).
	for sp in TreeSpecies.names():
		TreeImpostor.texture(str(sp), false)
		TreeImpostor.texture(str(sp), true)
	await get_tree().process_frame
	# Landmark bake extracts mesh surfaces on the build lane; meshes
	# without kept arrays read back sync from the RenderingServer there,
	# which parks the lane when the render pump is captured by a shader
	# compile wait. LandmarkMesh.commit keeps CPU arrays on the shared
	# template meshes; building every candidate/hero once here also fills
	# the impostor view caches, so lane bakes only extract kept arrays.
	var warm_candidates: Array = []
	for c in data.landmark_candidates:
		if bool(c.get("mapped", false)):
			continue
		var dist_m := Vector2(float(c.get("x", 0.0)), float(c.get("z", 0.0))).length()
		# Only candidates past the impostor range bake on the lane.
		if dist_m > TerrainBuilder.LANDMARK_MAX_M or dist_m <= LandmarkImpostor.R_IMPOSTOR_M:
			continue
		warm_candidates.append(c)
	var warm_ground: GroundTruth = null
	if not warm_candidates.is_empty() or data.landmark_type != "none":
		warm_ground = ground if ground != null else GroundTruth.new(data, abort)
		for c in warm_candidates:
			var built := TerrainBuilder._build_landmark_candidate(c, data, warm_ground)
			if built != null:
				built.free()
			await get_tree().process_frame
		if data.landmark_type != "none":
			TerrainBuilder._landmark(data, warm_ground).free()
		await get_tree().process_frame
	var thread := Thread.new()
	_threads.append(thread)
	thread.start(func() -> Array:
		var g := warm_ground if warm_ground != null \
			else (ground if ground != null else GroundTruth.new(data, abort))
		MeshArrays.defer_buildings = true
		var w := TerrainBuilder.build_world(data, g, abort)
		var m0 := Time.get_ticks_msec()
		_merge(w, abort)
		MeshArrays.defer_buildings = false
		if abort != null:
			abort.set_ms(BuildAbort.Step.MERGE, Time.get_ticks_msec() - m0)
		# Packed here, detached and pristine, so the save costs the main
		# thread nothing before the view shows.
		var stopped := abort != null and abort.requested
		if not stopped:
			BuildPrewarm.remember()
		var packed := WorldCache.pack(w) if not stopped and WorldCache.pack_wanted(bg) else null
		if not stopped and w != null:
			LodRing.city_boost = CityDetail.city_at(data.latitude, data.longitude) != ""
			LodRing.apply(w, data.quality_preset)
			w.set_meta(&"pre_ranged_preset", data.quality_preset)
		return [g, w, packed],
		Thread.PRIORITY_LOW if bg and not abort.urgent else Thread.PRIORITY_NORMAL)
	# The merge and the pack ask the rendering server about every mesh
	# node, and each answer to a worker thread waits for the main thread's
	# next flush: one node a frame, so ~3000 nodes took 26 s at 120 fps
	# (Paris on Ultra). The build's stages wait the same way for every
	# texture they create (a 512² facade map: 0.3 ms answered at once, a
	# frame otherwise). The main thread answers them here instead, for the
	# whole build, in the share of each frame a cache save gets
	# (WorldCache.pump_budget_us; a small one for the streamer's background
	# build, whose frames must stay smooth).
	var last_us := Time.get_ticks_usec()
	while thread.is_alive():
		last_us = WorldCache.pump_thread(thread, last_us, bg, bg and abort.urgent)
		await get_tree().process_frame
	_threads.erase(thread)
	_streamer._detail.exit_build()
	var built: Array = thread.wait_to_finish()
	var packed: PackedScene = built.pop_back()
	if abort != null and abort.requested:
		# Stopped part-way (timeout / cancel): never show or cache it.
		if built.size() > 1 and built[1] is Node3D:
			(built[1] as Node3D).free()
		return []
	if bg:
		pass  # a streamed stretch is never saved (WorldCache.pack_wanted)
	elif wait_save:
		if abort != null:
			abort.saving = true
		await WorldCache.save_async(self, _threads, data, built, packed, false, true)
	else:
		WorldCache.save_async(self, _threads, data, built, packed)
	return built

## A build or cache thread is still running: freeing the view now
## blocks until it ends (see _notification).
func has_running_threads() -> bool:
	return _threads.any(func(t: Thread) -> bool: return t.is_alive())

func _notification(what: int) -> void:
	# A thread outliving its owner aborts the engine on free/quit. The
	# builders make RenderingServer read-backs (surface_get_arrays,
	# get_image) that wait on the main thread, so service them while
	# joining or this deadlocks.
	if what == NOTIFICATION_PREDELETE:
		if _streamer != null:
			_streamer.shutdown()
		_reach.abort_build()
		if _tree_lod != null:
			_tree_lod.stop()
		for t in _threads:
			while t.is_alive():
				RenderingServer.force_sync()
				OS.delay_msec(1)
			if t.is_started():
				# Build threads return [ground, world, packed]; the cache's
				# instancing thread returns the world itself.
				var r: Variant = t.wait_to_finish()
				if r is Node3D:
					(r as Node3D).free()
				elif r is Array and (r as Array).size() > 1 and r[1] is Node3D:
					(r[1] as Node3D).free()
		_threads.clear()

func show_location(data: LocationData, prebuilt: Array = []) -> void:
	if _recorder != null:
		_recorder.stop()  # a new place; streaming swaps keep recording
	if _drone.on:
		_drone.exit(self, false)
	set_quality_preset(data.quality_preset)
	_data = data
	if _season_btn != null:
		_season_btn.select(data.season)
	if _sun_arc != null and _date.is_empty():
		_sun_arc.set_day(data.season, "")
	_atmos.set_season(data.season)
	_atmos.set_place(data.latitude, data.longitude)
	_show_hint()
	if prebuilt.is_empty():
		_ground = GroundTruth.new(data)
		_rebuild_world()
	else:
		_ground = prebuilt[0]
		_rebuild_world(prebuilt[1])
	ViewChrome.show_place(self, data)
	# Live app opens in real time, today's date, current season and live
	# weather unless a link/restore carries explicit conditions. Captures
	# and tests keep the curated/golden hour.
	var explicit_conditions := data.view.has("minutes") or data.view.has("date") or data.view.has("season")
	if open_live and not explicit_conditions:
		ViewConditions.use_live_conditions(self)
	else:
		ViewConditions.spawn_golden_hour(self)
	var spawn := spawn_xz(data)
	_rig.position = Vector3(spawn.x, eye_y(data, _ground, spawn), spawn.y)
	var look: Vector2
	if not data.focus.is_empty():
		# Came to see a landmark: face it, its middle at the view centre.
		look = aim(_rig.position, focus_point(data, _ground, data.focus))
	elif not data.view.is_empty():
		# A quick-pick preset, a saved camera or a shared link: its
		# bearing and pitch.
		look = Vector2(-deg_to_rad(float(data.view["bearing"])),
			deg_to_rad(float(data.view.get("pitch", 0.0))))
	elif data.landmark_type != "none":
		# Open with the landmark left-of-centre (PRD §4.1: 0.36 W),
		# not dead ahead, so the river/city sweep fills the right. The
		# landmark stands at its true site (T5.2); the look aims at it.
		look = Vector2(landmark_yaw(data, spawn) - 0.12, OPEN_PITCH_MIN)
	else:
		look = Vector2(default_yaw(data, _ground, spawn), OPEN_PITCH_MIN)
	# A restored view keeps its exact pitch; an opening one never stares down.
	if not bool(data.view.get("restore", false)):
		look = opening_look(look)
	# Nothing right in front may block the opening look.
	var lift := view_clearance_y(data, _ground, spawn, look.x, look.y)
	if lift > _rig.position.y:
		_rig.position.y = lift
		if not data.focus.is_empty():
			look = opening_look(aim(_rig.position, focus_point(data, _ground, data.focus)))
	_atmos.ground_at = func(x: float, z: float) -> float: return _ground.height_at_world(x, z)
	_atmos.set_coast(_ground.render_y(0.0), data.waterways.any(func(w: Variant) -> bool:
		return w is Dictionary and str((w as Dictionary).get("class", "")) == "coastline"))
	_atmos.set_probe_origin(_rig.position)
	_rig.set_look(look.x, look.y)
	_streamer.reset_for_new_place()
	_streamer.arm(data.latitude, data.longitude, data.season, data.quality_preset)
	_streamer.note_spawn(Vector2(_rig.position.x, _rig.position.z))
	_restore_conditions(data)
	if start_flying:
		_drone.enter(self)
	if _landmark_panel != null:
		_landmark_panel.close()
	if _horizon != null:
		_horizon.set_place(data, _ground)
	if _minimap != null:
		_minimap.set_place(data)
	if _date_picker != null:
		_date_picker.close_picker()
	_queue_snapshot(data)
	var custom_day := data.view.has("season") or (data.view.has("date") and not DatePicker._same(data.view["date"], ViewConditions.place_today(self)))
	ViewConditions.reset_weather(self, 1 if custom_day else 0)
	if _weather != null:
		_weather.fetch(data.latitude, data.longitude)
	if _wiki != null:
		_nearby_pending = true
		_wiki.nearby(data.latitude, data.longitude, NEARBY_RADIUS_M)

## Zoom, date and time a saved camera or shared link carries (the
## season was applied above, before the world was built).
func _restore_conditions(data: LocationData) -> void:
	_rig.set_zoom(float(data.view.get("zoom", 1.0)))
	if data.view.has("date"):
		_date = data.view["date"]
		ViewConditions.date_changed(self)
		_apply_time(_time_hour)
	if data.view.has("minutes"):
		ViewConditions.set_time_minutes(self, float(data.view["minutes"]))
	ViewTools.sync(self)

## The camera as it stands, as ViewLink state ({} before a place shows).
func camera_state() -> Dictionary:
	if _data == null or _ground == null or _rig == null:
		return {}
	return ViewLink.capture(_data, _ground, _rig)

## Everything that changes the view's picture: camera, time, season and
## date. Equal keys mean an equal History picture.
func look_key() -> Array:
	if _data == null:
		return []
	return [camera_state(), snappedf(_time_hour, 0.01), _data.season, _date]

func sync_haze() -> void:
	if _haze != null:
		_haze.sync_gate(_quality_preset, _governor)

## The scene as drawn now at the viewport's full size; null when nothing
## is drawn (headless) or no place is shown.
func snapshot() -> Image:
	if _viewport == null or _data == null or DisplayServer.get_name() == "headless":
		return null
	var img := _viewport.get_texture().get_image()
	if img == null or img.is_empty():
		return null
	return _haze.composite_onto(img) if _haze != null else img

## A few seconds after opening (once the descent has settled) the view's
## picture goes to History, so a place has one even if the app is closed
## from here.
func _queue_snapshot(data: LocationData) -> void:
	await get_tree().create_timer(4.5).timeout
	if _data != data or not is_visible_in_tree():
		return
	var img := snapshot()
	if img != null:
		snapshot_ready.emit(data.latitude, data.longitude, img)

## `look` (yaw, pitch) with its pitch raised to OPEN_PITCH_MIN.
static func opening_look(look: Vector2) -> Vector2:
	return Vector2(look.x, maxf(look.y, OPEN_PITCH_MIN))

## Camera ground position (metres): the viewpoint itself, unless the
## viewpoint sits on its landmark — then FRAME_READ_M back along the v1
## framing direction (landmark ENE of the camera), inside the extent.
static func spawn_xz(data: LocationData) -> Vector2:
	if data.detail_at_centre:
		return Vector2.ZERO
	# A preset's curated eye (PresetViews) needs no framing step-back.
	if not data.view.is_empty():
		return PresetViews.eye_xz(data.view, data.latitude, data.longitude)
	# A landmark visit already stands off from its focus (LandmarkVisit).
	if data.landmark_type == "none" or not data.focus.is_empty():
		return Vector2.ZERO
	var lp := TerrainBuilder.landmark_world_pos(data)
	if lp.length() >= FRAME_MIN_M:
		return Vector2.ZERO
	var distance := FRAME_READ_M
	var entry := LocationData.entry_for_type(data.landmark_type)
	var height := float(entry.get("height_m", 0.0)) + float(entry.get("base_drop_m", 0.0))
	if height > 0.0 and height <= 40.0:
		# A low gate or bridge must remain legible from its opening eye;
		# the 800 m tower vantage can place it behind an entire hillside.
		distance = clampf(maxf(height * 2.5, float(entry.get("span_m", 0.0)) * 0.8), LandmarkVisit.MIN_M, FRAME_READ_M)
	# A temple in forest is framed from its clearing, not from 800 m of trees,
	# and a terrace from the square it faces (bearing site -> eye, ° from north).
	distance = float(entry.get("frame_m", distance))
	# A scaled capture eye stays inside the detailed world (1.2 km half extent).
	distance = minf(distance * frame_scale, maxf(distance, FRAME_SCALED_MAX_M))
	if entry.has("frame_bearing_deg"):
		var b := deg_to_rad(float(entry["frame_bearing_deg"]))
		return lp + Vector2(sin(b), -cos(b)) * distance
	return lp - TerrainBuilder.LANDMARK_POS.normalized() * distance

## Camera Y over metre position `xz`. A preset's curated eye stands
## eye_m over the ground, never below its ASL floor (decks, clifftops).
## Anywhere else the eye is EYE_HEIGHT_M over the ground, lifted
## CLEAR_ABOVE_M over every roof within CLEAR_RADIUS_M, so a pin inside
## or beside a tower opens above it rather than inside its walls.
## `curated` false (Go there) ignores the preset eye.
static func eye_y(data: LocationData, ground: GroundTruth, xz: Vector2,
		curated: bool = true) -> float:
	var y := LandmarkTerrain.floor_y(data, ground, xz)
	if curated and not data.view.is_empty():
		y += float(data.view.get("eye_m", EYE_HEIGHT_M))
		if data.view.has("asl_m"):
			y = maxf(y, ground.render_y(float(data.view["asl_m"])))
		return y
	return maxf(y + EYE_HEIGHT_M, roof_clearance_y(data, ground, xz))

## Highest roof within CLEAR_RADIUS_M of `xz` (render Y) plus
## CLEAR_ABOVE_M, -INF when none. Uses the data-level heights (tag,
## levels or the parser default, parts included), measured to the
## footprint itself, not its centroid.
static func roof_clearance_y(data: LocationData, ground: GroundTruth, xz: Vector2) -> float:
	return roof_clearance_among(data.buildings, ground, xz)

## roof_clearance_y over `buildings` only (a nearby subset of the data's).
static func roof_clearance_among(buildings: Array, ground: GroundTruth, xz: Vector2) -> float:
	var top := -INF
	for b in buildings:
		var fp: PackedVector2Array = b.get("footprint", PackedVector2Array())
		var c := Vector2(float(b.get("x", 0.0)), float(b.get("z", 0.0)))
		if fp.size() < 3 or c.distance_to(xz) > CLEAR_RADIUS_M + CLEAR_REACH_M:
			continue
		if _ring_distance(xz, fp) > CLEAR_RADIUS_M:
			continue
		var h := float(b.get("height", 0.0))
		for part in b.get("parts", []):
			h = maxf(h, float((part as Dictionary).get("height", 0.0)))
		top = maxf(top, ground.height_at_world(c.x, c.y) + h)
	return top + CLEAR_ABOVE_M

## Lowest eye Y (render) at `xz` from which the look (`yaw`, `pitch`)
## passes CLEAR_ABOVE_M over every roof, and over the canopy of mapped
## forest, within VIEW_CLEAR_M inside ±VIEW_WEDGE of it; capped at
## VIEW_LIFT_MAX_M over the ground. -INF when nothing is in front.
## Roofs use the data-level heights, as roof_clearance_y.
static func view_clearance_y(data: LocationData, ground: GroundTruth, xz: Vector2,
		yaw: float, pitch: float) -> float:
	# A preset row may opt out ("clear": false) where buildings beside
	# the look frame the view rather than block it (a canal's banks).
	if not bool(data.view.get("clear", true)):
		return -INF
	var bearing := -yaw
	var dir := Vector2(sin(bearing), -cos(bearing))
	var drop := tan(clampf(pitch, -1.2, 1.2))
	var need := -INF
	for b in data.buildings:
		var fp: PackedVector2Array = b.get("footprint", PackedVector2Array())
		var c := Vector2(float(b.get("x", 0.0)), float(b.get("z", 0.0)))
		if fp.size() < 3 or c.distance_to(xz) > VIEW_CLEAR_M + CLEAR_REACH_M:
			continue
		var d := _wedge_distance(xz, dir, fp)
		if d > VIEW_CLEAR_M:
			continue
		var h := float(b.get("height", 0.0))
		for part in b.get("parts", []):
			h = maxf(h, float((part as Dictionary).get("height", 0.0)))
		need = maxf(need, ground.height_at_world(c.x, c.y) + h + CLEAR_ABOVE_M - d * drop)
	for k in range(-2, 3):
		var ray := dir.rotated(VIEW_WEDGE * float(k) / 2.0)
		for step in range(1, 9):
			var d := VIEW_CLEAR_M * float(step) / 8.0
			var p := xz + ray * d
			if ground.is_inside(p.x, p.y) and ground.land_class_at(p.x, p.y) == "forest":
				need = maxf(need, ground.height_at_world(p.x, p.y) + CANOPY_M + CLEAR_ABOVE_M - d * drop)
	if need == -INF:
		return need
	return minf(need, ground.height_at_world(xz.x, xz.y) + VIEW_LIFT_MAX_M)

## Nearest distance from `p` to the part of a closed ring that lies
## within ±VIEW_WEDGE of `dir`, INF when none does. Checks the ring's
## vertices, its closest point and where the look's centre line
## crosses it.
static func _wedge_distance(p: Vector2, dir: Vector2, ring: PackedVector2Array) -> float:
	if Geometry2D.is_point_in_polygon(p, ring):
		return 0.0
	var best := INF
	var tip := p + dir * VIEW_CLEAR_M
	for i in ring.size():
		var a := ring[i]
		var b := ring[(i + 1) % ring.size()]
		var hit: Variant = Geometry2D.segment_intersects_segment(p, tip, a, b)
		var pts: Array[Vector2] = [a, Geometry2D.get_closest_point_to_segment(p, a, b)]
		if hit != null:
			pts.append(hit as Vector2)
		for q in pts:
			var v := q - p
			if v.length() < best and absf(dir.angle_to(v)) <= VIEW_WEDGE:
				best = v.length()
	return best

## Distance from `p` to a closed ring, 0 inside it.
static func _ring_distance(p: Vector2, ring: PackedVector2Array) -> float:
	if Geometry2D.is_point_in_polygon(p, ring):
		return 0.0
	var best := INF
	for i in ring.size():
		var q := Geometry2D.get_closest_point_to_segment(p, ring[i], ring[(i + 1) % ring.size()])
		best = minf(best, p.distance_to(q))
	return best

## Opening yaw where there is no preset view and no landmark: toward the
## most built mass (footprint × height) within HEADING_RADIUS_M, else
## toward the most water, else the v1 default. Neighbouring sectors
## count half, so a district outweighs one lone tower.
static func default_yaw(data: LocationData, ground: GroundTruth, xz: Vector2) -> float:
	var mass := PackedFloat32Array()
	mass.resize(HEADING_SECTORS)
	for b in data.buildings:
		var d := Vector2(float(b.get("x", 0.0)), float(b.get("z", 0.0))) - xz
		if d.length() < 1.0 or d.length() > HEADING_RADIUS_M:
			continue
		mass[_sector(d)] += float(b.get("size_x", 0.0)) * float(b.get("size_z", 0.0)) \
			* float(b.get("height", 0.0))
	var best := _best_sector(mass)
	if best < 0 and ground != null:
		for s in HEADING_SECTORS:
			var bearing := float(s) * TAU / HEADING_SECTORS
			for k in range(1, 7):
				var p := xz + Vector2(sin(bearing), -cos(bearing)) * HEADING_RADIUS_M * k / 6.0
				if ground.is_inside(p.x, p.y) and ground.water_at(p.x, p.y) > 0.0:
					mass[s] += 1.0
		best = _best_sector(mass)
	if best < 0:
		return 0.6
	return -float(best) * TAU / HEADING_SECTORS

## Sector index of a metre direction (sector 0 faces north, clockwise).
static func _sector(d: Vector2) -> int:
	var bearing := wrapf(atan2(d.x, -d.y), 0.0, TAU)
	return int(round(bearing / TAU * HEADING_SECTORS)) % HEADING_SECTORS

## Sector holding the most (its neighbours at half weight), -1 when
## all are empty.
static func _best_sector(mass: PackedFloat32Array) -> int:
	var best := -1
	var best_sum := 0.0
	for s in HEADING_SECTORS:
		var sum := mass[s] + 0.5 * (mass[(s + HEADING_SECTORS - 1) % HEADING_SECTORS]
			+ mass[(s + 1) % HEADING_SECTORS])
		if sum > best_sum:
			best_sum = sum
			best = s
	return best

## Yaw that faces the landmark's true site from `from` (CameraRig:
## forward is -Z rotated by yaw; north = -Z).
static func landmark_yaw(data: LocationData, from: Vector2) -> float:
	var d := TerrainBuilder.landmark_world_pos(data) - from
	return atan2(-d.x, -d.y)

## World point to aim at for a landmark site: its middle, or the summit
## of a peak (the terrain carries it).
static func focus_point(data: LocationData, ground: GroundTruth, site: Dictionary) -> Vector3:
	var xz := WorldScale.xz_from_latlon(float(site["lat"]), float(site["lon"]),
		data.latitude, data.longitude)
	var y := 0.0
	if ground != null:
		y = ground.height_at_world(xz.x, xz.y) if ground.is_inside(xz.x, xz.y) \
			else TerrainBuilder.site_ground_y(data, ground, xz.x, xz.y)
		var entry := LocationData.entry_for_type(str(site.get("id", "")).trim_prefix("curated:"))
		if not entry.is_empty():
			var half := minf(LandmarkSites.clear_m(entry) * 0.5, 45.0) if entry.has("clear_m") else 20.0
			y = TerrainBuilder._hero_y(data, ground, xz.x, xz.y, entry, half)
	if str(site.get("kind", "")) != "Peak":
		y += maxf(float(site.get("height_m", 0.0)), 30.0) * 0.5
	return Vector3(xz.x, y, xz.y)

## (yaw, pitch) that looks from `from` at `to` (CameraRig: forward is -Z
## rotated by yaw, positive pitch looks up), pitch kept gentle.
static func aim(from: Vector3, to: Vector3) -> Vector2:
	var d := to - from
	var flat := Vector2(d.x, d.z).length()
	return Vector2(atan2(-d.x, -d.z), clampf(atan2(d.y, maxf(flat, 1.0)), -0.35, 0.6))

## Whether the camera can walk to `t` (metres from the scene centre)
## without leaving the built neighbourhood.
static func can_move_in_place(t: Vector2, ground: GroundTruth) -> bool:
	return t.length() <= IN_PLACE_M and ground != null and ground.is_inside(t.x, t.y)

## Callout tapped: the landmark panel with its details.
func open_landmark(site: Dictionary) -> void:
	if _landmark_panel != null:
		_landmark_panel.open(site, _callouts.distance_to(site))

## Go there: stand off from the landmark on the line from the camera to
## it (the heading holds), and face it. Inside the built area the camera
## glides there; farther, a new scene is built around the standoff.
## `closer` stands at LandmarkVisit.close_standoff_m instead: no farther
## out than the camera already is, and no nearer than CLOSE_MIN_M.
func visit(site: Dictionary, closer: bool = false) -> void:
	if _data == null or _rig == null:
		return
	var lp := WorldScale.xz_from_latlon(float(site["lat"]), float(site["lon"]),
		_data.latitude, _data.longitude)
	var cam := Vector2(_rig.position.x, _rig.position.z)
	var dir := (lp - cam).normalized()
	if (lp - cam).length() < 1.0:
		var b := deg_to_rad(LandmarkVisit.default_bearing(_data.latitude))
		dir = -Vector2(sin(b), -cos(b))
	var standoff := LandmarkVisit.standoff_m(site)
	if closer:
		standoff = minf(LandmarkVisit.close_standoff_m(site),
			maxf((lp - cam).length(), LandmarkVisit.CLOSE_MIN_M))
	var t := lp - dir * standoff
	if not can_move_in_place(t, _ground) \
			and not (_streamer.enabled and WorldStreamer.glide_enterable(t, _ground)):
		var ll := WorldScale.latlon_from_xz(t.x, t.y, _data.latitude, _data.longitude)
		visit_requested.emit(site, ll.x, ll.y)
		return
	var to := Vector3(t.x, eye_y(_data, _ground, t, false), t.y)
	var look := aim(to, focus_point(_data, _ground, site))
	ViewWalk.glide(self, to, look.x, look.y, 1.6)

func _gui_input(event: InputEvent) -> void:
	_wake_from_idle()
	ViewInput.gui_input(self, event)

## Any input while the view is up brings the HUD back (ViewChrome.wake).
func _input(event: InputEvent) -> void:
	if event is InputEventScreenTouch or event is InputEventScreenDrag \
			or event is InputEventMouseButton or event is InputEventKey:
		_wake_from_idle()
	ViewInput.global_input(self, event)

func _wake_from_idle() -> void:
	if _still_accum > 0.0 or (_governor != null and (_governor.still or _governor.deep_still)):
		_still_accum = 0.0
		if _governor != null:
			_governor.set_still(false)
		if _atmos != null:
			_atmos.pause_drift = false

## Viewer keys (arrows, +/−, [ ], 1–4, G, H, F, I, J, L, Esc for callouts).
func _unhandled_key_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or not is_visible_in_tree():
		return
	if ViewChrome.handle_key(self, key):
		get_viewport().set_input_as_handled()

## Whether streaming movement may enter `xz` (WorldStreamer rules when
## enabled, the old built-area fence otherwise).
func stream_enterable(xz: Vector2) -> bool:
	return WorldStreamer.enterable(xz, _ground) if _streamer.enabled \
		else can_move_in_place(xz, _ground)

## Whether a tap-glide may cross to `xz` while streaming.
func stream_glide_enterable(xz: Vector2) -> bool:
	return WorldStreamer.glide_enterable(xz, _ground) if _streamer.enabled \
		else can_move_in_place(xz, _ground)

## `next` for the drone while streaming: enterable ground, else a slide
## along the stream limit (the bounded clamp_roam when streaming is off).
func stream_roam(here: Vector2, next: Vector2) -> Vector2:
	if not _streamer.enabled:
		return ViewDrone.clamp_roam(here, next, _ground)
	if WorldStreamer.enterable(next, _ground):
		return next
	if next.length() > 0.0:
		var slid := (here + (next - here).slide(next.normalized())) \
			.limit_length(WorldStreamer.STREAM_LIMIT_M)
		if WorldStreamer.enterable(slid, _ground):
			return slid
	return here

## Installs a world built for a new centre (WorldStreamer.apply_swap).
func apply_streamed_world(data: LocationData, built: Array) -> void:
	_streamer.apply_swap(self, data, built)

## Pauses or resumes 3D viewport rendering and per-frame ticks when
## leaving the 360 view or backgrounding the app on mobile.
func set_rendering_active(active: bool) -> void:
	set_process(active)
	if _atmos != null:
		_atmos.set_process(active)
	if _governor != null:
		_governor.set_process(active)
		if active:
			_governor.poll_power_now()
		else:
			_governor.set_still(false)
	if _viewport != null:
		_viewport.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE if active \
			else SubViewport.UPDATE_DISABLED

## Gyro look on mobile: pauses while a finger is on the scene.
func _process(delta: float) -> void:
	if _governor != null:
		_streamer.thermal_throttle = _governor.is_hot()
		_tick_stillness(delta)
	_streamer.tick(self, delta)
	if _stream_badge != null and _stream_badge.follow(_streamer, delta):
		ViewChrome.layout(self)
	_tick_near_ground()
	_reach.tick(self, delta)
	_lod_spread.tick()
	var deep_idle := _governor != null and _governor.deep_still
	if _mover != null and _rig != null and is_visible_in_tree() and not deep_idle:
		_mover.tick(delta, Vector2(_rig.position.x, _rig.position.z))
	ViewConditions.tick_night_fx(self)
	if _lapse.playing and is_visible_in_tree():
		ViewConditions.lapse_tick(self, delta)
	if _drone.on:
		_drone.process(self, delta)
	else:
		_walk.process_keys(self, delta)
	if _gyro_on and _touches.is_empty() and is_visible_in_tree():
		var g := Input.get_gyroscope()
		if g.length() > 0.01:
			var turn := CameraRig.gyro_rates(g, Input.get_gravity()) * delta
			_rig.set_look(_rig.yaw + turn.x, _rig.pitch + turn.y)
			_on_look_changed()

## Stillness for the governor's idle caps: 2.5 s still drops to 30 fps;
## 6.0 s still without precipitation, lightning or time-lapse drops to
## 10 fps (deep still). Any movement or touch wakes back at once.
func _tick_stillness(delta: float) -> void:
	if _rig == null or not is_visible_in_tree():
		_still_accum = 0.0
		_governor.set_still(false)
		return
	var eye_now := _rig.position
	var look_now := Vector2(_rig.yaw, _rig.pitch)
	if _last_eye != eye_now or _last_look != look_now or not _touches.is_empty() \
			or (_recorder != null and _recorder.is_recording()):
		_still_accum = 0.0
	else:
		_still_accum += delta
	_last_eye = eye_now
	_last_look = look_now
	var is_still := _still_accum >= 2.5
	var active_fx := _lapse.playing or (_precip != null and _precip.emitting) \
		or (_atmos != null and _atmos.lightning != null and _atmos.lightning.active)
	var is_deep := _still_accum >= 6.0 and not active_fx
	_governor.set_still(is_still)
	_governor.set_deep_still(is_deep)
	if _atmos != null:
		_atmos.pause_drift = is_still

## Keeps the fine land-cover map under the eye (NearGroundWindow) and the
## tree LOD rings on it (TreeLodWindow), and starts new windows whenever
## the world has been replaced.
func _tick_near_ground() -> void:
	var world := _generated.get_instance_id() if is_instance_valid(_generated) else 0
	if world != _near_world:
		for w: Variant in [_near_window, _carpet, _mover, _tree_lod]:
			if w != null:
				w.stop()
		_near_window = null
		_carpet = null
		_mover = null
		_tree_lod = null
		_near_world = world
		# Delay 2 frames after swap so near-ground/tree-LOD attaches don't stack on swap+0/1.
		_near_step = -2 if world != 0 else 4
	elif _near_step < 0:
		_near_step += 1
	elif _near_step < 4:
		# One attach a frame: together they walked a new world in its first
		# frame, the hitch right after a streamed swap.
		match _near_step:
			0: _near_window = NearGroundWindow.attach(_generated, _data)
			1: _carpet = GrassCarpet.attach(_generated, _ground, _data)
			2: _mover = VehicleMover.attach(_generated, _data, _ground)
			3: _tree_lod = TreeLodWindow.attach(_generated)
		_near_step += 1
	if _tree_lod != null and _rig != null:
		_tree_lod.tick(Vector2(_rig.position.x, _rig.position.z), _quality_preset)
	if _rig != null and _ground != null and (_near_window != null or _carpet != null):
		var eye := Vector2(_rig.position.x, _rig.position.z)
		var agl := _rig.position.y - _ground.height_at_world(eye.x, eye.y)
		if _near_window != null:
			_near_window.tick(eye, agl)
		if _carpet != null:
			_carpet.tick(_rig.position, agl)
