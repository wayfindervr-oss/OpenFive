class_name PlayerSwim
extends RefCounted
## The player in water (water round 10-27; before it the rig had no swim state: in the sea it walked on the seabed
## while there was collision and fell for ever where there was none, the 10-26 headset session at the Zancudo river
## mouth). Owned by Player (scripts/player/player.gd), which hands it each physics step first.
##
## * The water surface is the pack's water.xml quads (QuestWorld.water_height_at: the sea, the Alamo Sea, lakes and
##   rivers); where none covers a point there is no water.
## * In: walking in until the water at the feet is SWIM_START_DEPTH deep (the eyes EYE_ABOVE_SURFACE over it at the
##   surface), or falling / jumping in (under water first: the fall is braked by WATER_DRAG, then the body rises).
## * Surface: the eyes held EYE_ABOVE_SURFACE over the surface; the stick swims head-relative at the game's swim speeds
##   (the movers of swimming@first_person@ walk_fwd_0_loop, swimming@first_person@swimming run / sprint: 1.57 / 3.01 /
##   4.91 m/s), sprint with the sprint input (grip). The jump input dives (swimming@base dive_under's mover).
## * Under: the stick swims along the view (pitch included: look down to go deeper, up to come up) at the dive speeds
##   (dive_glide / first_person@diving dive_run / swimming@swim dive_sprint: 1.06 / 3.88 / 5.48 m/s); with no input the
##   body drifts up at IDLE_RISE (INFERRED); the head reaching the surface is surfacing.
## * Out: the floor under the feet shallower than SWIM_STOP_DEPTH stands the player up (walking out on a beach or a
##   ramp); a ledge up to CLIMB_OUT_MAX over the surface ahead is climbed with swimming@swim swimclimbup_40 / _80.
## * Breath: under water (the eyes below the surface) the air runs down over max_air_s() (the character's
##   LUNG_CAPACITY stat, SP<n>_LUNG_CAPACITY 0..100: BREATH_MIN_S .. BREATH_MAX_S, INFERRED); empty, the player drowns
##   (DROWN_HP_S of health a second, INFERRED); at the surface it refills at AIR_REFILL. The radar shows it as the
##   minimap movie's air bar (GfxRadar.air: SET_AIR_BAR / HIDE_AIR_BAR) while it is not full.
## VR: the view moves with the swim the player steers (no forced pitch or roll, no bob); the body plays the game's
## first-person swim clips under the eyes with the head and hands on the headset and controllers (VrBody's IK).

enum State { NONE, SURFACE, UNDER, CLIMB }

const DICT_FP := "swimming@first_person@"
const DICT_FP_SWIM := "swimming@first_person@swimming"
const DICT_FP_DIVE := "swimming@first_person@diving"
const DICT_SWIM := "swimming@swim"
const DICT_BASE := "swimming@base"

## m/s when the clips are not exported (their movers in the 10-27 export)
const SPEED_FALLBACK := {"walk": 1.57, "run": 3.01, "sprint": 4.91, "glide": 1.06, "dive": 3.88, "dive_sprint": 5.48}
## the clip (dict, name) whose mover gives each speed
const SPEED_CLIPS := {"walk": [DICT_FP, "walk_fwd_0_loop"], "run": [DICT_FP_SWIM, "run"], "sprint": [DICT_FP_SWIM, "sprint"],
	"glide": [DICT_SWIM, "dive_glide"], "dive": [DICT_FP_DIVE, "dive_run"], "dive_sprint": [DICT_SWIM, "dive_sprint"]}

const EYE_HEIGHT := 1.65                 ## Player.EYE_HEIGHT (the rig's eyes over its feet)
## m: the eyes over the surface while surface-swimming (VR-forced: the game's ped root sits taskdata.meta
## SurfaceSwimmingDepthOffset 0.9 m under the surface with its third-person camera above; in VR the view is the eyes)
const EYE_ABOVE_SURFACE := 0.12
const SWIM_START_DEPTH := 1.5            ## m of water over the feet: swimming (INFERRED: chest deep)
const SWIM_STOP_DEPTH := 1.35            ## m: shallower floor under a swimmer stands it up (INFERRED, hysteresis)
const IDLE_RISE := 0.4                   ## m/s: an idle diver drifts up (INFERRED)
const WATER_DRAG := 3.0                  ## 1/s: how fast the velocity follows the stroke in water (INFERRED)
const SURFACE_PULL := 4.0                ## 1/s: the surface swimmer's height follows the surface (waves) (INFERRED)
const BREATH_MIN_S := 10.0               ## s of air at a LUNG_CAPACITY stat of 0 (INFERRED; tools/gta5_capture/SwimCapture)
const BREATH_MAX_S := 50.0               ## s at 100 (INFERRED; SET_PED_MAX_TIME_UNDERWATER's documented maximum)
const AIR_REFILL := 0.25                 ## of the full air a second at the surface (INFERRED)
const DROWN_HP_S := 15.0                 ## health a second once the air is out (100..200 scale: ~7 s; INFERRED)
const CLIMB_OUT_MAX := 1.0               ## m over the surface: a ledge up to here is climbed out onto
const CLIMB_PROBE := 0.9                 ## m ahead of the eyes the ledge probe looks

## PlayerHealth.GROUP / GfxRadar.GROUP (by name: this class loads without the UI and combat classes)
const HEALTH_GROUP := &"qc_player_health"
const RADAR_GROUP := &"qc_radar"

var state := State.NONE
## air left, 0..1
var air := 1.0
## the character's lung capacity stat, 0..100 (lung_stat_from)
var lung_stat := 0.0
## the surface height at the rig the last step (NAN: no water)
var water_y := NAN
## for tests and captures: Callable(Vector3) -> float replacing QuestWorld.water_height_at
var water_fn := Callable()
var dive_queued := false
var drowned_s := 0.0                     ## s spent without air (diagnostics)
var _qw: Node = null
var _t := 0.0                            ## clip clock
var _dive_t := -1.0                      ## >= 0 while the dive clip runs
var _dive_yaw := 0.0
var _climb := {}
var _ceil_t := 0.0
## s a rising diver may be held against a ceiling under the surface before it is put on top of it
const UNDER_CEILING_S := 1.0
var _snap_saved := -1.0
var _speeds := {}
var _health: Node = null
var _radar: Node = null

func active() -> bool:
	return state != State.NONE

func under() -> bool:
	return state == State.UNDER

## m/s of a swim gait (SPEED_CLIPS' mover, else SPEED_FALLBACK).
func speed(gait: String) -> float:
	if _speeds.has(gait):
		return _speeds[gait]
	var v: float = SPEED_FALLBACK[gait]
	var c: Array = SPEED_CLIPS[gait]
	if ClipDicts.has_clip(c[0], c[1]):
		var l := ClipDicts.clip_length(c[0], c[1])
		var d := ClipDicts.mover(c[0], c[1], l).origin - ClipDicts.mover(c[0], c[1], 0.0).origin
		var h := Vector2(d.x, d.z).length()
		if l > 0.0 and h > 0.1:
			v = h / l
	_speeds[gait] = v
	return v

## Seconds of air from full at the lung capacity stat.
func max_air_s() -> float:
	return lerpf(BREATH_MIN_S, BREATH_MAX_S, clampf(lung_stat, 0.0, 100.0) / 100.0)

## The Lung Capacity stat of the playing character from the scripts' stats (ScriptHost.stats), when there.
func lung_stat_from(host: Object, character: String) -> void:
	if host == null or not ("stats" in host):
		return
	var sp: int = {"player_zero": 0, "player_one": 1, "player_two": 2}.get(character, 0)
	var key := _wrap32(_joaat("SP%d_LUNG_CAPACITY" % sp))
	var st: Dictionary = host.get("stats")
	if st.has(key) or st.has(key & 0xFFFFFFFF):
		lung_stat = float(st.get(key, st.get(key & 0xFFFFFFFF, 0)))

## (YscVm's joaat / wrap32, here so this class loads without the script VM: VehicleDriver uses its constants in
## headless tests that have no autoloads)
static func _joaat(s: String) -> int:
	var h := 0
	for byte in s.to_lower().to_utf8_buffer():
		h = (h + byte) & 0xFFFFFFFF
		h = (h + (h << 10)) & 0xFFFFFFFF
		h ^= h >> 6
	h = (h + (h << 3)) & 0xFFFFFFFF
	h ^= h >> 11
	h = (h + (h << 15)) & 0xFFFFFFFF
	return h

static func _wrap32(v: int) -> int:
	return ((v + 0x80000000) & 0xFFFFFFFF) - 0x80000000

func water_height(p: Node3D, at: Vector3) -> float:
	if water_fn.is_valid():
		return float(water_fn.call(at))
	if _qw == null or not is_instance_valid(_qw):
		_qw = p.get_tree().root.find_child("QuestWorld", true, false) if p.is_inside_tree() else null
		if _qw == null or not _qw.has_method("water_height_at"):
			_qw = null
			return NAN
	return float(_qw.water_height_at(at))

## One physics step. True when the swim moved the rig (Player skips its on-foot step).
func step(p: CharacterBody3D, delta: float, input: Vector2, sprint: bool) -> bool:
	var feet := p.global_position
	water_y = water_height(p, feet)
	if state == State.NONE:
		_breathe(p, delta, false)
		if is_nan(water_y) or p.get("climbing") == true or water_y - feet.y < SWIM_START_DEPTH:
			dive_queued = false
			return false
		_enter(p)
	if state == State.CLIMB:
		return _climb_step(p, delta)
	if is_nan(water_y) or water_y - feet.y < SWIM_STOP_DEPTH - 0.6:
		# (the quads end: a river's last quad; or the rig was placed out of the water: a deck, a fast travel)
		_leave(p)
		return false
	_t += delta
	var head: Node3D = p.get("head")
	var fwd3 := -head.global_basis.z if head != null else -p.global_basis.z
	var flat := Vector3(fwd3.x, 0.0, fwd3.z)
	flat = flat.normalized() if flat.length_squared() > 1e-4 else -p.global_basis.z
	var right := flat.cross(Vector3.UP)
	var amount := minf(input.length(), 1.0)
	if state == State.SURFACE:
		if dive_queued:
			dive_queued = false
			_start_dive(flat)
		else:
			var g := "sprint" if sprint and amount > 0.1 else ("run" if amount > 0.6 else "walk")
			var dir := right * input.x - flat * input.y
			if dir.length() > 1.0:
				dir = dir.normalized()
			var want := dir * speed(g) * PlayerAbilities.swim_multiplier  # SET_SWIM_MULTIPLIER_FOR_PLAYER (fast swim)
			var target_y := water_y + EYE_ABOVE_SURFACE - EYE_HEIGHT
			want.y = clampf((target_y - feet.y) * SURFACE_PULL, -3.0, 3.0)
			var k := 1.0 - exp(-WATER_DRAG * 2.0 * delta)
			p.velocity = Vector3(lerpf(p.velocity.x, want.x, k), want.y, lerpf(p.velocity.z, want.z, k))
			if amount > 0.3 and _try_climb_out(p, flat):
				return true
			_pose(p, DICT_FP if g == "walk" or amount < 0.1 else DICT_FP_SWIM,
				"idle" if amount < 0.1 else ("walk_fwd_0_loop" if g == "walk" else g))
	if state == State.UNDER:
		if _dive_t >= 0.0:
			_dive_step(p, delta)
		else:
			var g := "dive_sprint" if sprint and amount > 0.1 else ("dive" if amount > 0.6 else "glide")
			# along the view, pitch included (look down to go deeper)
			var r3 := fwd3.cross(Vector3.UP)
			r3 = r3.normalized() if r3.length_squared() > 1e-4 else right
			var dir := r3 * input.x - fwd3.normalized() * input.y
			if dir.length() > 1.0:
				dir = dir.normalized()
			var want := dir * speed(g) * PlayerAbilities.swim_multiplier  # SET_SWIM_MULTIPLIER_FOR_PLAYER (fast swim)
			if amount < 0.1:
				want.y = IDLE_RISE
			p.velocity = p.velocity.lerp(want, 1.0 - exp(-WATER_DRAG * delta))
			if amount < 0.1:
				_pose(p, DICT_SWIM, "dive_idle")
			elif g == "dive":
				_pose(p, DICT_FP_DIVE, "dive_run")
			else:
				_pose(p, DICT_SWIM, "dive_sprint" if g == "dive_sprint" else "dive_glide")
		# under the sea floor (the 10-27 desktop replay: a pack without the floor of one square let the diver through,
		# and coming up it pressed against the next square's floor from below, 1.3 m under the surface, and drowned):
		# held against a ceiling for UNDER_CEILING_S that lies wholly under the surface (open water over it: a sea floor
		# seen from below, not a pier's deck over the water): out on top of it
		_ceil_t = _ceil_t + delta if p.is_on_ceiling() and (amount < 0.1 or p.velocity.y >= -0.05) else 0.0
		if _ceil_t > UNDER_CEILING_S and p.is_inside_tree():
			_ceil_t = 0.0
			var hp := p.global_position + Vector3.UP * (EYE_HEIGHT - 0.1)
			var from := Vector3(hp.x, minf(hp.y + 3.0, water_y - 0.2), hp.z)
			var q := PhysicsRayQueryParameters3D.create(from, hp)
			q.exclude = [p.get_rid()]
			q.hit_back_faces = true
			var hit := p.get_world_3d().direct_space_state.intersect_ray(q) if from.y > hp.y else {}
			if not hit.is_empty() and (hit.position as Vector3).y < water_y - 0.2:
				p.global_position.y = (hit.position as Vector3).y + 0.05
				push_warning("[swim] held under a floor at %s: out on top of it" % hit.position)
		if feet.y + EYE_HEIGHT >= water_y + EYE_ABOVE_SURFACE - 0.05 and p.velocity.y >= -0.05 and _dive_t < 0.0:
			state = State.SURFACE
			_t = 0.0
	var eye_under := p.global_position.y + EYE_HEIGHT < water_y - 0.02
	_breathe(p, delta, eye_under)
	p.move_and_slide()
	# the floor came up: standing again (a beach, a ramp, a shallow river bed)
	var fy := _floor_y(p)
	if not is_nan(fy) and water_y - fy < SWIM_STOP_DEPTH and _dive_t < 0.0:
		_leave(p)
	return true

## The walkable floor under the rig's feet (a ray from 1 m above them, 0.4 m below), NAN for none.
func _floor_y(p: CharacterBody3D) -> float:
	if not p.is_inside_tree():
		return NAN
	var space := p.get_world_3d().direct_space_state
	var o := p.global_position
	var q := PhysicsRayQueryParameters3D.create(o + Vector3.UP * 1.0, o + Vector3.DOWN * 0.4)
	q.exclude = [p.get_rid()]
	var hit := space.intersect_ray(q)
	if hit.is_empty() or (hit.normal as Vector3).angle_to(Vector3.UP) > p.floor_max_angle:
		return NAN
	return (hit.position as Vector3).y

func _enter(p: CharacterBody3D) -> void:
	# falling in (a jump off a pier, out of a car or a heli): under water first, the fall braked by the water's drag
	state = State.UNDER if p.velocity.y < -3.0 or p.global_position.y + EYE_HEIGHT < water_y - 0.3 else State.SURFACE
	_t = 0.0
	_dive_t = -1.0
	if _snap_saved < 0.0:
		_snap_saved = p.floor_snap_length
	p.floor_snap_length = 0.0
	if p.has_method("_land") and p.get("airborne") == true:
		p.call("_land")
	print("[swim] in the water at %s (surface %.2f, %s)" % [p.global_position, water_y, "under" if state == State.UNDER else "surface"])

## Out of the water now (Player: seated in a vehicle, a respawn or a fast travel).
func reset(p: CharacterBody3D) -> void:
	if state != State.NONE:
		_leave(p)

func _leave(p: CharacterBody3D) -> void:
	state = State.NONE
	_dive_t = -1.0
	_climb = {}
	if _snap_saved >= 0.0:
		p.floor_snap_length = _snap_saved
		_snap_saved = -1.0
	var b = p.get("body")
	if b != null:
		b.end_move_clip()
	print("[swim] out of the water at %s" % p.global_position)

func _start_dive(flat: Vector3) -> void:
	state = State.UNDER
	_dive_t = 0.0
	_dive_yaw = atan2(-flat.x, -flat.z)

## swimming@base dive_under: the rig along the clip's mover (fallback: 1.8 m ahead, 2.8 m down over 2 s)
func _dive_step(p: CharacterBody3D, delta: float) -> void:
	var l := ClipDicts.clip_length(DICT_BASE, "dive_under")
	var t1 := _dive_t + delta
	var d := Vector3(0.0, -1.4, -0.9) * delta
	if l > 0.0:
		d = ClipDicts.mover(DICT_BASE, "dive_under", minf(t1, l)).origin - ClipDicts.mover(DICT_BASE, "dive_under", minf(_dive_t, l)).origin
	else:
		l = 2.0
	p.velocity = (Basis(Vector3.UP, _dive_yaw) * d) / maxf(delta, 1e-4)
	_dive_t = t1
	_pose(p, DICT_BASE, "dive_under", minf(_dive_t, l))
	if _dive_t >= l:
		_dive_t = -1.0

## A ledge ahead up to CLIMB_OUT_MAX over the surface (a quay, a pontoon, a boat's swim platform): climbed out with
## swimming@swim swimclimbup_40 / _80 (the nearer height), the clip's rise scaled to the ledge's.
func _try_climb_out(p: CharacterBody3D, flat: Vector3) -> bool:
	if not p.is_inside_tree() or not ClipDicts.has_clip(DICT_SWIM, "swimclimbup_80"):
		return false
	var space := p.get_world_3d().direct_space_state
	var o := Vector3(p.global_position.x, water_y + 0.05, p.global_position.z)
	var q := PhysicsRayQueryParameters3D.create(o, o + flat * CLIMB_PROBE)
	q.exclude = [p.get_rid()]
	if space.intersect_ray(q).is_empty():
		return false   # nothing ahead at the waterline
	var top := Vector3(o.x, water_y + CLIMB_OUT_MAX + 0.1, o.z) + flat * CLIMB_PROBE
	var q2 := PhysicsRayQueryParameters3D.create(top, top + Vector3.DOWN * (CLIMB_OUT_MAX + 0.3))
	q2.exclude = [p.get_rid()]
	var hit := space.intersect_ray(q2)
	if hit.is_empty() or (hit.normal as Vector3).angle_to(Vector3.UP) > p.floor_max_angle:
		return false
	var h := (hit.position as Vector3).y - water_y
	if h < 0.05 or h > CLIMB_OUT_MAX:
		return false
	# room to stand on top
	var stand := (hit.position as Vector3) + Vector3.UP * 0.05
	var q3 := PhysicsRayQueryParameters3D.create(stand, stand + Vector3.UP * 1.7)
	q3.exclude = [p.get_rid()]
	if not space.intersect_ray(q3).is_empty():
		return false
	var clip := "swimclimbup_40" if absf(h - 0.4) < absf(h - 0.8) else "swimclimbup_80"
	_climb = {"clip": clip, "t": 0.0, "feet": p.global_position, "yaw": atan2(-flat.x, -flat.z),
		"rise": (hit.position as Vector3).y - p.global_position.y, "end": stand}
	state = State.CLIMB
	p.velocity = Vector3.ZERO
	return true

func _climb_step(p: CharacterBody3D, delta: float) -> bool:
	var clip: String = _climb["clip"]
	var l := ClipDicts.clip_length(DICT_SWIM, clip)
	_climb["t"] = float(_climb["t"]) + delta
	var t := minf(float(_climb["t"]), l)
	var m0 := ClipDicts.mover(DICT_SWIM, clip, 0.0).origin
	var m1 := ClipDicts.mover(DICT_SWIM, clip, l).origin - m0
	var m := ClipDicts.mover(DICT_SWIM, clip, t).origin - m0
	if absf(m1.y) > 0.01:
		m.y *= float(_climb["rise"]) / m1.y
	var b := Basis(Vector3.UP, float(_climb["yaw"]))
	p.global_position = (_climb["feet"] as Vector3) + b * m
	p.velocity = Vector3.ZERO
	_pose(p, DICT_SWIM, clip, t)
	if float(_climb["t"]) >= l:
		p.global_position = Vector3(p.global_position.x, (_climb["end"] as Vector3).y, p.global_position.z)
		_leave(p)
	return true

## The body plays a swim clip (looping on the swim clock unless `t` is given), placed so its head is under the eyes.
func _pose(p: CharacterBody3D, dict_name: String, clip: String, t := -1.0) -> void:
	var b = p.get("body")
	if b == null or not ClipDicts.has_clip(dict_name, clip):
		return
	var l := ClipDicts.clip_length(dict_name, clip)
	var tt := t if t >= 0.0 else (fmod(_t, l) if l > 0.0 else 0.0)
	var head: Node3D = p.get("head")
	var eye := head.global_position if head != null else p.global_position + Vector3.UP * EYE_HEIGHT
	var yaw: float = b._head_yaw() if b.has_method("_head_yaw") else p.global_rotation.y
	if not b.pose_move_clip(dict_name, clip, tt, Transform3D(Basis(Vector3.UP, yaw), Vector3(eye.x, eye.y - 0.2, eye.z))):
		return
	# the clip's head under the eyes (vertically; VrBodyIK anchors it horizontally)
	if b.has_method("_head_bone_pos"):
		var hb: Vector3 = b._head_bone_pos()
		b.global_position += Vector3(0.0, eye.y - 0.08 - hb.y, 0.0)

## The breath: under water it runs down, at the surface (or out of the water) it refills; out of air the player
## drowns. The radar's air bar follows.
func _breathe(p: Node, delta: float, eye_under: bool) -> void:
	if eye_under:
		air = maxf(air - delta / max_air_s(), 0.0)
		if air <= 0.0:
			drowned_s += delta
			var h := _health_node(p)
			if h != null:
				h.damage(DROWN_HP_S * delta)
	else:
		drowned_s = 0.0
		air = minf(air + AIR_REFILL * delta, 1.0)
	var r := _radar_node(p)
	if r != null:
		r.set("air", roundf(air * 100.0) if (air < 1.0 or eye_under) else -1.0)   # (whole percents: the movie redrawn ~2x a second, not every frame)

func _health_node(p: Node) -> Node:
	if (_health == null or not is_instance_valid(_health)) and p.is_inside_tree():
		_health = p.get_tree().get_first_node_in_group(HEALTH_GROUP)
	return _health

func _radar_node(p: Node) -> Node:
	if (_radar == null or not is_instance_valid(_radar)) and p.is_inside_tree():
		_radar = p.get_tree().get_first_node_in_group(RADAR_GROUP)
	return _radar
