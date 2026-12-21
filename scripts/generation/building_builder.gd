class_name BuildingBuilder
extends RefCounted

## Real OSM building extrusions plus absence-only infill and the
## real-data far city (FarCityBuilder, T5.4). Split out of TerrainBuilder in T1.1c
## with identical (v1) outputs; TerrainBuilder.build_world calls
## build_buildings and adopts the children flat (see _adopt_flat).
## Contract: docs/world-model-contract.md §4. True footprints landed in
## T4.1 (_extrude_polygon: walls + roof cap from the real OSM ring, AABB
## only as the logged corrupt-geometry fallback); the ground parameter
## landed with GroundTruth in T1.4 (the mats parameter lands with its C
## owner later). T4.2: real heights (tag → levels × regional floor →
## neighbour estimate → documented regional default, never a global
## 10 m) and roof forms from roof:shape + roof:height (flat/gabled/
## hipped/mansard/pyramidal/dome); mansard only where tagged or
## Haussmann-regional. T4.3: walls/roofs resolve through
## MaterialLibrary (OSM tags → satellite → regional defaults) with
## real-storey window rows; distant blocks share ≤6 materials.
## Style pass: every building gets an ArchitectureStyle look (region from
## the viewpoint's country, kind from the OSM `building` value / use /
## levels / footprint) that fills what the map leaves untagged — wall
## finish and window pattern (tiled per real storey and bay), roof shape
## and finish, floor height and storeys — and BuildingDetail adds the
## kind- and region-specific roofline (chimneys, dormers, rooftop plant,
## steeples). OSM tags and the satellite roof sample always win.
## T4.5: procedural infill is absence-only and style-matched
## (InfillPlanner). T7.3: real buildings past the preset cap are never
## dropped — they extrude as batched low-poly impostor masses with the
## shared distant materials (same footprint and heights on every
## preset). T5.4: the random silhouette ring is gone; FarCityBuilder
## continues the city past the extent from real data (SettlementMap).

## T7.3 batch sink: while set, _walls/_roof_cap/_roof_form append into
## it under _batch_key instead of adding one node per mesh.
static var _batch: MassBatch = null
static var _batch_key := ""
## Shared-wall index of the real buildings while they extrude (null for
## infill and the far city, which never abut mapped parcels).
static var _party: PartyWalls = null
## Native roof forms computed up front (_prepare_roofs), keyed by their
## exact form inputs, and the ring covers that pass computed, by mass key.
static var _roofs: Dictionary = {}
static var _covers: Dictionary = {}
## Last build's census: {real, impostors, infill, far_blocks, far_towers}.
static var last_stats: Dictionary = {}

## Set by WorldBuildGraph, which clears the facade/mass caches itself
## before its tasks start, so no task's cache entries are lost mid-build.
static var _suppress_begin_build := false

## Buildings subtree: real OSM extrusions (+ impostors past the cap),
## absence-only infill, and the real-data far city.
static func build_buildings(data: LocationData, ground: GroundTruth = null,
		abort: BuildAbort = null) -> Node3D:
	if ground == null:
		ground = GroundTruth.new(data)
	if not _suppress_begin_build:
		FacadeMaterials.begin_build()
		BuildingMasses.begin_build()
	last_stats = {"real": 0, "impostors": 0, "infill": 0}
	ShopLights.begin_build()
	var root := Node3D.new()
	root.name = "Buildings"
	var timings := {}
	# The settlement map only reads the place's imagery and land use, and
	# only the infill and the far city need it: it builds beside the real
	# buildings. "settlement" is the wait for it after them.
	var settle := Thread.new()
	settle.start(func() -> SettlementMap: return SettlementMap.build(data))
	if not data.buildings.is_empty():
		_real_buildings(root, data, ground, abort, timings)
		if abort != null and abort.requested:
			settle.wait_to_finish()
			ShopLights.discard()
			return root
	var t0 := Time.get_ticks_msec()
	var smap: SettlementMap = settle.wait_to_finish()
	timings["settlement"] = Time.get_ticks_msec() - t0
	# The far city's street lights at night (StreetGlow, FarSurface).
	var glow_map := StreetGlow.settle_node(smap)
	if glow_map != null:
		root.add_child(glow_map)
	# Absence-only (T4.5): fills only where OSM has no buildings and the
	# imagery / land cover says settlement; 0 in a fully mapped city.
	t0 = Time.get_ticks_msec()
	_buildings(root, data, ground, smap, abort)
	timings["infill"] = Time.get_ticks_msec() - t0
	if abort != null and abort.requested:
		ShopLights.discard()
		return root
	t0 = Time.get_ticks_msec()
	FarCityBuilder.build(root, data, ground, smap)
	timings["far_city"] = Time.get_ticks_msec() - t0
	t0 = Time.get_ticks_msec()
	ShopLights.add(root, View360.spawn_xz(data))
	BuildingOccluder.build(root, data, ground, View360.spawn_xz(data))
	if FacadeShader.enabled(data.quality_preset):
		FacadeShader.upgrade(root)
	elif FacadeLiteShader.enabled(data.quality_preset):
		FacadeLiteShader.upgrade(root)
	FacadeTextures.end_build()
	timings["finishing"] = Time.get_ticks_msec() - t0
	timings["facade_compose"] = FacadeTextures.compose_ms  # inside the others
	FacadeTextures.compose_ms = 0
	print("BUILDINGS timings ms ", timings)
	print("BUILDINGS census %s (settlement=%s)" % [str(last_stats), smap.source])
	if failed_parts > 0:
		print("BUILDINGS %d masses failed to build" % failed_parts)
	if BuildingMasses.partial_outlines > 0:
		print("BUILDINGS %d outlines under 90%% covered by their parts, %.0f m² unbuilt"
			% [BuildingMasses.partial_outlines, BuildingMasses.partial_lost_m2])
	return root

static func _buildings(root: Node3D, data: LocationData, ground: GroundTruth,
		smap: SettlementMap = null, abort: BuildAbort = null) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = data.seed_value + 7
	var ctx := _height_context(data)
	var plan := InfillPlanner.new(data, ground, smap, ctx)
	var m2u := WorldScale.metres_to_units()
	# Placed infill footprints: boxes are sited only against real
	# buildings, and two overlapping ones of one default height z-fought.
	var placed: Array[PackedVector2Array] = []
	var infill_prisms: Array = []
	# 2x the preset count, in a 9-98 ring: the foreground roofscape
	# must reach the frame bottom (PRD §4.2), not start past a hole.
	for i in RenderSettings.procedural_buildings_for(data.quality_preset) * 2:
		if abort != null and abort.requested:
			break
		var angle := rng.randf_range(0.0, TAU)
		var dist := 60.0 + pow(rng.randf(), 0.75) * 332.0
		var pos := Vector3(cos(angle) * dist, 0, sin(angle) * dist)
		# Fixed RNG call count per iteration keeps the stream (and so every
		# later building) stable whichever branch skips this one.
		var ra := rng.randf()
		var rb := rng.randf()
		var rs := rng.randf()
		if data.landmark_type != "none" and Vector2(pos.x, pos.z).distance_to(
				TerrainBuilder.landmark_world_pos(data)) < 56.0:
			continue
		if ground.is_built_at(pos.x, pos.z):
			continue
		# T3.4 handoff (T4.1): siting excludes real water via
		# GroundTruth — the deprecated WaterBuilder._river_path stub
		# is no longer called from anywhere.
		if ground.water_at(pos.x, pos.z) > 0.0:
			continue
		var gy := ground.height_at_world(pos.x, pos.z)
		if gy < ground.water_level_m + 0.5:
			continue
		if not plan.allows(pos.x, pos.z):
			continue
		# OSM is silent here: the nearest real buildings' kinds and
		# heights (else the region's own mix), sized and rotated per
		# kind, not one box.
		var style := plan.style(pos.x, pos.z, rs)
		var kind := str(style["kind"])
		var size_u := ArchitectureStyle.infill_size_m(kind, ra, rb) * m2u
		var yaw := floorf(rs * 977.0) * PI / 2.0 + (ra - 0.5) * 0.3
		var ring := _rect_ring(Vector2(pos.x, pos.z), size_u, yaw)
		var reach := size_u.length()
		var clear := true
		for q in placed:
			if q[0].distance_to(ring[0]) < reach + q[0].distance_to(q[2]) \
					and not Geometry2D.intersect_polygons(q, ring).is_empty():
				clear = false
				break
		if not clear:
			continue
		placed.append(ring)
		var b := {"kind": kind}
		var look := ArchitectureStyle.resolve(b, str(ctx["region"]),
			str(ctx["density"]), rs, size_u.x * size_u.y / (m2u * m2u))
		var matched := float(style["total_m"]) > 0.0
		var total_m := float(style["total_m"]) if matched else float(look["default_h"])
		var shape := str(look["roof_shape"])
		var rh_m := minf(_roof_height_m(shape, minf(size_u.x, size_u.y) / m2u, 0.0,
			float(look["pitch"])), maxf(total_m - 0.5, 0.0))
		_extrude_polygon(root, data, ground, ring, (total_m - rh_m) * m2u,
			Vector2(pos.x, pos.z), shape, rh_m * m2u, b, ctx,
			maxi(1, roundi(total_m / float(look["floor_h"]))) if matched \
				else int(look["storeys"]), look)
		infill_prisms.append({"ring": ring, "y_lo": gy - 1.0 * m2u, "y_hi": gy + total_m * m2u})
		last_stats["infill"] = int(last_stats.get("infill", 0)) + 1
	data.set_meta(&"infill_prisms", infill_prisms)

## Rotated rectangle footprint (internal units) for procedural masses.
## Squared distance from `b` to the nearer of the camera and the view's
## subject at the map centre.
static func _view_d2(b: Dictionary, eye: Vector2, reach: Vector2 = Vector2.ZERO) -> float:
	var p := Vector2(float(b["x"]), float(b["z"]))
	return minf(p.length_squared(), p.distance_squared_to(_eye_point(p, eye, reach)))

## Distance from `p` to the eye, or to the camera's path through a
## streamed world (eye ± reach, LocationData.detail_reach).
static func eye_dist(p: Vector2, eye: Vector2, reach: Vector2) -> float:
	return p.distance_to(_eye_point(p, eye, reach))

static func _eye_point(p: Vector2, eye: Vector2, reach: Vector2) -> Vector2:
	return eye if reach == Vector2.ZERO else Geometry2D.get_closest_point_to_segment(p, eye - reach, eye + reach)

## Masses that failed to extrude in the last build (a sibling can still
## stand, so the logged fallback does not see them).
static var failed_parts := 0

static func _real_buildings(root: Node3D, data: LocationData, ground: GroundTruth, abort: BuildAbort,
		timings: Dictionary) -> void:
	failed_parts = 0
	var t0 := Time.get_ticks_msec()
	# A curated view can stand a kilometre from the middle of its extent, and
	# look back at it: the building cap keeps what is near either one.
	var eye := View360.spawn_xz(data)
	var reach := data.detail_reach
	# Indices sorted as the buildings would be (sort_custom permutes by its
	# comparisons alone), so each building's skip test runs once, below.
	var order: Array = range(data.buildings.size())
	order.sort_custom(func(i: int, j: int) -> bool:
		return _view_d2(data.buildings[i], eye, reach) < _view_d2(data.buildings[j], eye, reach))
	var sorted: Array = order.map(func(i: int) -> Dictionary: return data.buildings[i])
	var placed := 0
	var aabb_fallbacks := 0
	var impostor := MassBatch.new()
	impostor.meta = {"lod_layer": "Buildings", "lod_impostor": true}
	var cap := CityDetail.max_buildings(data)
	var ctx := _height_context(data)
	ctx["poi_index"] = PoiFacadeIndex.new(data.pois)
	ctx["eye"] = eye
	ctx["eye_reach"] = reach
	# Roof colour samples read natively (PhotoSampler) from a usable photo.
	var img := data.satellite_image
	if img != null and not img.is_empty() and not img.is_compressed():
		ctx["photo"] = GroundCover._photo_sampler(data)
	if data.buildings.any(func(b: Dictionary) -> bool: return bool(b.get("suomenlinna", false))):
		ctx["fortress_mesh"] = SuomenlinnaFortress.accumulator()
	ctx["sea_y"] = ground.render_y(WaterBuilder.SEA_LEVEL_M) if WaterBuilder._has_coastline(data) or LandmarkTerrain.has_sea(data) else -INF
	# The landmark's own OSM footprint (e.g. the cathedral as one beige
	# box) must not duplicate the procedural landmark model.
	var site := TerrainBuilder.landmark_site_xz(data)
	# Real footprints out to just inside the detailed extent edge (the
	# v1 ±105 of 110 units, now metres of the 2400 m extent).
	var edge := WorldScale.detailed_extent_units() * 0.5 * 0.98
	# Which buildings stand (not the landmark's own, inside the extent, not
	# in open water), by data.buildings index.
	var stands := PackedByteArray()
	stands.resize(data.buildings.size())
	for i in data.buildings.size():
		var bi: Dictionary = data.buildings[i]
		stands[i] = 1 if _accepted(data, bi, site, edge) and not _in_open_water(ground, bi) else 0
	var standing := PackedByteArray()
	for i: int in order:
		standing.append(stands[i])
	# Every standing building's plan, on the worker threads, in the order
	# the shared walls below would plan them one by one.
	var to_plan: Array = []
	for i in data.buildings.size():
		if stands[i] != 0 and not _solid_free(data.buildings[i]):
			to_plan.append(data.buildings[i])
	BuildingMasses.prepare(to_plan, ctx)
	# Shared walls between every mass that will stand (same skip rules).
	_party = PartyWalls.build(data, ground, ctx,
		func(i: int) -> bool:
			return not _solid_free(data.buildings[i]) and stands[i] != 0)
	timings["shared_walls_setup"] = Time.get_ticks_msec() - t0
	t0 = Time.get_ticks_msec()
	if RoofGeometry._native:
		_prepare_roofs(ground, ctx, sorted, standing)
	timings["roof_setup"] = Time.get_ticks_msec() - t0
	t0 = Time.get_ticks_msec()
	var lod2_done := Lod2MeshBuilder.build_corridor(root, data, ground, sorted, standing, ctx)
	AmsterdamHouseboats.build_all(root, data, ground, sorted, standing, lod2_done)
	timings["lod2_meshes"] = Time.get_ticks_msec() - t0
	t0 = Time.get_ticks_msec()
	if MeshArrays.defer_buildings:
		MeshArrays._defer_thread = OS.get_thread_caller_id()
	for k in sorted.size():
		var b: Dictionary = sorted[k]
		if abort != null and abort.requested:
			break
		var pos := Vector3(float(b["x"]), 0, float(b["z"]))
		if standing[k] == 0:
			continue
		if lod2_done[k] != 0:
			placed += 1
			continue
		if ShipBuilder.build(root, b, data, ground):
			placed += 1
			continue
		if ChimneyBuilder.build(root, b, ground, float(ctx.get("sea_y", -INF))):
			placed += 1
			continue
		if StupaBuilder.build(root, b, ground, float(ctx.get("sea_y", -INF))):
			placed += 1
			continue
		if StatueBuilder.build(root, b, ground, float(ctx.get("sea_y", -INF))):
			continue
		if placed >= cap and not bool(b.get("mapped_landmark", false)):
			# T7.3: past the preset cap a real building is never dropped:
			# the same footprint/height/roof resolve, extruded as a
			# batched impostor mass (shared distant materials, no ground
			# storey or roofline detail) merged per LodRing cell.
			_batch = impostor
			_batch_key = "%d,%d" % [floori(pos.x / LodRing.MERGE_CELL_M),
				floori(pos.z / LodRing.MERGE_CELL_M)]
			var ok := _extrude_masses(root, data, ground, b, ctx)
			_batch = null
			if ok:
				last_stats["impostors"] = int(last_stats["impostors"]) + 1
				continue
		if not _extrude_masses(root, data, ground, b, ctx):
			# Corrupt-geometry fallback (contract §7 V14): the AABB
			# keys stay only for footprints that cannot be extruded.
			aabb_fallbacks += 1
			# Its AABB as a rectangle footprint first, so it still gets
			# tiled storeys, a roof form and roofline detail.
			if _extrude_masses(root, data, ground, _aabb_footprint(b), ctx):
				placed += 1
				continue
			var fallback_ring := _rect_ring(Vector2(pos.x, pos.z), Vector2(b["size_x"], b["size_z"]), 0.0)
			var footing := BuildingFoundation.sample(ground, fallback_ring, Vector2(pos.x, pos.z), float(ctx["sea_y"]))
			pos.y = float(footing["floor"]) - (0.0 if bool(footing["raised"]) \
				else BuildingFoundation.SINK_M * WorldScale.metres_to_units())
			BuildingFoundation.build(root, fallback_ring, [], footing, b, ground)
			BuildingFoundation.plinth(root, fallback_ring, [], footing, ground,
				ArchitectureStyle.city_of(str(ctx.get("region", ""))) == "stockholm")
			var look := _look_for(b, ctx)
			var res := _resolve_total(b, b, ctx, {}, look)
			var legacy: bool = not (b as Dictionary).has("height_source")
			var shape := _effective_shape(str(b.get("roof_shape", "")),
				str(look["roof_shape"]), legacy)
			var span_m := minf(float(b["size_x"]), float(b["size_z"])) \
				/ WorldScale.metres_to_units()
			var rh_m := _roof_height_m(shape, span_m,
				float(b.get("roof_height_m", 0.0)), float(look["pitch"]))
			# As BuildingMasses.plan: tagged levels are the storeys under the
			# roof, which stands on top; other totals include the roof.
			var wall_m := float(res["total_m"])
			if str(res["source"]) != "levels" or legacy:
				rh_m = minf(rh_m, maxf(wall_m - 0.5, 0.0))
				wall_m -= rh_m
			var wall_w := wall_m * WorldScale.metres_to_units()
			if legacy:
				wall_w = clampf(wall_w, 7.2, 76.0)
			LegacyBoxBuilder.building(root, pos, float(b["size_x"]), float(b["size_z"]),
				wall_w, TerrainBuilder._hash(pos.x, pos.z), data, shape,
				rh_m * WorldScale.metres_to_units(), b)
		placed += 1
	MeshArrays._defer_thread = -1
	timings["mapped"] = Time.get_ticks_msec() - t0
	t0 = Time.get_ticks_msec()
	last_stats["real"] = placed
	_party = null
	_roofs.clear()
	_covers.clear()
	BuildingMasses.end_build()
	impostor.commit(root, "Impostor")
	if ctx.has("fortress_mesh"):
		SuomenlinnaFortress.add_walls(ctx["fortress_mesh"], data, ground)
		SuomenlinnaFortress.finish(ctx["fortress_mesh"], root, data.quality_preset)
	timings["batching"] = Time.get_ticks_msec() - t0
	if aabb_fallbacks > 0:
		push_warning("BuildingBuilder: %d of %d real buildings used the AABB fallback (missing/corrupt footprint, extruded as a rectangle)."
			% [aabb_fallbacks, placed])

## A building's planned masses (BuildingMasses: parts or the footprint,
## heights, roof) extruded; false routes to the logged AABB fallback.
static func _extrude_masses(root: Node3D, data: LocationData,
		ground: GroundTruth, b: Dictionary, ctx: Dictionary) -> bool:
	# One look per building: parts inherit the parent's kind, finish and
	# roof, as they inherit its tags (and one RoofVariety tint).
	var first := root.get_child_count()
	var m2u := WorldScale.metres_to_units()
	var done := false
	var masses := BuildingTerraces.split(BuildingMasses.plan(b, ctx), ground, float(ctx.get("sea_y", -INF)))
	# The building's paint weight (its main mass's look) and its place's tone
	# feed the vertex tint; a distant building's residual (_extrude_polygon)
	# starts from none.
	var chroma := 0.0
	if not masses.is_empty():
		chroma = float(((masses[0] as Dictionary).get("look", {}) as Dictionary).get("vt", 0.0))
	var tone := float(ctx.get("tone", 0.0))
	ctx["wall_vt"] = Color.WHITE
	ctx["roof_vt"] = Color.WHITE
	if _batch != null:
		_batch.chroma = chroma
		_batch.tone = tone
		_batch.wall_vt = Color.WHITE
		_batch.roof_vt = Color.WHITE
	# Its meshes upload once, tinted (RoofVariety), not twice.
	if _batch == null:
		MeshArrays.hold()
	for m in masses:
		var md := m as Dictionary
		if float(md.get("min_m", 0.0)) > 0.0:
			md["seat"] = _seat_under(masses, md["centre"], ground, ctx)
		if ctx.has("fortress_mesh") and SuomenlinnaFortress.build_mass(ctx["fortress_mesh"], md, data, ground):
			done = true
			continue
		if RenderQuality.ultra_desktop(data.quality_preset) and NycCrownMaterials.is_civic_fame(b, md):
			var footing := BuildingFoundation.sample(ground, md["ring"], md["centre"], float(ctx.get("sea_y", -INF)))
			NycCrownMaterials.civic_fame(root, md["centre"], float(footing["floor"]) + float(md["min_m"]) * m2u)
			done = true
			continue
		if _extrude_polygon(root, data, ground, md["ring"], float(md["wall_m"]) * m2u,
				md["centre"], str(md["shape"]), float(md["rh_m"]) * m2u, md["b_eff"], ctx,
				int(md["storeys"]), md["look"], bool(md["main"]), md):
			done = true
			if RenderQuality.ultra_desktop(data.quality_preset) and _batch == null \
					and str(b.get("osm_id", "")) in ["way:75363809", "way:278042253", "way:278069587"]:
				var footing := BuildingFoundation.sample(ground, md["ring"], md["centre"], float(ctx.get("sea_y", -INF)))
				NycCrownMaterials.crown_details(root, b, md, float(footing["floor"]))
		else:
			failed_parts += 1
	if done and _batch == null:
		RoofVariety.tint(root, first, float(b.get("x", 0.0)), float(b.get("z", 0.0)),
			chroma, tone, ctx["wall_vt"], ctx["roof_vt"])
	if _batch == null:
		MeshArrays.release()
	return done

## True for a real building that stands: not the landmark's own footprint
## (the procedural model stands there), not an archetype candidate, and
## inside the detailed extent.
static func _accepted(data: LocationData, b: Dictionary, site: Vector2, edge: float) -> bool:
	var x := float(b["x"])
	var z := float(b["z"])
	if data.landmark_type != "none":
		var entry := LocationData.entry_for_type(data.landmark_type)
		if LandmarkSites.span_dist(Vector2(x, z), site, entry) < LandmarkSites.clear_m(entry) \
				or LandmarkSites.in_model_rect(Vector2(x, z), site, entry):
			return false
	return not _near_landmark_candidate(data, x, z) and absf(x) <= edge and absf(z) <= edge

## A mapped building whose centre and four corner probes all stand in
## water is a polygon mismatch against the canal, not a building in the
## water. Landing-stage canopies (building=roof, use=pier: open roofs on
## posts) would be drawn as walled, windowed houses standing in the canal,
## so they go too. Named buildings, other tagged uses (lighthouses,
## monitoring stations) and boats, bridges, stations and churches are meant
## to sit on or by water.
const WATER_OK_KINDS: Array[String] = ["boat", "houseboat", "boathouse", "bridge",
	"ship", "train_station", "transportation", "church", "cathedral", "chapel"]
## Drop of the eave-level seal cap under a pitched roof (m): a low roof
## rising from the eave line would otherwise z-fight it along the eave.
const SEAL_DROP_M := 0.05

static func _in_open_water(ground: GroundTruth, b: Dictionary) -> bool:
	var canopy := str(b.get("kind", "")) == "roof" or str(b.get("use", "")) == "pier"
	if not canopy and (str(b.get("kind", "")) in WATER_OK_KINDS \
			or str(b.get("name", "")) != "" or str(b.get("use", "")) != ""):
		return false
	var x := float(b["x"])
	var z := float(b["z"])
	var hx := float(b.get("size_x", 0.0)) * 0.35
	var hz := float(b.get("size_z", 0.0)) * 0.35
	var probes: Array[Vector2] = [Vector2.ZERO, Vector2(hx, hz), Vector2(-hx, hz),
		Vector2(hx, -hz), Vector2(-hx, -hz)]
	for o in probes:
		if ground.water_at(x + o.x, z + o.y) <= 0.0:
			return false
	return true

## One footprint ring as vertical walls (facade) plus a triangulated
## roof cap: rotation, L/T/concave shapes, and party-wall adjacency
## survive because the ring is meshed as drawn — nothing is re-squared.
## Dry walls sink 0.6 m into the lowest ground. Low waterfront walls
## stand on a supported floor above wave crests. height_world is the WALL height; a
## pitched shape rises roof_h_world above the wall top (T4.2). Returns
## false when the ring cannot be triangulated (the caller falls back
## to AABB).
static func _extrude_polygon(root: Node3D, data: LocationData,
		ground: GroundTruth, ring: PackedVector2Array, height_world: float,
		centre: Vector2, shape: String = "flat", roof_h_world: float = 0.0,
		b: Dictionary = {}, ctx: Dictionary = {}, storeys: int = 0,
		look: Dictionary = {}, with_detail: bool = true, mass: Dictionary = {}) -> bool:
	# Courtyards: the cap triangulates a keyhole ring (no hole support).
	var holes: Array = mass.get("holes", [])
	var cap := RingGeometry.bridge_holes(ring, holes) if not holes.is_empty() else PackedVector2Array()
	var idx := Geometry2D.triangulate_polygon(cap if not holes.is_empty() else ring)
	if not holes.is_empty():
		idx = RingGeometry.drop_hole_triangles(cap, idx, holes)
	if idx.size() < 3:
		return false
	# Wholly inside a mass at least as tall: nothing of it shows but a roof
	# z-fighting the other's. Not a terrace piece: its footprint's key is
	# registered with the lowest terrace's top, not its own.
	if _party != null and mass.has("key") and float(mass.get("min_m", 0.0)) <= 0.0 \
			and not mass.has("terrace") \
			and _party.enclosed(ring, str(mass["key"]), roof_h_world):
		return true
	var footing := BuildingFoundation.sample(ground, ring, centre, float(ctx.get("sea_y", -INF)),
		float(mass.get(BuildingTerraces.PLINTH_KEY, BuildingFoundation.PLINTH_TALL_M)),
		float(mass.get(BuildingTerraces.SNAP_KEY, 0.0)))
	var base := float(footing["floor"])
	# Walls sink 0.6 m below the lowest ground (no floating on slopes);
	# the real height stands above that ground, not above the sunk base.
	var sink := 0.0 if bool(footing["raised"]) else BuildingFoundation.SINK_M * WorldScale.metres_to_units()
	var top := _standing_top(footing, height_world, b)
	base -= sink
	if float(mass.get("min_m", 0.0)) > 0.0:
		# A raised part (a setback, a crown) stands on the mass under it:
		# that mass's floor, less whatever its plinth took out of its
		# height. Seated on its own ring it hung in the air above a tower
		# on a slope.
		var seat: Array = mass.get("seat", [])
		var floor_y := float(seat[0]) if not seat.is_empty() else base + sink
		var shift := float(seat[1]) if not seat.is_empty() else 0.0
		base = floor_y + float(mass["min_m"]) * WorldScale.metres_to_units() - shift
		top = floor_y + height_world - shift
	else:
		BuildingFoundation.build(root, ring, holes, footing, b, ground)
		BuildingFoundation.plinth(root, ring, holes, footing, ground, ArchitectureStyle.city_of(str(ctx.get("region", ""))) == "stockholm")
	# Party walls: hidden stretches skipped, firewalls above lower
	# neighbours, gables (not slopes) and no cornice on shared edges.
	var cover: Array = []
	var party := PackedByteArray()
	var fire: Material = null
	if _party != null and mass.has("key"):
		cover = _cover_for(ring, str(mass["key"]), true)
		party = PartyWalls.party_flags(cover)
		# A mapped part stands against its own building's lower parts, which
		# leave windows above them, not a blank lot-line wall.
		if not bool(mass.get("own_parts", false)):
			fire = PartyWalls.firewall(look)
	# T4.3: tags → satellite → regional resolution with real storey
	# rows; past the fidelity radius the ≤6 distant set is shared.
	var region := str(ctx.get("region", "generic"))
	var fidelity := int(ctx.get("fidelity", 2))
	var seed_at: Vector2 = mass.get(BuildingTerraces.SEED_KEY, centre)
	var seed_v := TerrainBuilder._hash(seed_at.x, seed_at.y)
	# Geometry detail follows the camera (eye_d). Full materials also stay on
	# the view's subject at the map centre, which a far eye looks back at.
	var eye_d := eye_dist(centre, ctx.get("eye", Vector2.ZERO) as Vector2,
		ctx.get("eye_reach", Vector2.ZERO) as Vector2)
	# A mapped landmark keeps full detail at any distance: it is the skyline.
	var distant := _batch != null or (not bool(b.get("mapped_landmark", false)) \
		and minf(eye_d, centre.length()) / WorldScale.metres_to_units() > MaterialLibrary.full_detail_radius_m(fidelity))
	# A plinth a storey tall gets that storey's doors and windows, near only.
	if with_detail and not distant and float(mass.get("min_m", 0.0)) <= 0.0:
		BuildingBasement.dress(root, ring, footing, ground, party)
	var facade: Material
	var wall_vt := Color.WHITE
	if distant and with_detail:
		var fpair := FacadeMaterials.distant_wall_and_residual(b, region, storeys,
			fidelity, seed_v, look)
		facade = fpair[0]
		wall_vt = fpair[1]
	else:
		facade = FacadeMaterials.facade_for_building(b, region, storeys,
			fidelity, distant, seed_v, look)
	# Roof sampling spans the ring's AABB. A distant building reads it too: its
	# roof colour (a residual on the shared roofs) then follows the imagery.
	var hint := Color(0, 0, 0, 0)
	var bb := RingGeometry.aabb(ring)
	var photo: Object = ctx.get("photo", null)
	if photo != null:
		hint = photo.roof_sample(centre.x, centre.y, bb.size.x, bb.size.y)
	else:
		hint = MaterialLibrary.sampled_roof_color(data,
			centre.x, centre.y, bb.size.x, bb.size.y,
			Callable(TerrainBuilder, "satellite_uv"))
	var roof_mat: Material
	var roof_vt := Color.WHITE
	if distant and with_detail:
		var rpair := FacadeMaterials.distant_roof_and_residual(b, region, shape,
			hint, fidelity, seed_v, look)
		roof_mat = rpair[0]
		roof_vt = rpair[1]
	else:
		roof_mat = FacadeMaterials.roof_for_building(b, region, shape,
			hint, fidelity, distant, seed_v, look)
	if bool(b.get("mapped_landmark", false)) and not distant:
		roof_mat = HeroLook.roof(b, roof_mat)
	# A distant building keeps its own colour on the shared materials: the
	# residual against them rides in its vertex tint (an impostor's batch, or
	# RoofVariety.tint through the build context).
	if distant and with_detail:
		if _batch != null:
			_batch.wall_vt = wall_vt
			_batch.roof_vt = roof_vt
		else:
			ctx["wall_vt"] = wall_vt
			ctx["roof_vt"] = roof_vt
	# Tile repeats follow the real storey count, kept within ~30% of the
	# style's floor height so a roof carved out of the total never squashes
	# the windows (a mansard eats most of an attic floor).
	var v_rep := float(maxi(storeys, 1))
	if not look.is_empty():
		# height_world is the wall's absolute top: a raised part counts its own.
		var wall_m := height_world / WorldScale.metres_to_units() - float(mass.get("min_m", 0.0))
		v_rep = BuildingWalls.storey_repeats(wall_m, storeys, float(look["floor_h"]))
	# T4.6: a ground storey of its own (shopfront, signage band, a
	# chalet's rendered base) under the tiled storeys when the look has one.
	var ground_mat: Material = null
	var shop_materials := {}
	# A raised part (min_height) has no street storey of its own.
	var raised := float(mass.get("min_m", 0.0)) > 0.0
	if FacadeMaterials.facade_uv(facade).z > 0.0 and v_rep >= 2.0 and _batch == null and not raised:
		ground_mat = FacadeMaterials.ground_for_building(b, fidelity, distant, look)
		var poi_index: PoiFacadeIndex = ctx.get("poi_index", null)
		if poi_index != null and not distant and fidelity > 1 and not look.is_empty():
			var shops := poi_index.for_ring(ring)
			for edge in shops:
				# A shared look bounds POI materials to the six fascia colours,
				# rather than multiplying them by every building's wall variant.
				var shop_look := {"wall_set": "concrete", "ground": "shop", "bay_m": 3.2,
					"floor_h": 3.3, "ground_colour": PoiFacadeIndex.colour(shops[edge])}
				if str(look.get("city", "")) == "helsinki":
					shop_look["city"] = "helsinki"  # takes Helsinki's warm bounce (FacadeTextures.HELSINKI_BOUNCE)
				var shop_mat := FacadeMaterials.ground_for_building({}, fidelity, false, shop_look)
				if shop_mat != null:
					shop_materials[edge] = shop_mat
			if not shop_materials.is_empty() and ground_mat == null:
				ground_mat = facade
	var bay_scale := float(look.get("bay_scale", 1.0))
	var upper := maxi(1, int(v_rep) - (1 if ground_mat != null else 0))
	var bands := {"piano": false, "attic": false}
	var attic_mat: Material = null
	if not distant and _batch == null and fidelity >= 2 and not raised and not look.is_empty() \
			and FacadeMaterials.facade_uv(facade).z > 0.0:
		bands = BuildingWalls.band_plan(look, seed_v, upper, cover, top)
		if bool(bands["attic"]):
			attic_mat = FacadeMaterials.facade_for_building(b, region, storeys, fidelity, false,
				seed_v, BuildingWalls.attic_look(look))
	if fidelity >= 2 and look.has("tower_look") and FacadeMaterials.facade_uv(facade).z > 0.0:
		var mech := BuildingWalls.mech_floors(upper, seed_v, with_detail)
		if not mech.is_empty():
			bands["mech"] = mech
			bands["louvre"] = FacadeTextures.louvre(1, str(look["wall_set"]) == "glass")
	var wall_unit_u := float(look.get("floor_h", 3.3)) * WorldScale.metres_to_units()
	if top - base < 0.05 * WorldScale.metres_to_units():
		pass  # a part that is only roof (a dome on its drum) has no walls
	elif ground_mat != null:
		var m2u := WorldScale.metres_to_units()
		var fh_u := float(look["floor_h"]) * m2u
		var gh_u := fh_u * (1.15 if not shop_materials.is_empty() or str(look.get("ground", "")) in ["shop", "signage"] else 1.0)
		var g_top := minf(base + sink + gh_u,
			top - fh_u * 0.6)
		wall_unit_u = (top - g_top) / float(maxi(upper, 1))
		_walls(root, ring, base, g_top, ground_mat, (g_top - base) / gh_u, cover, fire, false, shop_materials, bay_scale)
		BuildingWalls.upper_walls(root, ring, g_top, top, facade, attic_mat, upper, bands, cover, fire, bay_scale)
	else:
		if top - base >= wall_unit_u * 0.7:
			wall_unit_u = (top - base) / maxf(v_rep, 1.0)
		BuildingWalls.upper_walls(root, ring, base, top, facade, attic_mat, upper, bands, cover, fire, bay_scale)
	for h in holes:
		var hc: Array = _party.ring_cover(h, str(mass["key"]), true) if _party != null and mass.has("key") else []
		_walls(root, h, base, top, facade, v_rep, hc, fire, true, {}, bay_scale)
	var preset := data.quality_preset if data != null else int(RenderSettings.Preset.HIGH)
	var trim := BuildingTrim.kind(shape, eye_d / WorldScale.metres_to_units(), BuildingTrim.radius_m(preset))
	var job := _roof_job(ring, top, height_world, shape, roof_h_world, look, party, holes)
	# An overhanging eave is the roofline: a stone cornice under it would
	# lie in (or poke through) the roof's own slope.
	if not job.is_empty() and float(job[1]) < top:
		trim = BuildingTrim.NONE
	if job.is_empty():
		_roof_cap(root, ring, idx, top, roof_mat, trim, cap, party, str(look.get("wall_set", "")))
	else:
		# Under a pitched roof the cap is only a seal: SEAL_DROP_M below the
		# eave, so a low roof rising from the eave line never shares its
		# plane. The cornice keeps the wall top (no parapet sinks a deck).
		BuildingTrim.add(root, ring, top, trim, party, str(look.get("wall_set", "")))
		_roof_cap(root, ring, idx, top - SEAL_DROP_M * WorldScale.metres_to_units(), roof_mat,
			BuildingTrim.NONE, cap, party)
	var gable_front := str((look.get("relief", {}) as Dictionary).get("gable", "")) != ""
	var roofed := false
	if not job.is_empty():
		# Near ordinary buildings: a gable end is wall, not a triangle of tile.
		var gable_look := look if not distant and _batch == null \
			and not bool(b.get("mapped_landmark", false)) else {}
		roofed = _roof_form(root, job[0], job[1], job[2], shape, roof_mat, party, gable_front, job[6],
			RoofForms.axis_from_tags(b, ring), gable_look, facade if not gable_look.is_empty() else null,
			wall_unit_u, bay_scale, fire != null)
	if not roofed:
		# No pitched roof built (flat, or no form fits): dormers, stacks and
		# gables must not stand on a roof that is not there.
		shape = "flat"
		roof_h_world = 0.0
	if with_detail and fidelity >= 2 and shape == "flat" and look.has("tower_look"):
		TowerTop.add(root, ring, top, height_world / WorldScale.metres_to_units(), seed_v,
			FacadeTextures.louvre(1, str(look["wall_set"]) == "glass"), roof_mat)
	if not distant and _batch == null and not look.is_empty() \
			and eye_d < FacadeRelief.radius_m(preset) * WorldScale.metres_to_units():
		var g_y := base if ground_mat == null else minf(base + sink
			+ float(look["floor_h"]) * WorldScale.metres_to_units()
			* (1.15 if not shop_materials.is_empty() or str(look.get("ground", "")) in ["shop", "signage"] else 1.0),
			top - float(look["floor_h"]) * WorldScale.metres_to_units() * 0.6)
		FacadeRelief.add(root, {"ring": ring, "cover": cover, "base": base, "g_top": g_y,
			"top": top, "v_rep": v_rep, "storeys": storeys, "look": look, "facade": facade, "bands": bands,
			"seed": seed_v, "party": _party, "b": b, "ground_y": base + sink, "shop_edges": shop_materials,
			"roof_h": roof_h_world, "shape": shape, "gable_front": gable_front, "raised": raised,
			"party_flags": party, "screens": RenderQuality.ultra_desktop(preset), "ultra": RenderQuality.ultra_desktop(preset),
			"wall_lanterns": RenderQuality.ultra_desktop(preset),
			"shop_lights": RenderQuality.ultra_desktop(preset)
				and eye_d < ShopLights.SHOP_RADIUS_M * WorldScale.metres_to_units()})
	if with_detail and not distant and _batch == null and not look.is_empty():
		var before := root.get_child_count()
		BuildingDetail.add(root, ring, top, height_world, shape, roof_h_world,
			look, facade, roof_mat, seed_v, eye_d < BuildingDetail.near_radius(preset, data),
			party, gable_front, RenderQuality.ultra_desktop(preset), data.country if data != null else "",
			RenderQuality.is_forward_plus() and preset >= RenderSettings.Preset.HIGH,
			BuildingTrim.deck(top, trim), holes)
		# Roofline detail is the near LOD ring (LodRing.DETAIL_M); church
		# towers are skyline and stay in every ring.
		if str(look.get("kind", "")) != "religious":
			for k in range(before, root.get_child_count()):
				root.get_child(k).set_meta("lod_detail", true)
	return true

## Ring without its OSM closing duplicate (the fetcher keeps every
## node), requiring three distinct corners and a non-degenerate area.

# --- Delegators: implementation in BuildingHeights / BuildingWalls. ---
static func _legacy_region(data: LocationData) -> String:
	return BuildingHeights._legacy_region(data)

static func _density(data: LocationData) -> String:
	return BuildingHeights._density(data)

static func _area_m2(b: Dictionary) -> float:
	return BuildingHeights._area_m2(b)

static func _look_for(b: Dictionary, ctx: Dictionary) -> Dictionary:
	return BuildingHeights._look_for(b, ctx)

static func _height_context(data: LocationData) -> Dictionary:
	return BuildingHeights._height_context(data)

static func _resolve_total(m: Dictionary, b: Dictionary, ctx: Dictionary,
		parent_res: Dictionary, look: Dictionary) -> Dictionary:
	return BuildingHeights._resolve_total(m, b, ctx, parent_res, look)

static func _inferred_total(x: float, z: float, ctx: Dictionary,
		look: Dictionary) -> Dictionary:
	return BuildingHeights._inferred_total(x, z, ctx, look)

static func _tagged_within(ctx: Dictionary, x: float, z: float, kind: String) -> Array:
	return BuildingHeights._tagged_within(ctx, x, z, kind)

static func _median(a: Array) -> float:
	return BuildingHeights._median(a)

static func _effective_shape(raw: String, default_roof: String, legacy: bool) -> String:
	return BuildingHeights._effective_shape(raw, default_roof, legacy)

static func _roof_height_m(shape: String, span_m: float, tag_m: float, pitch: float = 1.0) -> float:
	return BuildingHeights._roof_height_m(shape, span_m, tag_m, pitch)

static func _ring_span_m(ring: PackedVector2Array) -> float:
	return BuildingHeights._ring_span_m(ring)

static func _clean_ring(raw: PackedVector2Array) -> PackedVector2Array:
	return BuildingWalls._clean_ring(raw)

static func _walls(root: Node3D, ring: PackedVector2Array, base: float,
		top: float, mat: Material, v_repeat: float = 1.0, cover: Array = [],
		fire: Material = null, invert: bool = false, edge_materials: Dictionary = {},
		bay_scale: float = 1.0) -> void:
	BuildingWalls._walls(root, ring, base, top, mat, v_repeat, cover, fire, invert, edge_materials, bay_scale)

static func _roof_cap(root: Node3D, ring: PackedVector2Array, idx: PackedInt32Array,
		top: float, mat: Material, trim: int = 0, cap: PackedVector2Array = PackedVector2Array(),
		party: PackedByteArray = PackedByteArray(), wall_set: String = "") -> void:
	BuildingWalls._roof_cap(root, ring, idx, top, mat, trim, cap, party, wall_set)

static func _roof_form(root: Node3D, ring: PackedVector2Array, top: float,
		rh: float, shape: String, mat: Material, party: PackedByteArray = PackedByteArray(),
		gable_front: bool = false, holes: Array = [], axis: Vector2 = Vector2.ZERO,
		gable_look: Dictionary = {}, facade: Material = null, unit_u: float = 0.0,
		bay_scale: float = 1.0, has_firewall: bool = true) -> bool:
	var key := [ring, top, rh, shape, party, gable_front, holes] if not _roofs.is_empty() else []
	var mesh := RoofGeometry.mesh_of(_roofs[key]) if axis == Vector2.ZERO and _roofs.has(key) \
		else RoofGeometry.form_mesh(ring, top, rh, shape, party, gable_front, holes, axis)
	if mesh != null and not gable_look.is_empty() and shape in RoofGeometry.GABLED:
		var is_glass := str(gable_look.get("wall_set", "")) == "glass"
		var gables := RoofGeometry.split_gables(mesh, ring,
			party if has_firewall and not is_glass else PackedByteArray())
		if gables[0] != null:
			var uvp := FacadeMaterials.facade_uv(facade) if facade != null else Vector3.ZERO
			if facade != null and uvp.z > 0.0 and unit_u > 0.0 \
					and (is_glass or (shape == "skillion" and rh >= unit_u * 1.4) or rh >= unit_u * 2.4):
				var blank_mat := FacadeMaterials.blank_for_facade(facade)
				var dressed := Lod2WallLayout.dress_gable_mesh(gables[0] as ArrayMesh, top, unit_u,
					maxf(uvp.x * bay_scale, 1.0), maxf(uvp.y, 1.0), blank_mat != null)
				if dressed[0] != null:
					TerrainBuilder._add(root, dressed[0], facade)
				if dressed[1] != null:
					TerrainBuilder._add(root, dressed[1], blank_mat if blank_mat != null else facade)
			else:
				(gables[0] as ArrayMesh).set_meta(RoofVariety.WALL_TINT, PartyWalls.gable_tint(gable_look))
				TerrainBuilder._add(root, gables[0], PartyWalls.gable(gable_look))
		if gables[1] != null:
			TerrainBuilder._add(root, gables[1], PartyWalls.firewall(gable_look))
	if mesh != null and _batch != null:
		_batch.add_mesh(_batch_key, mat, mesh)
	elif mesh != null:
		TerrainBuilder._add(root, mesh, mat)
	return mesh != null

## Top of a mass standing on `footing`. A tagged height runs from the
## lowest ground, so the plinth comes out of it, though never most of the
## building: a tall plinth on a steep site is a storey of its own, and a
## low building still shows a storey above its floor. Levels count from
## the floor and stand on top.
static func _standing_top(footing: Dictionary, height_world: float, b: Dictionary) -> float:
	var m := WorldScale.metres_to_units()
	var floor_y := float(footing["floor"])
	if str(b.get("height_source", "")) != "tag_height":
		return floor_y + height_world
	var out_of_height := minf(float(footing["plinth"]), maxf(BuildingFoundation.PLINTH_MAX_M * m, height_world * 0.35))
	return maxf(floor_y + height_world - out_of_height, floor_y + minf(height_world, BuildingFoundation.MIN_BODY_M * m))

## [floor, height lost to the plinth] of the standing mass of `masses`
## that a raised mass at `centre` rests on: the one whose ring holds it,
## else the nearest standing mass. Empty when nothing stands on the ground.
static func _seat_under(masses: Array, centre: Vector2, ground: GroundTruth, ctx: Dictionary) -> Array:
	var m2u := WorldScale.metres_to_units()
	var best: Array = []
	var best_d := INF
	for m in masses:
		var md := m as Dictionary
		if float(md.get("min_m", 0.0)) > 0.0:
			continue
		var ring: PackedVector2Array = md["ring"]
		var inside := Geometry2D.is_point_in_polygon(centre, ring)
		var d := 0.0 if inside else centre.distance_squared_to(md["centre"] as Vector2)
		if not best.is_empty() and not inside and d >= best_d:
			continue
		best_d = d
		var footing := BuildingFoundation.sample(ground, ring, md["centre"], float(ctx.get("sea_y", -INF)),
			float(md.get(BuildingTerraces.PLINTH_KEY, BuildingFoundation.PLINTH_TALL_M)),
			float(md.get(BuildingTerraces.SNAP_KEY, 0.0)))
		var height_world := float(md["wall_m"]) * m2u
		best = [float(footing["floor"]), float(footing["floor"]) + height_world - _standing_top(footing, height_world, md["b_eff"])]
		if inside:
			break
	return best

## Floor under a mass, clearing the visible water for accepted
## waterfront buildings (shrines, boathouses, named pier structures).
## The carved seabed is not their floor datum.
static func _mass_base(ground: GroundTruth, ring: PackedVector2Array, centre: Vector2,
		sea_y: float = -INF) -> float:
	return float(BuildingFoundation.sample(ground, ring, centre, sea_y)["floor"])

## The roof form's inputs [ring, top, rh, shape, party, gable_front,
## holes] for a pitched mass, or [] when it has none. Eave overhang (style
## metres) for gabled/hipped/pyramidal roofs: the eave line drops by the
## roof's own slope so the pitch is kept. A terrace keeps its eaves flush
## (no overhang into the neighbour).
static func _roof_job(ring: PackedVector2Array, top: float, height_world: float,
		shape: String, roof_h_world: float, look: Dictionary, party: PackedByteArray,
		holes: Array) -> Array:
	if shape == "flat" or roof_h_world <= 0.01:
		return []
	# A detached gabled house of 9+ corners roofs its simplified ring
	# (RoofForms.gable_ring): true gables, not an inset hip.
	if shape == "gabled" and ring.size() > 8 and holes.is_empty() and not party.has(1):
		var gable := RoofForms.gable_ring(ring)
		if not gable.is_empty():
			ring = gable
			party = PackedByteArray()
	var gable_front := str((look.get("relief", {}) as Dictionary).get("gable", "")) != ""
	var eave_u := float(look.get("eave", 0.0)) * WorldScale.metres_to_units()
	if eave_u > 0.0 and shape in ["gabled", "hipped", "pyramidal"] \
			and not party.has(1) and holes.is_empty():
		var half := maxf(_ring_span_m(ring) * WorldScale.metres_to_units() * 0.5, 0.01)
		var drop := minf(eave_u * roof_h_world / half, height_world * 0.25)
		return [RoofGeometry.offset_ring(ring, eave_u), top - drop, roof_h_world + drop,
			shape, party, gable_front, []]
	return [ring, top, roof_h_world, shape, party, gable_front, holes]

## _party.ring_cover, reusing the one _prepare_roofs computed for this
## mass (`take` hands it over: the walls may read it, nothing reuses it).
static func _cover_for(ring: PackedVector2Array, key: String, take: bool = false) -> Array:
	var hit: Array = _covers.get(key, [])
	if not hit.is_empty() and hit[0] == ring:
		if take:
			_covers.erase(key)
		return hit[1]
	var cover := _party.ring_cover(ring, key)
	if not take:
		_covers[key] = [ring, cover]
	return cover

## _cover_for with the cover already computed: the one kept for this
## mass when it is the same ring, else `cover`, kept.
static func _cover_known(ring: PackedVector2Array, key: String, cover: Array) -> Array:
	var hit: Array = _covers.get(key, [])
	if not hit.is_empty() and hit[0] == ring:
		return hit[1]
	_covers[key] = [ring, cover]
	return cover

## Every standing mass's roof form, computed up front on every core
## (RoofKernels.form_many) with _extrude_polygon's own inputs: _roof_form
## takes a result only when its call matches it exactly.
static func _prepare_roofs(ground: GroundTruth, ctx: Dictionary,
		sorted: Array, standing: PackedByteArray) -> void:
	var m2u := WorldScale.metres_to_units()
	var masses: Array = []
	for k in sorted.size():
		var b: Dictionary = sorted[k]
		if _solid_free(b) or standing[k] == 0:
			continue
		for m in BuildingMasses.plan(b, ctx):
			var md := m as Dictionary
			if SuomenlinnaSite.fortress(md["b_eff"]):
				continue
			if RoofForms.axis_from_tags(md["b_eff"], md["ring"]) != Vector2.ZERO:
				continue  # an axis of its own: the GDScript roof path builds it
			masses.append(md)
	# The shared-wall covers read the finished index only: on the worker
	# threads (native PartyIndex), filed below as _cover_for would.
	var covers: Array = []
	covers.resize(masses.size())
	if _party != null and PartyWalls._native:
		var job := func(i: int) -> void:
			var md: Dictionary = masses[i]
			if md.has("key"):
				covers[i] = _party.ring_cover(md["ring"], str(md["key"]))
		if OS.get_processor_count() <= 2:
			for i in masses.size():
				job.call(i)
		else:
			var group := WorkerThreadPool.add_group_task(job, masses.size(), -1, true, "RoofCovers")
			WorkerThreadPool.wait_for_group_task_completion(group)
	var jobs: Array = []
	for i in masses.size():
		var md: Dictionary = masses[i]
		var ring: PackedVector2Array = md["ring"]
		var height_world := float(md["wall_m"]) * m2u
		var party := PackedByteArray()
		if _party != null and md.has("key"):
			var cover: Array = _cover_known(ring, str(md["key"]), covers[i]) if covers[i] != null \
				else _cover_for(ring, str(md["key"]))
			party = PartyWalls.party_flags(cover)
		var job := _roof_job(ring, _mass_base(ground, ring, md["centre"], float(ctx.get("sea_y", -INF))) + height_world,
			height_world, str(md["shape"]), float(md["rh_m"]) * m2u, md["look"], party,
			md.get("holes", []))
		if not job.is_empty():
			jobs.append(job)
	var res: Array = ClassDB.class_call_static("RoofKernels", "form_many", jobs)
	for i in jobs.size():
		_roofs[jobs[i]] = res[i]

## A vessel, a chimney or a statue: drawn by its own builder, outside the
## masses, shared walls and roof forms.
static func _solid_free(b: Dictionary) -> bool:
	return ShipBuilder.accepts(b) or ChimneyBuilder.accepts(b) or StupaBuilder.accepts(b) or StatueBuilder.accepts(b)

## A mapped landmark candidate clears nothing: its own building is the model.
static func _near_landmark_candidate(data: LocationData, x: float, z: float) -> bool:
	for c in data.landmark_candidates:
		if bool(c.get("mapped", false)):
			continue
		var at := Vector2(float(c.get("x", 0.0)), float(c.get("z", 0.0)))
		if LandmarkSites.span_dist(Vector2(x, z), at, c) < float(c.get("clear_m", LandmarkSites.OSM_CLEAR_M)) \
				or LandmarkSites.in_model_rect(Vector2(x, z), at, c):
			return true
	return false

static func _rect_ring(c: Vector2, size: Vector2, yaw: float) -> PackedVector2Array:
	return BuildingWalls._rect_ring(c, size, yaw)

static func _aabb_footprint(b: Dictionary) -> Dictionary:
	return BuildingWalls._aabb_footprint(b)
