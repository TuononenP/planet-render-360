class_name LocationData
extends RefCounted

## Internal contracts between fetchers, generation, and rendering.
## Generation code never parses raw provider payloads; fetchers normalise
## into these shapes first (architecture plan: data contracts before visuals).
##
## v2 direction (docs/world-model-contract.md, frozen in T0.3 — comments
## only here, no behaviour change): all XZ/size fields become true metres
## via WorldScale (T1.2), heights/water/far become metres ASL with identity
## vertical scale (T1.3), buildings gain full footprint polygons + rich tags
## and roads gain attributes (T2.3), and every builder samples GroundTruth
## (T1.4) instead of heights (display_heights removed in T2.3, §7 V8).
## v1 deprecations are marked with "v2:" notes on the fields below; see
## the contract §7 schedule.

var place_name: String = "Unknown place"
var latitude: float = 0.0
var longitude: float = 0.0
## ISO 3166-1 alpha-2 country from the map data ("" unknown): picks the
## building style region before the coarse lat/lon boxes.
var country: String = ""

## RenderSettings.Preset value (0 Fast, 1 Balanced, 2 High) chosen for
## this render; TerrainBuilder reads its budgets from it.
var quality_preset: int = 2

## Real-world relief across the detailed grid, in metres (0 = unknown).
## True source-tile metres in both vertical modes; TerrainBuilder uses
## this to pick pavement vs meadow ground and snow-line thresholds.
var relief_metres: float = 0.0

## v2 (T1.3): metres ASL at the viewpoint (DEM centre sample); render-Y
## datum for the WorldScale origin (contract §1.3/§2.2). Recorded in
## both vertical modes, even under GenerationPipeline.legacy_squash.
var centre_elevation_m: float = 0.0

## TerrainData equivalent, kept as typed fields for the MVP.
var grid_size: int = 64
## Absolute metres ASL as decoded, identity vertical scale (T1.3) —
## no squash, except under GenerationPipeline.legacy_squash (A/B only).
var heights: PackedFloat32Array = PackedFloat32Array()
## Metres ASL since T1.3 (the un-squashed v1 plane, so flood extent is
## unchanged); per-point GroundTruth.water_at wins from T1.4.
var water_level: float = 0.0
## Real low-resolution far terrain (zoom-8 DEM), already converted to
## world heights with the same centre/scale as the detailed grid, so
## the two meshes align. Empty means "no far data" (apron only).
## Metres ASL since T1.3 (identity mapping, same as heights).
var far_heights: PackedFloat32Array = PackedFloat32Array()
var far_grid_size: int = 64
## v2 (T3.3, deprecated): replaced by far_extent_m (metres).
var far_extent: float = 9000.0  # world units spanned by the far tile
## v2 (T1.3): metres spanned by the far tile; replaces far_extent (T3.3).
var far_extent_m: float = 36000.0
var far_centre_frac: Vector2 = Vector2(0.5, 0.5)  # viewpoint inside far tile
## v2 (T2.1, closure W1): DemFetcher provenance for the detailed grid —
## {zoom_near, zoom_mid, zoom_far, span_near, metres_per_px, tile_count,
## source_zoom}, or {source_zoom: 0, procedural: true} when the procedural
## fallback built the grid (contract §2.2). Scorecard (F) reads this.
var dem_source: Dictionary = {}
## A bare-earth elevation raster that replaces `heights` (HelsinkiDem.apply)
## inside its coverage; {} elsewhere. Transient: only dem_source["ground_model"]
## is part of the world key.
var ground_model: Dictionary = {}
## A finer window of the same model for lighting only (DemRelief), High /
## Ultra; {} elsewhere. Transient like ground_model (dem_source records it).
var ground_detail: Dictionary = {}
## v2 (T3.7): far-field DEM rings for FarTerrainBuilder, finest first
## (contract §2.2) — {zoom, origin_px: Vector2 (global px at zoom of the
## window's top-left pixel corner), width, height, heights:
## PackedFloat32Array (m ASL, row-major Mercator pixels), reach_m}.
## FarFieldFetcher via pipeline; empty = no rings (z8 far grid only).
var dem_rings: Array = []
## v2 (T3.7): far-field imagery drapes, finest first (contract §2.3) —
## {zoom, origin_px: Vector2, size_px: Vector2i, texture: Texture2D,
## reach_m}. Empty = colour-ramp fallback on the far rings.
var far_drapes: Array = []
## Water over the far rings (FarWaterMask: sea and lakes from OpenMapTiles),
## {} = none: the rings fall back to OSM polygons and the sea-level rule.
var far_water_mask: Dictionary = {}
## Satellite mosaic draped on the detailed terrain (SatelliteFetcher).
## Null means "no imagery": vertex colours dress the terrain instead.
var satellite_texture: Texture2D
## CPU copy of the same mosaic, for per-building roof colour sampling.
var satellite_image: Image
## Global-pixel coordinates (at satellite_zoom) of the mosaic's
## top-left corner; TerrainBuilder turns world XZ into UVs from it.
var satellite_origin_px: Vector2 = Vector2.ZERO
## v2 (T2.2): preset-mapped zoom — 16 Fast/Balanced, 17 High, 18 Ultra —
## plus satellite_metres_per_px for UV/alignment math (contract §2.3).
var satellite_zoom: int = 16
## v2 (T2.2, closure W1): SatelliteFetcher provenance for the drape —
## {zoom/span requested, tile_count, metres_per_px, source_zoom/source_span
## actually stitched}; empty when the fetch failed or Fast skipped it
## (contract §2.3 amendment 2026-10-28). Scorecard (F) reads this.
var satellite_source: Dictionary = {}
## v2 (T2.2, closure W1): metres per mosaic pixel at the viewpoint,
## derived from zoom + latitude (contract §2.3). UV/alignment math uses
## this, not magic spans. 0.0 means "no imagery this run".
var satellite_metres_per_px: float = 0.0
## Desktop Ultra's sharper inner mosaic (SATELLITE_INNER_ZOOM, SPAN tiles
## a side round the viewpoint) over the main one; null elsewhere or when
## it did not arrive whole. Origin in global pixels at that zoom.
var satellite_inner_texture: Texture2D
var satellite_inner_origin_px: Vector2 = Vector2.ZERO
## The inner mosaic's source (InnerImagery): {src, zoom, span,
## metres_per_px, gain, bias}; {} = Esri at SATELLITE_INNER_* or none.
var satellite_inner_source: Dictionary = {}
var landmark_type: String = "none"  # see landmarks() for the types
## True site of the landmark (landmarks() entry), so TerrainBuilder
## can place the model at its real bearing from the viewpoint instead
## of a fixed offset. has_landmark_site distinguishes "no site" from
## a legitimate site near 0,0.
var has_landmark_site: bool = false
var landmark_lat: float = 0.0
var landmark_lon: float = 0.0
## Landmark the viewer came to see (LandmarkVisit site), {} for none.
## The viewpoint already stands off from it; View360 only aims at it.
## The presence of a focus affects the opening eye and therefore the centre
## of some generated props; WorldCache keys that presence.
var focus: Dictionary = {}
## Curated opening view (PresetViews row) when the pin is a quick-pick
## preset's origin, {} otherwise. The eye position also centres some generated
## props and is part of the WorldCache key; bearing and pitch remain camera-only.
var view: Dictionary = {}
## A streamed or recentred world: its near detail centres on the world
## centre (the camera), never on a landmark's framing eye (View360.spawn_xz).
var detail_at_centre := false
## A streamed world: half the step that reached its centre (its own XZ
## frame). The camera crosses it from about -detail_reach (where it swaps
## in) to +detail_reach (where the next swaps in), so near detail and full
## materials cover that whole stretch, not only a circle round the centre:
## around the camera at the swap they changed, and stayed coarse.
var detail_reach := Vector2.ZERO
## Where this world's origin lies (m) on the continuous map the streamer
## carries from world to world (ShaderOrigin): zero for an opened place.
## The far city's grid and hashes stand on it, so its blocks keep their
## places through a swap instead of reshuffling.
var origin_m := Vector2.ZERO

enum Season { SPRING, SUMMER, AUTUMN, WINTER }
const SEASON_NAMES: Array[String] = ["Spring", "Summer", "Autumn", "Winter"]
const MONTH_SHORT: Array[String] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul",
	"Aug", "Sep", "Oct", "Nov", "Dec"]
## Season chosen in the 360 view; TerrainBuilder bakes its ground and
## leaf colours from it (snow line, autumn canopy, spring grass).
var season: int = Season.SUMMER

static func clamp_season(value: int) -> int:
	return clampi(value, Season.SPRING, Season.WINTER)
var seed_value: int = 0
var attribution: String = ""
## Live layers that fell back to estimates, as DataNotes rows
## {layer, effect, glyph} in plain words; empty when everything arrived.
## The 360 view shows them as a notice (design system DataNotice).
var data_notes: Array = []
## Real OSM features in world XZ space; empty means procedural dressing.
## Any notable OSM feature near the viewpoint (church, lighthouse,
## castle, stadium...), rendered on the fly as its archetype model
## at its true position. Dicts: {x, z, archetype, name, height,
## size_x, size_z} in world units / metres, from OsmFetcher.
## v2 (T1.2): x/z/size_x/size_z become true metres (contract §2.7).
var landmark_candidates: Array = []
## v2 (T2.3 LANDED): full footprint polygon + rich tags per contract
## §2.4 (height_source, levels, colour/material, roof_*, parts, ...);
## footprint/x/z/size in current internal units (true metres once T3.1
## clears the T1.2 equivalence flag). AABB keys stay as the fallback.
var buildings: Array = []
## v2 (§2.5): attributed dicts {points, width_m, lanes, surface, bridge,
## tunnel, layer, class} — carried by the pipeline since closure W2 and
## consumed by RoadBuilder (tunnels skipped, width_m via WorldScale);
## v1 bare centrelines are still accepted. OsmFetcher.roads_to_v1 +
## the frozen 4-arg signal keep the v1 shape available for older
## consumers/caches.
var roads: Array = []
## Land-cover polygons: {class: water|forest|grass|field|urban, points}
## v2 (T1.2/T2.4): metre XZ, extended class set
## (+wetland/sand/rock/glacier/orchard/cemetery/pitch/quarry) and
## optional holes (contract §2.6). Mapping frozen until T2.4; the new
## siblings waterways + trees (fields below) landed in T2.3.
var land_polygons: Array = []
## v2 (T2.3): waterway lines + coastline ways, contract §2.6 —
## {points: PackedVector2Array, width_m: float, class: String} in
## current internal units. Parsed by OsmFetcher; carried by the pipeline
## since closure W2; meshed T3.4.
var waterways: Array = []
## v2 (T2.3): real natural=tree nodes, contract §2.6 —
## {x: float, z: float} in current internal units. Parsed by OsmFetcher;
## carried by the pipeline since closure W2; planted T5.1.
var trees: Array = []
## v2 (T2.3, closure W1): linear barrier features, contract §2.6
## (amendment 2026-10-28) — {points: PackedVector2Array, class: String}
## in current internal units, class = raw `barrier` tag value (fence,
## wall, hedge, ...). Parsed by OsmFetcher; carried by the pipeline since
## closure W2; meshed by a Phase-4/5 consumer (no builder claims it).
var barriers: Array = []
## OSM street furniture nodes {x, z, kind, shelter} near the viewpoint
## (OsmParser.furniture_kind); StreetFurniture dresses them on desktop Ultra.
var street_furniture: Array = []
## OSM POI nodes {x, z, category, kind, name, brand}; empty on old payloads.
var pois: Array = []
## Optional 2400 m, north-up source rasters (L8 bytes). Null means the
## source was unavailable; OSM and existing imagery fallbacks still apply.
var landcover_image: Image = null
var canopy_image: Image = null
## HSY's 2 m surface classes (HsyCover; R8 GroundMaterial ids) over the
## detailed extent: High / Ultra in Helsinki and Espoo, null elsewhere.
var hsy_cover_image: Image = null
## Surveyed pavements, squares and paths (HelsinkiStreets): {class
## ("urban" / "path"), points, holes} in local metres; the ground class
## map paints them over the land cover.
var paved_areas: Array = []
## OSM man_made=pier ways {points, floating, width_m}: jetties and marina
## pontoons (MarinaBuilder moors boats along them on desktop Ultra).
var piers: Array = []
## Mapped waterfront edges {points, kind, id, material, height_m}.
## Empty for old/offline payloads; inferred banks retain their provenance.
var shore_structures: Array = []
## OSM man_made=bridge outlines {points, layer, bridge_structure,
## bridge_material, name, osm_id} (OsmParser._bridge_area): BridgeStructures
## builds one deck per outline. Empty where the bridge layer is not cached.
var bridge_areas: Array = []
## OSM aeroway features (OsmAeroway): {runways, taxiways, aprons, stands,
## gates, helipads, aerodrome}. Empty where no airfield or helipad is mapped.
var aeroways: Dictionary = {}
## Railway lines (rail, tram, light rail, metro above ground) —
## {points, class, gauge_m, embedded, bridge, tunnel, layer, width_m} in
## current internal units (OsmTags._rail_entry). Laid by RailBuilder.
var railways: Array = []
## OSM tram stops (railway=tram_stop, tram stop positions) and bus stops
## (highway=bus_stop): {x, z, name} in current internal units. Empty for
## payloads cached or bundled before the query asked for them;
## TransitVehicles then spaces its trams along the track alone.
var tram_stops: Array = []
var bus_stops: Array = []
## OSM railway platforms (railway=platform, train platforms):
## {points} outlines or centre lines in current internal units, and
## mainline station nodes {x, z, name}. Empty for payloads cached or
## bundled before the query asked for them; StationTrains then finds
## termini from the track's dead ends alone.
var rail_platforms: Array = []
var rail_stations: Array = []
## v2 (T5.4, contract §2.6 amendment 2026-10-28): far built-up landuse
## past the detailed extent — {class: residential|commercial|industrial|
## retail, points: PackedVector2Array, holes: Array} in metre XZ, from
## FarCityFetcher's one cached ring query. Empty = imagery-only far city.
var far_landuse: Array = []
## True when FarCityFetcher returned a valid OSM far-city payload (even if
## far_landuse is empty because the 12 km ring is genuinely uninhabited).
var far_city_loaded: bool = false
## v2 (T5.4): real tall buildings (height ≥ 50 m or ≥ 15 levels) in the
## same ring — {footprint: PackedVector2Array, x, z, height} metres. The
## only source of far modern-tower clusters (La Défense); never invented.
var far_towers: Array = []
## v2 (contract §2.7 amendment 2026-10-30): CHELSA V2.1 1981–2010 climate
## normals at the viewpoint (3 × 3 km median) — t_warm_c / t_cold_c (mean
## of the warmest / coldest quarter, °C), precip_mm / precip_warm_mm
## (annual / warmest quarter), snow_days, source. Empty = unavailable;
## ClimateModel then keeps its latitude fallbacks.
var climate: Dictionary = {}

func is_valid() -> bool:
	return latitude >= -90.0 and latitude <= 90.0 \
		and longitude >= -180.0 and longitude <= 180.0 \
		and heights.size() == grid_size * grid_size

func height_at(x: int, z: int) -> float:
	var cx := clampi(x, 0, grid_size - 1)
	var cz := clampi(z, 0, grid_size - 1)
	return heights[cz * grid_size + cx]

static func known_places() -> Array:
	# On-device gazetteer: instant search predictions with no network,
	# and reverse lookup for the place card. Coordinates remain the truth.
	var places: Array = [
		{"name": "Paris, France", "lat": 48.8566, "lon": 2.3522},
		{"name": "Interlaken, Switzerland", "lat": 46.6863, "lon": 7.8632},
		{"name": "Banff, Canada", "lat": 51.1789, "lon": -115.5708},
		{"name": "Big Sur, United States", "lat": 36.2704, "lon": -121.8081},
		{"name": "London, United Kingdom", "lat": 51.5074, "lon": -0.1278},
		{"name": "Rome, Italy", "lat": 41.9028, "lon": 12.4964},
		{"name": "Venice, Italy", "lat": 45.4375, "lon": 12.3358},
		{"name": "Barcelona, Spain", "lat": 41.3874, "lon": 2.1686},
		{"name": "Athens, Greece", "lat": 37.9838, "lon": 23.7275},
		{"name": "Reykjavik, Iceland", "lat": 64.1466, "lon": -21.9426},
		{"name": "Cairo, Egypt", "lat": 30.0444, "lon": 31.2357},
		{"name": "Cape Town, South Africa", "lat": -33.9249, "lon": 18.4241},
		{"name": "New York, United States", "lat": 40.7128, "lon": -74.0060},
		{"name": "Midtown Manhattan, United States", "lat": 40.7535, "lon": -73.9825},
		{"name": "Central Park, New York, United States", "lat": 40.7760, "lon": -73.9700},
		{"name": "San Francisco, United States", "lat": 37.7749, "lon": -122.4194},
		{"name": "Miami, United States", "lat": 25.7743, "lon": -80.1855},
		{"name": "Miami Beach, United States", "lat": 25.7810, "lon": -80.1300},
		{"name": "Rio de Janeiro, Brazil", "lat": -22.9068, "lon": -43.1729},
		{"name": "Tokyo, Japan", "lat": 35.6762, "lon": 139.6503},
		{"name": "Sydney, Australia", "lat": -33.8688, "lon": 151.2093},
		{"name": "Turku, Finland", "lat": 60.4518, "lon": 22.2666},
		{"name": "Espoo, Finland", "lat": 60.1760, "lon": 24.8050},
		{"name": "Helsinki, Finland", "lat": 60.1699, "lon": 24.9384},
		{"name": "Stockholm, Sweden", "lat": 59.3293, "lon": 18.0686},
		{"name": "Monaco", "lat": 43.7384, "lon": 7.4246},
		{"name": "Dubai, United Arab Emirates", "lat": 25.2048, "lon": 55.2708},
		{"name": "Seoul, South Korea", "lat": 37.5665, "lon": 126.9780},
		{"name": "Singapore", "lat": 1.28967, "lon": 103.85007},
		{"name": "Phnom Penh, Cambodia", "lat": 11.5560, "lon": 104.9282},
		{"name": "Angkor, Cambodia", "lat": 13.4125, "lon": 103.8670},
		{"name": "Giza, Egypt", "lat": 29.9773, "lon": 31.1325},
		{"name": "Luxor, Egypt", "lat": 25.6989, "lon": 32.6421},
		{"name": "Istanbul, Turkey", "lat": 41.0082, "lon": 28.9784},
		{"name": "Jerusalem", "lat": 31.7767, "lon": 35.2345},
		{"name": "Prague, Czechia", "lat": 50.0755, "lon": 14.4178},
		{"name": "Vienna, Austria", "lat": 48.2082, "lon": 16.3738},
		{"name": "Florence, Italy", "lat": 43.7731, "lon": 11.2558},
		{"name": "Moscow, Russia", "lat": 55.7539, "lon": 37.6208},
		{"name": "Beijing, China", "lat": 39.9042, "lon": 116.4074},
		{"name": "Kyoto, Japan", "lat": 35.0116, "lon": 135.7681},
		{"name": "Agra, India", "lat": 27.1751, "lon": 78.0421},
	]
	# National capitals and territories are searchable without a network.
	var known_names := {}
	for place in places:
		known_names[str(place["name"]).to_lower()] = true
	for place in CapitalCatalog.additional_places():
		if not known_names.has(str(place["name"]).to_lower()):
			places.append(place)
			known_names[str(place["name"]).to_lower()] = true
	# A preset city resolves to its curated origin, so searching "Tokyo"
	# opens the same view as its quick pick.
	for place in places:
		var at := PresetViews.origin_for_name(str(place["name"]))
		if at != Vector2.INF:
			place["lat"] = at.x
			place["lon"] = at.y
	return places

## One-tap presets for the map picker: [chip label, place name, lat, lon].
## Chosen to contrast (Haussmann Paris, neon Tokyo, Gulf towers, Nordic
## waterfront, alpine, coast) so they double as test scenarios. Each
## pin is its PresetViews origin, so it opens on the curated view.
static func quick_picks() -> Array:
	var out: Array = []
	for row in PresetViews.ROWS:
		out.append([str(row["label"]), str(row["name"]), float(row["lat"]), float(row["lon"])])
	var by_name := {}
	for place in known_places():
		by_name[str(place["name"]).to_lower()] = place
	for place in CapitalCatalog.additional_places():
		var selected: Dictionary = by_name.get(str(place["name"]).to_lower(), place)
		out.append([place["label"], place["name"], selected["lat"], selected["lon"]])
	return out

static func suggestions_for(query: String) -> Array:
	var q := query.strip_edges().to_lower()
	var out: Array = []
	if q.length() < 2:
		return out
	var prefix: Array = []
	var contains: Array = []
	for place in known_places():
		var name := str(place["name"]).to_lower()
		if name.begins_with(q):
			prefix.append(place)
		elif name.contains(q):
			contains.append(place)
	out.append_array(prefix)
	out.append_array(contains)
	return out.slice(0, 5)

## Display name of a curated landmark type ("eiffel" -> "Eiffel Tower").
static func landmark_name(type: String) -> String:
	for entry in landmarks():
		if str(entry["type"]) == type:
			return str(entry.get("name", type.capitalize()))
	return type.capitalize()

## The canonical place a named selection starts from: {"name", "lat",
## "lon"} at the place's preset coordinates (its PresetViews origin for
## a curated city, else its gazetteer point), so picking Helsinki starts
## at the same point however it was found. A geocoder spelling with a
## regional suffix ("Helsinki, Uusimaa", "Paris, Ile-de-France") resolves
## to the gazetteer name when its point lies within 50 km of it; a
## same-named place farther away, a street address and any other name
## with no gazetteer entry keep the point they were given.
static func canonical_place(place_name: String, lat: float, lon: float) -> Dictionary:
	var want := place_name.strip_edges().to_lower()
	for place in known_places():
		if str(place["name"]).to_lower() == want:
			return {"name": str(place["name"]), "lat": float(place["lat"]), "lon": float(place["lon"])}
	var city := want.split(",")[0].strip_edges()
	var found: Dictionary = {}
	for place in known_places():
		if str(place["name"]).to_lower().split(",")[0].strip_edges() == city:
			if not found.is_empty():
				return {"name": place_name, "lat": lat, "lon": lon}  # ambiguous name
			found = place
	if not found.is_empty() and WorldScale.xz_from_latlon(
			float(found["lat"]), float(found["lon"]), lat, lon).length() <= 50000.0:
		return {"name": str(found["name"]), "lat": float(found["lat"]), "lon": float(found["lon"])}
	return {"name": place_name, "lat": lat, "lon": lon}

static func known_place(lat: float, lon: float) -> String:
	var view := PresetViews.for_pin(lat, lon)
	if not view.is_empty():
		return str(view["name"])
	var best := INF
	var name := UiTheme.coords(lat, lon)
	for place in known_places():
		if absf(lat - float(place["lat"])) < 0.4 and absf(lon - float(place["lon"])) < 0.4:
			var distance := WorldScale.xz_from_latlon(float(place["lat"]), float(place["lon"]), lat, lon).length_squared()
			if distance < best:
				best = distance
				name = str(place["name"])
	return name

## Curated landmark registry: the places users actually search for by
## name. Each entry renders on the fly as a procedural model
## (LandmarkBuilder) at its true bearing from the viewpoint, clamped
## into the detailed terrain. radius_m is how far the viewpoint may be
## from the site and still get the landmark as its skyline icon (a
## city-centre search for Paris still shows the Eiffel Tower, to the
## south-west where it really is). Aliases match the searched name,
## which is the strongest signal: "Turun tuomiokirkko, 1" is the
## cathedral whatever pin the geocoder returned.
static func landmarks() -> Array:
	if _all_landmarks.is_empty():
		var all := _core_landmarks()
		all.append_array(LandmarkRegistries.entries())
		all.append_array(_regional_extras())
		_core_count = _core_landmarks().size()
		_all_landmarks = all
		_by_type.clear()
		for entry in all:
			if not _by_type.has(str(entry["type"])):
				_by_type[str(entry["type"])] = entry
	return _all_landmarks

## Regional-tier entries with their models in the core landmark classes:
## seen beside a core icon (Riddarholmen from Monteliusvägen, next to
## City Hall), never ahead of it.
static func _regional_extras() -> Array:
	return [
		{"type": "riddarholmen", "name": "Riddarholmen Church", "lat": 59.324668, "lon": 18.064595, "radius_m": 3000.0,
			"wiki_title": "Riddarholmen Church", "height_m": 90.0, "clear_m": 50.0, "yaw_deg": -13.2, "kind": "Church",
			"aliases": ["riddarholmen church", "riddarholmskyrkan"]},
	]

## Built once: the lookups below loop the registry on every call.
static var _all_landmarks: Array = []
static var _by_type: Dictionary = {}
static var _core_count := 0

static func _core_landmarks() -> Array:
	return [
		{"type": "turku_cathedral", "name": "Turku Cathedral", "lat": 60.45245, "lon": 22.278549, "radius_m": 3000.0,
			"wiki_title": "Turku Cathedral", "height_m": 101.0, "yaw_deg": 2.2, "clear_m": 52.0,
			"ultra_registry_limit": 26,
			"aliases": ["turun tuomiokirkko", "turku cathedral", "åbo domkyrka"]},
		# The origin is the mapped church's centre, turned with the mapped
		# front (stair, wings and the pavilions' fronts); the model builds
		# the wings, pavilions and the Alexander II statue (model_rects_m).
		{"type": "helsinki_cathedral", "name": "Helsinki Cathedral", "lat": 60.170382, "lon": 24.952182, "radius_m": 5000.0,
			"wiki_title": "Helsinki Cathedral", "height_m": 62.0, "yaw_deg": -2.6, "base_at_m": [-30.0, 84.0],
			"ultra_registry_limit": 26,
			"model_rects_m": [[0.0, 36.0, 67.0, 22.0], [0.6, 97.0, 11.0, 10.0]],
			"aliases": ["helsingin tuomiokirkko", "helsinki cathedral", "helsingfors domkyrka"]},
		{"type": "eiffel", "name": "Eiffel Tower", "lat": 48.8584, "lon": 2.2945, "radius_m": 9000.0,
			"wiki_title": "Eiffel Tower", "height_m": 330.0, "yaw_deg": 44.2,
			"ultra_registry_limit": 46, "ultra_total_limit": 54,
			"aliases": ["eiffel", "tour eiffel"]},
		{"type": "tokyo", "name": "Tokyo Tower", "lat": 35.6586, "lon": 139.7454, "radius_m": 9500.0,
			"wiki_title": "Tokyo Tower", "height_m": 333.0, "yaw_deg": 34.2,
			"aliases": ["tokyo tower", "tokyo tawā"]},
		{"type": "big_ben", "name": "Big Ben", "lat": 51.5007, "lon": -0.1246, "radius_m": 6000.0,
			"wiki_title": "Big Ben", "height_m": 96.0, "clear_m": 36.0, "yaw_deg": 6.2, "kind": "Clock tower",
			"ultra_registry_limit": 42, "ultra_total_limit": 50,
			"clear_offsets_m": [[0.0, 0.0], [0.0, 45.0], [35.0, 30.0], [-10.0, 90.0], [35.0, 90.0],
				[-45.0, 80.0], [-45.0, 120.0], [-10.0, 140.0], [35.0, 150.0], [-10.0, 190.0],
				[35.0, 200.0], [-10.0, 240.0], [35.0, 245.0], [-28.0, 262.0]],
			"aliases": ["big ben", "elizabeth tower"]},
		{"type": "colosseum", "name": "Colosseum", "lat": 41.89019, "lon": 12.49231, "radius_m": 6000.0,
			"wiki_title": "Colosseum", "height_m": 48.0, "yaw_deg": 14.3,
			"aliases": ["colosseum", "colosseo", "coliseum"]},
		{"type": "sagrada", "name": "Sagrada Família", "lat": 41.4036, "lon": 2.1744, "radius_m": 5000.0,
			"wiki_title": "Sagrada Família", "height_m": 172.0, "yaw_deg": -45.0,
			"aliases": ["sagrada", "sagrada familia", "sagrada família"]},
		{"type": "pyramid", "name": "Great Pyramid of Giza", "lat": 29.9792, "lon": 31.1342, "radius_m": 13000.0,
			"wiki_title": "Great Pyramid of Giza", "height_m": 139.0,
			"aliases": ["pyramid", "giza", "khufu", "cheops"]},
		{"type": "statue_liberty", "skyline_priority": 3, "name": "Statue of Liberty", "lat": 40.6892, "lon": -74.0445, "radius_m": 7000.0,
			"wiki_title": "Statue of Liberty", "height_m": 93.0, "yaw_deg": -33.1,
			"aliases": ["statue of liberty", "lady liberty"]},
		{"type": "sydney_opera", "name": "Sydney Opera House", "lat": -33.8568, "lon": 151.2153, "radius_m": 5000.0,
			"wiki_title": "Sydney Opera House", "height_m": 65.0, "yaw_deg": 13.3,
			"aliases": ["sydney opera", "opera house, sydney"]},
		# Preset skylines (yaw_deg turns the model onto its real bearing).
		{"type": "burj_khalifa", "name": "Burj Khalifa", "lat": 25.1972, "lon": 55.2744, "radius_m": 8000.0,
			"wiki_title": "Burj Khalifa", "height_m": 828.0, "clear_m": 90.0, "yaw_deg": -24.1, "kind": "Skyscraper",
			"aliases": ["burj khalifa", "burj dubai"]},
		# Lower Manhattan's streets run close to the Midtown grid (29°).
		{"type": "one_wtc", "name": "One World Trade Center", "lat": 40.7130, "lon": -74.0132, "radius_m": 6000.0,
			"wiki_title": "One World Trade Center", "height_m": 541.3, "clear_m": 50.0, "yaw_deg": 29.0, "ultra_registry_limit": 24,
			"kind": "Skyscraper", "aliases": ["one world trade", "one wtc", "freedom tower"]},
		{"type": "empire_state", "skyline_priority": 3, "name": "Empire State Building", "lat": 40.7484, "lon": -73.9857, "radius_m": 6000.0,
			"wiki_title": "Empire State Building", "height_m": 443.2, "clear_m": 70.0, "yaw_deg": 29.0, "ultra_registry_limit": 24,
			"kind": "Skyscraper", "aliases": ["empire state"]},
		{"type": "salute", "name": "Santa Maria della Salute", "lat": 45.43068, "lon": 12.33472, "radius_m": 3500.0,
			"wiki_title": "Santa Maria della Salute", "height_m": 60.0, "clear_m": 44.0, "yaw_deg": 200.0,
			"clear_rect_m": [0.0, -8.0, 54.0, 82.0],
			"ultra_registry_limit": 46, "ultra_total_limit": 52,
			"kind": "Basilica", "aliases": ["santa maria della salute", "basilica della salute"]},
		{"type": "monte_carlo_casino", "name": "Monte Carlo Casino", "lat": 43.739009, "lon": 7.428201, "radius_m": 2500.0,
			"wiki_title": "Monte Carlo Casino", "height_m": 34.0, "clear_m": 60.0, "yaw_deg": -53.0,
			"kind": "Casino", "aliases": ["monte carlo casino", "casino de monte-carlo", "casino de monte carlo"]},
		{"type": "gwanghwamun", "name": "Gwanghwamun", "lat": 37.575928, "lon": 126.976817, "radius_m": 3000.0,
			"wiki_title": "Gwanghwamun", "height_m": 19.0, "clear_m": 30.0, "kind": "Palace gate",
			"aliases": ["gwanghwamun", "광화문"]},
		{"type": "banff_springs", "name": "Banff Springs Hotel", "lat": 51.1643, "lon": -115.5618, "radius_m": 3000.0,
			"wiki_title": "Banff Springs Hotel", "height_m": 59.5, "clear_m": 120.0, "yaw_deg": 225.0,
			"kind": "Hotel", "aliases": ["banff springs"]},
		{"type": "stockholm_city_hall", "name": "Stockholm City Hall", "lat": 59.32748, "lon": 18.05485, "radius_m": 4000.0,
			"wiki_title": "Stockholm City Hall", "height_m": 106.0, "clear_m": 75.0, "yaw_deg": -7.5,
			"clear_rect_m": [0.0, 0.0, 72.0, 42.0], "kind": "City hall",
			# A hero city with about 70 hand-built landmarks: Ultra builds
			# the 48 that matter most for the view (skyline items first,
			# then nearest) and leaves room for 8 bridges. The other
			# Stockholm primaries carry the same budget
			# (LandmarkRegistrySwedenStockholm).
			"ultra_registry_limit": 48, "ultra_total_limit": 56,
			"aliases": ["stockholm city hall", "stadshuset"]},
		# Bridges: built along their axis (span_m long, yaw_deg turning the
		# model's +X onto it) at sea level (base: sea). yaw_deg is the true
		# bearing of +X minus 90: Golden Gate's deck runs 355 deg, +X points
		# north (265) so the model's -X south pier stands at the south end.
		{"type": "golden_gate", "name": "Golden Gate Bridge", "lat": 37.8197, "lon": -122.4786, "radius_m": 8000.0,
			"wiki_title": "Golden Gate Bridge", "height_m": 227.0, "clear_m": 20.0, "yaw_deg": 265.0,
			"span_m": 2040.0, "base": "sea", "kind": "Bridge", "aliases": ["golden gate bridge"]},
		{"type": "tower_bridge", "skyline_priority": 9, "name": "Tower Bridge", "lat": 51.5055, "lon": -0.0754, "radius_m": 5000.0,
			"wiki_title": "Tower Bridge", "height_m": 65.0, "clear_m": 30.0, "yaw_deg": 95.0,
			"span_m": 256.0, "base": "sea", "kind": "Bridge", "aliases": ["tower bridge"]},
		{"type": "brooklyn_bridge", "skyline_priority": 3, "name": "Brooklyn Bridge", "lat": 40.7056, "lon": -73.9964, "radius_m": 5000.0,
			"wiki_title": "Brooklyn Bridge", "height_m": 84.3, "clear_m": 22.0, "yaw_deg": 46.0,
			"span_m": 1132.0, "base": "sea", "kind": "Bridge", "aliases": ["brooklyn bridge"]},
		{"type": "sydney_harbour_bridge", "name": "Sydney Harbour Bridge", "lat": -33.8523, "lon": 151.2106,
			"radius_m": 5000.0, "wiki_title": "Sydney Harbour Bridge", "height_m": 134.0, "clear_m": 40.0,
			"yaw_deg": -73.0, "span_m": 1149.0, "base": "sea", "kind": "Bridge",
			"aliases": ["sydney harbour bridge", "harbour bridge"]},
		{"type": "bixby_creek_bridge", "name": "Bixby Creek Bridge", "lat": 36.3714, "lon": -121.9019, "radius_m": 2000.0,
			"wiki_title": "Bixby Creek Bridge", "height_m": 79.0, "clear_m": 12.0, "yaw_deg": 68.4,
			"span_m": 218.0, "kind": "Bridge", "aliases": ["bixby creek bridge", "bixby bridge"]},
	]

static func distance_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
	var east := (lon2 - lon1) * 111320.0 * cos(deg_to_rad(lat1))
	var north := (lat2 - lat1) * 110540.0
	return Vector2(east, north).length()

## Registry entry for this viewpoint/search, or {} for none. A name
## match wins outright; otherwise the nearest site inside its radius
## (the core landmarks, then `icon` entries, then the rest).
static func landmark_entry(lat: float, lon: float, name: String) -> Dictionary:
	var lowered := name.to_lower()
	var named: Dictionary = {}
	var named_len := 0
	var named_dist := INF
	for entry in landmarks():
		# A secondary entry (a capital bridge) answers its name only near its
		# own site: "Pont Neuf" searched in Toulouse is not Paris's.
		if entry.get("secondary", false) \
				and distance_m(lat, lon, float(entry["lat"]), float(entry["lon"])) > float(entry["radius_m"]):
			continue
		var dist := distance_m(lat, lon, float(entry["lat"]), float(entry["lon"]))
		var candidates: Array = (entry["aliases"] as Array).duplicate()
		candidates.append(str(entry.get("name", "")).to_lower())
		for alias in candidates:
			# The longest alias (or the entry's own name) wins:
			# "louvre pyramid" over "pyramid".
			var alen := str(alias).length()
			if alen > named_len and lowered.contains(str(alias)):
				named = entry
				named_len = alen
				named_dist = dist
			elif alen == named_len and alen > 0 and dist < named_dist \
					and lowered.contains(str(alias)):
				# The same name standing in two cities (Cleopatra's
				# Needle): the one at the viewpoint wins the tie.
				named = entry
				named_dist = dist
	if not named.is_empty():
		return named
	# The original icons outrank the regional batches (a Paris centre is
	# the Eiffel Tower, not the nearer Notre-Dame), then the regional
	# `icon` entries (Athens opens on the Parthenon, not the nearer
	# Zappeion); nearest within a tier.
	var all := landmarks()
	var regional := all.slice(_core_count)
	# A secondary entry (a capital bridge) is never a city's primary icon.
	regional = regional.filter(func(e: Dictionary) -> bool: return not e.get("secondary", false))
	var icons := regional.filter(func(e: Dictionary) -> bool: return bool(e.get("icon", false)))
	for tier in [all.slice(0, _core_count), icons, regional]:
		var best: Dictionary = {}
		var best_dist := INF
		for entry in tier:
			var d := distance_m(lat, lon, float(entry["lat"]), float(entry["lon"]))
			if d <= float(entry["radius_m"]) and d < best_dist:
				best = entry
				best_dist = d
		if not best.is_empty():
			return best
	return {}

static func landmark_for(lat: float, lon: float, name: String) -> String:
	var entry := landmark_entry(lat, lon, name)
	return str(entry.get("type", "none")) if not entry.is_empty() else "none"

## Registry entry of `type`, {} when unknown. Optional fields: yaw_deg
## (the model turned clockwise from its built frame, +X east and −Z
## north; default 0), clear_m (cleared grounds, default 68) and kind
## (the callout label when it stands beside the primary), base_drop_m
## (a hanging crag's depth; lifts a ground-anchored model), base_half_m
## (ground-sampling radius), and base_asl_m (base: absolute's fixed datum).
static func entry_for_type(type: String) -> Dictionary:
	landmarks()
	return _by_type.get(type, {})

## Every other registry landmark whose radius covers the viewpoint: the
## second and third icons of a skyline (LandmarkSites builds them as
## candidates beside the primary).
static func registry_extras(lat: float, lon: float, primary_type: String) -> Array:
	var out: Array = []
	for entry in landmarks():
		if str(entry["type"]) != primary_type \
				and distance_m(lat, lon, float(entry["lat"]), float(entry["lon"])) <= float(entry["radius_m"]):
			out.append(entry)
	return out
