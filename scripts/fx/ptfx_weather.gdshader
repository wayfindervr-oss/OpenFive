// Weather ground systems (ptfx_weather.gd): rain splashes / blowing snow standing on the first surface
// a ray from the sky meets. One quad per particle, everything computed here from its random values.
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix;

uniform sampler2D tex : source_color, filter_linear_mipmap, repeat_disable;
uniform sampler2D heights : filter_nearest, repeat_enable;  // GRID x GRID, red = surface height (Godot y)
uniform float grid = 32.0;
uniform float cell = 2.0;
uniform float box_offset = 0.0;          // metres ahead of the camera (horizontal)
uniform vec2 box_size = vec2(40.0);
uniform vec2 life = vec2(0.25, 0.35);
uniform vec3 vel_min = vec3(0.0);        // Godot axes
uniform vec3 vel_max = vec3(0.0);
uniform vec4 sheet = vec4(1.0, 1.0, 0.0, 0.0);   // rows, cols, first frame, last frame
uniform vec2 frames2 = vec2(0.0);                // a second frame range (half the particles), when set
uniform vec4 size = vec4(0.1);                   // width min, height min, width max, height max
uniform vec4 colour = vec4(1.0);
uniform vec2 fade_inout = vec2(0.0);             // fraction of the life
uniform vec2 fade_near_far = vec2(0.5, 50.0);
uniform vec2 cam_fwd = vec2(0.0, -1.0);
uniform float wind = 0.0;
uniform vec3 light = vec3(1.0);
uniform float density = 1.0;
uniform float sim_time = 0.0;

varying vec2 v_uv;
varying float v_a;

float h11(float n) { return fract(sin(n * 127.1 + 311.7) * 43758.5453); }

void vertex() {
	vec4 r = CUSTOM0;
	v_a = 0.0;
	vec3 cam = CAMERA_POSITION_WORLD;
	float lf = mix(life.x, life.y, r.z);
	float ph = sim_time / lf + r.x * 17.0;
	float epoch = floor(ph);
	float age = fract(ph);
	float s0 = h11(epoch + r.y * 1000.0);
	float s1 = h11(epoch * 1.37 + r.x * 977.0);
	float s2 = h11(epoch * 0.71 + r.z * 811.0);
	vec2 side = vec2(-cam_fwd.y, cam_fwd.x);
	vec2 c = cam.xz + cam_fwd * box_offset;
	vec2 p = c + side * (s0 - 0.5) * box_size.x + cam_fwd * (s1 - 0.5) * box_size.y;
	vec3 vel = mix(vel_min, vel_max, vec3(s0, s1, s2)) + vec3(wind, 0.0, 0.0);
	vec2 g = p + vel.xz * age * lf;
	ivec2 t = ivec2(mod(floor(g / cell), grid));
	float gy = texelFetch(heights, t, 0).r;
	bool on = r.w < density && gy > -9000.0;
	float y = gy + vel.y * age * lf;
	vec2 wh = mix(size.xy, size.zw, s2);
	// upright quad facing the camera, its foot on the surface
	vec3 to_c = cam - vec3(g.x, y, g.y);
	vec2 rt = normalize(vec2(to_c.z, -to_c.x) + vec2(1e-5));
	vec3 world = vec3(g.x, y, g.y) + vec3(rt.x, 0.0, rt.y) * (UV.x - 0.5) * wh.x + vec3(0.0, 1.0, 0.0) * (1.0 - UV.y) * wh.y;
	float d = length(to_c);
	float a = colour.a;
	a *= fade_inout.x > 0.0 ? clamp(age / fade_inout.x, 0.0, 1.0) : 1.0;
	a *= fade_inout.y > 0.0 ? clamp((1.0 - age) / fade_inout.y, 0.0, 1.0) : 1.0;
	a *= clamp(d / max(fade_near_far.x, 0.01), 0.0, 1.0) * (1.0 - smoothstep(fade_near_far.y * 0.75, fade_near_far.y, d));
	v_a = on ? a : 0.0;
	// frame over the life: first..last, or the second range for half the particles
	vec2 fr = (frames2.y > frames2.x && s2 > 0.5) ? frames2 : sheet.zw;
	float f = min(fr.x + floor(age * (fr.y - fr.x + 1.0)), fr.y);
	vec2 cr = vec2(mod(f, sheet.y), floor(f / sheet.y));
	v_uv = (cr + UV) / sheet.yx;
	POSITION = on ? PROJECTION_MATRIX * (VIEW_MATRIX * vec4(world, 1.0)) : vec4(2.0, 2.0, 2.0, 1.0);
}

void fragment() {
	vec4 t = texture(tex, v_uv);
	ALBEDO = colour.rgb * t.rgb * light;
	ALPHA = clamp(v_a * t.a, 0.0, 1.0);
}
