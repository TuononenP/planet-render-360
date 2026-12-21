#include "power_stats.h"

#include <godot_cpp/core/class_db.hpp>

#if defined(__APPLE__)
extern "C" int32_t pr360_apple_thermal_state();
extern "C" bool pr360_apple_low_power_mode();
#elif defined(__ANDROID__)
#include <cstdio>
#include <cstring>
#endif

namespace godot {

int32_t PowerStats::thermal_state() {
#if defined(__APPLE__)
	return pr360_apple_thermal_state();
#elif defined(__ANDROID__)
	// Best-effort skin/battery thermal zone read (millidegrees C).
	// Ignore raw CPU/GPU die sensors which sit at 50-70 C even when cool.
	int max_c = 0;
	for (int i = 0; i < 32; i++) {
		char tpath[64];
		std::snprintf(tpath, sizeof(tpath), "/sys/class/thermal/thermal_zone%d/type", i);
		FILE *tf = std::fopen(tpath, "r");
		if (!tf) {
			continue;
		}
		char kind[64] = {0};
		bool ok = std::fgets(kind, sizeof(kind), tf) != nullptr;
		std::fclose(tf);
		if (!ok) {
			continue;
		}
		if (!std::strstr(kind, "skin") && !std::strstr(kind, "batt")
				&& !std::strstr(kind, "quiet") && !std::strstr(kind, "shell")
				&& !std::strstr(kind, "board")) {
			continue;
		}
		char path[64];
		std::snprintf(path, sizeof(path), "/sys/class/thermal/thermal_zone%d/temp", i);
		FILE *f = std::fopen(path, "r");
		if (!f) {
			continue;
		}
		int val = 0;
		if (std::fscanf(f, "%d", &val) == 1) {
			int c = val > 1000 ? val / 1000 : val;
			if (c > max_c && c < 90) {
				max_c = c;
			}
		}
		std::fclose(f);
	}
	if (max_c >= 47) {
		return 3;
	}
	if (max_c >= 43) {
		return 2;
	}
	if (max_c >= 39) {
		return 1;
	}
	return 0;
#else
	return 0;
#endif
}

bool PowerStats::low_power_mode() {
#if defined(__APPLE__)
	return pr360_apple_low_power_mode();
#else
	return false;
#endif
}

void PowerStats::_bind_methods() {
	ClassDB::bind_static_method("PowerStats", D_METHOD("thermal_state"), &PowerStats::thermal_state);
	ClassDB::bind_static_method("PowerStats", D_METHOD("low_power_mode"), &PowerStats::low_power_mode);
}

} // namespace godot
