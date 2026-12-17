class_name FacadeTextures
extends RefCounted

## Distant-facade sets, glass and facade texture/material creation
## for FacadeMaterials. Look selection stays in FacadeMaterials;
## this class builds the shared distant materials and textures.
static func distant_facades(fidelity: int, region: String = "") -> Array:
	var look := _distant_look(region)
	var cls := (1 if fidelity <= 1 else 2)
	var key := "%d|%s" % [cls, region if not look.is_empty() else ""]
	if FacadeMaterials._distant_mats.has(key):
		return FacadeMaterials._distant_mats[key] as Array
	var detail := 0 if cls == 1 else 1
	var out: Array = []
	if look.is_empty():
		for i in 4:
			out.append(_facade_material_for("limestone", 6, detail,
				FacadeMaterials.LIMESTONE_TINTS[[0, 1, 4, 3][i]] * FacadeMaterials._limestone_calib()))
	else:
		var set_name := str(look["wall_set"])
		for c in (look["tints"] as Array):
			var col: Color = c
			var tint := Color.WHITE
			if col.a > 0.0:
				tint = FacadeMaterials._stone_calib(col) \
					if set_name == "stone" and ArchitectureStyle.city_of(region) == "helsinki" \
					else FacadeMaterials._calib(set_name, col)
			var dm := _facade_material_for(set_name, 6, detail, tint, str(look["pattern"]), look)
			if ArchitectureStyle.city_of(region) == "helsinki":
				dm.set_meta("warm_bounce", HELSINKI_BOUNCE)
			out.append(dm)
	FacadeMaterials._distant_mats[key] = out
	return out

static func _distant_look(region: String) -> Dictionary:
	if region == "" or MaterialLibrary.REGION_MATERIALS.has(region) \
			or not ArchitectureStyle.has_region(region):
		return {}
	var look := ArchitectureStyle.distant_look(region)
	if str(look["pattern"]) == "haussmann":
		return {}
	return look

## The 2 shared distant roofs per region (two regional tints, or a
## slate/membrane pair for the legacy regions). Albedo-only at F1.
static func distant_roofs(region: String, fidelity: int = 2) -> Array:
	var look := _distant_look(region)
	var legacy := region
	if not MaterialLibrary.REGION_MATERIALS.has(legacy):
		legacy = "urban"
	var cls := (region if not look.is_empty() else legacy) \
		+ ("|1" if fidelity <= 1 else "|2")
	if FacadeMaterials._distant_roof_mats.has(cls):
		return FacadeMaterials._distant_roof_mats[cls] as Array
	var detail := 0 if fidelity <= 1 else 1
	var out: Array = []
	if look.is_empty():
		var first := str((MaterialLibrary.REGION_MATERIALS[legacy] as Dictionary)["roof"])
		var second := "slate" if first != "slate" else "membrane"
		out = [FacadeMaterials.roof_set_material(first, FacadeMaterials.roof_base_tint(first), detail),
			FacadeMaterials.roof_set_material(second, FacadeMaterials.roof_base_tint(second), detail)]
	else:
		var set_name := str(look["roof_set"])
		for c in (look["roof_colours"] as Array):
			var col: Color = c
			var tint := FacadeMaterials.roof_base_tint(set_name)
			if col.a > 0.0:
				tint = FacadeMaterials._roof_floor(set_name, FacadeMaterials._keep_chroma(set_name, FacadeMaterials._calib(set_name, col)))
			out.append(FacadeMaterials.roof_set_material(set_name, tint, detail))
	FacadeMaterials._distant_roof_mats[cls] = out
	return out

## Procedural glass curtain wall (no CC0 photographic glass exists
## upstream): sky-reflective blue-grey panes, aluminium mullions and
## spandrels, low pane roughness; tier depth like the other facades.
static func glass_material(detail: int = 1) -> StandardMaterial3D:
	detail = clampi(detail, 0, 2)
	if FacadeMaterials._glass_mats.has(detail):
		return FacadeMaterials._glass_mats[detail] as StandardMaterial3D
	var m := _facade_material_for("glass", 0, detail, Color.WHITE)
	FacadeMaterials._glass_mats[detail] = m
	return m

## Roof skylight / conservatory glazing: dark tinted glass with slim iron
## rafters at roof UV scale (~1.5 m panes on 0.05/m roof UVs). Marked as a
## roof (snow overlay + per-building tint), never a vertical curtain wall.
static func skylight_material(detail: int = 1) -> StandardMaterial3D:
	detail = clampi(detail, 0, 1)
	var key := "skylight|%d" % detail
	if FacadeMaterials._glass_mats.has(key):
		return FacadeMaterials._glass_mats[key] as StandardMaterial3D
	var texs := composed(["skylight", detail], func() -> Dictionary:
		return StoreyComposer.compose_skylight(detail))
	var m := StandardMaterial3D.new()
	m.albedo_texture = texs["albedo"] as Texture2D
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	m.metallic = 0.38
	m.metallic_specular = 0.65
	if detail >= 1 and texs["normal"] != null:
		m.normal_texture = texs["normal"] as Texture2D
		m.normal_enabled = true
		m.normal_scale = PbrTextures.PHOTO_NORMAL_SCALE
		m.roughness_texture = texs["rough"] as Texture2D
		m.roughness = 1.0
	else:
		m.roughness = 0.22
	# 8×8 panes per tile on 0.05/m roof UVs (20 m per UV unit) → ~1.5 m panes.
	var s := 20.0 / 12.0
	m.uv1_scale = Vector3(s, s, s)
	RoofVariety.mark(m)
	m.set_meta("roof_set", "glass")
	FacadeMaterials._glass_mats[key] = m
	return m

## The shared curtain wall of distant and far glass towers: the same tiled
## bay-and-storey mapping as a near one, so its panes keep their real size.
## One per glazing type (`look["curtain"]`), so the count stays fixed.
static func curtain_distant(detail: int = 1, look: Dictionary = {}) -> StandardMaterial3D:
	detail = clampi(detail, 0, 1)
	var id := str(look.get("curtain", ""))
	var city := "stockholm" if str(look.get("city", "")) == "stockholm" else ""
	var key := "curtain|%d|%s|%s" % [detail, id, city]
	if FacadeMaterials._glass_mats.has(key):
		return FacadeMaterials._glass_mats[key] as StandardMaterial3D
	var m := _facade_material_for("glass", 0, detail, Color.WHITE, "curtain",
		{"bay_m": 3.0, "floor_h": 3.8, "curtain": id, "city": city})
	if city != "":
		# Far glass in Stockholm: a mirror-smooth pane map (roughness 0.1) threw the low sun back as a white
		# block. Distant panes are a few pixels wide, so one dull roughness stands in for the map.
		m.roughness_texture = null
		m.roughness = STOCKHOLM_FAR_GLASS_ROUGH
	FacadeMaterials._glass_mats[key] = m
	return m

## A tower's plant floors: dark metal slats on glass, stone-coloured on
## masonry. Two shared materials per detail level.
static func louvre(detail: int, on_glass: bool) -> StandardMaterial3D:
	detail = clampi(detail, 0, 1)
	var key := "louvre|%d|%s" % [detail, on_glass]
	if FacadeMaterials._glass_mats.has(key):
		return FacadeMaterials._glass_mats[key] as StandardMaterial3D
	var m := _facade_material_for("concrete", 0, detail,
		Color(0.50, 0.52, 0.54) if on_glass else Color(0.66, 0.62, 0.55), "louvre",
		{"bay_m": 3.0, "floor_h": 3.8})
	FacadeMaterials._glass_mats[key] = m
	return m

# --- Texture composition + material assembly ---

## Composed facade textures for one set + pattern + rows + tier detail,
## cached and bounded. detail: 0 albedo-only (F1 distant), 1 full PBR,
## 2 full PBR + recess AO and deeper bevels (F3). Tiled patterns ignore
## `rows` and read `look` (frame/shutter colours, window vocabulary,
## variant).
static func facade_texs(set_name: String, rows: int, detail: int,
		pattern: String = "haussmann", look: Dictionary = {}) -> Dictionary:
	var tiled := FacadeComposer.is_tiled(pattern)
	if set_name == "glass" and not tiled:
		rows = 0
	elif not tiled:
		rows = clampi(rows, 1, 8)
	if set_name != "glass" and not MaterialLibrary.PBR_SETS.has(set_name):
		set_name = "limestone"
	detail = clampi(detail, 0, 2)
	var variant := int(look.get("variant", 0))
	var key := "%s|%d|%d|%d" % [set_name, rows, detail, variant]
	if tiled:
		key = "%s|%s|%d|%s|%d" % [set_name, pattern, detail, FacadeMaterials._look_key(look), variant]
	if FacadeMaterials._facade_texs.has(key):
		return FacadeMaterials._facade_texs[key] as Dictionary
	if FacadeMaterials._facade_texs.size() >= FacadeMaterials.TEX_CAP:
		for k in FacadeMaterials._facade_texs:
			if str(k).begins_with(set_name + "|" + (pattern + "|" if tiled else "")):
				return FacadeMaterials._facade_texs[k] as Dictionary
		# The fallback itself may exceed the cap by this one entry; refusing
		# it would recurse forever in a city with no limestone cached yet.
		if key != "limestone|6|1|0":
			return facade_texs("limestone", 6, 1)
	var loader := Callable(MaterialLibrary, "_set_image")
	var d: Dictionary
	if tiled:
		var canon := _canonical_tile_look(set_name, look)
		d = composed(["tile", set_name, pattern, detail, canon], func() -> Dictionary:
			return FacadeComposer.compose_tile(set_name, pattern, detail, canon, loader))
	elif set_name == "glass":
		d = composed(["glass", detail], func() -> Dictionary:
			return StoreyComposer.compose_glass(detail))
	else:
		d = composed(["storeys", set_name, rows, detail, variant], func() -> Dictionary:
			return StoreyComposer.compose_haussmann(set_name, rows, detail, loader, variant))
	FacadeMaterials._facade_texs[key] = d
	return d

## Composed facade textures kept from the last build, keyed by the exact
## composer inputs. The per-build caches key by rounded values (the first
## request decides) and are cleared per build, so this sits under them:
## a season or preset rebuild, or the next place, reuses compositions
## whose inputs are identical, so the pixels are too. end_build keeps
## only what that build used, which its world references anyway.
const STORE_CAP := 256
static var _store := {}
static var _store_order: Array[String] = []
static var _store_used := {}
## Milliseconds the last build spent composing (BUILDINGS timings).
static var compose_ms := 0

## Strips keys unused by FacadeComposer.compose_tile so buildings with
## identical tile pixels share one composed() cache entry.
static func _canonical_tile_look(set_name: String, look: Dictionary) -> Dictionary:
	var out := {
		"frame": look.get("frame", Color(0.85, 0.83, 0.78)),
		"shutter": look.get("shutter", Color(0.3, 0.4, 0.3)),
		"shutter_p": float(look.get("shutter_p", 0.0)),
		"window": str(look.get("window", "casement")),
		"rails": float(look.get("rails", 0.0)),
		"variant": int(look.get("variant", 0)),
	}
	if look.has("curtain"):
		out["curtain"] = str(look["curtain"])
	if FacadeComposer.smooth_plaster(set_name, look):
		out["city"] = str(look.get("city", ""))
	return out

static func composed(inputs: Array, make: Callable) -> Dictionary:
	var k := var_to_str(inputs)
	_store_used[k] = true
	if _store.has(k):
		_store_order.erase(k)
		_store_order.append(k)
		return _store[k] as Dictionary
	var t0 := Time.get_ticks_msec()
	var d: Dictionary = make.call()
	compose_ms += Time.get_ticks_msec() - t0
	_store[k] = d
	_store_order.append(k)
	return d

## The exact composer inputs the last build used (BuildPrewarm remembers
## them for the next session's first build).
static func recipes() -> PackedStringArray:
	return PackedStringArray(_store.keys())

## Composes `keys` (from recipes()) that are not held yet, on every core,
## with `loader` reading the PBR maps at the coming build's size. Call
## while no build runs: nothing else may touch the store meanwhile.
static func prewarm(keys: PackedStringArray, loader: Callable) -> void:
	var todo: Array = []
	for k in keys:
		var inputs: Variant = str_to_var(k)
		if inputs is Array and not _store.has(k) and _recipe(inputs, loader).is_valid():
			todo.append([k, inputs])
	if todo.is_empty():
		return
	var made: Array = []
	made.resize(todo.size())
	var job := func(i: int) -> void:
		made[i] = _recipe(todo[i][1], loader).call()
	if OS.get_processor_count() <= 2:
		for i in todo.size():
			job.call(i)
	else:
		var group := WorkerThreadPool.add_group_task(job, todo.size(), -1, true, "FacadePrewarm")
		WorkerThreadPool.wait_for_group_task_completion(group)
	for i in todo.size():
		if made[i] is Dictionary:
			var mk := str(todo[i][0])
			_store[mk] = made[i]
			if not _store_order.has(mk):
				_store_order.append(mk)

## The composer call behind one composed() entry, or an invalid Callable
## for inputs this version does not know.
static func _recipe(inputs: Array, loader: Callable) -> Callable:
	var kind := str(inputs[0]) if not inputs.is_empty() else ""
	if kind == "tile" and inputs.size() == 5 and inputs[4] is Dictionary:
		return func() -> Dictionary: return FacadeComposer.compose_tile(str(inputs[1]), str(inputs[2]),
			int(inputs[3]), inputs[4], loader)
	if kind == "glass" and inputs.size() == 2:
		return func() -> Dictionary: return StoreyComposer.compose_glass(int(inputs[1]))
	if kind == "skylight" and inputs.size() == 2:
		return func() -> Dictionary: return StoreyComposer.compose_skylight(int(inputs[1]))
	if kind == "storeys" and inputs.size() == 5:
		return func() -> Dictionary: return StoreyComposer.compose_haussmann(str(inputs[1]), int(inputs[2]),
			int(inputs[3]), loader, int(inputs[4]))
	if kind == "ground" and inputs.size() == 6 and inputs[4] is Dictionary and inputs[5] is Color:
		return func() -> Dictionary: return StoreyComposer.compose_ground(str(inputs[1]), str(inputs[2]),
			int(inputs[3]), inputs[4], inputs[5], loader)
	if kind == "blank" and inputs.size() == 5:
		return func() -> Dictionary: return FacadeComposer.compose_blank(str(inputs[1]), int(inputs[2]),
			bool(inputs[3]), bool(inputs[4]), loader)
	return Callable()

static func end_build() -> void:
	if MemoryGuard.level >= MemoryGuard.Level.TIGHT:
		for k in _store.keys():
			if not _store_used.has(k):
				_store.erase(k)
				_store_order.erase(k)
	else:
		var idx := 0
		while _store.size() > STORE_CAP and idx < _store_order.size():
			var cand := _store_order[idx]
			if _store_used.has(cand):
				idx += 1
				continue
			_store.erase(cand)
			_store_order.remove_at(idx)
		while _store.size() > STORE_CAP and not _store_order.is_empty():
			_store.erase(_store_order.pop_front())
	_store_used.clear()

## Stockholm's curtain glass (metallic cap, specular cap, roughness floor): the shared 0.6 / 0.7
## mirror turned a sunlit block white at golden hour.
const STOCKHOLM_GLASS := Vector3(0.1, 0.12, 0.55)
const STOCKHOLM_FAR_GLASS_ROUGH := 0.5

## Helsinki's fronts out of the sun take a share of their own albedo as warm light off the sunlit paving
## (the `warm_bounce` shader uniform): the blue shade ambient alone left ochre plaster grey-khaki and
## granite near black.
const HELSINKI_BOUNCE := 0.16

static func _material_from(texs: Dictionary, set_name: String, detail: int,
		tint: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_texture = texs["albedo"] as Texture2D
	# `tint` is linear; albedo_color is sRGB-decoded (as pbr_material).
	m.albedo_color = tint.linear_to_srgb()
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	if set_name == "glass":
		# Dark albedo, strong reflection: glass is mostly what it mirrors.
		m.metallic = 0.6
		m.metallic_specular = 0.7
	else:
		m.metallic = float((MaterialLibrary.PBR_SETS[set_name] as Dictionary)["metal"])
	if detail >= 1 and texs["normal"] != null:
		m.normal_texture = texs["normal"] as Texture2D
		m.normal_enabled = true
		m.normal_scale = PbrTextures.PHOTO_NORMAL_SCALE
		m.roughness_texture = texs["rough"] as Texture2D
		m.roughness = 1.0
	else:
		m.roughness = 0.3 if set_name == "glass" else 0.9
	# Frames, glass and mouldings paint over the tinted wall in their own
	# colours (FacadePaint); the detail normal is the facade's own, so
	# painted bevels keep their relief.
	if texs.get("paint") is Texture2D:
		m.detail_enabled = true
		m.detail_blend_mode = BaseMaterial3D.BLEND_MODE_MIX
		m.detail_albedo = texs["paint"] as Texture2D
		if m.normal_texture != null:
			m.detail_normal = m.normal_texture
	CityLights.mark(m, texs.get("emit"))
	WallVariety.mark(m)  # per-building tint + foot shade
	m.set_meta("facade_set", set_name)  # FacadeShader swaps these on Ultra
	return m

static func _facade_material_for(set_name: String, rows: int, detail: int,
		tint: Color, pattern: String = "haussmann",
		look: Dictionary = {}) -> StandardMaterial3D:
	var texs := facade_texs(set_name, rows, detail, pattern, look)
	var m := _material_from(texs, set_name, detail, tint)
	if set_name == "glass" and str(look.get("city", "")) == "stockholm":
		m.metallic = STOCKHOLM_GLASS.x
		m.metallic_specular = STOCKHOLM_GLASS.y
		m.set_meta("glass_cap", STOCKHOLM_GLASS)
	var tiled := FacadeComposer.is_tiled(pattern)
	var bay_m := maxf(float(look.get("bay_m", 3.2)), 1.0)
	var floor_m := float(look.get("floor_h", 3.3))
	m.set_meta("facade_rows", rows)
	if FacadeComposer.smooth_plaster(set_name, look):
		m.set_meta("smooth_photo", true)
	if str(look.get("city", "")) == "helsinki":
		m.set_meta("warm_bounce", HELSINKI_BOUNCE)
	m.set_meta("facade_floor_m", floor_m)
	m.set_meta("facade_pattern", pattern)
	if not look.is_empty():
		m.set_meta("fc_uv", Vector3(bay_m,
			float(FacadeComposer.BAYS if tiled else StoreyComposer.PARIS_BAYS),
			1.0 if tiled else 0.0))
	# One texture spans BAYS bays × one storey (tiled) or the Paris bays
	# × the whole wall (rows storeys).
	set_recess(m, texs.get("depth"), bay_m * float(FacadeComposer.BAYS if tiled else StoreyComposer.PARIS_BAYS),
		floor_m * (1.0 if tiled else float(rows)))
	return m

## Window reveals (Ultra, composed depth map): deep parallax sets the
## glass RECESS_M behind the wall face. Godot shifts UVs by up to
## heightmap_scale × 0.01 at full depth, so the scale is the reveal over
## the texture's span in metres (geometric mean of its width and height:
## one scale serves both axes).
const RECESS_M := 0.25

static func set_recess(m: StandardMaterial3D, depth: Variant, u_m: float, v_m: float) -> void:
	if not (depth is Texture2D):
		return
	m.heightmap_enabled = true
	m.heightmap_texture = depth as Texture2D
	m.heightmap_deep_parallax = true
	m.heightmap_min_layers = 8
	m.heightmap_max_layers = 32
	m.heightmap_scale = RECESS_M / sqrt(maxf(u_m * v_m, 1.0)) * 100.0

## UV mapping of a style-resolved facade for BuildingBuilder._walls:
## x = metres per window bay, y = bays per texture width, z = 1 when one
## storey tiles vertically (tiled patterns) and 0 when rows already span
## the wall height (Paris). Zero for the legacy one-texture-per-wall
## materials.
static func facade_uv(mat: Material) -> Vector3:
	if mat != null and mat.has_meta("fc_uv"):
		return mat.get_meta("fc_uv") as Vector3
	return Vector3.ZERO

## Windowless masonry counterpart for a tiled StandardMaterial3D facade: same
## wall photo, tint, UV bay layout and Ultra FacadeShader grain, with no paint,
## glass roughness, parallax depth or night emission. Returns null for curtain
## walls or non-tiled facades.
static func blank_for_facade(mat: Material) -> Material:
	if not (mat is StandardMaterial3D):
		return null
	var src := mat as StandardMaterial3D
	var uvp := facade_uv(src)
	var set_name := str(src.get_meta("facade_set", ""))
	if uvp.z <= 0.0 or set_name == "" or set_name == "glass" \
			or not MaterialLibrary.PBR_SETS.has(set_name):
		return null
	var pattern := str(src.get_meta("facade_pattern", ""))
	var smooth := src.has_meta("smooth_photo")
	var turn := set_name == "wood" and pattern == "clapboard"
	var detail := 1 if (src.normal_enabled and src.normal_texture != null) else 0
	var wb := float(src.get_meta("warm_bounce", 0.0))
	var c := src.albedo_color
	var key := "%s|%d|%d|%d|%.3f,%.3f,%.3f|%.2f" % [
		set_name, 1 if smooth else 0, 1 if turn else 0, detail, c.r, c.g, c.b, wb]
	if FacadeMaterials._blank_cache.has(key):
		return FacadeMaterials._blank_cache[key] as Material
	var tkey := "blank|%s|%d|%d|%d" % [set_name, 1 if smooth else 0, 1 if turn else 0, detail]
	var texs: Dictionary
	if FacadeMaterials._facade_texs.has(tkey):
		texs = FacadeMaterials._facade_texs[tkey] as Dictionary
	else:
		texs = composed(["blank", set_name, detail, smooth, turn], func() -> Dictionary:
			return FacadeComposer.compose_blank(set_name, detail, smooth, turn,
				Callable(MaterialLibrary, "_set_image")))
		FacadeMaterials._facade_texs[tkey] = texs
	var m := StandardMaterial3D.new()
	m.albedo_texture = texs["albedo"] as Texture2D
	m.albedo_color = c
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	m.metallic = src.metallic
	if detail >= 1 and texs["normal"] != null:
		m.normal_texture = texs["normal"] as Texture2D
		m.normal_enabled = true
		m.normal_scale = PbrTextures.PHOTO_NORMAL_SCALE
		m.roughness_texture = texs["rough"] as Texture2D
		m.roughness = 1.0
	else:
		m.roughness = 0.9
	WallVariety.mark(m)
	m.set_meta("facade_set", set_name)
	m.set_meta("fc_uv", uvp)
	m.set_meta("facade_pattern", pattern)
	m.set_meta("facade_floor_m", float(src.get_meta("facade_floor_m", 3.3)))
	if smooth:
		m.set_meta("smooth_photo", true)
	if wb > 0.0:
		m.set_meta("warm_bounce", wb)
	FacadeMaterials._blank_cache[key] = m
	return m
