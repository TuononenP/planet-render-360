extends SceneTree

## Windowed or headless perf telemetry probe for mobile rendering budgets:
##   tools/godot_bg.sh --headless --path . --script tools/bench_mobile_render.gd
## Reports static memory, LUT bake times, occluder counts, and mobile budget
## summary as JSON to stdout for before/after regression tracking.

func _init() -> void:
	var t0 := Time.get_ticks_usec()
	var wl := MobileLuts.water_lut()
	var water_lut_us := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	var cl := MobileLuts.cloud_lut()
	var cloud_lut_us := Time.get_ticks_usec() - t0
	var report := {
		"renderer": RenderingServer.get_current_rendering_method(),
		"water_lut_us": water_lut_us,
		"cloud_lut_us": cloud_lut_us,
		"water_lut_size": wl.get_width() if wl != null else 0,
		"cloud_lut_size": cl.get_width() if cl != null else 0,
		"mobile_shadow_atlas_high": RenderQuality.features_for(RenderSettings.Preset.HIGH, false)["shadow_atlas"],
		"mobile_shadow_dist_high_m": RenderSettings.shadow_distance_for(RenderSettings.Preset.HIGH, false),
		"mobile_terrain_posts_high": RenderSettings.terrain_mesh_posts_for(RenderSettings.Preset.HIGH, false),
		"mobile_pixel_budget": RenderSettings.MOBILE_PIXEL_BUDGET,
		"mobile_street_lights_cap": StreetLights.MAX_LIGHTS_MOBILE,
		"mobile_merge_cell_m": LodRing.MERGE_CELL_M_MOBILE,
		"occlusion_culling": ProjectSettings.get_setting("rendering/occlusion_culling/use_occlusion_culling", false),
		"static_mem_mb": snappedf(float(OS.get_static_memory_usage()) / float(1 << 20), 0.1),
	}
	print("BENCH_MOBILE_JSON ", JSON.stringify(report))
	StaticCaches.release_all()
	quit(0)
