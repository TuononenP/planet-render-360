cmake_minimum_required(VERSION 3.17)

# Native build kernels (GDExtension). tools/build_native.sh configures
# and builds this for macOS, iOS and Android and writes the
# .gdextension next to the libraries in native/bin.
project(planet_render LANGUAGES CXX)

set(GODOTCPP_API_VERSION "4.7" CACHE STRING "")
# The kernels must round exactly like GDScript: no fused multiply-add,
# also in godot-cpp's own Vector2 maths (length, normalize, rotated).
add_compile_options(-ffp-contract=off)
add_subdirectory(godot-cpp)

add_library(planet_render SHARED
	src/register_types.cpp
	src/city_kernels.cpp
	src/city_kernels.h
	src/earcut_kernels.cpp
	src/earcut_kernels.h
	src/far_kernels.cpp
	src/far_kernels.h
	src/far_sampling.h
	src/ground_kernels.cpp
	src/ground_kernels.h
	src/ground_cover_kernels.cpp
	src/ground_cover_kernels.h
	src/prop_kernels.cpp
	src/prop_kernels.h
	src/image_kernels.cpp
	src/image_kernels.h
	src/landmark_kernels.cpp
	src/landmark_kernels.h
	src/roof_kernels.cpp
	src/roof_kernels.h
	src/mass_kernels.cpp
	src/mass_kernels.h
	src/merge_kernels.cpp
	src/merge_kernels.h
	src/memory_stats.cpp
	src/memory_stats.h
	src/power_stats.cpp
	src/power_stats.h
	src/mvt_kernels.cpp
	src/mvt_kernels.h
	src/snapshot_kernels.cpp
	src/snapshot_kernels.h
	src/steps_kernels.cpp
	src/steps_kernels.h
	src/party_index.cpp
	src/party_index.h
	src/quad_sink.cpp
	src/quad_sink.h
	src/ribbon_draper.cpp
	src/ribbon_draper.h
	src/shore_kernels.cpp
	src/shore_kernels.h
	src/shore_mesh.cpp
	src/shore_mesh.h
	src/shore_patch_kernel.cpp
	src/shore_patch_kernel.h
	src/shore_evidence_kernels.cpp
	src/shore_evidence_kernels.h
	src/parallel.h
	src/tint_kernels.cpp
	src/tint_kernels.h
	src/photo_sampler.cpp
	src/canopy_kernels.cpp
	src/canopy_kernels.h
	src/plinth_kernels.cpp
	src/plinth_kernels.h
	src/photo_sampler.h
	src/grid_filters.cpp
	src/grid_filters.h
	src/road_grader.cpp
	src/road_grader.h
	src/road_markings_kernels.cpp
	src/road_markings_kernels.h
	src/shore_classifier.cpp
	src/shore_classifier.h
	src/vegetation_mask_native.cpp
	src/vegetation_mask_native.h
	src/video_decoder.cpp
	src/video_decoder.h
	src/video_encoder.cpp
	src/video_encoder.h
)
target_link_libraries(planet_render PRIVATE godot-cpp)
# The video recorder's platform encoders and the player's decoders
# (VideoEncoder, VideoDecoder).
if(APPLE)
	enable_language(OBJCXX)
	target_sources(planet_render PRIVATE src/video_encoder_apple.mm src/video_decoder_apple.mm src/power_stats_apple.mm)
	set_source_files_properties(src/video_encoder_apple.mm src/video_decoder_apple.mm src/power_stats_apple.mm
		PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
	target_link_libraries(planet_render PRIVATE "-framework AVFoundation" "-framework CoreMedia"
		"-framework CoreVideo" "-framework Foundation")
elseif(ANDROID)
	target_sources(planet_render PRIVATE src/video_encoder_android.cpp src/video_decoder_android.cpp)
	target_link_libraries(planet_render PRIVATE mediandk)
endif()
get_target_property(GODOTCPP_SUFFIX godot-cpp GODOTCPP_SUFFIX)

set(OUTPUT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/bin")
set_target_properties(planet_render PROPERTIES
	CXX_STANDARD 17
	CXX_EXTENSIONS OFF
	CXX_VISIBILITY_PRESET ${GODOTCPP_SYMBOL_VISIBILITY}
	POSITION_INDEPENDENT_CODE ON
	LIBRARY_OUTPUT_DIRECTORY "$<1:${OUTPUT_DIR}>"
	RUNTIME_OUTPUT_DIRECTORY "$<1:${OUTPUT_DIR}>"
	PREFIX "lib"
	OUTPUT_NAME "planet_render${GODOTCPP_SUFFIX}"
)
