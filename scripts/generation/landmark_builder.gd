class_name LandmarkBuilder
extends RefCounted

## On-the-fly landmark models (no downloaded assets). Every registry
## type from LocationData.landmarks() and every OSM archetype is built
## in TRUE METRES under a "Model" child whose single uniform scale is
## WorldScale.metres_to_units() (0.25 under the T1.2 equivalence flag,
## 1.0 after the metre cutover), so the models need no change at the
## cutover and the placement code (TerrainBuilder._landmark, T5.2) can
## position/scale the root freely. Geometry is merged per material per
## part (LandmarkMesh) with calibrated photographic PBR materials
## (LandmarkMaterials); each complex landmark lives in its own class.
## Root sits at ground level (y=0).

const ARCHETYPES := ["church", "cathedral", "castle", "lighthouse", "stadium",
	"mosque", "temple", "windmill", "tower", "big_wheel", "station"]
const TEMPLATE_CACHE_MAX := 32

static var _template_cache: Dictionary = {}
static var _template_order: Array[String] = []
static var _template_mutex := Mutex.new()

static func clear_cache() -> void:
	_template_mutex.lock()
	for k in _template_cache:
		var n: Variant = _template_cache[k]
		if n is Node and is_instance_valid(n):
			(n as Node).free()
	_template_cache.clear()
	_template_order.clear()
	_template_mutex.unlock()

## Region batches of bespoke landmarks, tried in order for a type the
## core match above does not know (LandmarkSet*.build returns false for
## a type it does not own).
static func region_sets() -> Array[Callable]:
	return LandmarkRegistries.sets()

## Builds `type` from the first region set that owns it.
static func build_bespoke(model: Node3D, type: String) -> bool:
	for set_build in region_sets():
		if set_build.call(model, type):
			return true
	return false

## True when `type` has a hand-built model (not the archetype fallback).
static func is_bespoke(type: String) -> bool:
	var probe := Node3D.new()
	var ok := build_bespoke(probe, type)
	probe.free()
	return ok

## The metre-space child every landmark model is built under.
static func model_root(root: Node3D) -> Node3D:
	var model := Node3D.new()
	model.name = "Model"
	model.scale = Vector3.ONE * WorldScale.metres_to_units()
	root.add_child(model)
	return model

const StoSetBridges = preload("res://scripts/generation/landmarks/sweden_stockholm/bridges/sto_set_bridges.gd")
const HelsinkiCathedral =preload("res://scripts/generation/landmarks/finland_helsinki/landmark_fh_cathedral.gd")

## Clones a template subtree without Node.duplicate(): duplicate's
## property copy asks the RenderingServer synchronously for instance
## shader-parameter defaults (instance_geometry_get_shader_parameter_
## default_value), and that sync wait on a worker thread can deadlock
## the build against the render pump task. Templates are plain
## Node3D/MeshInstance3D trees (no scripts), so copy transform, mesh,
## shadow and materials directly; anything else falls back to duplicate.
static func _clone(src: Node) -> Node:
	var dst: Node3D
	if src is MeshInstance3D:
		var smi := src as MeshInstance3D
		var mi := MeshInstance3D.new()
		mi.mesh = smi.mesh
		dst = mi
	elif src is GeometryInstance3D:
		# MultiMesh/lights/particles parts: same class, not a plain Node3D
		# (the geometry copies below cast dst back to GeometryInstance3D).
		dst = ClassDB.instantiate(src.get_class()) as Node3D
		if src is MultiMeshInstance3D and dst is MultiMeshInstance3D:
			(dst as MultiMeshInstance3D).multimesh = \
				(src as MultiMeshInstance3D).multimesh
	elif src is Node3D:
		dst = Node3D.new()
	else:
		return src.duplicate(0)
	dst.name = src.name
	var s3 := src as Node3D
	dst.position = s3.position
	dst.rotation = s3.rotation
	dst.scale = s3.scale
	dst.visible = s3.visible
	if src is GeometryInstance3D:
		var sg := src as GeometryInstance3D
		var dg := dst as GeometryInstance3D
		dg.cast_shadow = sg.cast_shadow
		dg.layers = sg.layers
		dg.material_override = sg.material_override
		if src is MeshInstance3D:
			var sm := (src as MeshInstance3D).mesh
			if sm != null:
				for i in sm.get_surface_count():
					var m: Material = sg.get_surface_override_material(i)
					if m != null:
						dg.set_surface_override_material(i, m)
	for child in src.get_children():
		dst.add_child(_clone(child))
	return dst

static func build(type: String) -> Node3D:
	if DisplayServer.get_name() == "headless":
		return _build_fresh(type)
	var ckey := "%s|%d|%.3f" % [type, 1 if MaterialLibrary.hi_res else 0, WorldScale.metres_to_units()]
	_template_mutex.lock()
	if _template_cache.has(ckey):
		var tpl: Node3D = _template_cache[ckey]
		var copy := _clone(tpl) as Node3D
		_template_mutex.unlock()
		return copy
	_template_mutex.unlock()
	var root := _build_fresh(type)
	_template_mutex.lock()
	if not _template_cache.has(ckey):
		_template_cache[ckey] = _clone(root)
		_template_order.append(ckey)
		while _template_order.size() > TEMPLATE_CACHE_MAX:
			var old_key: String = _template_order.pop_front()
			var old_node: Variant = _template_cache.get(old_key)
			_template_cache.erase(old_key)
			if old_node is Node and is_instance_valid(old_node):
				(old_node as Node).free()
	_template_mutex.unlock()
	return root

static func _build_fresh(type: String) -> Node3D:
	var root := Node3D.new()
	root.name = "Landmark_%s" % type
	var model := model_root(root)
	match type:
		"eiffel": LandmarkEiffel.build(model)
		"tokyo": LandmarkTokyo.build(model)
		"big_ben": LandmarkWestminster.build(model)
		"colosseum": LandmarkColosseum.build(model)
		"sagrada": LandmarkSagrada.build(model)
		"pyramid": LandmarkMonuments.giza(model)
		"statue_liberty": LandmarkMonuments.liberty(model)
		"sydney_opera": LandmarkOpera.build(model)
		"turku_cathedral": FtTurkuCathedral.build(model)
		"helsinki_cathedral": HelsinkiCathedral.build(model)
		"burj_khalifa": LandmarkBurj.build(model)
		"one_wtc": LandmarkNycTowers.one_wtc(model)
		"empire_state": LandmarkNycTowers.empire_state(model)
		"salute": LandmarkSalute.build(model)
		"monte_carlo_casino": LandmarkCasino.build(model)
		"gwanghwamun": LandmarkGwanghwamun.build(model)
		"banff_springs": LandmarkBanff.build(model)
		"stockholm_city_hall": LandmarkStockholm.build(model)
		"riddarholmen": LandmarkStockholm.riddarholmen(model)
		"golden_gate": LandmarkSuspensionBridges.golden_gate(model)
		"brooklyn_bridge": LandmarkSuspensionBridges.brooklyn(model)
		"tower_bridge": LandmarkTowerBridge.build(model)
		"sydney_harbour_bridge": LandmarkArchBridges.harbour(model)
		"bixby_creek_bridge": LandmarkArchBridges.bixby(model)
		_:
			if build_bespoke(model, type):
				pass
			elif str(LocationData.entry_for_type(type).get("archetype", "")) == "station":
				LandmarkArchetypes.station(model, LocationData.entry_for_type(type))
			elif type in ARCHETYPES:
				LandmarkArchetypes.build(model, type, 45.0, Vector2(120.0, 120.0))
			else:
				LandmarkArchetypes.build(model, "tower", 120.0, Vector2(24.0, 24.0))
	return root

## A BridgeSpecs bridge built with its deck `deck_m` over the water
## instead of its row's clearance, `tilt_m` higher at its +X end and lower
## at its -X end (TerrainBuilder.landing_ends_m).
## `rise_m` is the least hump it needs to clear the ground under its span.
static func build_bridge(type: String, deck_m: float, tilt_m: float = 0.0, rise_m: float = 0.0) -> Node3D:
	var root := Node3D.new()
	root.name = "Landmark_%s" % type
	var model := model_root(root)
	if type == "westminster_bridge":
		LandmarkLnWestminsterBridge.build_fitted(model, deck_m, tilt_m, rise_m)
		return root
	if type == "pont_de_bir_hakeim":
		LandmarkPaBridgeBirHakeim.build_fitted(model, deck_m, tilt_m, rise_m)
		return root
	if type == "pont_alexandre_iii":
		LandmarkPaBridgeAlexandreIII.build_fitted(model, deck_m, tilt_m, rise_m)
		return root
	if type == "pont_d_iena":
		LandmarkPaBridgeIena.build_fitted(model, deck_m, tilt_m, rise_m)
		return root
	if type == "pont_neuf":
		LandmarkPaBridgeNeuf.build_fitted(model, deck_m, tilt_m, rise_m)
		return root
	if type == "passerelle_debilly":
		LandmarkPaBridgeDebilly.build_fitted(model, deck_m, tilt_m, rise_m)
		return root
	if type in ["magere_brug", "blauwbrug", "torensluis", "python_bridge"]:
		LandmarkSetAmsterdam.build(model, type)
		return root
	var row := BridgeSpec.fitted(BridgeSpecs.row_for(type), deck_m, tilt_m, rise_m)
	match type:
		"br_turku_auransilta": FtBridgeAuransilta.build(model, row)
		"br_turku_kirjastosilta": FtBridgeKirjastosilta.build(model, row)
		"br_turku_teatterisilta": FtBridgeTeatterisilta.build(model, row)
		"br_miami_brickell_ave": LandmarkMiBrickellBridge.build(model, row)
		_:
			if not StoSetBridges.build_row(model, type, row):
				BridgeParam.build(model, row)
	return root

## On-the-fly archetype for any OSM-tagged feature (OsmFetcher.
## archetype_for), built at the feature's real height and footprint
## (height in metres; footprint in current internal units, converted
## back to metres here — contract §7 V7/V19, true footprint_m in T5.2).
## `region` (ArchitectureStyle.region_for) dresses it in the regional
## wall set, stone/roof colours and tower style; "" keeps the neutral
## limestone/slate look. Height 20–184 m (a station from 8 m), footprint
## 24–240 m.
static func build_archetype(archetype: String, height_m: float, footprint: Vector2,
		region: String = "") -> Node3D:
	var root := Node3D.new()
	root.name = "Landmark_%s" % archetype
	var model := model_root(root)
	var to_m := 1.0 / WorldScale.metres_to_units()
	var size := Vector2(clampf(footprint.x * to_m, 24.0, 240.0),
		clampf(footprint.y * to_m, 24.0, 240.0))
	# A station hall is often lower than the 20 m floor the towers and
	# churches keep; 8 m still reads as a hall with its roof.
	var lo := 8.0 if archetype == "station" else 20.0
	LandmarkArchetypes.build(model, archetype, clampf(height_m, lo, 184.0), size, region)
	return root

## All MeshInstance3D parts of a landmark (under its Model node).
static func parts(root: Node3D) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D:
			out.append(n as MeshInstance3D)
		stack.append_array(n.get_children())
	return out
