class_name WalkSurface
extends RefCounted

## Walkable raised surfaces for ViewWalk: stairs (StairBuilder and landmark
## flights), road/footway/rail bridges, canal bridges, quays, pontoons, ramps
## and landmark terraces. Indexes only the relevant layers of GeneratedWorld
## and lazily bins each mesh's near-horizontal triangles into a 4 m world XZ
## grid so per-frame foot height and click-to-walk ray queries stay fast.

## Highest vertical step a walker can climb in one horizontal sub-step (m):
## clears stair risers (0.15–0.22 m), curbs and uneven bridge approaches while
## refusing handrails (0.9 m), parapets (1.0 m), cars (1.5 m) and roofs.
const MAX_STEP_UP_M := 0.65
## Minimum |normal.y| / |normal| for a triangle to count as walkable (~50°).
const MIN_WALK_NY := 0.64
## Horizontal tolerance (m) for bridging micro-seams between treads or decks.
const FOOT_PAD_M := 0.08
## Mesh spatial-hash cell (m) and per-mesh triangle cell (m).
const MESH_CELL_M := DroneCollisionMath.CELL_M
const TRI_CELL_M := DroneCollisionMath.TRI_CELL_M

const WALKABLE_LAYERS := ["Roads", "Railways", "Landmarks"]
const WATER_WALKABLE_NAMES := ["Quays", "ShoreWalls", "ShoreAbutments", "StockholmQuay",
	"StockholmLocks", "BangkokWaterfront", "VeniceWaterfront", "AmsterdamWaterfront",
	"Marina", "Pontoons"]

var _world_id := 0
var _world_children := -1
var _meshes: Array = []          # Dictionary {mesh, xf, aabb}
var _mesh_cells: Dictionary = {} # Vector2i -> PackedInt32Array
var _tri_grids: Dictionary = {}  # mesh_entry_idx -> Dictionary {tris, cells}

func invalidate() -> void:
	_world_id = 0
	_world_children = -1
	_meshes.clear()
	_mesh_cells.clear()
	_tri_grids.clear()

## Builds a standalone WalkSurface from any Node3D subtree (used by tests).
static func from_world(world: Node3D) -> WalkSurface:
	var ws := WalkSurface.new()
	ws._rebuild(world)
	return ws

func _ensure_for_view(v: View360) -> void:
	if v == null:
		return
	var world := v._generated if is_instance_valid(v._generated) else null
	var wid := world.get_instance_id() if world != null else 0
	var wch := world.get_child_count() if world != null else -1
	if _world_id == wid and _world_children == wch:
		return
	_rebuild(world)

func _rebuild(world: Node3D) -> void:
	_meshes.clear()
	_mesh_cells.clear()
	_tri_grids.clear()
	_world_id = world.get_instance_id() if world != null else 0
	_world_children = world.get_child_count() if world != null else -1
	if world == null:
		return
	_gather_nodes(world, Transform3D.IDENTITY, "")

func _gather_nodes(node: Node, parent_xf: Transform3D, inherited_layer: String) -> void:
	if node is RouteBoatDriver or node is AircraftDriver or not (node is Node3D):
		return
	var n3 := node as Node3D
	if not n3.visible:
		return
	var nm := String(n3.name)
	if nm in ["FarTerrain", "FarCity", "Terrain", "GroundCover", "GrassCarpet",
			"Buildings", "Vegetation", "Trams", "AirTraffic", "RoadDecals",
			"TreePits", "Kerbs", "StreetGlowMap", "LandmarkLights",
			"BeaconHalos", "ShopLights", "StreetLights", "VehicleLights"]:
		return
	if bool(n3.get_meta("lod_impostor", false)) and bool(n3.get_meta("impostor_only", false)):
		return
	if n3.has_meta("boat_id") or n3.has_meta("flight_id"):
		return
	if nm.begins_with("OverheadWires_") or nm.begins_with("UtilityCables_") \
			or nm.ends_with("Shadows") or nm.ends_with("_shadow") or nm.ends_with("_glass") \
			or nm in ["RotorDisc", "VesselWake", "VesselCollar", "Sparkle", "Icicles", "Impostor"]:
		return

	var layer := str(n3.get_meta("lod_layer", inherited_layer))
	if layer == "" and nm in WALKABLE_LAYERS:
		layer = nm
	var xf := parent_xf * n3.transform

	if layer == "Water" or nm == "Water":
		if nm == "Water":
			for c in n3.get_children():
				if String(c.name) in WATER_WALKABLE_NAMES:
					_gather_nodes(c, xf, "WaterWalkable")
			return
		if layer != "WaterWalkable":
			return
	elif layer != "" and layer != "WaterWalkable" and not (layer in WALKABLE_LAYERS):
		return

	if n3 is MeshInstance3D:
		_gather_mesh_instance(n3 as MeshInstance3D, xf, layer)

	for c in n3.get_children():
		_gather_nodes(c, xf, layer)

func _gather_mesh_instance(mi: MeshInstance3D, xf: Transform3D, layer: String) -> void:
	if mi.mesh == null or mi.visibility_range_begin > 0.0 \
			or mi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY \
			or bool(mi.get_meta("lod_impostor", false)) \
			or bool(mi.get_meta("impostor_skip", false)):
		return
	var nm := String(mi.name)
	if nm.ends_with("_far"):
		return
	if (layer == "Roads" or layer == "Railways") \
			and mi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF \
			and not nm.begins_with("Stair") and nm != "Pontoons":
		return
	var lb := mi.mesh.get_aabb()
	if lb.size.x < 0.05 and lb.size.z < 0.05:
		return
	var wb := xf * lb
	var edge := WorldScale.detailed_extent_units() * 0.5 + 100.0
	if wb.end.x < -edge or wb.position.x > edge or wb.end.z < -edge or wb.position.z > edge:
		return
	var idx := _meshes.size()
	_meshes.append({"mesh": mi.mesh, "xf": xf, "aabb": wb})
	DroneCollisionMath.insert_rect(_mesh_cells,
		Rect2(Vector2(wb.position.x, wb.position.z), Vector2(wb.size.x, wb.size.z)), idx)

func _ensure_grid(idx: int) -> Dictionary:
	if _tri_grids.has(idx):
		return _tri_grids[idx]
	var md: Dictionary = _meshes[idx]
	var mesh: Mesh = md["mesh"]
	var xf: Transform3D = md["xf"]
	var tris := PackedVector3Array()
	var sc := MeshArrays.surface_count(mesh)
	for s in sc:
		var arr := MeshArrays.surface(mesh, s)
		if arr.is_empty() or arr[Mesh.ARRAY_VERTEX] == null:
			continue
		var sv: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		if sv.is_empty():
			continue
		var has_idx := arr[Mesh.ARRAY_INDEX] != null and not (arr[Mesh.ARRAY_INDEX] as PackedInt32Array).is_empty()
		var si: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if has_idx else PackedInt32Array()
		var count := si.size() if has_idx else sv.size()
		for i in range(0, count - 2, 3):
			var wa := xf * sv[si[i] if has_idx else i]
			var wb := xf * sv[si[i + 1] if has_idx else i + 1]
			var wc := xf * sv[si[i + 2] if has_idx else i + 2]
			var n := (wb - wa).cross(wc - wa)
			var nlen := n.length()
			if nlen < 1e-6 or absf(n.y) < MIN_WALK_NY * nlen:
				continue
			tris.append(wa)
			tris.append(wb)
			tris.append(wc)
	var cells := {}
	var tri_count := int(tris.size() / 3)
	for t in tri_count:
		var a := tris[t * 3]
		var b := tris[t * 3 + 1]
		var c := tris[t * 3 + 2]
		var x0 := floori(minf(a.x, minf(b.x, c.x)) / TRI_CELL_M)
		var x1 := floori(maxf(a.x, maxf(b.x, c.x)) / TRI_CELL_M)
		var z0 := floori(minf(a.z, minf(b.z, c.z)) / TRI_CELL_M)
		var z1 := floori(maxf(a.z, maxf(b.z, c.z)) / TRI_CELL_M)
		for cz in range(z0, z1 + 1):
			for cx in range(x0, x1 + 1):
				var key := Vector2i(cx, cz)
				if not cells.has(key):
					cells[key] = PackedInt32Array([t])
				else:
					var list: PackedInt32Array = cells[key]
					list.append(t)
					cells[key] = list
	var built := {"tris": tris, "cells": cells}
	_tri_grids[idx] = built
	return built

## Highest walkable mesh surface Y at `p_xz` at or below `max_y`, or -INF
## when no walkable raised surface lies there.
func surface_y_at(p_xz: Vector2, max_y: float = INF) -> float:
	if _meshes.is_empty():
		return -INF
	var best := -INF
	var candidates := DroneCollisionMath.cell_lookup(_mesh_cells, p_xz, FOOT_PAD_M)
	for idx in candidates:
		var md: Dictionary = _meshes[idx]
		var wb: AABB = md["aabb"]
		if wb.position.y > max_y or wb.end.y <= best:
			continue
		if p_xz.x < wb.position.x - FOOT_PAD_M or p_xz.x > wb.end.x + FOOT_PAD_M \
				or p_xz.y < wb.position.z - FOOT_PAD_M or p_xz.y > wb.end.z + FOOT_PAD_M:
			continue
		var y := _mesh_height_at(idx, p_xz, max_y, best)
		if y > best:
			best = y
	return best

## View-backed surface_y_at: refreshes the index when the scene changes.
func surface_y(v: View360, p_xz: Vector2, max_y: float = INF) -> float:
	_ensure_for_view(v)
	return surface_y_at(p_xz, max_y)

## Effective foot surface Y at `p_xz` reachable from `cur_foot_y`: the higher
## of the terrain/water floor and any walkable raised surface within
## `cur_foot_y + MAX_STEP_UP_M`.
func floor_y(v: View360, p_xz: Vector2, cur_foot_y: float) -> float:
	var base := LandmarkTerrain.floor_y(v._data, v._ground, p_xz)
	var limit := cur_foot_y + MAX_STEP_UP_M if is_finite(cur_foot_y) else INF
	var raised := surface_y(v, p_xz, limit)
	return maxf(base, raised)

## True when `p_xz` is dry for a walker at `cur_foot_y`: either shallow/dry
## ground or a walkable raised surface (bridge, pier, quay, pontoon) standing
## above the water level there.
func is_dry(v: View360, p_xz: Vector2, cur_foot_y: float = INF) -> bool:
	if v == null or v._ground == null:
		return true
	if v._ground.water_at(p_xz.x, p_xz.y) <= ViewWalk.DRY_M:
		return true
	var limit := cur_foot_y + MAX_STEP_UP_M if is_finite(cur_foot_y) else INF
	var raised := surface_y(v, p_xz, limit)
	if raised == -INF:
		return false
	var water_y := v._ground.height_at_world(p_xz.x, p_xz.y) + v._ground.water_at(p_xz.x, p_xz.y)
	return raised >= water_y - 0.15

## Closest hit point on a walkable raised surface along ray `(origin, dir)`
## within `max_m`, or `Vector3.INF` when no walkable triangle is hit.
func ray_hit(v: View360, origin: Vector3, dir: Vector3, max_m: float = ViewWalk.MAX_RAY_M) -> Vector3:
	_ensure_for_view(v)
	return ray_hit_local(origin, dir, max_m)

func ray_hit_local(origin: Vector3, dir: Vector3, max_m: float = ViewWalk.MAX_RAY_M) -> Vector3:
	if _meshes.is_empty():
		return Vector3.INF
	var d := dir.normalized()
	if d.length_squared() < 0.5:
		return Vector3.INF
	var best_t := max_m
	var hit := false
	for idx in _meshes.size():
		var md: Dictionary = _meshes[idx]
		var wb: AABB = md["aabb"]
		if not wb.has_point(origin) and wb.intersects_ray(origin, d) == null:
			continue
		var grid := _ensure_grid(idx)
		var tris: PackedVector3Array = grid["tris"]
		var tri_count := int(tris.size() / 3)
		for t in tri_count:
			var a := tris[t * 3]
			var b := tris[t * 3 + 1]
			var c := tris[t * 3 + 2]
			var rt := _ray_triangle_t(origin, d, a, b, c)
			if rt > 0.1 and rt < best_t:
				best_t = rt
				hit = true
	return origin + d * best_t if hit else Vector3.INF

func _mesh_height_at(idx: int, p_xz: Vector2, max_y: float, floor_bound: float) -> float:
	var grid := _ensure_grid(idx)
	var tris: PackedVector3Array = grid["tris"]
	if tris.is_empty():
		return -INF
	var cells: Dictionary = grid["cells"]
	var x0 := floori((p_xz.x - FOOT_PAD_M) / TRI_CELL_M)
	var x1 := floori((p_xz.x + FOOT_PAD_M) / TRI_CELL_M)
	var z0 := floori((p_xz.y - FOOT_PAD_M) / TRI_CELL_M)
	var z1 := floori((p_xz.y + FOOT_PAD_M) / TRI_CELL_M)
	var best_exact := floor_bound
	var best_pad := floor_bound
	var seen := {}
	for cz in range(z0, z1 + 1):
		for cx in range(x0, x1 + 1):
			var arr: PackedInt32Array = cells.get(Vector2i(cx, cz), PackedInt32Array())
			for t in arr:
				if seen.has(t):
					continue
				seen[t] = true
				var a := tris[t * 3]
				var b := tris[t * 3 + 1]
				var c := tris[t * 3 + 2]
				var tri_hi := maxf(a.y, maxf(b.y, c.y))
				if tri_hi <= best_exact and tri_hi <= best_pad:
					continue
				var tri_lo := minf(a.y, minf(b.y, c.y))
				if tri_lo > max_y:
					continue
				var res := _triangle_y_at(p_xz, a, b, c, FOOT_PAD_M)
				var y := res.x
				if y == -INF or y > max_y:
					continue
				if res.y > 0.5:
					if y > best_exact:
						best_exact = y
				elif y > best_pad:
					best_pad = y
	if best_exact > floor_bound:
		return best_exact
	return best_pad if best_pad > floor_bound else -INF

## Interpolated surface Y of triangle (a, b, c) at XZ point `p`, or at the
## nearest point on its 2D edges within `pad`. Returns Vector2(y, exact_flag)
## where exact_flag is 1.0 for an interior hit and 0.0 for a seam-pad hit.
static func _triangle_y_at(p: Vector2, a: Vector3, b: Vector3, c: Vector3, pad: float) -> Vector2:
	var min_x := minf(a.x, minf(b.x, c.x))
	var max_x := maxf(a.x, maxf(b.x, c.x))
	var min_z := minf(a.z, minf(b.z, c.z))
	var max_z := maxf(a.z, maxf(b.z, c.z))
	if p.x < min_x - pad or p.x > max_x + pad or p.y < min_z - pad or p.y > max_z + pad:
		return Vector2(-INF, 0.0)
	var v0x := b.x - a.x
	var v0z := b.z - a.z
	var v1x := c.x - a.x
	var v1z := c.z - a.z
	var denom := v0x * v1z - v1x * v0z
	if absf(denom) < 1e-8:
		return Vector2(-INF, 0.0)
	var px := p.x - a.x
	var pz := p.y - a.z
	var u := (px * v1z - v1x * pz) / denom
	var v := (v0x * pz - px * v0z) / denom
	var w := 1.0 - u - v
	if u >= -1e-4 and v >= -1e-4 and w >= -1e-4:
		return Vector2(a.y * w + b.y * u + c.y * v, 1.0)
	# Within `pad` of a triangle edge (bridges micro-seams between treads/decks).
	var a2 := Vector2(a.x, a.z)
	var b2 := Vector2(b.x, b.z)
	var c2 := Vector2(c.x, c.z)
	var best_d2 := pad * pad
	var best_y := -INF
	for edge in [[a2, b2, a.y, b.y], [b2, c2, b.y, c.y], [c2, a2, c.y, a.y]]:
		var e0: Vector2 = edge[0]
		var e1: Vector2 = edge[1]
		var seg := e1 - e0
		var l2 := seg.length_squared()
		var t := clampf((p - e0).dot(seg) / l2, 0.0, 1.0) if l2 > 1e-8 else 0.0
		var q := e0 + seg * t
		var d2 := p.distance_squared_to(q)
		if d2 <= best_d2:
			best_d2 = d2
			best_y = lerpf(float(edge[2]), float(edge[3]), t)
	return Vector2(best_y, 0.0)

## Möller–Trumbore ray-triangle intersection (double-sided); returns t > 0 or -1.
static func _ray_triangle_t(orig: Vector3, dir: Vector3, a: Vector3, b: Vector3, c: Vector3) -> float:
	var e1 := b - a
	var e2 := c - a
	var pvec := dir.cross(e2)
	var det := e1.dot(pvec)
	if absf(det) < 1e-7:
		return -1.0
	var inv := 1.0 / det
	var tvec := orig - a
	var u := tvec.dot(pvec) * inv
	if u < 0.0 or u > 1.0:
		return -1.0
	var qvec := tvec.cross(e1)
	var v := dir.dot(qvec) * inv
	if v < 0.0 or u + v > 1.0:
		return -1.0
	var t := e2.dot(qvec) * inv
	return t if t > 0.0 else -1.0
