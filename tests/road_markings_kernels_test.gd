extends SceneTree

## Native road markings kernels:
##   tools/godot_bg.sh --headless --path . --script tests/road_markings_kernels_test.gd
## Compares RoadMarkingsKernels (native/src/road_markings_kernels.*) against
## the GDScript paths for on_road_share, on_road_runs, wide_trim, query_ring,
## and paint_points. Skips, passing, when the library is not built.

func _init() -> void:
	if not ClassDB.class_exists("RoadMarkingsKernels"):
		print("ROAD_MARKINGS_KERNELS SKIP: RoadMarkingsKernels is not loaded (tools/build_native.sh)")
		quit(0)
		return
	var failures: Array[String] = []
	var m := WorldScale.metres_to_units()
	var rng := RandomNumberGenerator.new()
	rng.seed = 42

	var native: Object = ClassDB.instantiate("RoadMarkingsKernels")
	native.call("setup_roads", RoadMarkings.CELL_M * m, RoadMarkings.ON_ROAD_REACH_M * m)

	# Build matching GDScript road grid and native road index.
	var grid := {}
	var aprons_dict := {}
	var apron_rings: Array = []
	for i in 40:
		var a := Vector2(rng.randf_range(-200.0, 200.0), rng.randf_range(-200.0, 200.0)) * m
		var b := a + Vector2(rng.randf_range(-40.0, 40.0), rng.randf_range(-40.0, 40.0)) * m
		var hw := rng.randf_range(2.5, 8.0) * m
		var service := i % 5 == 0
		RoadMarkings._grid_add(grid, a, b, [a, b, hw, service], m)
		native.call("add_segment", a, b, hw, service)
	for i in 6:
		var c := Vector2(rng.randf_range(-150.0, 150.0), rng.randf_range(-150.0, 150.0)) * m
		var r := rng.randf_range(6.0, 14.0) * m
		var ring := PackedVector2Array([
			c + Vector2(-r, -r), c + Vector2(r, -r), c + Vector2(r, r), c + Vector2(-r, r)
		])
		apron_rings.append(ring)
		native.call("add_apron", ring)
	aprons_dict = RoadMarkings._apron_grid(apron_rings, m)

	# 1. on_road_share parity
	for i in 80:
		var p0 := Vector2(rng.randf_range(-200.0, 200.0), rng.randf_range(-200.0, 200.0)) * m
		var p1 := p0 + Vector2(rng.randf_range(-30.0, 30.0), rng.randf_range(-30.0, 30.0)) * m
		var pts := PackedVector2Array([p0, p1])
		var s_val := RoadCrossingClip.on_road_share(pts, grid, m, null)
		var n_val := RoadCrossingClip.on_road_share(pts, grid, m, native)
		if not is_equal_approx(s_val, n_val):
			failures.append("on_road_share[%d]: script=%f native=%f" % [i, s_val, n_val])

	# 2. on_road_runs / pieces parity (with & without wide trim)
	for i in 80:
		var p0 := Vector2(rng.randf_range(-200.0, 200.0), rng.randf_range(-200.0, 200.0)) * m
		var p1 := p0 + Vector2(rng.randf_range(-35.0, 35.0), rng.randf_range(-35.0, 35.0)) * m
		var p2 := p1 + Vector2(rng.randf_range(-15.0, 15.0), rng.randf_range(-15.0, 15.0)) * m
		var pts := PackedVector2Array([p0, p1, p2])
		var w := 9.0 if i % 4 == 0 else 4.0
		var s_pieces := RoadCrossingClip.pieces(pts, grid, aprons_dict, m, w, null)
		var n_pieces := RoadCrossingClip.pieces(pts, grid, aprons_dict, m, w, native)
		if s_pieces.size() != n_pieces.size():
			failures.append("pieces[%d] size: script=%d native=%d" % [i, s_pieces.size(), n_pieces.size()])
			continue
		for k in s_pieces.size():
			var sp: PackedVector2Array = s_pieces[k]
			var np: PackedVector2Array = n_pieces[k]
			if sp.size() != np.size():
				failures.append("pieces[%d][%d] len mismatch" % [i, k])
				continue
			for j in sp.size():
				if sp[j].distance_to(np[j]) > 0.001:
					failures.append("pieces[%d][%d][%d]: script=%s native=%s" % [i, k, j, str(sp[j]), str(np[j])])

	# 3. paint_points parity
	for i in 12:
		var c := Vector2(rng.randf_range(-100.0, 100.0), rng.randf_range(-100.0, 100.0)) * m
		var r := rng.randf_range(5.0, 20.0) * m
		var hull := PackedVector2Array([
			c + Vector2(-r, -r * 0.7), c + Vector2(r * 0.8, -r),
			c + Vector2(r, r * 0.9), c + Vector2(-r * 0.9, r)
		])
		var step := RoadMarkings.PAINT_GRID_M * m
		var n_pts: PackedVector2Array = ClassDB.class_call_static("RoadMarkingsKernels", "paint_points", hull, step)
		var s_pts := hull.duplicate()
		var lo := hull[0]
		var hi := hull[0]
		for p in hull:
			lo = Vector2(minf(lo.x, p.x), minf(lo.y, p.y))
			hi = Vector2(maxf(hi.x, p.x), maxf(hi.y, p.y))
		var x := lo.x
		while x <= hi.x:
			var z := lo.y
			while z <= hi.y:
				if Geometry2D.is_point_in_polygon(Vector2(x, z), hull):
					s_pts.append(Vector2(x, z))
				z += step
			x += step
		if s_pts.size() != n_pts.size():
			failures.append("paint_points[%d] size: script=%d native=%d" % [i, s_pts.size(), n_pts.size()])

	# 4. query_ring parity
	var chains: Array = []
	for i in 30:
		var c := Vector2(rng.randf_range(-80.0, 80.0), rng.randf_range(-80.0, 80.0)) * m
		var a := c + Vector2(rng.randf_range(-12.0, 12.0), rng.randf_range(-12.0, 12.0)) * m
		var b := c + Vector2(rng.randf_range(-12.0, 12.0), rng.randf_range(-12.0, 12.0)) * m
		var lo := Vector2(minf(a.x, b.x), minf(a.y, b.y))
		var hi := Vector2(maxf(a.x, b.x), maxf(a.y, b.y))
		chains.append({"segs": [[a, b]], "lo": lo, "hi": hi, "scramble": false})
	native.call("setup_chains", chains, RoadMarkings.RING_REACH_M * m)
	for i in 30:
		var centre := Vector2(rng.randf_range(-80.0, 80.0), rng.randf_range(-80.0, 80.0)) * m
		var s_ring := RoadMarkings._ring(chains, centre, m)
		var n_ring := RoadMarkings._ring_native(chains, centre, m, native)
		if (s_ring["ring"] as Array).size() != (n_ring["ring"] as Array).size() \
				or (s_ring["diagonals"] as Array).size() != (n_ring["diagonals"] as Array).size():
			failures.append("query_ring[%d]: script=(%d,%d) native=(%d,%d)" % [
				i, (s_ring["ring"] as Array).size(), (s_ring["diagonals"] as Array).size(),
				(n_ring["ring"] as Array).size(), (n_ring["diagonals"] as Array).size()])

	if failures.is_empty():
		print("ROAD_MARKINGS_KERNELS PASS")
		quit(0)
	else:
		for f in failures.slice(0, 10):
			printerr("FAIL: ", f)
		printerr("ROAD_MARKINGS_KERNELS FAIL (%d)" % failures.size())
		quit(1)
