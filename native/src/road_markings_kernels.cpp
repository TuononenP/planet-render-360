#include "road_markings_kernels.h"

#include <godot_cpp/classes/geometry2d.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>

#include <algorithm>
#include <cmath>
#include <unordered_set>

namespace godot {

static inline float seg_dist_sq(const Vector2 &p, const Vector2 &a, const Vector2 &b) {
	const Vector2 ab = b - a;
	const float l2 = ab.length_squared();
	if (l2 <= 1e-12f) {
		return p.distance_squared_to(a);
	}
	const float t = Math::clamp((p - a).dot(ab) / l2, 0.0f, 1.0f);
	return p.distance_squared_to(a + ab * t);
}

static inline bool point_in_poly(const Vector2 &p, const PackedVector2Array &ring) {
	const int64_t n = ring.size();
	if (n < 3) {
		return false;
	}
	const Vector2 *ptr = ring.ptr();
	bool inside = false;
	for (int64_t i = 0, j = n - 1; i < n; j = i++) {
		const Vector2 &a = ptr[i];
		const Vector2 &b = ptr[j];
		if (((a.y > p.y) != (b.y > p.y)) &&
				(p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x)) {
			inside = !inside;
		}
	}
	return inside;
}

static inline Vector2 closest_point_on_seg(const Vector2 &p, const Vector2 &a, const Vector2 &b) {
	const Vector2 ab = b - a;
	const float l2 = ab.length_squared();
	if (l2 <= 1e-12f) {
		return a;
	}
	const float t = Math::clamp((p - a).dot(ab) / l2, 0.0f, 1.0f);
	return a + ab * t;
}

Vector2i RoadMarkingsKernels::cell_of(const Vector2 &p, float size) const {
	return Vector2i(static_cast<int32_t>(std::floor(p.x / size)),
			static_cast<int32_t>(std::floor(p.y / size)));
}

void RoadMarkingsKernels::setup_roads(float cell_size, float reach) {
	cell_size_ = cell_size > 0.0f ? cell_size : 24.0f;
	reach_ = reach >= 0.0f ? reach : 24.0f;
	segs_.clear();
	seg_grid_.clear();
	aprons_.clear();
	apron_grid_.clear();
}

void RoadMarkingsKernels::add_segment(const Vector2 &a, const Vector2 &b, float half_width, bool service) {
	const int32_t id = static_cast<int32_t>(segs_.size());
	segs_.push_back(Seg{ a, b, half_width, service });
	const float min_x = std::min(a.x, b.x);
	const float max_x = std::max(a.x, b.x);
	const float min_y = std::min(a.y, b.y);
	const float max_y = std::max(a.y, b.y);
	const int32_t x0 = static_cast<int32_t>(std::floor(min_x / cell_size_));
	const int32_t x1 = static_cast<int32_t>(std::floor(max_x / cell_size_));
	const int32_t y0 = static_cast<int32_t>(std::floor(min_y / cell_size_));
	const int32_t y1 = static_cast<int32_t>(std::floor(max_y / cell_size_));
	for (int32_t x = x0; x <= x1; ++x) {
		for (int32_t y = y0; y <= y1; ++y) {
			seg_grid_[Vector2i(x, y)].push_back(id);
		}
	}
}

void RoadMarkingsKernels::add_apron(const PackedVector2Array &ring) {
	const int64_t n = ring.size();
	if (n < 3) {
		return;
	}
	const int32_t id = static_cast<int32_t>(aprons_.size());
	aprons_.push_back(ring);
	const Vector2 *ptr = ring.ptr();
	Vector2 lo = ptr[0];
	Vector2 hi = ptr[0];
	for (int64_t i = 1; i < n; ++i) {
		if (ptr[i].x < lo.x) lo.x = ptr[i].x;
		if (ptr[i].y < lo.y) lo.y = ptr[i].y;
		if (ptr[i].x > hi.x) hi.x = ptr[i].x;
		if (ptr[i].y > hi.y) hi.y = ptr[i].y;
	}
	const Vector2i c0 = cell_of(lo, cell_size_);
	const Vector2i c1 = cell_of(hi, cell_size_);
	for (int32_t x = c0.x; x <= c1.x; ++x) {
		for (int32_t y = c0.y; y <= c1.y; ++y) {
			apron_grid_[Vector2i(x, y)].push_back(id);
		}
	}
}

bool RoadMarkingsKernels::on_road_pad(const Vector2 &p, float pad) const {
	const int32_t cx0 = static_cast<int32_t>(std::floor((p.x - reach_) / cell_size_));
	const int32_t cx1 = static_cast<int32_t>(std::floor((p.x + reach_) / cell_size_));
	const int32_t cy0 = static_cast<int32_t>(std::floor((p.y - reach_) / cell_size_));
	const int32_t cy1 = static_cast<int32_t>(std::floor((p.y + reach_) / cell_size_));
	for (int32_t x = cx0; x <= cx1; ++x) {
		for (int32_t y = cy0; y <= cy1; ++y) {
			auto it = seg_grid_.find(Vector2i(x, y));
			if (it == seg_grid_.end()) {
				continue;
			}
			for (int32_t id : it->second) {
				const Seg &s = segs_[id];
				const float lim = s.hw + pad;
				if (seg_dist_sq(p, s.a, s.b) <= lim * lim) {
					return true;
				}
			}
		}
	}
	return false;
}

bool RoadMarkingsKernels::on_road(const Vector2 &p, bool skip_service, bool check_aprons) const {
	const int32_t cx0 = static_cast<int32_t>(std::floor((p.x - reach_) / cell_size_));
	const int32_t cx1 = static_cast<int32_t>(std::floor((p.x + reach_) / cell_size_));
	const int32_t cy0 = static_cast<int32_t>(std::floor((p.y - reach_) / cell_size_));
	const int32_t cy1 = static_cast<int32_t>(std::floor((p.y + reach_) / cell_size_));
	for (int32_t x = cx0; x <= cx1; ++x) {
		for (int32_t y = cy0; y <= cy1; ++y) {
			auto it = seg_grid_.find(Vector2i(x, y));
			if (it == seg_grid_.end()) {
				continue;
			}
			for (int32_t id : it->second) {
				const Seg &s = segs_[id];
				if (skip_service && s.service) {
					continue;
				}
				if (seg_dist_sq(p, s.a, s.b) <= s.hw * s.hw) {
					return true;
				}
			}
		}
	}
	if (check_aprons && !apron_grid_.empty()) {
		auto it = apron_grid_.find(cell_of(p, cell_size_));
		if (it != apron_grid_.end()) {
			for (int32_t id : it->second) {
				if (point_in_poly(p, aprons_[id])) {
					return true;
				}
			}
		}
	}
	return false;
}

float RoadMarkingsKernels::on_road_share(const PackedVector2Array &pts, float pad, float step_dist) const {
	const int64_t sz = pts.size();
	if (sz < 2) {
		return 0.0f;
	}
	const Vector2 *ptr = pts.ptr();
	int32_t total = 0;
	int32_t hits = 0;
	for (int64_t j = 0; j < sz - 1; ++j) {
		const Vector2 &a = ptr[j];
		const Vector2 &b = ptr[j + 1];
		const int32_t n = std::max<int32_t>(1, static_cast<int32_t>(std::ceil(a.distance_to(b) / step_dist)));
		for (int32_t k = 0; k < n; ++k) {
			const Vector2 p = a.lerp(b, (static_cast<float>(k) + 0.5f) / static_cast<float>(n));
			++total;
			if (on_road_pad(p, pad)) {
				++hits;
			}
		}
	}
	return static_cast<float>(hits) / static_cast<float>(std::max<int32_t>(total, 1));
}

static inline void maybe_end_run(Array &out, PackedVector2Array &run, float min_run) {
	if (run.size() >= 2 && run[0].distance_to(run[run.size() - 1]) >= min_run) {
		out.push_back(run);
	}
}

Array RoadMarkingsKernels::trace_runs(const PackedVector2Array &pts, float step, float min_run,
		int32_t edge_steps, bool keep_on, bool skip_service, bool check_aprons) const {
	Array out;
	const int64_t sz = pts.size();
	if (sz < 2) {
		return out;
	}
	const Vector2 *ptr = pts.ptr();
	PackedVector2Array cur;
	bool has_prev = false;
	Vector2 prev;
	bool prev_kept = false;
	for (int64_t j = 0; j < sz - 1; ++j) {
		const Vector2 &a = ptr[j];
		const Vector2 &b = ptr[j + 1];
		const int32_t n = std::max<int32_t>(1, static_cast<int32_t>(std::ceil(a.distance_to(b) / step)));
		const int32_t end_k = n + (j == sz - 2 ? 1 : 0);
		for (int32_t k = 0; k < end_k; ++k) {
			const Vector2 p = a.lerp(b, static_cast<float>(k) / static_cast<float>(n));
			const bool kept = (on_road(p, skip_service, check_aprons) == keep_on);
			if (has_prev && kept != prev_kept) {
				Vector2 lo = prev;
				Vector2 hi = p;
				for (int32_t i = 0; i < edge_steps; ++i) {
					const Vector2 mid = (lo + hi) * 0.5f;
					if ((on_road(mid, skip_service, check_aprons) == keep_on) == prev_kept) {
						lo = mid;
					} else {
						hi = mid;
					}
				}
				cur.push_back(prev_kept ? lo : hi);
				if (!kept) {
					maybe_end_run(out, cur, min_run);
					cur = PackedVector2Array();
				}
			}
			if (kept) {
				cur.push_back(p);
			}
			prev = p;
			has_prev = true;
			prev_kept = kept;
		}
	}
	maybe_end_run(out, cur, min_run);
	return out;
}

Array RoadMarkingsKernels::on_road_runs(const PackedVector2Array &pts, float step_dist, float min_run_dist,
		int32_t edge_steps, bool keep_on, bool skip_service, bool check_aprons) const {
	return trace_runs(pts, step_dist, min_run_dist, edge_steps, keep_on, skip_service, check_aprons);
}

Array RoadMarkingsKernels::wide_trim(const Vector2 &p0, const Vector2 &p1, float half_band,
		float step_dist, float min_run_dist, int32_t edge_steps) const {
	Array out;
	const Vector2 side = (p1 - p0).normalized().orthogonal() * half_band;
	auto keep_fn = [&](const Vector2 &p) -> bool {
		return on_road(p + side, false, true) && on_road(p - side, false, true);
	};
	PackedVector2Array cur;
	bool has_prev = false;
	Vector2 prev;
	bool prev_kept = false;
	const int32_t n = std::max<int32_t>(1, static_cast<int32_t>(std::ceil(p0.distance_to(p1) / step_dist)));
	for (int32_t k = 0; k <= n; ++k) {
		const Vector2 p = p0.lerp(p1, static_cast<float>(k) / static_cast<float>(n));
		const bool kept = keep_fn(p);
		if (has_prev && kept != prev_kept) {
			Vector2 lo = prev;
			Vector2 hi = p;
			for (int32_t i = 0; i < edge_steps; ++i) {
				const Vector2 mid = (lo + hi) * 0.5f;
				if (keep_fn(mid) == prev_kept) {
					lo = mid;
				} else {
					hi = mid;
				}
			}
			cur.push_back(prev_kept ? lo : hi);
			if (!kept) {
				maybe_end_run(out, cur, min_run_dist);
				cur = PackedVector2Array();
			}
		}
		if (kept) {
			cur.push_back(p);
		}
		prev = p;
		has_prev = true;
		prev_kept = kept;
	}
	maybe_end_run(out, cur, min_run_dist);
	return out;
}

void RoadMarkingsKernels::setup_chains(const Array &chains, float reach) {
	chains_.clear();
	chain_pts_.clear();
	chain_grid_.clear();
	chain_cell_ = std::max(reach, 1.0f);
	const int64_t count = chains.size();
	chains_.reserve(count);
	for (int64_t i = 0; i < count; ++i) {
		const Dictionary ch = chains[i];
		const Vector2 lo = ch["lo"];
		const Vector2 hi = ch["hi"];
		const Array segs = ch["segs"];
		const int32_t start = static_cast<int32_t>(chain_pts_.size());
		const int32_t sc = static_cast<int32_t>(segs.size());
		for (int32_t j = 0; j < sc; ++j) {
			const Array s = segs[j];
			chain_pts_.push_back(s[0]);
			chain_pts_.push_back(s[1]);
		}
		chains_.push_back(Chain{ lo, hi, start, sc });
		// Index chain AABB expanded by reach into grid cells.
		const int32_t x0 = static_cast<int32_t>(std::floor((lo.x - reach) / chain_cell_));
		const int32_t x1 = static_cast<int32_t>(std::floor((hi.x + reach) / chain_cell_));
		const int32_t y0 = static_cast<int32_t>(std::floor((lo.y - reach) / chain_cell_));
		const int32_t y1 = static_cast<int32_t>(std::floor((hi.y + reach) / chain_cell_));
		for (int32_t x = x0; x <= x1; ++x) {
			for (int32_t y = y0; y <= y1; ++y) {
				chain_grid_[Vector2i(x, y)].push_back(static_cast<int32_t>(i));
			}
		}
	}
}

Dictionary RoadMarkingsKernels::query_ring(const Vector2 &centre, float reach, float diag_dist,
		float diag_end_dist, float ring_min_mid_dist, int32_t ring_min, float ring_max_gap_rad) const {
	Dictionary result;
	PackedInt32Array ring_ids;
	PackedInt32Array diag_ids;
	auto it = chain_grid_.find(cell_of(centre, chain_cell_));
	if (it == chain_grid_.end()) {
		result["ring"] = ring_ids;
		result["diagonals"] = diag_ids;
		return result;
	}
	// Preserve ascending chain index order to match GDScript iteration order.
	std::vector<int32_t> candidates = it->second;
	std::sort(candidates.begin(), candidates.end());
	candidates.erase(std::unique(candidates.begin(), candidates.end()), candidates.end());

	std::vector<float> angles;
	for (int32_t idx : candidates) {
		const Chain &ch = chains_[idx];
		if (centre.x < ch.lo.x - reach || centre.x > ch.hi.x + reach ||
				centre.y < ch.lo.y - reach || centre.y > ch.hi.y + reach) {
			continue;
		}
		float nearest = INFINITY;
		Vector2 sum(0.0f, 0.0f);
		int32_t count = 0;
		for (int32_t j = 0; j < ch.seg_count; ++j) {
			const Vector2 &a = chain_pts_[ch.seg_start + j * 2];
			const Vector2 &b = chain_pts_[ch.seg_start + j * 2 + 1];
			const float d = closest_point_on_seg(centre, a, b).distance_to(centre);
			if (d < nearest) {
				nearest = d;
			}
			sum += a + b;
			count += 2;
		}
		if (nearest > reach || count == 0) {
			continue;
		}
		const Vector2 mid = sum / static_cast<float>(count);
		// Farthest vertex from centre
		Vector2 far_a = chain_pts_[ch.seg_start];
		float best_a = far_a.distance_to(centre);
		for (int32_t j = 0; j < ch.seg_count * 2; ++j) {
			const Vector2 &p = chain_pts_[ch.seg_start + j];
			const float d = p.distance_to(centre);
			if (d > best_a) {
				best_a = d;
				far_a = p;
			}
		}
		// Farthest vertex from far_a
		Vector2 far_b = chain_pts_[ch.seg_start];
		float best_b = far_b.distance_to(far_a);
		for (int32_t j = 0; j < ch.seg_count * 2; ++j) {
			const Vector2 &p = chain_pts_[ch.seg_start + j];
			const float d = p.distance_to(far_a);
			if (d > best_b) {
				best_b = d;
				far_b = p;
			}
		}
		const Vector2 oa = far_a - centre;
		const Vector2 ob = far_b - centre;
		if (nearest <= diag_dist && oa.length() >= diag_end_dist && ob.length() >= diag_end_dist &&
				oa.normalized().dot(ob.normalized()) < -0.5f) {
			diag_ids.push_back(idx);
		} else if (mid.distance_to(centre) >= ring_min_mid_dist) {
			ring_ids.push_back(idx);
			const Vector2 d = mid - centre;
			angles.push_back(std::atan2(d.y, d.x));
		}
	}
	if (ring_ids.size() < ring_min) {
		result["ring"] = PackedInt32Array();
		result["diagonals"] = diag_ids;
		return result;
	}
	std::sort(angles.begin(), angles.end());
	float gap = angles[0] + static_cast<float>(Math::TAU) - angles[angles.size() - 1];
	for (size_t i = 1; i < angles.size(); ++i) {
		const float g = angles[i] - angles[i - 1];
		if (g > gap) {
			gap = g;
		}
	}
	if (gap > ring_max_gap_rad) {
		result["ring"] = PackedInt32Array();
		result["diagonals"] = diag_ids;
		return result;
	}
	result["ring"] = ring_ids;
	result["diagonals"] = diag_ids;
	return result;
}

PackedVector2Array RoadMarkingsKernels::paint_points(const PackedVector2Array &hull, float step) {
	PackedVector2Array out = hull;
	const int64_t n = hull.size();
	if (n < 3 || step <= 0.0f) {
		return out;
	}
	const Vector2 *ptr = hull.ptr();
	Vector2 lo = ptr[0];
	Vector2 hi = ptr[0];
	for (int64_t i = 1; i < n; ++i) {
		if (ptr[i].x < lo.x) lo.x = ptr[i].x;
		if (ptr[i].y < lo.y) lo.y = ptr[i].y;
		if (ptr[i].x > hi.x) hi.x = ptr[i].x;
		if (ptr[i].y > hi.y) hi.y = ptr[i].y;
	}
	float x = lo.x;
	while (x <= hi.x) {
		float z = lo.y;
		while (z <= hi.y) {
			const Vector2 p(x, z);
			if (point_in_poly(p, hull)) {
				out.push_back(p);
			}
			z += step;
		}
		x += step;
	}
	return out;
}

void RoadMarkingsKernels::_bind_methods() {
	ClassDB::bind_method(D_METHOD("setup_roads", "cell_size", "reach"), &RoadMarkingsKernels::setup_roads);
	ClassDB::bind_method(D_METHOD("add_segment", "a", "b", "half_width", "service"), &RoadMarkingsKernels::add_segment);
	ClassDB::bind_method(D_METHOD("add_apron", "ring"), &RoadMarkingsKernels::add_apron);
	ClassDB::bind_method(D_METHOD("on_road_share", "pts", "pad", "step_dist"), &RoadMarkingsKernels::on_road_share);
	ClassDB::bind_method(D_METHOD("on_road_runs", "pts", "step_dist", "min_run_dist", "edge_steps",
			"keep_on", "skip_service", "check_aprons"), &RoadMarkingsKernels::on_road_runs);
	ClassDB::bind_method(D_METHOD("wide_trim", "p0", "p1", "half_band", "step_dist", "min_run_dist", "edge_steps"),
			&RoadMarkingsKernels::wide_trim);
	ClassDB::bind_method(D_METHOD("setup_chains", "chains", "reach"), &RoadMarkingsKernels::setup_chains);
	ClassDB::bind_method(D_METHOD("query_ring", "centre", "reach", "diag_dist", "diag_end_dist",
			"ring_min_mid_dist", "ring_min", "ring_max_gap_rad"), &RoadMarkingsKernels::query_ring);
	ClassDB::bind_static_method("RoadMarkingsKernels", D_METHOD("paint_points", "hull", "step"),
			&RoadMarkingsKernels::paint_points);
}

} // namespace godot
