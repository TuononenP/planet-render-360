class_name AtmosphereRig
extends Node3D

## Sun, sky, aerial haze and clouds for the 360 view (T6.1 / T6.4).
## View360 owns the UI and drives this rig only through its state API
## (set_time / set_weather / set_season / set_quality); every light,
## sky, fog and cloud value lives here. Golden-hour Paris (PRD §3.3)
## is the 17:00 keyframe of that state, not a fixed grade.
##
## The sky is one cheap sky shader: a Rayleigh-ish zenith -> horizon
## gradient, a warm sun-side band and halo at low sun, a sun disc, and
## an FBM cloud deck projected on a dome whose coverage follows the
## live cloud-cover %. No cloud geometry exists, so nothing can facet
## (PRD AC-11). Octave count is tier-gated by RenderSettings.
## Twilight adds Earth's shadow and the Belt of Venus opposite the sun;
## night adds stars, the Milky Way and the real moon (position and
## phase; moonlight follows the lit fraction). Each season
## (SkyPalette.SEASON_SKY) shifts sky hues, haze and cloud shape.
##
## Weather (WeatherLook) sets more than the deck: visibility (fog, rain
## and snow at their real murk), how far the direct sun dims, how soft
## the shadows go as the diffuse sky takes over, ambient and exposure,
## and dark blue-green storm bases. Thunderstorms add LightningRig.
##
## The sun is the real one (T6.2): SolarPosition from latitude,
## longitude, date and UTC time. The hour is the place's local clock
## time (UTC offset from the weather service, else longitude / 15);
## without an explicit date the selected season's mid-month day is used
## (hemisphere-aware). Sky, haze and light key off the solar elevation:
## it maps onto the reference day arc (DAY_DEG / NIGHT_DEG) and that
## arc's equivalent hour picks the colour keyframes, so the Paris
## golden-hour grade (the 17:00 keyframes, sun 12.4° up in the
## afternoon) is one state any place reaches at its own golden hour.
##
## Aerial perspective: fog takes the sky's own horizon colour (cooler
## and bluer than the sun-side glow) plus Godot's aerial-perspective
## sampling of the sky radiance, so distant ridges fade to blue-grey
## while the sun side keeps a warm haze — never a cream wall.

## Fallback cover until live weather lands: fair-weather cumulus.
const DEFAULT_COVER := 30.0
## Clear-air haze extinction per metre: ~36% at 10 km, ~74% at 30 km,
## so ridges 5-30 km away stay legible as hazed silhouettes.
const HAZE_PER_M := 4.5e-5
## Seconds between cloud-drift uniform steps. Drift is slow enough
## that 4 Hz steps are invisible on desktop, and the sky radiance map is
## only re-filtered when a uniform changes (TIME would dirty it per frame).
## Mobile steps much slower so its radiance cubemap isn't constantly rebuilt.
const DRIFT_STEP_S := 0.25
const MOBILE_DRIFT_STEP_S := 3.0
## Minimum solar change (deg) before the 60 km reflection probe re-captures.
const PROBE_SUN_STEP_DEG := 1.5
## Solar elevation (deg) that maps to the full day arc (+1) and to the
## deepest night (-1). Full night sky (night_amount 1) sits at -9°.
const DAY_DEG := 48.0
const NIGHT_DEG := 20.0
## Afternoon solar elevation of the PRD golden-hour reference grade.
const GOLDEN_ELEV := 12.42
## Lowest pitch the sun light takes, so a sun on the horizon still
## lights the scene instead of grazing it black.
const MIN_LIGHT_PITCH := 6.0
## Top-of-atmosphere sun energy: with the extinction below it lights the
## golden-hour reference (12.4°) at the T6.1 grade's 1.5 and noon ~2.6.
const SUN_E0 := 3.0
## Effective wavelengths (µm) for the R/G/B light channels and the
## Rayleigh / aerosol optical depths at 0.55 µm, fitted so the 12.4° sun
## is the PRD #FFD9A3 (docs: AC-07); aerosol scales with season haze.
const SUN_LAMBDA := [0.62, 0.55, 0.48]
const TAU_RAYLEIGH := 0.07
const TAU_AEROSOL := 0.08

## Kasten–Young relative air mass for a sun `elev_deg` above the horizon.
static func air_mass(elev_deg: float) -> float:
	var e := maxf(elev_deg, -0.5)
	return 1.0 / (sin(deg_to_rad(e)) + 0.50572 * pow(e + 6.07995, -1.6364))

## Direct-beam transmittance per channel (Rayleigh λ⁻⁴ + aerosol λ⁻¹).
static func sun_transmittance(elev_deg: float, haze: float = 1.0) -> Color:
	var m := air_mass(elev_deg)
	var out: Array[float] = []
	for l in SUN_LAMBDA:
		var r := float(l) / 0.55
		out.append(exp(-(TAU_RAYLEIGH * pow(r, -4.0) + TAU_AEROSOL * haze * pow(r, -1.0)) * m))
	return Color(out[0], out[1], out[2])

var sun: DirectionalLight3D
var world_environment: WorldEnvironment
var environment: Environment
var camera_attributes: CameraAttributesPractical
var sky_material: ShaderMaterial
## Render units per metre of the generated world (WorldScale; identity
## since the T7.0 metre cutover); haze density is defined per metre.
var units_per_metre := WorldScale.metres_to_units()
var hour := 17.0
var latitude := 48.8566
var longitude := 2.3522
## Local clock offset from UTC (hours) and whether it came from a real
## source (the weather service) rather than longitude / 15.
var utc_offset_h := 0.0
var utc_offset_known := false
var date := {}
## Current true sun (degrees; azimuth clockwise from north).
var solar_elevation := 0.0
var solar_azimuth := 0.0
var cloud_cover := DEFAULT_COVER
var weather_code := -1
var season: int = LocationData.Season.SUMMER
## Current zenith / anti-sun horizon / haze colours (sRGB), exposed so
## tests and callers can read the state without the shader.
var sky_top_color := Color(0.50, 0.66, 0.80)
var sky_horizon_color := Color(0.86, 0.84, 0.80)
var haze_color := Color(0.80, 0.82, 0.84)
var cloud_shade_color := Color(0.55, 0.58, 0.64)
## How built-up the shown place is (0 countryside .. 1 dense city): scales
## the night skyglow. Set per place (ViewConditions.apply_surface_state).
var city_glow := 0.0
## Skyglow colour at full city and full night (sodium and warm LED mix).
const CITY_SKYGLOW := Color(0.075, 0.05, 0.032)
## Hue of an overcast night deck over a full city (sodium/LED orange-grey).
const CITY_DECK := Color(0.74, 0.63, 0.55)

func set_city_glow(value: float) -> void:
	city_glow = clampf(value, 0.0, 1.0)
	_apply()
## 0 by day -> 1 in full night (stars, Milky Way); twilight peaks as the
## sun crosses the horizon (Earth's shadow, Belt of Venus).
var night_amount := 0.0
var twilight_amount := 0.0
## Live weather's effect on light, haze and particles (WeatherLook).
var weather_look := WeatherLook.for_code(-1, DEFAULT_COVER)
## The real moon at the current hour (SolarPosition.moon) and how far
## it has risen (0 set .. 1 up).
var moon_state := {}
var moon_up := 0.0
## Climate snow lying at the viewpoint (ViewConditions): bright bounce.
var snow_ground := false
var lightning: LightningRig
## Coastal fog lying on the sea (fog weather at a place with a coastline).
var marine: MarineLayer
var _coastal := false
## Valley floor elevation (render Y) for height-based morning/damp mist.
var _valley_floor_y := 0.0
var _valley_has_floor := false
var _valley_arid := false
## CHELSA climate moisture (0..1) and continentality (0..1), plus extended
## live Open-Meteo telemetry (rh, dew_point_c, temp, visibility_m) for FogModel.
var _climate_moisture := 0.55
var _climate_continentality := 0.5
var _weather_details: Dictionary = {}
var _fog_state: Dictionary = {}
var effective_visibility_m := 0.0
## Unified volumetric-haze driver (0..1, fed by HazeRig on Ultra): scales
## fog light energy, directional sun scatter, glow highlight threshold/
## intensity and froxel density together without re-capturing probes.
var haziness := 0.0
var _base_sun_scatter := 0.0
var _base_vol_density := 0.0
## Cached values for the _apply_haziness guard (-1 sentinel: never written yet).
var _last_fog_light_energy := -1.0
var _last_fog_sun_scatter := -1.0
var _last_glow_intensity := -1.0
var _last_vol_density := -1.0

func set_haziness(value: float) -> void:
	var h := clampf(value, 0.0, 1.0)
	if is_equal_approx(h, haziness):
		return
	haziness = h
	_apply_haziness()
var _preset: int = RenderSettings.Preset.HIGH
var _drift := 0.0
var _drift_accum := 0.0
var pause_drift := false
var _flash_on := false
var _flash_sky_gain := 1.0

## Night light: full-moon energy on top of a faint skyglow (airglow,
## starlight, distant towns) that keeps moonless nights readable.
const MOON_E := 0.14
const SKYGLOW_E := 0.025
const MOON_COLOR := Color(0.62, 0.72, 0.95)
## Exposure lift in full night: the eye adapts, the scene stays legible.
const NIGHT_EXPOSURE_LIFT := 0.12
## A snowbound winter day (H-7, the January Helsinki reference): snow
## light washes the colour out of facades and lifts the frame, so the
## grade's saturation drops to this share and the exposure rises by
## SNOW_EXPOSURE_LIFT (by day; the night keeps its own lift).
const SNOW_SATURATION := 0.84
const SNOW_EXPOSURE_LIFT := 0.06

## Whether the winter snow grade applies: winter with snow lying.
func snow_graded() -> bool:
	return snow_ground and season == LocationData.Season.WINTER

func _init(preset: int = RenderSettings.Preset.HIGH) -> void:
	name = "AtmosphereRig"
	_build_sun()
	_build_environment()
	_build_probe()
	lightning = LightningRig.new()
	add_child(lightning)
	marine = MarineLayer.new()
	add_child(marine)
	set_quality(preset)
	_apply()

func _process(delta: float) -> void:
	if _probe_due > 0.0:
		_probe_due -= delta
		if _probe_due <= 0.0:
			# Any property change re-queues an UPDATE_ONCE capture, which
			# Godot spreads over six frames (one cube face each). The street
			# probes re-capture one per frame: five of them in the same
			# frame spike the frame even though the captures themselves
			# spread over six frames.
			_requeue_probe(probe)
			_probe_queue = _street_probes.duplicate()
	if _probe_queue.size() > 0:
		var sp = _probe_queue.pop_front()
		if sp != null and is_instance_valid(sp) and sp.visible:
			_requeue_probe(sp)
	# Lightning writes the sky only while a flash is lit (it dirties the
	# radiance map); flashes never re-capture the reflection probe.
	if lightning.active or _flash_on:
		lightning.step(delta)
		_push_flash()
	if pause_drift and not RenderQuality.is_forward_plus():
		return
	_drift_accum += delta
	var drift_step := DRIFT_STEP_S if RenderQuality.is_forward_plus() else MOBILE_DRIFT_STEP_S
	if _drift_accum < drift_step:
		return
	# Wind speed scales gently with cover: fair-weather cumulus creep,
	# frontal decks move a little faster. Mobile drives SkyShader via
	# the global `cloud_shadow_drift` uniform so sky_material is not
	# dirtied and Sky.PROCESS_MODE_INCREMENTAL avoids rebuilding the
	# radiance cubemap every drift step.
	_drift = fmod(_drift + _drift_accum * lerpf(0.004, 0.008, cloud_cover / 100.0), 1000.0)
	_drift_accum = 0.0
	if RenderQuality.is_forward_plus():
		sky_material.set_shader_parameter("drift", _drift)
	RenderingServer.global_shader_parameter_set("cloud_shadow_drift", _drift)

# --- State API ---

## Centre of the reflection capture: the viewpoint (camera rig) — call
## once a place is shown; the probe re-renders there. The view probe
## captures from at least VIEW_CAPTURE_AGL_M over the ground: taken at a
## walker's eye among trees and walls, its horizon was that near wall,
## and sea, glass and copper reflected it, dark, until the next capture.
## Lift `probe.position.y` directly and keep `origin_offset = Vector3.ZERO`:
## a non-zero `origin_offset` on the 60 km probe corrupts its Forward+/Metal
## cubemap into pitch-black patches, while `box_projection` is false and the
## 8 km box still covers the whole scene.
func set_probe_origin(pos: Vector3) -> void:
	var capture_y := maxf(pos.y, _ground_y(pos.x, pos.z, pos.y) + VIEW_CAPTURE_AGL_M * units_per_metre)
	probe.position = Vector3(pos.x, capture_y, pos.z)
	probe.origin_offset = Vector3.ZERO
	_place_street_probes(pos)
	lightning.centre = pos
	_refresh_probe()

## Local clock hour (0-24, fractional) at the place; `on_date`
## ({year, month, day}) empty uses the season's mid-month day.
func set_time(hour_f: float, lat: float = latitude, on_date: Dictionary = {}) -> void:
	hour = fposmod(hour_f, 24.0)
	CityLights.hour = hour
	latitude = lat
	date = on_date
	CityLights.month = int(solar_date().get("month", 7))
	_apply()

## Place for the solar position. Without a known UTC offset the clock
## is approximated from longitude until set_utc_offset lands; a new
## place forgets the last one's offset (Tokyo after Paris must not keep
## Paris's clock if its own weather never arrives).
func set_place(lat: float, lon: float) -> void:
	if absf(lat - latitude) > 0.01 or absf(lon - longitude) > 0.01:
		utc_offset_known = false
	latitude = lat
	longitude = lon
	if not utc_offset_known:
		utc_offset_h = _guess_utc_offset(lat, lon)
	_apply()

## Pre-weather UTC offset guess: legal time zones that diverge from
## `roundf(lon / 15.0)` (e.g. Benelux/France/Spain on CET UTC+1 despite
## lying near 0°–7° E, Singapore on UTC+8), overridden once weather loads.
static func _guess_utc_offset(lat: float, lon: float) -> float:
	# Western Europe CET (NL, BE, LU, FR, ES): UTC+1 west of 7.5° E.
	if lat >= 36.0 and lat <= 54.0 and lon >= -9.5 and lon < 7.5:
		# Exclude UK & Ireland (UTC+0) and Portugal (UTC+0).
		if not (lat >= 49.8 and lon < 1.8) and not (lat <= 42.2 and lon < -6.2):
			return 1.0
	# Singapore & Peninsular Malaysia (UTC+8).
	if lat >= 1.0 and lat <= 6.8 and lon >= 99.5 and lon <= 104.6:
		return 8.0
	return roundf(lon / 15.0)

func set_utc_offset(hours: float) -> void:
	utc_offset_h = hours
	utc_offset_known = true
	_apply()

## The date the sun is computed for: the explicit one, else the season's
## mid-month day this year (southern hemisphere six months on).
func solar_date() -> Dictionary:
	if not date.is_empty():
		return date
	var month: int = SkyPalette.SEASON_MONTH[season]
	if latitude < 0.0:
		month = (month + 5) % 12 + 1
	return {"year": int(Time.get_date_dict_from_system().get("year", 2026)),
		"month": month, "day": 15}

func solar_at(hour_f: float) -> Dictionary:
	return SolarPosition.compute(latitude, longitude, solar_date(), hour_f - utc_offset_h)

## Local hour (quarter-hour steps) at which the afternoon sun sinks
## through the golden-hour reference elevation; where it never does
## (polar day or night, low winter sun) the afternoon hour whose sun is
## closest to it.
func golden_hour() -> float:
	var best := 17.0
	var best_err := INF
	var prev := solar_at(12.0)
	for i in range(49, 97):
		var h := float(i) * 0.25
		var sp := solar_at(h)
		var err := absf(float(sp["elevation"]) - GOLDEN_ELEV)
		if float(prev["elevation"]) >= GOLDEN_ELEV and float(sp["elevation"]) < GOLDEN_ELEV \
				and float(sp["hour_angle"]) > 0.0:
			# The nearer of the two steps either side of the crossing.
			return h - 0.25 if float(prev["elevation"]) - GOLDEN_ELEV < err else h
		if err < best_err and float(sp["hour_angle"]) > 0.0:
			best_err = err
			best = h
		prev = sp
	return best

## Open-Meteo weather code + cloud cover %. Coverage drives the cloud
## deck itself; the code sets visibility, light and lightning.
func set_weather(code: int, cover: float, details: Dictionary = {}) -> void:
	weather_code = code
	cloud_cover = clampf(cover, 0.0, 100.0)
	_weather_details = details
	weather_look = WeatherLook.for_code(code, cloud_cover)
	_apply()

## CHELSA climatological moisture & continentality for FogModel.
func set_climate(moisture: float, arid: bool, continentality: float) -> void:
	_climate_moisture = clampf(moisture, 0.0, 1.0)
	_valley_arid = arid
	_climate_continentality = clampf(continentality, 0.0, 1.0)
	_apply()

## Snow lying at the viewpoint brightens the ground bounce light.
func set_snow_ground(on: bool) -> void:
	if on != snow_ground:
		snow_ground = on
		_apply()

func set_season(value: int) -> void:
	season = LocationData.clamp_season(value)
	CityLights.month = int(solar_date().get("month", 7))
	_apply()

## Shadow reach/softness, cloud octaves and the tier's renderer
## features (RenderQuality) for a RenderSettings preset.
func set_quality(preset: int) -> void:
	_preset = RenderSettings.clamp_preset(preset)
	sun.directional_shadow_max_distance = RenderSettings.shadow_distance_for(_preset, RenderQuality.is_forward_plus())
	sun.shadow_blur = RenderSettings.shadow_blur_for(_preset)
	sky_material.set_shader_parameter("octaves", RenderSettings.cloud_octaves_for(_preset, RenderQuality.is_forward_plus()))
	# Mobile High skips SkyShader's 3-slice parallax cumulus + cirrus + light march.
	sky_material.set_shader_parameter("cloud_quality", _preset if RenderQuality.is_forward_plus() else mini(_preset, 1))
	RenderQuality.apply_environment(environment, _preset)
	if camera_attributes != null:
		RenderQuality.apply_camera_attributes(camera_attributes, _preset)
	RenderQuality.apply_light(sun, _preset)
	sun.shadow_opacity = float(weather_look["shadow_opacity"])
	_update_lightning()
	_set_street_probes(RenderQuality.ultra_desktop(_preset))
	_refresh_probe()
	if is_inside_tree():
		RenderQuality.apply_viewport(get_viewport(), _preset)

func _ready() -> void:
	RenderQuality.apply_viewport(get_viewport(), _preset)

func is_foggy() -> bool:
	return bool(_fog_state.get("foggy", WeatherLook.is_foggy(weather_look)))

## The place's sea level (render Y) and whether it has a coastline: fog
## there lies on the sea as a marine layer (MarineLayer) instead of
## filling the air evenly.
func set_coast(sea_y: float, coastal: bool) -> void:
	_coastal = coastal
	marine.set_sea(sea_y, units_per_metre)
	_apply()

## Sets the local valley/water floor elevation (render Y) for subtle
## height-based mist at low sun and in damp weather; arid places stay clear.
func set_valley_floor(floor_y: float, arid: bool = false) -> void:
	_valley_floor_y = floor_y
	_valley_has_floor = true
	_valley_arid = arid
	_apply()

func _marine_on() -> bool:
	return _coastal and is_foggy() and MarineLayer.supported()

# --- Construction ---

func _build_sun() -> void:
	sun = DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-10, 65, 0)
	sun.light_color = Color(1.0, 0.85, 0.64)  # #FFD9A3
	sun.light_energy = 3.0
	sun.shadow_enabled = true
	if RenderQuality.is_forward_plus():
		sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
		# Splits weighted to the near field (eye 30 m): cascades end at
		# ~4% / 15% / 42% of the shadow reach (≈100 / 360 / 1000 m on High)
		# instead of 10/20/50%, so street-level shadows get most texels.
		sun.directional_shadow_split_1 = 0.04
		sun.directional_shadow_split_2 = 0.15
		sun.directional_shadow_split_3 = 0.42
		sun.directional_shadow_blend_splits = true
	else:
		# Mobile uses 2 splits (half the shadow draw calls) with a 12% near
		# split (~120 m at 1000 m reach) so street-level shadows stay crisp.
		sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
		sun.directional_shadow_split_1 = 0.12
		sun.directional_shadow_blend_splits = false
	sun.shadow_bias = 0.06
	sun.shadow_normal_bias = 1.2
	add_child(sun)

func _build_environment() -> void:
	world_environment = WorldEnvironment.new()
	environment = Environment.new()
	environment.background_mode = Environment.BG_SKY
	var shader := Shader.new()
	shader.code = SkyShader.CODE
	sky_material = ShaderMaterial.new()
	sky_material.shader = shader
	if not RenderQuality.is_forward_plus():
		sky_material.set_shader_parameter("cloud_lut", MobileLuts.cloud_lut())
		sky_material.set_shader_parameter("use_cloud_lut", 1.0)
	var sky := Sky.new()
	sky.sky_material = sky_material
	# Uniform-driven updates only (see DRIFT_STEP_S): spread the
	# radiance re-filter over frames, small map — it only feeds
	# ambient light and rough reflections.
	sky.process_mode = Sky.PROCESS_MODE_INCREMENTAL
	sky.radiance_size = Sky.RADIANCE_SIZE_128
	environment.sky = sky
	# Ambient sky light, AgX grade, glow and haze model (every tier).
	PostGrade.apply(environment)
	world_environment.environment = environment
	camera_attributes = CameraAttributesPractical.new()
	world_environment.camera_attributes = camera_attributes
	add_child(world_environment)

# --- State -> light / sky / fog ---

## Reflections of the real surroundings for water, wet ground and
## glass (Mobile has no SSR; on Forward+ SSR refines it on screen):
## one cubemap rendered from the viewpoint,
## re-rendered only when the light changes (time, weather, season,
## place) — never per frame. No box projection: the reflected city and
## hills sit at their true (far) distance, which is what water and
## windows at street scale show.
var probe: ReflectionProbe
var _probe_due := 0.0
var _probe_key: Array = []
var _probe_elev := 999.0
var _probe_az := 999.0
var _sky_key: Array = []
var _sky_elev := 999.0
var _sky_az := 999.0
const SKY_SUN_STEP_DEG := 0.5
## Street probes waiting for their re-capture, one per frame after the
## debounce (the view probe re-captures with the first).
var _probe_queue: Array = []
const PROBE_DEBOUNCE_S := 0.4

## Re-queues one UPDATE_ONCE capture by toggling a capture-affecting
## property (max_distance by 0.5 m): Godot 4's intensity setter updates
## only the instance uniform and does not mark the reflection atlas dirty.
func _requeue_probe(p: ReflectionProbe) -> void:
	if p == null or not is_instance_valid(p):
		return
	var base := floorf(p.max_distance)
	p.max_distance = base + (0.5 if p.max_distance - base < 0.25 else 0.0)
## Lowest capture height of the view probe over the ground: over the
## trees and low roofs, so its horizon is the far scenery and sky.
const VIEW_CAPTURE_AGL_M := 30.0

func _build_probe() -> void:
	probe = ReflectionProbe.new()
	probe.name = "ViewReflections"
	probe.update_mode = ReflectionProbe.UPDATE_ONCE
	# The box covers everything the capture reaches: a smaller box ended in
	# a hard line on the far sea, the sky's bright radiance past it.
	probe.size = Vector3(60000.0, 8000.0, 60000.0) * units_per_metre
	probe.max_distance = 30000.0 * units_per_metre
	probe.box_projection = false
	# Probe shadow passes on Forward+/Metal can emit NaNs into the radiance
	# cubemap, which GGX prefiltering smears into black patches on roofs,
	# facades and paving.
	probe.enable_shadows = false
	probe.ambient_mode = ReflectionProbe.AMBIENT_DISABLED
	probe.mesh_lod_threshold = 4.0
	add_child(probe)

func _refresh_probe() -> void:
	if probe != null:
		_probe_key.clear()
		_probe_due = PROBE_DEBOUNCE_S

## Refresh the 60 km reflection probe only when lighting/weather/place
## actually changed enough to matter (not on every 15 s live-clock tick).
func _maybe_refresh_probe() -> void:
	if probe == null:
		return
	var key := [snappedf(latitude, 0.01), snappedf(longitude, 0.01), season,
		weather_code, roundi(cloud_cover / 5.0), _preset, snow_ground,
		snappedf(city_glow, 0.1)]
	var sun_moved := absf(solar_elevation - _probe_elev) >= PROBE_SUN_STEP_DEG \
		or absf(wrapf(solar_azimuth - _probe_az, -180.0, 180.0)) >= PROBE_SUN_STEP_DEG
	if key != _probe_key or sun_moved:
		_probe_key = key
		_probe_elev = solar_elevation
		_probe_az = solar_azimuth
		_probe_due = PROBE_DEBOUNCE_S

## Desktop Ultra: box-projected probes around the eye, so glass and wet
## paving nearby reflect the street itself rather than the sky-scale
## capture. A smaller probe wins inside its box; past them the view probe
## still holds. Refreshed with it (one probe property change re-captures).
const STREET_PROBE_OFFSETS: Array[Vector3] = [Vector3(0, 0, 0), Vector3(140, 0, 0),
	Vector3(-140, 0, 0), Vector3(0, 0, 140), Vector3(0, 0, -140)]
const STREET_PROBE_SIZE_M := Vector3(160.0, 90.0, 160.0)
## A street box reaches this far below its street (kerbs, slopes).
const STREET_BELOW_M := 4.0
## Eye height over the street assumed when no ground is known.
const STREET_EYE_M := 30.0
## Above this height over the ground (drone / aerial views), the eye is
## over the rooftops looking across open water and city rather than down
## a street canyon: hide the box-projected street probes so the sky-scale
## view probe holds everywhere. Otherwise their high capture origin bends
## upward water reflections onto the box side walls below it, sampling
## the dark sea and ground below the horizon as dark smears on the water.
const STREET_PROBE_MAX_AGL_M := 50.0
var _street_probes: Array[ReflectionProbe] = []
var _street_eye := Vector3.ZERO
## Ground height (render Y) at (x, z), set by the view once its ground is
## known: each street box stands on the street under it.
var ground_at: Callable

func _set_street_probes(on: bool) -> void:
	# Already in the wanted state (probes present exactly when on).
	if on != _street_probes.is_empty():
		return
	for sp in _street_probes:
		sp.queue_free()
	_street_probes.clear()
	if not on:
		return
	for off in STREET_PROBE_OFFSETS:
		var sp := ReflectionProbe.new()
		sp.name = "StreetReflections"
		sp.update_mode = ReflectionProbe.UPDATE_ONCE
		sp.size = STREET_PROBE_SIZE_M * units_per_metre
		sp.box_projection = true
		sp.blend_distance = 20.0 * units_per_metre
		sp.max_distance = 600.0 * units_per_metre
		# Near-ground probe shadow passes on Forward+/Metal can emit NaNs into
		# the radiance cubemap, turning nearby asphalt, gravel and timber black.
		sp.enable_shadows = false
		sp.ambient_mode = ReflectionProbe.AMBIENT_DISABLED
		add_child(sp)
		_street_probes.append(sp)
	_place_street_probes(_street_eye)

## Each street box stands on the street under it (STREET_BELOW_M into
## the ground), and captures from the eye's height over its own street,
## kept inside the box: box projection then lines the reflections up
## with the street the glass and paving face.
func _place_street_probes(eye: Vector3 = _street_eye) -> void:
	_street_eye = eye
	var m := units_per_metre
	var eye_ground := _ground_y(eye.x, eye.z, eye.y - STREET_EYE_M * m)
	var aerial := eye.y - eye_ground > STREET_PROBE_MAX_AGL_M * m
	for i in _street_probes.size():
		var sp := _street_probes[i]
		sp.visible = not aerial
		var at := eye + STREET_PROBE_OFFSETS[i] * m
		var street := _ground_y(at.x, at.z, eye_ground)
		var bottom := street - STREET_BELOW_M * m
		sp.position = Vector3(at.x, bottom + STREET_PROBE_SIZE_M.y * 0.5 * m, at.z)
		var capture := street + clampf(eye.y - eye_ground, 1.5 * m,
			(STREET_PROBE_SIZE_M.y - STREET_BELOW_M - 1.0) * m)
		sp.origin_offset = Vector3(0.0, capture - sp.position.y, 0.0)

func _ground_y(x: float, z: float, fallback: float) -> float:
	if not ground_at.is_valid():
		return fallback
	var y: Variant = ground_at.call(x, z)
	return float(y) if y is float and not is_nan(y) else fallback

func _apply() -> void:
	var look := weather_look
	var cover := cloud_cover / 100.0
	var overcast := smoothstep(0.7, 1.0, cover)
	var dim := float(look["sun_dim"])
	var darken := float(look["cloud_darken"])
	var s: Dictionary = SkyPalette.season_sky(season, latitude)
	var sp := solar_at(hour)
	solar_elevation = float(sp["elevation"])
	solar_azimuth = float(sp["azimuth"])
	# Day arc of the true sun: >0 by day, <0 at night.
	var arc := clampf(solar_elevation / (DAY_DEG if solar_elevation >= 0.0 else NIGHT_DEG), -1.0, 1.0)
	# Equivalent hour on the reference day for the colour keyframes.
	var arc_h := 12.0 * asin(arc) / PI
	var key_h := (18.0 - arc_h) if float(sp["hour_angle"]) > 0.0 else (6.0 + arc_h)
	var eff := arc
	var night := arc <= -0.08
	if not night:
		# The light pitch floors just above the horizon; its yaw is the
		# real azimuth (node -Z points from the sun to the ground).
		var pitch := clampf(solar_elevation, MIN_LIGHT_PITCH, 90.0)
		sun.rotation_degrees = Vector3(-pitch, 180.0 - solar_azimuth, 0)
		# Direct sun = top-of-atmosphere light × the real path's
		# extinction (air mass from the true elevation), so colour and
		# strength follow the actual sun: white-gold at noon, #FFD9A3 at
		# the golden-hour reference, orange-red at the horizon.
		var tr := sun_transmittance(solar_elevation, float(s["haze"]))
		var mx := maxf(tr.r, maxf(tr.g, tr.b))
		sun.light_color = Color(tr.r / mx, tr.g / mx, tr.b / mx)
		sun.light_energy = maxf(SUN_E0 * tr.g, 0.22) * dim
		moon_up = 0.0
	else:
		_moonlight(dim)
	# A full deck hides the disc: no hard glint on water and glass.
	sun.light_specular = lerpf(1.0, 0.12, overcast)
	# Cloud and rain soften shadows as the diffuse sky takes over.
	sun.shadow_opacity = float(look["shadow_opacity"])
	# The sky's sun keeps its true position below the horizon, so the
	# dusk glow slides down continuously instead of jumping to the moon.
	var solar_dir := SolarPosition.direction(solar_elevation, solar_azimuth)
	# Glow lingers after sunset and fades out by ~20:30.
	var dusk := 1.0 - smoothstep(0.08, 0.5, -arc)
	night_amount = smoothstep(0.12, 0.45, -arc)
	twilight_amount = exp(-pow((arc + 0.05) / 0.12, 2.0))
	var sky := SkyPalette.colors_at(key_h, season, latitude)
	var zenith: Color = sky["zenith"]
	var horizon: Color = sky["horizon"]
	var glow: Color = sky["glow"]
	var low_sun := dusk if night else 1.0 - clampf((eff - 0.15) * 2.0, 0.0, 0.75)
	# Overcast greys the whole dome; brightness follows the day level and
	# a storm deck darkens it further.
	var day_level := 0.12 if night else clampf(0.55 + arc * 1.0, 0.55, 1.0)
	# A city's night deck is lit from below by its lamps: warm, not blue.
	var grey := Color(0.66, 0.69, 0.73).lerp(CITY_DECK, city_glow * night_amount) \
		* day_level * (1.0 - 0.35 * darken)
	zenith = zenith.lerp(grey * 0.92, overcast * 0.9)
	horizon = horizon.lerp(grey * 1.08, overcast * 0.85)
	glow = glow.lerp(horizon, overcast * 0.9)
	sky_top_color = zenith
	sky_horizon_color = horizon
	# Haze is the horizon pulled toward the zenith: cooler and bluer
	# than the horizon line itself, so far ridges read blue-grey.
	haze_color = horizon.lerp(zenith, 0.22)
	var lit := sun.light_color * clampf(0.55 + sun.light_energy * 0.18, 0.4, 1.0)
	var shade := zenith.lerp(horizon, 0.55) * 0.82
	if night:
		# Afterglow: cloud undersides stay sunset-lit, then go moonlit.
		lit = Color(0.16, 0.18, 0.25).lerp(glow * 0.9, dusk * 0.8)
		shade = Color(0.05, 0.06, 0.10).lerp(shade, dusk * 0.6)
	lit = lit.lerp(grey * 1.15, overcast)
	shade = shade.lerp(grey * 0.82, overcast)
	if night_amount > 0.0 and city_glow > 0.0:
		# Skyglow: the city's lights on the cloud base and the low sky,
		# orange-grey, strongest under a full deck; a clear sky keeps a
		# faint dome toward the horizon.
		var g := CITY_SKYGLOW * city_glow * night_amount
		# Snow on the streets throws the lamps' light back up: a snowy
		# city's cloud base glows half as bright again.
		if snow_ground:
			g *= 1.5
		lit += g * lerpf(0.5, 1.6, cover)
		shade += g * lerpf(0.4, 1.3, cover)
		horizon += g * lerpf(0.6, 1.2, overcast)
		zenith += g * lerpf(0.15, 0.9, overcast)
		sky_top_color = zenith
		sky_horizon_color = horizon
		haze_color = horizon.lerp(zenith, 0.22)
	# Storm bases: lower, darker and faintly blue-green underneath.
	shade = shade * (1.0 - 0.5 * darken) * (look["cloud_tint"] as Color)
	lit = lit.lerp(shade, 0.4 * darken)
	cloud_shade_color = shade
	# Ground bounce under the horizon: snow cover reflects most light.
	var ground := Color(0.80, 0.82, 0.86) if snow_ground or look["precip"] == "snow" \
		else Color(0.42, 0.38, 0.33)
	var p := sky_material
	# Skip writing sky uniforms on tiny live-clock ticks that wouldn't visibly
	# change the sky: every write dirties Sky.PROCESS_MODE_INCREMENTAL.
	var sd := solar_date()
	var sky_key := [snappedf(latitude, 0.01), snappedf(longitude, 0.01), season,
		int(sd.get("month", 7)), int(sd.get("day", 15)),
		weather_code, roundi(cloud_cover), _preset, snow_ground,
		snappedf(city_glow, 0.05), _flash_on]
	var sky_sun_moved := absf(solar_elevation - _sky_elev) >= SKY_SUN_STEP_DEG \
		or absf(wrapf(solar_azimuth - _sky_az, -180.0, 180.0)) >= SKY_SUN_STEP_DEG
	if RenderQuality.is_forward_plus() or sky_key != _sky_key or sky_sun_moved:
		_sky_key = sky_key
		_sky_elev = solar_elevation
		_sky_az = solar_azimuth
		p.set_shader_parameter("zenith_color", zenith)
		p.set_shader_parameter("horizon_color", horizon)
		p.set_shader_parameter("glow_color", glow)
		p.set_shader_parameter("ground_color", ground * day_level)
		p.set_shader_parameter("cloud_lit", lit)
		p.set_shader_parameter("cloud_shade", shade)
		p.set_shader_parameter("glow_amount", low_sun * (1.0 - overcast))
		p.set_shader_parameter("sun_disc", (0.0 if night else 1.0) * (1.0 - overcast))
		p.set_shader_parameter("moon", moon_up * (1.0 - overcast))
		p.set_shader_parameter("moon_illum", float(moon_state.get("illum", 1.0)))
		if moon_up > 0.0:
			p.set_shader_parameter("moon_dir", SolarPosition.direction(
				float(moon_state["elevation"]), float(moon_state["azimuth"])))
		p.set_shader_parameter("cloud_cover", cover)
		p.set_shader_parameter("overcast", overcast)
		p.set_shader_parameter("cloud_stretch", float(s["stretch"]))
		p.set_shader_parameter("cloud_soft", float(s["soft"]))
		p.set_shader_parameter("solar_dir", solar_dir)
		p.set_shader_parameter("twilight", twilight_amount * (1.0 - overcast))
		p.set_shader_parameter("night_amount", night_amount)
		p.set_shader_parameter("star_gain", float(s["stars"]))
		p.set_shader_parameter("milky_gain", float(s["milky"]))
		var tilt := deg_to_rad(float(s["milky_tilt"]))
		var yaw := deg_to_rad(float(s["milky_yaw"]))
		p.set_shader_parameter("milky_normal", Vector3(sin(tilt) * cos(yaw), cos(tilt), sin(tilt) * sin(yaw)))
	# Far terrain's cloud shadows follow this deck (TerrainGlsl).
	RenderingServer.global_shader_parameter_set("cloud_shadow_cover", 0.0 if night else cover * (1.0 - overcast))
	RenderingServer.global_shader_parameter_set("cloud_shadow_stretch", float(s["stretch"]))
	RenderingServer.global_shader_parameter_set("cloud_sun_dir", solar_dir)
	# Snow sparkles under a direct sun (ClimateModel.SNOW_GLSL), and at
	# night under the street lamps: the facets glint at any point light,
	# so they come on with the lamps (CityLights.amount_for) and the
	# lamps' own falloff keeps the sparkle in their pools of light.
	# The weather look's shadow opacity carries precipitation and fog, which
	# thicken the deck whatever the reported cover says.
	var direct := smoothstep(0.55, 1.0, float(look["shadow_opacity"]))
	var lamps := CityLights.amount_for(night_amount, twilight_amount) * city_glow
	RenderingServer.global_shader_parameter_set("climate_snow_glint",
		0.8 * lamps if night else (1.0 - overcast) * direct)
	var fog := FogModel.compute(_climate_moisture, _valley_arid, _climate_continentality,
		_weather_details, look, season, float(s["haze"]), overcast, solar_elevation,
		night_amount, _coastal, MarineLayer.supported(), _valley_has_floor)
	_fog_state = fog
	effective_visibility_m = float(fog["effective_visibility_m"])
	var fog_col := haze_color.darkened(0.3 * darken)
	var ice_fog := float(fog["ice_fog"])
	if ice_fog > 0.01:
		fog_col = fog_col.lerp(Color(0.84, 0.89, 0.96), ice_fog * 0.30 * (1.0 - night_amount))
	elif float(fog["dust_haze"]) > 0.01:
		fog_col = fog_col.lerp(Color(0.86, 0.79, 0.68), float(fog["dust_haze"]) * 0.16 * (1.0 - night_amount))
	environment.fog_light_color = fog_col
	# Far valleys fill with the same air (FarSurface).
	var valley_air := environment.fog_light_color.srgb_to_linear()
	RenderingServer.global_shader_parameter_set("valley_haze_col", Vector3(valley_air.r, valley_air.g, valley_air.b))
	RenderingServer.global_shader_parameter_set("valley_haze_amount", float(fog["valley_haze_amount"]))
	RenderingServer.global_shader_parameter_set("valley_haze_scale", float(fog["valley_haze_scale"]))
	environment.fog_density = float(fog["fog_per_m"]) / maxf(units_per_metre, 1e-4)
	var h_dens := float(fog["height_density_per_m"])
	if h_dens > 0.0:
		environment.fog_height = _valley_floor_y + 12.0 * units_per_metre
		environment.fog_height_density = h_dens / maxf(units_per_metre, 1e-4)
	else:
		environment.fog_height_density = 0.0
	RenderingServer.global_shader_parameter_set("far_fog_density", environment.fog_density)
	marine.set_profile(float(fog["marine_top_m"]), float(fog["marine_soft_m"]),
		float(fog["marine_vis_m"]), units_per_metre)
	marine.set_amount(float(fog["marine_amount"]), environment.fog_light_color)
	_base_sun_scatter = 0.0 if night else (0.14 + 0.06 * ice_fog) * low_sun * (1.0 - overcast)
	# Diffuse sky light takes over under cloud; the eye adapts to storms
	# and to the night.
	environment.ambient_light_energy = PostGrade.AMBIENT_ENERGY * float(look["ambient_gain"])
	var snowbound := 1.0 if snow_graded() else 0.0
	environment.tonemap_exposure = PostGrade.EXPOSURE \
		* (1.0 + float(look["exposure_lift"]) + NIGHT_EXPOSURE_LIFT * night_amount
			+ SNOW_EXPOSURE_LIFT * snowbound * (1.0 - night_amount))
	environment.adjustment_saturation = PostGrade.SATURATION * lerpf(1.0, SNOW_SATURATION, snowbound)
	RenderQuality.update_volume(environment, haze_color, bool(fog["foggy"]),
		units_per_metre, float(fog["vol_density_per_m"]))
	_base_vol_density = environment.volumetric_fog_density
	_apply_haziness()
	_update_lightning()
	_maybe_refresh_probe()

func _apply_haziness() -> void:
	if environment == null:
		return
	# Per-property cached-value guard: unchanged values skip the write,
	# so the per-frame calls while an ease settles stay free.
	var fog_light_energy := lerpf(1.0, 1.04, haziness)
	if not is_equal_approx(fog_light_energy, _last_fog_light_energy):
		environment.fog_light_energy = fog_light_energy
		_last_fog_light_energy = fog_light_energy
	var fog_sun_scatter := _base_sun_scatter * lerpf(1.0, 1.18, haziness)
	if not is_equal_approx(fog_sun_scatter, _last_fog_sun_scatter):
		environment.fog_sun_scatter = fog_sun_scatter
		_last_fog_sun_scatter = fog_sun_scatter
	# Keep glow_hdr_threshold >= 1.0 (PostGrade contract) so the sun-side
	# sky dome and clouds never trigger wide screen-space bloom.
	if not is_equal_approx(environment.glow_hdr_threshold, PostGrade.GLOW_THRESHOLD):
		environment.glow_hdr_threshold = PostGrade.GLOW_THRESHOLD
	var glow_intensity := PostGrade.GLOW_INTENSITY * lerpf(1.0, 1.05, haziness)
	if not is_equal_approx(glow_intensity, _last_glow_intensity):
		environment.glow_intensity = glow_intensity
		_last_glow_intensity = glow_intensity
	var vol_density := _base_vol_density * lerpf(1.0, 1.22, haziness)
	if not is_equal_approx(vol_density, _last_vol_density):
		environment.volumetric_fog_density = vol_density
		_last_vol_density = vol_density

## The moon's place at a local clock hour (see solar_at).
func moon_at(hour_f: float) -> Dictionary:
	return SolarPosition.moon(latitude, longitude, solar_date(), hour_f - utc_offset_h)

## Night light from the real moon while it is up, its strength
## following the lit fraction; once it sets only the skyglow remains.
func _moonlight(dim: float) -> void:
	moon_state = SolarPosition.moon(latitude, longitude, solar_date(), hour - utc_offset_h)
	var el := float(moon_state["elevation"])
	moon_up = smoothstep(-0.5, 4.0, el)
	if moon_up > 0.0:
		var pitch := clampf(el, MIN_LIGHT_PITCH, 90.0)
		sun.rotation_degrees = Vector3(-pitch, 180.0 - float(moon_state["azimuth"]), 0)
	else:
		# Skyglow has no source: a high, soft light.
		sun.rotation_degrees = Vector3(-70.0, 180.0 - solar_azimuth, 0)
	sun.light_energy = (SKYGLOW_E + MOON_E * pow(float(moon_state["illum"]), 0.7) * moon_up) * dim
	sun.light_color = MOON_COLOR

## Storm state for the lightning: flashes read strongest at night and
## under the darkest decks.
func _update_lightning() -> void:
	var daylight := smoothstep(-6.0, 15.0, solar_elevation) * float(weather_look["sun_dim"])
	_flash_sky_gain = lerpf(1.0, 0.25, daylight)
	lightning.set_conditions(weather_look, season, daylight, _preset,
		environment.fog_density * units_per_metre)
	if _flash_on and not lightning.active:
		_push_flash()

func _push_flash() -> void:
	_flash_on = lightning.flash_level > 0.0
	sky_material.set_shader_parameter("flash", lightning.flash_level * _flash_sky_gain)
	sky_material.set_shader_parameter("flash_dir", lightning.flash_dir)
	sky_material.set_shader_parameter("flash_spread", lightning.flash_spread)
