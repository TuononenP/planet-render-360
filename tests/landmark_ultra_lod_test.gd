extends SceneTree

## Headless: godot --headless --script tests/landmark_ultra_lod_test.gd
## Desktop Ultra's denser landmark LOD0 (LandmarkMesh.lathe under
## MaterialLibrary.hi_res): round forms take twice the segments, faceted
## ones keep their sides, and the model's bounds (true height and
## footprint) do not move.

func _init() -> void:
	var failures: Array[String] = []
	var tris := {}
	var boxes := {}
	for hi in [false, true]:
		MaterialLibrary.hi_res = hi
		var hero := LandmarkBuilder.build("salute")
		var n := 0
		for mi in LandmarkBuilder.parts(hero):
			for s in mi.mesh.get_surface_count():
				n += (mi.mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		tris[hi] = n
		boxes[hi] = LandmarkLights.local_aabb(hero)
		hero.free()
	MaterialLibrary.hi_res = false
	if int(tris[true]) <= int(tris[false]):
		failures.append("Ultra's Salute should carry denser domes: %d vs %d vertices" % [tris[true], tris[false]])
	var a: AABB = boxes[false]
	var b: AABB = boxes[true]
	if absf(a.size.y - b.size.y) > 0.05 or absf(a.size.x - b.size.x) > a.size.x * 0.02 \
			or absf(a.size.z - b.size.z) > a.size.z * 0.02:
		failures.append("denser LOD0 must keep the true bounds: %s vs %s" % [a.size, b.size])
	# Direct probe: a round lathe form takes twice the segments on Ultra,
	# whatever share of the whole Salute model its domes are.
	var probe_counts := {}
	for hi2 in [false, true]:
		MaterialLibrary.hi_res = hi2
		var lm2 := LandmarkMesh.new()
		lm2.use("K", StandardMaterial3D.new())
		lm2.lathe("K", Vector3.ZERO, PackedVector2Array([Vector2(2.0, 0.0), Vector2(1.5, 2.0), Vector2(0.2, 3.0)]), 20)
		var holder2 := Node3D.new()
		var parts2 := lm2.commit(holder2)
		var nv := 0
		for mi2 in parts2:
			nv += ((mi2 as MeshInstance3D).mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		probe_counts[hi2] = nv
		holder2.free()
	MaterialLibrary.hi_res = false
	if int(probe_counts[true]) < int(probe_counts[false]) * 1.8:
		failures.append("a round lathe should about double on Ultra: %d vs %d vertices" % [probe_counts[true], probe_counts[false]])
	var lm := LandmarkMesh.new()
	lm.use("K", StandardMaterial3D.new())
	MaterialLibrary.hi_res = true
	lm.spire("K", Vector3.ZERO, 2.0, 10.0)
	MaterialLibrary.hi_res = false
	var probe := Node3D.new()
	var mis := lm.commit(probe)
	# A 4-sided spire: 4 faces either way (the lathe's faceted path).
	if (mis[0].mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() > 40:
		failures.append("a square spire must keep its four sides on Ultra")
	probe.free()
	if failures.is_empty():
		print("LANDMARK ULTRA LOD OK: %d -> %d Salute vertices, bounds kept, faceted forms untouched" % [tris[false], tris[true]])
		quit(0)
	else:
		for f in failures:
			printerr("LANDMARK ULTRA LOD FAIL: ", f)
		quit(1)
