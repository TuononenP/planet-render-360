#pragma once

#include <godot_cpp/classes/fast_noise_lite.hpp>
#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/classes/ref.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include "shore_kernels.h"

namespace godot {

// FarCanopy's probe pass in native code: every jittered probe of each
// vegetation cell, its far-drape pixel and the darkness / greenness test,
// byte-identical with the script (scalars are doubles, vectors and colours
// float32, the drape UV through the same lat/lon and Mercator steps as
// FarSurface.drape_uv). Height, species and size stay in script.
class CanopyKernels : public Object {
	GDCLASS(CanopyKernels, Object)

protected:
	static void _bind_methods();

public:
	// `cells`: centres (metres) nearest first with their `dists`; `steps`:
	// FarCanopy.STEPS_M flattened [from_m, step_m, ...]; `drapes`: the
	// finest first, each {bytes: RGB8, w, h, zoom, origin: Vector2, size:
	// Vector2} (those the script skips left out); `lat`, `lon`: the place;
	// `dark`, `min_green`: the survivor test; `cell_m`; `budget`: most
	// survivors wanted. Returns {x, z: PackedFloat64Array, rgb:
	// PackedFloat32Array (3 each), widen: PackedFloat64Array}, one entry per
	// survivor in probe order, stopping at the budget.
	static Dictionary probes(const PackedVector2Array &cells, const PackedFloat64Array &dists,
			const PackedFloat64Array &steps, const Array &drapes, double lat, double lon, double dark,
			double min_green, double cell_m, int64_t budget);

	// Filters probes by far_water_mask, samples blended terrain height, picks
	// species/stand size/tint, and packs MultiMesh.buffer (16 floats/instance)
	// per (species_idx, band_idx). Returns {"total": int, "groups": [[sp, band, PackedFloat32Array], ...]}.
	static Dictionary build_instances(const PackedFloat64Array &xs, const PackedFloat64Array &zs,
			const PackedFloat32Array &rgb, const PackedFloat64Array &widens,
			const Dictionary &far_params, const Array &dem_rings, bool far_ok,
			const PackedFloat64Array &bands, const PackedFloat64Array &mix_weights,
			bool winter, const Ref<FastNoiseLite> &stand);

	// TreeLod.state: packs per-tree sector + 16-float MultiMesh rows (3x4 transform + RGBA).
	static Dictionary tree_state(const PackedVector3Array &pos, const PackedInt32Array &spi,
			const PackedVector2Array &scale, const PackedFloat32Array &h_var,
			const PackedByteArray &evergreen, double m2u, int season, int sectors);

	// TreeLod.assign: distance-sorts trees around eye, assigns LODs under budget/cap,
	// and packs MultiMesh buffers + origins per "sp|lod|sector" group.
	static Dictionary tree_assign(const PackedVector3Array &pos, const PackedInt32Array &spi,
			const PackedByteArray &sector, const PackedFloat32Array &rows,
			const PackedStringArray &names, const Vector2 &eye, double full_u, double mid_u,
			int64_t budget, int64_t cap, int sectors);

	// Batch ground evaluation for VegetationBuilder / CanopyVegetation candidates:
	// checks water, optional slope, height, and treeline in parallel.
	// Returns {"ok": PackedByteArray (0=reject, 1=dry, 2=check_water), "heights": PackedFloat32Array}.
	static Dictionary eval_tree_ground(const PackedVector2Array &pts, const PackedFloat32Array &surface,
			const PackedFloat32Array &level, int size, double step_units, double water_level_m,
			double datum_m, double y_scale, double treeline_m, double max_slope,
			const Ref<ShoreSampler> &shore_sampler, const Rect2 &shore_bounds,
			const Ref<ShoreDomainIndex> &shore_domains, bool shore_empty);
};

} // namespace godot
