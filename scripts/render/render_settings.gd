class_name RenderSettings
extends RefCounted

## User-chosen render quality. One preset trades accuracy for time at
## every costly step: DEM grid resolution (terrain accuracy and mesh
## build time), how many OSM buildings / trees are placed (build time
## and draw cost), and the 360 view's render scale and shadows (frame
## time). Ultra is the default preset on desktop, High on phones.
## Held in memory in Main's RenderSettings instance and persisted as
## JSON in user://settings.json, like CacheStore's history. The same
## file keeps the Appearance choices (accent, Auto accent, layout).

enum Preset { FAST, BALANCED, HIGH, ULTRA }

const PATH := "user://settings.json"
## Tests and automated captures can isolate settings without touching the
## person's preferences, including the one-time migration on load.
static var path_override := ""

static func settings_path() -> String:
	return path_override if not path_override.is_empty() else PATH
## Tier names (plan Open Q2, settled in T7.4): the shipping names stay —
## they say what the user trades — and each tier shows its PRD fidelity
## level (FIDELITY) and §3.1 generation budget in the settings copy.
## Every tier is the same place, layout and hues (AC-12): tiers change
## LOD/texture/shadow cost and wait time, never which real buildings
## exist (past a cap they become impostors). Desktop Ultra
## (RenderQuality.ultra_desktop) may add decorative extras on top —
## shader facades, relief / trim / roof detail out to its 700 m ring —
## but never moves a real building, road or landmark.
const PRESET_NAMES: Array[String] = ["Fast", "Balanced", "High", "Ultra"]
## PRD fidelity level per preset (docs/fidelity-scorecard.md §2).
const FIDELITY: Array[int] = [1, 2, 2, 3]
## §3.1 budgets: first build on broadband and a cached revisit.
const FIRST_BUILD: Array[String] = ["≤20 s", "≤45 s", "≤75 s", "~1–2 min"]
const REVISIT: Array[String] = ["≤3 s", "≤5 s", "≤5 s", "≤8 s"]

## What each tier trades, in plain words, under the picker's quality bar.
## Tiers change wait time and detail, never which real places exist.
const TIER_HINTS: Array[String] = [
	"Quickest to open, lightest on battery",
	"Good detail at a moderate wait",
	"Sharper textures and shadows",
	"The most detail, the longest wait",
]

static func tier_hint(value: int) -> String:
	var tier := clamp_preset(value)
	return "%s · first build %s" % [TIER_HINTS[tier], FIRST_BUILD[tier]]

var preset: int = default_preset()
## Appearance: accent swatch index (Glacier 0 is the default), whether
## Auto lets the sun pick it, and the layout override (0 Auto,
## 1 Compact, 2 Wide).
var accent: int = 0
var accent_auto := false
var layout: int = 0
## The other Appearance, accessibility, Units and Cache choices, by key;
## unset keys read their PREF_DEFAULTS value. A null default follows the
## OS (see UiPrefs.apply).
var prefs := {}
const PREF_DEFAULTS := {
	"theme": 2,  # 0 Night, 1 Day, 2 Match system
	"reduce_motion": null, "solid_panels": null, "high_contrast": null,
	"imperial": false, "dms": false, "clock_12h": false,
	"text_scale": 1.0,
	"onboarded": false,
	"horizon_labels": false, "landmark_callouts": true, "minimap": false, "photo_stamp": true,
	"video_quality": 1,  # VideoRecorder.QUALITY_LONG: 720p, 1080p, Native
	"video_dir": "",  # desktop: the folder videos save to; "" asks every time
	"fps_counter": false,
	"battery_saver": false,
	"haze": null,  # null = Auto (on for desktop Ultra, off otherwise)
}

## Volumetric haze & god-rays are an Ultra desktop (Forward+) extra.
static func haze_allowed(preset_value: int, forward_plus: bool = RenderQuality.is_forward_plus()) -> bool:
	return RenderQuality.ultra_desktop(preset_value, forward_plus)

## Effective haze choice on Ultra (null auto -> true; explicit bool kept).
func haze_pref() -> bool:
	var v: Variant = pref("haze")
	return true if v == null else bool(v)

## Bumped when the desktop default changes; older files migrate once.
const PRESET_VERSION := 1

## Fresh-install preset: what the device's memory affords (MemoryBudget:
## Fast, Balanced or High on phones by their limit), else Ultra on desktop
## (Forward+, where its extras live) unless the GPU is known to be weak.
static func default_preset() -> int:
	var by_memory: int = MemoryBudget.DEFAULT_PRESET[MemoryBudget.tier()]
	if by_memory >= 0:
		return by_memory
	return preset_for_adapter(OS.has_feature("pc"), RenderingServer.get_video_adapter_type(),
		RenderingServer.get_video_adapter_name())

## Ultra needs a fast GPU. A desktop starts on High when it reports a
## software, virtual or non-Apple integrated GPU (Apple's integrated GPUs
## are fast enough). An adapter that reports nothing useful, such as the
## headless dummy renderer, keeps Ultra: a tier is not taken away without
## evidence. This is only the first choice; Settings changes it.
static func preset_for_adapter(pc: bool, adapter_type: int, adapter_name: String) -> int:
	if not pc:
		return Preset.HIGH
	match adapter_type:
		RenderingDevice.DEVICE_TYPE_CPU, RenderingDevice.DEVICE_TYPE_VIRTUAL_GPU:
			return Preset.HIGH
		RenderingDevice.DEVICE_TYPE_INTEGRATED_GPU:
			return Preset.ULTRA if adapter_name.begins_with("Apple") else Preset.HIGH
	return Preset.ULTRA

static func clamp_preset(value: int) -> int:
	return clampi(value, Preset.FAST, Preset.ULTRA)

static func preset_name(value: int) -> String:
	return PRESET_NAMES[clamp_preset(value)]

static func fidelity_for(value: int) -> int:
	return FIDELITY[clamp_preset(value)]

# --- Generation budgets (paid once, as loading/render time) ---

## DEM / GroundTruth posts per side over the 2400 m extent (9.4 m, near
## the z14 DEM's native 6–10 m/px). Preset-INDEPENDENT since T7.0/T7.1:
## every object sits on GroundTruth, so a per-preset grid moved
## buildings, trees and landmarks vertically on a preset switch (AC-12).
## The preset only sets the terrain MESH density (terrain_mesh_posts_for).
const GROUND_POSTS := 256

static func grid_size_for(_value: int) -> int:
	return GROUND_POSTS

## Terrain mesh vertices per side (a LOD knob over the same GroundTruth):
## 25 / 18.9 / 12.6 / 9.4 m spacing on desktop; mobile trims upper tiers
## (128 / 160) since GroundTruth heights and normal maps carry fine slopes.
static func terrain_mesh_posts_for(value: int, forward_plus: bool = RenderQuality.is_forward_plus()) -> int:
	var posts := [96, 128, 192, 256] if forward_plus else [96, 112, 128, 160]
	return posts[clamp_preset(value)]

## z8 far-tile height grid: preset-independent too (the far rings and
## far landmark bases sample it); FarTerrainBuilder.RING_SEGS is the
## per-preset far mesh LOD.
static func far_grid_size_for(_value: int) -> int:
	return 128

## Esri World Imagery zoom per preset (contract §2.3, T2.2): 16 Fast/Balanced,
## 17 High and Ultra. T7.0: the mosaic must cover the 2400 m extent, and
## z18 over 2.4 km is 25–33 tiles a side (6400+ px, >120 MB) — past any
## mobile texture budget — so Ultra shares z17 and spends its time on
## the finer DEM grid instead.
static func satellite_zoom_for(value: int) -> int:
	return [16, 16, 17, 17][clamp_preset(value)]

## Desktop Ultra's inner mosaic: z18 (≈0.3–0.6 m/px) over ~700 m round
## the viewpoint, blended over the main mosaic's fine detail
## (GroundMaterial). Whole at z18 or not at all: no fallback zoom.
const SATELLITE_INNER_ZOOM := 18
const SATELLITE_INNER_SPAN := 7

## Largest mosaic side in tiles (15 × 256 = 3840 px ≤ the 4096 px
## mobile texture limit).
const SATELLITE_MAX_SPAN := 15

## Satellite mosaic span (tiles per side, odd so the viewpoint tile stays
## centred) covering the detailed extent plus one tile of slack for the
## viewpoint's offset inside its tile, at the place's latitude (tiles
## shrink with cos(lat)). Paris: z16 7, z17 13; Turku z17 hits the cap
## (≈2.3 km, the edge band fades to the far drape there).
static func satellite_span_for(value: int, lat: float = 0.0) -> int:
	var zoom := satellite_zoom_for(value)
	var tile_m := 156543.03392 * cos(deg_to_rad(lat)) / pow(2.0, float(zoom)) * 256.0
	var span := int(ceil((WorldScale.DETAILED_EXTENT_M + tile_m) / maxf(tile_m, 1.0)))
	if span % 2 == 0:
		span += 1
	return clampi(span, 3, SATELLITE_MAX_SPAN)

## Real OSM buildings placed, nearest first. T7.0: raised for the 2400 m
## extent (v1 caps covered ~250 m); past LodRing.MERGE_M they merge per
## material, so draw cost stays bounded. Past the cap the farthest real
## buildings become batched impostor masses (T7.3) — never dropped.
## Desktop Ultra (Forward+) affords 10000 inside its longer first build;
## phones keep 6000.
static func max_buildings_for(value: int, forward_plus: bool = RenderQuality.is_forward_plus()) -> int:
	var n: int = 10000 if forward_plus and clamp_preset(value) == Preset.ULTRA \
		else [600, 1200, 2500, 6000][clamp_preset(value)]
	# Fewer on a phone with less memory (MemoryBudget.BUILDING_SCALE).
	return int(n * MemoryBudget.BUILDING_SCALE[MemoryBudget.tier()])

static func vegetation_count_for(value: int, urban: bool) -> int:
	if urban:
		return [70, 120, 170, 380][clamp_preset(value)]
	return [90, 170, 230, 500][clamp_preset(value)]

static func procedural_buildings_for(value: int) -> int:
	return [40, 65, 90, 200][clamp_preset(value)]

# --- Frame budgets (paid every frame in the 360 view) ---

## Ceiling for QualityGovernor: it may step down from here under low
## FPS, and back up to here — never past the user's chosen ceiling.
## Mobile (phones/tablets, `forward_plus == false`) caps High at 85%
## and Ultra at 100%: a tablet panel at native resolution and 120 Hz
## is the thermal wall, and the governor steps down from there when
## the device runs hot. Desktop values are unchanged.
static func render_scale_for(value: int, forward_plus: bool = true) -> float:
	var scales := [0.65, 0.85, 1.0, 1.25] if forward_plus \
		else [0.65, 0.85, 0.85, 1.0]
	return scales[clamp_preset(value)]

## Cap mobile 3D pixel count (~2.8M px) on huge phone/tablet panels;
## paired with FSR 1.0 spatial upscaling (RenderQuality.apply_viewport)
## edges stay crisp while saving ~26% fill-rate and heat.
const MOBILE_PIXEL_BUDGET := 2800000.0
static func render_scale_for_viewport(value: int, forward_plus: bool, vp_size: Vector2i) -> float:
	var base := render_scale_for(value, forward_plus)
	if forward_plus or vp_size.x <= 0 or vp_size.y <= 0:
		return base
	var area := float(vp_size.x) * float(vp_size.y)
	var cap := sqrt(MOBILE_PIXEL_BUDGET / maxf(area, 1.0))
	return minf(base, clampf(cap, 0.65, base))

static func shadows_for(value: int) -> bool:
	return clamp_preset(value) > Preset.FAST

## Shadow reach (metres) and softness per preset; only Ultra pays for
## far, sharp shadows. Mobile uses tighter reach (600–1400 m) paired with
## its 1024/2048 atlas so street shadows stay crisp at 1/4 the bandwidth.
static func shadow_distance_for(value: int, forward_plus: bool = RenderQuality.is_forward_plus()) -> float:
	var reach := [2400.0, 2400.0, 2400.0, 4000.0] if forward_plus \
		else [600.0, 600.0, 1000.0, 1400.0]
	return reach[clamp_preset(value)]

static func shadow_blur_for(value: int) -> float:
	return [1.8, 1.8, 1.8, 1.0][clamp_preset(value)]

## FBM octaves for the sky shader's cloud deck (AtmosphereRig): the
## per-pixel sky cost. Coverage and colour are identical at every tier;
## only fine edge detail changes. Mobile High drops one octave: the
## dome fills much of a tablet frame when the user looks up.
static func cloud_octaves_for(value: int, forward_plus: bool = true) -> int:
	var octaves := [3, 4, 5, 5] if forward_plus else [3, 4, 4, 5]
	return octaves[clamp_preset(value)]

static func apply_preset(data: LocationData, value: int) -> void:
	data.quality_preset = clamp_preset(value)
	data.grid_size = grid_size_for(value)
	data.far_grid_size = far_grid_size_for(value)

func apply_to(data: LocationData) -> void:
	apply_preset(data, preset)

func load_settings() -> void:
	var path := settings_path()
	if not FileAccess.file_exists(path):
		return
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	if parsed is Dictionary:
		# Never above what this device's memory runs (MemoryBudget).
		preset = MemoryBudget.cap_preset(clamp_preset(int(parsed.get("preset", default_preset()))))
		if int(parsed.get("preset_version", 0)) < PRESET_VERSION:
			# Files saved while High was the desktop default move to Ultra once.
			if preset == Preset.HIGH:
				preset = default_preset()
			save_settings({"preset": preset, "preset_version": PRESET_VERSION})
		accent = clampi(int(parsed.get("accent", 0)), 0, UiTheme.ACCENTS.size() - 1)
		accent_auto = bool(parsed.get("accent_auto", false))
		layout = clampi(int(parsed.get("layout", 0)), 0, 2)
		for key in PREF_DEFAULTS:
			if parsed.has(key):
				prefs[key] = parsed[key]

## Merges `changes` into the saved file, so saving one choice never
## resets another that this instance never loaded.
func save_settings(changes: Dictionary) -> void:
	var saved := {}
	var path := settings_path()
	if FileAccess.file_exists(path):
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if parsed is Dictionary:
			saved = parsed
	saved.merge(changes, true)
	if not AtomicFile.write_text(path, JSON.stringify(saved)):
		push_warning("RenderSettings: cannot write %s" % path)

func set_preset(value: int) -> void:
	preset = MemoryBudget.cap_preset(clamp_preset(value))
	save_settings({"preset": preset, "preset_version": PRESET_VERSION})

func set_accent(index: int, auto: bool) -> void:
	accent = clampi(index, 0, UiTheme.ACCENTS.size() - 1)
	accent_auto = auto
	save_settings({"accent": accent, "accent_auto": accent_auto})

func pref(key: String) -> Variant:
	return prefs.get(key, PREF_DEFAULTS.get(key))

func set_pref(key: String, value: Variant) -> void:
	prefs[key] = value
	save_settings({key: value})

func set_layout(index: int) -> void:
	layout = clampi(index, 0, 2)
	save_settings({"layout": layout})
