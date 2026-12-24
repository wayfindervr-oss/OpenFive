class_name TrafficLamps
extends MultiMeshInstance3D
## The lit lamps of the traffic-light props (one MultiMesh, one draw call):
## per signal head (the prop's traffic_light_<n> bone, exported in
## PopData.lights[i]["lamps"] with its facing) the lens of the head's phase
## now (TrafficLights: red / amber / green), per walk sign (Ped_Walk_Box) the
## walk / don't-walk colour of the crossing along its facing.
##
## The props' textures carry the unlit lenses; the game lights them in code
## (the drawables carry no light attributes or emissive lens geometry for
## them), so the lens layout and colours below are FITTED to the props' head
## mesh (lightblock: 0.5 x 1.3 m, front face ~0.18 m in front of the
## traffic_light bone, three lenses stacked red / amber / green) and to the
## game's look: to check against the junction captures (bar/shots.csv).
## The walk sign's icons (man / hand) are not drawn, only its colour.

## red, amber, green above the bone (m): measured on the 30 m reference row
## (bar/reference/traffic_lights_legion_east_1400: the lit red lens 1.8 px =
## 0.05 m lower than our first guess at 32 px/m, lens pitch 13.1 px = 0.41 m)
const LENS_DZ := [0.37, -0.04, -0.45]
const LENS_R := 0.112   ## lit lens 7.6-8.1 px across at 32 px/m
const FACE := 0.18                     ## bone -> front face along the facing (m)
const WALK_R := 0.1
const WALK_FACE := 0.12
const COLOURS := {
	"red": Color(1.0, 0.0057, 0.0055), "amber": Color(1.0, 0.248, 0.0101), "green": Color(0.0175, 1.0, 0.118),
	"walk": Color(0.9, 0.95, 1.0), "dont_walk": Color(1.0, 0.35, 0.08)}
## over albedo (HDR). With the colours above it gives, against the re-shot 30 m
## burst at 14:00 (bar/reference/traffic_lights_legion_east_burst_1400_*), lens
## cores red (240,29,28) vs (246,29,28), amber (240,193,41) vs (247,195,44),
## green (58,240,152) vs (59,248,152): the tonemapper tops out near 240 here
const GLOW := 2.4
const UPDATE_DT := 0.2

var lights: TrafficLights
var _lamps: Array = []                 ## [light index, bone pos, facing, kind, phase]
var _state: PackedInt32Array = PackedInt32Array()
var _t := 0.0
## set by the host from the game hour (20:00-06:00, the streetlight hours)
var night := false:
	set(v):
		if v != night:
			night = v
			_night_changed = true
var _night_changed := false
## night (the clean 23:00 reference, traffic_lights_legion_east_2300): the core
## keeps its day size and colour (red 255,8,7, 8 px across at 30 m) and a halo
## round it falls from ~180 at the core's rim to ~85 at 2.4x its radius, i.e.
## exp(-(r - core) / 3.4 px) in linear light from 0.45. The disc grows to
## NIGHT_SIZE x the lens and the shader draws core + halo from its radius.
const NIGHT_SIZE := 3.6
const HALO_0 := 0.2           ## halo at the core's rim, over the core (linear, before glow)
const HALO_L := 0.8           ## halo fall-off length, in core radii
## QC_LAMPS_FORCE=red|amber|green: every head in that state (reference comparisons)
var _force := ["red", "amber", "green"].find(OS.get_environment("QC_LAMPS_FORCE"))

## The lamps of `data`'s lights: [[light index, bone pos, facing, kind, phase]]. Plain data (freeway main thread
## 11-12: WorldTrafficLamps makes a cell's list on its loading worker and hands it to setup).
static func lamp_list(data: PopData, p_lights: TrafficLights) -> Array:
	var out: Array = []
	for li in data.lights.size():
		for l in data.lights[li].get("lamps", []):
			var f := PopData.gta(float(l[3]), float(l[4]), float(l[5]))
			f.y = 0.0
			if f.length() < 0.01:
				continue
			f = f.normalized()
			# a head faces the cars coming towards it (they travel along -f): its
			# phase is the one whose approaches run along f
			# (traffic round 11-02 b) at a junction with a junctions.xml template the head shows its own approach's
			# phase (the opposite approach can have another one: Legion's (255.5, -946) north and south)
			var ph := p_lights.phase_for_facing(li, f)
			if ph < 0:
				ph = p_lights.phase_for_axis(li, f)
			out.append([li, PopData.gta(float(l[0]), float(l[1]), float(l[2])), f, int(l[6]), ph])
	return out

## The lens disc, one for every lamp set (freeway main thread 11-12: a mesh was made for each set, i.e. at every 200 m
## cell's swap; the sets do not change it). QC_OLD_LAMP_SWAP=1: one per set, as before.
static var _disc_shared: ArrayMesh

func setup(data: PopData, p_lights: TrafficLights, list: Variant = null) -> void:
	lights = p_lights
	_lamps = list if list is Array else lamp_list(data, p_lights)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true     ## x: core radius over the disc radius
	if WorldTrafficLamps.OLD_LAMP_SWAP:
		mm.mesh = _disc(1.0, 16)
	else:
		if _disc_shared == null:
			_disc_shared = _disc(1.0, 16)
		mm.mesh = _disc_shared
	mm.instance_count = _lamps.size()
	multimesh = mm
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := ShaderMaterial.new()
	mat.shader = _lamp_shader()
	mat.set_shader_parameter("glow", GLOW)
	mat.set_shader_parameter("halo_0", HALO_0)
	mat.set_shader_parameter("halo_l", HALO_L)
	material_override = mat
	_state.resize(_lamps.size())
	_state.fill(-1)
	_pairs_build()
	_refresh()

## One shader for every lamp set (perf round 2: a new Shader per cell compiled again at each 200 m cell
## crossing; part of the lamps' 75-160 ms spikes on the desktop proxy)
static var _lamp_sh: Shader
static func _lamp_shader() -> Shader:
	if _lamp_sh != null:
		return _lamp_sh
	_lamp_sh = Shader.new()
	_lamp_sh.code = """shader_type spatial;
render_mode unshaded, cull_back, shadows_disabled, fog_disabled;
uniform float glow = 3.0;
uniform float halo_0 = 0.2;
uniform float halo_l = 0.9;
varying float rr;
varying float core;
void vertex() {
	rr = length(VERTEX.xy);   // the disc is a fan from its centre: exact along the spokes
	core = INSTANCE_CUSTOM.x;
}
void fragment() {
	float k = rr <= core ? 1.0 : halo_0 * exp(-(rr - core) / (halo_l * core));
	ALBEDO = COLOR.rgb * glow * k;
}
"""
	return _lamp_sh

## A disc in the XY plane facing +Z (no alpha test: cheap on the Quest).
static func _disc(r: float, seg: int) -> ArrayMesh:
	var v := PackedVector3Array()
	for i in seg:
		var a0 := TAU * i / seg
		var a1 := TAU * (i + 1) / seg
		v.append(Vector3.ZERO)
		v.append(Vector3(cos(a1) * r, sin(a1) * r, 0.0))
		v.append(Vector3(cos(a0) * r, sin(a0) * r, 0.0))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m

func _process(dt: float) -> void:
	_t -= dt
	if _t > 0.0:
		return
	# main-thread round 5b (11-11, user OK 11-11): the lamps' refresh waits for a lighter frame under the frame budget,
	# 3 frames at most (a lamp changes colour up to 67 ms later at 45 fps). QC_OLD_LIGHT_BUDGET=1: on its tick.
	var gated := OS.get_environment("QC_OLD_LIGHT_BUDGET") != "1" if _gate < 0 else _gate == 1
	if _gate < 0:
		_gate = 1 if gated else 0
	# freeway main thread (11-12): under lasting pressure the refresh is handed to the frame's end (FrameBudget.slack:
	# run in a frame that has the time, within the same 3 frames). QC_OLD_BUDGET_SLACK=1: asked at its turn, as before.
	# (A job of its own for each lamp set alive, the population's and the world's cell: one name served both, and
	# their asks ran into each other's counts.)
	if _job == &"":
		_job = _job_take()
	if gated and FrameBudget.slack(_job, FrameBudget.LOW, 3, _slack_refresh):
		return
	if gated and not FrameBudget.allow(_job, FrameBudget.LOW, 3):
		return
	_t = UPDATE_DT
	_refresh()
	if gated:
		FrameBudget.done(_job)

const JOB_NAMES: Array[StringName] = [&"lamps.refresh", &"lamps.refresh.2", &"lamps.refresh.3", &"lamps.refresh.4"]
static var _jobs_used := {}
var _job: StringName = &""

static func _job_take() -> StringName:
	if FrameBudget.OLD_SLACK:
		return JOB_NAMES[0]   # (one name for every set, as before)
	for n in JOB_NAMES:
		if not _jobs_used.has(n):
			_jobs_used[n] = true
			return n
	return JOB_NAMES[-1]

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _job != &"" and not FrameBudget.OLD_SLACK:
		_jobs_used.erase(_job)

func _slack_refresh() -> void:
	_t = UPDATE_DT
	var t0 := Time.get_ticks_usec()
	_refresh()
	FrameProbe.add("lamps.refresh", Time.get_ticks_usec() - t0)

var _gate := -1   ## (tests set 0 / 1) the refresh under the frame budget

func lamp_count() -> int:
	return _lamps.size()

## State per lamp: 0 red, 1 amber, 2 green (heads), 3 walk, 4 don't walk.
func lamp_state(i: int) -> int:
	return _state[i]

## Freeway main thread (11-12): the phases asked once. A refresh asked TrafficLights for every lamp's state (a head:
## phase_state; a walk sign: peds_may_cross, which asks phase_state for each of its junction's approaches), 5 times a
## second for every lamp of the cell: 1.2-1.6 ms a refresh on the headset's freeway. The lamps of a junction share
## its two to four phases: the distinct (light, phase) pairs are listed once at setup, with for every lamp the pair
## it shows, or for a walk sign the pairs that decide it (a template junction: the approaches across the crossing,
## all to be at STOP; else its axis phase, to be at GO; the same rule as peds_may_cross). A refresh asks each pair
## once (the lights' time does not move inside a refresh), and when no pair's state has changed since the last
## refresh no lamp can have changed and the lamps are not walked at all. The states and the MultiMesh writes are
## the same. QC_OLD_LAMP_PAIRS=1: every lamp asks, as before.
static var OLD_LAMP_PAIRS := OS.get_environment("QC_OLD_LAMP_PAIRS") == "1"
var _pair_li := PackedInt32Array()
var _pair_ph := PackedInt32Array()
var _pair_st := PackedInt32Array()     ## each pair's state at the last refresh (-1: not asked yet)
var _lamp_pair := PackedInt32Array()   ## a head's pair; a walk sign's first entry in _ped_pairs
var _ped_n := PackedInt32Array()       ## a walk sign's count of pairs (-1: out of the lights' range: may cross)
var _ped_go := PackedByteArray()       ## 1: a walk sign without a template (its one pair at GO)
var _ped_pairs := PackedInt32Array()
var pair_asks := 0                     ## (tests, measurement) phase_state asks of the refreshes
var lamp_walks := 0                    ## (tests, measurement) refreshes that walked the lamps

func _pair_of(index: Dictionary, li: int, ph: int) -> int:
	var k := Vector2i(li, ph)
	if index.has(k):
		return index[k]
	index[k] = _pair_li.size()
	_pair_li.append(li)
	_pair_ph.append(ph)
	_pair_st.append(-1)
	return _pair_li.size() - 1

func _pairs_build() -> void:
	_pair_li.clear()
	_pair_ph.clear()
	_pair_st.clear()
	_ped_pairs.clear()
	_lamp_pair.resize(_lamps.size())
	_ped_n.resize(_lamps.size())
	_ped_go.resize(_lamps.size())
	var index := {}
	for i in _lamps.size():
		var L: Array = _lamps[i]
		var li := int(L[0])
		_ped_n[i] = 0
		_ped_go[i] = 0
		if int(L[3]) == 0:
			_lamp_pair[i] = _pair_of(index, li, int(L[4]))
			continue
		_lamp_pair[i] = _ped_pairs.size()
		if li < 0 or li >= lights._axis0.size():
			_ped_n[i] = -1
		elif li < lights._tpl.size() and lights._tpl[li] != null:
			var ax := Vector3((L[2] as Vector3).x, 0.0, (L[2] as Vector3).z).normalized()
			for d in lights._tpl[li]["dirs"]:
				if absf((d[0] as Vector3).dot(ax)) < 0.7071:
					_ped_pairs.append(_pair_of(index, li, int(d[1])))
					_ped_n[i] += 1
		else:
			_ped_pairs.append(_pair_of(index, li, lights.phase_for_axis(li, L[2])))
			_ped_n[i] = 1
			_ped_go[i] = 1

func _refresh() -> void:
	if lights == null or multimesh == null:
		return
	var by_pair := not OLD_LAMP_PAIRS and _lamp_pair.size() == _lamps.size()
	if by_pair:
		var changed := false
		for k in _pair_li.size():
			var ps := lights.phase_state(_pair_li[k], _pair_ph[k])
			if ps != _pair_st[k]:
				_pair_st[k] = ps
				changed = true
		pair_asks += _pair_li.size()
		if not changed and not _night_changed:
			return
	lamp_walks += 1
	for i in _lamps.size():
		var L: Array = _lamps[i]
		var st := 0
		if by_pair:
			if int(L[3]) == 0:
				match _pair_st[_lamp_pair[i]]:
					TrafficLights.GO: st = 2
					TrafficLights.AMBER_LIGHT: st = 1
					_: st = 0
				if _force >= 0:
					st = _force
			else:
				var may := true
				var n := _ped_n[i]
				if n > 0 and _ped_go[i] == 1:
					may = _pair_st[_ped_pairs[_lamp_pair[i]]] == TrafficLights.GO
				elif n > 0:
					for q in n:
						if _pair_st[_ped_pairs[_lamp_pair[i] + q]] != TrafficLights.STOP:
							may = false
							break
				st = 3 if may else 4
		elif int(L[3]) == 0:
			match lights.phase_state(int(L[0]), int(L[4])):
				TrafficLights.GO: st = 2
				TrafficLights.AMBER_LIGHT: st = 1
				_: st = 0
			if _force >= 0:
				st = _force   # QC_LAMPS_FORCE: compare against a reference frame's phase
		else:
			st = 3 if lights.peds_may_cross(int(L[0]), L[2]) else 4
		if st == _state[i] and not _night_changed:
			continue
		_state[i] = st
		var f: Vector3 = L[2]
		var basis := Basis(f.cross(Vector3.UP).normalized() * -1.0, Vector3.UP, f)
		var p: Vector3 = L[1]
		var col: Color
		var r := LENS_R
		if st <= 2:
			p += f * FACE + Vector3.UP * float(LENS_DZ[st])
			col = COLOURS[["red", "amber", "green"][st]]
		else:
			p += f * WALK_FACE
			r = WALK_R
			col = COLOURS["walk" if st == 3 else "dont_walk"]
		var core := 1.0
		if night:
			r *= NIGHT_SIZE
			core = 1.0 / NIGHT_SIZE
		multimesh.set_instance_transform(i, Transform3D(basis.scaled(Vector3(r, r, r)), p))
		multimesh.set_instance_custom_data(i, Color(core, 0.0, 0.0, 0.0))
		multimesh.set_instance_color(i, col)
	_night_changed = false
