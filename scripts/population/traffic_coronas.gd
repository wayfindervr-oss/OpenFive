class_name TrafficCoronas
extends MultiMeshInstance3D
## The coronas of the ambient cars' head and tail lights when their lights are
## on (night): one camera-facing additive sprite per lamp, one draw call for
## all of traffic. Positions: the models' headlight_l/r and taillight_l/r bones.
## Strength by distance from visualsettings.dat car.coronas.*: MainFadeRatio
## (0.25) up to BeginStart (50 m), rising to full at BeginEnd (300 m), cut off
## over CutoffStart..CutoffEnd (290..300 m): our reading of the names (the
## curve itself is game code). Sizes and colours FITTED to the night street
## reference (traffic_legion_square_2300_street).

const MAIN_FADE := 0.25
const BEGIN_START := 50.0
const BEGIN_END := 300.0
const CUTOFF_START := 290.0
const CUTOFF_END := 300.0
const HEAD := Color(1.0, 0.93, 0.8)
const TAIL := Color(1.0, 0.06, 0.03)
const SIZE_HEAD := 3.0    ## sprite half-size (m) at full strength (the reference's glare: ~12 px radius at ~150 m)
const SIZE_TAIL := 1.6
## night lights round 1 (user 10-23: the lamps "look like bulbs"): each lamp's corona from its model's carcols
## headLightCorona / tailLightCorona (vehicle_lights.json): size (m) near -> size_far, intensity near -> intensity_far,
## over car.coronas.BeginStart .. BeginEnd (INFERRED: the same 50 -> 300 m ramp as the strength), the size x
## misc.coronas.sizeScaleGlobal 0.75 as the map's coronas. The near size is 0.1 m on the head lamps and 0 on most tail
## lamps (no corona: the lamp's own emissive), where the round-16 fit drew 0.5-1 m discs. Without the json, the round-16
## sizes. CORONA_I_K: GTA corona intensity -> this sprite's strength, FITTED so the far glare at 150 m keeps the round-16
## brightness (default head lamp: intensity 3.4 there)
const CORONA_SIZE_SCALE := 0.75
const CORONA_I_K := 0.3
var _coronas := {}        ## model name -> [head corona, tail corona] (Dictionary, {} where unknown)
const MAX := 128
## night lights round 1: the nearest traffic cars with their lights on light the road with their head lamps
## (VehicleHeadlight, player = false: the model's carcols headLight x the global multipliers), each holding one of the
## map's real spot slots (QuestLights.MAX_HEADLIGHT_SPOTS caps the head lights' share). INFERRED count and reach: the
## game lights nearby cars' lamps (its own count is game code)
const TRAFFIC_HEADLIGHTS := 4   # night lights round 2: 2 -> 4 (the map lit by VehicleLightField; the spot slots stay MAX_HEADLIGHT_SPOTS)
const HEADLIGHT_REACH := 45.0
const VehicleHeadlight := preload("res://scripts/vehicles/vehicle_headlight.gd")
var _heads: Array = []

var traffic: TrafficPopulation
## cars drawn as traffic besides traffic.agents' (scripts/capture/tail_lights_capture.gd)
var extra: Array[GtaVehicle] = []

func _cars() -> Array:
	var out: Array = []
	if traffic != null:
		for ag in traffic.agents:
			out.append(ag.car)
	for c in extra:
		if is_instance_valid(c):
			out.append(c)
	return out
var _offsets := {}        ## GtaVehicle -> [[local pos, is_head]]

func _ready() -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	var q := QuadMesh.new()
	q.size = Vector2(2.0, 2.0)
	mm.mesh = q
	mm.instance_count = MAX
	mm.visible_instance_count = 0
	multimesh = mm
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := ShaderMaterial.new()
	mat.shader = _corona_shader()
	material_override = mat
	# the instances are placed in world space: no culling by this node's own AABB
	custom_aabb = AABB(Vector3(-1e5, -1e5, -1e5), Vector3(2e5, 2e5, 2e5))

## One shader for every traffic manager's coronas (perf round 2: compiled again at each population rebuild)
static var _corona_sh: Shader
static func _corona_shader() -> Shader:
	if _corona_sh != null:
		return _corona_sh
	_corona_sh = Shader.new()
	_corona_sh.code = """shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
varying vec4 col;
void vertex() {
	col = COLOR;
	// billboard: the quad in view space around the instance origin, scaled by the instance basis
	vec3 c = (MODELVIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	float s = length(MODEL_MATRIX[0].xyz);
	// pulled 0.3 m towards the camera so the lamp glass does not hide it
	c += normalize(-c) * 0.3;
	VERTEX = c + vec3(VERTEX.xy * s, 0.0);
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}
uniform sampler2D corona_tex : source_color, filter_linear_mipmap;
uniform bool use_tex = false;
uniform float corona_pow = 1.8;
uniform float corona_k = 2.0;         // QuestLights CORONA_K: GTA corona intensity -> the map coronas' output
uniform float corona_scale = 0.5;     // misc.coronas.intensityScaleGlobal
global uniform vec4 gta_sprite_params;   // y: the timecycle's sprite brightness x the pre-exposure
void fragment() {
	float r = length(UV - 0.5) * 2.0;
	if (use_tex) {
		// tail-light coronas (10-31): drawn as the map's coronas are (quest_light_sprite): the game's own corona texture
		// (graphics.ytd "corona"), its sharp core and soft tail at the map's falloff power (QuestLights CORONA_POW),
		// windowed to zero at the rim; col.a is the GTA intensity (carcols intensity x the distance strength), on the
		// map coronas' scale and peak cap
		float g = pow(texture(corona_tex, UV).r, corona_pow) * (1.0 - smoothstep(0.55, 1.0, r));
		float k = min(col.a * corona_scale * corona_k * gta_sprite_params.y * 0.05, 6.0);
		ALBEDO = col.rgb * g * k;
	} else {
		float a = clamp(1.0 - r, 0.0, 1.0);
		a = a * a;
		ALBEDO = col.rgb * col.a * a * 4.0;
	}
}
"""
	return _corona_sh

func _corona(car: GtaVehicle, head: bool) -> Dictionary:
	var m := car.model_name
	if not _coronas.has(m):
		_coronas[m] = [VehicleHeadlight.light_member(m, "headLightCorona"), VehicleHeadlight.light_member(m, "tailLightCorona")]
	return _coronas[m][0 if head else 1]

func _lamps(car: GtaVehicle) -> Array:
	if _offsets.has(car):
		return _offsets[car]
	var out := []
	for n in ["headlight_l", "headlight_r", "taillight_l", "taillight_r"]:
		if car.model.bone_index(n) >= 0:
			out.append([car.model.bone_position(n), n.begins_with("head")])
	_offsets[car] = out
	return out

static func strength(d: float) -> float:
	if d >= CUTOFF_END:
		return 0.0
	var s := MAIN_FADE if d <= BEGIN_START else lerpf(MAIN_FADE, 1.0, clampf((d - BEGIN_START) / (BEGIN_END - BEGIN_START), 0.0, 1.0))
	if d > CUTOFF_START:
		s *= 1.0 - (d - CUTOFF_START) / (CUTOFF_END - CUTOFF_START)
	return s

## Tail-light coronas (10-31, user: "far away cars ... rear tail light less orby", "even closer they are still pretty
## orb-y"). The data's corona size (carcols size / size_far x misc.coronas.sizeScaleGlobal) is the corona's width, as the
## map's coronas take it (quest_light_sprite: lodlight / HD corona size x 0.75 = the sprite's diameter, fitted to the
## night references); this quad is 2 units across, so the data sizes were drawn at twice that width: x 0.5 now. The
## glow's profile is the game's corona texture (env.texture("corona")) instead of our (1 - r)^2 disc: the same peak, a
## tight core and a faint tail. The data-less fallback sizes (SIZE_HEAD / SIZE_TAIL, fitted half-sizes) unchanged.
## QC_TC_ORB=1: as before (both).
static var _orb := OS.get_environment("QC_TC_ORB") == "1"
var _data_size_k := 1.0 if _orb else 0.5
var _tex_set := false
var _tex_tries := 0
var _tex_on := false   ## the game's texture bound: col.a carries the GTA intensity (no CORONA_I_K, fitted to the old disc)

func _bind_texture() -> void:
	_tex_set = true
	if _orb:
		return
	var ql := get_tree().get_first_node_in_group(&"quest_lights")
	var env: Variant = ql.get("env") if ql != null and "env" in ql else null
	var ct: Texture2D = (env as Object).call("texture", "corona") if env != null and (env as Object).has_method("texture") else null
	if ct == null:
		_tex_tries += 1
		_tex_set = _tex_tries > 600   # (the environment not up yet: tried again next frame, for ~10 s)
		return
	var mat := material_override as ShaderMaterial
	mat.set_shader_parameter("corona_tex", ct)
	mat.set_shader_parameter("use_tex", true)
	_tex_on = true
	if ql != null and "CORONA_POW" in ql:
		mat.set_shader_parameter("corona_pow", float(ql.get("CORONA_POW")))
	if ql != null and "CORONA_K" in ql:
		mat.set_shader_parameter("corona_k", float(ql.get("CORONA_K")))

func _process(_dt: float) -> void:
	if (traffic == null and extra.is_empty()) or multimesh == null:
		return
	if not _tex_set:
		_bind_texture()
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var cp := cam.global_position
	var n := 0
	for car: GtaVehicle in _cars():
		if car == null or not car.lights or not car.visible:
			continue
		var d := car.global_position.distance_to(cp)
		var st := strength(d)
		if st <= 0.0:
			continue
		var xf := car.global_transform
		var fwd := -xf.basis.z.normalized()
		for L in _lamps(car):
			if n >= MAX:
				break
			var head: bool = L[1]
			var p: Vector3 = xf * (L[0] as Vector3)
			# a lamp shows its corona towards where it points (heads forward, tails back)
			var facing := (fwd if head else -fwd).dot((cp - p).normalized())
			var s2 := st * clampf(facing * 2.0, 0.0, 1.0)
			if s2 <= 0.01:
				continue
			var c: Color = HEAD if head else TAIL
			var sz: float
			var cd: Dictionary = _corona(car, head)
			if not cd.is_empty():
				var t := clampf((d - BEGIN_START) / (BEGIN_END - BEGIN_START), 0.0, 1.0)
				sz = lerpf(float(cd.get("size", 0.0)), float(cd.get("size_far", 0.0)), t) * CORONA_SIZE_SCALE * _data_size_k
				var ci := lerpf(float(cd.get("intensity", 0.0)), float(cd.get("intensity_far", 0.0)), t)
				if sz <= 0.005 or ci <= 0.0:
					continue
				c.a = s2 * ci * (CORONA_I_K if not _tex_on else 1.0)
				var cc: Array = cd.get("color", [])
				if head and cc.size() == 3:
					c = Color(float(cc[0]), float(cc[1]), float(cc[2]), c.a)
			else:
				# near lamps get smaller glares (FITTED: the full size is the far-street glare)
				sz = (SIZE_HEAD if head else SIZE_TAIL) * (0.6 + 0.4 * s2) * clampf(d / 150.0, 0.2, 1.0)
				c.a = s2
			multimesh.set_instance_transform(n, Transform3D(Basis().scaled(Vector3(sz, sz, sz)), p))
			multimesh.set_instance_color(n, c)
			n += 1
	multimesh.visible_instance_count = n
	_update_headlights(cp)

func _update_headlights(cp: Vector3) -> void:
	if OS.get_environment("QC_TRAFFIC_HEADLIGHTS") == "0":
		return
	while _heads.size() < TRAFFIC_HEADLIGHTS:
		var h: RefCounted = VehicleHeadlight.new()
		h.set("player", false)
		_heads.append(h)
	# keep each lamp on its car while it stays lit and within reach (no rebuild churn), fill the free ones nearest first
	var taken := {}
	for h in _heads:
		var c: GtaVehicle = h.get("vehicle")
		if c != null and is_instance_valid(c) and c.lights and c.visible and c.global_position.distance_to(cp) < HEADLIGHT_REACH * 1.15:
			taken[c] = true
		else:
			h.call("update", null)
	var cand := []
	for car: GtaVehicle in _cars():
		if car == null or not car.lights or not car.visible or taken.has(car):
			continue
		var d := car.global_position.distance_to(cp)
		if d < HEADLIGHT_REACH:
			cand.append([d, car])
	cand.sort_custom(func(a, b): return a[0] < b[0])
	var ci := 0
	for h in _heads:
		if h.get("vehicle") == null and ci < cand.size():
			h.call("update", cand[ci][1])
			ci += 1
		elif h.get("vehicle") != null:
			h.call("update", h.get("vehicle"))

func _exit_tree() -> void:
	for h in _heads:
		h.call("update", null)
	_heads.clear()
