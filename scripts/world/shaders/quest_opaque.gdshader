shader_type spatial;
render_mode ambient_light_disabled, blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_schlick_ggx;

// Quest variant of the GTA map materials (budget path, see converter/FORMATS.md
// "Quest pack"). Self-contained (no preprocessor lines), so it compiles the
// same in exported builds on the headset (the fog block below mirrors
// gta_fog.gdshaderinc; keep the two in step).
//
// Per-vertex data written by converter/build_quest_pack.py:
//   UV         texture coordinates (tiling kept: each layer wraps on its own)
//   COLOR.rgb  tint palette colour, sRGB (*_tnt shaders; white otherwise)
//              terrain: COLOR.rg = the two blend weights
//   COLOR.a    alpha multiplier / 4 (vertex alpha x AlphaScale x 0.5 / AlphaTest)
//   CUSTOM0    (vertex AO, roughness, specular, decal flag), RGBA8; pack v3:
//              a = 255 decal, else artificial AO (vertex colour g) x 254
//   CUSTOM1    texture array layer (x; terrain: four layers xyzw), half floats;
//              pack v3: y < 0 marks emissive surfaces (see gta_env_vertex);
//              pack v8: z = detail normal map index + 1 (0: none), w = its
//              intensity (detailSettings.x)
//   UV2        pack v8: detail UV scale (detailSettings.zw)

uniform sampler2DArray albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
// Pack v9 grouped surfaces (build_quest_pack GROUP_PAGES): one surface
// draws from up to 8 texture pages, CUSTOM1 layer = layer + 128 x slot; slot
// 0 is albedo_tex (every earlier pack: slot 0 only, the same draw as before).
uniform sampler2DArray albedo_tex1 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray albedo_tex2 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray albedo_tex3 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray albedo_tex4 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray albedo_tex5 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray albedo_tex6 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray albedo_tex7 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
// (one varying for the page slot and layer, split in fragment(): the Mobile renderer's 28-varying limit)
varying flat float v_lx;

// Row 17 (pack MERGE_VERSION 12, build_quest_pack NORMAL_SHIFT): the base
// normal maps (BumpSampler) for the ultra / very_high presets. normal_tex<i> is the
// normal page beside slot i's albedo page (same layers), bit i of normal_mask
// set when it exists; x / y (R / G) are the game's tangent-space normal x
// bumpiness, applied in a derivative (cotangent) frame of UV as the detail map
// (no tangents in the pack; DirectX green: +y = -v). Faded out normal_fade.x ->
// .y m. quest_world turns GTA_NORMAL_MAPS off for normal / high (and Shader
// Quality Normal / High), where normal_page_stub.gd stands in for the pages.
const bool GTA_NORMAL_MAPS = true;
uniform int normal_mask = 0;
uniform vec2 normal_fade = vec2(30.0, 60.0);
uniform sampler2DArray normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal_tex1 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal_tex2 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal_tex3 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal_tex4 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal_tex5 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal_tex6 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray normal_tex7 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
vec2 normal_page(float s, vec3 c, vec2 dx, vec2 dy) {
	if (s < 0.5) {
		return textureGrad(normal_tex, c, dx, dy).rg;
	} else if (s < 1.5) {
		return textureGrad(normal_tex1, c, dx, dy).rg;
	} else if (s < 2.5) {
		return textureGrad(normal_tex2, c, dx, dy).rg;
	} else if (s < 3.5) {
		return textureGrad(normal_tex3, c, dx, dy).rg;
	} else if (s < 4.5) {
		return textureGrad(normal_tex4, c, dx, dy).rg;
	} else if (s < 5.5) {
		return textureGrad(normal_tex5, c, dx, dy).rg;
	} else if (s < 6.5) {
		return textureGrad(normal_tex6, c, dx, dy).rg;
	}
	return textureGrad(normal_tex7, c, dx, dy).rg;
}

vec3 gta_nm_perturb(vec3 n, vec3 dp1, vec3 dp2, vec2 duv1, vec2 duv2, vec2 a) {
	vec3 dp2perp = cross(dp2, n);
	vec3 dp1perp = cross(n, dp1);
	vec3 t = dp2perp * duv1.x + dp1perp * duv2.x;
	vec3 b = dp2perp * duv1.y + dp1perp * duv2.y;
	float im = inversesqrt(max(max(dot(t, t), dot(b, b)), 1e-20));
	float z = sqrt(clamp(1.0 - dot(a, a), 0.0, 1.0));
	return normalize(t * (a.x * im) - b * (a.y * im) + n * z);
}

vec4 page_tex(float s, vec3 c, vec2 dx, vec2 dy) {
	if (s < 0.5) {
		return textureGrad(albedo_tex, c, dx, dy);
	} else if (s < 1.5) {
		return textureGrad(albedo_tex1, c, dx, dy);
	} else if (s < 2.5) {
		return textureGrad(albedo_tex2, c, dx, dy);
	} else if (s < 3.5) {
		return textureGrad(albedo_tex3, c, dx, dy);
	} else if (s < 4.5) {
		return textureGrad(albedo_tex4, c, dx, dy);
	} else if (s < 5.5) {
		return textureGrad(albedo_tex5, c, dx, dy);
	} else if (s < 6.5) {
		return textureGrad(albedo_tex6, c, dx, dy);
	}
	return textureGrad(albedo_tex7, c, dx, dy);
}

ivec2 page_size(float s) {
	if (s < 0.5) {
		return textureSize(albedo_tex, 0).xy;
	} else if (s < 1.5) {
		return textureSize(albedo_tex1, 0).xy;
	} else if (s < 2.5) {
		return textureSize(albedo_tex2, 0).xy;
	} else if (s < 3.5) {
		return textureSize(albedo_tex3, 0).xy;
	} else if (s < 4.5) {
		return textureSize(albedo_tex4, 0).xy;
	} else if (s < 5.5) {
		return textureSize(albedo_tex5, 0).xy;
	} else if (s < 6.5) {
		return textureSize(albedo_tex6, 0).xy;
	}
	return textureSize(albedo_tex7, 0).xy;
}

varying flat float v_spec;
varying flat float v_rough;
varying float v_ao;
varying vec3 v_tint;
// (v_amult dropped, white hills round 10-26: written, never read; 14 user varyings with fades on, over the Quest's 13)
varying flat vec2 v_detail;   // pack v8: detail layer + 1, intensity
varying flat vec2 v_dscale;   // pack v8: detail UV scale

global uniform vec3 gta_fog_col;
global uniform vec3 gta_fog_east_col;
global uniform vec3 gta_fog_near_col;
global uniform vec3 gta_haze_col;
global uniform vec3 gta_sun_dir;
global uniform vec4 gta_fog_params;   // extinction (1/m), start (m), scale height (m), base height (m)
global uniform vec4 gta_haze_params;  // extinction (1/m), start (m), alpha, sun power
global uniform vec4 gta_fog_shape;    // x: extra power of the optical depth, y: 1 / distance (m) where it starts
global uniform float gta_fog_alpha;
global uniform vec4 gta_mist;   // step 2 round 12: ground mist (extinction 1/m, 1 / scale height, base height, 0)

float gta_extinction_height(float k, float h0, float h1, float H) {
	// mean of k * exp(-h / H) along the segment between heights h0 and h1,
	// written as exp(-h0/H) * (1 - exp(-x)) / x, x = (h1 - h0) / H (stable for small x)
	h0 = max(h0, 0.0);
	h1 = max(h1, 0.0);
	float x = (h1 - h0) / H;
	float f = abs(x) < 1e-3 ? 1.0 - 0.5 * x : (1.0 - exp(-x)) / x;
	return k * exp(-h0 / H) * f;
}

vec4 gta_fog(vec3 world, vec3 cam) {
	vec3 ray = world - cam;
	float d = length(ray);
	vec3 v = ray / max(d, 1e-4);
	float k = gta_extinction_height(gta_fog_params.x, cam.y - gta_fog_params.w, world.y - gta_fog_params.w, max(gta_fog_params.z, 1.0));
	// step 2 round 8: beyond 1 / gta_fog_shape.y m the optical depth grows as distance^(1 + gta_fog_shape.x)
	float shp = pow(max(d * gta_fog_shape.y, 1.0), gta_fog_shape.x);
	float fog_amt = (1.0 - exp(-max(d - gta_fog_params.y, 0.0) * k * shp)) * gta_fog_alpha;
	// step 2 round 12: ground mist (quest_environment MIST_*): an exponential layer over the ground under the
	// camera (gta_mist: extinction 1/m, 1 / scale height, base height, 0), in the fog's colour
	if (gta_mist.x > 0.0) {
		float mk = gta_extinction_height(gta_mist.x, cam.y - gta_mist.z, world.y - gta_mist.z, 1.0 / max(gta_mist.y, 1e-3));
		fog_amt = 1.0 - (1.0 - fog_amt) * exp(-d * mk);
	}
	// step 2 round 10: gta_fog_shape.z = 1 takes the sun's side of the fog by azimuth only (the
	// horizontal directions of the view and the sun), 0 by the 3D angle
	vec3 fv = normalize(mix(v, vec3(v.x, 0.0, v.z) + vec3(0.0, 1e-4, 0.0), gta_fog_shape.z));
	vec3 fsd = normalize(mix(gta_sun_dir, vec3(gta_sun_dir.x, 0.0, gta_sun_dir.z) + vec3(0.0, 1e-4, 0.0), gta_fog_shape.z));
	float sun_amt = pow(max(dot(fv, fsd), 0.0), gta_haze_params.w);
	vec3 dir_col = mix(gta_fog_east_col, gta_fog_col, sun_amt);
	vec3 fog_c = mix(gta_fog_near_col, dir_col, fog_amt);
	// step 2 round 11: the haze thins with height above the fog base when gta_fog_shape.w = 1 / scale height > 0
	// (quest_environment HAZE_HEIGHT; the hills behind Sandy Shores / Vinewood read milky at 0 = off)
	float hz_h = gta_fog_shape.w > 0.0 ? gta_extinction_height(1.0, cam.y - gta_fog_params.w, world.y - gta_fog_params.w, 1.0 / gta_fog_shape.w) : 1.0;
	float haze_amt = (1.0 - exp(-max(d - gta_haze_params.y, 0.0) * gta_haze_params.x * shp * hz_h)) * gta_haze_params.z;
	// combine (playtest round 16, the game's 18:00 / 12:00 / 19:00 references above Grapeseed): the haze first, the
	// fog over it (it was the haze over the fog: the GLOBAL keys' deep-blue dusk haze turned the far hills night-blue)
	float a = 1.0 - (1.0 - fog_amt) * (1.0 - haze_amt);
	vec3 c = a > 1e-4 ? (gta_haze_col * haze_amt * (1.0 - fog_amt) + fog_c * fog_amt) / a : fog_c;
	return vec4(c, a);
}

// ---- environment (time of day, weather; FORMATS.md "Environment") --------
// Shared by quest_opaque / cutout / blend / terrain: keep the copies in step.
global uniform float gta_night;            // 0..1: visualsettings emissive.night window (20 -> 6 h)
// env round 34: bit i = hour mask i of the time archetypes merged into this unit is on now (streamer update_timed_on);
// their vertices carry CUSTOM1.z = -(16 + i) (build_quest_pack TIMED_Z0)
global uniform int gta_timed_on;
bool gta_timed_off(float z) {
	if (z > -15.5) {
		return false;
	}
	int i = int(-z - 16.0 + 0.5);
	return i < 31 && ((gta_timed_on >> i) & 1) == 0;
}
global uniform float gta_map_emis_k;       // step 2 round 9: the map's emissive surfaces (lit windows, signs) x this (quest_environment MAP_EMISSIVE_K)
global uniform float gta_emissive_scale;   // GTA emissive HDR -> Godot (same scale as the lights)
global uniform vec3 gta_art_amb;           // timecycle light_artificial_ext_* (the city's light at night)
global uniform vec3 gta_art_amb_up;        // interior round 1: the artificial ambient from below (light_artificial_*_up); gta_art_amb = from above
// Pre-baked night lighting (converter gta5/bakedlights.py, FORMATS "Pre-baked night lighting"): CUSTOM3 (RGBA8) =
// the fixed map lights' light at the vertex, rgb = sqrt(sum / 128), a = (15 fB) + 16 (15 fC) its shares of hour class B
// (21 -> 07 h) / C (always on), the rest class A (20 -> 06 h). gta_baked_lights.xyz = each class's on-factor x the light
// scale (quest_lights: ENERGY_SCALE x VOL_K x pre-exposure, the day fade; 0 = off, QC_BAKED_LIGHTS=0). Surfaces
// without CUSTOM3 read 0 / (0, 0, 0, 1): no light.
global uniform vec4 gta_baked_lights;
vec3 gta_baked_vertex(vec4 c3) {
	float a = floor(c3.a * 255.0 + 0.5);
	// interiors round 2: a = 255 (no map-light vertex has fB + fC > 1): a sealed interior's own lights, x .w (always on)
	if (a > 254.5) {
		return c3.rgb * c3.rgb * 128.0 * gta_baked_lights.w;
	}
	float fc = floor(a / 16.0);
	float fb = (a - 16.0 * fc) / 15.0;
	fc /= 15.0;
	return c3.rgb * c3.rgb * 128.0 * dot(vec3(1.0 - fb - fc, fb, fc), gta_baked_lights.xyz);
}
global uniform vec4 gta_wet;               // wetness, puddles, snow cover (XMAS), rain
global uniform vec4 gta_wet_look2;         // step 2 round 9: wet desaturation, drying mottle, mottle base, mottle gain (quest_environment WET_DESAT / WET_MOTTLE*)
global uniform vec4 gta_wet_look;          // film roughness, film specular, puddle roughness, film darkening (quest_environment WET_*)
global uniform vec4 gta_wet_look4;         // step 2 round 13: patchy wet gloss share, patch scale (1/m)
global uniform vec4 gta_wet_look5;         // step 2 round 14: wet sky sheen share, patch scale, speck share, speck scale
global uniform vec4 gta_wet_look6;         // step 2 round 18: wet mottling thresholds (clump low / high, grain low / high)
global uniform vec4 gta_wet_look3;         // step 2 round 11: wall darkening share, wall desaturation share, puddle edge softness, puddle mirror share
global uniform vec4 gta_snow_look;         // step 2 round 11: melt on dark materials, grout darkening, foliage snow; round 12: wet noise
global uniform vec4 gta_puddle_params;     // visualsettings puddles.scale, range, depth, strength
global uniform float gta_pack_v3;
global uniform vec3 gta_sky_horizon;   // wet / puddle sky reflection          // 1: pack v3 (artificial AO + emissive in the vertex data)
global uniform sampler2D gta_tex_puddle_layout : filter_linear_mipmap, repeat_enable;
varying float v_emis;
varying vec4 v_artl;   // xyz: pre-baked night light (gta_baked_vertex), w: artificial AO (the old v_art)
varying vec3 v_wpos;

// ---- step 1 round 26: distance fades (build_quest_pack FADE_*; keep the four copies in step) ----
// CUSTOM2 (RGBA half floats, only on surfaces holding a faded placement; absent: read as 0 / (0, 0, 0, 1)):
// xyz = the entity position - the vertex, w = the fade code: w >= 2 fades out over [w - band, w], w <= -2
// fades in over [|w| - band, |w|] (a LOD family's model, the complementary dither of its children), else
// none. The game's screen-door fade (visualsettings lod.fadedist 20 m) as a 4 x 4 ordered dither.
// GTA_FADES: quest_world turns it off (QC_FADES=0 / --no-fades; the headset presets) by removing the
// GTA_FADES_ON define: the varying and the discard compile out. One packed varying (the Mobile renderer's
// limit is 28 varyings; quest_opaque / blend were at 27: two fade varyings failed on the Quest, APK f149494)
#define GTA_FADES_ON
#ifdef GTA_FADES_ON
const bool GTA_FADES = true;
varying flat float v_fade;      // coverage a (>= 1: drawn whole) for a fade-out, -1 - a for a fade-in
#else
const bool GTA_FADES = false;
#endif
global uniform vec4 gta_fade;   // x: band (m), y: 1 on
#include "res://scripts/world/shaders/gta_knock.gdshaderinc"
#include "res://scripts/world/shaders/gta_uv_anim.gdshaderinc"
vec2 gta_fade_vertex(vec3 vtx, vec4 c2, mat4 model, vec3 cam) {
	// -> (coverage, 1 = fade-in); (2, 0): drawn whole
	vec2 r = vec2(2.0, 0.0);
	if (GTA_FADES && gta_fade.y > 0.5 && abs(c2.w) >= 2.0) {
		float d = distance((model * vec4(vtx + c2.xyz, 1.0)).xyz, cam);
		float band = max(gta_fade.x, 1.0);
		if (c2.w > 0.0) {
			r.x = clamp((c2.w - d) / band, 0.0, 1.0);
		} else {
			r = vec2(clamp((d - (-c2.w - band)) / band, 0.0, 1.0), 1.0);
		}
	}
	return r;
}
bool gta_fade_discard(vec2 frag, bool shadow_pass, float fa, float fin) {
	if (!GTA_FADES || fa >= 0.999) {
		return false;
	}
	if (shadow_pass) {
		return fa < 0.5;   // the sun's pass: cut at mid-band (a dithered shadow map flickers)
	}
	ivec2 q = ivec2(frag) & ivec2(3);
	int xy = q.x ^ q.y;
	int bv = ((xy & 1) << 3) | ((q.y & 1) << 2) | (xy & 2) | ((q.y & 2) >> 1);
	float b = (float(bv) + 0.5) / 16.0;
	return (fin > 0.5 ? 1.0 - b : b) >= fa;
}
varying vec3 v_wnrm;
#include "res://scripts/world/shaders/gta_vehlights.gdshaderinc"
#include "res://scripts/world/shaders/gta_tshadow.gdshaderinc"
#include "res://scripts/world/shaders/gta_shot_lights.gdshaderinc"
varying float v_tsh;   // environment round 10-26: the terrain's shadow on this vertex (gta_tshadow), 0..1
global uniform vec3 gta_sun_vdir;   // towards the directional light (sun / moon), world (quest_environment, per frame)
global uniform vec3 gta_sun_vcol;   // its linear colour x energy (0 when it is hidden)

// pack v3 (build_quest_pack MERGE_VERSION 3): CUSTOM1.y < 0 on emissive
// surfaces = -(1 + q + 1024 * night), q = emissiveMultiplier x 8; CUSTOM0.a =
// artificial ambient occlusion (vertex colour g) x 254, 255 = decal.
// Older packs: no emissive; natural AO x 0.2 stands in for the artificial one
// (fitted on the night references: the mean g / r ratio 0.47 over the Legion
// Square archetypes washed the plazas orange where their g is low).
void gta_env_vertex(vec4 c0, vec4 c1, float ao, vec3 vtx, vec3 nrm, mat4 model,
		out vec3 wpos, out vec3 wnrm, out float emis, out float art) {
	wpos = (model * vec4(vtx, 1.0)).xyz;
	wnrm = normalize((model * vec4(nrm, 0.0)).xyz);
	emis = 0.0;
	if (c1.y < -0.5) {
		float code = -c1.y - 1.0;
		float night = step(1023.5, code);
		emis = (code - night * 1024.0) / 8.0 * mix(1.0, gta_night, night) * gta_map_emis_k;
	}
	art = gta_pack_v3 > 0.5 ? (c0.a > 0.999 ? 1.0 : c0.a * 255.0 / 254.0) : ao * 0.2;
}

// Wet surfaces (GTA's per-shader wetness) are darker and glossier; puddles
// (puddle_layout mask, puddles.* settings) stand on flat ground once it is
// wet enough and mirror the sky through the specular term; XMAS snow covers
// upward faces (GTA's deferred snow pass, here per material).
// the snow pass's share on this shader's surfaces (cut-outs: the foliage term in fragment())
// step 2 round 18: hashed value noise for the wet mottling (no texture: nothing repeats at the scales in view)
float gta_vhash(vec2 c) {
	c = mod(c, 289.0);
	vec3 p3 = fract(vec3(c.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}
float gta_vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(gta_vhash(i), gta_vhash(i + vec2(1.0, 0.0)), u.x), mix(gta_vhash(i + vec2(0.0, 1.0)), gta_vhash(i + vec2(1.0, 1.0)), u.x), u.y);
}
const float GTA_SNOW_SURF_K = 1.0;
void gta_env_surface(vec3 wpos, vec3 wnrm, vec3 vdir, float lref, inout vec3 albedo, inout float rough, inout float spec, inout vec3 refl) {
	float up = clamp(wnrm.y, 0.0, 1.0);
	float l0 = dot(albedo, vec3(0.2126, 0.7152, 0.0722));   // before the wet film (the snow pass reads the dry albedo)
	// step 2 round 11: the ground's share (walls and tilted faces 0). The wetness noise is a
	// planar xz projection: on walls it smeared into vertical streaks and on the tilted
	// Legion cubes into a granite mottle (critic r11); the game's wet walls are even
	float upw = smoothstep(0.5, 0.9, up);
	float wet = gta_wet.x;
	if (wet > 0.0) {
		// speckled wet look: the wetness varies over the surface (the game's
		// wet pass is broken up the same way), darker and glossier where wetter
		// step 2 round 12: the noise x gta_snow_look.w (WET_NOISE, 0 = an even film). The puddle mask at 1.1 m
		// drew a grey-pink camouflage on the wet / snowy plaza (critic env r13); the game's wet tiles are even,
		// their own texture showing through
		float n = mix(0.5, texture(gta_tex_puddle_layout, wpos.xz * 0.9).r, upw * gta_snow_look.w);
		// round 5: evener (critics: "blotchy camouflage" at 0.45 + 0.9 n)
		// step 2 round 9: once the rain has stopped the game's ground dries in patches (the
		// overcast / foggy / smog / xmas rows after the rain: strong light / dark mottle, 5.1-6.4 %
		// relative fine detail against 3.5 % in the rain row): the mottle grows with 1 - rain
		float mott = gta_wet_look2.y * (1.0 - clamp(gta_wet.w, 0.0, 1.0));
		float wk = wet * clamp(mix(0.75 + n * 0.5, gta_wet_look2.z + n * gta_wet_look2.w, mott), 0.0, 1.0);
		// step 2 round 11: walls darken less (gta_wet_look3.x) and keep their colour (gta_wet_look3.y)
		albedo *= 1.0 - gta_wet_look.w * wk * mix(gta_wet_look3.x, 1.0, upw);   // round 4: 0.5 -> 0.6, the rain references are darker
		// the wet film's sky reflection greys the surface
		albedo = mix(albedo, vec3(dot(albedo, vec3(0.2126, 0.7152, 0.0722))), wk * gta_wet_look2.x * mix(gta_wet_look3.y, 1.0, upw));
		// step 2 round 13: the film's gloss in patches on the ground (gta_wet_look4): the game's wet plaza shows a
		// patchy specular sheen over an even darkening (critic env r14); x is the patched share, y the patch scale
		float gl = gta_wet_look4.x > 0.0 ? mix(1.0, smoothstep(0.35, 0.65, texture(gta_tex_puddle_layout, wpos.xz * gta_wet_look4.y).r), gta_wet_look4.x * upw) : 1.0;
		rough = mix(rough, gta_wet_look.x, wk * 0.85 * gl);
		spec = mix(spec, gta_wet_look.y, wk * gl);
		float p = 0.0;
		if (gta_wet.y > 0.0) {
			// step 2 round 11: soft-edged (gta_wet_look3.z widens the edge) and mostly a darkening;
			// the sharp mirror pools read as decals (critic r11)
			float m = texture(gta_tex_puddle_layout, wpos.xz * gta_puddle_params.x).r;
			float lvl = 1.0 - gta_wet.y * gta_puddle_params.z;
			float e = gta_puddle_params.y * gta_wet_look3.z;
			p = smoothstep(lvl - e, lvl + gta_puddle_params.y + e, m) * gta_puddle_params.w * 2.0;
			p = clamp(p, 0.0, 1.0) * smoothstep(0.9, 0.99, up);
			albedo *= 1.0 - 0.5 * p;
			rough = mix(rough, gta_wet_look.z, p * gta_wet_look3.w);   // round 5: sharp puddle mirror (the wet probe)
			spec = mix(spec, 0.2, p * gta_wet_look3.w);
		}
		// the sky in the wet film / puddles (the radiance map holds only the
		// ambient hemisphere): horizon sky colour with water's fresnel
		float c = clamp(-vdir.y, 0.0, 1.0);
		float fr = 0.02 + 0.98 * pow(1.0 - c, 5.0);
		refl += gta_sky_horizon * fr * (p * 0.03 * gta_wet_look3.w + wk * 0.02) * up;   // round 4: puddles read as white blotches at 0.25 / 0.04; round 6e: 0.1 -> 0.03 (critic r6e: flat blue puddle blobs)
		// step 2 round 14: the wet ground's sky sheen (gta_wet_look5: sheen share, patch scale 1/m, speck share, speck
		// scale 1/m). The rain / snowlight references' tiles show pale reflective mottling (the deck in the film, in
		// 0.5-2 m patches) and fine bright specks over the even darkening; ours was a flat matte grey (critic env r15)
		if (gta_wet_look5.x > 0.0) {
			// step 2 round 15: patch scale 0 = an even sheen (WET_SKY_SCALE 0). The 0.35 / m puddle-mask patches tiled into a
			// regular cellular camouflage on the wet / snowing plaza (critic env r16); the references show an even sheen + specks
			float pm = gta_wet_look5.y > 0.0 ? smoothstep(0.15, 0.85, texture(gta_tex_puddle_layout, wpos.xz * gta_wet_look5.y).r) : 0.5;
			// step 2 round 16: coarser, in clusters (0.72 / 0.8 at 6 / m: sub-centimetre specks the mips averaged away; the
			// rain / xmas / snowlight references show pale frosty mottling gathered in 0.3-1 m patches over the wet tiles,
			// critic env r17): the fine layer gated by a coarse one at 0.13 x its scale
			// step 2 round 17: no repeating stamp (critic env r18: identical ring-and-fleck stamps on every tile): the fine layer
			// on axes turned 37 deg, its domain warped by the coarse layer, blended with a second octave at 0.47 x on swapped
			// axes and thresholded softer (the hard band drew the mask's blob outlines as rings)
			// step 2 round 18: hashed value noise instead of the puddle mask (critic env r19 pairs 04 / 13 / 15: the round 17
			// mottling still read as a tiled decal): clumps (2 octaves at 1 / 2.2 x the speck scale) gating a fine grain
			// (2 octaves at 14 / 30 x, on turned axes); gta_wet_look6 = clump low / high, grain low / high thresholds
			float skc = gta_vnoise(wpos.xz * gta_wet_look5.w * 1.0) * 0.65 + gta_vnoise(wpos.zx * gta_wet_look5.w * 2.2 + vec2(17.3, 5.1)) * 0.35;
			vec2 skq = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8)) * wpos.xz * gta_wet_look5.w * 14.0;
			float skf = gta_vnoise(skq) * 0.6 + gta_vnoise(mat2(vec2(0.6, -0.8), vec2(0.8, 0.6)) * skq * 2.17 + vec2(5.7, 9.2)) * 0.4;
			float sk = smoothstep(gta_wet_look6.z, gta_wet_look6.w, skf) * smoothstep(gta_wet_look6.x, gta_wet_look6.y, skc);
			// (towards the even mean where a patch / speck shrinks under a few pixels: no shimmer, no distant camouflage)
			vec2 fw = fwidth(wpos.xz);
			pm = mix(pm, 0.5, clamp(length(fw) * gta_wet_look5.y * 25.0 - 0.25, 0.0, 1.0));
			sk = mix(sk, 0.12, clamp(length(fw) * gta_wet_look5.w * 24.0 - 0.5, 0.0, 1.0));
			refl += gta_sky_horizon * min(fr, 0.5) * wk * upw * (pm * gta_wet_look5.x + sk * gta_wet_look5.z);
		}
	}
	if (gta_wet.z > 0.0) {
		// the snow pass: a thin layer that keeps the surface's own detail
		// (tile grid, seams) as the game's does, on upward faces
		float n = texture(gta_tex_puddle_layout, wpos.xz * 0.37).r;
		float s = gta_wet.z * smoothstep(0.8, 0.95, up + (n - 0.37) * 0.1) * GTA_SNOW_SURF_K;
		// step 2 round 13: tilted faces keep a thin, even share (gta_wet_look4.z; no noise: the round 6e speckle): the
		// snow-pass references' Legion cubes read pale on their upper faces where ours stayed saturated red
		// step 2 round 18: the tilted share is a thin lightening (screen blend, below), not a white cap: the snow-pass
		// references' cubes stay red with pale tops (177,153,146 against the round 17 near-white 175,163,155; lead check)
		float st = gta_wet.z * gta_wet_look4.z * smoothstep(gta_wet_look4.w, 0.75, up) * GTA_SNOW_SURF_K;
		float l = l0;
		// step 2 round 11: the snow thins out on dark materials in patches (the snow-pass
		// references: the dark ring around Legion's fountain shows melted dark patches, the
		// light tiles stay covered): the puddle mask at its own scale picks the patches
		float mp = texture(gta_tex_puddle_layout, wpos.xz * gta_puddle_params.x * 2.0).r;
		float dk = 1.0 - smoothstep(0.03, 0.07, l);
		s *= 1.0 - gta_snow_look.x * dk * smoothstep(0.3, 0.6, mp);
		st *= 1.0 - gta_snow_look.x * dk * smoothstep(0.3, 0.6, mp);
		// round 5: whiter, fuller cover (snow-pass references: the red tiles go white
		// too, only the grid lines stay dark)
		// step 2 round 9: whiter (xmas snow-pass floor 181-188 against the game's 193-199), and the
		// darkening only below l 0.05: the red strips ghosted through at 0.02-0.12 (174 against the
		// beige tiles' 187; the game's are equal). A deeper grout term (x0.45 below 0.06) greyed
		// whole dark tiles instead of the grout lines.
		// step 2 round 13: neutral-warm (was 0.93 / 0.935 / 0.94: the snow-pass floors read cold blue-white, b / r 1.03
		// against the game's 0.97)
		vec3 sn = vec3(0.945, 0.935, 0.915) * mix(0.8, 1.0, smoothstep(0.01, 0.05, l));
		// step 2 round 11: the grout grid shows through (the references' snow-covered tiles keep
		// their dark joints): texels much darker than their surroundings (lref: the albedo's
		// luminance a few mips down, opaque map surfaces only) take gta_snow_look.y
		if (lref > 0.0) {
			float g = 1.0 - smoothstep(0.35, 0.92, l / max(lref, 1e-4));   // step 2 round 15: 0.8 -> 0.92 (critic env r16: grout faint, the game's crisp dark)
			sn *= 1.0 - g * gta_snow_look.y;
		}
		albedo = mix(albedo, sn, s * 0.97);
		float stt = st * (1.0 - s);
		albedo = 1.0 - (1.0 - albedo) * (1.0 - stt * sn);
		rough = mix(rough, 0.7, max(s, stt));
		spec = mix(spec, 0.2, max(s, stt));
	}
}


// Relief from the albedo (round 4): the Quest pack has no normal maps, and
// the game's gravel roads, kerbs and tiles read through their per-texel
// lighting. The albedo's luminance stands in for a height field: its texel
// gradient (two extra taps, near pixels only) tilts the normal by
// Mikkelsen's surface-gradient rule (screen-space derivatives, no tangents).
// gta_bump = (height in m per unit luminance, fade start m, fade end m, 0).
global uniform vec4 gta_bump;
// Detail normal maps (round 5; pack v8 carries them per material, see
// scripts/world/proposals/pack_v8_env.md). GTA's normal_spec_detail samples
// DetailSampler (ENV_NOISE_CONCRETE etc.: 128 x 128 BC5, a two-channel normal)
// at UV x detailSettings.zw and adds its slope x detailSettings.x to the
// normal: the gravel grain of the roads. Until the pack has per-material
// data, gta_detail is a single global (the desktop side path's test: the road
// values on upward faces near the camera; x = 0 turns it off).
global uniform vec4 gta_detail;        // intensity, max distance (m), scale u, scale v
global uniform sampler2D gta_tex_detail : filter_linear_mipmap_anisotropic, repeat_enable;
// pack v8: the shared detail-normal array (gamedata/quest/detail.png, linear RG)
global uniform sampler2DArray gta_tex_detail_array : filter_linear_mipmap_anisotropic, repeat_enable;
// pack v8 detail strength and fade (quest_environment DETAIL_V8_*: fitted)
global uniform vec4 gta_detail_v8;   // slope scale, fade start (m), fade end (m), modulation cap
global uniform vec3 gta_light_dir;   // towards the directional light (sun / moon), world
global uniform vec4 gta_detail_v8b;  // detail darkening scale, brightening scale, 0, 0 (fitted)
// true when quest_world._apply_quality_shading compiles this shader per vertex
// (normal / high): the fragment's NORMAL no longer reaches the lighting, so the
// pack v8 detail falls back to the albedo modulation
const bool GTA_VERTEX_LIT = false;

float gta_lum(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }
// (derivatives taken outside the distance branch: dx, dy of the UV, dpx, dpy
// of the view-space position)
vec3 gta_bump_normal(vec3 n, float d, vec2 dx, vec2 dy, vec3 dpx, vec3 dpy, vec2 duv, float h0, float hu, float hv) {
	float k = gta_bump.x * (1.0 - smoothstep(gta_bump.y, gta_bump.z, d));
	vec2 g = vec2(hu - h0, hv - h0) / duv;   // dh/du, dh/dv
	float hx = dot(g, dx) * k;
	float hy = dot(g, dy) * k;
	vec3 r1 = cross(dpy, n);
	vec3 r2 = cross(n, dpx);
	float det = dot(dpx, r1);
	vec3 grad = sign(det) * (hx * r1 + hy * r2);
	return normalize(abs(det) * n - grad);
}

// ---- perf round 72 on High (2): merged LOD cell groups (converter/lod_groups.py; keep the four copies in step) ----
// A group unit holds the own meshes of several LOD cells, one draw per material; CUSTOM2 (RGBA8 there) w x 255 =
// 8 (member slot + 1). The streamer sets qc_cell_hide to the members not displayed now (their cell open into HD, or
// not shown), qc_cell_noshadow to the members that cast no sun shadow; their vertices collapse. Every other unit
// leaves both 0 (one test); fades / knocked props need |CUSTOM2.w| >= 2, an absent CUSTOM2 reads 0 or 1.
instance uniform int qc_cell_hide : instance_index(1) = 0;
instance uniform int qc_cell_noshadow : instance_index(2) = 0;
// Paleto shop-row hole (10-30, FORMATS "Paleto shop-row hole"; keep the four copies in step): the fade codes (|w|) of
// LOD family models alone in this unit (their children cut from the variant: Streamer.FADE_SOLO, the pack's
// fade_solo.json). Such a model is drawn whole, fades on or off (build_quest_pack family_fade: "one alone draws
// solid"); 0: none; x = -1: every fade-in vertex of the unit (more than eight, none paired). Every other
// fade-in vertex as before.
instance uniform vec4 qc_fade_solo : instance_index(3) = vec4(0.0);
instance uniform vec4 qc_fade_solo2 : instance_index(4) = vec4(0.0);   // (codes five to eight)
bool qc_fade_alone(float w) {
	return w <= -2.0 && (qc_fade_solo.x < 0.0 || any(lessThan(abs(qc_fade_solo + vec4(w)), vec4(0.25)))
			|| any(lessThan(abs(qc_fade_solo2 + vec4(w)), vec4(0.25))));
}
bool qc_cell_hidden(vec4 c2, mat4 proj) {
	if ((qc_cell_hide | qc_cell_noshadow) == 0 || c2.w <= 0.0 || c2.w >= 0.6) {
		return false;
	}
	int code = int(c2.w * 255.0 + 0.5);
	if (code < 8 || (code & 7) != 0) {
		return false;
	}
	int bit = 1 << (code / 8 - 1);
	return (qc_cell_hide & bit) != 0 || ((qc_cell_noshadow & bit) != 0 && proj[3][3] > 0.5);
}

void vertex() {
	UV = gta_uv_anim_apply(UV, CUSTOM1.z);   // headset round 11-02: the map uv animations (gta_uv_anim.gdshaderinc)
	if (qc_cell_hidden(CUSTOM2, PROJECTION_MATRIX)) {
		VERTEX = vec3(0.0);
	}
	if (gta_knocked(VERTEX, CUSTOM2, MODEL_MATRIX)) {   // world physics round: a knocked-over prop
		VERTEX = vec3(0.0);
	}
	bool fade_alone = qc_fade_alone(CUSTOM2.w);
	vec2 fade_r = fade_alone ? vec2(2.0, 0.0) : gta_fade_vertex(VERTEX, CUSTOM2, MODEL_MATRIX, INV_VIEW_MATRIX[3].xyz);   // step 1 round 26
#ifdef GTA_FADES_ON
	v_fade = fade_r.y > 0.5 ? -1.0 - fade_r.x : fade_r.x;
#endif
	// pack v11 (fades compiled out): a family's LOD model in the cross-fade variants is dropped (fade-in code), so its
	// HD children, drawn whole, do not overlap it (Paleto's back wall drew the LOD shell's streaked texture over the brick)
	if (!GTA_FADES && CUSTOM2.w <= -2.0 && !fade_alone) {
		VERTEX = vec3(0.0);
	}
	float lx = floor(CUSTOM1.x + 0.5);
	v_lx = lx;
	v_detail = vec2(floor(CUSTOM1.z + 0.5), CUSTOM1.w);
	v_dscale = UV2;
	v_ao = CUSTOM0.r;
	v_rough = CUSTOM0.g;
	v_spec = CUSTOM0.b;
	vec3 qc = COLOR.rgb;
	v_tint = qc * (qc * (qc * 0.305306011 + 0.682171111) + 0.012522878);  // sRGB -> linear
	vec3 e_wpos;
	vec3 e_wnrm;
	float e_emis;
	float e_art;
	gta_env_vertex(CUSTOM0, CUSTOM1, CUSTOM0.r, VERTEX, NORMAL, MODEL_MATRIX, e_wpos, e_wnrm, e_emis, e_art);
	v_wpos = e_wpos;
	v_wnrm = e_wnrm;
	v_tsh = gta_terrain_shadow(e_wpos, INV_VIEW_MATRIX[3].xyz);
	v_emis = e_emis;
	v_artl = vec4(gta_baked_vertex(CUSTOM3), e_art);
	v_artl.xyz *= gta_shot_dim((MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz);   // lights round 11-07: lamps that are out
	// pack rows 30 / 39 (MERGE_VERSION 12): CUSTOM1.z = -2, night-only geometry
	// (emissivenight_geomnightonly), collapsed outside the emissive night window
	if ((CUSTOM1.z < -1.5 && CUSTOM1.z > -2.5 && gta_night <= 0.0) || gta_timed_off(CUSTOM1.z)) {
		VERTEX = vec3(0.0);
	}
}

// ---- step 2 round 14: the timecycle's natural ambient, computed here ---------
// (render_mode ambient_light_disabled; keep the four copies in step). Round 13
// suspected Godot's radiance map (quest_sky's AT_CUBEMAP_PASS hemisphere) of
// saturating; evaluated here it is not the walls' problem (same walls within 2
// levels), but the hemisphere is now the game's own shape and the scene's cuts
// can differ per face. As CodeWalker's public shaders (Common.hlsli
// AmbientLight): the down (sky) and up (ground) colours blended on the normal's
// height, x the vertex colour's natural AO. gta_amb_nat_down / up: the colours
// with every scene cut applied (quest_environment); gta_amb_shape: x the blend's
// slope on n.y (0.5: the game's n * 0.5 + 0.5; 1 / 3 matched the cosine-
// filtered radiance map Godot read), y the specular share (Godot's env BRDF
// approximation with its clamp(50 f0) occlusion, on the hemisphere in the
// reflected direction), z an offset on the blend, w a power on the blend (> 1:
// the sky term concentrates on upward faces; quest_environment AMB_DECK_POW).
global uniform vec3 gta_amb_nat_down;
global uniform vec3 gta_amb_nat_up;
global uniform vec3 gta_amb_wall_tint;   // step 2 round 18: the ambient tint on vertical faces
global uniform vec4 gta_amb_shape;
vec3 gta_amb_hemi(vec3 n) {
	// step 2 round 18: vertical faces x gta_amb_wall_tint (quest_environment AMB_TINT_KEYS)
	return mix(gta_amb_nat_up, gta_amb_nat_down, pow(clamp(0.5 + n.y * gta_amb_shape.x + gta_amb_shape.z, 0.0, 1.0), gta_amb_shape.w)) * mix(vec3(1.0), gta_amb_wall_tint, 1.0 - abs(n.y));
}
vec3 gta_ambient(vec3 wn, vec3 vdir, vec3 alb, float rough, float spec, float ao) {
	float nv = clamp(-dot(wn, vdir), 0.0, 1.0);
	vec4 rr = rough * vec4(-1.0, -0.0275, -0.572, 0.022) + vec4(1.0, 0.0425, 1.04, -0.04);
	float a004 = min(rr.x * rr.x, exp2(-9.28 * nv)) * rr.x + rr.y;
	vec2 ab = vec2(-1.04, 1.04) * a004 + rr.zw;
	float f0 = 0.16 * spec * spec;
	vec3 a = alb * gta_amb_hemi(wn) + gta_amb_hemi(reflect(vdir, wn)) * ((f0 * ab.x + ab.y * clamp(50.0 * f0, 0.0, 1.0)) * gta_amb_shape.y);
	return a * ao;
}

void fragment() {
	float v_slot = floor((v_lx + 0.5) / 128.0);
	float v_layer = v_lx - v_slot * 128.0;
#ifdef GTA_FADES_ON
	if (gta_fade_discard(FRAGCOORD.xy, PROJECTION_MATRIX[3][3] > 0.5, v_fade < -0.5 ? -1.0 - v_fade : v_fade, v_fade < -0.5 ? 1.0 : 0.0)) {   // step 1 round 26
		discard;
	}
#endif
	// gta_bump.w scales the UV derivatives of the albedo fetch (a mip bias: <1 sharper)
	ALBEDO = page_tex(v_slot, vec3(UV, v_layer), dFdx(UV) * gta_bump.w, dFdy(UV) * gta_bump.w).rgb * v_tint;
	// row 17: the base normal map (normal page of this slot), before the detail map
	if (GTA_NORMAL_MAPS && !GTA_VERTEX_LIT && ((normal_mask >> int(v_slot + 0.5)) & 1) == 1) {
		float n_d = length(VERTEX);
		if (n_d < normal_fade.y) {
			vec2 n_a = (normal_page(v_slot, vec3(UV, v_layer), dFdx(UV), dFdy(UV)) * 2.0 - 1.0) * (1.0 - smoothstep(normal_fade.x, normal_fade.y, n_d));
			NORMAL = gta_nm_perturb(NORMAL, dFdx(VERTEX), dFdy(VERTEX), dFdx(UV), dFdy(UV), n_a);
		}
	}
	vec2 b_dx = dFdx(UV);
	vec2 b_dy = dFdy(UV);
	vec3 b_px = dFdx(VERTEX);
	vec3 b_py = dFdy(VERTEX);
	float b_d = length(VERTEX);
	if (v_detail.x > 0.5 && b_d < gta_detail_v8.z) {
		// pack v8: the material's own detail map (pack_v8_env.md item 1):
		// slope = -a x metres-per-detail-UV x intensity x gta_detail_v8.x, faded out y -> z m
		vec2 ddx = b_dx * v_dscale;
		vec2 ddy = b_dy * v_dscale;
		vec2 a = textureGrad(gta_tex_detail_array, vec3(UV * v_dscale, v_detail.x - 1.0), ddx, ddy).rg * 2.0 - 1.0;
		float lu = length(b_px) / max(length(ddx), 1e-6);
		float dfade = 1.0 - smoothstep(gta_detail_v8.y, gta_detail_v8.z, b_d);
		// step 1 round 9: per-pixel lighting takes the data's own intensity
		// (detailSettings.x); gta_detail_v8.x (K, fitted for the albedo
		// modulation below) only scales the vertex-lit presets' modulation
		vec2 dh = -a * lu * v_detail.y * (GTA_VERTEX_LIT ? gta_detail_v8.x : 1.0) * dfade;
		float hx = dot(dh, ddx);
		float hy = dot(dh, ddy);
		vec3 r1 = cross(b_py, NORMAL);
		vec3 r2 = cross(NORMAL, b_px);
		float det = dot(b_px, r1);
		// round 6b: the grain as a modulation of the albedo by the directional
		// light's term of the un-normalised surface-gradient normal (N - grad h)
		// against the flat one. It is linear in the gradient, so it averages to 1:
		// a tilted, normalised NORMAL lowered the mean N.L (road 128 -> 100 at
		// K 3.5, where the game's is not darker), and a brightness compensation
		// either flattened the grain or over-brightened other materials (Grove)
		vec3 nu = NORMAL - sign(det) * (hx * r1 + hy * r2) / max(abs(det), 1e-12);
		if (!GTA_VERTEX_LIT) {
			// step 1 round 9: the detail normal goes into the lighting as in the
			// game (normal_spec_detail tilts the shading normal): it shows only
			// where the sun lights the surface, in proportion to the sun's share,
			// not in shadow or ambient light. The albedo modulation below had
			// no shadow term and divided by N.L, so walls at grazing sun and
			// shaded faces carried a coarse speckle (critic r8: Legion's yellow
			// wall, fine-grain energy 22 against the game's 4.4)
			NORMAL = nu;
		} else {
			vec3 ls = normalize((VIEW_MATRIX * vec4(gta_light_dir, 0.0)).xyz);
			float ndl = dot(NORMAL, ls);
			float mod_k = ndl > 0.05 ? clamp(dot(nu, ls) / ndl, 0.0, gta_detail_v8.w) : 1.0;
			// round 6e: the game's road grain is bright pebbles on mid grey, ours
			// was dark pits (road luminance p5 / p95: game 51 / 194, ours 31 / 169 at
			// equal band energy): darkening and brightening scaled apart
			mod_k = mod_k < 1.0 ? 1.0 - (1.0 - mod_k) * gta_detail_v8b.x : 1.0 + (mod_k - 1.0) * gta_detail_v8b.y;
			// luminance only: a scalar on the albedo also scaled its colour
			// variation into a multicoloured speckle (vehicle critics r18)
			ALBEDO = max(ALBEDO + vec3((mod_k - 1.0) * dot(ALBEDO, vec3(0.2126, 0.7152, 0.0722))), vec3(0.0));
		}
	} else if (gta_detail.x > 0.0 && b_d < gta_detail.y) {
		vec2 dsc = gta_detail.zw;
		vec2 ddx = b_dx * dsc;
		vec2 ddy = b_dy * dsc;
		vec2 a = textureGrad(gta_tex_detail, UV * dsc, ddx, ddy).rg * 2.0 - 1.0;
		float lu = length(b_px) / max(length(ddx), 1e-6);   // metres per detail-UV unit
		vec2 dh = -a * lu * gta_detail.x * 2.0 * (1.0 - smoothstep(gta_detail.y * 0.6, gta_detail.y, b_d));
		float hx = dot(dh, ddx);
		float hy = dot(dh, ddy);
		vec3 r1 = cross(b_py, NORMAL);
		vec3 r2 = cross(NORMAL, b_px);
		float det = dot(b_px, r1);
		vec3 wn = (INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz;
		if (wn.y > 0.7) {
			NORMAL = normalize(abs(det) * NORMAL - sign(det) * (hx * r1 + hy * r2));
		}
	}
	if (gta_bump.x > 0.0 && b_d < gta_bump.z) {
		vec2 duv = max(max(abs(b_dx), abs(b_dy)), 1.0 / vec2(page_size(v_slot)));
		float h0 = gta_lum(page_tex(v_slot, vec3(UV, v_layer), b_dx, b_dy).rgb);
		float hu = gta_lum(page_tex(v_slot, vec3(UV + vec2(duv.x, 0.0), v_layer), b_dx, b_dy).rgb);
		float hv = gta_lum(page_tex(v_slot, vec3(UV + vec2(0.0, duv.y), v_layer), b_dx, b_dy).rgb);
		NORMAL = gta_bump_normal(NORMAL, b_d, b_dx, b_dy, b_px, b_py, duv, h0, hu, hv);
	}
	vec3 base = ALBEDO;
	vec3 alb = base;
	float rgh = v_rough;
	float spc = v_spec;
	vec3 refl = vec3(0.0);
	vec3 vdir = normalize(v_wpos - INV_VIEW_MATRIX[3].xyz);
	// step 2 round 11: the albedo's local mean (a few mips down) for the snow pass's grout
	float lref = gta_wet.z > 0.0 ? gta_lum(page_tex(v_slot, vec3(UV, v_layer), b_dx * 8.0, b_dy * 8.0).rgb * v_tint) : -1.0;
	gta_env_surface(v_wpos, normalize(v_wnrm), vdir, lref, alb, rgh, spc, refl);
	ALBEDO = alb;
	ROUGHNESS = rgh;
	SPECULAR = spc;
	METALLIC = 0.0;
	AO = v_ao;
	AO_LIGHT_AFFECT = 0.0;
	EMISSION = refl + alb * (mix(gta_art_amb_up, gta_art_amb, clamp(0.5 + 0.5 * normalize(v_wnrm).y, 0.0, 1.0)) * v_artl.w + v_artl.xyz) + base * v_emis * gta_emissive_scale;
	EMISSION += alb * gta_vehicle_lights(v_wpos, normalize(v_wnrm));   // night lights round 2: the vehicles' lamps (gta_vehlights)
	// step 2 round 14: the natural ambient (Godot's is off: ambient_light_disabled)
	EMISSION += gta_ambient(normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz), vdir, alb, rgh, spc, v_ao);
	// environment round 10-26: the sun's diffuse taken back where the terrain shadows it (gta_tshadow)
	EMISSION -= alb * gta_sun_vcol * max(dot(normalize(v_wnrm), gta_sun_vdir), 0.0) * v_tsh;
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}
