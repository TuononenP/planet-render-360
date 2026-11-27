extends SceneTree

## Walking up stairs, ramps, and bridges (including bridges over water):
##   tools/godot_bg.sh --headless --script tests/walk_surface_test.gd

const CACHE := "user://walk_surface_test_cache"

var failures: Array[String] = []

func _init() -> void:
	_run()

func _check(ok: bool, what: String) -> void:
	if not ok:
		failures.append(what)

func _run() -> void:
	CacheStore.dir_override = CACHE
	PlaceThumb.dir_override = CACHE + "/thumbs"
	WorldCache.dir_override = CACHE + "/worlds"
	DirAccess.make_dir_recursive_absolute(CACHE)
	_maths()
	await _walking_scene()
	_clean(CACHE)
	CacheStore.dir_override = ""
	PlaceThumb.dir_override = ""
	WorldCache.dir_override = ""
	if failures.is_empty():
		print("walk_surface_test: PASS")
		quit(0)
	else:
		for f in failures:
			printerr("FAIL: " + f)
		quit(1)

static func _clean(dir_path: String) -> void:
	for f in DirAccess.get_files_at(dir_path):
		DirAccess.remove_absolute(dir_path.path_join(f))
	for d in DirAccess.get_directories_at(dir_path):
		_clean(dir_path.path_join(d))
	DirAccess.remove_absolute(dir_path)

static func _quad_mesh(quads: Array) -> ArrayMesh:
	var verts := PackedVector3Array()
	var indices := PackedInt32Array()
	for q: Array in quads:
		var base := verts.size()
		verts.append(q[0])
		verts.append(q[1])
		verts.append(q[2])
		verts.append(q[3])
		indices.append_array([base, base + 1, base + 2, base, base + 2, base + 3])
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_INDEX] = indices
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	MeshArrays.keep_surface(m, arrays)
	return m

func _maths() -> void:
	# 1. Staircase: 12 treads rising 0.18 m each from z = 0 to z = -3.6, width 3 m.
	var stair_quads: Array = []
	for i in 12:
		var y := float(i + 1) * 0.18
		var z0 := -float(i) * 0.3
		var z1 := -float(i + 1) * 0.3
		stair_quads.append([
			Vector3(-1.5, y, z0), Vector3(1.5, y, z0),
			Vector3(1.5, y, z1), Vector3(-1.5, y, z1)])
	var root_stairs := Node3D.new()
	var mi_stairs := MeshInstance3D.new()
	mi_stairs.name = "Stairs"
	mi_stairs.mesh = _quad_mesh(stair_quads)
	root_stairs.add_child(mi_stairs)
	var ws_stairs := WalkSurface.from_world(root_stairs)

	var foot := 0.0
	for i in 12:
		var z := -(float(i) + 0.5) * 0.3
		var h := ws_stairs.surface_y_at(Vector2(0.0, z), foot + WalkSurface.MAX_STEP_UP_M)
		_check(absf(h - float(i + 1) * 0.18) < 0.01,
			"stair tread %d height: %.3f (expected %.3f)" % [i + 1, h, float(i + 1) * 0.18])
		foot = maxf(0.0, h)
	_check(absf(foot - 2.16) < 0.02, "reached top of 12-step flight: %.2f m" % foot)

	# Walking back down the stairs descends cleanly.
	for i in range(11, -1, -1):
		var z := -(float(i) + 0.5) * 0.3
		var h := ws_stairs.surface_y_at(Vector2(0.0, z), foot + WalkSurface.MAX_STEP_UP_M)
		_check(absf(h - float(i + 1) * 0.18) < 0.01,
			"descending tread %d height: %.3f" % [i + 1, h])
		foot = maxf(0.0, h)
	root_stairs.free()

	# 2. Sloped bridge ramp + flat span at y = 5.0 + parapet top at y = 6.0.
	var bridge_quads: Array = [
		# Approach ramp: z = 0..10, y rises linearly 0.0 -> 5.0
		[Vector3(-2.0, 0.0, 0.0), Vector3(2.0, 0.0, 0.0),
		 Vector3(2.0, 5.0, -10.0), Vector3(-2.0, 5.0, -10.0)],
		# Flat deck: z = -10..-30, y = 5.0
		[Vector3(-2.0, 5.0, -10.0), Vector3(2.0, 5.0, -10.0),
		 Vector3(2.0, 5.0, -30.0), Vector3(-2.0, 5.0, -30.0)],
		# Parapet top along east edge: x = 1.8..2.2, y = 6.0 (1.0 m above deck)
		[Vector3(1.8, 6.0, -10.0), Vector3(2.2, 6.0, -10.0),
		 Vector3(2.2, 6.0, -30.0), Vector3(1.8, 6.0, -30.0)],
	]
	var root_bridge := Node3D.new()
	var mi_bridge := MeshInstance3D.new()
	mi_bridge.name = "Road_bridge"
	mi_bridge.mesh = _quad_mesh(bridge_quads)
	root_bridge.add_child(mi_bridge)
	var ws_bridge := WalkSurface.from_world(root_bridge)

	# Smooth linear interpolation along the ramp (not jumping to tri_hi = 5.0).
	var mid_ramp := ws_bridge.surface_y_at(Vector2(0.0, -4.0), 3.0)
	_check(absf(mid_ramp - 2.0) < 0.02, "ramp interpolates smoothly at z=-4: %.3f (expected 2.0)" % mid_ramp)

	# Under-bridge walker at y = 0.0 does NOT jump onto the deck at y = 5.0.
	var under := ws_bridge.surface_y_at(Vector2(0.0, -20.0), 0.0 + WalkSurface.MAX_STEP_UP_M)
	_check(under == -INF, "walker under 5 m bridge stays on ground: %.2f" % under)

	# Walker on the deck at y = 5.0 stays at y = 5.0 and does NOT climb the 1.0 m parapet.
	var on_deck := ws_bridge.surface_y_at(Vector2(1.9, -20.0), 5.0 + WalkSurface.MAX_STEP_UP_M)
	_check(absf(on_deck - 5.0) < 0.02, "walker on deck does not climb 1 m parapet: %.3f" % on_deck)

	# Ray hit on the bridge deck.
	var hit := ws_bridge.ray_hit_local(Vector3(0.0, 10.0, -15.0), Vector3(0.0, -1.0, -1.0).normalized())
	_check(hit != Vector3.INF and absf(hit.y - 5.0) < 0.02 and absf(hit.z + 20.0) < 0.05,
		"ray hits bridge deck at (0, 5, -20): %s" % hit)
	var miss := ws_bridge.ray_hit_local(Vector3(0.0, 10.0, -15.0), Vector3(0.0, 1.0, 0.0))
	_check(miss == Vector3.INF, "upward ray misses bridge deck")
	root_bridge.free()

func _flat(lat: float, lon: float, name: String) -> LocationData:
	var flat := LocationData.new()
	flat.grid_size = 32
	flat.heights.resize(32 * 32)
	for i in 32 * 32:
		flat.heights[i] = 3.0
	flat.place_name = name
	flat.latitude = lat
	flat.longitude = lon
	return flat

func _hold_w(view: View360, steps: int, dt: float) -> void:
	var key := InputEventKey.new()
	key.keycode = KEY_W
	key.pressed = true
	Input.parse_input_event(key)
	Input.flush_buffered_events()
	for i in steps:
		view._walk.process_keys(view, dt)
	var rel := InputEventKey.new()
	rel.keycode = KEY_W
	Input.parse_input_event(rel)
	Input.flush_buffered_events()

func _walking_scene() -> void:
	var view := View360.new()
	root.add_child(view)
	view.set_anchors_preset(Control.PRESET_TOP_LEFT)
	view.size = Vector2(1280, 800)
	await process_frame
	view._wiki.offline_mode = true
	if view._horizon != null and view._horizon._fetcher != null:
		view._horizon._fetcher.offline_mode = true
	view._weather.queue_free()
	view._weather = null

	# Build a scene with a river across z = -60..-20, a dummy building so RoadBuilder runs,
	# and a footbridge + staircase added into the world's Roads layer.
	var data := _flat(60.4518, 22.2666, "BridgeTown")
	data.buildings = [{"x": 150.0, "z": 150.0, "height": 10.0, "footprint": PackedVector2Array([
		Vector2(145, 145), Vector2(155, 145), Vector2(155, 155), Vector2(145, 155)])}]
	data.land_polygons = [{"class": "water", "points": PackedVector2Array([
		Vector2(-120, -60), Vector2(120, -60), Vector2(120, -20), Vector2(-120, -20)])}]
	# Real OSM bridge way across the river at x = 0 from z = -10 to z = -70.
	data.roads = [
		{"points": PackedVector2Array([Vector2(0, 10), Vector2(0, -10)]),
		 "width_m": 4.0, "class": "footway"},
		{"points": PackedVector2Array([Vector2(0, -10), Vector2(0, -70)]),
		 "width_m": 5.0, "class": "footway", "bridge": true, "layer": 1},
		{"points": PackedVector2Array([Vector2(0, -70), Vector2(0, -90)]),
		 "width_m": 4.0, "class": "footway"},
	]
	view.show_location(data)
	await process_frame
	await process_frame

	var gy := view._ground.height_at_world(0, -5)
	_check(view._ground.water_at(0, -40) > ViewWalk.DRY_M,
		"river midstream is deep water: %.2f" % view._ground.water_at(0, -40))

	# 1. Walking into the river beside the bridge (x = 40) stops at the bank.
	view._rig.position = Vector3(40.0, ViewWalk.foot_y(data, view._ground, Vector2(40, -14)), -14.0)
	view._rig.set_look(0.0, 0.0)
	view._walk._moving = false
	_hold_w(view, 40, 0.1)
	_check(view._rig.position.z > -22.0,
		"walking into the river away from the bridge stops on shore: z=%.2f" % view._rig.position.z)

	# 2. Walking north onto the bridge at x = 0 crosses the river and rises onto the deck.
	view._rig.position = Vector3(0.0, ViewWalk.foot_y(data, view._ground, Vector2(0, -5)), -5.0)
	view._rig.set_look(0.0, 0.0)
	view._walk._moving = false
	var max_y := view._rig.position.y
	var key := InputEventKey.new()
	key.keycode = KEY_W
	key.pressed = true
	Input.parse_input_event(key)
	Input.flush_buffered_events()
	for i in 120:
		view._walk.process_keys(view, 0.15)
		max_y = maxf(max_y, view._rig.position.y)
	var rel := InputEventKey.new()
	rel.keycode = KEY_W
	Input.parse_input_event(rel)
	Input.flush_buffered_events()
	_check(view._rig.position.z < -72.0,
		"walker crosses the bridge over the river to the far bank: z=%.2f" % view._rig.position.z)
	_check(max_y > gy + ViewWalk.EYE_M + 0.5,
		"walker climbed onto the elevated bridge deck: max_y=%.2f vs bank eye=%.2f" % [max_y, gy + ViewWalk.EYE_M])

	# 3. Click-to-walk onto the bridge deck mid-river succeeds (not rejected as water).
	view._rig.position = Vector3(0.0, ViewWalk.foot_y(data, view._ground, Vector2(0, -5)), -5.0)
	_check(view._walk.walk_to(view, Vector2(0.0, -40.0)),
		"walk_to succeeds on a bridge over deep water")
	if view._visit_tween != null:
		view._visit_tween.kill()

	# 4. Walking sideways off the bridge edge over the river stops at the bridge edge.
	var deck_eye := view._walk.foot_y_at(view, Vector2(0.0, -40.0))
	view._rig.position = Vector3(0.0, deck_eye, -40.0)
	view._rig.set_look(-PI * 0.5, 0.0) # facing +X (off the bridge side)
	view._walk._moving = false
	_hold_w(view, 40, 0.1)
	_check(view._rig.position.x < 4.5,
		"cannot walk off the side of a bridge into deep water: x=%.2f" % view._rig.position.x)

	# 5. Walking up a staircase added in the Roads layer climbs every tread.
	var stair_quads: Array = []
	for i in 16:
		var y := gy + float(i + 1) * 0.2
		var z0 := 40.0 - float(i) * 0.35
		var z1 := 40.0 - float(i + 1) * 0.35
		stair_quads.append([
			Vector3(-12.0, y, z0), Vector3(-8.0, y, z0),
			Vector3(-8.0, y, z1), Vector3(-12.0, y, z1)])
	# Top landing at y = gy + 3.2, z = 34.4..30.0
	stair_quads.append([
		Vector3(-12.0, gy + 3.2, 34.4), Vector3(-8.0, gy + 3.2, 34.4),
		Vector3(-8.0, gy + 3.2, 30.0), Vector3(-12.0, gy + 3.2, 30.0)])
	var mi_st := MeshInstance3D.new()
	mi_st.name = "Stairs_Test"
	mi_st.set_meta("lod_layer", "Roads")
	mi_st.mesh = _quad_mesh(stair_quads)
	view._generated.add_child(mi_st)
	view._walk._surface.invalidate()

	view._rig.position = Vector3(-10.0, gy + ViewWalk.EYE_M, 42.0)
	view._rig.set_look(0.0, 0.0)
	view._walk._moving = false
	_hold_w(view, 28, 0.08) # ~9 m north: from z = 42 to z = 33 (on top landing 34.4..30.0)
	_check(view._rig.position.z < 34.4 and view._rig.position.z > 30.0 \
			and view._rig.position.y > gy + 3.0 + ViewWalk.EYE_M - 0.3,
		"walker climbed 3.2 m staircase to top landing: pos=%s (target y=%.2f)" % [
			view._rig.position, gy + 3.2 + ViewWalk.EYE_M])

	# Turn around and walk back down the stairs to the ground at z = 42.
	view._rig.set_look(PI, 0.0)
	_hold_w(view, 32, 0.08)
	_check(view._rig.position.z > 40.5 and absf(view._rig.position.y - (gy + ViewWalk.EYE_M)) < 0.4,
		"walker descended staircase back to ground: pos=%s (target y=%.2f)" % [
			view._rig.position, gy + ViewWalk.EYE_M])

	view.queue_free()
	await process_frame
