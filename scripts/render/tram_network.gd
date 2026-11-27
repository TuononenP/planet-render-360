class_name TramNetwork
extends RefCounted

## Connects open-ended TramRoutes at switches and junctions so trams continue
## seamlessly onto the next track instead of vanishing mid-city and popping
## back in elsewhere.
##
## * Merge link: a route's exit end lies within SWITCH_JOIN_M of another route
##   at a smooth turn (within SWITCH_TURN_DEG) into that route's travel direction.
## * Diverge link: a route passes within SWITCH_JOIN_M of another route's entry
##   end at a smooth turn, letting trams branch onto it so branches stay fed.
## * Seamless crossing: while an articulated tram straddles a switch, each
##   section's supports are sampled on the old or new route according to which
##   side of the switch they lie on, eliminating any visual jump at handoff.

const SWITCH_JOIN_M := 2.5
const SWITCH_TURN_DEG := 75.0
## Minimum remaining open distance (m) on the target route ahead of a merge point.
const MIN_TARGET_RUN_M := 30.0
## Probability that a tram passing a clear diverging switch takes the branch.
const DIVERGE_CHANCE := 0.35

## Route -> {"to": TramRoute, "to_s": float, "to_dir": float, "from_s": float}
var merges: Dictionary = {}
## Route -> Array[{"at_s": float, "to": TramRoute, "to_s": float, "to_dir": float}]
var diverges: Dictionary = {}
## Route -> Dictionary of route-level metadata (lo, hi, dir, stops, signals, zones,
## closed_full, exit_kind, entry_kind, deck_mid) shared by any tram entering it.
var route_meta: Dictionary = {}

## Builds the transition graph from the adopted tram dicts (kind == "tram").
static func build(trams: Array) -> TramNetwork:
	var net := TramNetwork.new()
	var routes: Array[TramRoute] = []
	for t: Dictionary in trams:
		if str(t.get("kind", "tram")) != "tram":
			continue
		var r: TramRoute = t["route"]
		if not net.route_meta.has(r):
			routes.append(r)
			net.route_meta[r] = {
				"lo": float(t["lo"]), "hi": float(t["hi"]), "dir": float(t["dir"]),
				"stops": t["stops"], "signals": t["signals"], "zones": t["zones"],
				"closed_full": bool(t.get("closed_full", false)),
				"exit_kind": str(t.get("exit_kind", "edge")),
				"entry_kind": str(t.get("entry_kind", "edge")),
				"deck_mid": float(t["deck_mid"]),
			}
		else:
			# Widen route_meta span to the union of spans on this route (different
			# tram lengths only differ by a couple of metres at the ends).
			var m: Dictionary = net.route_meta[r]
			m["lo"] = minf(float(m["lo"]), float(t["lo"]))
			m["hi"] = maxf(float(m["hi"]), float(t["hi"]))
	var min_dot := cos(deg_to_rad(SWITCH_TURN_DEG))
	# 1. Merge links: route exit end -> another route.
	for r: TramRoute in routes:
		var rm: Dictionary = net.route_meta[r]
		if bool(rm["closed_full"]) or not is_nan(float(rm["deck_mid"])):
			continue
		var r_dir := float(rm["dir"])
		var exit_s := r.length_m if r_dir > 0.0 else 0.0
		var span_end := float(rm["hi"]) if r_dir > 0.0 else float(rm["lo"])
		# Only link if the route's allowed run actually reaches its geometric end
		# (not stopped early by a tunnel mouth or unsupported bridge).
		if absf(span_end - exit_s) > 25.0:
			continue
		var tip := r.xz_at(exit_s)
		var exit_tan := _end_tangent(r, exit_s, r_dir, true)
		if exit_tan == Vector2.ZERO:
			continue
		var best_dot := min_dot
		var best := {}
		for o: TramRoute in routes:
			if o == r:
				continue
			var om: Dictionary = net.route_meta[o]
			if not is_nan(float(om["deck_mid"])):
				continue
			var near := o.nearest(tip)
			if near.y > SWITCH_JOIN_M:
				continue
			var o_dir := float(om["dir"])
			if not bool(om["closed_full"]):
				var o_lo := float(om["lo"])
				var o_hi := float(om["hi"])
				var rem := (o_hi - near.x) if o_dir > 0.0 else (near.x - o_lo)
				if rem < MIN_TARGET_RUN_M or near.x < o_lo - 20.0 or near.x > o_hi + 20.0:
					continue
			var o_tan := _tangent_at(o, near.x, o_dir)
			var d := exit_tan.dot(o_tan)
			if d > best_dot:
				best_dot = d
				best = {"to": o, "to_s": near.x, "to_dir": o_dir, "from_s": exit_s}
		if not best.is_empty():
			net.merges[r] = best
			rm["exit_kind"] = "switch"
	# 2. Diverge links: another route passing a route's entry end.
	for b: TramRoute in routes:
		var bm: Dictionary = net.route_meta[b]
		if bool(bm["closed_full"]) or not is_nan(float(bm["deck_mid"])):
			continue
		var b_dir := float(bm["dir"])
		var entry_s := 0.0 if b_dir > 0.0 else b.length_m
		var span_start := float(bm["lo"]) if b_dir > 0.0 else float(bm["hi"])
		if absf(span_start - entry_s) > 25.0:
			continue
		var tip := b.xz_at(entry_s)
		var entry_tan := _end_tangent(b, entry_s, b_dir, false)
		if entry_tan == Vector2.ZERO:
			continue
		var best_dot := min_dot
		var best_m: TramRoute = null
		var best_s := 0.0
		for m: TramRoute in routes:
			if m == b:
				continue
			var mm: Dictionary = net.route_meta[m]
			if not is_nan(float(mm["deck_mid"])):
				continue
			var near := m.nearest(tip)
			if near.y > SWITCH_JOIN_M:
				continue
			var m_dir := float(mm["dir"])
			if not bool(mm["closed_full"]):
				var m_lo := float(mm["lo"])
				var m_hi := float(mm["hi"])
				# Must lie inside m's traversable run (not past its ends).
				if near.x < m_lo + 5.0 or near.x > m_hi - 5.0:
					continue
			var m_tan := _tangent_at(m, near.x, m_dir)
			var d := m_tan.dot(entry_tan)
			if d > best_dot:
				best_dot = d
				best_m = m
				best_s = near.x
		if best_m != null:
			if not net.diverges.has(best_m):
				net.diverges[best_m] = []
			(net.diverges[best_m] as Array).append({
				"at_s": best_s, "to": b, "to_s": entry_s, "to_dir": b_dir,
			})
			bm["entry_kind"] = "switch"
	return net

## Updates each tram's exit_kind / entry_kind from the built network.
func apply_kinds(trams: Array) -> void:
	for t: Dictionary in trams:
		if str(t.get("kind", "tram")) != "tram":
			continue
		var r: TramRoute = t["route"]
		if route_meta.has(r):
			var m: Dictionary = route_meta[r]
			t["exit_kind"] = str(m["exit_kind"])
			t["entry_kind"] = str(m["entry_kind"])

## Returns the merge transition dict for `route`, or {} when none exists.
func merge_of(route: TramRoute) -> Dictionary:
	return merges.get(route, {})

## Returns the diverge transition list for `route`, or [] when none exist.
func diverges_of(route: TramRoute) -> Array:
	return diverges.get(route, [])

## Checks whether `to_route` is clear around `to_s` (heading `to_dir`) for a tram
## of `length` metres to merge/diverge onto it without overlapping another tram.
static func target_clear(tram: Dictionary, to_route: TramRoute, to_s: float, to_dir: float,
		obstacles: Array, follow_m: float) -> bool:
	var half := float(tram["length"]) * 0.5
	var closed := to_route.closed
	var total := to_route.length_m
	for o: Dictionary in obstacles:
		if o == tram or bool(o["hidden"]):
			continue
		var o_s := NAN
		if o["route"] == to_route:
			o_s = float(o["s"])
		elif o.get("trans") != null and (o["trans"] as Dictionary)["to"] == to_route:
			var tr: Dictionary = o["trans"]
			var over := (float(o["s"]) - float(tr["from_s"])) * float(o["dir"])
			o_s = float(tr["to_s"]) + float(tr["to_dir"]) * over
		if is_nan(o_s):
			continue
		var ds := (o_s - to_s) * to_dir
		if closed and total > 0.0:
			ds = fposmod(ds + total * 0.5, total) - total * 0.5
		var need := half + float(o["length"]) * 0.5 + follow_m
		# Block if another tram overlaps the switch or sits right ahead of it.
		if ds > -need * 0.8 and ds < need + 12.0:
			return false
	return true

## Samples a world point on rail heads during a switch transition: arc lengths
## behind `from_s` (in `from_dir`) stay on `from_route`, those ahead move onto
## `to_route` starting at `to_s` in `to_dir`.
static func transition_point(from_route: TramRoute, from_dir: float, trans: Dictionary, u: float) -> Vector3:
	var from_s := float(trans["from_s"])
	var past := (u - from_s) * from_dir
	if past <= 0.0:
		return from_route.point_at(u)
	var to_route: TramRoute = trans["to"]
	return to_route.point_at(float(trans["to_s"]) + float(trans["to_dir"]) * past)

## Places every articulated section of a tram currently straddling a switch.
static func place_transition(from_route: TramRoute, from_dir: float, s: float,
		sections: Array, trans: Dictionary) -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	for sec: Dictionary in sections:
		var sup: Vector2 = sec["sup"]
		var at := float(sec["at"])
		var rear := transition_point(from_route, from_dir, trans, s + at + sup.x)
		var front := transition_point(from_route, from_dir, trans, s + at + sup.y)
		var pose := TramRoute._aim(rear, front, Vector3.ZERO)
		pose.origin = (rear + front) * 0.5 - pose.basis.x * (sup.x + sup.y) * 0.5
		out.append(pose)
	return out

## World XZ of the tram's centre during a switch transition.
static func transition_xz(from_route: TramRoute, from_dir: float, trans: Dictionary, s: float) -> Vector2:
	var p := transition_point(from_route, from_dir, trans, s)
	return Vector2(p.x, p.z)

## Tangent pointing in `dir` at an open end (`exit_end` = true at exit, false at entry).
static func _end_tangent(route: TramRoute, end_s: float, dir: float, exit_end: bool) -> Vector2:
	var step := minf(3.0, route.length_m * 0.25)
	if step < 0.1:
		return Vector2.ZERO
	var a: Vector2
	var b: Vector2
	if exit_end:
		a = route.xz_at(clampf(end_s - dir * step, 0.0, route.length_m))
		b = route.xz_at(end_s)
	else:
		a = route.xz_at(end_s)
		b = route.xz_at(clampf(end_s + dir * step, 0.0, route.length_m))
	var v := b - a
	return v.normalized() if v.length_squared() > 1e-8 else Vector2.ZERO

## Travel tangent of `route` at `s` heading `dir`.
static func _tangent_at(route: TramRoute, s: float, dir: float) -> Vector2:
	var step := minf(2.0, route.length_m * 0.25)
	var a := route.xz_at(s - dir * step)
	var b := route.xz_at(s + dir * step)
	var v := b - a
	return v.normalized() if v.length_squared() > 1e-8 else Vector2.ZERO
