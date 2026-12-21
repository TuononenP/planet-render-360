extends SceneTree

## Headless: godot --headless --script tests/satellite_fallback_test.gd
## Verifies the global satellite fallback chain:
## - separate cache keys per provider
## - URL / max-zoom / provider-chain / span helpers
## - HostPolicy acceptance for EOX and NASA GIBS
## - SatelliteFetcher falling back from missing Esri z16 to cached EOX z14
## - Pipeline.imagery_credit_for() reflecting actual providers

const LAT := 60.1699
const LON := 24.9384

var _failures: Array[String] = ["sentinel: run did not finish"]

func _init() -> void:
	_run()

func _check(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)

func _run() -> void:
	var dir := "user://satellite-fallback-test-%d" % OS.get_process_id()
	DirAccess.make_dir_recursive_absolute(dir)
	CacheStore.dir_override = dir
	CacheStore.eviction_suppressed = true

	# 1. Provider cache paths must be distinct.
	var p_esri := CacheStore.sat_provider_path(SatelliteFetcher.PROVIDER_ESRI, 13, 100, 200)
	var p_eox := CacheStore.sat_provider_path(SatelliteFetcher.PROVIDER_EOX, 13, 100, 200)
	var p_nasa := CacheStore.sat_provider_path(SatelliteFetcher.PROVIDER_NASA, 8, 100, 200)
	_check(p_esri == CacheStore.sat_path(13, 100, 200), "esri path should match sat_path")
	_check(p_eox != p_esri and p_eox.contains("sat_eox_"), "eox path should be distinct")
	_check(p_nasa != p_esri and p_nasa != p_eox and p_nasa.contains("sat_gibs_"), "nasa path should be distinct")
	_check(CacheStore.is_v2_name(p_esri.get_file()), "esri path should be v2")
	_check(CacheStore.is_v2_name(p_eox.get_file()), "eox path should be v2")
	_check(CacheStore.is_v2_name(p_nasa.get_file()), "nasa path should be v2")

	# 2. Fallback chain and zoom/span helpers.
	_check(SatelliteFetcher.fallback_provider_for(SatelliteFetcher.PROVIDER_ESRI) == SatelliteFetcher.PROVIDER_EOX,
		"esri should fall back to eox")
	_check(SatelliteFetcher.fallback_provider_for(SatelliteFetcher.PROVIDER_EOX) == SatelliteFetcher.PROVIDER_NASA,
		"eox should fall back to nasa")
	_check(SatelliteFetcher.fallback_provider_for(SatelliteFetcher.PROVIDER_NASA) == "",
		"nasa should end fallback chain")
	_check(SatelliteFetcher.max_zoom_for(SatelliteFetcher.PROVIDER_EOX) == 14, "eox max zoom should be 14")
	_check(SatelliteFetcher.max_zoom_for(SatelliteFetcher.PROVIDER_NASA) == 8, "nasa max zoom should be 8")
	_check(SatelliteFetcher.span_for_zoom(16, 7, 14) == 3, "z16 s7 -> z14 should be s3")
	_check(SatelliteFetcher.span_for_zoom(16, 13, 14) == 5, "z16 s13 -> z14 should be s5")
	_check(SatelliteFetcher.url_for(SatelliteFetcher.PROVIDER_EOX, 13, 4149, 2818).contains("/13/2818/4149.jpg"),
		"eox url should use z/y/x order")
	_check(SatelliteFetcher.url_for(SatelliteFetcher.PROVIDER_NASA, 8, 129, 88).contains("/8/88/129.jpeg"),
		"nasa url should use z/y/x order")

	# 3. HostPolicy checks.
	_check(not HostPolicy.is_blocked(SatelliteFetcher.url_for(SatelliteFetcher.PROVIDER_EOX, 13, 1, 1)),
		"HostPolicy should allow EOX")
	_check(not HostPolicy.is_blocked(SatelliteFetcher.url_for(SatelliteFetcher.PROVIDER_NASA, 8, 1, 1)),
		"HostPolicy should allow NASA GIBS")

	# 4. Offline SatelliteFetcher fallback: Esri z16 missing, EOX z14 cached.
	var eox_tiles := SatelliteFetcher.mosaic_tiles(LAT, LON, 14, 3)
	for t in eox_tiles:
		var img := Image.create(256, 256, false, Image.FORMAT_RGB8)
		img.fill(Color(0.2, 0.5, 0.3))
		img.save_jpg(CacheStore.sat_provider_path(SatelliteFetcher.PROVIDER_EOX, 14, t.x, t.y), 0.9)

	var fetcher := SatelliteFetcher.new()
	fetcher.offline_mode = true
	root.add_child(fetcher)
	var out := {"outcome": "", "zoom": -1, "provider": ""}
	fetcher.succeeded.connect(func(_t: Texture2D, _i: Image, _o: Vector2, z: int) -> void:
		out["outcome"] = "succeeded"
		out["zoom"] = z
		out["provider"] = str(fetcher.satellite_source.get("provider", "")))
	fetcher.failed.connect(func(_r: String) -> void:
		out["outcome"] = "failed")
	fetcher.fetch(LAT, LON, 16, 3)
	var frames := 0
	while out["outcome"] == "" and frames < 600:
		await process_frame
		frames += 1
	_check(out["outcome"] == "succeeded", "expected EOX fallback to succeed, got %s" % out["outcome"])
	_check(out["zoom"] == 14, "expected EOX fallback zoom 14, got %d" % out["zoom"])
	_check(out["provider"] == SatelliteFetcher.PROVIDER_EOX,
		"expected provider %s, got %s" % [SatelliteFetcher.PROVIDER_EOX, out["provider"]])
	fetcher.free()

	# 4b. allow_fallback = false skips EOX fallback even when EOX is cached.
	var strict := SatelliteFetcher.new()
	strict.offline_mode = true
	strict.allow_fallback = false
	root.add_child(strict)
	var strict_out := {"outcome": ""}
	strict.succeeded.connect(func(_t: Texture2D, _i: Image, _o: Vector2, _z: int) -> void:
		strict_out["outcome"] = "succeeded")
	strict.failed.connect(func(_r: String) -> void:
		strict_out["outcome"] = "failed")
	strict.fetch(LAT, LON, 16, 3)
	frames = 0
	while strict_out["outcome"] == "" and frames < 600:
		await process_frame
		frames += 1
	_check(strict_out["outcome"] == "failed", "allow_fallback=false should fail when Esri is missing")
	strict.free()

	# 5. Attribution composition.
	var d_esri := LocationData.new()
	var dummy := ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGB8))
	d_esri.satellite_texture = dummy
	d_esri.satellite_source = {"provider": SatelliteFetcher.PROVIDER_ESRI}
	_check(GenerationPipeline.imagery_credit_for(d_esri) == GenerationPipeline.IMAGERY_CREDIT,
		"esri-only credit mismatch")

	var d_eox := LocationData.new()
	d_eox.satellite_texture = dummy
	d_eox.satellite_source = {"provider": SatelliteFetcher.PROVIDER_EOX}
	_check(GenerationPipeline.imagery_credit_for(d_eox) == GenerationPipeline.EOX_IMAGERY_CREDIT,
		"eox-only credit mismatch")

	var d_mix := LocationData.new()
	d_mix.satellite_texture = dummy
	d_mix.satellite_source = {"provider": SatelliteFetcher.PROVIDER_ESRI}
	d_mix.far_drapes = [{"provider": SatelliteFetcher.PROVIDER_NASA}]
	_check(GenerationPipeline.imagery_credit_for(d_mix) == GenerationPipeline.IMAGERY_CREDIT + " · " + GenerationPipeline.NASA_IMAGERY_CREDIT,
		"mixed esri+nasa credit mismatch")

	# 6. FarFieldFetcher two-tier offline drape fallback:
	# Layer 0 cached only in EOX; layers 1 & 2 cached only in NASA Blue Marble.
	FarFieldFetcher.clear_static_caches()
	var ff_spec0: Dictionary = FarFieldFetcher.DRAPE_LAYERS[0]
	var ff_z0 := FarFieldFetcher.zoom_for(LAT, ff_spec0["target_mpp"], 18)
	var ff_eox_z0 := mini(ff_z0, SatelliteFetcher.EOX_MAX_ZOOM)
	for t in FarFieldFetcher.window_tiles(FarFieldFetcher.window_px(LAT, LON, ff_eox_z0, ff_spec0["reach_m"])):
		var fi := Image.create(256, 256, false, Image.FORMAT_RGB8)
		fi.fill(Color(0.15, 0.45, 0.25))
		fi.save_jpg(CacheStore.sat_provider_path(SatelliteFetcher.PROVIDER_EOX, ff_eox_z0, t.x, t.y), 0.9)
	for li in [1, 2]:
		var sp: Dictionary = FarFieldFetcher.DRAPE_LAYERS[li]
		var z_nasa := mini(FarFieldFetcher.zoom_for(LAT, sp["target_mpp"], 18), SatelliteFetcher.NASA_MAX_ZOOM)
		for t in FarFieldFetcher.window_tiles(FarFieldFetcher.window_px(LAT, LON, z_nasa, sp["reach_m"])):
			var fi := Image.create(256, 256, false, Image.FORMAT_RGB8)
			fi.fill(Color(0.1, 0.25, 0.55))
			fi.save_jpg(CacheStore.sat_provider_path(SatelliteFetcher.PROVIDER_NASA, z_nasa, t.x, t.y), 0.9)
	var ff := FarFieldFetcher.new()
	ff.offline_mode = true
	root.add_child(ff)
	var ff_out := {"done": false, "drapes": []}
	ff.finished.connect(func(_r: Array, drapes: Array) -> void:
		ff_out["done"] = true
		ff_out["drapes"] = drapes)
	ff.fetch(LAT, LON, true)
	frames = 0
	while not ff_out["done"] and frames < 600:
		await process_frame
		frames += 1
	_check(ff_out["done"], "FarFieldFetcher offline fallback should finish")
	var drapes: Array = ff_out["drapes"]
	_check(drapes.size() == 3, "expected 3 fallback drapes, got %d" % drapes.size())
	if drapes.size() == 3:
		_check(str((drapes[0] as Dictionary).get("provider", "")) == SatelliteFetcher.PROVIDER_EOX,
			"drape 0 should fall back to EOX")
		_check(str((drapes[1] as Dictionary).get("provider", "")) == SatelliteFetcher.PROVIDER_NASA,
			"drape 1 should fall back to NASA Blue Marble")
		_check(str((drapes[2] as Dictionary).get("provider", "")) == SatelliteFetcher.PROVIDER_NASA,
			"drape 2 should fall back to NASA Blue Marble")
		_check(int((drapes[1] as Dictionary).get("zoom", 99)) <= SatelliteFetcher.NASA_MAX_ZOOM,
			"drape 1 zoom should clamp to NASA max")
	ff.free()
	FarFieldFetcher.clear_static_caches()

	for file in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(dir.path_join(file)))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(dir))
	CacheStore.dir_override = ""
	CacheStore.eviction_suppressed = false

	_failures.erase(_failures[0])
	if _failures.is_empty():
		print("SATELLITE FALLBACK OK: cache keys, chain helpers, HostPolicy, offline EOX fallback, credits")
		quit(0)
	else:
		for f in _failures:
			printerr("SATELLITE FALLBACK FAIL: ", f)
		quit(1)
