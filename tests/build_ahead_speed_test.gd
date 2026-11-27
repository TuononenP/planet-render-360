extends SceneTree

## Unit tests for the build-ahead speed optimisations:
## - VegetationMaskNative exact parity with GDScript VegetationMask
## - OsmParseCache LRU hit / eviction
## - FarCityFetcher.remap_far coordinate shift
## - LandmarkImpostor.build_cached_stripped fast path

var _fails: Array[String] = []

func _init() -> void:
	_test_vegetation_mask_parity()
	_test_osm_parse_cache()
	_test_postpass_poi_stamp()
	_test_far_city_remap()
	_test_landmark_impostor_cached_stripped()
	_test_vehicle_plans_split()
	_test_helsinki_dem_guard()
	_test_bilinear_resample_parity()
	_test_tree_lod_native_parity()
	_test_postpass_gate_preempt()
	_test_satellite_tile_lru()
	_test_far_terrain_grid_parity()
	_test_eval_tree_ground_parity()
	_test_settlement_landuse_parity()
	_test_edge_blur_parity()
	if _fails.is_empty():
		print("BUILD AHEAD SPEED TEST OK")
		quit(0)
	else:
		for f in _fails:
			printerr("BUILD AHEAD SPEED FAIL: ", f)
		quit(1)

func _check(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)

func _test_vegetation_mask_parity() -> void:
	if not ClassDB.class_exists("VegetationMaskNative"):
		print("VegetationMaskNative not loaded; skipping native parity check")
		return
	var data := LocationData.new()
	data.grid_size = 32
	data.heights = PackedFloat32Array()
	data.heights.resize(32 * 32)
	data.heights.fill(5.0)
	data.water_level = -3.0
	data.buildings = [
		{"footprint": PackedVector2Array([Vector2(10, 10), Vector2(30, 10), Vector2(30, 25), Vector2(10, 25)]),
			"x": 20.0, "z": 17.5, "size_x": 20.0, "size_z": 15.0},
		{"x": -40.0, "z": -30.0, "size_x": 16.0, "size_z": 12.0},
	]
	data.roads = [
		{"points": PackedVector2Array([Vector2(-60, 0), Vector2(60, 0)]), "width_m": 8.0, "class": "primary", "sidewalk": 3},
		{"points": PackedVector2Array([Vector2(0, -60), Vector2(0, 60)]), "width_m": 3.0, "class": "footway", "sidewalk": 0},
	]
	data.land_polygons = [
		{"class": "grass", "points": PackedVector2Array([Vector2(-80, -80), Vector2(80, -80), Vector2(80, 80), Vector2(-80, 80)]),
			"holes": [PackedVector2Array([Vector2(-10, -10), Vector2(10, -10), Vector2(10, 10), Vector2(-10, 10)])]},
		{"class": "water", "points": PackedVector2Array([Vector2(40, 40), Vector2(70, 40), Vector2(70, 70), Vector2(40, 70)])},
	]
	var g := GroundTruth.new(data)
	VegetationMask.force_script = true
	var script_mask := VegetationMask.new(data, g)
	VegetationMask.force_script = false
	var native_mask := VegetationMask.new(data, g)
	_check(native_mask._native != null, "VegetationMask should instantiate VegetationMaskNative")
	var trees := [Vector3(-20, 5, -20), Vector3(15, 5, -35)]
	script_mask.mark_trees(trees)
	native_mask.mark_trees(trees)
	var masks := [VegetationMask.BUILDING, VegetationMask.ROAD, VegetationMask.ROAD_EDGE,
		VegetationMask.WATER, VegetationMask.TREE, VegetationMask.PAVED,
		VegetationMask.BUILDING | VegetationMask.ROAD_EDGE | VegetationMask.WATER | VegetationMask.PAVED]
	for z in range(-75, 76, 5):
		for x in range(-75, 76, 5):
			var fx := float(x)
			var fz := float(z)
			if script_mask.cover_at(fx, fz) != native_mask.cover_at(fx, fz):
				_fails.append("cover_at mismatch at (%d,%d)" % [x, z])
				return
			if absf(script_mask.built_fraction(fx, fz) - native_mask.built_fraction(fx, fz)) > 1e-4:
				_fails.append("built_fraction mismatch at (%d,%d)" % [x, z])
				return
			for m in masks:
				for margin in [0.0, 1.5]:
					if script_mask.blocked(fx, fz, m, margin) != native_mask.blocked(fx, fz, m, margin):
						_fails.append("blocked mismatch at (%d,%d) mask=%d margin=%.1f" % [x, z, m, margin])
						return

func _test_osm_parse_cache() -> void:
	OsmParseCache.clear()
	var k1 := OsmParseCache.make_key(60.1680, 24.9530, PackedStringArray(["100", "20"]))
	var k2 := OsmParseCache.make_key(60.1684, 24.9530, PackedStringArray(["100", "20"]))
	_check(k1 != k2, "OsmParseCache.make_key must distinguish nearby coords inside one quant cell")
	OsmParseCache.store(k1, {"buildings": [1, 2]})
	var hit := OsmParseCache.take(k1)
	_check(hit.size() == 1 and (hit["buildings"] as Array).size() == 2, "OsmParseCache should return stored entry")
	_check(OsmParseCache.take(k1).is_empty(), "OsmParseCache.take should consume entry to prevent mutation aliasing")
	OsmParseCache.store(k1, {"buildings": [1]})
	for i in range(OsmParseCache.MAX_ENTRIES + 2):
		OsmParseCache.store("k_%d" % i, {"v": i})
	_check(OsmParseCache.take(k1).is_empty(), "OsmParseCache should evict oldest entries past MAX_ENTRIES")
	OsmParseCache.clear()

func _test_postpass_poi_stamp() -> void:
	var raw := '{"elements":[]}'
	var stamped := PostpassFallback.stamp_pois(raw)
	_check(stamped.begins_with(PostpassFallback.POI_STAMP), "stamp_pois must prefix POI_STAMP")
	_check(PostpassFallback.stamp_pois(stamped) == stamped, "stamp_pois should be idempotent")
	var js: Variant = JSON.parse_string(stamped)
	_check(js is Dictionary and bool((js as Dictionary).get("postpass_pois", false)),
		"stamped payload must parse as valid JSON with postpass_pois marker")
	var parsed := OsmParser.parse_features(stamped, 60.168, 24.953)
	_check(parsed is Dictionary and parsed.has("buildings"), "OsmParser must accept stamped payload")

func _test_far_city_remap() -> void:
	var lu := [{"class": "residential", "points": PackedVector2Array([Vector2(10, 20), Vector2(30, 40)]), "holes": []}]
	var tw := [{"x": 100.0, "z": 200.0, "footprint": PackedVector2Array([Vector2(95, 195), Vector2(105, 205)])}]
	var out := FarCityFetcher.remap_far(lu, tw, Vector2(-50.0, 25.0))
	var lu0: Dictionary = out["landuse"][0]
	var tw0: Dictionary = out["towers"][0]
	_check((lu0["points"] as PackedVector2Array)[0].is_equal_approx(Vector2(-40.0, 45.0)),
		"remap_far should shift landuse points by offset")
	_check(is_equal_approx(float(tw0["x"]), 50.0) and is_equal_approx(float(tw0["z"]), 225.0),
		"remap_far should shift tower x/z by offset")
	# Original arrays must not be mutated.
	_check(is_equal_approx(float(tw[0]["x"]), 100.0), "remap_far must not mutate input tower dict")

func _test_landmark_impostor_cached_stripped() -> void:
	LandmarkImpostor.clear_view_cache()
	var box := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(20.0, 50.0, 20.0)
	box.mesh = bm
	var model := Node3D.new()
	model.name = "Model"
	model.add_child(box)
	var root := Node3D.new()
	root.name = "TestTower"
	root.add_child(model)
	var mode := LandmarkImpostor.apply_if_far(root, LandmarkImpostor.STRIP_REAL_M + 500.0, "test_tower_cache", true)
	_check(mode == "stripped", "far landmark past STRIP_REAL_M should strip real parts")
	var stripped_count := root.get_child_count()
	root.free()
	var fast := LandmarkImpostor.build_cached_stripped("test_tower_cache", LandmarkImpostor.STRIP_REAL_M + 800.0)
	_check(fast != null, "build_cached_stripped should return cached impostor node")
	if fast != null:
		_check(fast.get_child_count() == stripped_count and stripped_count == 1 and fast.get_child(0) is MeshInstance3D,
			"cached stripped node should match stripped child tree (1 Impostor child)")
		_check(bool(fast.get_meta("impostor_only", false)), "cached stripped node should be marked impostor_only")
		fast.free()
	_check(LandmarkImpostor.build_cached_stripped("test_tower_cache", LandmarkImpostor.STRIP_REAL_M - 100.0) == null,
		"build_cached_stripped must return null within STRIP_REAL_M")
	LandmarkImpostor.clear_view_cache()

func _test_vehicle_plans_split() -> void:
	var data := LocationData.new()
	RenderSettings.apply_preset(data, RenderSettings.Preset.ULTRA)
	data.grid_size = 16
	data.heights = PackedFloat32Array()
	data.heights.resize(16 * 16)
	data.heights.fill(5.0)
	data.water_level = -3.0
	data.railways = [{"class": "tram", "points": PackedVector2Array([Vector2(-100, 0), Vector2(100, 0)])}]
	var ground := GroundTruth.new(data)
	var plans := VehicleMover.compute_plans(data, ground)
	_check(plans.has("Tram") and plans.has("Train"), "compute_plans should return Tram and Train plans")
	_check(not data.has_meta(VehicleMover.PLANS_META), "compute_plans must not mutate LocationData meta")
	VehicleMover.store_plans(data, ground, plans)
	_check(data.has_meta(VehicleMover.PLANS_META) and data.get_meta(VehicleMover.PLANS_GROUND) == ground,
		"store_plans should record PLANS_META and PLANS_GROUND on LocationData")

func _test_helsinki_dem_guard() -> void:
	var data := LocationData.new()
	data.grid_size = 8
	data.heights = PackedFloat32Array()
	data.heights.resize(64)
	data.heights.fill(10.0)
	data.dem_source = {"source_zoom": 14, "metres_per_px": 5.0, "ground_model": "mml"}
	data.ground_model = {"size": Vector2i(4, 4), "values": PackedFloat32Array([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]),
		"origin": Vector2(0, 100), "cell": Vector2(10, 10)}
	_check(not HelsinkiDem.apply(data), "HelsinkiDem.apply must skip non-Helsinki ground_model ids (e.g. mml)")

func _test_bilinear_resample_parity() -> void:
	if not ClassDB.class_exists("GridFilters") or not ClassDB.class_has_method("GridFilters", "bilinear_resample"):
		print("GridFilters.bilinear_resample not loaded; skipping parity check")
		return
	var src := PackedFloat32Array()
	src.resize(16)
	for j in 4:
		for i in 4:
			src[j * 4 + i] = float(i * 3 + j * 7)
	var fx := PackedFloat32Array([0.0, 0.5, 1.25, 2.75, 3.0])
	var fy := PackedFloat32Array([0.0, 0.75, 1.5, 2.5, 3.0])
	var out: PackedFloat32Array = ClassDB.class_call_static("GridFilters", "bilinear_resample", src, 4, 4, fx, fy)
	_check(out.size() == 25, "bilinear_resample output size should be fx.size()*fy.size()")
	for z in 5:
		var y0 := mini(int(fy[z]), 2)
		var ty := fy[z] - float(y0)
		for x in 5:
			var x0 := mini(int(fx[x]), 2)
			var tx := fx[x] - float(x0)
			var a := lerpf(src[y0 * 4 + x0], src[y0 * 4 + x0 + 1], tx)
			var b := lerpf(src[(y0 + 1) * 4 + x0], src[(y0 + 1) * 4 + x0 + 1], tx)
			var expect := lerpf(a, b, ty)
			if absf(out[z * 5 + x] - expect) > 1e-4:
				_fails.append("bilinear_resample mismatch at (%d,%d): got %.4f expect %.4f" % [x, z, out[z * 5 + x], expect])
				return

func _test_tree_lod_native_parity() -> void:
	if not ClassDB.class_exists("CanopyKernels") or not ClassDB.class_has_method("CanopyKernels", "tree_state"):
		print("CanopyKernels.tree_state not loaded; skipping parity check")
		return
	var plan := {"pos": [], "sp": [], "scale": [], "real": []}
	var sps := ["oak", "birch", "spruce"]
	for i in 60:
		var ang := float(i) * 0.43
		var r := 20.0 + float(i) * 12.0
		(plan["pos"] as Array).append(Vector3(cos(ang) * r, float(i % 7), sin(ang) * r))
		(plan["sp"] as Array).append(sps[i % sps.size()])
		(plan["scale"] as Array).append(Vector2(0.8 + float(i % 5) * 0.1, 1.0))
		(plan["real"] as Array).append(0)
	var ctx := {"m2u": 1.0, "season": LocationData.Season.AUTUMN, "full_r": 120.0,
		"mid_r": 300.0, "budget": 30, "snow": 0.0, "sway": 0.0}
	var was := TreeLod._native
	TreeLod._native = false
	var s_script := TreeLod.state(plan, ctx)
	var a_script := TreeLod.assign(s_script, Vector2(10.0, -5.0))
	TreeLod._native = true
	var s_native := TreeLod.state(plan, ctx)
	var a_native := TreeLod.assign(s_native, Vector2(10.0, -5.0))
	TreeLod._native = was
	_check(s_script["sector"] == s_native["sector"], "TreeLod native sector parity")
	var r1: PackedFloat32Array = s_script["rows"]
	var r2: PackedFloat32Array = s_native["rows"]
	_check(r1.size() == r2.size(), "TreeLod native rows size parity")
	for k in mini(r1.size(), r2.size()):
		if absf(r1[k] - r2[k]) > 1e-4:
			_fails.append("TreeLod native row[%d] mismatch: %.5f vs %.5f" % [k, r1[k], r2[k]])
			return
	_check(a_script["lod"] == a_native["lod"] and a_script["dropped"] == a_native["dropped"],
		"TreeLod native assign lod/dropped parity")
	var g1: Dictionary = a_script["groups"]
	var g2: Dictionary = a_native["groups"]
	_check(g1.size() == g2.size(), "TreeLod native assign group count parity")
	for key in g1:
		if not g2.has(key) or int(g1[key][2]) != int(g2[key][2]):
			_fails.append("TreeLod native assign group %s mismatch" % str(key))
			return

func _test_postpass_gate_preempt() -> void:
	PostpassGate.reset()
	var low_node := Node.new()
	low_node.set_meta(PostpassGate.LOW_META, true)
	var live_node := Node.new()
	var log: Array[String] = []
	PostpassGate.enter(low_node, func() -> void: log.append("low_start"),
		func(_r: String) -> void: log.append("low_skip"), false, 10.0,
		func() -> void: log.append("low_preempt"))
	_check(PostpassGate.holds(low_node), "low request should hold idle slot")
	PostpassGate.enter(live_node, func() -> void: log.append("live_start"),
		func(_r: String) -> void: log.append("live_skip"), true, 10.0)
	_check(PostpassGate.holds(live_node), "urgent live request must preempt in-flight low request")
	_check(log == ["low_start", "low_preempt", "live_start"],
		"preempt sequence mismatch: %s" % str(log))
	_check(PostpassGate.waiting() == 1, "preempted low request should be re-queued")
	PostpassGate.reset()
	low_node.free()
	live_node.free()

func _test_satellite_tile_lru() -> void:
	SatelliteFetcher.clear_static_caches()
	var img := Image.create(4, 4, false, Image.FORMAT_RGB8)
	SatelliteFetcher._cache_put("k0", img)
	_check(SatelliteFetcher._cache_get("k0") == img, "SatelliteFetcher tile LRU should return cached image")
	for i in range(1, SatelliteFetcher.TILE_CACHE_MAX + 5):
		SatelliteFetcher._cache_put("k%d" % i, img)
	_check(SatelliteFetcher._cache_get("k0") == null, "SatelliteFetcher tile LRU should evict oldest entries")
	SatelliteFetcher.clear_static_caches()

func _test_far_terrain_grid_parity() -> void:
	if not ClassDB.class_exists("FarKernels") or not ClassDB.class_has_method("FarKernels", "far_terrain_grid"):
		print("FarKernels.far_terrain_grid not loaded; skipping parity check")
		return
	var data := LocationData.new()
	data.latitude = 60.17
	data.longitude = 24.94
	data.grid_size = 16
	data.heights = PackedFloat32Array()
	data.heights.resize(256)
	data.heights.fill(5.0)
	data.water_level = 0.0
	data.far_grid_size = 16
	data.far_heights = PackedFloat32Array()
	data.far_heights.resize(256)
	for i in 256:
		data.far_heights[i] = float(i % 16) * 2.0
	var ground := GroundTruth.new(data)
	var was := FarSampler._native
	FarSampler._native = false
	var m_script := FarTerrainBuilder._far_terrain(data, ground)
	FarSampler._native = true
	var m_native := FarTerrainBuilder._far_terrain(data, ground)
	FarSampler._native = was
	var a1 := m_script.mesh.surface_get_arrays(0)
	var a2 := m_native.mesh.surface_get_arrays(0)
	var v1: PackedVector3Array = a1[Mesh.ARRAY_VERTEX]
	var v2: PackedVector3Array = a2[Mesh.ARRAY_VERTEX]
	_check(v1.size() == v2.size(), "far_terrain_grid vertex count parity")
	_check((a1[Mesh.ARRAY_INDEX] as PackedInt32Array) == (a2[Mesh.ARRAY_INDEX] as PackedInt32Array),
		"far_terrain_grid index parity")
	for i in mini(v1.size(), v2.size()):
		if v1[i].distance_to(v2[i]) > 1e-3:
			_fails.append("far_terrain_grid vertex %d mismatch: %s vs %s" % [i, v1[i], v2[i]])
			break
	m_script.free()
	m_native.free()

func _test_eval_tree_ground_parity() -> void:
	if not ClassDB.class_exists("CanopyKernels") or not ClassDB.class_has_method("CanopyKernels", "eval_tree_ground"):
		print("CanopyKernels.eval_tree_ground not loaded; skipping parity check")
		return
	var data := LocationData.new()
	data.latitude = 60.17
	data.longitude = 24.94
	data.grid_size = 16
	data.heights = PackedFloat32Array()
	data.heights.resize(256)
	for z in 16:
		for x in 16:
			data.heights[z * 16 + x] = float(x) * 3.0 + float(z) * 0.5
	data.water_level = 5.0
	var ground := GroundTruth.new(data)
	var pts := PackedVector2Array([Vector2(-100, -100), Vector2(0, 0), Vector2(200, 150), Vector2(-300, 400)])
	var res := VegetationBuilder.eval_ground_batch(pts, ground, 500.0, 1.25)
	var ok: PackedByteArray = res["ok"]
	var hs: PackedFloat32Array = res["heights"]
	_check(ok.size() == pts.size() and hs.size() == pts.size(), "eval_tree_ground array sizes")
	for i in pts.size():
		var p := pts[i]
		var dry := ground.water_at(p.x, p.y) <= 0.0
		var flat := ground.slope_at(p.x, p.y) <= 1.25
		var hy := ground.height_at_world(p.x, p.y)
		var below_tl := ground.asl_y(hy) <= 500.0
		var want_ok := dry and flat and below_tl
		_check((ok[i] != 0) == want_ok, "eval_tree_ground status mismatch at %d" % i)
		if want_ok:
			_check(absf(hs[i] - hy) < 1e-3, "eval_tree_ground height mismatch at %d: %s vs %s" % [i, hs[i], hy])

func _test_settlement_landuse_parity() -> void:
	if not ClassDB.class_exists("CityKernels") or not ClassDB.class_has_method("CityKernels", "settlement_landuse"):
		print("CityKernels.settlement_landuse not loaded; skipping parity check")
		return
	var data := LocationData.new()
	data.origin_m = Vector2(37.5, 62.0)
	data.far_landuse = [
		{"class": "residential", "points": PackedVector2Array([
			Vector2(-600, -600), Vector2(600, -600), Vector2(600, 600), Vector2(-600, 600)]),
			"holes": [PackedVector2Array([
				Vector2(-200, -200), Vector2(200, -200), Vector2(200, 200), Vector2(-200, 200)])]},
		{"class": "industrial", "points": PackedVector2Array([
			Vector2(1000, -400), Vector2(1800, -400), Vector2(1800, 400), Vector2(1000, 400)]),
			"holes": []},
	]
	var was := SettlementMap._native
	SettlementMap._native = false
	var m_script := SettlementMap._build(data)
	SettlementMap._native = true
	var m_native := SettlementMap._build(data)
	SettlementMap._native = was
	_check(m_script.score == m_native.score, "settlement_landuse score parity")
	_check(m_script.cls == m_native.cls, "settlement_landuse cls parity")

func _test_edge_blur_parity() -> void:
	if not ClassDB.class_exists("GridFilters") or not ClassDB.class_has_method("GridFilters", "edge_blur"):
		print("GridFilters.edge_blur not loaded; skipping parity check")
		return
	var size := 16
	var src := PackedFloat32Array()
	src.resize(size * size)
	for i in size * size:
		src[i] = sin(float(i) * 0.37) * 10.0 + (20.0 if (i % size) > 8 else 0.0)
	var dst_script := PackedFloat32Array()
	dst_script.resize(size * size)
	var dst_native := PackedFloat32Array()
	dst_native.resize(size * size)
	var was := BareEarth._native
	BareEarth._native = false
	GroundTruth._blur_pass(src, dst_script, size)
	BareEarth._native = true
	GroundTruth._blur_pass(src, dst_native, size)
	BareEarth._native = was
	for i in size * size:
		if absf(dst_script[i] - dst_native[i]) > 1e-4:
			_fails.append("edge_blur mismatch at %d: %s vs %s" % [i, dst_script[i], dst_native[i]])
			break
