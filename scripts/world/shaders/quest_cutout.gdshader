shader_type spatial;
render_mode ambient_light_disabled, blend_mix, depth_draw_opaque, cull_disabled, diffuse_lambert, specular_schlick_ggx;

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
//              pack v3: y < 0 marks emissive surfaces (see gta_env_vertex)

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
varying float v_amult;

global uniform vec3 gta_fog_col;
global uniform vec3 gta_fog_east_col;
global uniform vec3 gta_fog_near_col;
global uniform vec3 gta_haze_col;
global uniform vec3 gta_sun_dir;
global uniform vec4 gta_fog_params;   // extinction (1/m), start (m), scale height (m), base height (m)
global uniform vec4 gta_haze_params;  // extinction (1/m), start (m), alpha, sun power
global uniform vec4 gta_fog_shape;    // x: extra power of the optical depth, y: 1 / distance (m) where it starts
global uniform float gta_fog_alpha;
// cut-outs: (wrap, sun shadow kept, tree-leaf cast fraction, 0) (see light() below)
global uniform vec4 gta_foliage;
global uniform vec4 gta_cloth;   // step 2 round 18: x = lamp light through non-tree cut-outs (cloth canopies) from their back face
// cut-out coverage kept across mip levels (quest_world.gd CUTOUT_COVERAGE;
// 0 = off): the alpha x (1 + mip level x this). Mipmapping averages thin
// alpha (chain-link mesh, wire grilles) under the 0.5 cut, so fences lost
// their mesh a few metres out (Grove Street); the game resolves these with
// alpha-to-coverage. Not on tree foliage (its crowns were fitted without).
global uniform float gta_cutout_cover;
// step 1 round 14: tree crown occlusion from the vertex colour's green (see fragment()):
// albedo x mix(1, min(g / TREE_OCC_FULL, 1), TREE_OCC_K)
const float TREE_OCC_FULL = 0.5;
const float TREE_OCC_K = 0.8;
const float CLOTH_SUN_TRANS = 0.4;   // r30: 0.8 lit Vinewood's shaded awnings bright orange (critics r29)
// perf round 3: the sun's foliage terms with vertex lighting (quest_world _apply_quality_shading: the cut-outs lit
// per vertex, `--vlit-cutout` / the Very Low and Low presets, no sun shadows there). With vertex_lighting Godot runs
// plain Lambert per vertex and not light() below (those crowns came out darker). So: the sun's n.l per vertex
// (v_sundl), and here the difference between light()'s sun term and the Lambert Godot added, for the face the
// camera sees (FRONT_FACING: light() saw the flipped normal on back faces, Godot's vertex Lambert the front one).
// Without shadows light()'s attenuation is 1, so the sun lights the cards as per pixel, its n.l interpolated.
const bool GTA_CUT_VSUN = false;
global uniform vec3 gta_sun_vdir;   // towards the directional light (sun / moon), world (quest_environment, per frame)
global uniform vec3 gta_sun_vcol;   // its linear colour x energy (0 when it is hidden)
varying float v_sundl;

float cut_sun_k(float ndl, bool tree) {
	if (tree) {
		return clamp((ndl + gta_foliage.x) / (1.0 + gta_foliage.x), 0.0, 1.0) + max(-ndl, 0.0) * gta_foliage.w;
	}
	return max(ndl, 0.0) + max(-ndl, 0.0) * CLOTH_SUN_TRANS;
}
const float CLOTH_SWAY_M = 0.25;   // m at full wind for a free pennant tip (step 1 round 29)
global uniform vec4 gta_wind;   // step 1 round 28: wind direction x / z (world), strength 0..1, time (s)
global uniform vec4 gta_wind2;  // step 1 round 29: crown bend (m), leaf flutter (m), LOD cards' share, grass bend (m)
// step 2 round 23: trees* foliage (quest_environment TREE_*): x the crown occlusion's share (was TREE_OCC_K), y the natural
// ambient on the fronds x this, z the albedo's green tint share (towards TREE_TINT_GREEN), w unused
global uniform vec4 gta_tree;
const vec3 TREE_TINT_GREEN = vec3(0.94, 1.04, 0.96);
// step 1 round 25: 1 on the pack's cell selves (LOD / SLOD units; streamer.gd). Their tree cards (trees_lod /
// trees_lod2, the far palms and trees) are lit with the world's up normal: with the card normals (row 59's crown
// normals) a crown seen with the sun ahead of the camera took no sun and drew as a dark grey silhouette (critics
// step1 r24: Del Perro's Vespucci palms at 500 m, Vespucci, Sandy, Vinewood), where the game's far crowns read
// sunlit green from every side (step 1 round 20)
instance uniform float gta_lod_unit : instance_index(0) = 0.0;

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
global uniform vec4 gta_wet_look3;         // step 2 round 11: wall darkening share, wall desaturation share, puddle edge softness, puddle mirror share
global uniform vec4 gta_snow_look;         // step 2 round 11: melt on dark materials, grout darkening, foliage snow, 0
global uniform vec4 gta_snow_foliage;      // step 2 round 22: foliage snow from / to the face's n.y, from / to the crown occlusion (quest_environment SNOW_FOLIAGE_*)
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
		float n = mix(0.5, texture(gta_tex_puddle_layout, wpos.xz * 0.9).r, upw);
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
		rough = mix(rough, gta_wet_look.x, wk * 0.85);
		spec = mix(spec, gta_wet_look.y, wk);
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
	}
	if (gta_wet.z > 0.0) {
		// the snow pass: a thin layer that keeps the surface's own detail
		// (tile grid, seams) as the game's does, on upward faces
		float n = texture(gta_tex_puddle_layout, wpos.xz * 0.37).r;
		float s = gta_wet.z * smoothstep(0.8, 0.95, up + (n - 0.37) * 0.1) * GTA_SNOW_SURF_K;   // round 6e: upward faces only (0.55 / 0.85, noise 0.35: speckles on the tilted Legion cubes, critic r6e)
		float l = l0;
		// step 2 round 11: the snow thins out on dark materials in patches (the snow-pass
		// references: the dark ring around Legion's fountain shows melted dark patches, the
		// light tiles stay covered): the puddle mask at its own scale picks the patches
		float mp = texture(gta_tex_puddle_layout, wpos.xz * gta_puddle_params.x * 2.0).r;
		float dk = 1.0 - smoothstep(0.03, 0.07, l);
		s *= 1.0 - gta_snow_look.x * dk * smoothstep(0.3, 0.6, mp);
		// round 5: whiter, fuller cover (snow-pass references: the red tiles go white
		// too, only the grid lines stay dark)
		// step 2 round 9: whiter (xmas snow-pass floor 181-188 against the game's 193-199), and the
		// darkening only below l 0.05: the red strips ghosted through at 0.02-0.12 (174 against the
		// beige tiles' 187; the game's are equal). A deeper grout term (x0.45 below 0.06) greyed
		// whole dark tiles instead of the grout lines.
		vec3 sn = vec3(0.93, 0.935, 0.94) * mix(0.8, 1.0, smoothstep(0.01, 0.05, l));
		// step 2 round 11: the grout grid shows through (the references' snow-covered tiles keep
		// their dark joints): texels much darker than their surroundings (lref: the albedo's
		// luminance a few mips down, opaque map surfaces only) take gta_snow_look.y
		if (lref > 0.0) {
			float g = 1.0 - smoothstep(0.35, 0.8, l / max(lref, 1e-4));
			sn *= 1.0 - g * gta_snow_look.y;
		}
		albedo = mix(albedo, sn, s * 0.97);
		rough = mix(rough, 0.7, s);
		spec = mix(spec, 0.2, s);
	}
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
	v_ao = CUSTOM0.r;
	v_rough = CUSTOM0.g;
	v_spec = CUSTOM0.b;
	vec3 qc = COLOR.rgb;
	v_tint = qc * (qc * (qc * 0.305306011 + 0.682171111) + 0.012522878);  // sRGB -> linear
	v_amult = COLOR.a * 4.0;
	// step 1 round 28: foliage wind. GTA's trees* shaders bend the crowns by the vertex colour's red (the
	// micro-movement weight, 0 at the trunk rising outwards; the pack keeps it in CUSTOM0.r as red^1.5) and the
	// weather's wind (gta_wind: direction xz, strength 0..1, time in s from the world clock: deterministic per world
	// time). A lean plus two slow sines phased by position; LOD cards (constant red) at WIND_LOD_K. Vertex only.
	if (abs(v_amult - 1.4285714) < 0.01 && gta_wind.z > 0.0) {
		vec3 wp0 = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		float ph = dot(wp0.xz, vec2(0.37, 0.29)) + wp0.y * 0.11;
		float t = gta_wind.w;
		float sw = sin(t * 1.9 + ph) * 0.6 + sin(t * 3.7 + ph * 1.7) * 0.4;
		float wgt = CUSTOM0.r * (gta_lod_unit > 0.5 ? gta_wind2.z : 1.0);
		vec3 d = vec3(gta_wind.x, 0.0, gta_wind.y) * (0.35 + 0.65 * sw) + vec3(0.0, sin(t * 5.3 + ph * 2.3) * 0.25, 0.0);
		// (step 1 round 29: + a fast leaf flutter, per vertex phase: the game's crowns shimmer frame to frame)
		vec3 fl = vec3(sin(t * 11.0 + ph * 7.3 + wp0.y * 3.1), sin(t * 13.0 + ph * 5.1), cos(t * 12.0 + ph * 6.7)) * gta_wind2.y;
		VERTEX += (inverse(mat3(MODEL_MATRIX)) * (d * gta_wind2.x + fl)) * (gta_wind.z * wgt);
	}
	// step 1 round 29 (pack row "cloth sway", next rebuild): map cloth (bunting, banners, flags) carries its sway
	// weight in CUSTOM1.w = 2 + w (0 at the rope, 1 at the free tips: gta5.clothsim.sway_weights); it swings
	// down-wind and flaps. Packs without it: w < 2, nothing moves.
	if (CUSTOM1.w >= 1.99 && gta_wind.z > 0.0) {
		vec3 cp0 = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		float cph = dot(cp0.xz, vec2(0.53, 0.41));
		float ct = gta_wind.w;
		float cw = clamp(CUSTOM1.w - 2.0, 0.0, 1.0);
		float csw = sin(ct * 2.6 + cph) * 0.6 + sin(ct * 6.1 + cph * 2.3) * 0.4;
		vec3 cd = vec3(gta_wind.x, 0.0, gta_wind.y) * (0.4 + 0.6 * csw) + vec3(0.0, sin(ct * 7.7 + cph * 3.1) * 0.35, 0.0);
		VERTEX += inverse(mat3(MODEL_MATRIX)) * cd * (CLOTH_SWAY_M * gta_wind.z * cw);
	}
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
	if (GTA_CUT_VSUN) {
		// (fragment(): LOD tree cards light as facing up)
		if (gta_lod_unit > 0.5 && abs(v_amult - 1.4285714) < 0.01) {
			NORMAL = normalize(transpose(mat3(MODEL_MATRIX)) * vec3(0.0, 1.0, 0.0));
			v_sundl = gta_sun_vdir.y;
		} else {
			v_sundl = dot(normalize(e_wnrm), gta_sun_vdir);
		}
	}
	// pack rows 30 / 39 (MERGE_VERSION 12): CUSTOM1.z = -2, night-only geometry
	// (emissivenight_geomnightonly), collapsed outside the emissive night window;
	// row 15: CUSTOM1.w = -1, colour-only cut-outs (the leaf cards: the unit has the
	// trees' shadow proxies), collapsed in the sun's (orthographic) shadow pass
	if ((CUSTOM1.z < -1.5 && CUSTOM1.z > -2.5 && gta_night <= 0.0) || gta_timed_off(CUSTOM1.z) || (CUSTOM1.w < -0.5 && PROJECTION_MATRIX[3][3] > 0.5)) {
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
global uniform vec4 gta_amb_shape;
vec3 gta_amb_hemi(vec3 n) {
	return mix(gta_amb_nat_up, gta_amb_nat_down, pow(clamp(0.5 + n.y * gta_amb_shape.x + gta_amb_shape.z, 0.0, 1.0), gta_amb_shape.w));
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
	vec4 t = page_tex(v_slot, vec3(UV, v_layer), dFdx(UV), dFdy(UV));
	// row 17: the base normal map (normal page of this slot), before the detail map
	if (GTA_NORMAL_MAPS && ((normal_mask >> int(v_slot + 0.5)) & 1) == 1) {
		float n_d = length(VERTEX);
		if (n_d < normal_fade.y) {
			vec2 n_a = (normal_page(v_slot, vec3(UV, v_layer), dFdx(UV), dFdy(UV)) * 2.0 - 1.0) * (1.0 - smoothstep(normal_fade.x, normal_fade.y, n_d));
			NORMAL = gta_nm_perturb(NORMAL, dFdx(VERTEX), dFdy(VERTEX), dFdx(UV), dFdy(UV), n_a);
		}
	}
	if (gta_lod_unit > 0.5 && abs(v_amult - 1.4285714) < 0.01) {
		NORMAL = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	}
	// perf round 3: the alpha test first. ALPHA_SCISSOR discards only after the whole fragment and light
	// passes have run; a texel the test drops is now dropped before them (the same test and threshold, so
	// the same image). Desktop proxy: -0.1..-0.4 ms where crowns fill the view (FORMATS "Perf round 3").
	bool is_tree = abs(v_amult - 1.4285714) < 0.01;
	float a = t.a * v_amult;
	if (gta_cutout_cover > 0.0 && !is_tree && PROJECTION_MATRIX[3][3] < 0.5) {
		vec2 ts = vec2(page_size(v_slot));
		vec2 gx = dFdx(UV) * ts;
		vec2 gy = dFdy(UV) * ts;
		float mip = max(0.0, 0.5 * log2(max(dot(gx, gx), dot(gy, gy))));
		a *= 1.0 + mip * gta_cutout_cover;
	}
	if (a < 0.5) {
		discard;
	}
	ALBEDO = t.rgb * v_tint;
	vec3 base = ALBEDO;
	vec3 alb = base;
	float rgh = v_rough;
	float spc = v_spec;
	vec3 refl = vec3(0.0);
	vec3 vdir = normalize(v_wpos - INV_VIEW_MATRIX[3].xyz);
	gta_env_surface(v_wpos, normalize(v_wnrm), vdir, -1.0, alb, rgh, spc, refl);
	// round 6e: leaves and other cut-outs take the wet darkening but no mirror film
	// (critic r6e: palms frosted white in the rain)
	rgh = max(rgh, v_rough);
	// round 5: the snow pass settles on foliage too (the references' palms
	// are white-topped): cut-out cards take it on all but downward faces
	// step 2 round 23: no wet film on tree foliage (the fronds' own snow is the foliage term below). Critic env r22: dark palm
	// silhouettes in the rain / snowlight rows, the wet darkening on the cards (frond median 71 / 64 against the game's 98 / 106)
	if (is_tree) {
		alb = base;
		rgh = v_rough;
		spc = v_spec;
		refl = vec3(0.0);
	}
	// step 1 round 14: on trees* the vertex colour's green is the crown's own
	// occlusion (prop_palm_fan_03_d: 0.12 on the lowest dead-frond skirt, rising
	// to 0.44 at the crown's base and 0.57 on the top fronds; red is the
	// micro-movement weight, rising with the distance from the trunk). The game
	// shades the skirt under the crown dark (Legion: sRGB 74 against our 119);
	// ours had no term for it (the sun's shadow ends at 40 m, the trees' AO was
	// turned off in round 6e because the red channel blackened them).
	if (is_tree && gta_pack_v3 > 0.5) {
		alb *= mix(1.0, clamp(v_artl.w / TREE_OCC_FULL, 0.0, 1.0), gta_tree.x) * mix(vec3(1.0), TREE_TINT_GREEN, gta_tree.z);
	}
	if (gta_wet.z > 0.0) {
		// step 2 round 11: x gta_snow_look.z (quest_environment SNOW_FOLIAGE_K, 0.85 as before: the
		// unsharpened snow-pass references show white-topped palms; 0.3 cost SSIM)
		// step 2 round 15: after the crown occlusion (it greyed the snow on the fronds: the heavy-snow references'
		// palms are laden white, ours lightly frosted grey, critic env r16), in the floor snow's colour
		// step 2 round 22: on the face the camera sees (FRONT_FACING: the cards are double-sided, v_wnrm is the front's) and
		// only on upward faces; on trees* not on the dead-frond skirt under the crown (its occlusion v_artl.w 0.12 against
		// 0.44-0.57 on the fronds). Critic env r21: creamy yellow "blossom" palms where the game's have white caps over green
		// undersides and a bare brown skirt (crowns 155,150,135 against the game's 117,116,108)
		float sny = (FRONT_FACING ? 1.0 : -1.0) * normalize(v_wnrm).y;
		float sl = gta_wet.z * smoothstep(gta_snow_foliage.x, gta_snow_foliage.y, sny) * gta_snow_look.z;
		if (is_tree && gta_pack_v3 > 0.5) {
			sl *= smoothstep(gta_snow_foliage.z, gta_snow_foliage.w, v_artl.w);
		}
		alb = mix(alb, vec3(0.945, 0.935, 0.915), sl);
	}
	ALBEDO = alb;
	ALPHA = a;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	// round 6c: tree leaves cast a broken, partial shadow. GTA's leaves do not
	// cast; a trees_shadow_proxy throws a dappled shadow onto the ground. Ours
	// cast a solid crown shadow that hid the sunlit trunk and turned the
	// pavement under it into a flat dark band (vehicle critics r6c). In the
	// shadow pass only a stable, hashed fraction gta_foliage.z of 16 cm world
	// cells of tree foliage cast. Trees are recognised by their pack alpha
	// multiplier (build_quest_pack: trees* = 0.5 / 0.35, no vertex alpha).
	// the sun's shadow pass is the only orthographic one (IN_SHADOW_PASS stayed
	// false in the Mobile renderer's directional pass: no effect, runs fd*)
	bool shadow_pass = IN_SHADOW_PASS || PROJECTION_MATRIX[3][3] > 0.5;
	if (shadow_pass && abs(v_amult - 1.4285714) < 0.01) {
		vec3 cell = floor(v_wpos * 6.0);
		float h = fract(sin(dot(cell, vec3(12.9898, 78.233, 37.719))) * 43758.5453);
		if (h > gta_foliage.z) {
			discard;
		}
	}
	ROUGHNESS = rgh;
	SPECULAR = spc;
	METALLIC = 0.0;
	// round 6e: trees* shaders keep wind micro-movement in the vertex colours,
	// not occlusion: no AO from them (palms rendered near black)
	AO = abs(v_amult - 1.4285714) < 0.01 ? 1.0 : v_ao;
	AO_LIGHT_AFFECT = 0.0;
	EMISSION = refl + alb * (mix(gta_art_amb_up, gta_art_amb, clamp(0.5 + 0.5 * normalize(v_wnrm).y, 0.0, 1.0)) * v_artl.w + v_artl.xyz) + base * v_emis * gta_emissive_scale;
	EMISSION += alb * gta_vehicle_lights(v_wpos, normalize(v_wnrm));   // night lights round 2: the vehicles' lamps (gta_vehlights)
	// step 2 round 14: the natural ambient (Godot's is off: ambient_light_disabled)
	EMISSION += gta_ambient(normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz), vdir, alb, rgh, spc, (abs(v_amult - 1.4285714) < 0.01 ? gta_tree.y : v_ao));
	if (GTA_CUT_VSUN) {
		EMISSION += alb * gta_sun_vcol * (cut_sun_k(FRONT_FACING ? v_sundl : -v_sundl, is_tree) * (1.0 - v_tsh) - max(v_sundl, 0.0));
	}
	FOG = gta_fog((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, INV_VIEW_MATRIX[3].xyz);
}

// Foliage and other cut-outs (round 4): GTA's tree leaves do not cast shadows
// (render mask 253; a separate trees_shadow_proxy casts onto the ground), and
// the leaf cards' normals scatter, so the game's crowns read sunlit, yellow-
// green on the sun side. The Quest pack has no shadow proxies, so the leaves
// cast and shadow each other and the crowns came out near black (all five
// vehicle critics). Here the cut-outs take the sun through wrapped Lambert and
// receive only part of the shadow (gta_foliage = wrap, shadow kept, 0, 0).
void light() {
	// perf round 6: a lamp out of its range / cone adds nothing (every lamp term is x ATTENUATION); the Mobile
	// renderer runs light() for each of up to 8 + 8 lamps on every fragment of the meshes they reach
	if (LIGHT_IS_DIRECTIONAL || ATTENUATION > 0.0) {
		float ndl = dot(NORMAL, LIGHT);
		// step 2 round 15: the foliage terms on trees* only (v_amult's tree flag). Since step 1 round 16 the cloth awnings
		// are cut-outs too, and the wrap, the 30 % sun through the shadow and the transmission made Vinewood's awnings too
		// bright (step 1 round 17); other cut-outs take plain Lambert and the full shadow
		bool tree = abs(v_amult - 1.4285714) < 0.01;
		float wrap = tree ? gta_foliage.x : 0.0;
		float w = clamp((ndl + wrap) / (1.0 + wrap), 0.0, 1.0);
		// only the sun's shadow is softened; lamps keep their distance falloff
		float att = LIGHT_IS_DIRECTIONAL ? mix(1.0, ATTENUATION, tree ? gta_foliage.y : 1.0) : ATTENUATION;
		// round 6e: leaves transmit light: a card lit from behind glows (the
		// game's backlit palms read green, ours black); gta_foliage.w = transmission
		float tr = tree ? max(-ndl, 0.0) * gta_foliage.w : 0.0;
		// round 6e: lamps light the leaves plainly (no wrap, no transmission): an uplight
		// under a palm lit the whole crown neon green (critic r6e, Legion 23:00)
		float lk = LIGHT_IS_DIRECTIONAL ? (w + tr) : max(ndl, 0.0);
		// step 2 round 18: lamps shine through cloth canopies (gta_cloth.x; critic env r19, Vespucci 23:00: the umbrella seen from
		// below glows green under its lamp, 63,119,43 in the game against our unlit 30,57,28)
		if (!LIGHT_IS_DIRECTIONAL && !tree) {
			lk += max(-ndl, 0.0) * gta_cloth.x;
		}
		// step 1 round 28: the sun through cloth (parasols seen from under the canopy: critics r27, Vespucci's Sprunk
		// parasol a dark blotchy green where the game's glows sunlit green), unshadowed share of the sun from the back face
		if (LIGHT_IS_DIRECTIONAL && !tree) {
			lk += max(-ndl, 0.0) * CLOTH_SUN_TRANS;
		}
		DIFFUSE_LIGHT += LIGHT_COLOR * lk * att * (LIGHT_IS_DIRECTIONAL ? 1.0 - v_tsh : 1.0) / PI;
	}
}

