class_name VegetationBuilder
extends RefCounted

## Vegetation subtree (T5.1 + the vegetation half of T7.2).
## Real data first: every OSM `natural=tree` node is planted at its true
## position; OSM forest polygons fill as continuous canopy; parks /
## grass / orchards / cemeteries / wetland get class-specific density.
## The procedural random scatter survives only as the absence fallback
## (no tree nodes and no green polygons — plan §2.2 no-faked-fidelity).
## Exclusion: VegetationMask footprint/road/water rasters + GroundTruth
## water depth, so no trunk stands in a building, carriageway or water.
## Species mix from TreeSpecies.biome_for (region, latitude, altitude)
## and the setting; season tints/bare deciduous from data.season.
## Rendering: one MultiMeshInstance3D per species x LOD x 45° sector
## (sectors give frustum culling in the 360 view), LOD by distance from
## the fixed viewpoint at build time: full mesh / mid mesh / cross-card
## impostor. Budgets follow PRD §3.4 (F1 800 / F2 2,500 / F3 6,000
## mesh trees; impostors IMPOSTOR_FACTOR x). Street props: StreetProps.
## Contract: docs/world-model-contract.md §4. Sizes in true metres via
## WorldScale.metres_to_units().

const SECTORS := 8
## [Fast, Balanced, High, Ultra] ring radii (m) and mesh-tree budgets.
const FULL_R := [60.0, 120.0, 140.0, 220.0]
const MID_R := [150.0, 300.0, 300.0, 600.0]
const FULL_R_MOBILE := [45.0, 75.0, 90.0, 130.0]
const MID_R_MOBILE := [110.0, 180.0, 200.0, 320.0]
const MESH_BUDGET := [800, 2500, 2500, 6000]
const FOREST_SPACING_M := 6.0
## Impostor cap = mesh budget x this (4 tris each, one draw per
## species/sector): far forests must read as continuous canopy.
const IMPOSTOR_FACTOR := 6

static var last_stats: Dictionary = {}

## Which part of the subtree a call builds. A streamed stretch builds
## CORE first (the trees, far canopy, carpet and pits: what the world is
## shown with) and DETAIL after (street props, ground cover, rocks), so
## the detail never holds the swap (WorldBuildGraph.build_detail).
enum Layer { ALL, CORE, DETAIL }

## Vegetation subtree: real trees + land-cover fill + street props.
## `abort` stops it between rows / items; a stopped result is dropped.
## `keep` carries the planted mask and the context from a CORE call to
## the DETAIL call that follows it. The order of an ALL build's children
## is the same whatever the layers.
static func build_vegetation(data: LocationData, ground: GroundTruth = null, abort: BuildAbort = null,
		layer: Layer = Layer.ALL, keep: Dictionary = {}) -> Node3D:
	if ground == null:
		ground = GroundTruth.new(data)
	var t0 := Time.get_ticks_msec()
	var root := Node3D.new()
	root.name = "Vegetation"
	var stats := {}
	var timings := {}
	var ctx: Dictionary
	var mask: VegetationMask
	var t := t0
	if layer == Layer.DETAIL:
		ctx = keep["ctx"]
		mask = keep["mask"]
	else:
		ctx = _context(data, ground)
		mask = VegetationMask.new(data, ground)
		var plan := {"pos": [], "sp": [], "scale": [], "real": [], "grey_bark": ShoreApron.stockholm(data)}
		_plant_osm_trees(plan, data, ground, mask, ctx, abort)
		if abort != null and abort.requested:
			return root
		_fill_cover(plan, data, ground, mask, ctx, abort)
		if abort != null and abort.requested:
			return root
		ArchitectureParis.plant_trocadero_bosquets(plan, data, ground, mask, ctx)
		CanopyVegetation.add(plan, data, ground, mask, ctx, abort)
		if abort != null and abort.requested:
			return root
		var fallback := data.trees.is_empty() and mask.green.is_empty() \
			and not bool(ctx["canopy_present"])
		if fallback:
			_fallback_scatter(plan, data, ground, mask, ctx, abort)
			if abort != null and abort.requested:
				return root
		mask.mark_trees(plan["pos"])
		timings["plan"] = Time.get_ticks_msec() - t0
		t = Time.get_ticks_msec()
		stats = _emit(root, plan, ctx)
		timings["trees"] = Time.get_ticks_msec() - t
		stats["fallback"] = fallback
		keep["ctx"] = ctx
		keep["mask"] = mask
	if layer != Layer.CORE:
		t = Time.get_ticks_msec()
		var props_ctx := ctx.duplicate()
		props_ctx["abort"] = abort
		stats["props"] = StreetProps.build(root, data, ground, mask, props_ctx)
		timings["props"] = Time.get_ticks_msec() - t
		if abort != null and abort.requested:
			return root
	t = Time.get_ticks_msec()
	if layer != Layer.CORE:
		stats["cover"] = GroundCover.build(root, data, ground, mask, abort)
		if abort != null and abort.requested:
			return root
		stats["rocks"] = RockOutcrops.build(root, data, ground, mask)
	if layer != Layer.DETAIL:
		stats["far_canopy"] = FarCanopy.build(root, data, ground, SettlementMap.build(data))
	timings["cover"] = Time.get_ticks_msec() - t
	if layer != Layer.DETAIL:
		t = Time.get_ticks_msec()
		stats["carpet"] = GrassCarpet.build(root, data) != null
		stats["tree_pits"] = TreePits.build(root, data, ground, mask)
		timings["carpet_pits"] = Time.get_ticks_msec() - t
	stats["ms"] = Time.get_ticks_msec() - t0
	print("VEGETATION%s timings ms " % ["", " core", " detail"][layer], timings)
	if layer != Layer.DETAIL:
		last_stats = stats
	root.set_meta("stats", stats)
	return root

static func _context(data: LocationData, ground: GroundTruth) -> Dictionary:
	var p := clampi(data.quality_preset, 0, 3)
	var biome := TreeSpecies.biome_for_data(data)
	var noise := FastNoiseLite.new()
	noise.seed = data.seed_value + 77
	noise.frequency = 0.012 / WorldScale.metres_to_units()
	var has_rock := false
	for poly in data.land_polygons:
		if poly is Dictionary and str((poly as Dictionary).get("class", "")) == "rock":
			has_rock = true
			break
	return {
		"preset": p, "fidelity": MaterialLibrary.fidelity_for_preset(p),
		"m2u": WorldScale.metres_to_units(), "biome": biome, "season": data.season,
		"has_rock": has_rock, "mix_cache": {}, "spec_h": {},
		# Snow load outside summer; the shaders gate it per tree by the
		# tree's own height against the climate snow line (ClimateModel
		# globals), so slopes above the line carry snow and the valley
		# below it does not.
		"snow": 0.0 if data.season == LocationData.Season.SUMMER else 0.85,
		"sway": 0.0035 if p == 3 else 0.0,
		"eye": View360.spawn_xz(data),
		"full_r": float(FULL_R[p] if RenderQuality.is_forward_plus() else FULL_R_MOBILE[p]),
		"mid_r": float(MID_R[p] if RenderQuality.is_forward_plus() else MID_R_MOBILE[p]),
		"budget": int(MESH_BUDGET[p]), "noise": noise,
		"canopy_present": p > RenderSettings.Preset.FAST \
			and (CanopyVegetation.usable(data.canopy_image, 255) \
				or CanopyVegetation.usable(data.landcover_image, 0)),
		"treeline": ClimateModel.treeline_m(data) if ClimateModel.has(data) else TreeSpecies.treeline_m(data.latitude),
		"tree_clears": LandmarkSites.tree_clears(data),
		"sightline": _sightline(data),
		"zone": HeritageZones.near(data.latitude, data.longitude, WorldScale.DETAILED_EXTENT_M),
		"origin": Vector2(data.latitude, data.longitude),
		"city": CityStyles.city_of_region(CityStyles.region_at(data.latitude, data.longitude)),
		"sanam_luang": WorldScale.xz_from_latlon(13.75523, 100.49309, data.latitude, data.longitude),
	}

## Sanam Luang (`w23630232`, `302 × 589 m` oval royal field in Rattanakosin, `BK-5.1` & `BK-8.1`):
## `inner_only = true` keeps the ceremonial central lawn open of synthetic/raster trees;
## `inner_only = false` matches the perimeter ring of mapped tamarind trees.
static func in_sanam_luang(x: float, z: float, ctx: Dictionary, inner_only: bool) -> bool:
	if str(ctx.get("city", "")) != "bangkok":
		return false
	var m2u: float = ctx["m2u"]
	var sl: Vector2 = ctx["sanam_luang"]
	var rx := (108.0 if inner_only else 175.0) * m2u
	var rz := (248.0 if inner_only else 320.0) * m2u
	var dx := (x - sl.x) / rx
	var dz := (z - sl.y) / rz
	return dx * dx + dz * dz < 1.0

## In a heritage zone's forest the opening eye looks at its temple down a
## glade: [eye, site, half-width at the eye, at the site] (m), widening
## toward the model; empty elsewhere (cities frame their landmarks).
static func _sightline(data: LocationData) -> Array:
	if data.landmark_type == "none" \
			or not HeritageZones.near(data.latitude, data.longitude, WorldScale.DETAILED_EXTENT_M):
		return []
	var site := TerrainBuilder.landmark_world_pos(data)
	if HeritageZones.is_trees_only(HeritageZones.rule_at_xz(data, site.x, site.y)):
		return []
	var m := WorldScale.metres_to_units()
	return [View360.spawn_xz(data), site, SIGHTLINE_EYE_M * m, SIGHTLINE_SITE_M * m]

const SIGHTLINE_EYE_M := 14.0
const SIGHTLINE_SITE_M := 50.0

## HeritageZones rules at (x, z) of the build (empty outside every zone).
static func zone_rule(x: float, z: float, ctx: Dictionary) -> Dictionary:
	if not bool(ctx.get("zone", false)):
		return {}
	var o: Vector2 = ctx["origin"]
	var ll := WorldScale.latlon_from_xz(x, z, o.x, o.y)
	return HeritageZones.rule_at(ll.x, ll.y)

static func _hash(x: float, z: float, salt: float) -> float:
	var v := sin(x * 12.9898 + z * 78.233 + salt * 37.719) * 43758.5453
	return v - floor(v)

## No tree stands this close (m) to a landmark that declares no
## `tree_clear_m` of its own (LandmarkSites.tree_clears).
const LANDMARK_CLEAR_M := LandmarkSites.DEFAULT_TREE_CLEAR_M
## What a tree no map or raster put there keeps off: footprints, roads and
## their verges, water, sidewalks, and ground painted as paving or a pitch.
const SYNTHETIC_BITS := VegetationMask.BUILDING | VegetationMask.ROAD_EDGE | VegetationMask.WATER \
	| VegetationMask.PAVED | VegetationMask.PAINTED

## Ground ok for a trunk at XZ (units): extent, water, exclusion bits.
static func _site_ok(x: float, z: float, ground: GroundTruth, mask: VegetationMask,
		bits: int, margin_m: float, ctx: Dictionary) -> bool:
	if mask.blocked(x, z, bits, margin_m):
		ctx["rej_mask"] = int(ctx.get("rej_mask", 0)) + 1
		return false
	if ground.water_at(x, z) > 0.0:
		ctx["rej_water"] = int(ctx.get("rej_water", 0)) + 1
		return false
	if LandmarkSites.tree_cleared(Vector2(x, z), ctx["tree_clears"]):
		return false
	var sl: Array = ctx.get("sightline", [])
	if not sl.is_empty():
		var a: Vector2 = sl[0]
		var b: Vector2 = sl[1]
		var p := Vector2(x, z)
		var t := clampf((p - a).dot(b - a) / maxf((b - a).length_squared(), 1.0), 0.0, 1.0)
		if p.distance_to(a.lerp(b, t)) < lerpf(float(sl[2]), float(sl[3]), t):
			return false
	return true
	return true

static func _add(plan: Dictionary, x: float, z: float, ground: GroundTruth, sp: String,
		size: float, spread: float, real: bool, y: float = NAN) -> void:
	# Plan columns are plain Arrays (Packed arrays in a Dictionary are
	# copied on read, so appends would be lost).
	var hy := y if not is_nan(y) else ground.height_at_world(x, z)
	(plan["pos"] as Array).append(Vector3(x, hy, z))
	(plan["sp"] as Array).append(TreeSpecies.stockholm_species(sp) if bool(plan.get("grey_bark", false)) else sp)
	(plan["scale"] as Array).append(Vector2(size, spread))
	(plan["real"] as Array).append(1 if real else 0)

## Species for a site: biome mix for the setting, patchy (low-frequency
## noise) so forests form stands rather than salt-and-pepper; near the
## treeline conifers take over and shrink.
static func _species_at(x: float, z: float, setting: String, ground: GroundTruth,
		ctx: Dictionary, leaf_type: String = "", denotation: String = "", y: float = NAN) -> Array:
	var noise: FastNoiseLite = ctx["noise"]
	var u := clampf(0.5 + noise.get_noise_2d(x, z) * 0.9 + (_hash(x, z, 3.1) - 0.5) * 0.45, 0.0, 0.999)
	var biome := str(ctx["biome"])
	var mix_cache: Dictionary = ctx.get("mix_cache", {})
	var mkey := biome + "|" + setting + "|" + leaf_type
	var mix: Array
	if mix_cache.has(mkey):
		mix = mix_cache[mkey]
	else:
		mix = TreeSpecies.mix_for_leaf(biome, setting, leaf_type)
		mix_cache[mkey] = mix
	if str(ctx.get("city", "")) == "bangkok":
		var o: Vector2 = ctx["origin"]
		var ll := WorldScale.latlon_from_xz(x, z, o.x, o.y)
		mix = TreeSpecies.bangkok_mix(setting, denotation, CityStyles.region_at(ll.x, ll.y))
	if bool(ctx.get("zone", false)):
		var zone_mix := str(zone_rule(x, z, ctx).get("tree_mix", ""))
		if zone_mix != "":
			mix = TreeSpecies.mix_for_leaf(zone_mix, setting, leaf_type)
	if biome == "boreal" and bool(ctx.get("has_rock", true)) and leaf_type != "broadleaved" \
			and ground.land_class_at(x, z) == "rock":
		mix = [["scots_pine", 0.8], ["birch", 0.2]]
	var sp := TreeSpecies.pick(mix, u)
	var size := 1.0
	var hy := y if not is_nan(y) else ground.height_at_world(x, z)
	var asl := ground.asl_y(hy)
	var tl: float = ctx["treeline"]
	if asl > tl - 350.0 and biome in ["alpine", "boreal", "temperate", "dry_coast"]:
		sp = "spruce" if _hash(x, z, 5.5) < 0.75 else "scots_pine"
		size = clampf((tl - asl) / 350.0, 0.35, 1.0)
	return [sp, size]

static func eval_ground_batch(pts: PackedVector2Array, ground: GroundTruth, treeline: float,
		max_slope: float) -> Dictionary:
	if pts.is_empty() or not ClassDB.class_exists("CanopyKernels") \
			or not ClassDB.class_has_method("CanopyKernels", "eval_tree_ground"):
		return {}
	var sh = ground.shoreline
	var sh_ready := sh != null and bool(sh.ready)
	var sh_empty := sh != null and bool(sh.empty())
	var sh_sampler: Object = sh.sampler if sh_ready else null
	var sh_domains: Object = sh.domains.native if sh_ready and sh.domains != null else null
	var sh_bounds: Rect2 = sh.bounds if sh_ready else Rect2()
	return ClassDB.class_call_static("CanopyKernels", "eval_tree_ground", pts,
		ground._surface, ground._level, ground._size, ground._step_units, ground.water_level_m,
		ground.datum_m, ground._y_scale, treeline, max_slope,
		sh_sampler, sh_bounds, sh_domains, sh_empty)

# --- Real OSM trees ------------------------------------------------------

static func _plant_osm_trees(plan: Dictionary, data: LocationData, ground: GroundTruth,
		mask: VegetationMask, ctx: Dictionary, abort: BuildAbort = null) -> void:
	for t in data.trees:
		if abort != null and abort.requested:
			break
		if not (t is Dictionary):
			continue
		var x := float(t.get("x", 0.0))
		var z := float(t.get("z", 0.0))
		# Real trees are trusted: only a footprint, the carriageway core,
		# or water rejects them (pavement trees sit near both).
		if not _site_ok(x, z, ground, mask,
				VegetationMask.BUILDING | VegetationMask.ROAD | VegetationMask.WATER, 0.0, ctx):
			continue
		var gid := mask.cover_at(x, z)
		if gid >= 0:
			mask.green[gid]["real_trees"] = int(mask.green[gid]["real_trees"]) + 1
		var setting := "street" if mask.built_fraction(x, z) > 0.04 else "park"
		var denot := str(t.get("denotation", ""))
		var pick := _species_at(x, z, setting, ground, ctx, "", denot)
		# A mapped genus / leaf type names the tree itself (OSM tags).
		var tagged := TreeSpecies.species_from_tags(t, str(ctx["biome"]))
		var sp: String = tagged if tagged != "" else pick[0]
		if in_sanam_luang(x, z, ctx, false):
			sp = "tamarind"
		# Street trees are pollarded/younger than open-grown ones.
		var size: float = float(pick[1]) * (0.85 if setting == "street" else 1.0)
		# A surveyed size (a city tree register) sets the scale itself.
		var h := float(t.get("height_m", 0.0))
		if h > 0.0:
			size = clampf(h / float(TreeSpecies.spec(sp)["h"]), 0.25, 1.6)
		_add(plan, x, z, ground, sp, size, 1.0, true)

# --- Land-cover fill -----------------------------------------------------

## Jittered-grid fill per distance band. The near band (≤ mid ring)
## uses FOREST_SPACING_M (closed canopy, Ø 6-9 m crowns) unless the
## mesh budget forces wider spacing; the far band is sized to the
## impostor budget with proportionally broader crowns so the canopy
## still reads closed.
static func _fill_cover(plan: Dictionary, data: LocationData, ground: GroundTruth,
		mask: VegetationMask, ctx: Dictionary, abort: BuildAbort = null) -> void:
	if mask.green.is_empty():
		return
	var m2u: float = ctx["m2u"]
	var mid_u := float(ctx["mid_r"]) * m2u
	var cell_m2 := VegetationMask.CELL_M * VegetationMask.CELL_M
	# Forest area per band (m²) from the cover raster (sampled stride 2).
	var near_a := 0.0
	var far_a := 0.0
	var stride := 2
	if mask._native != null and mask._native.has_method("forest_areas"):
		var is_forest := PackedByteArray()
		is_forest.resize(mask.green.size())
		for i in mask.green.size():
			is_forest[i] = 1 if str(mask.green[i]["class"]) == "forest" else 0
		var areas: Vector2 = mask._native.forest_areas(is_forest, stride, mid_u, cell_m2)
		near_a = areas.x
		far_a = areas.y
	else:
		for cz in range(0, mask.n, stride):
			for cx in range(0, mask.n, stride):
				var gid := mask.cover_at_cell(cx, cz)
				if gid < 0 or str(mask.green[gid]["class"]) != "forest":
					continue
				var x := (float(cx) + 0.5) * mask.cell - mask.half
				var z := (float(cz) + 0.5) * mask.cell - mask.half
				if Vector2(x, z).length() <= mid_u:
					near_a += cell_m2 * stride * stride
				else:
					far_a += cell_m2 * stride * stride
	var budget: int = ctx["budget"]
	var real_n := (plan["pos"] as Array).size()
	var near_cap := maxf(float(budget - real_n) * 0.8, float(budget) * 0.3)
	var s_near := maxf(FOREST_SPACING_M, sqrt(near_a / near_cap)) if near_a > 0.0 else FOREST_SPACING_M
	var s_far := maxf(FOREST_SPACING_M * 1.3, sqrt(far_a / (float(budget * IMPOSTOR_FACTOR) * 0.8))) if far_a > 0.0 else 12.0
	ctx["forest_spacing"] = [s_near, s_far]
	_fill_band(plan, ground, mask, ctx, s_near, 0.0, mid_u, abort)
	if abort != null and abort.requested:
		return
	_fill_band(plan, ground, mask, ctx, s_far, mid_u, INF, abort)

static func _fill_band(plan: Dictionary, ground: GroundTruth, mask: VegetationMask,
		ctx: Dictionary, spacing_m: float, r_in: float, r_out: float, abort: BuildAbort = null) -> void:
	var m2u: float = ctx["m2u"]
	var s := spacing_m * m2u
	var lim := minf(r_out, mask.half * 1.42)
	var steps := int(ceil(minf(lim, mask.half) / s))
	var crown := clampf(spacing_m / FOREST_SPACING_M, 1.0, 2.0)
	var dens_scale := (spacing_m / FOREST_SPACING_M) * (spacing_m / FOREST_SPACING_M)
	var noise: FastNoiseLite = ctx["noise"]
	if mask._native != null and mask._native.has_method("scan_band"):
		var canopy_on := bool(ctx.get("canopy_present", false))
		var skip_gid := PackedByteArray()
		skip_gid.resize(mask.green.size())
		for i in mask.green.size():
			var gg: Dictionary = mask.green[i]
			if str(gg["class"]) == "grass":
				if canopy_on or float(gg["real_trees"]) / (maxf(float(gg["cells"]), 1.0) * 2.25) > 1.0 / 2500.0:
					skip_gid[i] = 1
		var scanned: Array = mask._native.scan_band(spacing_m, m2u, r_in, r_out, skip_gid, SYNTHETIC_BITS, 0.8)
		var pts: PackedVector2Array = scanned[0]
		var gids: PackedInt32Array = scanned[1]
		var bg := eval_ground_batch(pts, ground, float(ctx["treeline"]), 1.25)
		var bg_ok: PackedByteArray = bg.get("ok", PackedByteArray())
		var bg_h: PackedFloat32Array = bg.get("heights", PackedFloat32Array())
		var has_bg := bg_ok.size() == pts.size()
		var sl: Array = ctx.get("sightline", [])
		for i in pts.size():
			if abort != null and abort.requested:
				break
			if has_bg and bg_ok[i] == 0:
				continue
			var x := pts[i].x
			var z := pts[i].y
			var g: Dictionary = mask.green[gids[i]]
			var cls := str(g["class"])
			var p := 1.0
			var setting := "forest"
			var size := 1.0
			var spread := crown
			match cls:
				"forest":
					p = 0.92 * float(zone_rule(x, z, ctx).get("tree_keep", 1.0))
				"orchard":
					p = 0.55; size = 0.4; spread = 1.0; setting = "orchard"
				"cemetery":
					p = 0.07 * dens_scale; setting = "park"
				"wetland":
					p = 0.04 * dens_scale; setting = "rural"
				_:
					var town := mask.built_fraction(x, z) > 0.03
					setting = "park" if town else "rural"
					var grove := noise.get_noise_2d(x * 1.7, z * 1.7)
					p = (0.32 if grove > 0.25 else 0.025) if town else (0.2 if grove > 0.45 else 0.006)
					p *= dens_scale
					spread = 1.0
			if _hash(x, z, 9.0) > p or in_sanam_luang(x, z, ctx, true):
				continue
			if LandmarkSites.tree_cleared(Vector2(x, z), ctx["tree_clears"]):
				continue
			if not sl.is_empty():
				var a: Vector2 = sl[0]
				var b: Vector2 = sl[1]
				var pv := Vector2(x, z)
				var t := clampf((pv - a).dot(b - a) / maxf((b - a).length_squared(), 1.0), 0.0, 1.0)
				if pv.distance_to(a.lerp(b, t)) < lerpf(float(sl[2]), float(sl[3]), t):
					continue
			var hy := 0.0
			if has_bg:
				if bg_ok[i] == 2 and ground.water_at(x, z) > 0.0:
					continue
				hy = bg_h[i]
			else:
				if ground.water_at(x, z) > 0.0 or ground.slope_at(x, z) > 1.25:
					continue
				hy = ground.height_at_world(x, z)
				if ground.asl_y(hy) > float(ctx["treeline"]):
					continue
			var pick := _species_at(x, z, setting if setting != "orchard" else "rural", ground, ctx,
				str(g.get("leaf_type", "")), "", hy)
			var sp: String = pick[0]
			if setting == "orchard":
				sp = "olive" if str(ctx["biome"]) in ["mediterranean", "arid"] else "oak"
			_add(plan, x, z, ground, sp, size * float(pick[1]) * pow(spread, 0.35),
				pow(spread, 0.65), false, hy)
		return
	for gz in range(-steps, steps + 1):
		if abort != null and abort.requested:
			break
		for gx in range(-steps, steps + 1):
			var x := (float(gx) + (_hash(gx, gz, 1.0) - 0.5) * 0.8) * s
			var z := (float(gz) + (_hash(gx, gz, 2.0) - 0.5) * 0.8) * s
			var d := Vector2(x, z).length()
			if d < r_in or d > r_out:
				continue
			var gid := mask.cover_at(x, z)
			if gid < 0:
				continue
			var g: Dictionary = mask.green[gid]
			var cls := str(g["class"])
			var p := 1.0
			var setting := "forest"
			var size := 1.0
			var spread := crown
			match cls:
				"forest":
					# A heritage zone's woods are open woodland, not a closed canopy.
					p = 0.92 * float(zone_rule(x, z, ctx).get("tree_keep", 1.0))
				"orchard":
					p = 0.55
					size = 0.4
					spread = 1.0
					setting = "orchard"
				"cemetery":
					p = 0.07 * dens_scale
					setting = "park"
				"wetland":
					p = 0.04 * dens_scale
					setting = "rural"
				_:
					if cls == "grass" and bool(ctx.get("canopy_present", false)):
						continue
					# Grass: real tree nodes win — a park already mapped
					# tree by tree gets no synthetic additions.
					var cells := maxf(float(g["cells"]), 1.0)
					var mapped := float(g["real_trees"]) / (cells * 2.25)
					if mapped > 1.0 / 2500.0:
						continue
					var town := mask.built_fraction(x, z) > 0.03
					setting = "park" if town else "rural"
					# Clumped: groves where the noise is high, open lawn
					# / meadow elsewhere.
					var grove := noise.get_noise_2d(x * 1.7, z * 1.7)
					p = (0.32 if grove > 0.25 else 0.025) if town else (0.2 if grove > 0.45 else 0.006)
					p *= dens_scale
					spread = 1.0
			if _hash(x, z, 9.0) > p or in_sanam_luang(x, z, ctx, true):
				continue
			if not _site_ok(x, z, ground, mask, SYNTHETIC_BITS, 0.8, ctx):
				continue
			if ground.slope_at(x, z) > 1.25:
				continue
			var pick := _species_at(x, z, setting if setting != "orchard" else "rural", ground, ctx,
				str(g.get("leaf_type", "")))
			var sp: String = pick[0]
			if setting == "orchard":
				sp = "olive" if str(ctx["biome"]) in ["mediterranean", "arid"] else "oak"
			if ground.asl_y(ground.height_at_world(x, z)) > float(ctx["treeline"]):
				continue
			# Broader far crowns: part taller, part wider (no squat blobs).
			_add(plan, x, z, ground, sp, size * float(pick[1]) * pow(spread, 0.35),
				pow(spread, 0.65), false)

## Absence fallback (no OSM trees and no green land cover at all): the
## v1 count of trees scattered off buildings/roads/water.
static func _fallback_scatter(plan: Dictionary, data: LocationData, ground: GroundTruth,
		mask: VegetationMask, ctx: Dictionary, abort: BuildAbort = null) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = data.seed_value + 21
	var urban := not data.buildings.is_empty() or data.relief_metres < 120.0
	var count := RenderSettings.vegetation_count_for(data.quality_preset, urban)
	var m2u: float = ctx["m2u"]
	var r_max := ground.extent_m * 0.93 * m2u
	for i in count:
		if abort != null and abort.requested:
			break
		var ang := rng.randf_range(0.0, TAU)
		var dist := rng.randf_range(60.0 * m2u, r_max)
		var x := cos(ang) * dist
		var z := sin(ang) * dist
		if not _site_ok(x, z, ground, mask, SYNTHETIC_BITS, 1.0, ctx):
			continue
		if ground.asl_y(ground.height_at_world(x, z)) > float(ctx["treeline"]):
			continue
		var pick := _species_at(x, z, "street" if urban else "rural", ground, ctx)
		_add(plan, x, z, ground, pick[0], pick[1], 1.0, false)

# --- Instancing ----------------------------------------------------------

## LOD by distance (budget-demoted farthest-first), then one MultiMesh
## per species/LOD/sector, under one TreeLod.SET_NAME node that keeps
## the LOD-independent state so TreeLodWindow can re-centre the rings on
## the camera at runtime. Returns counts for tests/captures.
static func _emit(root: Node3D, plan: Dictionary, ctx: Dictionary) -> Dictionary:
	var real: Array = plan["real"]
	var st := TreeLod.state(plan, ctx)
	var a := TreeLod.assign(st, ctx.get("eye", Vector2.ZERO))
	var tree_set := Node3D.new()
	tree_set.name = TreeLod.SET_NAME
	tree_set.set_meta("tree_lod", st)
	root.add_child(tree_set)
	var nodes := TreeLod.emit(tree_set, st, a)
	var lod_counts: Array = a["lod"]
	var real_n := 0
	for r in real:
		real_n += int(r)
	return {"trees": lod_counts[0] + lod_counts[1] + lod_counts[2], "real": real_n,
		"lod": lod_counts, "dropped": a["dropped"], "nodes": nodes,
		"biome": ctx["biome"], "spacing": ctx.get("forest_spacing", []),
		"rejected": [ctx.get("rej_mask", 0), ctx.get("rej_water", 0)]}

## ±10% hue/value variance (PRD §4.4); autumn deciduous crowns spread
## from yellow to russet; spring slightly lighter.
static func _instance_tint(sp: String, season: int, h1: float, h2: float, h3: float) -> Color:
	var v := 0.9 + h1 * 0.2
	var c := Color(v * (0.95 + h2 * 0.1), v, v * (0.95 + h3 * 0.1))
	if season == LocationData.Season.AUTUMN and not TreeSpecies.is_evergreen(sp):
		if h2 < 0.3:
			c = Color(1.0, 0.62 + h3 * 0.15, 0.55)  # russet
		elif h2 > 0.75:
			c = Color(0.92, 1.05, 0.8)  # late green-yellow
	return c

# --- v1 compatibility ----------------------------------------------------

static var _canopy_mesh: SphereMesh
static var _card_mats_by_season: Dictionary = {}
static var _card_mesh: QuadMesh

static func _canopy() -> SphereMesh:
	if _canopy_mesh == null:
		_canopy_mesh = SphereMesh.new()
		_canopy_mesh.radial_segments = 14
		_canopy_mesh.rings = 10
		_canopy_mesh.radius = 1.0
		_canopy_mesh.height = 2.0
	return _canopy_mesh

static func _card_mat(season: int, variant: int) -> Material:
	var key := LocationData.clamp_season(season)
	if not _card_mats_by_season.has(key):
		var mats: Array = []
		for b in (MaterialLibrary.leaves(key) as Array).slice(0, 3):
			var m := StandardMaterial3D.new()
			m.albedo_texture = MaterialLibrary.leaf_card_texture()
			m.albedo_color = (b as StandardMaterial3D).albedo_color
			m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			m.alpha_scissor_threshold = 0.42
			m.cull_mode = BaseMaterial3D.CULL_DISABLED
			m.roughness = 0.95
			mats.append(m)
		_card_mats_by_season[key] = mats
	var mats2: Array = _card_mats_by_season[key]
	return mats2[variant % mats2.size()]

## DEPRECATED single-tree node helper (v1 shape), kept only for the
## TerrainBuilder._broadleaf wrapper signature; the world uses the
## instanced species above.
static func _broadleaf(root: Node3D, pos: Vector3, rng: RandomNumberGenerator,
		leaves: Array, trunk_mat: Material, season: int = LocationData.Season.SUMMER) -> void:
	var trunk := TerrainBuilder._add(root, TerrainBuilder._cyl(0.09, 0.17, 1.15, 8), trunk_mat)
	trunk.position = pos + Vector3(0, 0.57, 0)
	var r := rng.randf_range(0.72, 1.12)
	var centre := pos + Vector3(0, 1.15 + r * 0.85, 0)
	var core := TerrainBuilder._add(root, _canopy(), leaves[rng.randi_range(0, leaves.size() - 1)])
	core.scale = Vector3(r * 0.40, r * 0.33, r * 0.40)
	core.position = centre
	if _card_mesh == null:
		_card_mesh = QuadMesh.new()
		_card_mesh.size = Vector2(3.6, 3.1)
	var mat := _card_mat(season, rng.randi_range(0, 2))
	for k in 3:
		var card := TerrainBuilder._add(root, _card_mesh, mat)
		card.scale = Vector3(r, r, r)
		card.rotation.y = float(k) * PI / 3.0 + rng.randf_range(-0.2, 0.2)
		card.position = centre + Vector3(0, (float(k) - 1.0) * 0.22, 0)
