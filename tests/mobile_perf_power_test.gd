extends SceneTree

## Headless: tools/godot_bg.sh --headless --path . --script tests/mobile_perf_power_test.gd
## Verifies the mobile rendering speed & battery-life optimizations:
##  - 3-stage stillness FPS ladder (60 -> 30 -> 10)
##  - OS thermal & Battery Saver proactive governor stepping
##  - Mobile shadow atlas / reach / FSR spatial upscaling / terrain posts
##  - MobileLuts (water + cloud 256x256 mipmapped LUTs)
##  - BuildingOccluder (merged ArrayOccluder3D from large buildings)
##  - GroundMaterial mobile shader fast path & PbrTextures mutation check

var _failures: Array[String] = []

func _init() -> void:
	_test_governor_power_and_idle()
	_test_mobile_render_budgets()
	_test_mobile_luts()
	_test_building_occluder()
	_test_mobile_shaders_and_pbr()
	StaticCaches.release_all()
	if _failures.is_empty():
		print("MOBILE PERF POWER OK: idle ladder, thermal/battery saver, budgets, LUTs, occluders, shaders")
		quit(0)
	else:
		for f in _failures:
			printerr("MOBILE PERF POWER FAIL: ", f)
		quit(1)

func _check(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)

func _test_governor_power_and_idle() -> void:
	var g := QualityGovernor.new()
	g.detail_enabled = true
	g.display_hz = 120.0
	g.ceiling_step = RenderSettings.Preset.HIGH
	g.step = RenderSettings.Preset.HIGH
	var vp := SubViewport.new()
	var env := Environment.new()
	g.viewport = vp
	g.environment = env
	g._apply()
	_check(g.effective_fps_cap() == 60, "healthy mobile cap should be 60, got %d" % g.effective_fps_cap())
	_check(is_equal_approx(vp.mesh_lod_threshold, 1.0), "healthy LOD threshold should be 1.0")

	# 3-stage stillness ladder: 60 -> 30 -> 10 -> 60 on wake.
	g.set_still(true)
	_check(g.effective_fps_cap() == 30, "still cap should be 30, got %d" % g.effective_fps_cap())
	g.set_deep_still(true)
	_check(g.effective_fps_cap() == 10, "deep_still cap should be 10, got %d" % g.effective_fps_cap())
	g.set_still(false)
	_check(not g.deep_still and g.effective_fps_cap() == 60, "waking from still must clear deep_still and restore 60")

	# Proactive thermal stepping: fair -> 45 fps + hot + LOD 2.0; serious -> 30 fps + no MSAA + LOD 3.0.
	g.set_thermal_state(PowerMonitor.Thermal.FAIR)
	_check(g.is_hot(), "FAIR thermal state should report is_hot()")
	_check(g.effective_fps_cap() == 45, "FAIR thermal state should cap at 45, got %d" % g.effective_fps_cap())
	_check(is_equal_approx(vp.mesh_lod_threshold, 2.0), "FAIR thermal LOD threshold should be 2.0")

	g.set_thermal_state(PowerMonitor.Thermal.SERIOUS)
	_check(g.effective_fps_cap() == 30, "SERIOUS thermal state should cap at 30, got %d" % g.effective_fps_cap())
	_check(vp.msaa_3d == Viewport.MSAA_DISABLED, "SERIOUS thermal state should disable MSAA")
	_check(is_equal_approx(vp.mesh_lod_threshold, 3.0), "SERIOUS thermal LOD threshold should be 3.0")

	g.set_thermal_state(PowerMonitor.Thermal.NOMINAL)
	_check(not g.is_hot() and g.effective_fps_cap() == 60, "NOMINAL thermal should restore 60 fps")

	# Battery saver forces 30 fps + no MSAA + LOD 3.0, and scales down-fps so
	# a steady 29.5 fps at the 30 cap does NOT falsely step down render scale.
	g.set_battery_saver(true)
	_check(g.is_hot() and g.effective_fps_cap() == 30, "battery saver should cap at 30 fps")
	_check(vp.msaa_3d == Viewport.MSAA_DISABLED, "battery saver should disable MSAA")
	_check(is_equal_approx(vp.mesh_lod_threshold, 3.0), "battery saver LOD threshold should be 3.0")
	var step_before := g.step
	var det_before := g.detail_step
	_check(g.adapt(29.5) == step_before and g.detail_step == det_before,
		"steady 29.5 fps under 30-fps battery saver cap must not step down quality")
	g.set_battery_saver(false)

	# PowerMonitor test overrides + immediate poll_power_now().
	PowerMonitor.thermal_override = PowerMonitor.Thermal.SERIOUS
	PowerMonitor.low_power_override = true
	_check(PowerMonitor.thermal_state() == PowerMonitor.Thermal.SERIOUS, "PowerMonitor thermal override")
	_check(PowerMonitor.battery_saver_active(), "PowerMonitor low_power_override should activate battery_saver")
	g.set_battery_saver(false)
	g.set_thermal_state(PowerMonitor.Thermal.NOMINAL)
	g.poll_power_now()
	_check(g.thermal_state == PowerMonitor.Thermal.SERIOUS and g.battery_saver, "poll_power_now should apply PowerMonitor immediately")
	PowerMonitor.thermal_override = -1
	PowerMonitor.low_power_override = null

	vp.free()
	g.free()

func _test_mobile_render_budgets() -> void:
	var f_bal := RenderQuality.features_for(RenderSettings.Preset.BALANCED, false)
	var f_hi := RenderQuality.features_for(RenderSettings.Preset.HIGH, false)
	_check(int(f_bal["shadow_atlas"]) == 1024, "mobile Balanced shadow atlas should be 1024")
	_check(int(f_hi["shadow_atlas"]) == 2048, "mobile High shadow atlas should be 2048")
	_check(is_equal_approx(RenderSettings.shadow_distance_for(RenderSettings.Preset.BALANCED, false), 600.0),
		"mobile Balanced shadow distance should be 600 m")
	_check(is_equal_approx(RenderSettings.shadow_distance_for(RenderSettings.Preset.HIGH, false), 1000.0),
		"mobile High shadow distance should be 1000 m")
	_check(RenderSettings.terrain_mesh_posts_for(RenderSettings.Preset.HIGH, false) == 128,
		"mobile High terrain posts should be 128")
	_check(RenderSettings.terrain_mesh_posts_for(RenderSettings.Preset.HIGH, true) == 192,
		"desktop High terrain posts must remain 192")
	var vp := SubViewport.new()
	RenderQuality.apply_viewport(vp, RenderSettings.Preset.HIGH, false)
	_check(vp.scaling_3d_mode == Viewport.SCALING_3D_MODE_FSR, "mobile viewport should enable FSR spatial upscaling")
	RenderQuality.apply_viewport(vp, RenderSettings.Preset.HIGH, true)
	_check(vp.scaling_3d_mode == Viewport.SCALING_3D_MODE_BILINEAR, "desktop viewport should keep bilinear scaling")
	vp.free()
	_check(StreetLights.MAX_LIGHTS_MOBILE <= 32, "mobile street lights cap should be <= 32")
	_check(LodRing.MERGE_CELL_M_MOBILE == 200.0, "mobile merge cell should be 200 m")

func _test_mobile_luts() -> void:
	var w := MobileLuts.water_lut()
	var c := MobileLuts.cloud_lut()
	_check(w != null and w.get_width() == MobileLuts.SIZE and w.get_height() == MobileLuts.SIZE,
		"water_lut should be 256x256")
	_check(c != null and c.get_width() == MobileLuts.SIZE and c.get_height() == MobileLuts.SIZE,
		"cloud_lut should be 256x256")
	MobileLuts.clear_cache()

func _test_building_occluder() -> void:
	var data := LocationData.new()
	data.latitude = 48.8566
	data.longitude = 2.3522
	data.grid_size = 8
	data.heights.resize(64)
	data.buildings = [
		{"x": 40.0, "z": -50.0, "size_x": 24.0, "size_z": 18.0, "height": 22.0},
		{"x": -30.0, "z": 60.0, "size_x": 30.0, "size_z": 20.0, "height": 18.0,
			"footprint": PackedVector2Array([Vector2(-45, 50), Vector2(-15, 50), Vector2(-15, 70), Vector2(-45, 70)])},
		# L-shaped footprint (~45% fill ratio): must be rejected to prevent false occlusion.
		{"x": 80.0, "z": 80.0, "size_x": 40.0, "size_z": 40.0, "height": 25.0,
			"footprint": PackedVector2Array([Vector2(60, 60), Vector2(100, 60), Vector2(100, 70), Vector2(70, 70), Vector2(70, 100), Vector2(60, 100)])},
		# Courtyard building with hole: must be rejected.
		{"x": -80.0, "z": -80.0, "size_x": 40.0, "size_z": 40.0, "height": 25.0,
			"holes": [PackedVector2Array([Vector2(-90, -90), Vector2(-70, -90), Vector2(-70, -70), Vector2(-90, -70)])]},
		# Elevated bridge/skyway (min_height > 0): must be rejected.
		{"x": 20.0, "z": 20.0, "size_x": 20.0, "size_z": 20.0, "height": 25.0, "min_height": 6.0},
		{"x": 10.0, "z": 10.0, "size_x": 4.0, "size_z": 4.0, "height": 5.0},  # too small: skipped
		{"x": 900.0, "z": 0.0, "size_x": 40.0, "size_z": 40.0, "height": 30.0},  # too far: skipped
	]
	var ground := GroundTruth.new(data)
	var root := Node3D.new()
	var n := BuildingOccluder.build(root, data, ground, Vector2.ZERO)
	_check(n == 2, "BuildingOccluder should build 2 occluder boxes, got %d" % n)
	var occ := root.get_node_or_null("BuildingOccluders") as OccluderInstance3D
	_check(occ != null and occ.occluder is ArrayOccluder3D, "BuildingOccluders node should hold ArrayOccluder3D")
	root.free()

func _test_mobile_shaders_and_pbr() -> void:
	var mcode := GroundMaterial.shader_code(true)
	_check(mcode.contains("#define MOBILE_SHADER"), "mobile GroundShader should define MOBILE_SHADER")
	_check(mcode.contains("diffuse_lambert"), "mobile GroundShader should use diffuse_lambert")
	_check(not PbrTextures._is_mutated("asphalt", "diff"), "asphalt/diff should not be marked mutated")
	_check(not PbrTextures._is_mutated("brick", "nor"), "brick/nor should not be marked mutated")
	_check(PbrTextures._is_mutated("terracotta", "diff"), "terracotta/diff must stay marked mutated")
	_check(PbrTextures._is_mutated("slate", "rough"), "slate/rough must stay marked mutated")
