class_name WaterSurface
extends RefCounted

## Water look v2 (T3.8): the water ShaderMaterial plus the surface
## meshes WaterBuilder places. Split out of WaterBuilder so the look
## (shader, colour, micro-normals) and the surface tessellation evolve
## without growing the builder.
##
## Look (PRD §4.3; GLSL and its wave/foam/flow model in WaterShader):
## a dark green-grey/teal body (#2C5566-class) that shallows toward the
## shore, Fresnel-weighted sky reflection and sun glint from the
## engine's own sky radiance + directional light. SPECULAR is held low
## (F0 ≈ 0.018) so the surface reads dark when looking down and only
## brightens at grazing angles. No screen-space refraction or depth
## reads: water stays opaque on every tier.
##
## Per-vertex COLOR.r carries "openness" (0 at the shoreline → 1 at
## OPEN_RAMP_M from it), COLOR.g the sea flag, COLOR.b the shore
## distance over SHORE_M and UV2 the river flow (WaterShader); meshes
## without COLOR (the datum plane) read as open water.

## Shore → open-water colour ramp (metres from the nearest shoreline).
const OPEN_RAMP_M := 30.0

## Shore distance (m) that COLOR.b spans (0 at the rim → 1): the foam
## band and surf read it (WaterShader).
const SHORE_M := 40.0
## Most interior samples one water polygon part gets (see add_polygon).
const MAX_INTERIOR_POINTS := 4000
## How much wider the sea's shallow-to-deep ramp is than OPEN_RAMP_M.
const SEA_RAMP_SCALE := 5.0
## Downstream drift of a river's surface pattern (m/s): rivers, streams.
const RIVER_FLOW := 0.9
const STREAM_FLOW := 0.6

## A climate-based visual approximation, not a measurement of water colour.
## Cold-quarter air temperature distinguishes temperate coasts from tropical
## ones; latitude supplies a smooth fallback when climate data is missing.
static func temperate_sea(data: LocationData) -> float:
	if data != null and miami_water(data.latitude, data.longitude):
		return 0.0
	if ClimateModel.has(data):
		return 1.0 - smoothstep(10.0, 18.0, float(data.climate["t_cold_c"]))
	return smoothstep(20.0, 35.0, absf(data.latitude))

## True over Miami, Biscayne Bay and the Atlantic off Miami Beach (`MI-7.3`).
static func miami_water(lat: float, lon: float) -> bool:
	return lat >= 25.45 and lat <= 26.05 and lon >= -80.45 and lon <= -80.05

## True inside the Bangkok / lower Chao Phraya alluvial plain (`BK-7.2`).
static func chao_phraya(lat: float, lon: float) -> bool:
	return lat >= 13.45 and lat <= 13.98 and lon >= 100.35 and lon <= 100.72

## True across the Venetian Lagoon, Grand Canal & Bacino di San Marco (`VN-9.1`).
static func venice_lagoon(lat: float, lon: float) -> bool:
	return lat >= 45.36 and lat <= 45.50 and lon >= 12.24 and lon <= 12.44

## True along the Paris Seine corridor (`PA-8.1`).
static func seine(lat: float, lon: float) -> bool:
	return lat >= 48.78 and lat <= 48.94 and lon >= 2.18 and lon <= 2.46

## True over Singapore, Marina Reservoir, Singapore River & Singapore Strait (`SG-6.2`).
static func singapore_water(lat: float, lon: float) -> bool:
	return lat >= 1.15 and lat <= 1.48 and lon >= 103.60 and lon <= 104.10

## Inland river and canal colours (`WaterShader` `deep_color` / `shallow_color`
## and surface chop/roughness). Silty olive-brown for Bangkok's Chao Phraya & khlongs;
## calm emerald-slate Marina Reservoir & Singapore River; muted olive-jade for Paris Seine.
static func inland_palette(data: LocationData) -> Dictionary:
	if data != null and singapore_water(data.latitude, data.longitude):
		return {
			"deep": Color(0.068, 0.132, 0.128, 1.0),
			"shallow": Color(0.118, 0.194, 0.168, 1.0),
			"near_rough": 0.11,
			"spec": 0.24,
			"wave_amp": 0.56,
		}
	if data != null and chao_phraya(data.latitude, data.longitude):
		return {
			"deep": Color(0.158, 0.166, 0.098, 1.0),
			"shallow": Color(0.236, 0.226, 0.138, 1.0),
			"khlong": Color(0.118, 0.134, 0.082, 1.0),
			"near_rough": 0.16,
			"spec": 0.22,
			"wave_amp": 0.72,
		}
	if data != null and seine(data.latitude, data.longitude):
		return {
			"deep": Color(0.088, 0.128, 0.098, 1.0),
			"shallow": Color(0.145, 0.192, 0.144, 1.0),
			"near_rough": 0.13,
			"spec": 0.24,
			"wave_amp": 0.58,
		}
	if data != null and miami_water(data.latitude, data.longitude):
		return {
			"deep": Color(0.088, 0.148, 0.112, 1.0),
			"shallow": Color(0.148, 0.214, 0.158, 1.0),
			"near_rough": 0.14,
			"spec": 0.20,
			"wave_amp": 0.68,
		}
	if data != null and venice_lagoon(data.latitude, data.longitude):
		return {
			"deep": Color(0.068, 0.142, 0.128, 1.0),
			"shallow": Color(0.118, 0.205, 0.172, 1.0),
			"near_rough": 0.10,
			"spec": 0.26,
			"wave_amp": 0.48,
		}
	if data != null and amsterdam_canals(data.latitude, data.longitude):
		# Deep reflective dark olive/bottle-green Dutch canals & brackish IJ.
		return {
			"deep": Color(0.036, 0.062, 0.044, 1.0),
			"shallow": Color(0.058, 0.088, 0.056, 1.0),
			"near_rough": 0.08,
			"spec": 0.30,
			"wave_amp": 0.32,
		}
	return {}

static func amsterdam_canals(lat: float, lon: float) -> bool:
	return lat >= 52.30 and lat <= 52.43 and lon >= 4.78 and lon <= 5.02

## Sea absorption in linear RGB. Small geographic boxes select sheltered
## estuaries; climate supplies the existing temperate/tropical fallback.
static func sea_palette(data: LocationData) -> Dictionary:
	var lat := data.latitude
	var lon := data.longitude
	var silty_delta := chao_phraya(lat, lon)
	var thames := lat >= 51.43 and lat <= 51.57 and lon >= -0.25 and lon <= 0.12
	var harbour := (lat >= 40.45 and lat <= 40.92 and lon >= -74.27 and lon <= -73.68) \
		or thames or silty_delta
	var salt := baltic(lat, lon)
	var warm_shallow := Vector3(0.020, 0.185, 0.190)
	var cold_shallow := Vector3(0.035, 0.075, 0.070)
	var warm_deep := Vector3(0.004, 0.034, 0.088)
	var cold_deep := Vector3(0.018, 0.040, 0.042)
	var factor := temperate_sea(data)
	var shallow := warm_shallow.lerp(cold_shallow, factor)
	var deep := warm_deep.lerp(cold_deep, factor)
	if silty_delta:
		shallow = Vector3(0.095, 0.086, 0.040)
		deep = Vector3(0.052, 0.055, 0.026)
	elif thames:
		# Tidal Thames: silty olive-brown-grey estuary water.
		shallow = Vector3(0.068, 0.066, 0.042)
		deep = Vector3(0.036, 0.040, 0.026)
	elif singapore_water(lat, lon):
		# Singapore Strait & Marina Bay: calm tropical green-slate water.
		shallow = Vector3(0.028, 0.138, 0.126)
		deep = Vector3(0.012, 0.064, 0.072)
	elif miami_water(lat, lon):
		if lon >= -80.142:
			shallow = Vector3(0.015, 0.228, 0.238)
			deep = Vector3(0.003, 0.032, 0.096)
		elif lat >= 25.758 and lat <= 25.783 and lon >= -80.184:
			shallow = Vector3(0.016, 0.152, 0.172)
			deep = Vector3(0.006, 0.048, 0.084)
		else:
			shallow = Vector3(0.024, 0.212, 0.182)
			deep = Vector3(0.008, 0.070, 0.086)
	elif salt:
		shallow = Vector3(0.035, 0.095, 0.065)
		deep = Vector3(0.012, 0.044, 0.038)
	elif venice_lagoon(lat, lon):
		# Venetian Lagoon & Bacino di San Marco: jade-teal lagoon shallows into Adriatic blue-green.
		shallow = Vector3(0.028, 0.128, 0.124)
		deep = Vector3(0.012, 0.068, 0.082)
	elif harbour:
		shallow = Vector3(0.045, 0.065, 0.050)
		deep = Vector3(0.020, 0.038, 0.030)
	# Gloss the sea ends on far out (WaterShader far_rough), shared with
	# the far rings so the two meet without a seam.
	var far_rough := 0.23 if harbour else 0.09
	return {"shallow": shallow, "deep": deep, "harbour": harbour, "brackish": salt, "far_rough": far_rough}

## A hard quay reaches deep water quickly; beaches retain the long shelf.
static func sea_ramp_m(hard_distance: float, shore_distance: float, grid_step: float) -> float:
	return OPEN_RAMP_M if hard_distance <= shore_distance + grid_step * 1.5 else OPEN_RAMP_M * SEA_RAMP_SCALE

static var _mats: Dictionary = {}

## Shared water material per tier (WaterShader; swell on High/Ultra);
## units_per_metre tracks WorldScale (the legacy 880 m equivalence flag
## may flip between builds/tests).
static func material(preset: int = RenderSettings.Preset.HIGH) -> ShaderMaterial:
	preset = RenderSettings.clamp_preset(preset)
	if not _mats.has(preset):
		_mats[preset] = fresh_material(preset)
	var mat: ShaderMaterial = _mats[preset]
	mat.set_shader_parameter("units_per_metre", WorldScale.metres_to_units())
	mat.set_shader_parameter("wind", WaterShader.WIND)
	return mat

## A new, unshared water material with the factory parameters set (and
## recorded for MaterialLibrary.clone_shader_material). The cached
## material() above is shared, so per-place variants (WaterBuilder's
## sea palette) build from this instead of duplicate() — a lane-side
## duplicate() sync-reads unset shader defaults from the RenderingServer.
static func fresh_material(preset: int = RenderSettings.Preset.HIGH) -> ShaderMaterial:
	preset = RenderSettings.clamp_preset(preset)
	var sh := Shader.new()
	sh.code = WaterShader.CODE.replace("// @SNOW", ClimateModel.SNOW_GLSL) \
		.replace("// @CLOUD_SHADOW", TerrainGlsl.CLOUD_SHADOW_GLSL)
	var m := ShaderMaterial.new()
	m.shader = sh
	var mobile := not RenderQuality.is_forward_plus()
	var params := {
		"water_quality": mini(preset, 1) if mobile else preset,
		"shore_m": SHORE_M,
		"units_per_metre": WorldScale.metres_to_units(),
		"wind": WaterShader.WIND,
		"use_water_lut": 1.0 if mobile else 0.0,
	}
	if mobile:
		params["water_lut"] = MobileLuts.water_lut()
	for k in params:
		m.set_shader_parameter(k, params[k])
	m.set_meta(MaterialLibrary.SHADER_PARAMS_META, params)
	return m

static func _commit(root: Node3D, verts: PackedVector3Array,
		colors: PackedColorArray, indices: PackedInt32Array,
		mat: Material, flow: PackedVector2Array = PackedVector2Array()) -> void:
	if indices.is_empty():
		return
	var normals := PackedVector3Array()
	normals.resize(verts.size())
	normals.fill(Vector3.UP)
	var uvs := PackedVector2Array()
	uvs.resize(verts.size())
	for i in verts.size():
		uvs[i] = Vector2(verts[i].x, verts[i].z) * 0.02
	var mesh := ArrayMesh.new()
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	if flow.size() == verts.size():
		arrays[Mesh.ARRAY_TEX_UV2] = flow
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	TerrainBuilder._add(root, mesh, mat)

## One clipped water-polygon part as a flat surface at `level`: rim
## samples (exact shoreline + island rims) plus interior posts, Delaunay
## triangulated and kept where the triangle centroid is water. Interior
## vertices carry openness for the shore → open-water colour ramp; this
## also replaces the v1 half-post block grid for holed polygons, so
## islands keep their real outline.
static func add_polygon(root: Node3D, part: PackedVector2Array,
		holes: Array, level: float, step: float, mat: Material, abort: BuildAbort = null, tidal: bool = false) -> void:
	if part.size() < 3:
		return
	var rim_sp := maxf(step * 0.5, 0.5)
	var grid := maxf(step, 1.0)
	var ramp := OPEN_RAMP_M * (SEA_RAMP_SCALE if tidal else 1.0) * WorldScale.metres_to_units()
	var bb := _bbox(part)
	# A sea or bay clipped to the extent spans km: at the post step that is
	# ~20k interior points, and Delaunay triangulation of that many never
	# returned on Nice's bay. Spread at most MAX_INTERIOR_POINTS over the
	# part's own area, not its bounding box: a river crossing the extent
	# diagonally fills a sliver of its box and lost its interior samples.
	# The shoreline ramp still comes from the resampled rim.
	grid = maxf(grid, sqrt(absf(RingGeometry.signed_area(part)) / float(MAX_INTERIOR_POINTS)))
	var rims := PackedVector2Array(_resample_ring(part, rim_sp))
	for h in holes:
		if not (h is PackedVector2Array):
			continue
		for p in _resample_ring(h as PackedVector2Array, rim_sp):
			if p.x >= bb[0] - grid and p.x <= bb[2] + grid \
					and p.y >= bb[1] - grid and p.y <= bb[3] + grid:
				rims.append(p)
	var buckets := _bucket(rims, grid)
	var pts := PackedVector2Array(rims)
	var openness := PackedFloat32Array()
	openness.resize(rims.size())
	openness.fill(0.0)
	var shore := PackedFloat32Array(openness)
	var shore_u := SHORE_M * WorldScale.metres_to_units()
	var reach := int(ceil(maxf(ramp, shore_u) / grid))
	# One banded index for "in the water, not on an island": a lagoon
	# part with a thousand island holes took over a minute per-sample.
	var wet := PolygonIndex.new(part, holes)
	var rim_count := pts.size()
	var z: float = bb[1] + grid * 0.5
	while z < bb[3]:
		if abort != null and abort.requested:
			return
		var x: float = bb[0] + grid * 0.5
		while x < bb[2]:
			var c := Vector2(x, z)
			if wet.contains(c):
				var d := _nearest(buckets, c, grid, reach)
				if d > grid * 0.45:
					pts.append(c)
					openness.append(clampf(d / maxf(ramp, 0.001), 0.0, 1.0))
					shore.append(clampf(d / shore_u, 0.0, 1.0))
			x += grid
		z += grid
	# Godot's Delaunay degenerates on exact collinear runs (a polygon
	# clipped to the extent) and on a regular lattice: 2.4k points took
	# 380 s and returned 248k triangles. A deterministic nudge, 2 cm on
	# the shoreline and a fifth of a cell inside, restores it (40 ms).
	var jittered := PackedVector2Array()
	for k in pts.size():
		jittered.append(_nudge(pts[k], 0.02 if k < rim_count else grid * 0.2))
	pts = jittered
	var tri := Geometry2D.triangulate_delaunay(pts)
	if tri.is_empty():
		# Degenerate input (duplicate/collinear rim): exact rim only.
		pts = part
		openness.resize(part.size())
		openness.fill(0.0)
		shore = PackedFloat32Array(openness)
		tri = Geometry2D.triangulate_polygon(part)
	var verts := PackedVector3Array()
	var colors := PackedColorArray()
	for i in pts.size():
		verts.append(Vector3(pts[i].x, level, pts[i].y))
		colors.append(Color(openness[i], 1.0 if tidal else 0.0, shore[i]))
	var indices := PackedInt32Array()
	for t in range(0, tri.size(), 3):
		var cen := (pts[tri[t]] + pts[tri[t + 1]] + pts[tri[t + 2]]) / 3.0
		if wet.contains(cen):
			indices.append_array([tri[t], tri[t + 1], tri[t + 2]])
	_commit(root, verts, colors, indices, mat)

## Miter-joint channel ribbon with a centre row (openness 0 at both
## banks, rising toward the centre for wide rivers). Draped ribbons
## hug the ground + 0.06; others sit flat at `level`.
static func add_ribbon(root: Node3D, line: PackedVector2Array,
		half: float, ground: GroundTruth, level: float, draped: bool,
		mat: Material, lift: float = 0.05, abort: BuildAbort = null) -> void:
	var ramp := OPEN_RAMP_M * WorldScale.metres_to_units()
	var mid_open := clampf(half / maxf(ramp, 0.001), 0.0, 1.0)
	var mid_shore := clampf(half / (SHORE_M * WorldScale.metres_to_units()), 0.0, 1.0)
	# OSM draws waterways downstream: the surface drifts along the line.
	var speed := (STREAM_FLOW if draped else RIVER_FLOW) * WorldScale.metres_to_units()
	var verts := PackedVector3Array()
	var colors := PackedColorArray()
	var flow := PackedVector2Array()
	var indices := PackedInt32Array()
	for i in line.size():
		if abort != null and abort.requested:
			return
		var prev := line[maxi(i - 1, 0)]
		var next := line[mini(i + 1, line.size() - 1)]
		var dir := next - prev
		if dir.length() < 0.001:
			dir = Vector2(1, 0)
		dir = dir.normalized()
		var n := Vector2(-dir.y, dir.x)
		var row := [line[i] + n * half, line[i], line[i] - n * half]
		# Sloping channels follow GroundTruth's bank-levelled carve
		# surface down the valley; `level` (the run's bank level) only
		# where the centreline has no carved post near it.
		var row_level := level
		var local := ground.water_level_at(line[i].x, line[i].y)
		if local > ground.water_level_m + 0.001:
			row_level = local + lift
		for j in 3:
			var p: Vector2 = row[j]
			var y := ground.height_at_world(p.x, p.y) + 0.06 if draped \
				else row_level
			verts.append(Vector3(p.x, y, p.y))
			colors.append(Color(mid_open if j == 1 else 0.0, 0.0, mid_shore if j == 1 else 0.0))
			flow.append(dir * speed)
		if i > 0:
			var k := i * 3
			var q := k - 3
			indices.append_array([q, q + 1, k, q + 1, k + 1, k,
				q + 1, q + 2, k + 1, q + 2, k + 2, k + 1])
	_commit(root, verts, colors, indices, mat, flow)

## Open sea over the detailed extent as a grid at `level` (replacing the
## flat plane): quads kept wherever a corner is water, each vertex with
## its distance to the nearest land (chamfer distance transform over
## the DEM's dry posts) for the shallow tint, surf and foam, and the sea
## flag for swell. `cells` quads per side.
static func add_sea_grid(root: Node3D, ground: GroundTruth, level: float,
		mat: Material, cells: int = 192, abort: BuildAbort = null) -> void:
	var n := cells + 1
	var e := WorldScale.detailed_extent_units()
	var stp := e / float(cells)
	var dist := PackedFloat32Array()
	dist.resize(n * n)
	for j in n:
		if abort != null and abort.requested:
			return
		for i in n:
			var x := -e * 0.5 + float(i) * stp
			var z := -e * 0.5 + float(j) * stp
			dist[j * n + i] = 0.0 if ground.height_at_world(x, z) > level + 0.25 else 1e9
	_chamfer(dist, n, stp, abort)
	if abort != null and abort.requested:
		return
	# The sea shelf shades over ~150 m, not a river's 30 m.
	var ramp := OPEN_RAMP_M * SEA_RAMP_SCALE * WorldScale.metres_to_units()
	var shore_u := SHORE_M * WorldScale.metres_to_units()
	var verts := PackedVector3Array()
	var colors := PackedColorArray()
	for j in n:
		for i in n:
			var d := dist[j * n + i]
			verts.append(Vector3(-e * 0.5 + float(i) * stp, level, -e * 0.5 + float(j) * stp))
			colors.append(Color(clampf(d / ramp, 0.0, 1.0), 1.0, clampf(d / shore_u, 0.0, 1.0)))
	var indices := PackedInt32Array()
	for j in cells:
		for i in cells:
			var a := j * n + i
			if dist[a] <= 0.0 and dist[a + 1] <= 0.0 and dist[a + n] <= 0.0 \
					and dist[a + n + 1] <= 0.0:
				continue
			indices.append_array([a, a + 1, a + n, a + 1, a + n + 1, a + n])
	_commit(root, verts, colors, indices, mat)

## Two-pass chamfer distance (units) to the zero cells, in place.
static func _chamfer(d: PackedFloat32Array, n: int, stp: float, abort: BuildAbort = null) -> void:
	var a := stp
	var b := stp * 1.4142
	for j in n:
		if abort != null and abort.requested:
			return
		for i in n:
			var k := j * n + i
			var v := d[k]
			if i > 0:
				v = minf(v, d[k - 1] + a)
			if j > 0:
				v = minf(v, d[k - n] + a)
				if i > 0:
					v = minf(v, d[k - n - 1] + b)
				if i < n - 1:
					v = minf(v, d[k - n + 1] + b)
			d[k] = v
	for j in range(n - 1, -1, -1):
		if abort != null and abort.requested:
			return
		for i in range(n - 1, -1, -1):
			var k := j * n + i
			var v := d[k]
			if i < n - 1:
				v = minf(v, d[k + 1] + a)
			if j < n - 1:
				v = minf(v, d[k + n] + a)
				if i < n - 1:
					v = minf(v, d[k + n + 1] + b)
				if i > 0:
					v = minf(v, d[k + n - 1] + b)
			d[k] = v

## Closed ring resampled ≤ sp apart (vertices kept exactly).
static func _resample_ring(ring: PackedVector2Array, sp: float) -> Array:
	var out: Array = []
	var seen := {}
	for i in ring.size():
		var a := ring[i]
		var b := ring[(i + 1) % ring.size()]
		var n := maxi(1, int(ceil(a.distance_to(b) / sp)))
		for s in n:
			var p := a.lerp(b, float(s) / float(n))
			# Delaunay rejects coincident points (closed rings repeat
			# their first vertex; OSM rings can double back).
			var key := Vector2i(roundi(p.x * 100.0), roundi(p.y * 100.0))
			if not seen.has(key):
				seen[key] = true
				out.append(p)
	return out

## `p` moved by a stable pseudo-random offset of at most `amp` per axis.
static func _nudge(p: Vector2, amp: float) -> Vector2:
	var h1 := fposmod(sin(p.x * 12.9898 + p.y * 78.233) * 43758.5453, 1.0)
	var h2 := fposmod(sin(p.x * 39.346 + p.y * 11.135) * 24634.6345, 1.0)
	return p + Vector2(h1 - 0.5, h2 - 0.5) * 2.0 * amp

static func _bucket(pts: PackedVector2Array, cell: float) -> Dictionary:
	var out := {}
	for p in pts:
		var key := Vector2i(floori(p.x / cell), floori(p.y / cell))
		if not out.has(key):
			out[key] = PackedVector2Array()
		var arr: PackedVector2Array = out[key]
		arr.append(p)
		out[key] = arr
	return out

## Distance to the nearest rim sample within `reach` buckets (INF-free:
## past the reach the point is open water, returned as reach cells).
static func _nearest(buckets: Dictionary, c: Vector2, cell: float,
		reach: int) -> float:
	var key := Vector2i(floori(c.x / cell), floori(c.y / cell))
	var best := float(reach + 1) * cell
	for dz in range(-reach, reach + 1):
		for dx in range(-reach, reach + 1):
			var k := key + Vector2i(dx, dz)
			if not buckets.has(k):
				continue
			for p in buckets[k] as PackedVector2Array:
				best = minf(best, p.distance_to(c))
	return best

## [minx, minz, maxx, maxz] bounds of a ring.
static func _bbox(ring: PackedVector2Array) -> Array:
	var bb := [INF, INF, -INF, -INF]
	for p in ring:
		bb[0] = minf(bb[0], p.x)
		bb[1] = minf(bb[1], p.y)
		bb[2] = maxf(bb[2], p.x)
		bb[3] = maxf(bb[3], p.y)
	return bb

## Baltic and its gulfs; excludes the North Sea west of the Danish straits.
static func baltic(lat: float, lon: float) -> bool:
	return lat >= 53.5 and lat <= 66.0 and lon >= 10.0 and lon <= 30.5 \
		and (lon >= 13.0 or lat <= 56.5)
