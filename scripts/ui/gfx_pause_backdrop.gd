class_name GfxPauseBackdrop
extends ColorRect
## The world behind the pause menu: the game's PauseMenuIn post effect (animpostfx.ymt), whose
## layers are the timecycle modifiers hud_def_blur (screen_blur_intensity 1), hud_def_desat_*
## and the character grade hud_def_<character> (Trevor: postfx_desaturation 0.75,
## correct colour (1, 0.863, 0.322), vignetting 0.9 / radius 7.5).
## GTA's post-process chain itself is not documented, so the transfer is measured on the game's
## own frames: the clean pair from one scripted camera (the legion_square pose, player hidden, same
## session) bar/reference/legion_square.png (unpaused) -> the 11 paused states the critic pairs
## (ui_pause_settings_03 / 04 / 07 / 09 / 11, graphics_10 / 11, audio_08, tabs_01 / 02 / 05), on the
## pixels outside the menu and, under the translucent panels, the backdrop unmixed with our own menu
## layer (the menu over black and over white: bg = (game - B) / (W - B)). The paused scene is not
## scaled or moved (similarity fit: scale 1.000, offset < 1 px).
## Round 8 model: the blur runs in light (the frame's values cubed, the game blurs its HDR frame
## before the tone map: bright areas bleed into dark ones, dark edges stay sharper; gamma-space blur
## leaves 7.4 / 255 more error at any sigma), Gaussian sigma 5 px at 990 px height on a
## 1/4-resolution buffer stretched back bilinearly (the game's ladder edges); then one colour
## transfer, out = sum of K[i] * term i over
## [c, c^2, c * r2, r2, r2^2, 1, c * lum, c^2 * r2] (c the blurred colour, lum its channel mean, r2
## the squared radius in half-widths / half-heights: the vignette and the lifted, flatter centre),
## fitted with an L1 loss. Residual 5.2 / 255 on the game's own pair (round 7's matrix, curves,
## vignette and haze: 9.4, as the critic read it: over-blurred, olive, dull maroon cubes, dark
## planters). The game's own modifiers (timecycle_mods_4.xml hud_def_desat_Trevor: filmic dark /
## bright overrides, colour shift, vignetting radius 4, lens artefacts) run on the HDR frame and are
## not documented further; this is their measured effect on this frame.
## Grades for Michael and Franklin need their own paused/unpaused reference pair.
## Place it full screen, between the world and the menu movies.

## character -> 18 rows of output rgb, in term order: c.r, c.g, c.b, c^2 (r, g, b), c * r2 (r, g, b),
## r2, r2^2, 1, c * lum (r, g, b), c^2 * r2 (r, g, b)
const GRADES := {
	"trevor": [
		[3.2619, -0.3292, -0.0961],
		[0.6463, 3.0659, 1.0489],
		[-0.2856, -0.4876, 0.5427],
		[0.4016, 0.2714, 1.3940],
		[1.9066, -3.2006, -2.5498],
		[-3.6604, -0.1958, -1.0054],
		[-2.3566, 0.3240, 0.2277],
		[-0.0592, -3.4470, -1.5648],
		[-0.2451, 0.5335, -0.5003],
		[0.1108, 0.1775, 0.1313],
		[0.1015, 0.1371, 0.1086],
		[-0.4186, -0.3195, -0.2323],
		[-5.3592, 0.6975, -2.4065],
		[-2.8121, 1.8840, 3.3985],
		[7.4133, 0.1256, 0.8958],
		[2.5619, -0.9778, -0.6496],
		[-0.5013, 3.3964, 1.6106],
		[0.4031, -0.4211, 0.4514]],
}
## blur sigma as a fraction of the screen height: 5 px at 990 (4.5..5.5 px within 0.06 MAE)
const BLUR_SIGMA := 5.0 / 990.0
## the blur's light space: the frame's values to this power (3: 7.38 MAE in the colour-free test,
## 2.2: 7.61, 1 (gamma space, rounds 3-7): 8.36; 4 and 5 no better)
const BLUR_GAMMA := 3.0

const SHADER := """
shader_type canvas_item;
render_mode unshaded;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform float sigma_uv = 0.00505;   // in screen-height units
uniform float down = 4.0;           // the blur buffer is 1/down of the screen
uniform float gam = 3.0;            // the blur runs on c^gam
uniform vec3 k[18];
uniform float strength = 1.0;
// Gaussian of the 1/down buffer (its texels are the screen's mip log2(down)) at buffer texel
// centre uv, in light (c^gam)
vec3 blur_at(vec2 uv, vec2 qpx, float sq, float lod) {
	vec3 acc = vec3(0.0);
	float wsum = 0.0;
	for (int j = -4; j <= 4; j++) {
		for (int i = -4; i <= 4; i++) {
			vec2 o = vec2(float(i), float(j));
			float w = exp(-0.5 * dot(o, o) / (sq * sq));
			acc += pow(clamp(textureLod(screen_tex, uv + o * qpx, lod).rgb, 0.0, 1.0), vec3(gam)) * w;
			wsum += w;
		}
	}
	return acc / wsum;
}
void fragment() {
	vec2 sz = vec2(textureSize(screen_tex, 0));
	// the game blurs a 1/4-resolution copy and stretches it back with bilinear filtering: edges
	// in the paused world step every 4 px (the ladder / comb on near-vertical edges of the
	// references). Emulated: the blurred buffer is evaluated at the four buffer texels around
	// this pixel and interpolated.
	vec2 qsz = floor(sz / down);
	vec2 qpx = 1.0 / qsz;
	float sq = max(sigma_uv * sz.y / down, 0.5);   // sigma in buffer texels
	float lod = log2(down);
	vec2 q = SCREEN_UV * qsz - 0.5;
	vec2 i0 = floor(q);
	vec2 f = q - i0;
	vec3 c00 = blur_at((i0 + vec2(0.5, 0.5)) * qpx, qpx, sq, lod);
	vec3 c10 = blur_at((i0 + vec2(1.5, 0.5)) * qpx, qpx, sq, lod);
	vec3 c01 = blur_at((i0 + vec2(0.5, 1.5)) * qpx, qpx, sq, lod);
	vec3 c11 = blur_at((i0 + vec2(1.5, 1.5)) * qpx, qpx, sq, lod);
	vec3 c = pow(max(mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y), vec3(0.0)), vec3(1.0 / gam));
	vec3 orig = textureLod(screen_tex, SCREEN_UV, 0.0).rgb;
	vec2 p = (SCREEN_UV - 0.5) * 2.0;   // half-widths / half-heights (an ellipse on screen)
	float r2 = dot(p, p);
	float lum = (c.r + c.g + c.b) / 3.0;
	vec3 c2 = c * c;
	vec3 cl = c * lum;
	vec3 c2r = c2 * r2;
	vec3 o = c.r * k[0] + c.g * k[1] + c.b * k[2]
		+ c2.r * k[3] + c2.g * k[4] + c2.b * k[5]
		+ r2 * (c.r * k[6] + c.g * k[7] + c.b * k[8])
		+ r2 * k[9] + r2 * r2 * k[10] + k[11]
		+ cl.r * k[12] + cl.g * k[13] + cl.b * k[14]
		+ c2r.r * k[15] + c2r.g * k[16] + c2r.b * k[17];
	COLOR = vec4(mix(orig, clamp(o, 0.0, 1.0), strength), 1.0);
}
"""

var character := "trevor"
var _mat: ShaderMaterial

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = SHADER
	_mat.shader = sh
	material = _mat
	set_character(character)

## Selects the character grade (falls back to Trevor's until the others are measured).
func set_character(who: String) -> void:
	character = who.to_lower()
	if _mat == null:
		return
	var g: Array = GRADES.get(character, GRADES["trevor"])
	var ks := PackedVector3Array()
	for row in g:
		ks.append(Vector3(row[0], row[1], row[2]))
	_mat.set_shader_parameter("k", ks)
	_mat.set_shader_parameter("sigma_uv", BLUR_SIGMA)
	_mat.set_shader_parameter("gam", BLUR_GAMMA)

## 0..1 fade (PauseMenuIn blends in over the menu's fade-in).
func set_strength(s: float) -> void:
	if _mat != null:
		_mat.set_shader_parameter("strength", s)
