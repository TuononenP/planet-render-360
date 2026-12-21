class_name PowerMonitor
extends RefCounted

## OS thermal pressure and Low Power Mode reader for QualityGovernor.
## Uses the native PowerStats GDExtension when built (iOS/macOS
## NSProcessInfo, Android thermal zones) and falls back cleanly to
## nominal / false when unbuilt.

enum Thermal { NOMINAL = 0, FAIR = 1, SERIOUS = 2, CRITICAL = 3 }

## Test overrides (-1 / null = read live).
static var thermal_override := -1
static var low_power_override: Variant = null
## User-chosen Battery Saver preference synced from RenderSettings.
static var user_battery_saver := false

static func thermal_state() -> int:
	if thermal_override >= 0:
		return clampi(thermal_override, Thermal.NOMINAL, Thermal.CRITICAL)
	if ClassDB.class_exists("PowerStats"):
		return clampi(int(ClassDB.class_call_static("PowerStats", "thermal_state")),
			Thermal.NOMINAL, Thermal.CRITICAL)
	return Thermal.NOMINAL

static func low_power_mode() -> bool:
	if low_power_override != null:
		return bool(low_power_override)
	if ClassDB.class_exists("PowerStats"):
		return bool(ClassDB.class_call_static("PowerStats", "low_power_mode"))
	return false

static func battery_saver_active() -> bool:
	return user_battery_saver or low_power_mode()
