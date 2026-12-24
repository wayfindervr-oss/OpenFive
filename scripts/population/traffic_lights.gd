class_name TrafficLights
extends RefCounted
## Traffic-light junctions of an area (PopData.lights): the stop nodes of a
## junction (YND special 15) are split into two phases by approach axis at
## export; the phases alternate green -> amber -> all red.
##
## The cycle timings are game code, not data (no data file carries them).
## MEASURED on the 90 s burst at Legion's east heads (bar/reference/
## traffic_lights_legion_east_burst_1400_*, one frame a game second, game timer
## logged): this approach green 7.2 s, amber 2.7 s, red 23.0 s, cycle 32.9 s
## (two cycles, +-0.9 s at the frame spacing). With a 1 s all-red, the cross
## phase's green is the rest: 32.9 - 7.2 - 2 x 2.7 - 2 x 1 = 18.3 s. The observed
## approach is the only one with stop nodes there. The side-road burst
## (traffic_lights_side_burst_1400, junction 931 at 398,-1048: a one-lane-each-way
## street crossing a two-lane one) shows the minor road's heads with the same
## short green (7.5 s, amber 2.2 s) and a red of 47 s or more: so the short green
## goes to the approach axis with fewer lanes in (a junction with stops on one axis
## only: that axis), FITTED to these two junctions. The major road's green at the
## side junction is longer than 18.3 s (>= 40 s if two phases); not modelled yet. Each junction gets a fixed offset from its
## node index so neighbouring junctions are not in step. Peds cross a road while
## the phase whose traffic runs parallel to them is green (not on amber).

const GREEN := [7.2, 18.3]   ## per phase
const AMBER := 2.7
const ALL_RED := 1.0
const CYCLE := 7.2 + 18.3 + 2.0 * (AMBER + ALL_RED)

enum { GO, AMBER_LIGHT, STOP }

var data: PopData
var time := 0.0
var _axis0: Array = []   ## per light: phase-0 approach axis (unit, horizontal)
var _offset: PackedFloat32Array = PackedFloat32Array()
var _short: PackedByteArray = PackedByteArray()   ## per light: the phase with the short green
## (traffic round 11-02 b) per light: its junction's template (junctions.xml: PopData.junc_tpl) or null:
## {"starts": phase start times, "durs", "cycle", "phase_of": stop node -> phase, "dirs": [[approach dir, phase]]}
var _tpl: Array = []
var templates_used := 0

func setup(p_data: PopData) -> TrafficLights:
	data = p_data
	_add_lights(0)
	return self

## The same lights over a PopData that grew (PopData.with_tiles: the old lights keep their indices),
## for the new data; built on the worker thread next to the data, swapped in by Population.
func extended(p_data: PopData) -> TrafficLights:
	var t := TrafficLights.new()
	t.data = p_data
	t.time = time
	t.use_clock = use_clock
	t._axis0 = _axis0.duplicate()
	t._offset = _offset
	t._short = _short
	t._tpl = _tpl.duplicate()
	t.templates_used = templates_used
	t._add_lights(_axis0.size())
	return t

func _add_lights(from: int) -> void:
	if from >= data.lights.size():
		return
	var lanes_in := {}
	for l in data.lane_to.size():
		lanes_in[data.lane_to[l]] = int(lanes_in.get(data.lane_to[l], 0)) + 1
	for li in range(from, data.lights.size()):
		var Ls: Dictionary = data.lights[li]
		var n := [0, 0]
		var stops_of := [0, 0]
		for k in Ls["stops"].size():
			var ph := mini(int(Ls["phase"][k]), 1)
			stops_of[ph] += 1
			n[ph] += int(lanes_in.get(int(Ls["stops"][k]), 0))
		_short.append(1 if stops_of[0] > 0 and stops_of[1] > 0 and n[1] < n[0] else 0)
	for li in range(from, data.lights.size()):
		var L: Dictionary = data.lights[li]
		var j := data.node_pos[int(L["junction"])]
		var ax := Vector3.ZERO
		var stops: Array = L["stops"]
		for k in stops.size():
			if int(L["phase"][k]) != 0:
				continue
			var d := j - data.node_pos[int(stops[k])]
			d.y = 0.0
			d = d.normalized()
			# approaches from opposite sides share the axis
			if ax != Vector3.ZERO and ax.dot(d) < 0.0:
				d = -d
			ax += d
		_axis0.append(ax.normalized() if ax.length() > 0.01 else Vector3.FORWARD)
		# lamps.json lights carry a stable "id" (their node index changes with the subset loaded)
		_offset.append(fmod(float(int(L.get("id", L["junction"])) * 7919 % 1000) / 1000.0 * CYCLE, CYCLE))
		_tpl.append(_template_of(L))
		if _tpl[-1] != null:
			templates_used += 1

## (traffic round 11-02 b) The game's own plan for this light's junction (data/levels/gta5/junctions.xml through the
## junctions sidecar: PopData.junc_tpl), or null. Every entrance (an approach's light stop node) has a phase; the
## phases run in turn, each for its fDuration: green for the duration less AMBER, then AMBER, then ALL_RED with every
## head red. FITTED to the Legion burst: that row's heads are entrance 464:127 of the 3-phase template at (255.5,
## -946), 3 x (10 + 1) = 33.0 s against the measured cycle 32.6-32.9 s, green 7.3 (10 - 2.7), red 23 (two other
## phases + all-reds). A stop node of the light that is not an entrance takes the phase of the entrance whose approach
## runs the same way (within ~30 deg), else the nearest entrance's.
func _template_of(L: Dictionary) -> Variant:
	if PopData.OLD_TEMPLATES or data.junc_tpl.is_empty():
		return null
	var jn := int(L["junction"])
	var tp: Variant = data.junc_tpl.get(jn)
	if tp == null:
		for s in L["stops"]:
			var st: Variant = data.stop_tpl.get(int(s))
			if st != null:
				jn = int(st[0])
				tp = data.junc_tpl.get(jn)
				break
	if tp == null:
		return null
	var durs: PackedFloat32Array = tp["durs"]
	if durs.is_empty():
		return null
	var starts := PackedFloat32Array()
	var t := 0.0
	for d in durs:
		starts.append(t)
		t += d + (ALL_RED if d > 0.0 else 0.0)
	if t <= 0.0:
		return null
	var jp := data.node_pos[jn]
	var dirs: Array = []
	for e in tp["ent"]:
		var ep: Vector3 = data.node_pos[int(e[0])] if int(e[0]) >= 0 else e[1]
		var d := jp - ep
		d.y = 0.0
		dirs.append([d.normalized() if d.length() > 0.1 else Vector3.ZERO, int(e[2]), ep])
	var phase_of := {}
	for s in L["stops"]:
		var sn := int(s)
		var st: Variant = data.stop_tpl.get(sn)
		if st != null and int(st[0]) == jn:
			phase_of[sn] = int(tp["ent"][int(st[1])][2])
			continue
		var ds := jp - data.node_pos[sn]
		ds.y = 0.0
		ds = ds.normalized()
		var best := -1
		var bs := -INF
		for k in dirs.size():
			var sc: float = (dirs[k][0] as Vector3).dot(ds) * 10.0 - (dirs[k][2] as Vector3).distance_to(data.node_pos[sn]) * 0.1
			if sc > bs:
				bs = sc
				best = k
		if best >= 0:
			phase_of[sn] = int(dirs[best][1])
	return {"starts": starts, "durs": durs, "cycle": t, "offset": float(tp["offset"]), "phase_of": phase_of, "dirs": dirs}

## use_clock: the phases follow the engine's monotonic clock instead of the
## advanced time, so every TrafficLights of an area agrees (the world's lamps
## and the population's cars, created at different moments). Tests leave it off
## and advance the time themselves.
var use_clock := false

func advance(dt: float) -> void:
	if use_clock:
		time = Time.get_ticks_usec() / 1e6
	else:
		time += dt

## State of one phase of light li now.
func phase_state(li: int, phase: int, ahead: float = 0.0) -> int:
	if li < _tpl.size() and _tpl[li] != null:
		var tp: Dictionary = _tpl[li]
		var durs: PackedFloat32Array = tp["durs"]
		if phase < 0 or phase >= durs.size():
			return STOP
		var tt0 := fposmod(time + ahead + _offset[li] + float(tp["offset"]) - (tp["starts"] as PackedFloat32Array)[phase], float(tp["cycle"]))
		var dur := durs[phase]
		if tt0 < dur - AMBER:
			return GO
		if tt0 < dur:
			return AMBER_LIGHT
		return STOP
	var t := fposmod(time + ahead + _offset[li], CYCLE)
	# role 0: the short-green phase, which runs first
	if li < _short.size() and _short[li] == 1:
		phase = 1 - mini(phase, 1)
	# phase 0 runs from 0, phase 1 from the end of phase 0's green + amber + all-red
	var start := 0.0 if phase == 0 else float(GREEN[0]) + AMBER + ALL_RED
	var tt := t - start
	if tt < 0.0:
		tt += CYCLE
	var g: float = GREEN[mini(phase, 1)]
	if tt < g:
		return GO
	if tt < g + AMBER:
		return AMBER_LIGHT
	return STOP

## State for a car at a stop node (GO when the node is not a light stop).
func stop_state(node: int) -> int:
	var s = data.light_of_stop.get(node)
	if s == null:
		return GO
	return phase_state(int(s[0]), _stop_phase(node, s))

## The phase of a light's stop node: its template entrance's, else the axis phase.
func _stop_phase(node: int, s: Array) -> int:
	var li := int(s[0])
	if li < _tpl.size() and _tpl[li] != null:
		return int((_tpl[li]["phase_of"] as Dictionary).get(node, -1))
	return int(s[1])

## The template's phase of light li for a head facing `f` (the cars it faces travel along -f), -1 without a template.
func phase_for_facing(li: int, f: Vector3) -> int:
	if li < 0 or li >= _tpl.size() or _tpl[li] == null:
		return -1
	var best := -1
	var bs := -INF
	for d in _tpl[li]["dirs"]:
		var sc := -(d[0] as Vector3).dot(Vector3(f.x, 0.0, f.z).normalized())
		if sc > bs:
			bs = sc
			best = int(d[1])
	return best

## Seconds until the phase turns green again (0 when green).
func until_green(node: int) -> float:
	var s = data.light_of_stop.get(node)
	if s == null:
		return 0.0
	for k in 160:
		var t := k * 0.5
		var save := time
		time += t
		var st := phase_state(int(s[0]), _stop_phase(node, s))
		time = save
		if st == GO:
			return t
	return CYCLE

## (traffic round 11-04 l) Seconds of green left at a stop node (0 when not green; `max_s` when longer), in 0.25 s steps.
func green_left(node: int, max_s: float = 30.0) -> float:
	var s = data.light_of_stop.get(node)
	if s == null:
		return max_s
	var li := int(s[0])
	var ph := _stop_phase(node, s)
	var t := 0.0
	# (main-thread round 2: asked `t` s ahead through phase_state's own argument; it set `time` ahead and back before,
	# which the traffic's drive step, now beside the main thread, must not do under the lamps' and the peds' reads)
	while t < max_s:
		if phase_state(li, ph, t) != GO:
			break
		t += 0.25
	return minf(t, max_s)

## The phase whose approaches run along `axis` (either way) at light li.
func phase_for_axis(li: int, axis: Vector3) -> int:
	if li < 0 or li >= _axis0.size():
		return 0
	var a: Vector3 = _axis0[li]
	var ax := Vector3(axis.x, 0.0, axis.z).normalized()
	return 0 if absf(ax.dot(a)) > 0.7071 else 1

func peds_may_cross(li: int, axis: Vector3) -> bool:
	if li < 0 or li >= _axis0.size():
		return true
	if li < _tpl.size() and _tpl[li] != null:
		# (a template junction: while every approach running across the crossing is red. INFERRED: the game's peds
		# cross with the traffic beside them stopped)
		var ax := Vector3(axis.x, 0.0, axis.z).normalized()
		for d in _tpl[li]["dirs"]:
			if absf((d[0] as Vector3).dot(ax)) < 0.7071 and phase_state(li, int(d[1])) != STOP:
				return false
		return true
	return phase_state(li, phase_for_axis(li, axis)) == GO

func states_summary() -> Dictionary:
	var c := {"go": 0, "amber": 0, "stop": 0}
	for li in data.lights.size():
		match phase_state(li, 0):
			GO: c["go"] += 1
			AMBER_LIGHT: c["amber"] += 1
			_: c["stop"] += 1
	return c
