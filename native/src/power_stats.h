#pragma once

#include <godot_cpp/classes/object.hpp>

namespace godot {

// OS thermal pressure and Low Power Mode state for QualityGovernor:
// allows proactive mobile stepping before OS DVFS throttles frame rates.
class PowerStats : public Object {
	GDCLASS(PowerStats, Object)

protected:
	static void _bind_methods();

public:
	// Normalized thermal state: 0 = nominal, 1 = fair/moderate,
	// 2 = serious/severe, 3 = critical.
	static int32_t thermal_state();
	// True when OS Low Power Mode / Battery Saver is enabled.
	static bool low_power_mode();
};

} // namespace godot
