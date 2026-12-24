class_name PtfxShader
extends RefCounted
## The sprite shader of the particle runtime (the game's ptfx_sprite techniques, Quest budget):
## a camera-facing or velocity-aligned quad per particle, sized and rolled from CUSTOM (w, h, roll,
## frame + blend), the texture sheet's frame (grid from ptxclipregions.dat) with optional blending
## into the next frame, colour x texture, normal or additive blending (the rule's blend set).
##
## Lighting of lit rules (fx round 3):
## * ambient: the sky's natural ambient x the rule's ambientmult (CPU, per instance);
## * sun / moon, per pixel: a rounded normal across the sprite (view-space xy = the quad position x
##   the rule's normalarc, z towards the camera), Lambert with the rule's wraplightingterm, x its
##   directionalmult, so a sprite is brighter on the sun side and darker on the far side;
## * local lights, per particle: the nearest map lights that reach the effect (at most MAX_LIGHTS,
##   PtfxManager.local_lights: the game's LOD lights on at the hour, as quest_lights lights the map),
##   Godot's omni / spot attenuation at the particle's centre, wrapped facing term (spray is lit from
##   behind too), evaluated in the vertex shader.
## Unlit rules: colour x the map's emissive scale x pre-exposure.
##
## RGBA techniques: colour = particle rgb x texture rgb, alpha = particle a x texture a.
## RGB techniques (diffuse mode 4): the texture's grey level is the alpha, the colour is the
## particle's (INFERRED from the textures, whose rgb equals their alpha, e.g. ptfx_gloop).
## Cuts (FORMATS.md): no soft-particle depth fade, no shadows on particles, no refraction, no
## near-camera shrink.

const MAX_LIGHTS := 4
## ptfx_sprite.fxc's own defaults for the variables a rule leaves out (its variable table: FORMATS.md
## "FX round 5"); a rule's value replaces them
const DEFAULTS := {"superalpha": 2.0, "directionalmult": 1.0, "ambientmult": 1.0, "shadowamount": 1.0,
	"extralightmult": 1.0, "camerabias": 0.0, "camerashrink": 2.0, "normalarc": 1.0, "dirnormalbias": 0.0}

static var _quad: QuadMesh
static var _shaders := {}

const CODE := """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, BLEND;

uniform sampler2D tex : source_color, filter_linear_mipmap, repeat_disable;
uniform vec2 grid = vec2(1.0);
uniform float rgb_mode = 0.0;
uniform float align_mode = 0.0;
uniform float has_tex = 1.0;
uniform float super_pow = 1.0;         // texture alpha exponent (the rule's superalpha)
uniform float use_ext = 1.0;           // 0: plain w x h quads (diagnostics: QC_FX_NO_TBLR=1)
uniform float lit = 1.0;
uniform vec3 unlit_col = vec3(1.0);
uniform vec3 amb_col = vec3(0.35);      // sky ambient x ambientmult
uniform vec3 sun_col = vec3(0.0);       // sun / moon x directionalmult (linear)
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);  // world, towards the sun
uniform float normal_arc = 1.0;        // NormalArc (shader default 1): face normal .. out from the sprite's centre
uniform float wrap = 0.0;
uniform float dir_bias = 0.0;           // DirNormalBias: the diffuse term lerp(N.L, 1, t) (shader default 0)
uniform float extra_light = 1.0;        // ExtraLightMult: scales the 4 local lights (shader default 1)
uniform float soft_y = -1e9;             // world height of the plane the effect stands on (soft cut)
uniform float soft_dist = 0.0;           // fade distance above it (0: off)
uniform float sun_k = 1.0;              // the sprite's sun term scale (diagnostics: QC_FX_SUN_K; 1 = the data's directionalmult as is)
uniform int l_n = 0;
uniform vec4 l_pos[4];                  // xyz world, w range
uniform vec4 l_col[4];                  // rgb linear x energy, w: cos outer cone (-2 = omni)
uniform vec4 l_dir[4];                  // xyz spot direction, w: cos inner cone
uniform float stamp = 0.0;              // the emitter's id (ptfx_gpu.gd writes it into column 2.y)
uniform float cam_shrink = 0.0;         // CameraShrink (m): particles closer to the camera fade out (0: off)
uniform float align3d = 0.0;            // 1: velocity-aligned quads span the 3D velocity (PtfxInstance.weapon_fx)
uniform float emis_add = 0.0;           // 1: emissive adds in the map's emissive units instead of scaling the light (PtfxInstance.weapon_fx)

varying vec4 v_uv;
varying float v_blend;
varying vec4 v_axes;                    // view-space xy of the quad's x and y axes
varying vec3 v_local;
varying vec3 v_nview;                   // the particle's base normal (view space)
varying vec3 v_wpos;                    // world position of the vertex
varying float v_emis;                   // the particle's emissive intensity (ptfx_gpu.gd: column 2.z)
varying float v_shrink;                 // the near-camera fade of the particle (1: none)

void vertex() {
	vec4 cu = INSTANCE_CUSTOM;
	vec3 center = MODEL_MATRIX[3].xyz;
	vec4 cv = VIEW_MATRIX * vec4(center, 1.0);
	// extents from the particle (top, bottom, left in column 0, right in column 2.x; ptfx_gpu.gd)
	vec4 ext = vec4(MODEL_MATRIX[0].xyz, MODEL_MATRIX[2].x);
	vec2 q = vec2(VERTEX.x < 0.0 ? -ext.z : ext.w, VERTEX.y > 0.0 ? ext.x : -ext.y);
	if (use_ext < 0.5) { q = VERTEX.xy * abs(cu.xy); }
	vec3 mx;
	vec3 my;
	if (align_mode > 0.5 && dot(MODEL_MATRIX[1].xyz, MODEL_MATRIX[1].xyz) > 1e-6) {
		vec3 d = (VIEW_MATRIX * vec4(normalize(MODEL_MATRIX[1].xyz), 0.0)).xyz;
		vec2 my0 = length(d.xy) > 1e-4 ? normalize(d.xy) : vec2(0.0, 1.0);
		vec2 mx0 = vec2(my0.y, -my0.x);
		// the particle's roll still turns a velocity-aligned quad (combat round 2b: the muzzle flare's Rotation
		// -93..-87 deg lays its long, right-extended side along the shot; without it the flare stood across the
		// barrel, the vertical yellow streak of the 10-14 flash pairs). A roll of -90 deg puts +x along the velocity.
		float rs = sin(cu.z);
		float rc = cos(cu.z);
		vec3 sx = vec3(mx0, 0.0);
		vec3 vy = vec3(my0, 0.0);
		if (align3d > 0.5 && length(d) > 1e-4) {
			// weapon effects (combat round 3): the quad spans the velocity itself (3D) and the side across it and
			// the eye ray, so a flare shot along the barrel, seen from behind the gun, is foreshortened to its bright
			// head at the muzzle (the bar's first-person flash frames: a compact ball round the muzzle). Laid in the
			// view plane, the rifle's flare drew a 0.5-1 m streak up the screen in the first-person frames
			vec3 v3 = normalize(d);
			vec3 s3 = cross(normalize(cv.xyz), v3);
			if (length(s3) > 1e-4) {
				sx = normalize(s3);
				vy = v3;
			}
		}
		mx = rc * sx - rs * vy;
		my = rs * sx + rc * vy;
	} else {
		float s = sin(cu.z);
		float c = cos(cu.z);
		mx = vec3(c, s, 0.0);
		my = vec3(-s, c, 0.0);
	}
	v_axes = vec4(mx.xy, my.xy);
	// near-camera shrink (the rule's camerashrink var, ptfx_sprite's CameraShrink): within that distance of the
	// camera a particle fades out, linearly (INFERRED curve; combat round 2: the rifle's first-person glow, 4.18 m,
	// sits 0.6 m from the eye and drew a large bloom over the view)
	v_shrink = cam_shrink > 0.0 ? clamp(-cv.z / cam_shrink, 0.0, 1.0) : 1.0;
	vec4 pv = cv + vec4(mx * q.x + my * q.y, 0.0);
	POSITION = PROJECTION_MATRIX * pv;
	// Godot draws a view-depth sorted emitter in the frame it first becomes visible, before its first
	// process pass has cleared the freshly allocated (uninitialised) particle buffer: that frame's
	// instances are whatever the memory held (the first shot's one frame of stretched garbage on the
	// Quest). Only particles carrying this emitter's stamp are drawn; anything else collapses off-screen.
	if (!(abs(MODEL_MATRIX[2].y - stamp) < 0.25)) {
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	}
	v_wpos = (INV_VIEW_MATRIX * pv).xyz;
	v_emis = MODEL_MATRIX[2].z;
	// base normal: the face normal, towards the camera
	v_nview = vec3(0.0, 0.0, 1.0);
	vec2 uv = UV;
	if (cu.x < 0.0) { uv.x = 1.0 - uv.x; }
	if (cu.y < 0.0) { uv.y = 1.0 - uv.y; }
	float f = floor(cu.w);
	v_blend = cu.w - f;
	float f2 = min(f + 1.0, grid.x * grid.y - 1.0);
	vec2 c0 = vec2(mod(f, grid.x), floor(f / grid.x));
	vec2 c1 = vec2(mod(f2, grid.x), floor(f2 / grid.x));
	v_uv = vec4((c0 + uv) / grid, (c1 + uv) / grid);
	// local lights at the particle's centre (Godot's omni attenuation, decay 2)
	vec3 acc = vec3(0.0);
	vec3 to_cam = normalize(CAMERA_POSITION_WORLD - center);
	for (int i = 0; i < 4; i++) {
		if (i >= l_n) { break; }
		vec3 L = l_pos[i].xyz - center;
		float d = length(L);
		float r = max(l_pos[i].w, 0.01);
		float nd = d / r;
		nd *= nd;
		nd *= nd;
		float att = max(1.0 - nd, 0.0);
		att = att * att / max(d * d, 0.01);
		vec3 Ln = L / max(d, 1e-4);
		if (l_col[i].w > -1.5) {
			float cd = dot(-Ln, l_dir[i].xyz);
			att *= smoothstep(l_col[i].w, max(l_dir[i].w, l_col[i].w + 1e-3), cd);
		}
		acc += l_col[i].rgb * att * (0.5 + 0.5 * dot(to_cam, Ln));
	}
	v_local = acc * extra_light;
}

void fragment() {
	vec4 t = vec4(1.0);
	if (has_tex > 0.5) {
		t = texture(tex, v_uv.xy);
		if (v_blend > 0.001) {
			t = mix(t, texture(tex, v_uv.zw), v_blend);
		}
	}
	vec3 rgb = COLOR.rgb;
	float a = COLOR.a;
	if (rgb_mode > 0.5) {
		// RGB techniques: the texture's brightest channel is the alpha and its hue tints the particle's colour
		// (combat round 2: the explosion fireball and muzzle core sheets are orange; taking only their grey
		// level drew them white. Grey sheets, rgb = alpha, keep exactly their old look: hue (1, 1, 1))
		float m = max(t.r, max(t.g, t.b));
		a *= pow(m, super_pow);
		rgb *= t.rgb / max(m, 1e-4);
	} else {
		rgb *= t.rgb;
		a *= pow(t.a, super_pow);
	}
	vec3 light = unlit_col;
	if (lit > 0.5) {
		vec2 local = (UV - 0.5) * vec2(2.0, -2.0);
		// NormalArc: from the face normal (0) to pointing straight out of the sprite's centre (1): a
		// hemisphere over the quad, its rim facing sideways
		vec2 o = (v_axes.xy * local.x + v_axes.zw * local.y) * normal_arc;
		vec3 n = normalize(vec3(o, sqrt(max(1.0 - dot(o, o), 0.0))) + v_nview * 1e-3);
		vec3 ls = normalize((VIEW_MATRIX * vec4(sun_dir, 0.0)).xyz);
		float diff = clamp((dot(n, ls) + wrap) / (1.0 + wrap), 0.0, 1.0);
		diff = mix(diff, 1.0, dir_bias);
		light = amb_col + sun_col * diff * sun_k + v_local;
	}
	// emissive intensity scales the lit colour, (1 + e) (the old rule; it is carried here from the process pass).
	// Tried in round 2: the scene's light + e x the map's emissive scale; in the world by day that unit is small
	// and the grenade's fireball (e 13..16) went dim beige, where the game's is bright yellow-orange
	ALBEDO = emis_add > 0.5 ? rgb * (light + v_emis * unlit_col) : rgb * light * (1.0 + v_emis);
	// soft cut (Quest budget stand-in for the depth-based soft particles, which need the scene depth):
	// the scene behind the fragment is taken as the plane the effect stands on; the fade runs over
	// soft_dist of depth between the fragment and where the view ray meets that plane (grazing views
	// fade only right at the waterline), and below the plane the fragment is hidden as a depth test would
	if (soft_dist > 0.0) {
		vec3 cam = CAMERA_POSITION_WORLD;
		float h = v_wpos.y - soft_y;
		float dc = cam.y - v_wpos.y;
		float behind = dc > 1e-3 ? length(v_wpos - cam) * h / dc : 1e6;
		a *= h > 0.0 ? clamp(behind / soft_dist, 0.0, 1.0) : 0.0;
	}
	ALPHA = clamp(a * v_shrink, 0.0, 1.0);
}
"""

static func quad() -> QuadMesh:
	if _quad == null:
		_quad = QuadMesh.new()
		_quad.size = Vector2(1, 1)
	return _quad

static func shader(additive: bool) -> Shader:
	var key := "add" if additive else "mix"
	if not _shaders.has(key):
		var s := Shader.new()
		s.code = CODE.replace("BLEND", "blend_add" if additive else "blend_mix")
		_shaders[key] = s
	return _shaders[key]

static func material(p: PtfxLibrary.ParticleDef) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = shader(p.blend == PtfxLibrary.BLEND_ADD)
	var t := PtfxLibrary.texture(p.texture)
	if t != null:
		m.set_shader_parameter("tex", t)
	m.set_shader_parameter("has_tex", 1.0 if t != null else 0.0)
	m.set_shader_parameter("grid", Vector2(p.grid))
	m.set_shader_parameter("rgb_mode", 1.0 if p.rgb_technique else 0.0)
	m.set_shader_parameter("lit", 1.0 if p.lit else 0.0)
	m.set_shader_parameter("dir_bias", clampf(float(p.vars.get("dirnormalbias", DEFAULTS["dirnormalbias"])), 0.0, 1.0))
	m.set_shader_parameter("extra_light", float(p.vars.get("extralightmult", DEFAULTS["extralightmult"])))
	var sk := OS.get_environment("QC_FX_SUN_K")
	m.set_shader_parameter("sun_k", float(sk) if sk != "" else 1.0)
	m.set_shader_parameter("super_pow", 1.0 if OS.get_environment("QC_FX_SUPERALPHA") != "pow" else maxf(p.super_alpha, 0.05))
	m.set_shader_parameter("use_ext", 0.0 if OS.get_environment("QC_FX_NO_TBLR") == "1" else 1.0)
	m.set_shader_parameter("normal_arc", float(p.vars.get("normalarc", DEFAULTS["normalarc"])))
	m.set_shader_parameter("wrap", float(p.vars.get("wraplightingterm", 0.0)))
	m.set_shader_parameter("cam_shrink", float(p.vars.get("camerashrink", 0.0)) if OS.get_environment("QC_FX_NO_SHRINK") != "1" else 0.0)
	m.render_priority = 1
	return m
