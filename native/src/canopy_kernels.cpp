#include "canopy_kernels.h"
#include "far_sampling.h"
#include "parallel.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <algorithm>
#include <cmath>
#include <map>
#include <vector>

namespace godot {
namespace {

// Math::fposmod, as GDScript's fposmod.
double fposmod_d(double x, double y) {
	double v = std::fmod(x, y);
	if ((v < 0.0 && y > 0.0) || (v > 0.0 && y < 0.0)) v += y;
	v += 0.0;
	return v;
}

// FarCanopy._hash.
double hash(double x, double z, double salt) {
	return fposmod_d(std::sin(x * 12.9898 + z * 78.233 + salt * 37.719) * 43758.5453, 1.0);
}

struct Drape {
	PackedByteArray bytes;
	int64_t w, h;
	int zoom;
	Vector2 origin, size;
};

} // namespace

Dictionary CanopyKernels::probes(const PackedVector2Array &cells, const PackedFloat64Array &dists,
		const PackedFloat64Array &steps, const Array &drapes, double lat, double lon, double dark,
		double min_green, double cell_m, int64_t budget) {
	// Inputs that do not line up would be read past their end: no probes.
	if (steps.size() < 2 || dists.size() != cells.size() || steps[1] <= 0.0) {
		Dictionary none;
		none["x"] = PackedFloat64Array();
		none["z"] = PackedFloat64Array();
		none["rgb"] = PackedFloat32Array();
		none["widen"] = PackedFloat64Array();
		return none;
	}
	std::vector<Drape> ds;
	for (int64_t k = 0; k < drapes.size(); ++k) {
		const Dictionary d = drapes[k];
		Drape drape = { d["bytes"], (int64_t)d["w"], (int64_t)d["h"], (int)(int64_t)d["zoom"], d["origin"], d["size"] };
		// A drape whose bytes are not RGB8 for its size is skipped, as an empty one is.
		if (drape.w <= 0 || drape.h <= 0 || drape.bytes.size() < drape.w * drape.h * 3) continue;
		ds.push_back(drape);
	}
	const double cos_lat = std::cos(lat * (Math::PI / 180.0));
	PackedFloat64Array xs, zs, widens;
	PackedFloat32Array rgb;
	int64_t kept = 0;
	for (int64_t c = 0; c < cells.size() && kept < budget; ++c) {
		const Vector2 centre = cells[c];
		const double dist = dists[c];
		double step = steps[1];
		for (int64_t r = 0; r + 1 < steps.size(); r += 2) {
			if (dist >= steps[r]) step = steps[r + 1];
		}
		const int per_cell = (int)(cell_m / step);
		const double widen = step / steps[1];
		for (int sj = 0; sj < per_cell && kept < budget; ++sj) {
			for (int si = 0; si < per_cell && kept < budget; ++si) {
				double x = (double)centre.x + ((double)si + 0.5) * step - cell_m * 0.5;
				double z = (double)centre.y + ((double)sj + 0.5) * step - cell_m * 0.5;
				x += (hash(x, z, 1.0) - 0.5) * step;
				z += (hash(x, z, 2.0) - 0.5) * step;
				// FarCanopy.pixel: the finest drape that covers the point.
				const Drape *hit = nullptr;
				int64_t o = 0;
				const real_t ll_lat = (real_t)(lat + (-z) / 110540.0);
				const real_t ll_lon = (real_t)(lon + x / (111320.0 * cos_lat));
				for (const Drape &d : ds) {
					if (d.bytes.is_empty()) continue;
					const double n = (double)(1 << d.zoom) * 256.0;
					const double px = ((double)ll_lon + 180.0) / 360.0 * n;
					const double lat_c = std::clamp((double)ll_lat, -85.0, 85.0);
					const double lat_rad = lat_c * (Math::PI / 180.0);
					const double py = (1.0 - std::asinh(std::tan(lat_rad)) / Math::PI) / 2.0 * n;
					const Vector2 uv = (Vector2((real_t)px, (real_t)py) - d.origin) / d.size;
					if ((double)uv.x <= 0.0 || (double)uv.y <= 0.0 || (double)uv.x >= 1.0 || (double)uv.y >= 1.0) continue;
					const int64_t iy = std::clamp((int64_t)((double)uv.y * (double)d.h), (int64_t)0, d.h - 1);
					const int64_t ix = std::clamp((int64_t)((double)uv.x * (double)d.w), (int64_t)0, d.w - 1);
					o = (iy * d.w + ix) * 3;
					hit = &d;
					break;
				}
				if (hit == nullptr) continue;
				const uint8_t *buf = hit->bytes.ptr();
				const real_t cr = (real_t)((double)buf[o] / 255.0);
				const real_t cg = (real_t)((double)buf[o + 1] / 255.0);
				const real_t cb = (real_t)((double)buf[o + 2] / 255.0);
				const double l = 0.299 * (double)cr + 0.587 * (double)cg + 0.114 * (double)cb;
				if (l >= dark || (double)cg - ((double)cr + (double)cb) * 0.5 < min_green) continue;
				xs.push_back(x);
				zs.push_back(z);
				widens.push_back(widen);
				rgb.push_back(cr);
				rgb.push_back(cg);
				rgb.push_back(cb);
				++kept;
			}
		}
	}
	Dictionary out;
	out["x"] = xs;
	out["z"] = zs;
	out["rgb"] = rgb;
	out["widen"] = widens;
	return out;
}

Dictionary CanopyKernels::build_instances(const PackedFloat64Array &xs, const PackedFloat64Array &zs,
		const PackedFloat32Array &rgb, const PackedFloat64Array &widens,
		const Dictionary &far_params, const Array &dem_rings, bool far_ok,
		const PackedFloat64Array &bands, const PackedFloat64Array &mix_weights,
		bool winter, const Ref<FastNoiseLite> &stand) {
	Dictionary out;
	Array groups_out;
	const int64_t n = xs.size();
	const int64_t n_sp = mix_weights.size();
	const int64_t n_bands = bands.size() - 1;
	if (n == 0 || zs.size() != n || widens.size() != n || rgb.size() < n * 3 || n_sp <= 0 || n_bands <= 0) {
		out["total"] = (int64_t)0;
		out["groups"] = groups_out;
		return out;
	}
	far::Far f = far::read_far(far_params, dem_rings);
	double w_total = 0.0;
	for (int64_t i = 0; i < n_sp; ++i) w_total += mix_weights[i];
	if (w_total <= 0.0) w_total = 1.0;
	std::vector<double> cdf(n_sp);
	double acc = 0.0;
	for (int64_t i = 0; i < n_sp; ++i) {
		acc += mix_weights[i] / w_total;
		cdf[i] = acc;
	}
	std::vector<std::vector<float>> buckets((size_t)(n_sp * n_bands));
	const double *xp = xs.ptr();
	const double *zp = zs.ptr();
	const float *rp = rgb.ptr();
	const double *wp = widens.ptr();
	const double *bp = bands.ptr();
	const bool has_stand = stand.is_valid();
	int64_t total = 0;
	for (int64_t k = 0; k < n; ++k) {
		const double x = xp[k];
		const double z = zp[k];
		if (f.mask.n > 0) {
			const Vector2 muv = far::merc_uv(f, x, z);
			if (f.mask.sample_uv(muv.x, muv.y) > far::MASK_LAND) continue;
		}
		const double y = far_ok ? far::blend_height(f, x, z) : far::height_at_world(f, x, z);
		const double u_sp = hash(x, z, 5.0) * 0.999;
		int64_t sp = n_sp - 1;
		for (int64_t i = 0; i < n_sp; ++i) {
			if (u_sp < cdf[i]) {
				sp = i;
				break;
			}
		}
		const double n2d = has_stand ? (double)stand->get_noise_2d((float)x, (float)z) : 0.0;
		const double st_t = Math::clamp(0.5 + n2d * 0.9, 0.0, 1.0);
		const double sz = Math::lerp(0.75, 1.25, st_t) * Math::lerp(0.8, 1.2, hash(x, z, 4.0));
		const double sw = sz * wp[k];
		const double cr = (double)rp[k * 3];
		const double cg = (double)rp[k * 3 + 1];
		const double cb = (double)rp[k * 3 + 2];
		const double lum = 0.299 * cr + 0.587 * cg + 0.114 * cb;
		const double v = Math::clamp(lum / 0.3, 0.5, 1.25) * (0.88 + 0.24 * hash(x, z, 7.0));
		float col_r, col_g, col_b;
		if (winter) {
			col_r = col_g = col_b = (float)v;
		} else {
			const double warm = Math::clamp((cr - cb) * 2.0, -0.3, 0.3);
			col_r = (float)(v * (1.0 + warm * 0.25));
			col_g = (float)v;
			col_b = (float)(v * (1.0 - warm * 0.3));
		}
		const double r_len = std::sqrt(x * x + z * z);
		int64_t band = 0;
		while (band < n_bands - 1 && r_len >= bp[band + 1]) ++band;
		const double ang = hash(x, z, 6.0) * Math::TAU;
		const double cs = std::cos(ang);
		const double sn = std::sin(ang);
		std::vector<float> &dst = buckets[(size_t)(sp * n_bands + band)];
		const size_t o = dst.size();
		dst.resize(o + 16);
		dst[o + 0] = (float)(cs * sw);
		dst[o + 1] = 0.0f;
		dst[o + 2] = (float)(sn * sw);
		dst[o + 3] = (float)x;
		dst[o + 4] = 0.0f;
		dst[o + 5] = (float)sz;
		dst[o + 6] = 0.0f;
		dst[o + 7] = (float)y;
		dst[o + 8] = (float)(-sn * sw);
		dst[o + 9] = 0.0f;
		dst[o + 10] = (float)(cs * sw);
		dst[o + 11] = (float)z;
		dst[o + 12] = col_r;
		dst[o + 13] = col_g;
		dst[o + 14] = col_b;
		dst[o + 15] = 1.0f;
		++total;
	}
	for (int64_t sp = 0; sp < n_sp; ++sp) {
		for (int64_t band = 0; band < n_bands; ++band) {
			const std::vector<float> &src = buckets[(size_t)(sp * n_bands + band)];
			if (src.empty()) continue;
			PackedFloat32Array pbuf;
			pbuf.resize((int64_t)src.size());
			std::copy(src.begin(), src.end(), pbuf.ptrw());
			Array entry;
			entry.append(sp);
			entry.append(band);
			entry.append(pbuf);
			groups_out.append(entry);
		}
	}
	out["total"] = total;
	out["groups"] = groups_out;
	return out;
}

// VegetationBuilder._hash: sin(...) * 43758.5453 - floor(...)
double veg_hash(double x, double z, double salt) {
	const double v = std::sin(x * 12.9898 + z * 78.233 + salt * 37.719) * 43758.5453;
	return v - std::floor(v);
}

Dictionary CanopyKernels::tree_state(const PackedVector3Array &pos, const PackedInt32Array &spi,
		const PackedVector2Array &scale, const PackedFloat32Array &h_var,
		const PackedByteArray &evergreen, double m2u, int season, int sectors) {
	const int64_t n = pos.size();
	PackedByteArray sector;
	PackedFloat32Array rows;
	sector.resize(n);
	rows.resize(n * 16);
	const Vector3 *pp = pos.ptr();
	const int32_t *spip = spi.ptr();
	const Vector2 *scp = scale.ptr();
	const float *hvp = h_var.ptr();
	const uint8_t *evp = evergreen.ptr();
	uint8_t *secp = sector.ptrw();
	float *rowp = rows.ptrw();
	const int64_t n_sp = h_var.size();
	for (int64_t i = 0; i < n; ++i) {
		const Vector3 p = pp[i];
		const int32_t k = spip[i];
		int s = (int)std::floor((std::atan2((double)p.z, (double)p.x) + Math::PI) / Math::TAU * (double)sectors);
		s = ((s % sectors) + sectors) % sectors;
		secp[i] = (uint8_t)s;
		const double h1 = veg_hash(p.x, p.z, 11.0);
		const double h2 = veg_hash(p.x, p.z, 12.0);
		const double h3 = veg_hash(p.x, p.z, 13.0);
		const double hv = (k >= 0 && k < n_sp) ? (double)hvp[k] : 0.2;
		const Vector2 sc = scp[i];
		const double sy = (double)sc.x * (1.0 + (h1 - 0.5) * 2.0 * hv);
		const double sxz = sy * (double)sc.y * (0.9 + h2 * 0.2);
		Basis basis(Vector3(0, 1, 0), (real_t)(h3 * Math::TAU));
		Vector3 tilt_axis((real_t)std::cos(h1 * 9.0), 0.0f, (real_t)std::sin(h1 * 9.0));
		basis = Basis(tilt_axis, (real_t)((h2 - 0.5) * 0.06)) * basis;
		basis.scale(Vector3((real_t)(sxz * m2u), (real_t)(sy * m2u), (real_t)(sxz * m2u)));
		const double v = 0.9 + h1 * 0.2;
		double cr = v * (0.95 + h2 * 0.1);
		double cg = v;
		double cb = v * (0.95 + h3 * 0.1);
		if (season == 2 && (k < 0 || k >= evergreen.size() || evp[k] == 0)) {
			if (h2 < 0.3) {
				cr = 1.0;
				cg = 0.62 + h3 * 0.15;
				cb = 0.55;
			} else if (h2 > 0.75) {
				cr = 0.92;
				cg = 1.05;
				cb = 0.8;
			}
		}
		float *o = rowp + i * 16;
		o[0] = basis.rows[0].x;
		o[1] = basis.rows[0].y;
		o[2] = basis.rows[0].z;
		o[3] = p.x;
		o[4] = basis.rows[1].x;
		o[5] = basis.rows[1].y;
		o[6] = basis.rows[1].z;
		o[7] = p.y;
		o[8] = basis.rows[2].x;
		o[9] = basis.rows[2].y;
		o[10] = basis.rows[2].z;
		o[11] = p.z;
		o[12] = (float)cr;
		o[13] = (float)cg;
		o[14] = (float)cb;
		o[15] = 1.0f;
	}
	Dictionary out;
	out["sector"] = sector;
	out["rows"] = rows;
	return out;
}

Dictionary CanopyKernels::tree_assign(const PackedVector3Array &pos, const PackedInt32Array &spi,
		const PackedByteArray &sector, const PackedFloat32Array &rows,
		const PackedStringArray &names, const Vector2 &eye, double full_u, double mid_u,
		int64_t budget, int64_t cap, int sectors) {
	const int64_t n = pos.size();
	const Vector3 *pp = pos.ptr();
	const int32_t *spip = spi.ptr();
	const uint8_t *secp = sector.ptr();
	const float *rowp = rows.ptr();
	std::vector<int64_t> keys((size_t)n);
	for (int64_t i = 0; i < n; ++i) {
		const double dx = (double)pp[i].x - (double)eye.x;
		const double dz = (double)pp[i].z - (double)eye.y;
		const double d = std::sqrt(dx * dx + dz * dz);
		const int64_t q = std::min((int64_t)(d * 16.0), (int64_t)0x3fffffff);
		keys[(size_t)i] = (q << 24) | i;
	}
	std::sort(keys.begin(), keys.end());
	struct GroupAcc {
		std::vector<float> buf;
		std::vector<Vector3> origins;
	};
	std::map<int64_t, GroupAcc> groups_acc;
	int64_t lod_counts[3] = { 0, 0, 0 };
	int64_t mesh_trees = 0;
	int64_t imp_trees = 0;
	int64_t dropped = 0;
	for (int64_t key : keys) {
		const int64_t i = key & 0xffffff;
		const Vector3 p = pp[i];
		const double dx = (double)p.x - (double)eye.x;
		const double dz = (double)p.z - (double)eye.y;
		const double d = std::sqrt(dx * dx + dz * dz);
		int lod = d <= full_u ? 0 : (d <= mid_u ? 1 : 2);
		if (lod < 2 && mesh_trees >= budget) lod = 2;
		if (lod == 2 && imp_trees >= cap) {
			++dropped;
			continue;
		}
		if (lod < 2) ++mesh_trees;
		else ++imp_trees;
		++lod_counts[lod];
		const int64_t g = ((int64_t)spip[i] * 3 + lod) * sectors + (int64_t)secp[i];
		GroupAcc &acc = groups_acc[g];
		const float *src = rowp + i * 16;
		acc.buf.insert(acc.buf.end(), src, src + 16);
		acc.origins.push_back(p);
	}
	Dictionary groups;
	for (auto &kv : groups_acc) {
		const int64_t g = kv.first;
		const GroupAcc &acc = kv.second;
		const int64_t count = (int64_t)acc.origins.size();
		PackedFloat32Array pbuf;
		pbuf.resize((int64_t)acc.buf.size());
		std::copy(acc.buf.begin(), acc.buf.end(), pbuf.ptrw());
		PackedVector3Array porig;
		porig.resize(count);
		std::copy(acc.origins.begin(), acc.origins.end(), porig.ptrw());
		const int64_t s = g % sectors;
		const int64_t lod = (g / sectors) % 3;
		const String sp = names[(int64_t)(g / sectors / 3)];
		Array entry;
		entry.append(pbuf);
		entry.append(porig);
		entry.append(count);
		groups[sp + String("|") + String::num_int64(lod) + String("|") + String::num_int64(s)] = entry;
	}
	Array lods;
	lods.append(lod_counts[0]);
	lods.append(lod_counts[1]);
	lods.append(lod_counts[2]);
	Dictionary out;
	out["groups"] = groups;
	out["lod"] = lods;
	out["dropped"] = dropped;
	out["eye"] = eye;
	return out;
}

Dictionary CanopyKernels::eval_tree_ground(const PackedVector2Array &pts, const PackedFloat32Array &surface,
		const PackedFloat32Array &level, int size, double step_units, double water_level_m,
		double datum_m, double y_scale, double treeline_m, double max_slope,
		const Ref<ShoreSampler> &shore_sampler, const Rect2 &shore_bounds,
		const Ref<ShoreDomainIndex> &shore_domains, bool shore_empty) {
	const int64_t n = pts.size();
	PackedByteArray ok;
	PackedFloat32Array heights;
	ok.resize(n);
	heights.resize(n);
	if (n == 0) {
		Dictionary out;
		out["ok"] = ok;
		out["heights"] = heights;
		return out;
	}
	const Vector2 *pp = pts.ptr();
	uint8_t *okp = ok.ptrw();
	float *hp = heights.ptrw();
	const float *sp = surface.ptr();
	const int64_t s_len = surface.size();
	const float *lp = level.ptr();
	const int64_t l_len = level.size();
	const bool has_shore = shore_sampler.is_valid();
	const bool has_domains = shore_domains.is_valid();
	const bool has_grid = size >= 2 && s_len == (int64_t)size * size;
	const bool has_level = size >= 2 && l_len == (int64_t)size * size;
	const ShoreSampler *ss = has_shore ? shore_sampler.ptr() : nullptr;
	const ShoreDomainIndex *sd = has_domains ? shore_domains.ptr() : nullptr;
	const Vector2 sb_min = shore_bounds.position;
	const Vector2 sb_max = shore_bounds.get_end();

	auto sample_h = [&](double x, double z) -> double {
		if (ss != nullptr) {
			const double cx = std::clamp(x, (double)sb_min.x, (double)sb_max.x);
			const double cz = std::clamp(z, (double)sb_min.y, (double)sb_max.y);
			return ss->height(cx, cz);
		}
		if (!has_grid) {
			return water_level_m;
		}
		const double fx = std::clamp(x / step_units + (double)size * 0.5, 0.0, (double)(size - 1));
		const double fz = std::clamp(z / step_units + (double)size * 0.5, 0.0, (double)(size - 1));
		const int x0 = std::min((int)fx, size - 2);
		const int z0 = std::min((int)fz, size - 2);
		const double tx = fx - (double)x0;
		const double tz = fz - (double)z0;
		const int64_t r0 = (int64_t)z0 * size + x0;
		const int64_t r1 = r0 + size;
		const double a = (double)sp[r0] + ((double)sp[r0 + 1] - (double)sp[r0]) * tx;
		const double b = (double)sp[r1] + ((double)sp[r1 + 1] - (double)sp[r1]) * tx;
		return a + (b - a) * tz;
	};

	auto sample_wl = [&](double x, double z) -> double {
		if (!has_level) {
			return water_level_m;
		}
		const double fx = std::clamp(x / step_units + (double)size * 0.5, 0.0, (double)(size - 1));
		const double fz = std::clamp(z / step_units + (double)size * 0.5, 0.0, (double)(size - 1));
		const int x0 = std::min((int)fx, size - 2);
		const int z0 = std::min((int)fz, size - 2);
		double sum = 0.0;
		double wsum = 0.0;
		for (int k = 0; k < 4; ++k) {
			const int px = x0 + (k & 1);
			const int pz = z0 + (k >> 1);
			const float lv = lp[(int64_t)pz * size + px];
			if (std::isinf(lv)) {
				continue;
			}
			const double w = std::max((1.0 - std::abs(fx - (double)px)) * (1.0 - std::abs(fz - (double)pz)), 1e-4);
			sum += (double)lv * w;
			wsum += w;
		}
		if (wsum <= 0.0) {
			return water_level_m;
		}
		return std::max(water_level_m, sum / wsum);
	};

	const double half_e = step_units * 0.5;
	parallel_for((int)n, [&](int i) {
		const double x = (double)pp[i].x;
		const double z = (double)pp[i].y;
		uint8_t status = 1;
		if (!shore_empty) {
			if (ss != nullptr && sd != nullptr && shore_bounds.has_point(pp[i])) {
				if (sd->at(pp[i]) >= 0) {
					status = 2;
				}
			} else {
				const double hy0 = sample_h(x, z);
				if (sample_wl(x, z) - hy0 > 0.0) {
					okp[i] = 0;
					hp[i] = 0.0f;
					return;
				}
			}
		}
		if (max_slope > 0.0 && step_units > 0.0) {
			const double dx = sample_h(x + half_e, z) - sample_h(x - half_e, z);
			const double dz = sample_h(x, z + half_e) - sample_h(x, z - half_e);
			if (std::sqrt(dx * dx + dz * dz) / step_units > max_slope) {
				okp[i] = 0;
				hp[i] = 0.0f;
				return;
			}
		}
		const double hy = sample_h(x, z);
		const double asl = hy / y_scale + datum_m;
		if (asl > treeline_m) {
			okp[i] = 0;
			hp[i] = 0.0f;
			return;
		}
		okp[i] = status;
		hp[i] = (float)hy;
	});
	Dictionary out;
	out["ok"] = ok;
	out["heights"] = heights;
	return out;
}

void CanopyKernels::_bind_methods() {
	ClassDB::bind_static_method("CanopyKernels",
			D_METHOD("probes", "cells", "dists", "steps", "drapes", "lat", "lon", "dark", "min_green", "cell_m",
					"budget"),
			&CanopyKernels::probes);
	ClassDB::bind_static_method("CanopyKernels",
			D_METHOD("build_instances", "xs", "zs", "rgb", "widens", "far_params", "dem_rings", "far_ok",
					"bands", "mix_weights", "winter", "stand"),
			&CanopyKernels::build_instances);
	ClassDB::bind_static_method("CanopyKernels",
			D_METHOD("tree_state", "pos", "spi", "scale", "h_var", "evergreen", "m2u", "season", "sectors"),
			&CanopyKernels::tree_state);
	ClassDB::bind_static_method("CanopyKernels",
			D_METHOD("tree_assign", "pos", "spi", "sector", "rows", "names", "eye", "full_u", "mid_u", "budget",
					"cap", "sectors"),
			&CanopyKernels::tree_assign);
	ClassDB::bind_static_method("CanopyKernels",
			D_METHOD("eval_tree_ground", "pts", "surface", "level", "size", "step_units", "water_level_m",
					"datum_m", "y_scale", "treeline_m", "max_slope", "shore_sampler", "shore_bounds",
					"shore_domains", "shore_empty"),
			&CanopyKernels::eval_tree_ground);
}

} // namespace godot
