#include "shore_mesh.h"
#include "parallel.h"
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <map>
#include <unordered_map>

namespace godot {
namespace {
bool stopped(Object *abort) { return abort && (bool)abort->get("requested"); }
template<class Packed, class Value> Packed pack(const std::vector<Value> &v) {
	Packed out; out.resize(v.size());
	if (!v.empty()) std::memcpy(out.ptrw(), v.data(), v.size() * sizeof(Value));
	return out;
}
Vector2 snap(Vector2 p) { return p.snapped(Vector2(0.01f, 0.01f)); }
Rect2 box_at(Vector2i key, double step, double origin) {
	const Vector2 a = snap(Vector2(origin, origin) + Vector2(key.x, key.y) * (real_t)step);
	const Vector2 b = snap(Vector2(origin, origin) + Vector2(key.x + 1, key.y + 1) * (real_t)step);
	return Rect2(a, b - a);
}
struct Border {
	int axis, line, cell;
	bool operator==(const Border &b) const { return axis == b.axis && line == b.line && cell == b.cell; }
	bool operator<(const Border &b) const { return std::tie(axis, line, cell) < std::tie(b.axis, b.line, b.cell); }
};
struct BorderHash {
	size_t operator()(const Border &b) const {
		return ((size_t)(uint32_t)b.line * 73856093u) ^ ((size_t)(uint32_t)b.cell * 19349663u) ^ (size_t)b.axis;
	}
};
std::vector<Border> borders(Vector3 p, Rect2 box, Vector2i key) {
	std::vector<Border> out;
	if (std::abs((double)p.x - box.position.x) < 0.005) out.push_back({0, key.x, key.y});
	if (std::abs((double)p.x - box.get_end().x) < 0.005) out.push_back({0, key.x + 1, key.y});
	if (std::abs((double)p.z - box.position.y) < 0.005) out.push_back({1, key.y, key.x});
	if (std::abs((double)p.z - box.get_end().y) < 0.005) out.push_back({1, key.y + 1, key.x});
	return out;
}
struct Patch {
	Vector2i key;
	PackedVector3Array points;
	PackedInt32Array owners;
	PackedByteArray hard, paving;
	// ShoreStitch._kind: water, natural, hard, a low quay's walk.
	int kind(int triangle) const { return owners[triangle] >= 0 ? 0 : hard[triangle] == 2 ? 3 : hard[triangle] ? 2 : 1; }
};
std::vector<Patch> read_patches(const Dictionary &input) {
	std::vector<Patch> out;
	const Array keys = input.keys();
	for (int64_t i = 0; i < keys.size(); ++i) {
		Dictionary p = input[keys[i]];
		out.push_back({keys[i], p["triangles"], p["owners"], p["hard"], p["paving"]});
	}
	return out;
}
struct Body {
	double level, end;
	Vector2 a, b;
	bool axis, tidal, still;
	double at(Vector2 p) const {
		if (!axis) return level;
		const Vector2 d = b - a;
		const double t = std::clamp((double)(p - a).dot(d) / std::max((double)d.length_squared(), 0.0001), 0.0, 1.0);
		return Math::lerp(level, end, t);
	}
};
std::vector<Body> read_bodies(const Array &input) {
	std::vector<Body> out;
	for (int64_t i = 0; i < input.size(); ++i) {
		const Dictionary p = input[i]; Body b;
		b.level = p["level"]; b.end = p.get("level_end", b.level);
		b.axis = p.has("level_end"); b.tidal = p.get("tidal", false); b.still = p.get("still_pool", false);
		if (b.axis) { PackedVector2Array axis = p["axis"]; b.a = axis[0]; b.b = axis[1]; }
		out.push_back(b);
	}
	return out;
}
struct VHash {
	size_t operator()(const Vector4 &p) const {
		size_t h = std::hash<float>{}(p.x);
		for (float v : {p.y, p.z, p.w}) h ^= std::hash<float>{}(v) + 0x9e3779b9 + (h << 6) + (h >> 2);
		return h;
	}
};
struct IHash {
	size_t operator()(const Vector3i &p) const {
		size_t h = std::hash<int>{}(p.x);
		for (int v : {p.y, p.z}) h ^= std::hash<int>{}(v) + 0x9e3779b9 + (h << 6) + (h >> 2);
		return h;
	}
};
template<class K, class V, class H>
struct FlatMap {
	struct Slot { K key; V val; bool used = false; };
	std::vector<Slot> slots;
	size_t mask = 0;
	size_t count = 0;
	explicit FlatMap(size_t expected = 64) {
		size_t cap = 64;
		while (cap < expected * 2) cap <<= 1;
		slots.resize(cap);
		mask = cap - 1;
	}
	void grow() {
		std::vector<Slot> old = std::move(slots);
		const size_t cap = old.size() * 2;
		slots.assign(cap, Slot{});
		mask = cap - 1;
		for (const Slot &s : old) {
			if (!s.used) continue;
			size_t idx = H{}(s.key) & mask;
			while (slots[idx].used) idx = (idx + 1) & mask;
			slots[idx] = s;
		}
	}
	V *find(const K &k) {
		size_t idx = H{}(k) & mask;
		while (slots[idx].used) {
			if (slots[idx].key == k) return &slots[idx].val;
			idx = (idx + 1) & mask;
		}
		return nullptr;
	}
	void insert(const K &k, const V &v) {
		if ((count + 1) * 10 >= slots.size() * 7) grow();
		size_t idx = H{}(k) & mask;
		while (slots[idx].used) {
			if (slots[idx].key == k) { slots[idx].val = v; return; }
			idx = (idx + 1) & mask;
		}
		slots[idx] = {k, v, true};
		++count;
	}
};
}

Dictionary ShoreMesh::stitch(const Dictionary &input, int size, double step, double origin, Object *abort) {
	const auto patches = read_patches(input);
	using Heights = std::array<double, 4>;
	// Looked up by border only; each border's stations stay sorted.
	std::unordered_map<Border, std::map<double, Heights>, BorderHash> bins;
	for (const Patch &p : patches) {
		if (stopped(abort)) return Dictionary();
		const Rect2 box = box_at(p.key, step, origin);
		for (int64_t i = 0; i < p.points.size(); ++i) {
			const Vector3 v = p.points[i];
			for (const Border &edge : borders(v, box, p.key)) {
				auto &positions = bins[edge];
				const double along = edge.axis == 0 ? v.z : v.x;
				auto it = positions.emplace(along, Heights{INFINITY, INFINITY, INFINITY, INFINITY}).first;
				const int kind = p.kind(i / 3);
				it->second[kind] = std::min(it->second[kind], (double)v.y);
			}
		}
	}
	Dictionary result;
	for (const Patch &p : patches) {
		if (stopped(abort)) return Dictionary();
		const Rect2 box = box_at(p.key, step, origin);
		std::vector<Vector3> vertices;
		std::vector<int32_t> owners;
		std::vector<uint8_t> hard, paving;
		auto append = [&](Vector3 a, Vector3 b, Vector3 c, int triangle) {
			vertices.insert(vertices.end(), {a, b, c});
			owners.push_back(p.owners[triangle]); hard.push_back(p.hard[triangle]); paving.push_back(p.paving[triangle]);
		};
		for (int64_t i = 0; i + 2 < p.points.size(); i += 3) {
			std::vector<Vector3> ring;
			for (int edge = 0; edge < 3; ++edge) {
				const Vector3 a = p.points[i + edge], b = p.points[i + (edge + 1) % 3];
				ring.push_back(a);
				const auto other = borders(b, box, p.key);
				for (const Border &border : borders(a, box, p.key)) {
					if (std::find(other.begin(), other.end(), border) == other.end()) continue;
					const Vector2 start(a.x, a.z), d(b.x - a.x, b.z - a.z);
					if (d.length_squared() < 0.000001) continue;
					std::vector<std::pair<double, Vector3>> stations;
					for (const auto &entry : bins[border]) {
						const Vector2 q = border.axis == 0 ? Vector2(a.x, entry.first) : Vector2(entry.first, a.z);
						const double t = (double)(q - start).dot(d) / d.length_squared();
						if (t <= 0.00001 || t >= 0.99999) continue;
						const double value = entry.second[p.kind(i / 3)];
						const double y = std::isfinite(value) ? value : Math::lerp((double)a.y, (double)b.y, t);
						stations.push_back({t, Vector3(q.x, y, q.y)});
					}
					std::sort(stations.begin(), stations.end(), [](const auto &a, const auto &b) { return a.first < b.first; });
					for (const auto &station : stations) ring.push_back(station.second);
				}
			}
			if (ring.size() == 3) append(ring[0], ring[1], ring[2], i / 3);
			else {
				const Vector3 centre = (p.points[i] + p.points[i + 1] + p.points[i + 2]) / (real_t)3.0;
				for (size_t j = 0; j < ring.size(); ++j) append(centre, ring[j], ring[(j + 1) % ring.size()], i / 3);
			}
		}
		Dictionary out;
		out["triangles"] = pack<PackedVector3Array>(vertices); out["owners"] = pack<PackedInt32Array>(owners);
		out["hard"] = pack<PackedByteArray>(hard); out["paving"] = pack<PackedByteArray>(paving);
		result[p.key] = out;
	}
	return result;
}

Array ShoreMesh::surface(const Array &source, const Dictionary &input, int size, double step, double origin,
		const Array &p_bodies, const Ref<ShoreSampler> &sampler, Object *abort) {
	const PackedVector3Array src_v = source[Mesh::ARRAY_VERTEX], src_n = source[Mesh::ARRAY_NORMAL];
	const PackedColorArray src_c = source[Mesh::ARRAY_COLOR];
	const PackedVector2Array src_uv = source[Mesh::ARRAY_TEX_UV], src_uv2 = source[Mesh::ARRAY_TEX_UV2];
	const PackedInt32Array src_i = source[Mesh::ARRAY_INDEX];
	const PackedFloat32Array src_t = source[Mesh::ARRAY_TANGENT];
	const auto bodies = read_bodies(p_bodies);
	const auto patches = read_patches(input);
	size_t patch_verts = 0;
	for (const Patch &p : patches) patch_verts += (size_t)p.points.size();
	const size_t est_verts = (size_t)src_v.size() + patch_verts / 2;
	std::vector<Vector3> vertices, normals;
	std::vector<Color> colors;
	std::vector<Vector2> uv, uv2;
	std::vector<float> tangents;
	std::vector<int32_t> indices, old(src_v.size(), -1);
	vertices.reserve(est_verts);
	normals.reserve(est_verts);
	colors.reserve(est_verts);
	uv.reserve(est_verts);
	uv2.reserve(est_verts);
	tangents.reserve(est_verts * 4);
	indices.reserve((size_t)src_i.size() + patch_verts);
	FlatMap<Vector4, int, VHash> welded(std::max<size_t>(est_verts, 64));
	auto emit = [&](Vector3 p, Vector3 normal, Color color, Vector2 tex, Vector2 bank, const float *tangent) {
		const Vector4 key(p.x, p.y, p.z, bank.y);
		if (int *found = welded.find(key)) {
			const int id = *found;
			normals[id] += normal;
			indices.push_back(id);
			return id;
		}
		const int id = (int)vertices.size();
		welded.insert(key, id);
		vertices.push_back(p); normals.push_back(normal); colors.push_back(color); uv.push_back(tex); uv2.push_back(bank);
		tangents.insert(tangents.end(), tangent, tangent + 4);
		indices.push_back(id);
		return id;
	};
	const Vector3 *svp = src_v.ptr(), *snp = src_n.ptr();
	const Color *scp = src_c.ptr();
	const Vector2 *suvp = src_uv.ptr(), *suv2p = src_uv2.ptr();
	const int32_t *sip = src_i.ptr();
	const float *stp = src_t.ptr();
	for (int64_t i = 0; i < src_i.size(); ++i) {
		if ((i & 4095) == 0 && stopped(abort)) return Array();
		const int id = sip[i];
		if (old[id] < 0) old[id] = emit(svp[id], snp[id], scp[id], suvp[id], suv2p[id], stp + id * 4);
		else indices.push_back(old[id]);
	}
	struct PatchVert {
		Vector3 p, normal;
		Color color;
		Vector2 tex, bank;
	};
	std::vector<std::vector<PatchVert>> computed(patches.size());
	const ShoreSampler *ss = sampler.is_valid() ? sampler.ptr() : nullptr;
	parallel_for((int)patches.size(), [&](int pi) {
		const Patch &patch = patches[(size_t)pi];
		const int64_t npts = patch.points.size();
		if (npts < 3) return;
		std::vector<PatchVert> &out_p = computed[(size_t)pi];
		out_p.reserve((size_t)npts);
		const int base = patch.key.y * size + patch.key.x;
		const Vector3 *pp = patch.points.ptr();
		const int32_t *op = patch.owners.ptr();
		const uint8_t *hp = patch.hard.ptr();
		const uint8_t *pav = patch.paving.ptr();
		FlatMap<Vector3i, double, IHash> local_wet(64);
		for (int64_t i = 0; i + 2 < npts; i += 3) {
			Vector3 normal = (pp[i + 2] - pp[i]).cross(pp[i + 1] - pp[i]).normalized();
			if (normal.y < 0) normal = -normal;
			const int tri = (int)(i / 3);
			const int owner = op[tri];
			const bool need_wet = owner < 0 && !hp[tri] && ss != nullptr;
			const double pav_v = pav[tri];
			for (int j = 0; j < 3; ++j) {
				const Vector3 p = pp[i + j];
				const Vector2 xz(p.x, p.z);
				Vector2 f = ((xz - Vector2(origin, origin)) / (real_t)step - Vector2(patch.key.x, patch.key.y)).clamp(Vector2(), Vector2(1, 1));
				const Color c = scp[base].lerp(scp[base + 1], f.x).lerp(scp[base + size].lerp(scp[base + size + 1], f.x), f.y);
				const Vector2 tex = suvp[base].lerp(suvp[base + 1], f.x).lerp(suvp[base + size].lerp(suvp[base + size + 1], f.x), f.y);
				const double level = owner >= 0 ? bodies[owner].at(xz) : suv2p[base].x;
				double bank = pav_v;
				if (need_wet) {
					const Vector3i key((int)Math::round((double)p.x * 100), (int)Math::round((double)p.z * 100), 0);
					if (double *cached = local_wet.find(key)) {
						bank = *cached;
					} else {
						const Vector4 near = ss->nearest_bank(xz, 2);
						if (near.x >= 0) bank = -std::clamp(1.0 - (double)near.w / 1.5, 0.0, 1.0);
						local_wet.insert(key, bank);
					}
				}
				out_p.push_back({p, normal, c, tex, Vector2(level, bank)});
			}
		}
	});
	const float tangent[] = {1, 0, 0, 1};
	for (size_t pi = 0; pi < computed.size(); ++pi) {
		if ((pi & 63) == 0 && stopped(abort)) return Array();
		for (const PatchVert &pv : computed[pi]) {
			emit(pv.p, pv.normal, pv.color, pv.tex, pv.bank, tangent);
		}
	}
	for (auto &n : normals) n.normalize();
	Array out = source.duplicate();
	out[Mesh::ARRAY_VERTEX] = pack<PackedVector3Array>(vertices); out[Mesh::ARRAY_NORMAL] = pack<PackedVector3Array>(normals);
	out[Mesh::ARRAY_COLOR] = pack<PackedColorArray>(colors); out[Mesh::ARRAY_TEX_UV] = pack<PackedVector2Array>(uv);
	out[Mesh::ARRAY_TEX_UV2] = pack<PackedVector2Array>(uv2); out[Mesh::ARRAY_INDEX] = pack<PackedInt32Array>(indices);
	out[Mesh::ARRAY_TANGENT] = pack<PackedFloat32Array>(tangents);
	return out;
}

Array ShoreMesh::water(const Dictionary &patches, int size, double step, double origin, const Array &p_bodies,
		const Ref<ShoreDomainIndex> &domains, const PackedFloat32Array &distance, const PackedFloat32Array &hard_distance, const Vector4 &calibration, Object *abort) {
	const auto bodies = read_bodies(p_bodies);
	struct Batch {
		std::vector<Vector3> vertices;
		std::vector<Color> colors;
		std::vector<Vector2> flow;
		std::vector<int32_t> indices;
		FlatMap<Vector3i, int, IHash> welded{4096};
	};
	Batch batches[2];
	auto append = [&](int owner, Vector2 p) {
		const Body &body = bodies[owner]; Batch &batch = batches[body.still ? 1 : 0];
		const Vector3i key((int)Math::round((double)p.x * 100), (int)Math::round((double)p.y * 100), owner);
		int id;
		if (int *found = batch.welded.find(key)) id = *found;
		else {
			id = (int)batch.vertices.size(); batch.welded.insert(key, id);
			const Vector2 f = ((p - Vector2(origin, origin)) / (real_t)step).clamp(Vector2(), Vector2(size - 1, size - 1));
			const int ix = std::min((int)f.x, size - 2), iz = std::min((int)f.y, size - 2), k = iz * size + ix;
			const double d = Math::lerp(Math::lerp((double)distance[k], (double)distance[k + 1], (double)f.x - ix),
				Math::lerp((double)distance[k + size], (double)distance[k + size + 1], (double)f.x - ix), (double)f.y - iz);
			const double hard = Math::lerp(Math::lerp((double)hard_distance[k], (double)hard_distance[k + 1], (double)f.x - ix),
				Math::lerp((double)hard_distance[k + size], (double)hard_distance[k + size + 1], (double)f.x - ix), (double)f.y - iz);
			const double ramp = calibration.x * (body.tidal && hard > d + step * 1.5 ? calibration.y : 1.0);
			batch.vertices.emplace_back(p.x, body.at(p) + 0.03, p.y);
			batch.colors.emplace_back(std::clamp(d / ramp, 0.0, 1.0), body.tidal ? 1.0 : 0.0, std::clamp(d / calibration.z, 0.0, 1.0));
			batch.flow.push_back(body.axis ? (body.b - body.a).normalized() * calibration.w : Vector2());
		}
		batch.indices.push_back(id);
	};
	for (int z = 0; z < size - 1; ++z) {
		if (stopped(abort)) return Array();
		for (int x = 0; x < size - 1; ++x) {
			const Vector2i key(x, z);
			if (patches.has(key)) {
				const Dictionary patch = patches[key]; const PackedVector3Array triangles = patch["triangles"];
				const PackedInt32Array owners = patch["owners"];
				for (int64_t i = 0; i + 2 < triangles.size(); i += 3) if (owners[i / 3] >= 0) {
					for (int j = 0; j < 3; ++j) append(owners[i / 3], Vector2(triangles[i + j].x, triangles[i + j].z));
				}
			} else {
				const Rect2 box = box_at(key, step, origin); const int owner = domains->at(box.get_center());
				if (owner < 0) continue;
				const Vector2 a = box.position, b(box.get_end().x, a.y), c = box.get_end(), d(a.x, c.y);
				for (const Vector2 &p : {a, b, d, b, c, d}) append(owner, p);
			}
		}
	}
	Array out;
	for (const auto &batch : batches) {
		Array arrays;
		arrays.push_back(pack<PackedVector3Array>(batch.vertices)); arrays.push_back(pack<PackedColorArray>(batch.colors));
		arrays.push_back(pack<PackedInt32Array>(batch.indices)); arrays.push_back(pack<PackedVector2Array>(batch.flow));
		out.push_back(arrays);
	}
	return out;
}

void ShoreMesh::_bind_methods() {
	ClassDB::bind_static_method("ShoreMesh", D_METHOD("stitch", "patches", "size", "step", "origin", "abort"), &ShoreMesh::stitch);
	ClassDB::bind_static_method("ShoreMesh", D_METHOD("surface", "source", "patches", "size", "step", "origin", "bodies", "sampler", "abort"), &ShoreMesh::surface);
	ClassDB::bind_static_method("ShoreMesh", D_METHOD("water", "patches", "size", "step", "origin", "bodies", "domains", "distance", "hard_distance", "calibration", "abort"), &ShoreMesh::water);
}
}
