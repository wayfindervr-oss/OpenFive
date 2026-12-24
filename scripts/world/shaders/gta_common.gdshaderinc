// Shared fragment logic approximating GTA V's map shaders (default, spec,
// normal, normal_spec, *_tnt, emissive*, decal*, cutout, trees*).
// Vertex colour 0 (COLOR): r = natural ambient occlusion, g = artificial
// ambient, b = tint palette index (tnt shaders), a = alpha. Never albedo.

uniform sampler2D diffuse_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D spec_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D tint_tex : source_color, filter_nearest, repeat_disable;
uniform sampler2D hf_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;  // grass_fur DiffuseHfSampler (UV2)
uniform bool has_hf = false;
uniform float hf_scale = 1.0;  // grass_fur: shell self-occlusion of the fur layers we do not draw
uniform bool two_sided_lighting = false;  // trees: back faces lit with the front normal
uniform float backlight = 0.0;            // trees: light passing through leaves
uniform bool has_diffuse = true;
uniform bool has_normal = false;
uniform bool has_spec = false;
uniform bool has_tint = false;
uniform float tint_row = 0.5;     // (tintPaletteSelector + 0.5) / palette height
uniform float bumpiness = 1.0;
uniform vec3 spec_mask = vec3(1.0, 0.0, 0.0);  // specMapIntMask
uniform float spec_intensity = 0.0;            // specularIntensityMult
uniform float spec_falloff = 20.0;             // specularFalloffMult (Blinn exponent)
uniform float spec_fresnel = 0.97;
uniform float emissive = 0.0;                   // emissiveMultiplier (0 = none)
uniform float alpha_scale = 1.0;
uniform bool use_vertex_alpha = true;
uniform float ao_strength = 1.0;
uniform float ao_power = 1.0;   // stands in for GTA's SSAO on top of the baked vertex AO
uniform float natural_ambient_scale = 1.0;
uniform vec4 color_scale = vec4(1.0);           // matMaterialColorScale

uniform int debug_view = 0;                      // 1 tint, 2 vertex colour 0, 3 diffuse only
uniform float depth_bias = 0.0;
// Environment reflection: GTA's specular surfaces reflect the sky (reflection
// probes / the sky cube). The radiance map here holds the ambient hemisphere,
// so a sky colour from the timecycle is added with Schlick fresnel instead.
global uniform vec3 gta_sky_reflect;
global uniform float gta_reflect_scale;
uniform float spec_fresnel_f0 = 0.04;                 // decals: pull towards the camera (reversed Z)

varying vec4 v_tint;

void vertex() {
	POSITION = PROJECTION_MATRIX * (MODELVIEW_MATRIX * vec4(VERTEX, 1.0));
	POSITION.z += depth_bias * POSITION.w;
	v_tint = vec4(1.0);
	if (has_tint) {
		float tx = (floor(COLOR.b * 255.0 + 0.5) + 0.5) / float(textureSize(tint_tex, 0).x);
		v_tint = textureLod(tint_tex, vec2(tx, tint_row), 0.0);
	}
}

void gta_surface(vec2 uv, vec2 uv2, vec4 vc, out vec3 albedo, out float alpha, out float rough, out float specular,
		out vec3 nmap, out bool use_nmap, out vec3 emission, out float ao) {
	vec4 d = has_diffuse ? texture(diffuse_tex, uv) : vec4(1.0);
	d.rgb *= v_tint.rgb;
	if (has_hf) {
		d.rgb *= texture(hf_tex, uv2).rgb * hf_scale;
	}
	albedo = d.rgb;
	alpha = d.a * (use_vertex_alpha ? vc.a : 1.0) * alpha_scale;
	float si = spec_intensity;
	float fall = spec_falloff;
	if (has_spec) {
		vec4 s = texture(spec_tex, uv);
		si *= dot(s.rgb, spec_mask);
		fall *= max(s.a, 0.05);
	}
	// Blinn-Phong exponent -> GGX alpha -> Godot perceptual roughness
	rough = clamp(pow(2.0 / (max(fall, 1.0) + 2.0), 0.25), 0.05, 1.0);
	specular = clamp(si * 0.5, 0.0, 1.0);
	use_nmap = has_normal;
	nmap = vec3(0.5, 0.5, 1.0);
	if (has_normal) {
		vec2 n = texture(normal_tex, uv).rg * 2.0 - 1.0;
		n *= bumpiness;
		nmap = vec3(n * 0.5 + 0.5, sqrt(clamp(1.0 - dot(n, n), 0.0, 1.0)) * 0.5 + 0.5);
	}
	emission = emissive > 0.0 ? albedo * emissive : vec3(0.0);
	if (debug_view == 1) { emission = v_tint.rgb; albedo = vec3(0.0); }
	if (debug_view == 2) { emission = vc.rgb; albedo = vec3(0.0); }
	if (debug_view == 3) { emission = d.rgb; albedo = vec3(0.0); }
	if (debug_view == 4) { albedo = vec3(1.0); specular = 0.0; rough = 1.0; use_nmap = has_normal; }
	ao = mix(1.0, pow(vc.r, ao_power), ao_strength);
}
