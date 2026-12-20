class_name Precipitation
extends GPUParticles3D

## Falling rain and snow around the viewpoint, for ViewConditions.
##
## Near field: GPU particles at real fall speeds (rain 3.5-9 m/s, snow
## about 1 m/s, no acceleration: both fall at terminal velocity) with a
## shader that turns each one to the camera about its own fall line.
## Streaks narrower than a pixel are widened and dimmed by the same
## ratio, so distant rain keeps its brightness instead of crawling.
## Each one lives for a few metres of fall and fades in and out, so none
## pops in view and few are spent underground.
## Depth: two cylinders of scrolling streaks or flakes further out give
## the sheets of weather a particle box cannot reach (High and Ultra).
##
## The camera rig turns with the view, but weather does not: the system
## follows the eye's position only, so drops keep falling down the world
## and the far sheets stay put as the view pans.
##
## Fall speed, drop size and density follow WeatherLook.particle_params.
## Rain and snow take the sky's horizon colour, so they stay the level of
## the light they scatter: bright in a pale deck, faint at night.

## Particle budget per preset: Fast, Balanced, High, Ultra.
const AMOUNT := [800, 1300, 2400, 3600]
const MOBILE_AMOUNT := [600, 900, 1200, 1800]

static func _amount_for(tier: int) -> int:
	return int((MOBILE_AMOUNT if OS.has_feature("mobile") else AMOUNT)[tier])
## Half-extents (m) of the emission box around the eye.
const RAIN_BOX := Vector3(18.0, 12.0, 18.0)
## Snow's box is the tighter: the same budget fills the air near the eye,
## where flakes are big enough to read (and to catch a lamp); the veils
## carry the distance.
const SNOW_BOX := Vector3(14.0, 8.0, 14.0)
## Metres each particle falls before it fades out.
const RAIN_TRAVEL_M := 8.0
const SNOW_TRAVEL_M := 7.0
## The box stands this far above the eye: weather comes from above.
const BOX_UP_M := 8.0
## Veil cylinders: radius (m), streak columns per metre of circumference.
const VEILS := [[14.0, 16.0], [38.0, 7.0]]
const VEIL_HEIGHT_M := 70.0
const VEIL_MIN_PRESET := 2
## Wind direction: the water's own (WaterShader.WIND).
const WIND := WaterShader.WIND

const SHADER := """
shader_type spatial;
// Lit (not unshaded): the street lamps light the flakes and drops that
// pass through their pools at night; the sky's own level is emission.
render_mode blend_mix, depth_draw_never, cull_disabled, shadows_disabled, diffuse_lambert_wrap, specular_disabled, world_vertex_coords;

uniform vec3 tint : source_color = vec3(0.8);
// What real light (lamps, sun) makes of a flake or drop: by day a share
// of the sky's level, at night white, so it flares only in a lamp's pool.
uniform vec3 lit_col = vec3(0.24);
uniform vec2 wind_xz = vec2(0.86, 0.51);
uniform float opacity = 0.4;
uniform bool snow = false;
uniform vec2 quad_m = vec2(0.006, 0.45);
uniform vec3 fall_dir = vec3(0.0, -1.0, 0.0);
uniform float reach_m = 18.0;
#ifdef SCREEN_CONTRAST
uniform sampler2D screen_tex : hint_screen_texture, filter_linear;
#endif

varying float fade;
// Snow: x the flake's seed, y how out of focus it is (0 sharp .. 1), z size/detail weight.
varying vec3 flake;

vec3 hash31(float p) {
	vec3 p3 = fract(vec3(p) * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.xxy + p3.yzz) * p3.zyx);
}

void vertex() {
	// world_vertex_coords: VERTEX arrives in world space with the particle's
	// own transform applied (unit scale, no rotation: apply() keeps both),
	// so the quad corner off the UV gives back the particle's centre.
	// MODEL_MATRIX holds only the emitter here: reading the centre and the
	// scale from it put every flake at one point and none was ever seen.
	vec2 corner = vec2(UV.x - 0.5, 0.5 - UV.y);
	vec3 c = VERTEX - vec3(corner, 0.0);
	// Per-particle size, seed and vertical jitter from a trig-free hash.
	vec3 rnd = hash31(float(INSTANCE_ID) + 17.31);
	float h1 = rnd.x;
	float s = mix(snow ? 0.5 : 0.7, snow ? 1.7 : 1.3, h1);
	float seed = rnd.y;
	float k = snow ? clamp((s - 0.5) / 1.2, 0.0, 1.0) : 0.0;
	if (snow) {
		// Decorrelate particles born on the same 15 Hz tick so none share a plane.
		c.y += (rnd.z - 0.5) * 3.2;
		// Lighter flakes flutter and swirl more; heavier clumps fall steadier.
		float flutter = mix(1.25, 0.65, k);
		float ph = seed * 6.2831853;
		c.x += (sin(c.y * 1.1 + ph) * 0.35 + sin(c.y * 2.9 + ph * 2.0) * 0.12) * flutter;
		c.z += (cos(c.y * 0.9 + ph * 1.7) * 0.35 + cos(c.y * 2.4 - ph * 1.3) * 0.10) * flutter;
		// Gusts: the wind rises and falls every several seconds and
		// sweeps the air downwind, a front that rolls through the box.
		float front = dot(c.xz, wind_xz) * 0.08;
		float gust = sin(TIME * 0.35 - front) * 0.6 + sin(TIME * 0.83 - front * 1.7 + 1.3) * 0.4;
		c.xz += wind_xz * gust * (1.1 + 0.45 * flutter) + vec2(-wind_xz.y, wind_xz.x) * sin(TIME * 0.5 - front + ph) * 0.28 * flutter;
	}
	vec3 to_cam = CAMERA_POSITION_WORLD - c;
	float dist = max(length(to_cam), 0.05);
	vec3 v = to_cam / dist;
	vec3 up = snow ? normalize(INV_VIEW_MATRIX[1].xyz) : normalize(-fall_dir);
	// Looking along the fall line leaves no side: take any other axis.
	vec3 side = cross(up, v);
	side = length(side) > 1e-3 ? normalize(side)
		: normalize(cross(up, abs(up.x) < 0.9 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0)));
	// One pixel's width in metres at this distance. abs: the projection's
	// y scale is negative here (flipped), which made every width negative,
	// the energy below zero and every flake invisible.
	float px = dist * 2.0 / abs(PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
	vec2 size = quad_m * s;
	float blur = 0.0;
	if (snow) {
		// Most flakes are small; the odd one is a clump of several.
		size = quad_m * (0.55 + 1.9 * k * k * k);
		// Close to the lens a flake is out of focus: bigger and fainter.
		blur = 1.0 - smoothstep(0.3, 1.6, dist);
		size *= 1.0 + 1.6 * blur;
	}
	float min_w = px * (snow ? 1.6 : 1.2);
	float energy = min(1.0, size.x / min_w);
	size.x = max(size.x, min_w);
	if (snow) {
		size.y = size.x;
	}
	// The billboard is built in world space from the quad's own corner
	// (UV): overriding MODELVIEW_MATRIX was not honoured and no particle
	// ever drew.
	VERTEX = c + side * (corner.x * size.x) + up * (corner.y * size.y);
	// A flake scatters light from every side; street lamps and the sun
	// shine from above, so it is lit as a surface facing up (facing the
	// eye, a lamp overhead met it edge-on and it never flared).
	NORMAL = vec3(0.0, 1.0, 0.0);
	// No huge smears against the lens; no visible edge at the box's reach or top/bottom.
	float near_fade = snow ? smoothstep(0.12, 0.5, dist) / (1.0 + 2.6 * blur * blur) : smoothstep(0.4, 2.2, dist);
	float dy = c.y - CAMERA_POSITION_WORLD.y;
	float vert_fade = snow ? smoothstep(-6.5, -2.5, dy) * (1.0 - smoothstep(11.5, 16.5, dy)) : 1.0;
	fade = energy * near_fade * vert_fade * (1.0 - smoothstep(reach_m * 0.7, reach_m * 1.15, dist));
	// No per-particle age fade: INSTANCE_CUSTOM never carried the age
	// here and the fade zeroed every flake (they had never drawn). The
	// box's reach and vertical fades above keep births and deaths out of sight.
	flake = vec3(seed, blur, k * energy);
}

void fragment() {
	vec2 q = UV * 2.0 - 1.0;
	float a;
	vec3 col = tint;
	if (snow) {
		// 3D tumbling: spin in screen plane and foreshorten as the flake flips.
		float spin_dir = flake.x > 0.5 ? 1.0 : -1.0;
		float ang = TIME * (0.7 + 1.9 * fract(flake.x * 3.7)) * spin_dir + flake.x * 40.0;
		float ca = cos(ang);
		float sa = sin(ang);
		vec2 r = mat2(vec2(ca, sa), vec2(-sa, ca)) * q;
		float tumble = TIME * (1.1 + 1.8 * fract(flake.x * 11.3)) + flake.x * 23.0;
		float aspect = mix(0.58 + 0.42 * abs(sin(tumble)), 1.0, flake.y);
		r.x /= mix(aspect, 1.0, 0.25);
		// Organic irregular clump / feathered silhouette for in-focus flakes;
		// fades smoothly to a soft disc when tiny or out of focus.
		float d = length(r);
		float detail = clamp(flake.z, 0.0, 1.0) * (1.0 - flake.y);
		if (detail > 0.02) {
			float th = atan(r.y, r.x);
			float p1 = flake.x * 6.2831853;
			float p2 = fract(flake.x * 17.3) * 6.2831853;
			float lobes = 0.09 * sin(3.0 * th + p1) + 0.06 * cos(5.0 * th - p2) + 0.04 * cos(6.0 * th + p1 * 1.5);
			d -= lobes * detail * smoothstep(0.15, 0.75, d);
		}
		float edge_in = mix(0.24, 0.0, flake.y);
		float edge_out = mix(0.95, 0.78, detail);
		float core = 1.0 - smoothstep(edge_in, edge_out, d);
		float wisp = (1.0 - smoothstep(0.0, 0.98, d)) * 0.35;
		a = mix(core, max(core, wisp), 0.5 * (1.0 - flake.y));
		// Per-flake brightness variation and subtle forward-scatter glint while tumbling.
		float glint = pow(max(0.0, sin(tumble)), 8.0) * 0.22 * (1.0 - flake.y);
		col *= (0.86 + 0.24 * fract(flake.x * 13.7)) + glint;
#ifdef SCREEN_CONTRAST
		// Flakes scatter the light they get, so against a sky brighter
		// than that they read grey, against dark walls white.
		float bg = dot(texture(screen_tex, SCREEN_UV).rgb, vec3(0.2126, 0.7152, 0.0722));
		float lit = max(dot(tint, vec3(0.2126, 0.7152, 0.0722)), 0.02);
		col *= mix(1.08, 0.62, smoothstep(0.6, 1.1, bg / lit));
#endif
	} else {
		// Sharp across, tapering along the fall line.
		a = (1.0 - abs(q.x)) * (1.0 - smoothstep(0.1, 1.0, abs(q.y)));
	}
	ALBEDO = lit_col;
	// By day the sun's share comes on top of this: a little under the sky.
	EMISSION = col * 0.85;
	ALPHA = clamp(a * opacity * fade, 0.0, 1.0);

}
"""

const VEIL_SHADER := """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

uniform vec3 tint : source_color = vec3(0.8);
uniform float opacity = 0.1;
uniform bool snow = false;
uniform float columns = 200.0;
// Flake cells per metre, so round flakes stay round at either radius.
uniform float cells_per_m = 4.0;
uniform float height_m = 70.0;
uniform float fall_mps = 8.0;
uniform float slant = 0.25;
uniform vec2 wind_xz = vec2(0.86, 0.51);
uniform float seed = 0.0;

// Height along the cylinder, 0 at its top rim to 1 at the bottom:
// CylinderMesh's own V covers only part of the texture range.
varying float down;

void vertex() {
	down = clamp(0.5 - VERTEX.y / height_m, 0.0, 1.0);
}

float v_hash(float x) { return fract(sin(x * 91.17 + seed) * 43758.5453); }

// Trig-free 2D->3D hash: avoids sin() precision collapse and diagonal lattice
// banding at large column/row indices on 32-bit GPU floats.
vec3 v_hash3(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yxz + 33.33);
	return fract((p3.xxy + p3.yzz) * p3.zyx);
}

float rain_layer(vec2 uv, float t) {
	float x = uv.x * columns;
	float id = floor(x);
	float h = v_hash(id);
	// Streaks a few metres long sliding down their own column.
	float y = fract(uv.y * height_m / (2.5 + h * 3.0) - t * fall_mps * (0.8 + h * 0.4) / 4.0 + h * 13.0);
	float body = smoothstep(0.0, 0.06, y) * (1.0 - smoothstep(0.06, 0.34, y));
	float across = 1.0 - abs(fract(x) * 2.0 - 1.0);
	return body * smoothstep(0.35, 1.0, across) * step(h, 0.8);
}

float snow_pass(vec2 uv, float t, float scale, float speed_mul, float density, float size_mul, float layer_seed) {
	float cols = max(round(columns * 0.25 * scale), 1.0);
	float cpm = cells_per_m * scale;
	float ang = uv.x * 6.2831853;
	float wind_tan = wind_xz.x * cos(ang) - wind_xz.y * sin(ang);
	float ym = (uv.y - 0.5) * height_m;
	// Seamless 3D-consistent wind shear plus gentle gust sway.
	float sway = sin(uv.y * 11.0 + t * (0.45 + 0.15 * layer_seed) + ang * 2.0 + layer_seed * 4.1) * 0.18
		+ cos(uv.y * 23.0 - t * 0.72 - ang * 3.0 + layer_seed * 2.3) * 0.09;
	float gx = uv.x * cols - ym * cpm * slant * wind_tan + sway;
	float col_id = mod(floor(gx), cols);
	vec3 hc = v_hash3(vec2(col_id + layer_seed * 71.0, seed * 13.7 + layer_seed * 19.3));
	float gy = (uv.y * height_m - t * fall_mps * speed_mul) * cpm + hc.x * 37.0;
	// Compute screen-space derivative in uniform control flow before per-cell branching.
	float fw = min(length(fwidth(vec2(gx, gy))) * 0.65, 0.25);
	float row_id = floor(gy);
	vec3 h = v_hash3(vec2(col_id + layer_seed * 113.0, row_id + seed * 31.7));
	if (h.x > density) {
		return 0.0;
	}
	vec3 h2 = v_hash3(vec2(col_id * 1.37 + 19.1, row_id * 1.73 + layer_seed * 53.7 + seed * 17.3));
	// Skewed size distribution: mostly fine specks, occasional soft clumps.
	float k = h.y * h.y;
	float r = (0.045 + 0.075 * k) * size_mul;
	float aa = max(fw, r * 0.35);
	// Keep jitter + r + AA skirt inside the cell so flakes never clip on borders.
	float max_j = max(0.47 - r - aa * 0.6, 0.02);
	vec2 j = vec2(
		(h2.x - 0.5) * 1.5 * max_j + sin(t * (0.6 + 0.7 * h.z) + h2.z * 6.2831853) * 0.25 * max_j,
		(h2.y - 0.5) * 1.9 * max_j
	);
	vec2 c = vec2(fract(gx), fract(gy)) - 0.5 - j;
	float fang = t * (0.6 + 1.4 * h.z) + h2.z * 6.2831853;
	float ca = cos(fang);
	float sa = sin(fang);
	vec2 rc = mat2(vec2(ca, sa), vec2(-sa, ca)) * c;
	rc.x /= 0.72 + 0.28 * h2.z;
	float d = length(rc);
	float a = 1.0 - smoothstep(max(r - aa, 0.0), r + aa * 0.6, d);
	float energy = min(1.0, r / max(aa, 1e-4));
	return a * energy * (0.65 + 0.35 * h.z);
}

float snow_layer(vec2 uv, float t) {
	// Three non-commensurate parallax sheets eliminate any grid or column pattern.
	float a = snow_pass(uv, t, 1.00, 1.08, 0.22, 1.05, 1.0);
	a = max(a, snow_pass(uv, t, 1.47, 0.88, 0.26, 0.92, 2.0) * 0.82);
	a = max(a, snow_pass(uv, t, 2.13, 0.71, 0.30, 0.78, 3.0) * 0.62);
	return a;
}

void fragment() {
	vec2 uv = vec2(UV.x, down);
	float a = snow ? snow_layer(uv, TIME) : rain_layer(uv, TIME);
	// Fades out above and below the band of air around the eye.
	float band = smoothstep(0.0, 0.2, down) * (1.0 - smoothstep(0.8, 1.0, down));
	ALBEDO = tint;
	ALPHA = clamp(a * opacity * band, 0.0, 1.0);
}
"""

const DRIFT_SHADER := """
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, shadows_disabled, unshaded;

uniform vec3 tint : source_color = vec3(0.88, 0.91, 0.96);
uniform float opacity = 0.0;
uniform float speed = 4.0;

float dhash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float dnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(dhash(i), dhash(i + vec2(1.0, 0.0)), f.x),
		mix(dhash(i + vec2(0.0, 1.0)), dhash(i + vec2(1.0, 1.0)), f.x), f.y);
}

void fragment() {
	vec2 p = vec2(UV.x * 18.0 - TIME * speed, UV.y * 4.0);
	float w1 = dnoise(p);
	float w2 = dnoise(p * 2.3 + vec2(-TIME * speed * 0.4, 1.7));
	float streak = smoothstep(0.38, 0.85, w1 * 0.65 + w2 * 0.35);
	float vert = smoothstep(0.0, 0.18, UV.y) * (1.0 - smoothstep(0.45, 1.0, UV.y));
	ALBEDO = tint;
	ALPHA = clamp(streak * vert * opacity, 0.0, 0.35);
}
"""

static var _shader: Shader
static var _contrast_shader: Shader
static var _veil_shader: Shader
static var _drift_shader: Shader

static func _compiled(cached: Shader, code: String) -> Shader:
	if cached != null:
		return cached
	var sh := Shader.new()
	sh.code = code
	return sh

## The particle system (and its veils) under `parent`, the camera rig.
static func build(parent: Node3D, preset: int) -> GPUParticles3D:
	_shader = _compiled(_shader, SHADER)
	_contrast_shader = _compiled(_contrast_shader, SHADER.replace("shader_type spatial;", "shader_type spatial;\n#define SCREEN_CONTRAST"))
	_veil_shader = _compiled(_veil_shader, VEIL_SHADER)
	_drift_shader = _compiled(_drift_shader, DRIFT_SHADER)
	var p := Precipitation.new()
	p.name = "Precipitation"
	p.top_level = true
	p.amount = _amount_for(RenderSettings.clamp_preset(preset))
	p.lifetime = 2.5
	p.emitting = false
	p.visible = false
	# Rain is out to a box's reach of the eye: never culled as one object.
	p.visibility_aabb = AABB(Vector3(-70.0, -60.0, -70.0), Vector3(140.0, 100.0, 140.0))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := ParticleProcessMaterial.new()
	mat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	mat.gravity = Vector3.ZERO
	p.process_material = mat
	var quad := QuadMesh.new()
	var qm := ShaderMaterial.new()
	qm.shader = _flake_shader(RenderSettings.clamp_preset(preset))
	quad.material = qm
	p.draw_pass_1 = quad
	parent.add_child(p)
	p.position = Vector3(0.0, BOX_UP_M, 0.0)
	p.set_process(false)
	for i in VEILS.size():
		p.add_child(_veil(i))
	p.add_child(_drift_veil())
	_set_veils(p, RenderSettings.clamp_preset(preset) >= VEIL_MIN_PRESET)
	return p

## Follows the eye while it falls; idle (not even processed) in clear weather.
## Particles live in world space, so an eye that jumps (a new look, a
## street-level hop) would leave the air behind it empty for a lifetime:
## a jump past half the box refills it at once (restart runs the preroll).
func _process(_delta: float) -> void:
	var rig := get_parent() as Node3D
	if rig != null:
		var at := rig.global_position + Vector3(0.0, BOX_UP_M, 0.0)
		var reach := (process_material as ParticleProcessMaterial).emission_box_extents.x * 0.5
		var jumped := at.distance_to(position) > reach
		position = at
		if jumped and emitting:
			restart()

## High and Ultra read what lies behind each flake (one screen copy a
## frame), so flakes go grey against a bright sky as real ones do. Mobile
## skips the screen copy to avoid breaking Metal TBDR tile memory.
static func _flake_shader(tier: int) -> Shader:
	return _contrast_shader if tier >= VEIL_MIN_PRESET and not OS.has_feature("mobile") else _shader

static func _veil(i: int) -> MeshInstance3D:
	var radius := float(VEILS[i][0])
	var cyl := CylinderMesh.new()
	cyl.top_radius = radius
	cyl.bottom_radius = radius
	cyl.height = VEIL_HEIGHT_M
	cyl.radial_segments = 48
	cyl.rings = 1
	cyl.cap_top = false
	cyl.cap_bottom = false
	var mi := MeshInstance3D.new()
	mi.name = "Veil%d" % i
	mi.mesh = cyl
	mi.position = Vector3(0.0, -BOX_UP_M, 0.0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var m := ShaderMaterial.new()
	m.shader = _veil_shader
	m.set_shader_parameter("columns", round(TAU * radius * float(VEILS[i][1])))
	m.set_shader_parameter("cells_per_m", float(VEILS[i][1]) * 0.25)
	m.set_shader_parameter("height_m", VEIL_HEIGHT_M)
	m.set_shader_parameter("seed", float(i) * 3.7)
	mi.material_override = m
	return mi

static func _drift_veil() -> MeshInstance3D:
	var cyl := CylinderMesh.new()
	cyl.top_radius = 11.0
	cyl.bottom_radius = 11.0
	cyl.height = 3.2
	cyl.radial_segments = 36
	cyl.rings = 1
	cyl.cap_top = false
	cyl.cap_bottom = false
	var mi := MeshInstance3D.new()
	mi.name = "DriftVeil"
	mi.mesh = cyl
	mi.position = Vector3(0.0, -BOX_UP_M - 0.3, 0.0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visible = false
	var m := ShaderMaterial.new()
	m.shader = _drift_shader
	mi.material_override = m
	return mi

static func _veil_nodes(p: GPUParticles3D) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	for c in p.get_children():
		if c is MeshInstance3D and c.name.begins_with("Veil"):
			out.append(c)
	return out

## Drives low-altitude wind-swept snow spindrift when snow lies on the ground
## and wind exceeds 25 km/h. Zero GPU cost when hidden.
static func set_blowing_snow(p: GPUParticles3D, strength: float, wind_kmh: float,
		sky: Color = Color(0.88, 0.91, 0.96)) -> void:
	if p == null:
		return
	var mi := p.get_node_or_null("DriftVeil") as MeshInstance3D
	if mi == null:
		return
	var active := strength > 0.01
	mi.visible = active
	if active:
		var m := mi.material_override as ShaderMaterial
		m.set_shader_parameter("opacity", clampf(0.08 + 0.22 * strength, 0.0, 0.30))
		m.set_shader_parameter("speed", clampf(wind_kmh / 12.0, 1.5, 6.5))
		m.set_shader_parameter("tint", Color(sky.r * 1.15, sky.g * 1.18, sky.b * 1.22).clamp())
		p.visible = true
		p.set_process(true)
	elif not p.emitting:
		p.visible = false
		p.set_process(false)

static func _set_veils(p: GPUParticles3D, on: bool) -> void:
	var veils := _veil_nodes(p)
	var mobile := OS.has_feature("mobile")
	for i in veils.size():
		veils[i].visible = on and (not mobile or i == 0)

## A preset change re-budgets the particles; the veils are High and up.
static func set_quality(p: GPUParticles3D, preset: int) -> void:
	if p == null:
		return
	var tier := RenderSettings.clamp_preset(preset)
	p.amount = _amount_for(tier)
	_set_veils(p, tier >= VEIL_MIN_PRESET)
	((p.draw_pass_1 as QuadMesh).material as ShaderMaterial).shader = _flake_shader(tier)
	# A new count empties the particles: dress it again, preroll and all,
	# so the air is not bare for a lifetime.
	if p.emitting and p.has_meta("look"):
		p.set_meta("dressed", "")
		apply(p, p.get_meta("look"))

## Dresses the system for `look` (WeatherLook): none hides it.
static func apply(p: GPUParticles3D, look: Dictionary) -> void:
	if p == null:
		return
	var kind := str(look.get("precip", "none"))
	var on := kind != "none"
	var drift := p.get_node_or_null("DriftVeil") as MeshInstance3D
	var drift_on := drift != null and drift.visible
	p.visible = on or drift_on
	p.emitting = on
	p.set_process(on or drift_on)
	p.set_meta("look", look)
	if on:
		p._process(0.0)
	# Weather refreshes must not restart a fall that is already this one.
	var key := "%s:%.2f" % [kind, float(look.get("intensity", 0.0))] if on else ""
	if str(p.get_meta("dressed", "")) == key:
		return
	p.set_meta("dressed", key)
	if not on:
		return
	var snow := kind == "snow"
	var pp := WeatherLook.particle_params(look)
	var box: Vector3 = SNOW_BOX if snow else RAIN_BOX
	var speed := float(pp["speed"])
	var slant := float(pp["slant"])
	var fall := Vector3(WIND.x * slant, -1.0, WIND.y * slant).normalized()
	var pm := p.process_material as ParticleProcessMaterial
	pm.emission_box_extents = box
	pm.direction = fall
	pm.spread = 10.0 if snow else 2.5
	pm.initial_velocity_min = speed * 0.85
	pm.initial_velocity_max = speed * 1.15
	# Unit scale: the flake shader takes each particle's size from its
	# index and recovers its centre from a unit quad (Precipitation.SHADER).
	pm.scale_min = 1.0
	pm.scale_max = 1.0
	p.amount_ratio = float(pp["amount_ratio"])
	p.lifetime = (SNOW_TRAVEL_M if snow else RAIN_TRAVEL_M) / speed
	# The air is already full when the weather starts. Slow flakes need
	# few simulation steps: this preroll runs inside one frame.
	p.fixed_fps = 15 if snow else 30
	p.preprocess = p.lifetime
	var qm := (p.draw_pass_1 as QuadMesh).material as ShaderMaterial
	qm.set_shader_parameter("snow", snow)
	qm.set_shader_parameter("quad_m", pp["size"])
	qm.set_shader_parameter("opacity", float(pp["alpha"]))
	qm.set_shader_parameter("fall_dir", fall)
	var wind_xz := Vector2(WIND.x, WIND.y).normalized()
	qm.set_shader_parameter("wind_xz", wind_xz)
	qm.set_shader_parameter("reach_m", box.x)
	for mi in _veil_nodes(p):
		var m := mi.material_override as ShaderMaterial
		m.set_shader_parameter("snow", snow)
		m.set_shader_parameter("fall_mps", speed)
		m.set_shader_parameter("opacity", float(pp["veil"]))
		m.set_shader_parameter("slant", slant)
		m.set_shader_parameter("wind_xz", wind_xz)
	p.restart()

## Takes the level of the sky's light. `sky` is sRGB (AtmosphereRig).
static func set_light(p: GPUParticles3D, sky: Color, snowing: bool) -> void:
	if p == null:
		return
	# Snow scatters nearly all the light, rain is mostly clear water;
	# both go dark with the sky.
	var c := (Color(sky.r * 1.3, sky.g * 1.3, sky.b * 1.3)).clamp() if snowing else sky
	var qm := (p.draw_pass_1 as QuadMesh).material as ShaderMaterial
	qm.set_shader_parameter("tint", c)
	# The darker the sky, the more the lamps make of a flake: at night it
	# is near invisible until it crosses a pool of light, where it flares
	# white (snow) or pale (rain).
	var level := clampf((c.r + c.g + c.b) / 3.0, 0.0, 1.0)
	# Above 1: a flake in a lamp's beam throws much of that light forward
	# at the eye (forward scattering), far more than a matte surface would.
	var white := Color(6.0, 6.0, 6.0) if snowing else Color(1.5, 1.5, 1.5)
	qm.set_shader_parameter("lit_col", white.lerp(c * 0.3, smoothstep(0.05, 0.4, level)))
	for mi in _veil_nodes(p):
		(mi.material_override as ShaderMaterial).set_shader_parameter("tint", c)
