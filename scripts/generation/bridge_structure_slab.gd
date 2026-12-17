class_name BridgeStructureSlab
extends RefCounted

## The concrete of a bridge structure (BridgeStructures): the deck's shape
## cut to the roads it carries, its slab in cells that follow the deck
## top, and along the outline's
## edges the fascia, the parapets (railings beside a footway or cycleway)
## and, under an open end, the abutment wall down to the ground.

## A road across a deck edge goes on from it when it lies within this of
## the deck's height, metres.
const ROAD_LEVEL_M := 1.0
## A deck edge carries a parapet where the ground BESIDE_M out from it
## lies more than DROP_M under the deck, metres.
const BESIDE_M := 1.0
const DROP_M := 0.6
## How far a deck's edge beam stands out past its parapet, metres.
const EDGE_BEAM_LIP_M := 0.12

## True where `p` lies on a road (StreetProps._road_grid) running across the
## edge direction `dir` (within ~45 degrees of square to it) at about the
## deck's height `y`: not a way passing under the bridge.
static func _across_road(p: Vector2, dir: Vector2, roads: Dictionary, m2u: float,
		surf: RoadBuilder._Surface, y: float) -> bool:
	if roads.is_empty() or absf(surf.height(p.x, p.y) - y) > ROAD_LEVEL_M * m2u:
		return false
	var cell := StreetProps.ROAD_CELL_M * m2u
	for seg: Array in (roads.get(Vector2i(floori(p.x / cell), floori(p.y / cell)), []) as Array):
		var a: Vector2 = seg[0]
		var ab: Vector2 = (seg[1] as Vector2) - a
		if ab.length_squared() < 1e-9:
			continue
		var t := clampf((p - a).dot(ab) / ab.length_squared(), 0.0, 1.0)
		if p.distance_to(a + ab * t) < float(seg[2]) and absf(ab.normalized().dot(dir)) < 0.7:
			return true
	return false

## True when the member running nearest `p` is a footway or cycleway.
static func _beside_path(s: BridgeStructures.Structure, index: RoadBridgeDecks.Index, p: Vector2) -> bool:
	var best := INF
	var path := false
	for li in s.members:
		var pts: PackedVector2Array = index.lines[li]["points"]
		for i in pts.size() - 1:
			var d := Geometry2D.get_closest_point_to_segment(p, pts[i], pts[i + 1]).distance_squared_to(p)
			if d < best:
				best = d
				path = str(index.lines[li]["cls"]) in RoadBridgeDecks.PATH_CLASSES
	return path

## Builds all structures of `plan` in parallel into `batches` (joined in
## structure order for deterministic AC-12 output).
static func build_all(batches: Dictionary, plan: BridgeStructures.Plan, index: RoadBridgeDecks.Index,
		surf: RoadBuilder._Surface, m2u: float, roads: Dictionary) -> void:
	var active: Array[BridgeStructures.Structure] = []
	for s: BridgeStructures.Structure in plan.structures:
		if surf.inside(s.bounds.get_center()):
			active.append(s)
	var n := active.size()
	if n == 0:
		return
	var wbg = load("res://scripts/generation/world_build_graph.gd") as GDScript
	var chunks := mini(n, 4 if OS.is_debug_build() else 8)
	if chunks <= 1 or wbg.force_serial or OS.get_processor_count() <= 2:
		for s in active:
			_build_one(batches, s, index, surf, m2u, roads)
		return
	var parts: Array = []
	parts.resize(n)
	var group := WorkerThreadPool.add_group_task(func(c: int) -> void:
		for i in range(n * c / chunks, n * (c + 1) / chunks):
			var own := {}
			_build_one(own, active[i], index, surf, m2u, roads)
			parts[i] = own, chunks, -1, true, "BridgeStructures")
	WorkerThreadPool.wait_for_group_task_completion(group)
	for own in parts:
		if own is Dictionary:
			for finish in (own as Dictionary):
				RoadBuilder._batch(batches, finish).join(own[finish])

static func _build_one(batches: Dictionary, s: BridgeStructures.Structure, index: RoadBridgeDecks.Index,
		surf: RoadBuilder._Surface, m2u: float, roads: Dictionary) -> void:
	var opens := BridgeStructures._openings(s, index, surf, m2u)
	_slab(batches, s, surf, m2u)
	_edges(batches, s, opens, index, surf, m2u, roads)
	if s.arched and s.wet and s.spine.size() >= 2:
		BridgeArches.add(RoadBuilder._batch(batches, "deck"), s.spine, s.dist, s.heights,
			BridgeStructures._outline_half(s), s.depth, surf.ground, m2u)
	BridgeApproaches.span_end_walls(RoadBuilder._batch(batches, "deck"), s, surf, m2u)
	for li in s.members:
		BridgeStructureMembers.lay(batches, s, index.lines[li], surf, m2u, li)

## The outline's top and underside, cut in cells about SLICE_M square
## (_slices) so the slab follows the deck top (BridgeStructures.Structure.surface_at).
static func _slab(batches: Dictionary, s: BridgeStructures.Structure, surf: RoadBuilder._Surface, m2u: float) -> void:
	var top := RoadBuilder._batch(batches, "bridge")
	var side := RoadBuilder._batch(batches, "deck")
	var depth := s.depth
	for piece_in: PackedVector2Array in _slices(s, m2u):
		var piece := piece_in
		var tri := Geometry2D.triangulate_polygon(piece)
		if tri.is_empty():
			# A sliver the ear clipper refuses (a cell piece along a slanted
			# outline edge) left a hole in the deck, the underside and the
			# ground showing through: other winding, then a fan over its hull.
			var rev := piece.duplicate()
			rev.reverse()
			tri = Geometry2D.triangulate_polygon(rev)
			if not tri.is_empty():
				piece = rev
			else:
				var hull := Geometry2D.convex_hull(piece)
				if hull.size() > 1 and hull[0] == hull[hull.size() - 1]:
					hull.remove_at(hull.size() - 1)
				if hull.size() < 3 or absf(BridgeStructures.Plan._area(hull)) < 0.0001:
					continue
				piece = hull
				tri = PackedInt32Array()
				for k in range(1, hull.size() - 1):
					tri.append_array(PackedInt32Array([0, k, k + 1]))
		top.pad()
		var kt := top.verts.size()
		var ks := side.verts.size()
		for p in piece:
			var y := s.surface_at(p)
			top.verts.append(Vector3(p.x, y, p.y))
			top.normals.append(Vector3.UP)
			top.uvs.append(p / m2u / 4.0)
			side.verts.append(Vector3(p.x, y - depth, p.y))
			side.normals.append(Vector3.DOWN)
			side.uvs.append(p / m2u / 4.0)
		top.pad()
		for t in range(0, tri.size(), 3):
			_tri(top, kt + tri[t], kt + tri[t + 1], kt + tri[t + 2], true)
			_tri(side, ks + tri[t], ks + tri[t + 1], ks + tri[t + 2], false)

## A slab lying on the ground (within SKIM_M of it) stays just over the
## highest drawn ground around the point: the terrain's own triangles crest
## between the slab's and showed through its head as light patches.
const SKIM_M := 0.8
const SKIM_REACH_M := 2.0
const SKIM_CLEAR_M := 0.08

static func above_ground(surf: RoadBuilder._Surface, p: Vector2, y: float) -> float:
	var m2u := WorldScale.metres_to_units()
	var here := surf.height(p.x, p.y)
	if absf(y - here) > SKIM_M * m2u:
		return y
	var r := SKIM_REACH_M * m2u
	var high := here
	for d: Vector2 in [Vector2(r, 0.0), Vector2(-r, 0.0), Vector2(0.0, r), Vector2(0.0, -r)]:
		high = maxf(high, surf.height(p.x + d.x, p.y + d.y))
	return maxf(y, minf(high, y + SKIM_M * m2u) + SKIM_CLEAR_M * m2u)

## Triangle a-b-c wound to face up (`up`) or down.
static func _tri(b: RoadBuilder._Batch, a: int, bb: int, c: int, up: bool) -> void:
	var front := (b.verts[c] - b.verts[a]).cross(b.verts[bb] - b.verts[a])
	if (front.y >= 0.0) == up:
		b.indices.push_back(a); b.indices.push_back(bb); b.indices.push_back(c)
	else:
		b.indices.push_back(a); b.indices.push_back(c); b.indices.push_back(bb)

## The outline cut into cells about BridgeStructures.SLICE_M square, aligned with the
## spine's chord, so the slab's vertices follow the level along the spine
## and along any arm leaving it. A large outline takes larger cells (at
## most BridgeStructures.MAX_CELLS of them).
static func _slices(s: BridgeStructures.Structure, m2u: float) -> Array:
	var axis := (s.spine[s.spine.size() - 1] - s.spine[0])
	axis = axis.normalized() if axis.length() > 0.01 * m2u else Vector2.RIGHT
	var across := Vector2(-axis.y, axis.x)
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for p in s.ring:
		var q := Vector2((p - s.spine[0]).dot(axis), (p - s.spine[0]).dot(across))
		lo = lo.min(q)
		hi = hi.max(q)
	var size := hi - lo
	var step := maxf(BridgeStructures.SLICE_M * m2u, sqrt(size.x * size.y / float(BridgeStructures.MAX_CELLS)))
	var nx := maxi(1, ceili(size.x / step))
	var nz := maxi(1, ceili(size.y / step))
	if nx * nz == 1:
		return [s.ring]
	var out: Array = []
	var pad := 0.5 * m2u
	for i in nx:
		for k in nz:
			# Cells overlap by a hair inside and reach past the outline outside.
			var x0 := lo.x + size.x * float(i) / float(nx) - (pad if i == 0 else 0.0)
			var x1 := lo.x + size.x * float(i + 1) / float(nx) + (pad if i == nx - 1 else 0.0)
			var z0 := lo.y + size.y * float(k) / float(nz) - (pad if k == 0 else 0.0)
			var z1 := lo.y + size.y * float(k + 1) / float(nz) + (pad if k == nz - 1 else 0.0)
			var o := s.spine[0]
			var cell := PackedVector2Array([o + axis * x0 + across * z0, o + axis * x1 + across * z0,
				o + axis * x1 + across * z1, o + axis * x0 + across * z1])
			out.append_array(Geometry2D.intersect_polygons(s.ring, cell))
	return out

## Fascia, parapets and abutments along the outline's edges: a parapet
## (a railing beside a footway or cycleway) wherever no member leaves
## through the edge, and where one does,
## the slab's bare face over the abutment wall down to the ground.
static func _edges(batches: Dictionary, s: BridgeStructures.Structure, opens: Array, index: RoadBridgeDecks.Index,
		surf: RoadBuilder._Surface, m2u: float, roads: Dictionary = {}) -> void:
	var side := RoadBuilder._batch(batches, "deck")
	var depth := s.depth
	var para := RoadBuilder.PARAPET_M * m2u
	var thick := BridgeStructures.PARAPET_THICK_M * m2u
	for e in s.ring.size():
		var a := s.ring[e]
		var b := s.ring[(e + 1) % s.ring.size()]
		var len := a.distance_to(b)
		if len < 0.01 * m2u:
			continue
		var out := Vector2(-(b - a).y, (b - a).x).normalized()
		if Geometry2D.is_point_in_polygon((a + b) * 0.5 + out * 0.05 * m2u, s.ring):
			out = -out
		for run: Array in BridgeStructures._runs(opens[e] as Array):
			var t0 := float(run[0])
			var t1 := float(run[1])
			var kind := int(run[2])  # 0 parapet, 1 open, 2 abutment
			var n := maxi(1, ceili((t1 - t0) * len / (BridgeStructures.SLICE_M * m2u)))
			for k in n:
				var pa := a.lerp(b, lerpf(t0, t1, float(k) / float(n)))
				var pb := a.lerp(b, lerpf(t0, t1, float(k + 1) / float(n)))
				var ya := s.surface_at(pa)
				var yb := s.surface_at(pb)
				if kind != 0:
					RoadBuilder._wall(side, pa, pb, ya - depth, yb - depth, ya, yb, out, true)
					# The abutment wall down to the ground under an end a road
					# goes on from, seen from under the deck and from the bank
					# beside it. Not at a joint with another bridge in mid-air,
					# and never across the water: the creek runs on under the deck.
					var ga := surf.height(pa.x, pa.y) - 0.3 * m2u
					var gb := surf.height(pb.x, pb.y) - 0.3 * m2u
					var wet := surf.ground.water_at(pa.x, pa.y) > 0.0 or surf.ground.water_at(pb.x, pb.y) > 0.0
					if kind == 2 and not wet and (ga < ya - depth or gb < yb - depth):
						RoadBuilder._wall(side, pa, pb, ga, gb, ya - depth, yb - depth, -out, true)
						RoadBuilder._wall(side, pa, pb, ga, gb, ya - depth, yb - depth, out, true)
					continue
				# No parapet across a road going on from the deck on the ground
				# (where two roads' approach slabs end at different points):
				# a wall there stood across the carriageway.
				if _across_road((pa + pb) * 0.5 + out * BESIDE_M * m2u, (pb - pa).normalized(), roads, m2u,
						surf, (ya + yb) * 0.5):
					RoadBuilder._wall(side, pa, pb, ya - depth, yb - depth, ya, yb, out, true)
					continue
				# No parapet where the deck's edge lies on the ground (the step
				# between two roads' staggered ends, a deck let into its bank):
				# a wall there stood on the approach road.
				var beside := (pa + pb) * 0.5 + out * BESIDE_M * m2u
				if surf.ground.water_at(beside.x, beside.y) <= 0.0 \
						and surf.height(beside.x, beside.y) > minf(ya, yb) - DROP_M * m2u:
					RoadBuilder._wall(side, pa, pb, ya - depth, yb - depth, ya, yb, out, true)
					continue
				# An approach slab's side stands on a wing wall down to the ground.
				if BridgeApproaches.on_tail(s, (pa + pb) * 0.5, m2u):
					var ga := surf.height(pa.x, pa.y) - 0.3 * m2u
					var gb := surf.height(pb.x, pb.y) - 0.3 * m2u
					if ga < ya - depth or gb < yb - depth:
						RoadBuilder._wall(side, pa, pb, ga, gb, ya - depth, yb - depth, out, true)
				if _beside_path(s, index, (pa + pb) * 0.5):
					# A footway or cycleway edge: the slab's face and a railing.
					RoadBuilder._wall(side, pa, pb, ya - depth, yb - depth, ya, yb, out, true)
					RoadBridgeBuild.railing(side, pa - out * thick * 0.5, pb - out * thick * 0.5, ya, yb, out, m2u)
					continue
				var ia := pa - out * thick
				var ib := pb - out * thick
				# The edge beam stands a little proud of the parapet and its
				# face is textured on its own: one wall from the waterline to
				# the parapet's top read as a fence, not a bridge.
				var lip := out * EDGE_BEAM_LIP_M * m2u
				RoadBuilder._wall(side, pa + lip, pb + lip, ya - depth, yb - depth, ya, yb, out, true)
				var kl := side.verts.size()
				for q: Vector3 in [Vector3(pa.x, ya - depth, pa.y), Vector3(pa.x + lip.x, ya - depth, pa.y + lip.y),
						Vector3(pb.x, yb - depth, pb.y), Vector3(pb.x + lip.x, yb - depth, pb.y + lip.y)]:
					side.verts.push_back(q)
					side.normals.append(Vector3.DOWN)
					side.uvs.append(Vector2.ZERO)
				RoadBuilder._quad_up(side, kl, kl + 1, kl + 2, kl + 3)
				var kt := side.verts.size()
				for q: Vector3 in [Vector3(pa.x, ya, pa.y), Vector3(pa.x + lip.x, ya, pa.y + lip.y),
						Vector3(pb.x, yb, pb.y), Vector3(pb.x + lip.x, yb, pb.y + lip.y)]:
					side.verts.push_back(q)
					side.normals.append(Vector3.UP)
					side.uvs.append(Vector2.ZERO)
				RoadBuilder._quad_up(side, kt, kt + 1, kt + 2, kt + 3)
				RoadBuilder._wall(side, pa, pb, ya, yb, ya + para, yb + para, out)
				RoadBuilder._wall(side, ia, ib, ya, yb, ya + para, yb + para, -out)
				var kc := side.verts.size()
				side.verts.push_back(Vector3(pa.x, ya + para, pa.y))
				side.verts.push_back(Vector3(ia.x, ya + para, ia.y))
				side.verts.push_back(Vector3(pb.x, yb + para, pb.y))
				side.verts.push_back(Vector3(ib.x, yb + para, ib.y))
				for q in 4:
					side.normals.append(Vector3.UP)
					side.uvs.append(Vector2(float(q % 2), float(q / 2)))
				RoadBuilder._quad_up(side, kc, kc + 1, kc + 2, kc + 3)

## Cuts the structure's deck to the roads it carries: each member's
## width and an EDGE_BEAM_M each side, the gaps between members up to
## 2 x DECK_CLOSE_M filled, clipped to the mapped outline. The outline
## takes in the shoulders, verges and wing walls, so a deck cut from it
## flared out past the carriageway it continued.
static func _fit_deck(s: BridgeStructures.Structure, index: RoadBridgeDecks.Index, m2u: float) -> void:
	var best := PackedVector2Array()
	for shrunk: PackedVector2Array in _deck_pieces(s.members, index, m2u, BridgeStructures.DECK_CLOSE_M * m2u):
		for piece: PackedVector2Array in Geometry2D.intersect_polygons(shrunk, s.ring):
			if not Geometry2D.is_polygon_clockwise(piece) and absf(BridgeStructures.Plan._area(piece)) > absf(BridgeStructures.Plan._area(best)):
				best = piece
	if best.size() >= 3 and absf(BridgeStructures.Plan._area(best)) > absf(BridgeStructures.Plan._area(s.ring)) * 0.25:
		s.ring = best
		s.bounds = RingGeometry.aabb(best)

## The decks of index lines `members`: each line's width and an
## EDGE_BEAM_M each side, merged where their edges lie within 2 x `close`
## of each other; one ring per separate deck.
static func _deck_pieces(members: PackedInt32Array, index: RoadBridgeDecks.Index, m2u: float, close: float) -> Array:
	var merged: Array = []
	for li in members:
		var line: Dictionary = index.lines[li]
		var pts: PackedVector2Array = (line["points"] as PackedVector2Array).duplicate()
		var n := pts.size()
		# Run on past both ends by the closing distance, which the shrink
		# below takes back: the deck ends where the way does.
		pts[0] = pts[0] + (pts[0] - pts[1]).normalized() * close
		pts[n - 1] = pts[n - 1] + (pts[n - 1] - pts[n - 2]).normalized() * close
		var grow := float(line["half"]) + BridgeStructures.EDGE_BEAM_M * m2u + close
		for poly: PackedVector2Array in Geometry2D.offset_polyline(pts, grow, Geometry2D.JOIN_MITER, Geometry2D.END_BUTT):
			merged = _union(merged, poly)
	var out: Array = []
	for poly: PackedVector2Array in merged:
		if Geometry2D.is_polygon_clockwise(poly):
			continue  # A hole the union left: the deck fills it.
		for shrunk: PackedVector2Array in Geometry2D.offset_polygon(poly, -close, Geometry2D.JOIN_MITER):
			if shrunk.size() >= 3 and not Geometry2D.is_polygon_clockwise(shrunk):
				out.append(shrunk)
	return out

## `polys` (outer rings) with `poly` merged in: joined with every ring it
## overlaps, until none is left that the grown ring reaches.
static func _union(polys: Array, poly: PackedVector2Array) -> Array:
	var acc := poly
	var box := RingGeometry.aabb(acc)
	var rest := polys
	var changed := true
	while changed:
		changed = false
		var out: Array = []
		for other: PackedVector2Array in rest:
			if box.intersects(RingGeometry.aabb(other), true):
				var outers: Array = []
				for j: PackedVector2Array in Geometry2D.merge_polygons(acc, other):
					if not Geometry2D.is_polygon_clockwise(j):
						outers.append(j)
				if outers.size() == 1:
					acc = outers[0]
					box = RingGeometry.aabb(acc)
					changed = true
					continue
			out.append(other)
		rest = out
	rest.append(acc)
	return rest
