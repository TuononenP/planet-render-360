#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

// Native spatial index and geometry kernels for RoadMarkings and RoadCrossingClip.
// Compiled with -ffp-contract=off so floating-point results match GDScript exactly.
class RoadMarkingsKernels : public RefCounted {
	GDCLASS(RoadMarkingsKernels, RefCounted)

protected:
	static void _bind_methods();

private:
	struct Seg {
		Vector2 a;
		Vector2 b;
		float hw;
		bool service;
	};

	struct Chain {
		Vector2 lo;
		Vector2 hi;
		int32_t seg_start;
		int32_t seg_count;
	};

	struct CellHash {
		size_t operator()(const Vector2i &c) const noexcept {
			uint64_t x = static_cast<uint32_t>(c.x);
			uint64_t y = static_cast<uint32_t>(c.y);
			uint64_t h = (x << 32) ^ y;
			h ^= h >> 30;
			h *= 0xbf58476d1ce4e5b9ULL;
			h ^= h >> 27;
			h *= 0x94d049bb133111ebULL;
			h ^= h >> 31;
			return static_cast<size_t>(h);
		}
	};

	float cell_size_ = 24.0f;
	float reach_ = 24.0f;

	std::vector<Seg> segs_;
	std::unordered_map<Vector2i, std::vector<int32_t>, CellHash> seg_grid_;

	std::vector<PackedVector2Array> aprons_;
	std::unordered_map<Vector2i, std::vector<int32_t>, CellHash> apron_grid_;

	std::vector<Chain> chains_;
	std::vector<Vector2> chain_pts_; // pairs [a0, b0, a1, b1, ...]
	float chain_cell_ = 59.0f;
	std::unordered_map<Vector2i, std::vector<int32_t>, CellHash> chain_grid_;

	Vector2i cell_of(const Vector2 &p, float size) const;
	bool on_road(const Vector2 &p, bool skip_service, bool check_aprons) const;
	bool on_road_pad(const Vector2 &p, float pad) const;
	Array trace_runs(const PackedVector2Array &pts, float step, float min_run, int32_t edge_steps,
			bool keep_on, bool skip_service, bool check_aprons) const;

public:
	void setup_roads(float cell_size, float reach);
	void add_segment(const Vector2 &a, const Vector2 &b, float half_width, bool service);
	void add_apron(const PackedVector2Array &ring);

	// Matches RoadCrossingClip.on_road_share(pts, grid, m).
	float on_road_share(const PackedVector2Array &pts, float pad, float step_dist) const;

	// Matches RoadCrossingClip.on_road_runs(pts, grid, aprons, m, keep_on, skip_service).
	Array on_road_runs(const PackedVector2Array &pts, float step_dist, float min_run_dist,
			int32_t edge_steps, bool keep_on, bool skip_service, bool check_aprons) const;

	// Matches RoadCrossingClip.pieces wide-band trimming for a single straight piece [p0, p1].
	Array wide_trim(const Vector2 &p0, const Vector2 &p1, float half_band,
			float step_dist, float min_run_dist, int32_t edge_steps) const;

	// Spatial index for RoadMarkings._ring(chains, centre, m).
	void setup_chains(const Array &chains, float reach);
	// Returns Dictionary {"ring": PackedInt32Array, "diagonals": PackedInt32Array}.
	Dictionary query_ring(const Vector2 &centre, float reach, float diag_dist,
			float diag_end_dist, float ring_min_mid_dist, int32_t ring_min, float ring_max_gap_rad) const;

	// Matches RoadMarkings._paint_points inner loop: returns hull + interior grid points.
	static PackedVector2Array paint_points(const PackedVector2Array &hull, float step);
};

} // namespace godot
