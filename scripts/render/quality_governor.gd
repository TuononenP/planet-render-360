class_name QualityGovernor
extends Node

## FPS-driven quality steps for the 360 view. Desktop budgets win:
## below 28 fps step down (Ultra haze sub-steps, then Ultra effect
## sub-steps, then render scale, then shadows off), above 55 fps step
## back up. Emits the current step for the HUD pill.
##
## Mobile (`detail_enabled`, set by the view on the Mobile renderer)
## runs the same holds around an earlier, frame-time-shaped budget:
## the view caps the device at 60 fps, so sustained frames below
## 45 fps mean missed frames — step down (detail sub-steps, then
## render scale) long before a 120 Hz tablet throttles at 28 fps.
## The fps cap itself follows heat and stillness (see
## effective_fps_cap): 60 healthy, 45 degraded, 30 still or floored.
##
## A step down is held: the step it left is not tried again until a hold
## has passed (HOLD_S, doubling with each further step down, up to
## HOLD_MAX_S), and stepping up needs UP_WINDOWS healthy windows in a row.
## Without that, a scene that runs at 20 fps on one step and 60 on the
## next flips between them every few seconds, with the render scale
## visibly pumping.

signal quality_changed(step_name: String, fps: float)
## Emitted once per Ultra session when FPS stays below DOWN_FPS for
## SLOW_SUGGEST_WINDOWS consecutive windows so the HUD can offer a
## user-confirmed switch to High instead of lowering Ultra automatically.
signal suggest_high

const WINDOW_S := 2.0
const DOWN_FPS := 28.0
const UP_FPS := 55.0
const UP_WINDOWS := 2
const HOLD_S := 10.0
const HOLD_MAX_S := 160.0
const SLOW_SUGGEST_WINDOWS := 4
## Settling cooldown (seconds) after streaming or WorldCache saving finishes
## so CPU/IO hitches never bleed into the next GPU performance window.
const BUSY_SETTLE_S := 2.0

## Render scale per step lives in RenderSettings.render_scale_for, so
## the settings screen's summary and the governor cannot drift apart.
## The governor never changes the tier (T7.4): its label is the user's
## tier, plus the reduced render scale while it is stepping down.

## Ultra-only effect reductions, below the haze sub-steps and above the
## render scale (degradation-only, same hold rule): 3 = none, 2 = SSR
## 64 -> 32 steps, 1 = volumetric volume 128 -> 64, 0 = SDFGI + SSIL
## off, then TAA off (applied in that order). Only an Ultra ceiling enters
## this layer: other presets do not run the effects it reduces.
const EFFECTS_MAX := 3

## Mobile detail layer (opt-in, `detail_enabled`): cheaper frame knobs
## drained before the render scale. 3 = full tier, 2 = shadow atlas
## 4096 -> 2048, 1 = glow off, 0 = MSAA off and shadow reach halved.
const DETAIL_MAX := 3
## Mobile frame budget around the cap: below 45 fps sustained the
## capped 60 is being missed, above 57 there is headroom to restore.
const MOBILE_FPS_CAP := 60
const MOBILE_DOWN_FPS := 45.0
const MOBILE_UP_FPS := 57.0
const DEGRADED_FPS_CAP := 45
const IDLE_FPS_CAP := 30
const DEEP_IDLE_FPS_CAP := 10
const BATTERY_SAVER_FPS_CAP := 30

static func step_label(ceiling: int, current: int,
		cur_haze: int = 2, max_haze: int = 0,
		eff_step: int = EFFECTS_MAX, det_step: int = DETAIL_MAX,
		mobile: bool = false) -> String:
	var label := RenderSettings.preset_name(ceiling)
	if current < ceiling:
		label += " · %d%% res%s" % [roundi(RenderSettings.render_scale_for(current, not mobile) * 100.0),
			"" if RenderSettings.shadows_for(current) else ", no shadows"]
	elif max_haze > 0 and cur_haze < max_haze:
		label += " · no rays" if cur_haze == 1 else " · no haze"
	if ceiling == RenderSettings.Preset.ULTRA and eff_step < EFFECTS_MAX:
		label += _effects_label(eff_step)
	if mobile and det_step < DETAIL_MAX:
		label += _detail_label(det_step)
	return label

static func _detail_label(det_step: int) -> String:
	match det_step:
		2:
			return " · shadows 2048"
		1:
			return " · shadows 2048, no glow"
		_:
			return " · shadows 2048, no glow/AA"

static func _effects_label(eff_step: int) -> String:
	match eff_step:
		2:
			return " · SSR 32"
		1:
			return " · SSR 32, vol 64"
		_:
			return " · SSR 32, vol 64, no GI/SSIL/TAA"

var step := 3  # start at the user's ceiling, adapt down if needed
## Highest step the user's RenderSettings preset allows (0..3). The
## governor still steps down under low FPS, but never back above this.
var ceiling_step := 3
## Cheapest Ultra step-down before render scale or shadows:
## 2 = god-rays + thickened haze, 1 = thickened haze only (no post pass),
## 0 = haze off. `haze_ceiling == 0` disables the haze sub-steps so all
## non-haze presets and existing step curves behave identically.
var haze_step := 0
var haze_ceiling := 0
var viewport: SubViewport
var sun: DirectionalLight3D
## Effect-layer environment seam (AtmosphereRig's Environment), set by the
## view. Left null in tests, which skips the effect reductions.
var environment: Environment
var haze: HazeRig
## Optional predicate returning true while streaming/building/saving CPU work is
## active; pauses FPS step-downs and High-quality prompts until settled.
var pause_down: Callable
## Effect-layer depth (EFFECTS_MAX = healthy). Healthy whenever the layer
## is inactive, so it never gates haze/scale on other presets.
var effects_step := EFFECTS_MAX
## Mobile detail layer (DETAIL_MAX = healthy). Opt-in: the view enables
## it on the Mobile renderer; desktop and existing tests keep the
## legacy thresholds and layers untouched.
var detail_enabled := false
var detail_step := DETAIL_MAX
## Display refresh (Hz) of the device panel, 0 when unknown. Recorded
## for diagnostics; the mobile budget keys off the fps cap instead.
var display_hz := 0.0
## The camera has been still (no look/move input) — the view drives
## this; while still, the fps cap drops so an idle scene stops
## heating the device at full rate. `deep_still` drops further once
## there is no active weather/time-lapse motion.
var still := false
var deep_still := false
## OS Low Power Mode or user Battery Saver pref.
var battery_saver := false
## OS thermal state (0 nominal, 1 fair, 2 serious, 3 critical).
var thermal_state := 0

func _effects_active() -> bool:
	return ceiling_step == RenderSettings.Preset.ULTRA

func _detail_active() -> bool:
	return detail_enabled and ceiling_step >= RenderSettings.Preset.HIGH

## True while any layer sits below its ceiling or the device is warm:
## the streamer reads this to hold build-ahead work while hot.
func is_hot() -> bool:
	return step < ceiling_step \
		or (_detail_active() and detail_step < DETAIL_MAX) \
		or (_effects_active() and effects_step < EFFECTS_MAX) \
		or thermal_state >= 1 or battery_saver

## The fps cap to enforce right now (0 = leave the engine uncapped,
## desktop behaviour). Mobile: 60 healthy, 45 degraded/fair-thermal,
## 30 still/battery-saver/serious-thermal/floored, 10 deep-still.
func effective_fps_cap() -> int:
	if not detail_enabled:
		return 0
	if deep_still:
		return DEEP_IDLE_FPS_CAP
	if still:
		return IDLE_FPS_CAP
	if battery_saver or thermal_state >= 2:
		return BATTERY_SAVER_FPS_CAP
	if step <= 0 and (not _detail_active() or detail_step <= 0):
		return IDLE_FPS_CAP
	if is_hot():
		return DEGRADED_FPS_CAP
	return MOBILE_FPS_CAP

func set_still(value: bool) -> void:
	if still == value:
		return
	still = value
	if not value:
		deep_still = false
		_frames = 0
		_elapsed = 0.0
		_settle_left = maxf(_settle_left, 0.5)
	_apply()

func set_deep_still(value: bool) -> void:
	var target := value and still
	if deep_still == target:
		return
	deep_still = target
	_apply()

func set_battery_saver(value: bool) -> void:
	if battery_saver == value:
		return
	battery_saver = value
	_frames = 0
	_elapsed = 0.0
	_apply()

func set_thermal_state(state: int) -> void:
	var clamped := clampi(state, 0, 3)
	if thermal_state == clamped:
		return
	thermal_state = clamped
	_frames = 0
	_elapsed = 0.0
	_apply()

func _down_fps() -> float:
	if not (detail_enabled and display_hz > 0.0):
		return DOWN_FPS
	var cap := effective_fps_cap()
	if cap <= BATTERY_SAVER_FPS_CAP:
		return 22.5
	if cap <= DEGRADED_FPS_CAP:
		return 41.0
	return MOBILE_DOWN_FPS

func _up_fps() -> float:
	if not (detail_enabled and display_hz > 0.0):
		return UP_FPS
	var cap := effective_fps_cap()
	if cap <= BATTERY_SAVER_FPS_CAP:
		return 28.5
	if cap <= DEGRADED_FPS_CAP:
		return 44.0
	return MOBILE_UP_FPS

func set_preset(preset_value: int) -> void:
	ceiling_step = RenderSettings.clamp_preset(preset_value)
	# Snap to the new ceiling: an explicit preset choice (settings
	# screen, or a freshly opened place) applies straight away, in
	# both directions. FPS adaptation still steps down from here.
	step = ceiling_step
	haze_step = haze_ceiling
	effects_step = EFFECTS_MAX
	detail_step = DETAIL_MAX
	_hold_until = 0.0
	_hold_s = HOLD_S
	_healthy = 0
	_slow_windows = 0
	_suggested_high = false
	_settle_left = 0.0
	_apply()

func set_haze_ceiling(max_haze: int) -> void:
	haze_ceiling = clampi(max_haze, 0, 2)
	haze_step = haze_ceiling if step >= ceiling_step else 0
	_apply()

## True only when neither render scale/shadows nor the Ultra haze/effect
## sub-steps are stepped down below their allowed ceilings.
func at_ceiling() -> bool:
	return step >= ceiling_step and haze_step >= haze_ceiling \
		and (not _effects_active() or effects_step >= EFFECTS_MAX) \
		and (not _detail_active() or detail_step >= DETAIL_MAX)

## The step to be on after a window of `window_s` seconds that averaged
## `fps`. Pure state-machine: _process feeds it, tests drive it directly.
## When `haze_ceiling > 0`, `haze_step` drops (2 -> 1 -> 0) before the
## Ultra effect layer, which in turn drops (3 -> 0) before the mobile
## detail layer (when enabled) and finally `step` touches render scale
## or shadows; they climb back in that order, render scale first and
## haze last.
func adapt(fps: float, window_s: float = WINDOW_S) -> int:
	_clock += window_s
	var down_fps := _down_fps()
	if ceiling_step == RenderSettings.Preset.ULTRA:
		if fps < down_fps:
			_slow_windows += 1
			if _slow_windows >= SLOW_SUGGEST_WINDOWS and not _suggested_high:
				_suggested_high = true
				suggest_high.emit()
		else:
			_slow_windows = 0
	if fps < down_fps:
		_healthy = 0
		if haze_step > 0:
			_hold_until = _clock + _hold_s
			_hold_s = minf(_hold_s * 2.0, HOLD_MAX_S)
			haze_step -= 1
			return step
		if _effects_active() and effects_step > 0:
			_hold_until = _clock + _hold_s
			_hold_s = minf(_hold_s * 2.0, HOLD_MAX_S)
			effects_step -= 1
			return step
		if _detail_active() and detail_step > 0:
			_hold_until = _clock + _hold_s
			_hold_s = minf(_hold_s * 2.0, HOLD_MAX_S)
			detail_step -= 1
			return step
		if step > 0:
			_hold_until = _clock + _hold_s
			_hold_s = minf(_hold_s * 2.0, HOLD_MAX_S)
			return step - 1
	elif fps > _up_fps():
		_healthy += 1
		if _healthy >= UP_WINDOWS and _clock >= _hold_until:
			if step < ceiling_step:
				_healthy = 0
				return step + 1
			if _detail_active() and detail_step < DETAIL_MAX:
				_healthy = 0
				detail_step += 1
				return step
			if _effects_active() and effects_step < EFFECTS_MAX:
				_healthy = 0
				effects_step += 1
				return step
			if haze_step < haze_ceiling:
				_healthy = 0
				haze_step += 1
				return step
	else:
		_healthy = 0
	return step

var _frames := 0
var _elapsed := 0.0
var current_fps := 60.0
var _clock := 0.0
var _hold_until := 0.0
var _hold_s := HOLD_S
var _healthy := 0
var _slow_windows := 0
var _suggested_high := false
var _settle_left := 0.0
var _power_accum := 0.0
const POWER_POLL_S := 3.0

func poll_power_now() -> void:
	if not detail_enabled:
		return
	_power_accum = 0.0
	set_thermal_state(PowerMonitor.thermal_state())
	set_battery_saver(PowerMonitor.battery_saver_active())

func _process(delta: float) -> void:
	if viewport == null:
		return
	if detail_enabled:
		_power_accum += delta
		if _power_accum >= POWER_POLL_S:
			poll_power_now()
		if still or deep_still:
			# Intentional idle FPS cap (30 / 10 fps): never feed capped idle
			# frame rates into adapt() or it would crush quality to step 0.
			_frames = 0
			_elapsed = 0.0
			return
	if pause_down.is_valid() and bool(pause_down.call()):
		_frames = 0
		_elapsed = 0.0
		_settle_left = BUSY_SETTLE_S
		return
	if _settle_left > 0.0:
		_settle_left = maxf(_settle_left - delta, 0.0)
		_frames = 0
		_elapsed = 0.0
		return
	_frames += 1
	_elapsed += delta
	if _elapsed < WINDOW_S:
		return
	current_fps = _frames / _elapsed
	var prev_haze := haze_step
	var prev_effects := effects_step
	var prev_detail := detail_step
	var new_step := adapt(current_fps, _elapsed)
	if MemoryGuard.level >= MemoryGuard.Level.CRITICAL and not RenderQuality.ultra_desktop(ceiling_step):
		# Memory short on constrained tiers: the lowest step's smaller render
		# targets and no shadow maps, held until MemoryGuard lets go.
		new_step = 0
		haze_step = 0
		if _effects_active():
			effects_step = 0
		if _detail_active():
			detail_step = 0
	_frames = 0
	_elapsed = 0.0
	if new_step != step or haze_step != prev_haze or effects_step != prev_effects \
			or detail_step != prev_detail:
		step = new_step
		_apply()
	quality_changed.emit(step_label(ceiling_step, step, haze_step, haze_ceiling,
		effects_step, detail_step, detail_enabled), current_fps)

## Leaving the view hands the mobile cap back at the healthy 60, so
## the map/globe screens are not stuck at an idle or floored cap.
func _exit_tree() -> void:
	if detail_enabled:
		Engine.max_fps = MOBILE_FPS_CAP

func refresh_scale() -> void:
	if viewport != null and detail_enabled:
		viewport.scaling_3d_scale = RenderSettings.render_scale_for_viewport(step, false, viewport.size)

func _apply() -> void:
	if viewport != null:
		viewport.scaling_3d_scale = RenderSettings.render_scale_for_viewport(step, not detail_enabled, viewport.size)
		if _effects_active():
			viewport.use_taa = effects_step > 0
		if detail_enabled:
			# Only the real view enforces the cap (viewport set); pure
			# state-machine tests drive adapt() without one.
			Engine.max_fps = effective_fps_cap()
	if sun != null:
		sun.shadow_enabled = RenderSettings.shadows_for(step)
		if _detail_active():
			var reach := RenderSettings.shadow_distance_for(ceiling_step)
			sun.directional_shadow_max_distance = reach * 0.5 if detail_step <= 0 else reach
	if environment != null and _effects_active():
		environment.ssr_max_steps = 32 if effects_step <= 2 else 64
		RenderingServer.environment_set_volumetric_fog_volume_size(
			64 if effects_step <= 1 else 128,
			64 if effects_step <= 1 else 128)
		environment.sdfgi_enabled = effects_step >= 1
		environment.ssil_enabled = effects_step >= 1
	if _detail_active():
		var f := RenderQuality.features_for(ceiling_step, false)
		var saver := battery_saver or thermal_state >= 2
		if viewport != null:
			viewport.msaa_3d = Viewport.MSAA_DISABLED if (detail_step <= 0 or saver) else int(f["msaa"])
			viewport.anisotropic_filtering_level = int(f["anisotropy"])
		if environment != null:
			environment.glow_enabled = bool(f["glow"]) and detail_step >= 2 and not saver
		var base_atlas := int(f["shadow_atlas"])
		var atlas := 1024 if (saver or (detail_step <= 2 and base_atlas <= 2048)) \
			else (2048 if detail_step <= 2 else base_atlas)
		RenderingServer.directional_shadow_atlas_set_size(atlas, true)
	if viewport != null and detail_enabled:
		var lod_t := 1.0
		if battery_saver or thermal_state >= 2 or detail_step <= 0:
			lod_t = 3.0
		elif thermal_state >= 1 or detail_step <= 1:
			lod_t = 2.0
		viewport.mesh_lod_threshold = lod_t
	if haze != null:
		haze.set_governor_step(haze_step)
