extends Node3D
## Trails in snow (XMAS weather): footprints of the player, laid as small
## ground quads (one MultiMesh, one draw call, at most MAX_MARKS; the oldest
## is reused). GTA leaves ped footprints and vehicle tyre tracks while the
## snow pass is on; the marks fade when the snow cover goes.
##
## Hook for vehicles (roadmap: vehicles step): call
##   add_mark(position, forward, Vector2(width, length), KIND_TYRE)
## once per wheel every TYRE_STEP metres of travel while the wheel touches
## the ground; the same MultiMesh draws them (tyre marks are long, flat strips).

const MAX_MARKS := 256
const KIND_FOOT := 0
const KIND_TYRE := 1
const STRIDE := 0.75        # m between steps
const FOOT_SIDE := 0.11     # m from the walking line
const FOOT_SIZE := Vector2(0.14, 0.32)
const TYRE_STEP := 0.5

var weather: Node
var world: Node            # quest_world.gd (player, ground_y)
var _mm: MultiMesh
var _mi: MultiMeshInstance3D
var _next := 0
var _last := Vector3.INF
var _left := false
var marks := 0

const SHADER_CODE := """
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, shadows_disabled;
// A pressed-snow footprint / tyre mark: darker, smoother snow, soft edges.
global uniform vec4 gta_wet;   // z = snow cover
varying float v_kind;
varying float v_age;
void vertex() {
	v_kind = INSTANCE_CUSTOM.x;
	v_age = INSTANCE_CUSTOM.y;
}
void fragment() {
	vec2 q = UV * 2.0 - 1.0;
	float shape = v_kind < 0.5
		? 1.0 - smoothstep(0.6, 1.0, length(vec2(q.x, q.y * (q.y > 0.0 ? 1.0 : 1.25))))
		: (1.0 - smoothstep(0.7, 1.0, abs(q.x))) * (1.0 - smoothstep(0.85, 1.0, abs(q.y)));
	ALBEDO = vec3(0.05, 0.055, 0.07);
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	ALPHA = shape * 0.9 * gta_wet.z * (1.0 - v_age);
}
"""

func _ready() -> void:
	var sh := Shader.new()
	sh.code = SHADER_CODE
	var mat := ShaderMaterial.new()
	mat.shader = sh
	var q := QuadMesh.new()
	q.size = Vector2(1, 1)
	q.orientation = PlaneMesh.FACE_Y
	q.material = mat
	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_custom_data = true
	_mm.mesh = q
	_mm.instance_count = MAX_MARKS
	_mm.visible_instance_count = 0
	_mi = MultiMeshInstance3D.new()
	_mi.multimesh = _mm
	_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mi.extra_cull_margin = 16384.0
	_mi.name = "Marks"
	add_child(_mi)

func clear() -> void:
	marks = 0
	_next = 0
	_last = Vector3.INF
	if _mm:
		_mm.visible_instance_count = 0

## Lay one mark on the ground at `pos` (feet / contact point), oriented along `fwd`.
func add_mark(pos: Vector3, fwd: Vector3, size: Vector2, kind: int) -> void:
	var f := Vector3(fwd.x, 0.0, fwd.z)
	if f.length() < 1e-3:
		f = Vector3.FORWARD
	f = f.normalized()
	var r := f.cross(Vector3.UP).normalized()
	var b := Basis(r * size.x, Vector3.UP, -f * size.y)
	_mm.set_instance_transform(_next, Transform3D(b, pos + Vector3.UP * 0.015))
	_mm.set_instance_custom_data(_next, Color(float(kind), 0.0, 0.0, 0.0))
	_next = (_next + 1) % MAX_MARKS
	marks = mini(marks + 1, MAX_MARKS)
	_mm.visible_instance_count = marks

func _process(_delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(_delta)
	FrameProbe.add("quest_trails", Time.get_ticks_usec() - t0)

func _process_body(_delta: float) -> void:
	if weather == null or world == null or world.player == null:
		return
	_mi.visible = weather.snow_cover > 0.01
	if weather.snow_cover <= 0.01:
		return
	var p: Vector3 = world.player.global_position
	# feet on the ground: the rig's floor contact, or (scripted walks, physics
	# off) the collision floor right under the feet
	var on_floor: bool = world.player is CharacterBody3D and world.player.is_on_floor()
	if not on_floor and not world.flying:
		var gy: float = world.ground_y(p)
		on_floor = not is_nan(gy) and absf(p.y - gy) < 0.25
		if on_floor:
			p.y = gy
	if not on_floor or world.flying:
		_last = Vector3.INF
		return
	if _last == Vector3.INF:
		_last = p
		return
	var step := p - _last
	step.y = 0.0
	if step.length() < STRIDE:
		return
	var fwd := step.normalized()
	var side := fwd.cross(Vector3.UP).normalized() * (FOOT_SIDE if _left else -FOOT_SIDE)
	_left = not _left
	add_mark(p + side, fwd, FOOT_SIZE, KIND_FOOT)
	_last = p
