class_name BuildingOccluder
extends RefCounted

## Lightweight software-occlusion proxy for dense urban canyons: builds one
## merged ArrayOccluder3D from the nearest large solid buildings (inset by
## INSET_M horizontally and TOP_INSET_M vertically so no false-culling cracks
## appear at roof or street edges). Capped at MAX_BOXES (<=2400 triangles)
## so Godot's CPU occlusion rasterizer stays under ~0.3 ms while culling
## 50-75% of occluded buildings, cars, trees and props behind street walls.

const MIN_HEIGHT_M := 10.0
const MIN_AREA_M2 := 120.0
const MAX_DIST_M := 520.0
const MAX_BOXES := 200
const INSET_M := 1.2
const TOP_INSET_M := 1.0
const MIN_CORE_M := 4.0
const MIN_FILL_RATIO := 0.85

static func _poly_area(fp: PackedVector2Array) -> float:
	var n := fp.size()
	if n < 3:
		return 0.0
	var a := 0.0
	for i in n:
		var p0 := fp[i]
		var p1 := fp[(i + 1) % n]
		a += p0.x * p1.y - p1.x * p0.y
	return absf(a) * 0.5

static func _box_inside_footprint(bx: float, bz: float, hx: float, hz: float,
		fp: PackedVector2Array) -> bool:
	if fp.size() < 3:
		return true
	var corners: Array[Vector2] = [
		Vector2(bx - hx, bz - hz),
		Vector2(bx + hx, bz - hz),
		Vector2(bx + hx, bz + hz),
		Vector2(bx - hx, bz + hz),
	]
	for c in corners:
		if not Geometry2D.is_point_in_polygon(c, fp):
			return false
	return true

static func build(root: Node3D, data: LocationData, ground: GroundTruth,
		centre: Vector2 = Vector2.ZERO) -> int:
	if data == null or ground == null or data.buildings.is_empty():
		return 0
	var candidates: Array = []
	for b in data.buildings:
		var h := float(b.get("height", 0.0))
		if h < MIN_HEIGHT_M or float(b.get("min_height", 0.0)) > 0.0:
			continue
		if not (b.get("holes", []) as Array).is_empty():
			continue
		var sx := float(b.get("size_x", 0.0))
		var sz := float(b.get("size_z", 0.0))
		if sx * sz < MIN_AREA_M2 or sx < MIN_CORE_M + INSET_M * 2.0 or sz < MIN_CORE_M + INSET_M * 2.0:
			continue
		var bx := float(b.get("x", 0.0))
		var bz := float(b.get("z", 0.0))
		var dist := Vector2(bx, bz).distance_to(centre)
		if dist > MAX_DIST_M:
			continue
		var fp: PackedVector2Array = b.get("footprint", PackedVector2Array())
		if fp.size() >= 3:
			if _poly_area(fp) / maxf(sx * sz, 1.0) < MIN_FILL_RATIO:
				continue
			if not _box_inside_footprint(bx, bz, sx * 0.5 - INSET_M, sz * 0.5 - INSET_M, fp):
				continue
		# Prefer closer, larger silhouettes (area * height / distance).
		var score := (sx + sz) * h / maxf(dist, 20.0)
		candidates.append([score, bx, bz, sx, sz, h])
	if candidates.is_empty():
		return 0
	candidates.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) > float(b[0]))
	var count := mini(candidates.size(), MAX_BOXES)
	var m2u := WorldScale.metres_to_units()
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	verts.resize(count * 8)
	idx.resize(count * 36)
	var vi := 0
	var ii := 0
	var placed := 0
	for k in count:
		var row: Array = candidates[k]
		var bx := float(row[1])
		var bz := float(row[2])
		var hx := (float(row[3]) * 0.5 - INSET_M) * m2u
		var hz := (float(row[4]) * 0.5 - INSET_M) * m2u
		var h_eff := (float(row[5]) - TOP_INSET_M) * m2u
		if hx <= 0.0 or hz <= 0.0 or h_eff <= 2.0 * m2u:
			continue
		var y0 := ground.height_at_world(bx, bz) - 1.0 * m2u
		var y1 := y0 + h_eff + 1.0 * m2u
		var cx := bx * m2u
		var cz := bz * m2u
		var base := vi
		verts[vi] = Vector3(cx - hx, y0, cz - hz); vi += 1
		verts[vi] = Vector3(cx + hx, y0, cz - hz); vi += 1
		verts[vi] = Vector3(cx + hx, y0, cz + hz); vi += 1
		verts[vi] = Vector3(cx - hx, y0, cz + hz); vi += 1
		verts[vi] = Vector3(cx - hx, y1, cz - hz); vi += 1
		verts[vi] = Vector3(cx + hx, y1, cz - hz); vi += 1
		verts[vi] = Vector3(cx + hx, y1, cz + hz); vi += 1
		verts[vi] = Vector3(cx - hx, y1, cz + hz); vi += 1
		var tris := [
			0, 2, 1, 0, 3, 2,  # bottom
			4, 5, 6, 4, 6, 7,  # top
			0, 1, 5, 0, 5, 4,  # north
			2, 3, 7, 2, 7, 6,  # south
			1, 2, 6, 1, 6, 5,  # east
			3, 0, 4, 3, 4, 7,  # west
		]
		for t in tris:
			idx[ii] = base + int(t)
			ii += 1
		placed += 1
	if placed == 0:
		return 0
	verts.resize(vi)
	idx.resize(ii)
	var occ := ArrayOccluder3D.new()
	occ.set_arrays(verts, idx)
	var inst := OccluderInstance3D.new()
	inst.name = "BuildingOccluders"
	inst.occluder = occ
	root.add_child(inst)
	return placed
