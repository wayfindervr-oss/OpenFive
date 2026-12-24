class_name PtfxGpu
extends RefCounted
## The particle simulation on the GPU (a Godot `particles` shader per GPUParticles3D, one per event
## emitter): spawn from the creation / target domains, then every frame the game's keyframed
## behaviours evaluated at the particle's life ratio from a curve texture (PtfxCurve tables, one
## row per prop: CURVE_ROWS), integrated in GTA world space and handed to the sprite shader
## (ptfx_shader.gd) as TRANSFORM (position + velocity direction), COLOR and CUSTOM (w, h, roll, frame).
##
## Why on the GPU: the same behaviours on the CPU in GDScript cost 14 us per particle per frame on
## the desktop (scripts/fx/tests/profile_ptfx.gd: the Arcadius fountain, 124 particles, 1.8 ms), far
## over the Quest frame. Here the CPU only sets each emitter's uniforms once per frame.

const ROWS := 16  ## curve texture rows (texels: PtfxCurve.SAMPLES + 1 per row)
## rows: 0/1 acceleration min/max, 2/3 dampening min/max, 4/5 size whd min/max, 6/7 rgba min/max,
## 8 (angle-rate min x, max x, emissive x, y), 9 (anim rate x, y, wind influence x, y),
## 10 (bounciness x, y, 0, 0), 11/12 velocity noise min/max, 13 tblr scalars (top, bottom, left,
## right), 14 tblr velocity scalars, 15 (superalpha over life / its constant, 0, 0, 0)

static var _shader: Shader

const CODE := """
shader_type particles;
render_mode disable_force, disable_velocity;

uniform sampler2D curves : filter_nearest, repeat_disable;
uniform mat3 fx_basis = mat3(1.0);
uniform vec3 fx_origin = vec3(0.0);
uniform vec4 cre_kind = vec4(-1.0);      // x kind (0 box 1 sphere 2 cylinder, <0 none), y world space
uniform vec3 cre_pos;
uniform mat3 cre_rot = mat3(1.0);
uniform vec3 cre_outer;
uniform vec3 cre_inner;
uniform vec4 tgt_kind = vec4(-1.0);      // x kind, y world space, z point relative
uniform vec3 tgt_pos;
uniform mat3 tgt_rot = mat3(1.0);
uniform vec3 tgt_outer;
uniform vec3 tgt_inner;
uniform float zoom = 1.0;
uniform vec2 life_range = vec2(1.0);
uniform vec2 speed_range = vec2(1.0);
// the emitter's size / acceleration / dampening scalars are per axis (x y z, %; fx round 3: sizeScalar
// (26, 50, 26) on the fountain jet = narrower, taller drops), not min / max pairs
uniform vec2 size_scale = vec2(1.0);     // width, height (m per data unit, zoom included)
uniform vec3 accn_scale = vec3(1.0);
uniform vec3 damp_scale = vec3(1.0);
uniform float pb = 1.0;
uniform vec4 tint = vec4(1.0);
uniform float ground = -1e9;
uniform vec3 wind = vec3(0.0);
uniform vec4 f_motion = vec4(0.0);       // acc, damp, wind, noise present
uniform vec4 f_space = vec4(0.0);        // acc space, damp space, collide, kill chance
uniform vec4 f_rot = vec4(0.0);          // rotation present, accumulate, angle0 min, angle0 max
uniform vec4 f_look = vec4(0.0);         // size present, proportional, colour present, colour proportional
uniform vec4 f_anim = vec4(0.0);         // animate, anim rate present, scaled, loop mode
uniform vec4 f_frames = vec4(0.0, 0.0, 0.0, 1.0);  // first, last-of-range, last frame id, frame count
uniform vec4 f_misc = vec4(0.0, 0.0, 1.0, 0.0);    // flip u, flip v, super alpha, blend frames
uniform vec4 f_misc2 = vec4(0.0);        // emissive present, rest speed, bounce present, tblr present
uniform float f_tblr_vel = 0.0;          // tblr velocity scalars present
uniform float pivot_base = 0.0;          // velocity-aligned quads start at the particle
uniform float stamp = 0.0;               // this emitter's id, written into every processed particle (ptfx_shader.gd)
uniform float age0 = 0.0;                // s: a weapon effect's particles start this old (PtfxInstance.weapon_fx: the frame they are drawn late)

uint hash(uint x) {
	x = ((x >> 16u) ^ x) * 0x45d9f3bu;
	x = ((x >> 16u) ^ x) * 0x45d9f3bu;
	x = (x >> 16u) ^ x;
	return x;
}
float rnd(inout uint s) {
	s = hash(s + 0x9E3779B9u);
	return float(s & 0xFFFFu) / 65535.0;
}
vec4 curve(int row, float t) {
	float f = clamp(t, 0.0, 1.0) * 32.0;
	int i = min(int(f), 31);
	vec4 a = texelFetch(curves, ivec2(i, row), 0);
	vec4 b = texelFetch(curves, ivec2(i + 1, row), 0);
	return mix(a, b, f - float(i));
}
vec3 domain(vec4 kind, vec3 pos, mat3 rot, vec3 outer, vec3 inner, inout uint s) {
	vec3 p = vec3(0.0);
	if (kind.x < 0.5) {
		for (int k = 0; k < 8; k++) {
			p = (vec3(rnd(s), rnd(s), rnd(s)) - 0.5) * outer;
			if (!(abs(p.x) < inner.x * 0.5 && abs(p.y) < inner.y * 0.5 && abs(p.z) < inner.z * 0.5)) { break; }
		}
	} else if (kind.x > 1.5 && kind.x < 2.5) {
		float ri = outer.x > 0.0 ? clamp(inner.x / outer.x, 0.0, 1.0) : 0.0;
		float r = sqrt(mix(ri * ri, 1.0, rnd(s)));
		float a = rnd(s) * 6.2831853;
		p = vec3(cos(a) * r * outer.x * 0.5, (rnd(s) - 0.5) * outer.y, sin(a) * r * outer.z * 0.5);
	} else {
		float ri = outer.x > 0.0 ? clamp(inner.x / outer.x, 0.0, 1.0) : 0.0;
		float z = rnd(s) * 2.0 - 1.0;
		float a = rnd(s) * 6.2831853;
		vec3 d = vec3(sqrt(1.0 - z * z) * cos(a), sqrt(1.0 - z * z) * sin(a), z);
		float r = pow(mix(ri * ri * ri, 1.0, rnd(s)), 1.0 / 3.0);
		p = d * r * outer * 0.5;
	}
	return rot * p + pos;
}
vec3 godot(vec3 g) { return vec3(g.x, g.z, -g.y); }

void start() {
	uint s = hash(NUMBER * 747796405u + RANDOM_SEED);
	vec3 cp = vec3(0.0);
	vec3 cpw = fx_origin;
	if (cre_kind.x >= 0.0) {
		cp = domain(cre_kind, cre_pos, cre_rot, cre_outer, cre_inner, s) * zoom;
		cpw = cre_kind.y > 0.5 ? fx_origin + cp : fx_basis * cp + fx_origin;
	}
	vec3 v = vec3(0.0);
	if (tgt_kind.x >= 0.0) {
		vec3 tp = domain(tgt_kind, tgt_pos, tgt_rot, tgt_outer, tgt_inner, s) * zoom;
		if (tgt_kind.z > 0.5) {
			v = tgt_kind.y > 0.5 ? tp : fx_basis * tp;
		} else {
			v = (tgt_kind.y > 0.5 ? fx_origin + tp : fx_basis * tp + fx_origin) - cpw;
		}
	}
	v *= mix(speed_range.x, speed_range.y, rnd(s));
	float life = max(0.01, mix(life_range.x, life_range.y, rnd(s)));
	float bw = rnd(s);
	float bh = f_look.y > 0.5 ? bw : rnd(s);
	float a0 = mix(f_rot.z, f_rot.w, rnd(s));
	float fr0 = floor(mix(f_frames.x, f_frames.y + 0.999, rnd(s)));
	float flips = (rnd(s) < f_misc.x ? 1.0 : 0.0) + (rnd(s) < f_misc.y ? 2.0 : 0.0);
	USERDATA1 = vec4(clamp(age0 * pb / life, 0.0, 0.95), 1.0 / life, life, 1.0);
	USERDATA2 = vec4(1.0, 1.0, a0, fr0);
	USERDATA3 = vec4(bw, bh, rnd(s), rnd(s));
	USERDATA4 = vec4(rnd(s), rnd(s), rnd(s), flips);
	USERDATA5 = vec4(cpw, float(s & 0xFFFFu));
	USERDATA6 = vec4(v, pb);
	TRANSFORM = mat4(vec4(1.0, 0.0, 0.0, 0.0), vec4(0.0, 1.0, 0.0, 0.0), vec4(0.0, 0.0, 1.0, 0.0), vec4(godot(cpw), 1.0));
	COLOR = vec4(0.0);
	CUSTOM = vec4(0.0);
	ACTIVE = true;
}

void process() {
	// the particle's playback rate scales its whole clock: ageing and motion (fitted on the Arcadius
	// fountain jet, pb 1.96: ageing alone halved the jet's height against the reference)
	float dt = DELTA * USERDATA6.w;
	float a = USERDATA1.x + USERDATA1.y * dt;
	if (a >= 1.0) {
		ACTIVE = false;
	} else {
		USERDATA1.x = a;
		vec3 p = USERDATA5.xyz;
		vec3 v = USERDATA6.xyz;
		if (f_motion.x > 0.5) {
			vec3 acc = mix(curve(0, a), curve(1, a), USERDATA4.x).xyz * accn_scale;
			v += (f_space.x > 0.5 ? fx_basis * acc : acc) * dt;
		}
		if (f_motion.y > 0.5) {
			vec3 d = mix(curve(2, a), curve(3, a), USERDATA4.y).xyz * damp_scale * dt;
			if (f_space.y > 0.5) {
				vec3 lv = transpose(fx_basis) * v;
				v = fx_basis * (lv * exp(-d));
			} else {
				v *= exp(-d);
			}
		}
		if (f_motion.z > 0.5) {
			vec4 w = curve(9, a);
			v += (wind - v) * clamp(mix(w.z, w.w, USERDATA4.z) * dt, 0.0, 1.0);
		}
		if (f_motion.w > 0.5) {
			uint s = hash(uint(USERDATA5.w) + uint(a * 4096.0));
			vec3 k = mix(curve(11, a), curve(12, a), 0.5).xyz;
			v += (vec3(rnd(s), rnd(s), rnd(s)) * 2.0 - 1.0) * k * dt;
		}
		p += v * dt;
		if (f_space.z > 0.5 && p.z < ground && v.z < 0.0) {
			uint s = hash(uint(USERDATA5.w) * 31u + 7u);
			if (f_space.w > 0.0 && rnd(s) * 100.0 < f_space.w) {
				ACTIVE = false;
			}
			p.z = ground;
			vec4 bo = curve(10, a);
			v.z = -v.z * (f_misc2.z > 0.5 ? mix(bo.x, bo.y, 0.5) : 0.0);
			if (length(v) < f_misc2.y) { v = vec3(0.0); }
		}
		USERDATA5.xyz = p;
		USERDATA6.xyz = v;
		// size
		float w = 1.0;
		float h = 1.0;
		if (f_look.x > 0.5) {
			vec4 k0 = curve(4, a);
			vec4 k1 = curve(5, a);
			w = mix(k0.x, k1.x, USERDATA3.x);
			h = mix(k0.y, k1.y, USERDATA3.y);
		}
		w *= size_scale.x;
		h *= size_scale.y;
		float flips = USERDATA4.w;
		if (mod(flips, 2.0) > 0.5) { w = -w; }
		if (flips > 1.5) { h = -h; }
		// colour
		vec4 c = vec4(1.0);
		if (f_look.z > 0.5) {
			vec4 c0 = curve(6, a);
			vec4 c1 = curve(7, a);
			float bc = USERDATA3.z;
			c = f_look.w > 0.5 ? mix(c0, c1, bc) : vec4(mix(c0.x, c1.x, bc), mix(c0.y, c1.y, fract(bc * 7.31)),
				mix(c0.z, c1.z, fract(bc * 13.7)), mix(c0.w, c1.w, fract(bc * 19.3)));
		}
		vec4 m8 = curve(8, a);
		// emissive intensity: handed to the draw pass (TRANSFORM column 2.z), which adds it to the lighting in
		// the map's emissive units (combat round 2: multiplied into the colour and then lit by the sun it drew
		// the muzzle cores and the grenade fireball white by day)
		float emis = f_misc2.x > 0.5 ? max(mix(m8.z, m8.w, 0.5), 0.0) : 0.0;
		c *= tint;
		// superalpha (the rule's keyframed shader var) over the particle's life, relative to the constant
		c.a = clamp(c.a * f_misc.z * curve(15, a).x, 0.0, 1.0);
		// roll (degrees)
		float ang = USERDATA2.z;
		if (f_rot.x > 0.5) {
			float rate = mix(m8.x, m8.y, USERDATA3.w);
			if (f_rot.y > 0.5) {
				USERDATA2.z += rate * dt;
				ang = USERDATA2.z;
			} else {
				ang += rate;
			}
		}
		// texture frame
		float fr = USERDATA2.w;
		if (f_anim.x > 0.5) {
			if (f_anim.y > 0.5) {
				vec4 r = curve(9, a);
				fr += mix(r.x, r.y, USERDATA4.z) * a * USERDATA1.z;
			} else if (f_anim.z > 0.5) {
				fr = mix(fr, f_frames.z, a);
			}
			if (f_anim.w > 0.5 && f_anim.w < 1.5) {
				float span = max(1.0, f_frames.z - f_frames.x + 1.0);
				fr = f_frames.x + mod(fr - f_frames.x, span);
			} else {
				fr = min(fr, f_frames.z);
			}
		}
		fr = clamp(fr, 0.0, f_frames.w - 1.0);
		if (f_misc.w < 0.5 || fr >= f_frames.w - 1.0) {
			fr = floor(fr);
		} else {
			fr = min(fr, floor(fr) + 0.999);
		}
		// quad extents (m) from the centre: top, bottom, left, right = half size x the Size behaviour's
		// tblr scalars + speed x its tblr velocity scalars (INFERRED: the velocity term in metres per m/s)
		vec4 ext = vec4(abs(h), abs(h), abs(w), abs(w)) * 0.5;
		if (f_misc2.w > 0.5) { ext *= curve(13, a); }
		if (f_tblr_vel > 0.5) { ext += length(v) * curve(14, a); }
		if (pivot_base > 0.5 && f_rot.x < 0.5) { ext.x += ext.y; ext.y = 0.0; }   // (a rolled quad keeps its own extents)
		vec3 dir = godot(v);
		// the draw pass reads: column 0 = (top, bottom, left), column 2.x = right, column 1 = velocity
		// column 2.y = the emitter's stamp: the draw pass shows only particles this shader has processed
		TRANSFORM = mat4(vec4(ext.x, ext.y, ext.z, 0.0), vec4(dir, 0.0), vec4(ext.w, stamp, emis, 0.0), vec4(godot(p), 1.0));
		COLOR = c;
		CUSTOM = vec4(w, h, radians(ang), fr);
	}
}
"""

static func shader() -> Shader:
	if _shader == null:
		_shader = Shader.new()
		_shader.code = CODE
	return _shader

## The curve texture of a particle rule (cached on the def).
const ROW_PROPS := ["ptxu_Acceleration:m_xyzMinKFP", "ptxu_Acceleration:m_xyzMaxKFP", "ptxu_Dampening:m_xyzMinKFP",
	"ptxu_Dampening:m_xyzMaxKFP", "ptxu_Size:m_whdMinKFP", "ptxu_Size:m_whdMaxKFP", "ptxu_Colour:m_rgbaMinKFP",
	"ptxu_Colour:m_rgbaMaxKFP"]

## The curve texture of a particle rule (cached on the def), or, with `blend` (Callable(curve, prop name,
## t) -> Vector4: the evolved value), a fresh one for an instance whose evolutions move its behaviours.
static func curves(p: PtfxLibrary.ParticleDef, blend := Callable()) -> ImageTexture:
	if not blend.is_valid() and p.has_meta("curves"):
		return p.get_meta("curves")
	var n := PtfxCurve.SAMPLES + 1
	var data := PackedFloat32Array()
	data.resize(n * ROWS * 4)
	var rows := [p.acc_min, p.acc_max, p.d_min, p.d_max, p.w_min, p.w_max, p.c_min,
		p.c_max if p.c_max_on else p.c_min]
	var names := ROW_PROPS.duplicate()
	if not p.c_max_on:
		names[7] = "ptxu_Colour:m_rgbaMinKFP"
	var at := func(c: PtfxCurve, nm: String, t: float) -> Vector4:
		if c == null:
			return Vector4.ZERO
		return blend.call(c, nm, t) if blend.is_valid() else c.at(t)
	for r in ROWS:
		for i in n:
			var t := float(i) / PtfxCurve.SAMPLES
			var v := Vector4.ZERO
			if r < rows.size():
				v = at.call(rows[r], names[r], t)
			elif r == 8:
				v = Vector4(at.call(p.r_min, "ptxu_Rotation:m_angleMinKFP", t).x, at.call(p.r_max, "ptxu_Rotation:m_angleMaxKFP", t).x,
					at.call(p.emissive, "ptxu_Colour:m_emissiveIntensityKFP", t).x, at.call(p.emissive, "ptxu_Colour:m_emissiveIntensityKFP", t).y)
			elif r == 9:
				var an: Vector4 = at.call(p.an_rate, "ptxu_AnimateTexture:m_animRateKFP", t)
				var wi: Vector4 = at.call(p.wind_inf, "ptxu_Wind:m_influenceKFP", t)
				v = Vector4(an.x, an.y, wi.x, wi.y)
			elif r == 10:
				var bo: Vector4 = at.call(p.bounce, "ptxu_Collision:m_bouncinessKFP", t)
				v = Vector4(bo.x, bo.y, 0, 0)
			elif r == 11:
				v = at.call(p.n_min, "ptxu_Noise:m_velNoiseMinKFP", t)
			elif r == 12:
				v = at.call(p.n_max, "ptxu_Noise:m_velNoiseMaxKFP", t)
			elif r == 13:
				v = at.call(p.tblr, "ptxu_Size:m_tblrScalarKFP", t) if p.tblr != null else Vector4.ONE
			elif r == 14:
				v = at.call(p.tblr_vel, "ptxu_Size:m_tblrVelScalarKFP", t)
			elif r == 15:
				# superalpha keyed over life (combat round 2: the constant first key held the rifle's muzzle glow
				# at 0.59 for its whole life, a large white bloom; its keys fall to 0.013 by 10 % of its life)
				var sc: PtfxCurve = p.var_curves.get("superalpha")
				var sa := 1.0
				if OS.get_environment("QC_FX_SUPERALPHA") != "pow" and sc != null and sc.keys > 1 and p.super_alpha > 1e-6:
					sa = sc.at(t).x / p.super_alpha
				v = Vector4(sa, 0, 0, 0)
			var j := (r * n + i) * 4
			data[j] = v.x
			data[j + 1] = v.y
			data[j + 2] = v.z
			data[j + 3] = v.w
	var img := Image.create_from_data(n, ROWS, false, Image.FORMAT_RGBAF, data.to_byte_array())
	var tex := ImageTexture.create_from_image(img)
	if not blend.is_valid():
		p.set_meta("curves", tex)
	return tex

static func _x(c: PtfxCurve, t: float) -> float:
	return c.at(t).x if c != null else 0.0

static func _y(c: PtfxCurve, t: float) -> float:
	return c.at(t).y if c != null else 0.0

## The constant (per particle rule) flags of the process material.
static func setup_material(m: ShaderMaterial, p: PtfxLibrary.ParticleDef) -> void:
	m.shader = shader()
	m.set_shader_parameter("curves", curves(p))
	m.set_shader_parameter("f_motion", Vector4(_on(p.acc_min), _on(p.d_min), _on(p.wind_inf), _on(p.n_min)))
	m.set_shader_parameter("f_space", Vector4(1.0 if p.acc_space == 1 else 0.0, 1.0 if p.d_space == 1 else 0.0,
		1.0 if p.collide else 0.0, float(p.kill)))
	var a0 := Vector2.ZERO
	if p.a0_min != null:
		a0 = Vector2(p.a0_min.x_at(0.0), p.a0_max.x_at(0.0))
	m.set_shader_parameter("f_rot", Vector4(_on(p.r_min), 1.0 if p.accumulate else 0.0, a0.x, a0.y))
	m.set_shader_parameter("f_look", Vector4(_on(p.w_min), 1.0 if p.proportional else 0.0, _on(p.c_min), 1.0 if p.c_prop else 0.0))
	m.set_shader_parameter("f_anim", Vector4(1.0 if p.animate else 0.0, _on(p.an_rate), 1.0 if p.scaled else 0.0, float(p.loop_mode)))
	m.set_shader_parameter("f_frames", Vector4(p.frames.x, p.frames.y, p.last_frame, p.grid.x * p.grid.y))
	# superalpha: a multiplier of the particle's alpha ("mult"), or the exponent of the texture's alpha in
	# the draw pass ("pow", ptfx_shader.gd); QC_FX_SUPERALPHA picks (diagnostics while it is settled)
	var sa_mult := OS.get_environment("QC_FX_SUPERALPHA") != "pow"  # default: multiplier (round-3 critic: dust too dense as a power)
	m.set_shader_parameter("f_misc", Vector4(p.flip_u, p.flip_v, p.super_alpha if sa_mult else 1.0, 1.0 if p.blend_frames else 0.0))
	m.set_shader_parameter("f_misc2", Vector4(_on(p.emissive), p.rest, _on(p.bounce), _on(p.tblr)))
	m.set_shader_parameter("f_tblr_vel", _on(p.tblr_vel))
	# velocity-aligned quads start at the particle and extend along its velocity (fx round 3: fitted on
	# the Arcadius jet, whose tall ent_amb_frod_dir streaks then stand on the nozzle as the game's
	# column does; centred they sank half under the water). QC_FX_PIVOT=centre restores the centre.
	m.set_shader_parameter("pivot_base", 1.0 if p.align == 1 and OS.get_environment("QC_FX_PIVOT") != "centre" else 0.0)

static func _on(c: PtfxCurve) -> float:
	return 1.0 if c != null else 0.0
