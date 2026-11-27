class_name PipelineData
extends RefCounted

## Pure data-assembly helpers extracted from GenerationPipeline (pipeline.gd)
## so pipeline.gd stays well under the 1000-line class limit.

## Nearest first, except monuments (columns, obelisks) and observation
## wheels in range rank first: they are few, and one cut by the cap
## would be extruded as a windowed tower or slab instead.
static func rank_landmarks(cands: Array) -> Array:
	var ranked := cands.duplicate()
	var reach2: float = TerrainBuilder.LANDMARK_MAX_M ** 2
	ranked.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var da := float(a["x"]) ** 2 + float(a["z"]) ** 2
		var db := float(b["x"]) ** 2 + float(b["z"]) ** 2
		var ma: bool = (a.get("monument", false) or a.get("archetype", "") == "big_wheel") and da <= reach2
		var mb: bool = (b.get("monument", false) or b.get("archetype", "") == "big_wheel") and db <= reach2
		return da < db if ma == mb else ma)
	return ranked

## Populates `data` with parsed OSM layers and landmark candidates; returns
## true if any OSM map geometry was present.
static func apply_osm_layers(data: LocationData, osm: OsmFetcher, buildings: Array,
		roads_v2: Array, land: Array, waterways: Array, trees: Array, barriers: Array,
		landmarks: Array, warm_only: bool) -> bool:
	data.pois = osm.pois
	if buildings.is_empty() and land.is_empty() and waterways.is_empty() \
			and roads_v2.is_empty() and osm.shore_structures.is_empty():
		# No map data: the registry's other landmarks still stand.
		data.landmark_candidates = LandmarkSites.select(data, [])
		return false
	data.buildings = buildings
	data.roads = roads_v2
	data.land_polygons = OsmGeometry.land_by_priority(land)
	data.waterways = waterways
	data.trees = trees
	data.barriers = barriers
	data.country = osm.country
	data.railways = osm.railways
	StockholmTram.complete(data)
	data.street_furniture = osm.furniture
	data.tram_stops = osm.tram_stops
	data.bus_stops = osm.bus_stops
	data.rail_platforms = osm.rail_platforms
	data.rail_stations = osm.rail_stations
	data.piers = osm.piers
	data.shore_structures = osm.shore_structures
	data.bridge_areas = osm.bridge_areas
	data.aeroways = osm.aeroways
	if not warm_only:
		HeritageZones.apply(data)
		data.landmark_candidates = LandmarkSites.select(data,
			rank_landmarks(HeritageZones.filter_candidates(data, landmarks)))
		HeritageZones.drop_cleared(data)
	return true

## Procedural DEM fallback when real elevation tiles are unavailable.
static func build_dem(data: LocationData) -> void:
	var n := FastNoiseLite.new()
	n.seed = data.seed_value
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = 0.035
	n.fractal_octaves = 4
	var size := data.grid_size
	data.heights.resize(size * size)
	# Paris basin is gentle; alpine-like relief elsewhere. Amplitude is a
	# placeholder until real DEM tiles land behind this same contract.
	var amplitude := 6.0 if data.place_name.begins_with("Paris") else 26.0
	data.relief_metres = 60.0 if data.place_name.begins_with("Paris") else 800.0
	for z in size:
		for x in size:
			var nx := (float(x) / size - 0.5) * 8.0
			var nz := (float(z) / size - 0.5) * 8.0
			var ridge: float = 1.0 - absf(n.get_noise_2d(nx * 1.6, nz * 1.6))
			var h: float = n.get_noise_2d(nx, nz) * amplitude \
				+ ridge * ridge * amplitude * 0.7
			# Flatten the viewpoint clearing at the centre.
			var d := Vector2(nx, nz).length()
			h = lerpf(h, amplitude * 0.12, clampf(1.2 - d, 0.0, 1.0) * 0.85)
			# Base lift keeps most land above the water plane.
			data.heights[z * size + x] = h + amplitude * 0.45
	# Water sits below typical ground; only deep lows flood for now.
	data.water_level = -3.0
	# Procedural heights are already metre-scale numbers, read as ASL
	# since T1.3; record the centre so builders/tests see a datum.
	data.centre_elevation_m = data.height_at(size / 2, size / 2)

## Procedural far-backdrop heights when real z8 far DEM is unavailable.
static func build_far_procedural(data: LocationData) -> void:
	var n := FastNoiseLite.new()
	n.seed = data.seed_value + 5
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = 0.5
	var grid := data.far_grid_size
	var centre_h := data.height_at(data.grid_size / 2, data.grid_size / 2)
	var amp := 10.0
	if not data.heights.is_empty():
		var r := TerrainBuilder._range_of(data.heights)
		amp = clampf((r.y - r.x) * 1.4, 8.0, 60.0)
	data.far_heights.resize(grid * grid)
	data.far_centre_frac = Vector2(0.5, 0.5)
	var cell_m := data.far_extent_m / float(grid)
	for z in grid:
		for x in grid:
			var dist_m := Vector2(float(x - grid / 2), float(z - grid / 2)).length() * cell_m
			var grow := clampf((dist_m - 1300.0) / 3600.0, 0.0, 1.0)
			data.far_heights[z * grid + x] = centre_h \
				+ n.get_noise_2d(float(x) * 0.55, float(z) * 0.55) * amp * grow \
				+ amp * 0.55 * grow

## Joins per-stage, city-register and land-cover attribution lines in stage order.
static func build_attribution(data: LocationData, stage_count: int, credits_map: Dictionary,
		city_credits: Array[String], canopy_source: String) -> String:
	var credits: Array[String] = []
	for i in stage_count:
		if credits_map.has(i):
			credits.append(str(credits_map[i]))
	credits.append_array(city_credits)
	if data.landcover_image != null:
		credits.append("Land cover: © ESA WorldCover project 2021 (contains modified Copernicus Sentinel data (2021) processed by ESA WorldCover consortium)")
	if HsyCover.applies(data):
		credits.append(HsyCover.CREDIT)
	if data.canopy_image != null and canopy_source.begins_with("hsy"):
		credits.append(HsyCanopy.CREDIT)
	if data.canopy_image != null and canopy_source != "hsy":
		credits.append("Canopy height: © Meta and World Resources Institute (CHMv2 2026; source imagery © 2016 Vantor; accessed %s)" % LandcoverFetcher.accessed_date("canopy", data.latitude, data.longitude))
	return " · ".join(credits)
