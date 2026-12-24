extends Node
## The character switch in VR (ScriptHost's `player_switch` UI call: {from, to, model, type, far, blink_s}). The game's
## switch camera (the whip pan between characters of a short switch, the sky cam of a long one) is a camera the head does
## not drive, so the view blinks instead: it cuts to black at the jump and opens on the new character over blink_s
## (VR-FORCED; FORMATS "VR differences (allowed)"). A far switch is the world's fast travel, which shows its own loading
## view: the blink is left to it. A long or medium switch (the sky camera's ascent, pan and descent) is a fade instead:
## out while GET_PLAYER_SWITCH_STATE climbs to 8, black while the scripts swap the characters and the world streams in,
## back in over states 9..12 (ScriptHost.switch_fade_level, round 12).
##
##   preload("res://scripts/player/switch_blink.gd").attach_to(host, player)   # ScriptHost._ready does it; a rig
##   without a head (headless) gets none

## part of blink_s the view stays black before it opens (the rest is the fade in)
const HOLD := 0.25

var head: Node3D
var host: Node  ## the ScriptHost (its long-switch fade)
var _mesh: MeshInstance3D
var _mat: ShaderMaterial
var _t := -1.0  ## seconds since the jump, -1 while no blink runs
var _len := 0.4
var blinks := 0  ## blinks drawn (tests)

static func attach_to(host: Node, rig: Object) -> Node:
	var h: Variant = rig.get("head") if rig != null else null
	if host == null or not host.has_signal("ui_called") or not (h is Node3D):
		return null
	var b: Node = load("res://scripts/player/switch_blink.gd").new()
	b.name = "SwitchBlink"
	b.head = h
	b.host = host
	host.add_child(b)
	host.ui_called.connect(b._on_ui)
	return b

func _on_ui(kind: String, data: Dictionary) -> void:
	if kind != "player_switch" or bool(data.get("far", false)):
		return
	start(float(data.get("blink_s", 0.4)))

## Black now, open over `seconds` (the jump has just happened).
func start(seconds: float) -> void:
	_ensure()
	_len = maxf(seconds, 0.05)
	_t = 0.0
	blinks += 1
	_apply(1.0)

## The overlay's opacity now (0 open .. 1 black).
func level() -> float:
	if _t < 0.0:
		return 0.0
	var hold := _len * HOLD
	return 1.0 if _t <= hold else clampf(1.0 - (_t - hold) / (_len - hold), 0.0, 1.0)

func _process(delta: float) -> void:
	var fade := float(host.switch_fade_level()) if host != null and host.has_method("switch_fade_level") else 0.0
	if _t < 0.0:
		if fade > 0.0 or (_mesh != null and _mesh.visible):
			_ensure()
			_apply(fade)
		return
	_t += delta
	var a := maxf(level(), fade)
	_apply(a)
	if level() <= 0.0:
		_t = -1.0

func _apply(a: float) -> void:
	GfxPanel3D.set_fade(&"switch", a if _mat != null else 0.0)   # (text layers round 12-01: layered panels under the blink)
	if _mat != null:
		_mat.set_shader_parameter("level", a)
		_mesh.visible = a > 0.001

## A quad just in front of the eyes, drawn last (as VehicleDriver's comfort fade).
func _ensure() -> void:
	if _mesh != null or head == null:
		return
	_mesh = MeshInstance3D.new()
	_mesh.name = "SwitchBlinkQuad"
	var q := QuadMesh.new()
	q.size = Vector2(2.0, 2.0)
	_mesh.mesh = q
	_mesh.position = Vector3(0, 0, -0.12)
	_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """shader_type spatial;
render_mode unshaded, cull_disabled, depth_test_disabled, depth_draw_never, blend_mix;
uniform float level = 0.0;
void fragment() {
	ALBEDO = vec3(0.0);
	ALPHA = clamp(level, 0.0, 1.0);
}
"""
	_mat.shader = sh
	_mat.render_priority = 127
	_mesh.material_override = _mat
	_mesh.visible = false
	head.add_child(_mesh)
