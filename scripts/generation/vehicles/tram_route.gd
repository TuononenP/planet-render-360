class_name TramRoute
extends RefCounted

## One run of tram track a tram can stand on (and later travel along):
## mapped tram ways joined end to end where they share a node, with an
## arc-length table over the joined line.
##
## The seam for motion: a train is nothing but an arc length `s` (metres
## from the route's start, 0 .. length_m). pose_at(s) is continuous in
## `s` (position along the line, heading from a chord around it, so a
## vertex turns the car over a metre instead of snapping it) and
## place_train(s, sections) turns one `s` into a transform per body
## section, each section's two supports (bogie centres, or the joint it
## shares with its neighbour) on the line and the body aimed along the
## chord between them. A mover only has to advance `s`.
##
## Tunnel ways never join a route; their ends are kept as `mouths` so
## placement can keep clear of them. Bridge ways join (the line carries
## on) and are flagged per segment.

## Ends within this join (metres); OSM ways share the node exactly, a
## merged extract may not.
const JOIN_M := 0.5
## Ways meeting at a sharper turn than this are a junction, not a line.
const MAX_TURN_DEG := 75.0
## A way lying within this of a longer one (metres) is on the same rail:
## the track mapped twice, or two ways overlapping (twin tracks lie twice
## as far apart). Two routes on one rail would carry trams through each
## other.
const SAME_RAIL_M := 1.5
## A stretch of a way at least DUP_RUN_M long on another's rail is cut
## out, and a way all on it dropped (a branch leaving its line at a switch
## shares a few metres and keeps them, and a way shorter than that, a
## switch's own piece, is kept whole). What is left must be DUP_MIN_M long.
const DUP_RUN_M := 20.0
const DUP_STEP_M := 2.0
const DUP_MIN_M := 4.0
## Half length of the chord pose_at() takes its heading from (m).
const HEADING_M := 1.0
## Maximum length (m) of a heavy-rail way tagged tunnel=yes that counts as a
## surface station overbuild / bridge portal when running alongside mapped
## platforms (e.g. Pasila station under Mall of Tripla & Pasilansilta).
const PORTAL_MAX_M := 260.0
const PORTAL_PLAT_M := 18.0

## The joined line, world XZ units.
var points := PackedVector2Array()
## Arc length at each point, world units (monotonic, cum[0] = 0).
var cum := PackedFloat32Array()
## The rail dict (OsmTags._rail_entry) of the segment after each point.
var ways: Array = []
## Rail-head height at each point where the track is not laid on the
## ground (a bridge deck), NAN elsewhere; empty when none is.
var heights := PackedFloat32Array()
var length_m := 0.0
## True when the route's last point rejoins its first at a smooth angle (turning loop / circle line).
var closed := false
var _m2u := 1.0
var _ground: GroundTruth

## Heavy-rail ways tagged `tunnel=yes` that actually pass beneath a surface
## station concourse or bridge overbuild alongside mapped platforms (not deep
## underground tunnels): keyed by way reference so RailBuilder draws them and
## TramRoute stitches continuous through-tracks across them.
static func station_portals(data: LocationData, m2u: float) -> Dictionary:
	var out := {}
	if data == null or data.rail_platforms.is_empty():
		return out
	var plat_boxes: Array = []
	var pad := PORTAL_PLAT_M * m2u
	for raw in data.rail_platforms:
		if not (raw is Dictionary):
			continue
		var pts: PackedVector2Array = (raw as Dictionary).get("points", PackedVector2Array())
		if pts.size() < 2:
			continue
		var box := Rect2(pts[0], Vector2.ZERO)
		for p in pts:
			box = box.expand(p)
		plat_boxes.append([box.grow(pad), pts])
	if plat_boxes.is_empty():
		return out
	for r in data.railways:
		if not (r is Dictionary) or not bool((r as Dictionary).get("tunnel", false)):
			continue
		var rail: Dictionary = r
		if not TrainSpecs.carries(rail):
			continue
		var pts: PackedVector2Array = rail.get("points", PackedVector2Array())
		if pts.size() < 2 or _polyline_length(pts) > PORTAL_MAX_M * m2u:
			continue
		var mid := pts[pts.size() / 2]
		var hit := false
		for pb: Array in plat_boxes:
			if not (pb[0] as Rect2).has_point(mid):
				continue
			if _off_line(mid, pb[1]) <= pad:
				hit = true
				break
		if hit:
			out[rail] = true
	return out

## Routes over `data`'s track that `carries` accepts (Callable(rail) ->
## bool; default: every tram way), longest first; with `one_per_rail` a
## rail mapped twice carries one route (_distinct). With `include_portals`,
## surface station-overbuild portal ways stitch continuously through stations
## and heavy-rail bridge spans take their rail-head heights from RailDecks.
static func chains(data: LocationData, ground: GroundTruth, m2u: float,
		carries: Callable = Callable(), one_per_rail: bool = true,
		include_portals: bool = false) -> Array[TramRoute]:
	var portals := station_portals(data, m2u) if include_portals else {}
	var lines: Array = []
	for r in data.railways:
		if not (r is Dictionary):
			continue
		var rail: Dictionary = r
		if bool(rail.get("tunnel", false)) and not portals.has(rail):
			continue
		if carries.is_valid():
			if not bool(carries.call(rail)):
				continue
		elif str(rail.get("class", "")) != "tram":
			continue
		var pts: PackedVector2Array = rail.get("points", PackedVector2Array())
		if pts.size() >= 2:
			lines.append(rail)
	if one_per_rail:
		lines = _distinct(lines, m2u)
	var tol := JOIN_M * m2u
	# Way ends by cell, [way index, at its tail end].
	var ends := {}
	for i in lines.size():
		var pts: PackedVector2Array = (lines[i] as Dictionary)["points"]
		for tail: bool in [false, true]:
			var cell := _cell(pts[pts.size() - 1] if tail else pts[0], tol)
			if not ends.has(cell):
				ends[cell] = []
			(ends[cell] as Array).append([i, tail])
	var used := {}
	var out: Array[TramRoute] = []
	for i in lines.size():
		if used.has(i):
			continue
		used[i] = true
		# Pieces as [way, reversed], in travel order.
		var pieces: Array = [[i, false]]
		for forward: bool in [true, false]:
			while true:
				var edge: Array = pieces[pieces.size() - 1] if forward else pieces[0]
				var pts: PackedVector2Array = (lines[int(edge[0])] as Dictionary)["points"]
				# The chain's open end and the direction it leaves by.
				var at_tail := forward != bool(edge[1])
				var tip := pts[pts.size() - 1] if at_tail else pts[0]
				var before := pts[pts.size() - 2] if at_tail else pts[1]
				var next := _continuation(lines, ends, used, tip, (tip - before).normalized(), tol)
				if next.is_empty():
					break
				used[int(next[0])] = true
				# Joined by its head it runs on as mapped; by its tail, reversed.
				var rev := bool(next[1])
				if forward:
					pieces.append([next[0], rev])
				else:
					pieces.insert(0, [next[0], not rev])
		var route := TramRoute.new()
		route._m2u = m2u
		route._ground = ground
		for piece: Array in pieces:
			var rail: Dictionary = lines[int(piece[0])]
			var pts: PackedVector2Array = rail["points"]
			if bool(piece[1]):
				pts = pts.duplicate()
				pts.reverse()
			for k in pts.size():
				if not route.points.is_empty() and pts[k].distance_to(route.points[route.points.size() - 1]) < 0.01 * m2u:
					continue
				if not route.points.is_empty():
					route.ways.append(rail)
				route.points.append(pts[k])
		if route.points.size() < 2:
			continue
		route.cum.append(0.0)
		for k in range(1, route.points.size()):
			route.cum.append(route.cum[k - 1] + route.points[k].distance_to(route.points[k - 1]))
		route.length_m = route.cum[route.cum.size() - 1] / m2u
		route.closed = _is_closed(route.points, tol)
		BridgeTramDeck.apply(route, data, m2u)
		if include_portals and ground != null:
			_apply_rail_decks(route, data, ground, m2u)
		out.append(route)
	out.sort_custom(func(a: TramRoute, b: TramRoute) -> bool:
		return a.length_m > b.length_m)
	return out

## Populates `route.heights` on heavy-rail bridge segments using RailDecks so
## moving trains cross rail viaducts at exact rail-head elevation.
static func _apply_rail_decks(route: TramRoute, data: LocationData, ground: GroundTruth, m2u: float) -> void:
	var has_bridge := false
	for w in route.ways:
		if bool((w as Dictionary).get("bridge", false)):
			has_bridge = true
			break
	if not has_bridge:
		return
	var surf := RoadBuilder._Surface.new(data, ground)
	var decks := RailDecks.of(data, surf, m2u)
	var ys := route.heights
	if ys.size() != route.points.size():
		ys = PackedFloat32Array()
		ys.resize(route.points.size())
		ys.fill(NAN)
	var i := 0
	while i < route.ways.size():
		if not bool((route.ways[i] as Dictionary).get("bridge", false)):
			i += 1
			continue
		var j := i
		while j + 1 < route.ways.size() and bool((route.ways[j + 1] as Dictionary).get("bridge", false)):
			j += 1
		var seg := PackedVector2Array()
		var ok := true
		for k in range(i, j + 2):
			var p := route.points[k]
			if not surf.inside(p):
				ok = false
				break
			seg.append(p)
		if ok and seg.size() >= 2:
			var half := float((route.ways[i] as Dictionary).get("width_m", 3.3)) * m2u * 0.5
			var deck := RoadBuilder.deck_profile(seg, surf, m2u, half, 0, false)
			if deck.size() == seg.size():
				deck = decks.level(seg, deck)
				for k in seg.size():
					ys[i + k] = deck[k] + RailBuilder.RAIL_HEIGHT_M * m2u
		i = j + 1
	route.heights = ys

## A route over the explicit line `line` (world XZ), `rails` holding the
## rail dict of the segment after each point: for a caller that walks
## the track itself (StationTrains, from a buffer stop back to the first
## switch) instead of joining whole ways. `ys` gives the rail-head
## height at the points on a bridge deck (NAN on the ground).
static func of(line: PackedVector2Array, rails: Array, ground: GroundTruth, m2u: float,
		ys: PackedFloat32Array = PackedFloat32Array()) -> TramRoute:
	var route := TramRoute.new()
	route._m2u = m2u
	route._ground = ground
	route.points = line
	route.ways = rails
	route.heights = ys
	route.cum.append(0.0)
	for k in range(1, line.size()):
		route.cum.append(route.cum[k - 1] + line[k].distance_to(line[k - 1]))
	route.length_m = route.cum[route.cum.size() - 1] / m2u
	return route

## Ends of the tunnel ways `carries` accepts (world XZ units): where
## track dives under. With `skip_portals`, surface station-overbuild portal
## ways do not emit artificial tunnel mouths at station platforms.
static func mouths(data: LocationData, carries: Callable = Callable(),
		skip_portals: bool = false) -> PackedVector2Array:
	var portals := station_portals(data, WorldScale.metres_to_units()) if skip_portals else {}
	var out := PackedVector2Array()
	for r in data.railways:
		if not (r is Dictionary) or not bool((r as Dictionary).get("tunnel", false)):
			continue
		var rail: Dictionary = r
		if portals.has(rail):
			continue
		if carries.is_valid():
			if not bool(carries.call(rail)):
				continue
		elif str(rail.get("class", "")) != "tram":
			continue
		var pts: PackedVector2Array = rail.get("points", PackedVector2Array())
		if pts.size() >= 2:
			out.append(pts[0])
			out.append(pts[pts.size() - 1])
	return out

static func _cell(p: Vector2, tol: float) -> Vector2i:
	return Vector2i(floori(p.x / (tol * 2.0)), floori(p.y / (tol * 2.0)))

## `lines` with one way per rail: longest first, a long stretch of a way
## on the rail of one kept before it (within SAME_RAIL_M, either way round,
## both on a bridge or both not) is cut out, a cut end put on the kept
## way's end where that is close so the line still joins, and a way all on
## it dropped. The rest keep their order; an uncut way is passed on as it is.
static func _distinct(lines: Array, m2u: float) -> Array:
	var order := range(lines.size())
	var lens := PackedFloat32Array()
	for rail: Dictionary in lines:
		lens.append(_polyline_length(rail["points"]))
	order.sort_custom(func(a: int, b: int) -> bool:
		return lens[a] > lens[b] or (lens[a] == lens[b] and a < b))
	var tol := SAME_RAIL_M * m2u
	var cell := 8.0 * m2u
	# Kept segments by cell, as [a, b, on a bridge]; kept way ends.
	var grid := {}
	var tips := PackedVector2Array()
	var kept: Array = []
	kept.resize(lines.size())
	for i: int in order:
		var rail: Dictionary = lines[i]
		var pts: PackedVector2Array = rail["points"]
		var pieces: Array = [pts]
		var bridge := bool(rail.get("bridge", false))
		if not grid.is_empty():
			pieces = _uncovered(pts, bridge, grid, cell, tol, tips, m2u)
		var out: Array = []
		for piece: PackedVector2Array in pieces:
			var r := rail
			if piece != pts:
				r = rail.duplicate()
				r["points"] = piece
			out.append(r)
			tips.append(piece[0])
			tips.append(piece[piece.size() - 1])
			for k in piece.size() - 1:
				var a := piece[k]
				var b := piece[k + 1]
				var lo := Vector2i(floori((minf(a.x, b.x) - tol) / cell), floori((minf(a.y, b.y) - tol) / cell))
				var hi := Vector2i(floori((maxf(a.x, b.x) + tol) / cell), floori((maxf(a.y, b.y) + tol) / cell))
				for cx in range(lo.x, hi.x + 1):
					for cz in range(lo.y, hi.y + 1):
						var key := Vector2i(cx, cz)
						if not grid.has(key):
							grid[key] = []
						(grid[key] as Array).append([a, b, bridge])
		kept[i] = out
	var result: Array = []
	for out: Array in kept:
		result.append_array(out)
	return result

## The stretches of `pts` (a way on a bridge when `bridge`) that stay off
## the kept segments in `grid`: [pts] when no long stretch is on them.
static func _uncovered(pts: PackedVector2Array, bridge: bool, grid: Dictionary, cell: float, tol: float,
		tips: PackedVector2Array, m2u: float) -> Array:
	# A way shorter than a long stretch is a switch's piece, joining lines.
	if _polyline_length(pts) < DUP_RUN_M * m2u:
		return [pts]
	# Samples along the way as [arc length, on a kept rail].
	var marks: Array = []
	var at := 0.0
	for k in pts.size() - 1:
		var a := pts[k]
		var b := pts[k + 1]
		var seg := a.distance_to(b)
		var n := maxi(1, ceili(seg / (DUP_STEP_M * m2u)))
		for j in range(0 if k == 0 else 1, n + 1):
			var p := a.lerp(b, float(j) / float(n))
			var hit := false
			for e: Array in grid.get(Vector2i(floori(p.x / cell), floori(p.y / cell)), []):
				if bool(e[2]) == bridge and p.distance_to(Geometry2D.get_closest_point_to_segment(p, e[0], e[1])) < tol:
					hit = true
					break
			marks.append([at + seg * float(j) / float(n), hit])
		at += seg
	# Arc-length spans to keep: everything but the long covered runs.
	var keep: Array = []
	var from := 0.0
	var k := 0
	while k < marks.size():
		if not bool(marks[k][1]):
			k += 1
			continue
		var j := k
		while j + 1 < marks.size() and bool(marks[j + 1][1]):
			j += 1
		var u0 := float(marks[k][0])
		var u1 := float(marks[j][0])
		if u1 - u0 >= DUP_RUN_M * m2u:
			if u0 > from:
				keep.append(Vector2(from, u0))
			from = u1
		k = j + 1
	if from == 0.0:
		return [pts]
	if at > from:
		keep.append(Vector2(from, at))
	var out: Array = []
	for span: Vector2 in keep:
		if span.y - span.x < DUP_MIN_M * m2u:
			continue
		var piece := _cut(pts, span.x, span.y)
		# A cut end next to a kept way's end takes that node, so they join.
		for e in [0, piece.size() - 1]:
			if (e == 0 and span.x == 0.0) or (e > 0 and span.y == at):
				continue
			for tip in tips:
				# Not onto the twin track's end: the tip lies on this way's line.
				if tip.distance_to(piece[e]) < 2.0 * tol and _off_line(tip, pts) < tol:
					piece[e] = tip
					break
		out.append(piece)
	return out

## The part of the line `pts` between arc lengths `u0` and `u1`.
static func _cut(pts: PackedVector2Array, u0: float, u1: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	var at := 0.0
	for k in pts.size() - 1:
		var seg := pts[k].distance_to(pts[k + 1])
		var next := at + seg
		if next >= u0 and at <= u1:
			var t0 := clampf((u0 - at) / seg, 0.0, 1.0) if seg > 0.0 else 0.0
			var t1 := clampf((u1 - at) / seg, 0.0, 1.0) if seg > 0.0 else 1.0
			for p: Vector2 in [pts[k].lerp(pts[k + 1], t0), pts[k].lerp(pts[k + 1], t1)]:
				if out.is_empty() or out[out.size() - 1] != p:
					out.append(p)
		at = next
	return out

## Distance from `p` to the line `pts` (world units).
static func _off_line(p: Vector2, pts: PackedVector2Array) -> float:
	var best := INF
	for k in pts.size() - 1:
		best = minf(best, p.distance_to(Geometry2D.get_closest_point_to_segment(p, pts[k], pts[k + 1])))
	return best

static func _polyline_length(pts: PackedVector2Array) -> float:
	var total := 0.0
	for k in pts.size() - 1:
		total += pts[k].distance_to(pts[k + 1])
	return total

## The unused way that carries on straightest from `tip` (heading
## `dir`): [way index, joined at its tail end], or [].
static func _continuation(lines: Array, ends: Dictionary, used: Dictionary, tip: Vector2,
		dir: Vector2, tol: float) -> Array:
	var best: Array = []
	var best_dot := cos(deg_to_rad(MAX_TURN_DEG))
	var cell := _cell(tip, tol)
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			for e: Array in ends.get(cell + Vector2i(dx, dz), []):
				if used.has(int(e[0])):
					continue
				var pts: PackedVector2Array = (lines[int(e[0])] as Dictionary)["points"]
				var tail := bool(e[1])
				var at := pts[pts.size() - 1] if tail else pts[0]
				if at.distance_to(tip) > tol:
					continue
				var on := (pts[pts.size() - 2] if tail else pts[1]) - at
				var d := dir.dot(on.normalized())
				if d > best_dot:
					best_dot = d
					best = e
	return best

## Whether `pts` forms a smooth closed loop (at least 3 segments, ends within `tol`,
## and the closing turn no sharper than MAX_TURN_DEG).
static func _is_closed(pts: PackedVector2Array, tol: float) -> bool:
	if pts.size() < 4:
		return false
	var last := pts[pts.size() - 1]
	if pts[0].distance_to(last) > tol:
		return false
	var end_dir := last - pts[pts.size() - 2]
	var start_dir := pts[1] - pts[0]
	if end_dir.length_squared() < 1e-8 or start_dir.length_squared() < 1e-8:
		return false
	return end_dir.normalized().dot(start_dir.normalized()) > cos(deg_to_rad(MAX_TURN_DEG))

## Wraps arc length `u` (world units) on a closed loop, or clamps it on an open route.
func _wrap_u(u: float) -> float:
	var total := cum[cum.size() - 1]
	if closed and total > 0.0:
		return fposmod(u, total)
	return clampf(u, 0.0, total)

## Segment index holding arc length `u` (world units).
func _segment(u: float) -> int:
	var lo := 0
	var hi := cum.size() - 2
	while lo < hi:
		var mid := (lo + hi + 1) / 2
		if cum[mid] <= u:
			lo = mid
		else:
			hi = mid - 1
	return lo

## Point on the line at `s` metres (wrapped on closed loops, clamped otherwise), world XZ.
func xz_at(s: float) -> Vector2:
	var u := _wrap_u(s * _m2u)
	var i := _segment(u)
	var span := cum[i + 1] - cum[i]
	return points[i].lerp(points[i + 1], (u - cum[i]) / span if span > 0.0 else 0.0)

## The rail dict under `s`.
func way_at(s: float) -> Dictionary:
	return ways[_segment(_wrap_u(s * _m2u))]

## Rail-head height over the ground for `rail`, as RailBuilder lays it
## (metres): flush street rails, a cable car's concrete bed, or rails
## standing on ballast.
static func rail_lift_m(rail: Dictionary) -> float:
	if not bool(rail.get("embedded", false)):
		return RailBuilder.BED_LIFT_M + RailBuilder.RAIL_HEIGHT_M
	if bool(rail.get("cable", false)):
		return RoadBuilder.lift_for_layer(RailBuilder.CABLE_BED_LAYER) + RailBuilder.CABLE_RAIL_CLEAR_M
	return RailBuilder.STREET_RAIL_LIFT_M

## Point on the rail heads at `s` metres, world space.
func point_at(s: float) -> Vector3:
	var p := xz_at(s)
	if not heights.is_empty():
		var u := _wrap_u(s * _m2u)
		var i := _segment(u)
		if not is_nan(heights[i]) and not is_nan(heights[i + 1]):
			var span := cum[i + 1] - cum[i]
			return Vector3(p.x, lerpf(heights[i], heights[i + 1], (u - cum[i]) / span if span > 0.0 else 0.0), p.y)
	var y := _ground.height_at_world(p.x, p.y) if _ground != null else 0.0
	return Vector3(p.x, y + rail_lift_m(way_at(s)) * _m2u, p.y)

## Where a wheelset at `s` metres stands: origin on the rail heads, +X
## along the track (pitched with the grade), +Y up. Unscaled; continuous
## in `s`.
func pose_at(s: float) -> Transform3D:
	return _aim(point_at(s - HEADING_M), point_at(s + HEADING_M), point_at(s))

## Basis looking from `back` to `front`, standing at `origin`.
static func _aim(back: Vector3, front: Vector3, origin: Vector3) -> Transform3D:
	var forward := front - back
	if forward.length_squared() < 1e-10:
		forward = Vector3.RIGHT
	forward = forward.normalized()
	var side := forward.cross(Vector3.UP)
	if side.length_squared() < 1e-8:
		side = Vector3.BACK
	side = side.normalized()
	var up := side.cross(forward).normalized()
	return Transform3D(Basis(forward, up, forward.cross(up)), origin)

## One unscaled transform per body section of a train whose middle is at
## `s` metres. Each section is {"at": metres from the train's middle to
## the section's origin, "sup": Vector2(rear, front) support offsets
## along the section's own +X}; its supports are put on the line and
## the body aimed along the chord between them, so articulated sections
## follow a curve and neighbours meet at the joint they share.
func place_train(s: float, sections: Array) -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	for sec: Dictionary in sections:
		var sup: Vector2 = sec["sup"]
		var at := float(sec["at"])
		var rear := point_at(s + at + sup.x)
		var front := point_at(s + at + sup.y)
		var pose := _aim(rear, front, Vector3.ZERO)
		pose.origin = (rear + front) * 0.5 - pose.basis.x * (sup.x + sup.y) * 0.5
		out.append(pose)
	return out

## Arc length (metres) of the point on the route nearest `p` (world XZ)
## and its distance (metres): Vector2(s, distance).
func nearest(p: Vector2) -> Vector2:
	var best := INF
	var best_s := 0.0
	for i in points.size() - 1:
		var q := Geometry2D.get_closest_point_to_segment(p, points[i], points[i + 1])
		var d := p.distance_squared_to(q)
		if d < best:
			best = d
			best_s = cum[i] + points[i].distance_to(q)
	return Vector2(best_s / _m2u, sqrt(best) / _m2u)

## Whether any track between `s0` and `s1` metres is on a bridge.
## Whether any segment between s0 and s1 is a bridge with no deck height
## known (the tram would stand at ground or sea level under it).
func unsupported(s0: float, s1: float) -> bool:
	var i0 := _segment(clampf(s0 * _m2u, 0.0, cum[cum.size() - 1]))
	var i1 := _segment(clampf(s1 * _m2u, 0.0, cum[cum.size() - 1]))
	for i in range(i0, i1 + 1):
		if bool((ways[i] as Dictionary).get("bridge", false)) \
				and (heights.is_empty() or is_nan(heights[i]) or is_nan(heights[i + 1])):
			return true
	return false

func bridged(s0: float, s1: float) -> bool:
	var i0 := _segment(clampf(s0 * _m2u, 0.0, cum[cum.size() - 1]))
	var i1 := _segment(clampf(s1 * _m2u, 0.0, cum[cum.size() - 1]))
	for i in range(i0, i1 + 1):
		if bool((ways[i] as Dictionary).get("bridge", false)):
			return true
	return false
