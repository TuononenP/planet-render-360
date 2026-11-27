class_name FarCityBuilder
extends RefCounted

## T5.4 + T7.3 — the city past the detailed extent, from real data.
## Replaces the v1 random silhouette ring. Every SettlementMap cell
## past the detailed square (R_IN each way) to SettlementMap.RADIUS_M
## that real evidence calls built (far imagery drape texture/colour + OSM
## built-up landuse) gets
## low-poly textured masses:
##  - density thins with the settlement score and with distance
##    (THIN_FAR at the map edge) — haze (AtmosphereRig) does the rest;
##  - near (< SPLIT_M) a cell splits into 2x2 street blocks, farther it
##    is one block mass; a low-score residential cell gets low houses;
##  - kind from the landuse class (industrial sheds, commercial,
##    apartment fabric), storeys / floor height / roof form from the
##    region's ArchitectureStyle profile, blended from the real
##    buildings' median height at the extent edge (no step at 1.2 km);
##  - none in blocked cells (parks, forest, rivers, sea), on steep
##    slopes (> MAX_SLOPE), under the far sea plane, or at landmarks;
##  - modern towers ONLY where OSM maps them: LocationData.far_towers
##    (real footprints and heights, glass curtain for offices).
## Materials are the shared distant facade/roof set (FacadeMaterials,
## ≤ 6 per region) plus the glass curtain, tiled per real bay/storey by
## BuildingBuilder._walls — textured fabric, never flat boxes. Geometry
## is batched (MassBatch) per octant x distance band x material, tagged
## lod_layer "FarCity" with meta far_r0 (band inner radius) so LodRing
## shows bands up to the preset's reach; positions never depend on the
## preset (AC-12).

const R_IN := 1230.0
const SPLIT_M := 3500.0
const BANDS: Array[float] = [1200.0, 2500.0, 4500.0, 7500.0, 12001.0]
const MIN_SCORE := 0.22
const THIN_FAR := 0.55
const MAX_SLOPE := 0.3
const STREET_M := 12.0
const LANDMARK_CLEAR_M := 120.0
## An apartment lot wider than PAIR_MIN_M holds two narrower buildings,
## PAIR_GAP_M apart, in PAIR_SHARE of its lots.
const PAIR_MIN_M := 28.0
## A house lot's two houses stand at most this share of the lot apart
## along the lot, so a turned house stays inside its lot.
const HOUSE_SPREAD := 0.4
const PAIR_GAP_M := 5.0
const PAIR_SHARE := 0.35
## Patch size of a district's character (_district; CityKernels matches).
const DISTRICT_M := 600.0
## Grid _at snaps the continuous-map XZ to before hashing (CityKernels matches).
const HASH_SNAP_M := 0.5
## Native CityKernels when loaded.
static var _native := ClassDB.class_exists("CityKernels")

static func _hash(x: float, z: float, salt: float = 0.0) -> float:
	return fposmod(sin(x * 12.9898 + z * 78.233 + salt * 37.719) * 43758.5453, 1.0)

## _hash at world XZ (x, z) taken on the continuous map (data.origin_m):
## a lot, block or tower hashes the same in every streamed world, so the
## far city keeps its blocks through a swap instead of reshuffling. The
## sum is snapped to HASH_SNAP_M: the hash swings fully within a float32
## ulp, and each world rounds its own local XZ differently.
func _at(x: float, z: float, salt: float = 0.0) -> float:
	var o := data.origin_m if data != null else Vector2.ZERO
	return _hash(snappedf(x + o.x, HASH_SNAP_M), snappedf(z + o.y, HASH_SNAP_M), salt)

static func build(root: Node3D, data: LocationData, ground: GroundTruth,
		smap: SettlementMap) -> void:
	var t0 := Time.get_ticks_msec()
	var stats := {"far_blocks": 0, "far_towers": 0}
	if (smap == null or smap.is_empty()) and data.far_towers.is_empty():
		BuildingBuilder.last_stats.merge(stats, true)
		return
	var b := FarCityBuilder.new()
	b._setup(data, ground, smap)
	b._towers()
	if smap != null and not smap.is_empty() and not b._native_fabric():
		# The fabric blocks carry the region's paint families (the kernel does the
		# same from the city dictionary); the towers stay as built.
		b.batch.chroma = b._paint().x
		b.batch.tone = b._paint().y
		b._fabric()
	elif smap != null and not smap.is_empty() and not b._far_dists.is_empty():
		# The kernel skipped the district cells; the script builds them.
		b.batch.chroma = b._paint().x
		b.batch.tone = b._paint().y
		b._fabric(true)
	var batch := b.batch
	stats = {"far_blocks": b.blocks, "far_towers": b.towers,
		"far_tris": batch.triangles}
	var n := batch.commit(root, "FarCity", func(key: String) -> Dictionary:
		return {"far_r0": BANDS[int(key.get_slice(",", 1))]})
	BuildingBuilder.last_stats.merge(stats, true)
	print("FAR-CITY built in %d ms (blocks=%d towers=%d tris=%d meshes=%d source=%s)" % [
		Time.get_ticks_msec() - t0, b.blocks, b.towers, stats["far_tris"], n,
		smap.source if smap != null else ""])

var data: LocationData
var ground: GroundTruth
var smap: SettlementMap
var batch := MassBatch.new()
var blocks := 0
var towers := 0
var _surf := {}
var _far_ok := false
var _sea := true
var _region := ""
var _dfs: Array = []
var _drs: Array = []
var _glass: Material
var _h_edge := -1.0
var _landmarks: Array[Vector2] = []
## A registry landmark's (x, z, clear radius), for the far towers: a fixed
## radius would punch holes in Midtown around its many icons.
var _tower_clear: Array[Vector3] = []
## The far skyline's shape is the same on every preset (far_city_test).
const FAR_MASSING_FIDELITY := 3
var _tower_cells := {}
var _height_ctx := {}
var _fidelity := 2
## The city's district circles past the detailed extent
## (CityStyles.far_districts), each with its rows' profiles and distant
## materials: {"at", "r2", "apt", "house", "com", "dfs", "drs"}.
var _far_dists: Array = []
## The facade / roof set the current fabric mass draws from (_fabric).
var _cell_dfs: Array = []
var _cell_drs: Array = []
var _detailed_ids := {}

func _setup(d: LocationData, g: GroundTruth, m: SettlementMap) -> void:
	data = d
	ground = g
	smap = m
	batch.meta = {"lod_layer": "FarCity"}
	batch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_far_ok = d.far_grid_size >= 2 \
		and d.far_heights.size() == d.far_grid_size * d.far_grid_size
	if _far_ok:
		_surf = FarTerrainBuilder._surface(d)
	_sea = not is_equal_approx(g.water_level_m, -3.0)
	_region = ArchitectureStyle.region_for(d.latitude, d.longitude, d.country)
	_height_ctx = BuildingHeights._height_context(d)
	var fidelity := MaterialLibrary.fidelity_for_preset(d.quality_preset)
	_fidelity = fidelity
	_dfs = FacadeMaterials.distant_facades(fidelity, _region)
	_drs = FacadeMaterials.distant_roofs(_region, fidelity)
	_cell_dfs = _dfs
	_cell_drs = _drs
	# The city's districts carry on past the extent: a Klara or Million
	# Programme patch on the far skyline keeps its own storeys, roofs and walls.
	for fd in CityStyles.far_districts(_region, d.latitude, d.longitude, SettlementMap.RADIUS_M):
		var era := str(fd[0])
		_far_dists.append({"at": fd[1], "r2": float(fd[2]) * float(fd[2]),
			"apt": ArchitectureStyle.profile(era, "apartments"),
			"house": ArchitectureStyle.profile(era, "house"),
			"com": ArchitectureStyle.profile(era, "commercial"),
			"dfs": FacadeMaterials.distant_facades(fidelity, era),
			"drs": FacadeMaterials.distant_roofs(era, fidelity)})
	_glass = FacadeTextures.curtain_distant(0 if fidelity <= 1 else 1,
		{"city": "stockholm"} if ShoreApron.stockholm(d) else {})
	if d.landmark_type != "none":
		_landmarks.append(TerrainBuilder.landmark_world_pos(d))
		_tower_clear.append(Vector3(_landmarks[0].x, _landmarks[0].y, LANDMARK_CLEAR_M))
	for c in d.landmark_candidates:
		_landmarks.append(Vector2(float(c.get("x", 0.0)), float(c.get("z", 0.0))))
		_tower_clear.append(Vector3(float(c.get("x", 0.0)), float(c.get("z", 0.0)),
			LandmarkSites.clear_m(LocationData.entry_for_type(str(c["type"]))) if c.has("type") else LANDMARK_CLEAR_M))
	# Real buildings' median height in the outer extent band: the far
	# fabric starts at what the street actually is, then eases to the
	# regional profile with distance.
	var hs: Array = []
	for bd in d.buildings:
		if not (bd is Dictionary):
			continue
		if absf(float(bd.get("x", INF))) <= g.extent_m and absf(float(bd.get("z", INF))) <= g.extent_m:
			# A merged way+relation copy answers to both ids.
			for id in OsmParser.ids_of(bd):
				_detailed_ids[id] = true
		var r := Vector2(float(bd.get("x", 0.0)), float(bd.get("z", 0.0))).length()
		if r >= 700.0 and str(bd.get("height_source", "")) in ["tag_height", "levels"] \
				and not ChimneyBuilder.accepts(bd) and not StupaBuilder.accepts(bd):  # a stack is not the street's height
			hs.append(float(bd.get("height", 0.0)))
	if hs.size() >= 8:
		hs.sort()
		_h_edge = float(hs[hs.size() / 2])

## Ground render-Y at metre XZ: GroundTruth inside the extent, the far
## ring blend surface outside (what actually renders there).
func _ground_y(x: float, z: float) -> float:
	if ground.is_inside(x, z) or not _far_ok:
		return ground.height_at_world(x, z)
	return FarTerrainBuilder._blend_height(data, ground, _surf, x, z)

func _key(x: float, z: float) -> String:
	var r := Vector2(x, z).length()
	var band := 0
	while band < BANDS.size() - 2 and r >= BANDS[band + 1]:
		band += 1
	var oct := posmod(floori((atan2(z, x) + PI) / (TAU / 8.0)), 8)
	return "%d,%d" % [oct, band]

func _on_tower_site(x: float, z: float) -> bool:
	for p in _tower_clear:
		if Vector2(p.x, p.y).distance_to(Vector2(x, z)) < p.z:
			return true
	return false

func _near_landmark(x: float, z: float) -> bool:
	for p in _landmarks:
		if p.distance_to(Vector2(x, z)) < LANDMARK_CLEAR_M:
			return true
	return false

## Lowest ground under the ring and its relief; INF base when the site
## is unbuildable (sea, water, steep).
func _site(ring: PackedVector2Array, span: float) -> float:
	var lo := INF
	var hi := -INF
	for p in ring:
		var h := _ground_y(p.x, p.y)
		lo = minf(lo, h)
		hi = maxf(hi, h)
	var c := RingGeometry.aabb(ring).get_center()
	if hi - lo > MAX_SLOPE * maxf(span, 10.0):
		return INF
	if ground.is_inside(c.x, c.y):
		if ground.water_at(c.x, c.y) > 0.0:
			return INF
	elif _sea and ground.asl_y(lo) < FarTerrainBuilder.SEA_LEVEL_M:
		return INF
	return lo - 2.0

func _towers() -> void:
	for t in data.far_towers:
		if not (t is Dictionary):
			continue
		var c := Vector2(float(t.get("x", 0.0)), float(t.get("z", 0.0)))
		if _detailed_ids.has(str(t.get("osm_id", ""))):
			continue
		if absf(c.x) < R_IN and absf(c.y) < R_IN or c.length() > SettlementMap.RADIUS_M:
			continue  # inside the extent (a square) the real building is already built
		var ring := BuildingBuilder._clean_ring(t.get("footprint", PackedVector2Array()))
		if ring.size() < 3 or _on_tower_site(c.x, c.y):
			continue
		var idx := Geometry2D.triangulate_polygon(ring)
		if idx.size() < 3:
			continue
		var base := _site(ring, 1e6)
		if base == INF:
			continue
		if ChimneyBuilder.accepts(t):
			# A stack, not a tower: no facade, penthouse or setbacks.
			ChimneyBuilder.append_far(batch, _key(c.x, c.y), t, base + 2.0)
			_tower_cells[smap.cell_of(c.x, c.y) if smap != null else Vector2i(-9, -9)] = true
			towers += 1
			continue
		if StupaBuilder.accepts(t):
			StupaBuilder.append_far(batch, _key(c.x, c.y), t, base + 2.0)
			_tower_cells[smap.cell_of(c.x, c.y) if smap != null else Vector2i(-9, -9)] = true
			towers += 1
			continue
		var kind := str(t.get("kind", "yes"))
		var mat: Material = _dfs[int(_at(c.x, c.y) * 4.0) % _dfs.size()] \
			if kind in ["apartments", "residential", "dormitory", "hotel"] else _glass
		var tower_effective: Dictionary = t.duplicate()
		var tid := str(t.get("osm_id", ""))
		if BuildingHeights.HEIGHT_FIX_M.has(tid):
			tower_effective["height"] = float(BuildingHeights.HEIGHT_FIX_M[tid])
		NycCrownMaterials.apply(t, t, tower_effective)
		mat = _tower_material(tower_effective, mat, c)
		BuildingBuilder._batch = batch
		BuildingBuilder._batch_key = _key(c.x, c.y)
		var parts: Array = t.get("parts", [])
		var stepped := _stepped(tower_effective, ring) if parts.is_empty() else []
		if not stepped.is_empty():
			for part in stepped:
				_tower_mass(part, part["footprint"], base + 2.0, mat)
			_penthouse(stepped[-1], stepped[-1]["footprint"], base + 2.0)
		elif parts.is_empty():
			_tower_mass(t, ring, base + 2.0, mat, idx)
			_penthouse(t, ring, base + 2.0)
		else:
			# If all parts are lifted, fill the missing lower mass using
			# the outline. Drawing the full-height outline would hide every
			# setback and crown mapped by the individual parts.
			var lowest := INF
			for part in parts:
				lowest = minf(lowest, _part_lift(part))
			if lowest > 0.5 and lowest < INF:
				var under := {"height": lowest, "levels": roundi(lowest / 3.5)}
				_tower_mass(under, ring, base + 2.0, mat, idx)
			for part in parts:
				var part_ring := BuildingBuilder._clean_ring(part.get("footprint", PackedVector2Array()))
				if part_ring.size() >= 3:
					var effective: Dictionary = tower_effective.duplicate()
					for key in part:
						if key in ["material", "colour", "roof_material", "roof_shape"] and str(part[key]) == "":
							continue
						effective[key] = part[key]
					NycCrownMaterials.apply(t, part, effective)
					_tower_mass(effective, part_ring, base + 2.0, _tower_material(effective, mat, c))
		BuildingBuilder._batch = null
		_tower_cells[smap.cell_of(c.x, c.y) if smap != null else Vector2i(-9, -9)] = true
		towers += 1

## A New York tower's generated setbacks, the same forms as the detailed
## extent, or [] for one mass.
func _stepped(t: Dictionary, ring: PackedVector2Array) -> Array:
	var b := t.duplicate()
	b["footprint"] = ring
	b["height_source"] = "tag_height"
	var shape := BuildingBuilder._effective_shape(str(b.get("roof_shape", "")), "flat", false)
	return TowerMassing.stack(b, BuildingHeights._look_for(b, _height_ctx),
		{"total_m": float(b.get("height", 0.0))}, {"fidelity": FAR_MASSING_FIDELITY}, shape)

## A New York far tower's plant box, so its top is not cut flat.
func _penthouse(mass: Dictionary, ring: PackedVector2Array, base: float) -> void:
	if BuildingBuilder._effective_shape(str(mass.get("roof_shape", "")), "flat", false) != "flat":
		return
	var total := float(mass.get("height", 0.0))
	TowerTop.penthouse(null, ring, base + total, total, _at(ring[0].x, ring[0].y),
		FacadeTextures.louvre(1, true), _drs[1 % _drs.size()])

## A residential tower can have a mapped glass curtain wall, including on
## individual parts. Honour that evidence instead of inferring brick from use.
func _tower_material(mass: Dictionary, fallback: Material, centre: Vector2) -> Material:
	var tag := str(mass.get("material", "")).strip_edges().to_lower()
	var set_name := str(MaterialLibrary.MATERIAL_TAGS.get(tag, ""))
	if set_name == "glass":
		return _glass
	# A resolved look gives mapped masonry its real bays and storeys; without
	# one it would stretch the Paris front over the whole tower.
	if set_name in ["brick", "stone", "limestone", "concrete", "render"] \
			or str(_height_ctx.get("city", "")) == "new_york":
		var look := BuildingHeights._look_for(mass, _height_ctx)
		return FacadeMaterials.facade_for_building(mass, _region,
			maxi(1, int(mass.get("levels", 0))), _fidelity,
			true, _at(centre.x, centre.y), look)
	# A tall glazed tower takes its region's glazing, not the one shared glass.
	if not _height_ctx.is_empty():
		var tower_look := BuildingHeights._look_for(mass, _height_ctx)
		if tower_look.has("curtain"):
			return FacadeTextures.curtain_distant(0 if _fidelity <= 1 else 1, tower_look)
	return fallback

## OSM min_height and min_level are relative to the building's ground.
static func _part_lift(part: Dictionary) -> float:
	return maxf(float(part.get("min_height_m", 0.0)), float(part.get("min_level", 0)) * 3.5)

func _tower_mass(mass: Dictionary, ring: PackedVector2Array, base: float, mat: Material,
		tri_idx: PackedInt32Array = PackedInt32Array()) -> void:
	var total := float(mass.get("height", 0.0))
	var lift := _part_lift(mass)
	if total <= lift + 0.1:
		return
	var shape := BuildingBuilder._effective_shape(str(mass.get("roof_shape", "")), "flat", false)
	var roof_h := 0.0 if shape == "flat" else minf(BuildingBuilder._roof_height_m(shape,
		BuildingHeights._ring_span_m(ring), float(mass.get("roof_height_m", 0.0))), total - lift)
	var wall_top := base + total - roof_h
	var levels := int(mass.get("levels", 0))
	var storeys := levels if levels > 0 else maxi(1, roundi((total - lift - roof_h) / 3.5))
	if wall_top > base + lift + 0.01:
		var repeats := float(storeys)
		if FacadeMaterials.facade_uv(mat).z > 0.0:
			repeats = BuildingWalls.storey_repeats((wall_top - base - lift) / WorldScale.metres_to_units(),
				storeys, float(mat.get_meta("facade_floor_m", 3.5)))
		var plan := {}
		if FacadeMaterials.facade_uv(mat).z > 0.0:
			var mech := BuildingWalls.mech_floors(int(repeats), _at(ring[0].x, ring[0].y), false)
			if not mech.is_empty():
				plan = {"mech": mech, "louvre": FacadeTextures.louvre(1, str(mat.get_meta("facade_set", "")) == "glass")}
		if plan.is_empty():
			BuildingBuilder._walls(null, ring, base + lift, wall_top, mat, repeats)
		else:
			BuildingWalls.upper_walls(null, ring, base + lift, wall_top, mat, null, int(repeats), plan, [], null, 1.0)
	var roof_mat: Material = _drs[1 % _drs.size()]
	if str(mass.get("roof_material", "")).strip_edges().to_lower() == "copper":
		roof_mat = FacadeMaterials.roof_for_building(mass, _region, shape,
			Color(0, 0, 0, 0), MaterialLibrary.fidelity_for_preset(data.quality_preset), true)
	var holes: Array = mass.get("holes", [])
	if roof_h <= 0.0 or not BuildingBuilder._roof_form(null, ring, wall_top, roof_h, shape,
			roof_mat, PackedByteArray(), false, holes):
		var idx := tri_idx if tri_idx.size() >= 3 else Geometry2D.triangulate_polygon(ring)
		if idx.size() >= 3:
			BuildingBuilder._roof_cap(null, ring, idx, wall_top, roof_mat)

## Cell (i, j) = (0, 0) of `m` counted on the continuous map's CELL_M
## grid (`origin`: LocationData.origin_m).
static func grid_cell0(m: SettlementMap, origin: Vector2) -> Vector2i:
	return Vector2i(roundi((origin.x - m.shift.x) / SettlementMap.CELL_M) - m.half,
		roundi((origin.y - m.shift.y) / SettlementMap.CELL_M) - m.half)

## Settlement cell index -> the far district (an entry of _far_dists) its
## centre stands in, the most local winning; filled once per build.
var _dist_cells := {}

func _district_cells() -> Dictionary:
	if not _dist_cells.is_empty() or _far_dists.is_empty():
		return _dist_cells
	var cell := SettlementMap.CELL_M
	for fd: Dictionary in _far_dists:
		var at: Vector2 = fd["at"]
		var r := sqrt(float(fd["r2"]))
		var lo := Vector2i(floori((at.x - r + smap.shift.x) / cell) + smap.half,
			floori((at.y - r + smap.shift.y) / cell) + smap.half)
		var hi := Vector2i(floori((at.x + r + smap.shift.x) / cell) + smap.half,
			floori((at.y + r + smap.shift.y) / cell) + smap.half)
		for j in range(maxi(lo.y, 0), mini(hi.y, smap.n - 1) + 1):
			for i in range(maxi(lo.x, 0), mini(hi.x, smap.n - 1) + 1):
				var k := smap.index(i, j)
				if not _dist_cells.has(k) and smap.centre(i, j).distance_squared_to(at) <= float(fd["r2"]):
					_dist_cells[k] = fd
	return _dist_cells

## `districts_only`: build just the cells inside a far district (the native
## kernel has built the rest).
func _fabric(districts_only: bool = false) -> void:
	var apt := ArchitectureStyle.profile(_region, "apartments")
	var house := ArchitectureStyle.profile(_region, "house")
	var ind := ArchitectureStyle.profile(_region, "industrial")
	var com := ArchitectureStyle.profile(_region, "commercial")
	var r2_out := SettlementMap.RADIUS_M * SettlementMap.RADIUS_M
	var cell0 := grid_cell0(smap, data.origin_m)
	var dist_cells := _district_cells()
	for j in smap.n:
		for i in smap.n:
			var k := smap.index(i, j)
			var s := smap.score[k]
			if s < MIN_SCORE or smap.blocked[k] != 0:
				continue
			var cc := smap.centre(i, j)
			var d2 := cc.length_squared()
			# The detailed extent is a square: inside it (past R_IN only in
			# its corners) real buildings stand, and a block there z-fought them.
			if absf(cc.x) < R_IN and absf(cc.y) < R_IN or d2 > r2_out \
					or _tower_cells.has(Vector2i(i, j)):
				continue
			var fd: Dictionary = dist_cells.get(k, {})
			if districts_only and fd.is_empty():
				continue
			var d := sqrt(d2)
			var cls := smap.cls[k]
			var prof: Dictionary = fd.get("apt", apt)
			var kind := "apartments"
			if cls == SettlementMap.Cls.INDUSTRIAL:
				prof = ind
				kind = "industrial"
			elif cls == SettlementMap.Cls.COMMERCIAL:
				prof = fd.get("com", com)
				kind = "commercial"
			elif s < 0.42:
				prof = fd.get("house", house)
				kind = "house"
			_cell_dfs = _dfs if fd.is_empty() or kind == "industrial" else fd["dfs"]
			_cell_drs = _drs if fd.is_empty() or kind == "industrial" else fd["drs"]
			# District grid orientation: shared by ~600 m patches of the
			# continuous map's cells (cell0: this grid's first, there).
			var yaw := _hash(floorf(float(i + cell0.x) / 6.0), floorf(float(j + cell0.y) / 6.0), 3.0) * PI * 0.5
			var thin := lerpf(1.0, THIN_FAR, smoothstep(SPLIT_M, SettlementMap.RADIUS_M, d))
			var keep := clampf((s - 0.12) / 0.45, 0.2, 1.0) * thin
			var lots := 2 if d < SPLIT_M else 1
			var lot := SettlementMap.CELL_M / float(lots)
			for lj in lots:
				for li in lots:
					var lc := cc + Vector2((float(li) + 0.5) * lot - SettlementMap.CELL_M * 0.5,
						(float(lj) + 0.5) * lot - SettlementMap.CELL_M * 0.5)
					var hv := _at(lc.x, lc.y)
					if hv > keep:
						continue
					if _near_landmark(lc.x, lc.y):
						continue
					if kind == "house":
						var n_houses := 1 if s < 0.38 else 2
						for hi in n_houses:
							var o := Vector2((_at(lc.x, lc.y, 5.0 + hi) - 0.5) * lot * HOUSE_SPREAD,
								(float(hi) - 0.5) * lot * 0.45)
							_mass(lc + o.rotated(yaw), Vector2(lerpf(9.0, 14.0, _at(lc.x, lc.y, 7.0 + hi)),
								lerpf(7.0, 10.0, hv)), yaw, prof, d, "house")
					else:
						var fill := 0.75 if kind == "industrial" else 1.0
						# The block turns with its district: only the square that
						# still fits the lot at that angle is its own. A full-size
						# turned block reached into the next lot, and two flat
						# roofs of one storey count z-fought where they crossed.
						var side := (lot - STREET_M) * fill / (absf(cos(yaw)) + absf(sin(yaw)))
						# Footprints differ in size and sit off-centre in
						# their lot; some apartment lots hold a pair.
						var size := Vector2(side * lerpf(0.55, 1.0, _at(lc.x, lc.y, 2.0)),
							side * lerpf(0.5, 1.0, _at(lc.x, lc.y, 4.0)))
						var slack := Vector2(side, side) - size
						var at := lc + Vector2((_at(lc.x, lc.y, 13.0) - 0.5) * slack.x,
							(_at(lc.x, lc.y, 17.0) - 0.5) * slack.y).rotated(yaw)
						if kind == "apartments" and size.x > PAIR_MIN_M \
								and _at(lc.x, lc.y, 19.0) < PAIR_SHARE:
							var w := (size.x - PAIR_GAP_M) * 0.5
							for pi in 2:
								var off := (float(pi) - 0.5) * (w + PAIR_GAP_M)
								_mass(at + Vector2(off, 0.0).rotated(yaw),
									Vector2(w, size.y), yaw, prof, d, kind)
						else:
							_mass(at, size, yaw, prof, d, kind)

## _fabric in native code (CityKernels, tools/build_native.sh): the same
## masses into the same batches. False without the library.
func _native_fabric() -> bool:
	if not _native:
		return false
	var mats: Array = _dfs + _drs
	var fuv := PackedVector3Array()
	for m in _dfs:
		fuv.append(FacadeMaterials.facade_uv(m))
	var tint := PackedByteArray()
	for m in mats:
		tint.append(1 if WallVariety.is_wall(m) else 2 if RoofVariety.is_roof(m) else 0)
	# MassBatch groups by material identity; the sets repeat materials.
	var canon := PackedInt32Array()
	for m in mats:
		canon.append(mats.find(m))
	var towers := PackedInt32Array()
	for cell: Vector2i in _tower_cells:
		if cell.x >= 0 and cell.y >= 0 and cell.x < smap.n and cell.y < smap.n:
			towers.append(smap.index(cell.x, cell.y))
	var city := {
		"far_ok": _far_ok, "sea": _sea, "h_edge": _h_edge,
		"n": smap.n, "half": smap.half, "score": smap.score, "cls": smap.cls,
		"shift": smap.shift, "origin": data.origin_m, "cell0": grid_cell0(smap, data.origin_m),
		"blocked": _native_blocked(), "tower_cells": towers,
		"apt": ArchitectureStyle.profile(_region, "apartments"),
		"house": ArchitectureStyle.profile(_region, "house"),
		"ind": ArchitectureStyle.profile(_region, "industrial"),
		"com": ArchitectureStyle.profile(_region, "commercial"),
		"landmarks": PackedVector2Array(_landmarks),
		"n_dfs": _dfs.size(), "n_drs": _drs.size(), "facade_uv": fuv, "tint": tint,
		"canon": canon, "chroma": _paint().x, "tone": _paint().y,
	}
	var out: Dictionary = ClassDB.class_call_static("CityKernels", "fabric", city,
		FarSampler.native_params(data, ground, _surf), data.dem_rings)
	for g: Array in out["groups"]:
		batch.add_group(g[0], mats[g[1]], g[2], g[3], g[4], g[5], g[6])
	blocks += int(out["blocks"])
	return true

## The settlement map's blocked cells, plus every far-district cell: those
## take their district's rows, which the kernel's one profile per kind
## cannot, so _fabric(true) builds them instead.
func _native_blocked() -> PackedByteArray:
	if _far_dists.is_empty():
		return smap.blocked
	var out := smap.blocked.duplicate()
	for k: int in _district_cells():
		out[k] = 1
	return out

## The far blocks' paint weight and the place's tone (x, y): the region's
## apartment fabric takes paint families as a near building of that wall set
## does (ArchitectureStyle.CHROMA, or the row's own "vt"), leaned by the same
## per-place tone. Impostors and the far city must agree, so a skyline does not
## change character where one hands over to the other.
func _paint() -> Vector2:
	var p := ArchitectureStyle.profile(_region, "apartments")
	var set_name := str(_dfs[0].get_meta("facade_set", "")) if not _dfs.is_empty() else ""
	return Vector2(float(p.get("vt", ArchitectureStyle.chroma_of(set_name))),
		ArchitectureStyle.tone_for(data.latitude, data.longitude))

## A patch's character, so the fabric is not one even texture: -1 older (the
## lower storeys of the range, pitched where the region pitches), 1 newer
## (the upper storeys, flat where it builds flat), 0 mixed. Older patches
## lean toward the centre. Patches lie on the continuous map (`origin`).
static func _district(c: Vector2, origin: Vector2 = Vector2.ZERO) -> int:
	var px := floorf((c.x + origin.x) / DISTRICT_M)
	var pz := floorf((c.y + origin.y) / DISTRICT_M)
	var cx := (px + 0.5) * DISTRICT_M - origin.x
	var cz := (pz + 0.5) * DISTRICT_M - origin.y
	var old_share := lerpf(0.5, 0.15, smoothstep(R_IN, SettlementMap.RADIUS_M, sqrt(cx * cx + cz * cz)))
	var pick := _hash(px, pz, 23.0)
	if pick < old_share:
		return -1
	return 1 if pick > 0.65 else 0

## One block mass: walls tiled per bay/storey + a regional roof form.
func _mass(c: Vector2, size: Vector2, yaw: float, prof: Dictionary, d: float,
		kind: String) -> void:
	var ring := BuildingBuilder._rect_ring(c, size, yaw)
	var base := _site(ring, minf(size.x, size.y))
	if base == INF:
		return
	var seed_v := _at(c.x, c.y, 11.0)
	var st: Array = prof["st"]
	var lo := int(st[0])
	var hi := int(st[1])
	if kind == "apartments" and smap.score_at(c.x, c.y) > 0.65:
		lo += 1
		hi = int(ceil(float(hi) * 1.3))
	var district := _district(c, data.origin_m) if kind in ["apartments", "commercial"] else 0
	if district != 0:
		var mid := int(float(lo + hi) * 0.5)
		if district < 0:
			hi = mid
		else:
			lo = mid
	var storeys := lo + int(seed_v * float(hi - lo + 1))
	var fh := float(prof["fh"])
	var wall := float(storeys) * fh
	if _h_edge > 0.0 and kind == "apartments":
		var near_h := _h_edge * (0.65 + 0.7 * seed_v)
		wall = lerpf(near_h, wall, smoothstep(R_IN, 4000.0, d))
		storeys = maxi(1, roundi(wall / fh))
	var shape := ArchitectureStyle._pick_weighted(prof["r"] as Array, seed_v, 3)
	if (district < 0 and shape == "flat") or (district > 0 and shape != "flat"):
		shape = ArchitectureStyle._pick_weighted(prof["r"] as Array, seed_v, 29)
	var span := minf(size.x, size.y)
	# Each roof a little steeper or flatter than its neighbour's (+-10%).
	var pitch := float(prof.get("pitch", 1.0)) * (0.9 + 0.2 * _at(c.x, c.y, 41.0))
	var rh := BuildingBuilder._roof_height_m(shape, span, 0.0, pitch)
	if shape != "flat":
		wall = maxf(wall - rh * 0.5, fh)
	var top := base + 2.0 + wall
	# Past SPLIT_M tints are indistinguishable through the haze: two
	# facades + one roof per band keep the draw calls down.
	var far := d >= SPLIT_M
	var facade: Material = _cell_dfs[int(seed_v * 97.0) % (mini(2, _cell_dfs.size()) if far else _cell_dfs.size())]
	var roof: Material = _cell_drs[0 if far else int(seed_v * 53.0) % _cell_drs.size()]
	BuildingBuilder._batch = batch
	BuildingBuilder._batch_key = _key(c.x, c.y)
	BuildingBuilder._walls(null, ring, base, top, facade, float(storeys))
	if shape == "flat" or rh < 0.3:
		BuildingBuilder._roof_cap(null, ring, PackedInt32Array([0, 1, 2, 0, 2, 3]), top, roof)
	else:
		_roof(ring, top, rh, shape, roof, size, yaw)
	BuildingBuilder._batch = null
	blocks += 1

## Low-poly pitched roof over a rect ring (corners 0..3 as _rect_ring
## emits them): gabled = ridge along the long axis; hipped/mansard =
## truncated hip; pyramidal/dome = apex.
func _roof(ring: PackedVector2Array, top: float, rh: float, shape: String,
		mat: Material, size: Vector2, yaw: float) -> void:
	var c := (ring[0] + ring[2]) * 0.5
	var ax := Vector2(1, 0).rotated(yaw)
	var az := Vector2(0, 1).rotated(yaw)
	var inset := 0.5
	var along_x := size.x >= size.y
	match shape:
		"gabled":
			inset = 0.0
		"hipped", "mansard":
			inset = 0.28
	# Ridge end points (a line for gabled/hipped, a point for apex forms).
	var half_ridge := 0.0
	if shape in ["gabled", "hipped", "mansard"]:
		half_ridge = (maxf(size.x, size.y) * 0.5) * (1.0 - inset * 2.0) \
			if shape != "gabled" else maxf(size.x, size.y) * 0.5
		half_ridge = maxf(half_ridge, 0.0)
	var dir := ax if along_x else az
	var r0 := c - dir * half_ridge
	var r1 := c + dir * half_ridge
	var apex_y := top + rh
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	# Each eave edge i→i+1 meets the ridge point(s) nearest to it.
	for e in 4:
		var a := ring[e]
		var b := ring[(e + 1) % 4]
		var mid := (a + b) * 0.5
		var pa := r0 if mid.distance_squared_to(r0) <= mid.distance_squared_to(r1) else r1
		var pb := r1 if pa == r0 else r0
		var edge_dir := (b - a).normalized()
		var long_edge := absf(edge_dir.dot(dir)) > 0.7
		var pts: Array[Vector3] = [Vector3(a.x, top, a.y), Vector3(b.x, top, b.y)]
		if long_edge and half_ridge > 0.01:
			# Trapezoid / rectangle slope: ridge ends ordered along the edge.
			var q0 := r0 if (r0 - a).dot(edge_dir) <= (r1 - a).dot(edge_dir) else r1
			var q1 := r1 if q0 == r0 else r0
			pts.append(Vector3(q1.x, apex_y, q1.y))
			pts.append(Vector3(q0.x, apex_y, q0.y))
		else:
			var p := pa if half_ridge > 0.01 else c
			pts.append(Vector3(p.x, apex_y, p.y))
		# Outward = away from the roof centre (slopes and gable ends).
		var nrm := (pts[1] - pts[0]).cross(pts[2] - pts[0]).normalized()
		var flip := nrm.dot(Vector3(mid.x - c.x, 0.01, mid.y - c.y)) < 0.0
		if flip:
			nrm = -nrm
		var k := verts.size()
		for p3 in pts:
			verts.append(p3)
			normals.append(nrm)
			uvs.append(Vector2(p3.x, p3.z) * 0.05)
		var tris := [0, 1, 2] if pts.size() == 3 else [0, 1, 2, 0, 2, 3]
		for t in range(0, tris.size(), 3):
			if flip:
				indices.append_array([k + tris[t], k + tris[t + 1], k + tris[t + 2]])
			else:
				indices.append_array([k + tris[t], k + tris[t + 2], k + tris[t + 1]])
	batch.add(BuildingBuilder._batch_key, mat, verts, normals, uvs, indices)
