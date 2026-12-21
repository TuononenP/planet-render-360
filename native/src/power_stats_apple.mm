#import <Foundation/Foundation.h>
#include <cstdint>

extern "C" int32_t pr360_apple_thermal_state() {
	@autoreleasepool {
		NSProcessInfoThermalState st = [[NSProcessInfo processInfo] thermalState];
		switch (st) {
			case NSProcessInfoThermalStateNominal:
				return 0;
			case NSProcessInfoThermalStateFair:
				return 1;
			case NSProcessInfoThermalStateSerious:
				return 2;
			case NSProcessInfoThermalStateCritical:
				return 3;
			default:
				return 0;
		}
	}
}

extern "C" bool pr360_apple_low_power_mode() {
	@autoreleasepool {
		if (@available(macOS 12.0, iOS 9.0, *)) {
			return [[NSProcessInfo processInfo] isLowPowerModeEnabled] ? true : false;
		}
		return false;
	}
}
