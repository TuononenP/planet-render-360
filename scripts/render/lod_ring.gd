class_name LodRing
extends RefCounted

## T7.1 — LOD rings over the true 2400 m extent (plan Open Q1: one
## extent on every preset; presets differ only in the ring radii below).
##
## Rings, in metres from the viewpoint:
##  - near (0 .. DETAIL_M[preset]): full geometry — roofline detail
##    (BuildingDetail chimneys / dormers / rooftop plant) is drawn.
##  - mid (.. the 1200 m extent edge): building masses, merged at build
##    time per material and MERGE_CELL_M cell (merge_buildings), with
##    FacadeMaterials' shared distant set past full_detail_radius_m;
##    vegetation to TREES_M[preset].
##  - far (past the extent): FarTerrainBuilder rings (RING_SEGS per
##    preset) and the real-data far city (FarCityBuilder, T5.4/T7.3:
##    batched textured masses per octant x distance band, shown up to
##    FAR_CITY_M[preset]); real buildings past the preset cap are
##    batched impostor masses (lod_impostor), never dropped.
##
## The 360 camera never translates, so ring assignment is static: it is
## written once per build as GeometryInstance3D visibility ranges with a
## FADE_FRAC dithered fade margin (fade-self where the renderer supports
## it; a fade, not hysteresis: a camera at the edge sees it half faded). A preset switch only re-runs apply(): nothing is rebuilt, moved
## or recoloured (PRD AC-12) — the merge is preset-independent.

## Roofline-detail reach per preset (Fast, Balanced, High, Ultra).
const DETAIL_M: Array[float] = [200.0, 300.0, 450.0, 700.0]
## Vegetation reach per preset; Ultra keeps every tree in the extent.
const TREES_M: Array[float] = [600.0, 800.0, 1100.0, 1700.0]
## Far-city reach per preset: bands whose inner radius (meta far_r0)
## lies past it are hidden. Built identically on every preset.
const FAR_CITY_M: Array[float] = [4500.0, 7500.0, 12001.0, 12001.0]
## Build-time merge cell for building masses (frustum culling still
## works per cell; draw calls scale with cells × materials, not
## buildings). Mobile uses 200 m cells so occlusion culling and TBDR
## front-to-back sorting reject occluded street blocks more tightly.
const MERGE_CELL_M := 400.0
const MERGE_CELL_M_MOBILE := 200.0
## Fade band (dithered, VISIBILITY_RANGE_FADE_SELF) as a fraction of each
## ring radius.
const FADE_FRAC := 0.12
## Area batches larger than this (merged scatters, MultiMesh fields)
## have no meaningful single distance; they are never ranged.
const MAX_RANGED_SIZE_M := 2.0 * MERGE_CELL_M
## Altitude reach (AltitudeReach): while a high drone has GPU headroom
## each ring reaches about one tier further, and Ultra's past its own
## caps (roofline detail over the whole detailed extent). Read by every
## ranging call, so worlds and tree swaps ranged meanwhile agree.
static var altitude_boost := false
const DETAIL_M_ALT: Array[float] = [300.0, 450.0, 700.0, 1200.0]
const TREES_M_ALT: Array[float] = [800.0, 1100.0, 1700.0, 1700.0]
const FAR_CITY_M_ALT: Array[float] = [7500.0, 12001.0, 12001.0, 12001.0]

## Detail city (CityDetail): High and Ultra reach further in a city with
## open data behind it; Fast and Balanced keep their rings.
static var city_boost := false
const DETAIL_M_CITY: Array[float] = [200.0, 300.0, 700.0, 1000.0]
const TREES_M_CITY: Array[float] = [600.0, 800.0, 1500.0, 1700.0]

static func detail_m(preset: int) -> float:
	var p := RenderSettings.clamp_preset(preset)
	var r := DETAIL_M_ALT[p] if altitude_boost else DETAIL_M[p]
	return maxf(r, DETAIL_M_CITY[p]) if city_boost and RenderQuality.is_forward_plus() else r

static func trees_m(preset: int) -> float:
	var p := RenderSettings.clamp_preset(preset)
	var r := TREES_M_ALT[p] if altitude_boost else TREES_M[p]
	return maxf(r, TREES_M_CITY[p]) if city_boost and RenderQuality.is_forward_plus() else r

static func far_city_m(preset: int) -> float:
	var p := RenderSettings.clamp_preset(preset)
	return FAR_CITY_M_ALT[p] if altitude_boost else FAR_CITY_M[p]

## Build time (preset-independent): every building mesh adopted flat
## into `root` (meta lod_layer == "Buildings") is appended into one
## mesh per (cell, detail flag, material, shadow mode, vertex format),
## baking its transform into the vertices, and the originals are freed.
## Returns the number of meshes merged away.
static func merge_buildings(root: Node3D) -> int:
	# With the native MergeKernels (native/, tools/build_native.sh) each
	# group's surfaces are collected and merged at once, groups across
	# every core; otherwise each mesh is appended as it is read.
	var native := ClassDB.class_exists("MergeKernels")
	var groups := {}
	var merged: Array[MeshInstance3D] = []
	var cell_m := MERGE_CELL_M if RenderQuality.is_forward_plus() else MERGE_CELL_M_MOBILE
	for c in root.get_children():
		if not (c is MeshInstance3D) or str(c.get_meta("lod_layer", "")) != "Buildings":
			continue
		var mi := c as MeshInstance3D
		if mi.mesh == null or mi.get_child_count() > 0:
			if mi.mesh is ArrayMesh:
				MeshArrays.upload(mi.mesh as ArrayMesh)
			continue
		var centre := mi.transform * MeshArrays.aabb_of(mi.mesh).get_center()
		var cell := Vector2i(floori(centre.x / cell_m), floori(centre.z / cell_m))
		var detail := bool(mi.get_meta("lod_detail", false))
		for s in MeshArrays.surface_count(mi.mesh):
			var mat := mi.material_override if mi.material_override != null else MeshArrays.surface_material(mi.mesh, s)
			var fmt := MeshArrays.format_key(mi.mesh, s)
			var key := "%d,%d|%s|%d|%d|%s" % [cell.x, cell.y, detail,
				mat.get_instance_id() if mat != null else 0, mi.cast_shadow, fmt]
			if not groups.has(key):
				var arrays: Array = []
				arrays.resize(Mesh.ARRAY_MAX)
				groups[key] = {"arrays": arrays, "mat": mat, "cell": cell,
					"detail": detail, "shadow": mi.cast_shadow, "srcs": [], "xfs": []}
			# Kept CPU arrays, not SurfaceTool.append_from: a server
			# read-back per mesh stalls the build thread (T7.5).
			if native:
				groups[key]["srcs"].append(MeshArrays.surface(mi.mesh, s))
				groups[key]["xfs"].append(mi.transform)
			else:
				MeshArrays.append(groups[key]["arrays"], MeshArrays.surface(mi.mesh, s), mi.transform)
		merged.append(mi)
	if native and not groups.is_empty():
		var jobs: Array = []
		for key in groups:
			jobs.append([groups[key]["srcs"], groups[key]["xfs"]])
		var res: Array = ClassDB.class_call_static("MergeKernels", "merge_many", jobs)
		var gi := 0
		for key in groups:
			groups[key]["arrays"] = res[gi]
			gi += 1
	var n := 0
	for key in groups:
		var g: Dictionary = groups[key]
		if g["arrays"][Mesh.ARRAY_VERTEX] == null:
			continue
		var mesh := MeshArrays.mesh(g["arrays"], false)
		var out := MeshInstance3D.new()
		out.name = "LodCell_%d_%d_%d" % [g["cell"].x, g["cell"].y, n]
		out.mesh = mesh
		out.material_override = g["mat"]
		out.cast_shadow = g["shadow"]
		out.set_meta("lod_layer", "Buildings")
		out.set_meta("lod_detail", g["detail"])
		root.add_child(out)
		n += 1
	for mi in merged:
		root.remove_child(mi)
		mi.free()
	return merged.size()

## Any time, incl. a live preset switch: visibility ranges per layer.
## Only ranges change — transforms and materials are untouched.
## Layers are the builders' subtree names (meta lod_layer on children
## adopted flat, else the world child's own name: FarTerrain, Water).
static func apply(root: Node, preset: int) -> void:
	for i in root.get_child_count():
		apply_child(root, i, preset)

## Ranges one top-level subtree of `root` (child `index`): the pieces
## apply() is made of, for callers spreading the walk over frames.
static func apply_child(root: Node, index: int, preset: int) -> void:
	var c := root.get_child(index)
	_apply(c, preset, str(c.get_meta("lod_layer", c.name)))

## Ranges one subtree that joins a world after its build (StreamDetail's
## late pieces), by `layer`'s rules.
static func apply_node(node: Node, preset: int, layer: String) -> void:
	_apply(node, preset, layer)

## One node's range for its `layer` (RevealWave hands a faded-in piece
## back to its ring).
static func range_one(gi: GeometryInstance3D, preset: int, layer: String) -> void:
	_range(gi, preset, layer)

## One vegetation node added after the build (TreeLodWindow swaps).
static func apply_vegetation(gi: GeometryInstance3D, preset: int) -> void:
	_range(gi, preset, "Vegetation")
	_shadow(gi, preset, "Vegetation")

static func _apply(node: Node, preset: int, layer: String) -> void:
	var l := str(node.get_meta("lod_layer", layer))
	if node is GeometryInstance3D:
		_range(node as GeometryInstance3D, preset, l)
		_shadow(node as GeometryInstance3D, preset, l)
	for c in node.get_children():
		_apply(c, preset, l)

## Shadow casters per ring (a §3.4 shadow column, never layout/hue):
## flush roads and water never cast (they were ~40% of Paris shadow-
## pass triangles); far terrain casts valley-wall shadows on High+.
## On mobile, rooftop detail, small street props, parked cars and far
## vegetation/building cells skip the shadow pass to cut shadow triangles.
static func _shadow(gi: GeometryInstance3D, preset: int, layer: String) -> void:
	# Roads set their own: flush ribbons off, bridge decks on (RoadBuilder).
	var fp := RenderQuality.is_forward_plus()
	if layer == "Water" or layer == "FarCity" or bool(gi.get_meta("lod_impostor", false)):
		gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	elif layer == "FarTerrain":
		gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON \
			if preset >= RenderSettings.Preset.HIGH and fp \
			else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	elif not fp:
		if layer == "GroundCover" or layer == "StreetProps" or layer == "ParkedCars":
			gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		elif layer == "Buildings" and bool(gi.get_meta("lod_detail", false)):
			gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		elif layer == "Buildings":
			var c := gi.transform * gi.get_aabb().get_center()
			var max_d := RenderSettings.shadow_distance_for(preset, false) + MERGE_CELL_M
			if Vector2(c.x, c.z).length() > max_d:
				gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		elif layer == "Vegetation":
			var c := gi.transform * gi.get_aabb().get_center()
			if Vector2(c.x, c.z).length() > 140.0:
				gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

static func _range(gi: GeometryInstance3D, preset: int, layer: String) -> void:
	# A builder that switches its own near and far meshes (ParkedCars)
	# keeps the ranges it set; a piece the reveal wave still hides gets
	# its range when the wave hands it back.
	if gi.has_meta("lod_own") or gi.has_meta(RevealWave.PENDING):
		return
	if layer == "FarCity":
		# A whole band in or out (its AABB centre is no distance): a
		# 1 m range end hides it, 0 shows it.
		var shown := float(gi.get_meta("far_r0", 0.0)) < far_city_m(preset)
		gi.visibility_range_begin = 0.0
		gi.visibility_range_end = 0.0 if shown else 1.0
		gi.visibility_range_end_margin = 0.0
		gi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
		return
	var fade_mode := GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	if layer == "Landmarks":
		if bool(gi.get_meta("lod_impostor", false)):
			var reach := far_city_m(preset)
			var shown := float(gi.get_meta("far_r0", 0.0)) < reach
			if not shown:
				gi.visibility_range_begin = 0.0
				gi.visibility_range_begin_margin = 0.0
				gi.visibility_range_end = 1.0
				gi.visibility_range_end_margin = 0.0
				gi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
				return
			var only := bool(gi.get_meta("impostor_only", true))
			gi.visibility_range_begin = 0.0 if only else LandmarkImpostor.R_IMPOSTOR_M
			gi.visibility_range_begin_margin = 0.0 if only or fade_mode == GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED else LandmarkImpostor.CROSSFADE_M
			gi.visibility_range_end = reach
			gi.visibility_range_end_margin = 0.0 if fade_mode == GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED else reach * FADE_FRAC
			gi.visibility_range_fade_mode = fade_mode
			return
		if bool(gi.get_meta("lod_near_landmark", false)):
			gi.visibility_range_begin = 0.0
			gi.visibility_range_begin_margin = 0.0
			gi.visibility_range_end = LandmarkImpostor.R_IMPOSTOR_M
			gi.visibility_range_end_margin = 0.0 if fade_mode == GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED else LandmarkImpostor.CROSSFADE_M
			gi.visibility_range_fade_mode = fade_mode
			return
	var end := 0.0
	if layer == "Buildings" and bool(gi.get_meta("lod_detail", false)):
		end = detail_m(preset)
	elif layer == "GroundCover":
		end = float(gi.get_meta("cover_end", 0.0))
	elif layer == "Vegetation":
		var size := gi.get_aabb().size
		if maxf(size.x, size.z) <= MAX_RANGED_SIZE_M:
			end = trees_m(preset)
	gi.visibility_range_begin = 0.0
	gi.visibility_range_end = end
	gi.visibility_range_end_margin = 0.0 if fade_mode == GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED else end * FADE_FRAC
	gi.visibility_range_fade_mode = fade_mode \
		if end > 0.0 else GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED

## Per-frame render counters for perf evidence (T7.1 validation).
static func frame_stats() -> Dictionary:
	return {
		"draw_calls": int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
		"primitives": int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
		"objects": int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)),
		"fps": Performance.get_monitor(Performance.TIME_FPS),
	}
