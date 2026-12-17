extends SceneTree

## Headless: godot --headless --script tests/street_furniture_test.gd
## Street furniture (StreetFurniture, desktop Ultra): OSM nodes parse to
## kinds; a signal node gets a pole on each kerb, a stop moves to its own
## kerb, a bench in the road moves out and faces the street; the kit is
## regional; with nothing mapped a sparse fill adds bins (not in Japan)
## and signals where main roads meet; every mesh builds with lit lenses.

func _init() -> void:
	_run()

func _data() -> LocationData:
	var d := LocationData.new()
	RenderSettings.apply_preset(d, RenderSettings.Preset.ULTRA)
	d.heights.resize(d.grid_size * d.grid_size)
	d.heights.fill(3.0)
	d.water_level = -3.0
	d.roads = [
		{"class": "primary", "width_m": 10.0, "points": PackedVector2Array([Vector2(-200, 0), Vector2(0, 0), Vector2(200, 0)])},
		{"class": "secondary", "width_m": 8.0, "points": PackedVector2Array([Vector2(0, -200), Vector2(0, 0), Vector2(0, 200)])},
	]
	return d

func _run() -> void:
	var failures: Array[String] = ["sentinel: the run did not finish (script error?)"]
	var m := WorldScale.metres_to_units()
	# Parser kinds.
	var kinds := {
		"bench": {"amenity": "bench"}, "bin": {"amenity": "waste_basket"},
		"signals": {"highway": "traffic_signals"}, "bus_stop": {"highway": "bus_stop"},
		"bollard": {"barrier": "bollard"}, "subway_entrance": {"railway": "subway_entrance"},
		"": {"amenity": "cafe"},
	}
	for k in kinds:
		if OsmParser.furniture_kind(kinds[k]) != k:
			failures.append("tags %s should parse as '%s'" % [kinds[k], k])
	var d := _data()
	var roads := StreetFurniture.RoadIndex.new(d, m, 400.0 * m)
	# A signal node on the primary 60 m east: two poles, one per kerb.
	var sig := StreetFurniture.spots({"x": 60.0 * m, "z": 0.0, "kind": "signals"}, roads, "europe", m)
	if sig.size() != 2 or absf(absf((sig[0][0] as Vector2).y) - 5.6 * m) > 0.01 * m \
			or signf((sig[0][0] as Vector2).y) == signf((sig[1][0] as Vector2).y):
		failures.append("a signal node should get a pole 0.6 m out on each kerb: %s" % [sig])
	if not str(sig[0][2]).begins_with("signals_post_"):
		failures.append("European signals are post-mounted, got %s" % sig[0][2])
	# A stop mapped just south of the road's axis: its own (south, +z) kerb.
	var stop := StreetFurniture.spots({"x": 100.0 * m, "z": 1.0 * m, "kind": "bus_stop", "shelter": true}, roads, "europe", m)
	if stop.size() != 1 or (stop[0][0] as Vector2).y < 5.6 * m or str(stop[0][2]) != "shelter":
		failures.append("a stop should stand on its own kerb as a shelter: %s" % [stop])
	# A bench mapped in the carriageway moves out and faces the road.
	var bench := StreetFurniture.spots({"x": -80.0 * m, "z": -2.0 * m, "kind": "bench"}, roads, "europe", m)
	var bp: Vector2 = bench[0][0]
	var bf: Vector2 = bench[0][1]
	if bp.y > -5.5 * m or bf.y <= 0.0:
		failures.append("a bench in the road should move to the kerb and face it: %s" % [bench])
	# Regional kit.
	for c in [["north_america", "US", "signals", "signals_na"], ["japan", "JP", "signals", "signals_jp"],
			["west_europe_brick", "GB", "bin", "bin_black"], ["west_europe_brick", "NL", "bollard", "bollard_red"],
			["france", "FR", "bin", "bin_post"], ["north_america", "US", "bin", "bin_drum"]]:
		var got := StreetFurniture.mesh_key(c[2], StreetFurniture.furniture_family(c[0], c[1]))
		if got != c[3]:
			failures.append("%s %s should be %s, got %s" % [c[1], c[2], c[3], got])
	if StreetFurniture.furniture_family("stockholm", "SE") != "nordic_se":
		failures.append("Sweden should use its Nordic stop kit")
	var sl := StreetFurniture.spots({"x": 100.0 * m, "z": 1.0 * m, "kind": "bus_stop"}, roads, "nordic_se", m)
	if sl.is_empty() or str(sl[0][2]) != "stop_sl":
		failures.append("a Swedish bus stop should use the SL stop sign")
	if StreetFurniture.furniture_family("north_america", "US", "new_york") != "nyc" \
			or StreetFurniture.mesh_key("bin", "nyc") != "bin_nyc":
		failures.append("New York should use its wire-basket furniture kit")
	var entrance := StreetFurniture.spots({"x": 50.0 * m, "z": 6.0 * m, "kind": "subway_entrance"}, roads, "nyc", m)
	if entrance.size() != 1 or str(entrance[0][2]) != "subway_entrance":
		failures.append("a mapped subway entrance should place one stair kiosk")
	# Fill: bins along lit streets, signals where the two main roads meet.
	var fill := StreetFurniture.fill(d, roads, "europe", m)
	var bins := fill.filter(func(it: Dictionary) -> bool: return it["kind"] == "bin").size()
	var sigs := fill.filter(func(it: Dictionary) -> bool: return it["kind"] == "signals").size()
	if bins < 8 or sigs != 1:
		failures.append("fill: %d bins along 800 m of street, %d signals at the crossing" % [bins, sigs])
	if StreetFurniture.fill(d, roads, "japan", m).any(func(it: Dictionary) -> bool: return it["kind"] == "bin"):
		failures.append("Japanese streets get no fill bins")
	# A main road split into two ways is no junction; a T is one. A paved
	# square's outline takes no bins.
	var split := _data()
	split.roads = [
		{"class": "primary", "width_m": 10.0, "points": PackedVector2Array([Vector2(-200, 0), Vector2(0, 0)])},
		{"class": "primary", "width_m": 10.0, "points": PackedVector2Array([Vector2(0, 0), Vector2(200, 5)])},
	]
	var split_roads := StreetFurniture.RoadIndex.new(split, m, 425.0 * m, Vector2.ZERO)
	if StreetFurniture.fill(split, split_roads, "europe", m).any(func(it: Dictionary) -> bool: return it["kind"] == "signals"):
		failures.append("fill: no signals where a main road is merely split into two ways")
	split.roads.append({"class": "secondary", "width_m": 8.0, "points": PackedVector2Array([Vector2(0, 0), Vector2(0, 200)])})
	if StreetFurniture.fill(split, split_roads, "europe", m).filter(func(it: Dictionary) -> bool: return it["kind"] == "signals").size() != 1:
		failures.append("fill: signals where a main road meets a T")
	(split.roads[1] as Dictionary)["bridge"] = true
	if StreetFurniture.fill(split, split_roads, "europe", m).filter(func(it: Dictionary) -> bool: return it["kind"] == "signals").size() != 1:
		failures.append("fill: a T at a bridge head keeps its signals")
	var promenade := OsmTags._area_entry({"highway": "pedestrian", "area": "yes"}, "pedestrian",
		PackedVector2Array([Vector2(0, 3), Vector2(10, 3), Vector2(10, 20), Vector2(0, 20)]), [])
	if ShoreRailings._index([promenade], Vector2.ZERO, 1.0, false).is_empty():
		failures.append("a waterfront square's edge is a walk a railing can follow")
	split.roads = [OsmTags._area_entry({"highway": "pedestrian", "area": "yes"}, "pedestrian",
		PackedVector2Array([Vector2(-150, -150), Vector2(150, -150), Vector2(150, 150), Vector2(-150, 150)]), [])]
	if not StreetFurniture.fill(split, split_roads, "europe", m).is_empty():
		failures.append("fill: no bins along a paved square's outline")
	# An offset preset eye must dress nearby roads even when they are far from the origin.
	var offset := _data()
	offset.latitude = 40.7060
	offset.longitude = -74.0040
	offset.view = PresetViews.for_pin(offset.latitude, offset.longitude)
	var eye := View360.spawn_xz(offset)
	offset.roads = [{"class": "primary", "width_m": 10.0, "points": PackedVector2Array([eye + Vector2(-100, 0), eye + Vector2(100, 0)])}]
	var offset_roads := StreetFurniture.RoadIndex.new(offset, m, 425.0 * m, eye)
	if offset_roads.nearest(eye, 10.0 * m).is_empty() or StreetFurniture.fill(offset, offset_roads, "na", m).is_empty():
		failures.append("offset eye should index and populate nearby streets")
	# A coastal railing needs a parallel landward paved path and no mapped barrier.
	var shore := {"a": Vector2(0, 0), "b": Vector2(10, 0), "land": Vector2(0, 1)}
	var walk := [[Vector2(0, 5), Vector2(10, 5), 2.0]]
	var fence := [[Vector2(0, 1), Vector2(10, 1), 0.0]]
	if not ShoreRailings.eligible(shore, walk, [], 1.0) \
			or ShoreRailings.eligible(shore, walk, fence, 1.0) \
			or ShoreRailings.eligible(shore, [[Vector2(5, -5), Vector2(5, 5), 2.0]], [], 1.0) \
			or ShoreRailings.eligible(shore, [[Vector2(0, -5), Vector2(10, -5), 2.0]], [], 1.0):
		failures.append("waterfront rail requires a parallel landward path and no mapped barrier")
	# A walk point inside a water domain must not trigger a railing over water.
	var wd := _data()
	wd.land_polygons = [{"class": "water", "tidal": true, "points": PackedVector2Array([
		Vector2(-20, 2), Vector2(30, 2), Vector2(30, 20), Vector2(-20, 20)]), "holes": []}]
	var wet_domains := ShoreDomains.new(wd, Rect2(-50, -50, 100, 100))
	if ShoreRailings.eligible(shore, walk, [], 1.0, wet_domains):
		failures.append("waterfront rail must ignore walks whose closest point lies in water")
	# A guardrail along a quay must stop where a bridge lands, never blocking the roadway.
	var span := [[Vector2(100, 0), {"span_m": 200.0, "yaw_deg": 0.0, "deck_width_m": 24.0, "clear_m": 24.0}]]
	if not ShoreRailings.on_bridge(Vector2(0, -4), Vector2(0, 4), span, [], 1.0) \
			or ShoreRailings.on_bridge(Vector2(0, 30), Vector2(0, 40), span, [], 1.0) \
			or not ShoreRailings.on_bridge(Vector2(0, -3), Vector2(0, 3), [], [[Vector2(0, 0), Vector2(80, 0), 10.0]], 1.0):
		failures.append("waterfront rail must yield where a registry or OSM bridge crosses the bank")
	# Every mesh builds; a lit lens glows.
	for key in ["bench_wood", "bench_park", "bench_stone", "bin_post", "bin_drum", "bin_black", "bollard_black",
			"bollard_red", "bin_nyc", "subway_entrance", "signals_post_r", "signals_na_g", "signals_jp_r", "shelter", "stop_pole", "stop_hsl", "stop_sl", "stop_tram"]:
		var mesh := StreetFurniture.mesh(key)
		if mesh.get_surface_count() == 0:
			failures.append("%s should build a mesh" % key)
		if key.begins_with("signals") or key == "subway_entrance":
			var glows := false
			for s in mesh.get_surface_count():
				var mat := mesh.surface_get_material(s) as StandardMaterial3D
				glows = glows or (mat != null and mat.emission_enabled and mat.emission_energy_multiplier > 0.0)
			if not glows:
				failures.append("%s should have a lit lens" % key)
	# Stair globes are diffused lamps, rather than the saturated traffic lenses.
	var subway := StreetFurniture.mesh("subway_entrance")
	var globes := 0
	var globe_bottom := INF
	var iron_top := -INF
	for s in subway.get_surface_count():
		var mat := subway.surface_get_material(s) as StandardMaterial3D
		if mat != null and mat.emission_enabled:
			globes += 1
			for vertex in subway.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]:
				globe_bottom = minf(globe_bottom, vertex.y)
			if mat.emission_energy_multiplier > 0.5:
				failures.append("subway globe emission should retain its diffuser colour in daylight")
		elif subway.surface_get_material(s) is ShaderMaterial \
				and float((subway.surface_get_material(s) as ShaderMaterial).get_shader_parameter("base_metallic")) > 0.4:
			for vertex in subway.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]:
				iron_top = maxf(iron_top, vertex.y)
	if globes != 2:
		failures.append("subway globes should have separate white and green hemispheres")
	if iron_top < globe_bottom:
		failures.append("subway lamps must be supported by the entrance posts")
	# A signal at the crossing: its poles stand at the corners, never in the
	# crossing road's lanes; a bench beside a bridge is not put under it.
	var crossing := _data()
	var cg_heights := PackedFloat32Array()
	cg_heights.resize(crossing.grid_size * crossing.grid_size)
	cg_heights.fill(3.0)
	crossing.heights = cg_heights
	crossing.water_level = -3.0
	var cmask := VegetationMask.new(crossing, GroundTruth.new(crossing))
	var croads := StreetFurniture.RoadIndex.new(crossing, m, 400.0 * m)
	for spot: Array in StreetFurniture.spots({"x": 0.0, "z": 0.0, "kind": "signals"}, croads, "europe", m):
		var at := StreetFurniture._clear_of_lanes(spot[0], spot[1], true, cmask, m)
		if at.x == INF or cmask.blocked(at.x, at.y, VegetationMask.ROAD, 0.0) \
				or at.distance_to(spot[0]) > float(StreetFurniture.SLIDE_M) * m:
			failures.append("a crossing's signal pole should slide clear of the lanes: %s -> %s" % [spot[0], at])
	crossing.roads.append({"class": "primary", "width_m": 10.0, "bridge": true,
		"points": PackedVector2Array([Vector2(-150, 100) * m, Vector2(150, 100) * m])})
	croads = StreetFurniture.RoadIndex.new(crossing, m, 400.0 * m)
	if not StreetFurniture.spots({"x": 60.0 * m, "z": 104.0 * m, "kind": "bench"}, croads, "europe", m).is_empty():
		failures.append("a bench on a bridge should not stand on the ground under it")
	var tram := StreetFurniture.spots({"x": 100.0 * m, "z": 1.0 * m, "kind": "tram_stop"}, roads, "nordic", m)
	if tram.size() != 1 or str(tram[0][2]) != "stop_tram" or (tram[0][0] as Vector2).y < 5.5 * m:
		failures.append("a Finnish tram stop should get a pole on its own kerb: %s" % [tram])
	_park_benches(failures, m)
	failures.erase(failures[0])
	if failures.is_empty():
		print("STREET FURNITURE OK: OSM kinds, kerb placement, regional kit, sparse fill, meshes")
		quit(0)
	else:
		for f in failures:
			printerr("STREET FURNITURE FAIL: ", f)
		quit(1)

## Finnish park benches: along a gravel footway in a park, alternate sides,
## facing the path, clear of a mapped bench; none on a footway outside green
## cover or on a paved one; Finland's own mapped benches use the park bench.
func _park_benches(failures: Array[String], m: float) -> void:
	if StreetFurniture.mesh_key("bench", "nordic") != "bench_park" or StreetFurniture.mesh_key("bench", "europe") != "bench_wood":
		failures.append("Finland's benches should be the red-brown park bench, others unchanged")
	var d := _data()
	d.country = "FI"
	d.roads = [
		{"class": "footway", "surface": "compacted", "width_m": 2.0, "lit": true,
			"points": PackedVector2Array([Vector2(-80, 0), Vector2(80, 0)])},
		{"class": "footway", "surface": "paving_stones", "width_m": 2.0,
			"points": PackedVector2Array([Vector2(-80, 20), Vector2(80, 20)])},
		{"class": "footway", "surface": "compacted", "width_m": 2.0,
			"points": PackedVector2Array([Vector2(-80, 90), Vector2(80, 90)])},
	]
	d.land_polygons = [{"class": "grass", "holes": [], "points": PackedVector2Array([
		Vector2(-90, -30), Vector2(90, -30), Vector2(90, 40), Vector2(-90, 40)])}]
	var mask := VegetationMask.new(d, GroundTruth.new(d))
	var mapped := [{"x": 0.0, "z": 1.5, "kind": "bench"}]
	var spots := StreetFurniture.park_spots(d, mask, mapped, Vector2.ZERO, m)
	if spots.size() < 6 or spots.size() > 10:
		failures.append("a 160 m park walk should get about 8 benches, got %d" % spots.size())
	var sides := {}
	for sp: Array in spots:
		var at: Vector2 = sp[0]
		if absf(at.y) < 1.2 * m or absf(at.y) > 2.0 * m or str(sp[2]) != "bench_park":
			failures.append("a park bench stands just off the path: %s" % [sp])
		if at.distance_to(Vector2(0, 1.5)) < StreetFurniture.PARK_BENCH_CLEAR_M * m:
			failures.append("no park bench within %.0f m of a mapped one: %s" % [StreetFurniture.PARK_BENCH_CLEAR_M, at])
		if (sp[1] as Vector2).y * at.y >= 0.0:
			failures.append("a park bench faces the path: %s" % [sp])
		sides[signf(at.y)] = true
	if sides.size() != 2:
		failures.append("park benches alternate sides of the path")

