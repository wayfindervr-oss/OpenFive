class_name DamageOverlay
extends Node
## The hit indicator (the 11-07 playtest: "no damage indicators when hit"). GTA V draws a red sprite from the screen's
## edge towards its centre on the side the hit came from, faded in, held and faded out: visualsettings.dat
## misc.DamageOverlay.FP.* (first person): RampUpDuration / HoldDuration / RampDownDuration (ms), ColorBottom /
## ColorTop (the sprite's base at the edge / its tip), GlobalAlphaBottom / GlobalAlphaTop, SpriteLength / SpriteBaseWidth
## / SpriteTipWidth (screen fractions), HorizontalFadeSoftness (the sides' soft edge). Read at run time from the
## exported environment (QuestWorld.timecycle.vs: gamedata/env environment.json "visualsettings"); the defaults here
## are ours, used only without that data.
## The hit's direction (PlayerHealth.hit `from`, the shooter's muzzle, the striking ped, the blast) against the view's
## heading picks the edge: ahead at the top, behind at the bottom, left / right at the sides (INFERRED: the game's
## sprite turns with the hit's angle on the screen). Unknown sources: the bottom. Up to MAX_HITS at once.
## VR: drawn on a head-locked quad QUAD_DIST ahead filling the view, unshaded, over the world (and under the HUD
## panels' priority), the game's own low alphas: a comfortable edge glow (a VR-forced form of a screen sprite). Desktop:
## a full-screen canvas pass. QC_OLD_DAMAGE_OVERLAY=1: off.

const MAX_HITS := 4
const QUAD_DIST := 0.5
const QUAD_SIZE := 1.25
## our defaults (no game data): ms, colours, alphas, screen fractions
const DEFAULTS := {"RampUpDuration": 100.0, "HoldDuration": 350.0, "RampDownDuration": 250.0,
	"ColorBottom.red": 0.7, "ColorBottom.green": 0.1, "ColorBottom.blue": 0.1,
	"ColorTop.red": 0.5, "ColorTop.green": 0.05, "ColorTop.blue": 0.05,
	"GlobalAlphaBottom": 0.25, "GlobalAlphaTop": 0.35, "SpriteLength": 0.35, "SpriteBaseWidth": 0.25,
	"SpriteTipWidth": 0.1, "HorizontalFadeSoftness": 1.0}
const PREFIX := "misc.DamageOverlay.FP."
const ENV_PATH := "res://gamedata/env/environment.json"

var player: Node3D
var hits: Array = []          ## [{"angle": rad (0 ahead, + to the right), "t0": ms}]
var params: Dictionary = {}
var _mat: ShaderMaterial
var _quad: MeshInstance3D
var _rect: ColorRect

static func enabled() -> bool:
	return OS.get_environment("QC_OLD_DAMAGE_OVERLAY") != "1"

func _ready() -> void:
	name = "DamageOverlay"
	params = DEFAULTS.duplicate()

## The game's values (once the world's timecycle is in).
func _read_params() -> void:
	var w := get_tree().root.find_child("QuestWorld", true, false) if is_inside_tree() else null
	var tc: Variant = w.get("timecycle") if w != null else null
	if tc == null or not (tc as Object).has_method("vs"):
		# no Quest world (the desktop tools, the tests): the exported environment's own table
		if w == null and FileAccess.file_exists(ENV_PATH):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(ENV_PATH))
			var vs: Dictionary = (d as Dictionary).get("visualsettings", {}) if d is Dictionary else {}
			for k in DEFAULTS:
				params[k] = float(vs.get(PREFIX + str(k), DEFAULTS[k]))
			set_meta("read", true)
		return
	for k in DEFAULTS:
		params[k] = float(tc.call("vs", PREFIX + str(k), float(DEFAULTS[k])))
	set_meta("read", true)

## A hit (PlayerHealth.hit).
func on_hit(_amount: float, from: Vector3) -> void:
	if not enabled():
		return
	if not has_meta("read"):
		_read_params()
	hits.append({"angle": hit_angle(from), "t0": Time.get_ticks_msec()})
	while hits.size() > MAX_HITS:
		hits.pop_front()
	_ensure()

## The hit's side as a screen angle: 0 ahead (the top edge), PI/2 from the right, PI behind (the bottom), -PI/2 left.
func hit_angle(from: Vector3) -> float:
	var head := _head()
	if from == Vector3.INF or head == null:
		return PI
	var v := from - head.global_position
	var f := -head.global_basis.z
	f.y = 0.0
	v.y = 0.0
	if v.length() < 0.01 or f.length() < 0.01:
		return PI
	return screen_angle(f.normalized(), v.normalized())

## The signed angle from the view's heading `fwd` to the source's direction `to` (both flat, unit): + to the right.
static func screen_angle(fwd: Vector3, to: Vector3) -> float:
	var right := fwd.cross(Vector3.UP)
	return atan2(to.dot(right), to.dot(fwd))

## The envelope of a hit `age_ms` old: ramp up, hold, ramp down (0 when over).
static func envelope(age_ms: float, p: Dictionary) -> float:
	var up := maxf(1.0, float(p["RampUpDuration"]))
	var hold := float(p["HoldDuration"])
	var down := maxf(1.0, float(p["RampDownDuration"]))
	if age_ms < 0.0:
		return 0.0
	if age_ms < up:
		return age_ms / up
	if age_ms < up + hold:
		return 1.0
	return clampf(1.0 - (age_ms - up - hold) / down, 0.0, 1.0)

func _head() -> Node3D:
	return player.get("head") as Node3D if player != null else null

func _process(_delta: float) -> void:
	if hits.is_empty():
		if _quad != null:
			_quad.visible = false
		if _rect != null:
			_rect.visible = false
		return
	var now := Time.get_ticks_msec()
	var data := PackedVector4Array()
	for i in range(hits.size() - 1, -1, -1):
		var k := envelope(now - int(hits[i]["t0"]), params)
		if k <= 0.0 and now - int(hits[i]["t0"]) > 100:
			hits.remove_at(i)
	for h in hits:
		data.append(Vector4(float(h["angle"]), envelope(now - int(h["t0"]), params), 0.0, 0.0))
	while data.size() < MAX_HITS:
		data.append(Vector4.ZERO)
	if _mat != null:
		_mat.set_shader_parameter("hits", data)
	if _quad != null:
		_quad.visible = not hits.is_empty()
	if _rect != null:
		_rect.visible = not hits.is_empty()

func _ensure() -> void:
	if _mat != null:
		return
	var head := _head()
	var xr := head is XRCamera3D
	var sh := Shader.new()
	sh.code = (SPATIAL if xr else CANVAS) + COMMON + (SPATIAL_FRAG if xr else CANVAS_FRAG)
	_mat = ShaderMaterial.new()
	_mat.shader = sh
	for k in ["SpriteLength", "SpriteBaseWidth", "SpriteTipWidth", "HorizontalFadeSoftness", "GlobalAlphaBottom", "GlobalAlphaTop"]:
		_mat.set_shader_parameter(str(k).to_snake_case(), float(params[k]))
	_mat.set_shader_parameter("color_bottom", Color(params["ColorBottom.red"], params["ColorBottom.green"], params["ColorBottom.blue"]))
	_mat.set_shader_parameter("color_top", Color(params["ColorTop.red"], params["ColorTop.green"], params["ColorTop.blue"]))
	if xr:
		_quad = MeshInstance3D.new()
		_quad.name = "DamageOverlayQuad"
		var q := QuadMesh.new()
		q.size = Vector2(QUAD_SIZE, QUAD_SIZE)
		_quad.mesh = q
		_quad.material_override = _mat
		_mat.render_priority = 100
		_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_quad.position = Vector3(0, 0, -QUAD_DIST)
		head.add_child(_quad)
	else:
		var layer := CanvasLayer.new()
		layer.layer = 30
		add_child(layer)
		_rect = ColorRect.new()
		_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
		_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_rect.material = _mat
		layer.add_child(_rect)

const SPATIAL := """shader_type spatial;
render_mode unshaded, blend_mix, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled;
"""
const CANVAS := """shader_type canvas_item;
"""
const SPATIAL_FRAG := """
void fragment() {
	vec2 p = vec2(UV.x * 2.0 - 1.0, 1.0 - UV.y * 2.0);
	vec4 o = overlay(p);
	ALBEDO = o.rgb;
	ALPHA = o.a;
}
"""
const CANVAS_FRAG := """
void fragment() {
	vec2 p = vec2(SCREEN_UV.x * 2.0 - 1.0, 1.0 - SCREEN_UV.y * 2.0);
	COLOR = overlay(p);
}
"""
## the sprites: p in -1..1 (y up); each hit's sprite from the edge in its direction towards the centre
const COMMON := """
uniform vec4 hits[4];
uniform float sprite_length = 0.35;
uniform float sprite_base_width = 0.25;
uniform float sprite_tip_width = 0.1;
uniform float horizontal_fade_softness = 1.0;
uniform float global_alpha_bottom = 0.25;
uniform float global_alpha_top = 0.35;
uniform vec4 color_bottom : source_color = vec4(0.7, 0.1, 0.1, 1.0);
uniform vec4 color_top : source_color = vec4(0.5, 0.05, 0.05, 1.0);

vec4 overlay(vec2 p) {
	vec4 acc = vec4(0.0);
	for (int i = 0; i < 4; i++) {
		float k = hits[i].y;
		if (k <= 0.0) continue;
		vec2 d = vec2(sin(hits[i].x), cos(hits[i].x));
		// the edge point of the square in direction d, the distance in from it along -d
		float e = 1.0 / max(abs(d.x), abs(d.y));
		float along = e - dot(p, d);
		float len = 2.0 * sprite_length;
		if (along < 0.0 || along > len) continue;
		float t = along / len;
		float across = abs(p.x * d.y - p.y * d.x);
		float half_w = mix(sprite_base_width, sprite_tip_width, t);
		float soft = max(half_w * horizontal_fade_softness, 1e-3);
		float m = 1.0 - smoothstep(half_w - soft, half_w, across);
		m *= 1.0 - smoothstep(0.6, 1.0, t);
		float a = mix(global_alpha_bottom, global_alpha_top, t) * m * k;
		vec3 c = mix(color_bottom.rgb, color_top.rgb, t);
		acc.rgb = mix(acc.rgb, c, a / max(acc.a + a, 1e-4));
		acc.a = max(acc.a, a);
	}
	return acc;
}
"""
