class_name Player
extends CharacterBody3D
## On-foot player. Builds an XR rig on Quest, or a mouse-look camera on desktop.
##
## XR controls (default OpenXR action map):
##   left stick   move (head-relative)      right stick   smooth turn (snap 45° with --snap-turn)
##   left grip    sprint                    triggers      fire (weapons hook into `fired`)
##   left stick click  jump (a vault / climb at an obstacle ahead)
##   (right stick click: reload, PlayerWeapons)
##   right B      get in / out of a vehicle (`interacted`; VehButtons, QC_OLD_VEH_BUTTONS=1: right A or left X)
## Desktop: WASD + mouse look, Shift sprint, Space jump, LMB fire, E interact, P phone.

signal fired(hand: StringName)
signal interacted
## The left hand holds something for the physical reload (PhysicalReloadRig): its grip does not sprint meanwhile.
var left_hand_busy := false
## the runtime recentred the view (long-press of the Meta button); a seated
## rig (scripts/vehicles/vehicle_driver.gd) puts the head back on the driver's eye
signal recentered

const WALK_SPEED := 3.2
const SPRINT_SPEED := 6.0
const SNAP_TURN := deg_to_rad(45.0)
const SMOOTH_TURN_SPEED := deg_to_rad(90.0)  # per second at full stick deflection
const TURN_DEADZONE := 0.15

enum TurnMode { SMOOTH, SNAP }
var turn_mode := TurnMode.SMOOTH
## smooth-turn speed factor: the pause menu's First Person Look-Around Sensitivity (QuestPrefs)
var turn_speed_scale := 1.0
const MOUSE_SENS := 0.0025
const VehButtons := preload("res://scripts/player/veh_buttons.gd")
const EYE_HEIGHT := 1.65

var head: Node3D            # XRCamera3D or Camera3D; forward = -head.global_basis.z
var body: VrBody            # full-body avatar (scripts/chars/vr_body.gd); null without exported peds
var origin: XROrigin3D
var left_hand: XRController3D
var right_hand: XRController3D
var _snap_ready := true
var _pitch := 0.0
# Eye-level tracking fallback: with a stationary boundary the runtime may only offer a
# space whose origin is at the headset (head y ~ 0) instead of the floor. Then the rig
# lifts the view to EYE_HEIGHT. Re-checked continuously, so a recentre is handled too.
const EYE_LEVEL_SPACE_MAX_Y := 0.5   # a head this close to the origin can't be floor-relative
const DETECT_FRAMES := 30
var _detect_left := DETECT_FRAMES   # frames of tracked pose still to sample
var _detect_sum := 0.0

func _ready() -> void:
	var shape := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.3
	capsule.height = 1.8
	shape.shape = capsule
	shape.position.y = 0.9
	add_child(shape)
	floor_snap_length = STEP_HEIGHT + 0.05  # stay glued when stepping down off kerbs

	# Headset builds take their arguments from a file (see quest_world.gd), not the command line.
	var args := OS.get_cmdline_user_args() + preload("res://scripts/world/quest_world.gd").extra_args()
	if "--snap-turn" in args:
		turn_mode = TurnMode.SNAP
	turn_speed_scale = QuestPrefs.turn_scale(QuestPrefs.get_prefs().get_value("PREF_FPS_LOOK_SENSITIVITY"))
	# Full body: always in XR (--no-body disables it); on the desktop with --ped=<name> or --body.
	# --ped=player_zero (Michael, default) / player_one (Franklin) / player_two (Trevor).
	var ped := "player_zero"
	var want_body := Game.is_xr and not "--no-body" in args
	for a in args:
		if a.begins_with("--ped="):
			ped = a.trim_prefix("--ped=")
			want_body = not "--no-body" in args
	if "--body" in args:
		want_body = true
	if Game.is_xr:
		_build_xr_rig()
	else:
		_build_desktop_rig()
	if want_body:
		_build_body(ped)
	_warm_moves.call_deferred()

## The jump's and the climbs' clips read now, under the loading screen (their first use read the clip index and the
## clips in the frame of the first jump).
const WARM_CLIPS := {"move_jump": ["jump_launch_l", "jump_launch_long_l"],
	"move_climb": ["standvault_20", "standvault_80", "standvault_exit", "standclimbup_80", "standclimbup_140_high",
		"standclimbup_180_high", "standclimbup_220", "standclimbup_295_low", "clamberpose_fall"]}

## Load-hang fix 10-28: on the loader threads, not with load() on the main thread. A sync load waited behind the
## world's queued low-priority loads (73 s on the headset with the story pack's anims mounted); the clips go into
## ClipDicts' cache as they arrive, the jump's rise profile once both launch clips are in.
func _warm_moves() -> void:
	if not DirAccess.dir_exists_absolute(ClipDicts.ANIMS_DIR):
		return
	var t0 := Time.get_ticks_usec()
	var wait: Array = []   ## [cache key, path]
	for d in WARM_CLIPS:
		for c in WARM_CLIPS[d]:
			var key := "%s/%s" % [String(d).to_lower(), String(c).to_lower()]
			if ClipDicts._anims.has(key):
				continue
			var info := ClipDicts.clip_info(d, c)
			if info.is_empty():
				continue
			var path := ClipDicts.ANIMS_DIR.path_join(info["file"])
			if LoaderWatch.request(path, "Animation") == OK:
				wait.append([key, path])
	while not wait.is_empty():
		await get_tree().process_frame
		if not is_inside_tree():
			return
		for i in range(wait.size() - 1, -1, -1):
			var st := LoaderWatch.poll(wait[i][1])
			if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
				continue
			if not ClipDicts._anims.has(wait[i][0]):
				ClipDicts._anims[wait[i][0]] = LoaderWatch.got(wait[i][1]) as Animation if st == ResourceLoader.THREAD_LOAD_LOADED else null
			elif st == ResourceLoader.THREAD_LOAD_LOADED:
				LoaderWatch.got(wait[i][1])
			wait.remove_at(i)
	jump_profile("jump_launch_l")
	jump_profile("jump_launch_long_l")
	print("[player] jump / climb clips warmed in %.0f ms (loader threads)" % ((Time.get_ticks_usec() - t0) / 1000.0))

## Full-body avatar: a child of the player body (never of the XR origin). It only reads the
## head and controllers; it never moves the camera or the origin (comfort), and has no collision.
func _build_body(ped: String) -> void:
	if not FileAccess.file_exists("res://gamedata/chars/%s/ped.json" % ped):
		return  # peds not exported (converter/export_chars.py): play without a body
	body = VrBody.new()
	body.name = "Body"
	body.standing_eye_height = EYE_HEIGHT  # _fit_eye_height puts the eyes there
	body.calibrated = not Game.is_xr  # XR: no crouch until the eye height is calibrated
	add_child(body)
	if not body.setup(ped, head, left_hand, right_hand):
		body.queue_free()
		body = null

## The body as another character (the story's player model: Franklin after a story start or a switch). A body built
## for one ped wearing another's script outfit was skinned against the wrong skeleton (the 10-20 headset's mangled
## first-person Franklin). False when that ped's body is not exported (the old body stays).
func rebuild_body(ped: String) -> bool:
	if body != null and body.avatar != null and body.avatar.ped_name == ped:
		return true
	if body == null or not FileAccess.file_exists("res://gamedata/chars/%s/ped.json" % ped):
		return false
	var old := body
	body = null
	remove_child(old)
	old.queue_free()
	_build_body(ped)
	return body != null

func _build_xr_rig() -> void:
	origin = XROrigin3D.new()
	add_child(origin)
	var cam := XRCamera3D.new()
	cam.far = 400.0
	origin.add_child(cam)
	head = cam
	left_hand = XRController3D.new()
	left_hand.tracker = &"left_hand"
	left_hand.name = "LeftHand"
	origin.add_child(left_hand)
	right_hand = XRController3D.new()
	right_hand.tracker = &"right_hand"
	right_hand.name = "RightHand"
	origin.add_child(right_hand)
	for hand in [left_hand, right_hand]:
		hand.button_pressed.connect(_on_xr_button.bind(hand))
	if Game.xr_interface and Game.xr_interface.has_signal("pose_recentered"):
		Game.xr_interface.pose_recentered.connect(_on_pose_recentered)

func _build_desktop_rig() -> void:
	var cam := Camera3D.new()
	cam.far = 400.0
	cam.position.y = EYE_HEIGHT
	add_child(cam)
	cam.make_current()
	head = cam
	if Game.capture_name.is_empty():
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

func _unhandled_input(event: InputEvent) -> void:
	if Game.is_xr or FrontendState.gameplay_input_blocked():
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED and not seated:
		rotate_y(-event.relative.x * MOUSE_SENS)
		if body:
			body.turn_by(-event.relative.x * MOUSE_SENS)
		_pitch = clampf(_pitch - event.relative.y * MOUSE_SENS, -1.4, 1.4)
		head.rotation.x = _pitch
	elif event.is_action_pressed("fire"):
		fired.emit(&"right")
	elif event.is_action_pressed("interact"):
		interacted.emit()
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_SPACE and not seated:
		jump()
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func _on_xr_button(button: String, hand: XRController3D) -> void:
	if FrontendState.gameplay_input_blocked():
		return   # the pause menu has the pad (A accepts there, it does not enter a car)
	match button:
		"trigger_click":
			fired.emit(&"left" if hand == left_hand else &"right")
		"ax_button", "by_button":
			# get in / out: right B (controls round 12-01, VehButtons; QC_OLD_VEH_BUTTONS=1: A or X)
			if VehButtons.is_interact(button, hand == left_hand):
				interacted.emit()
		"primary_click":
			# the left stick click: jump on foot (seated it is the horn: GtaAudio)
			if hand == left_hand and not seated:
				jump()

## Horizontal forward direction the player is looking.
func look_forward() -> Vector3:
	var f := -head.global_basis.z
	f.y = 0.0
	return f.normalized() if f.length_squared() > 0.0001 else -global_basis.z

## The death camera (DeathCamera) holds the rig in the air over the body: no gravity, no moves meanwhile.
var frozen := false

func _physics_process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_physics_step(delta)
	FrameProbe.add("player.physics", Time.get_ticks_usec() - t0)

func _physics_step(delta: float) -> void:
	if frozen:
		velocity = Vector3.ZERO
		return
	var input := Vector2.ZERO
	var sprint := false
	if Game.is_xr:
		_fit_eye_height(delta)
		input = left_hand.get_vector2("primary")
		input.y = -input.y
		# (not while the left hand holds a magazine or a gun's action: physical reloading, PhysicalReloadRig sets it)
		sprint = left_hand.get_float("grip") > 0.6 and not left_hand_busy
		if FrontendState.gameplay_input_blocked():
			pass
		elif turn_mode == TurnMode.SMOOTH:
			_handle_smooth_turn(delta)
		else:
			_handle_snap_turn()
	else:
		input = Input.get_vector("move_left", "move_right", "move_forward", "move_back")
		sprint = Input.is_action_pressed("sprint")
	if FrontendState.gameplay_input_blocked():
		input = Vector2.ZERO   # (the menu has the sticks; the body still falls and lands)
		sprint = false

	if _climb_step(delta):
		return
	var fwd := look_forward()
	var right := fwd.cross(Vector3.UP)
	var dir := (right * input.x - fwd * input.y)
	if dir.length() > 1.0:
		dir = dir.normalized()
	# sprint energy (PlayerHealth.sprint: empty, the player runs instead)
	var ph := _health()
	if ph != null:
		sprint = ph.sprint(delta, sprint and dir.length() > 0.1)
	# water round 10-27: in the water the swim moves the rig (PlayerSwim: surface, dive, breath, climbing out; the
	# sprint swim spends the same sprint energy)
	if swim.step(self, delta, input, sprint):
		_jump_queued = false
		return
	# SET_RUN_SPRINT_MULTIPLIER_FOR_PLAYER (the fast-run cheat: 1.49 while sprinting)
	var speed := SPRINT_SPEED * PlayerAbilities.run_multiplier if sprint else WALK_SPEED
	if _jump_queued:
		_jump_queued = false
		_start_jump(dir * speed, sprint)
	if fall.step(self, delta, dir):
		pass   # free fall / the open parachute steer the rig (PlayerFall)
	elif airborne:
		# in the air the ped keeps its launch's momentum (no steering; INFERRED from the game's jump)
		velocity.x = _air_vel.x
		velocity.z = _air_vel.z
	else:
		velocity.x = dir.x * speed
		velocity.z = dir.z * speed
	if not is_on_floor():
		# SET_GRAVITY_LEVEL (the moon-gravity cheat): the world's gravity
		velocity.y -= PlayerAbilities.gravity() * delta
		fall.limit(self)
	elif not airborne or _air_t > 0.1:
		velocity.y = 0.0
		fall.landed(self)
	if airborne:
		_air_t += delta
		_pose_jump()
		if is_on_floor() and _air_t > 0.1:
			_land()
	# Kerbs and low ledges: GTA only adds stair ramps in some places, so climb up to STEP_HEIGHT.
	if airborne or not _try_step_up(Vector3(velocity.x, 0.0, velocity.z) * delta):
		move_and_slide()

# -- jump, vault and climb (the 10-20 playtest: "there is no jump button so the player can get stuck easily") ------
## The left stick click (Space on the desktop). On the floor: an obstacle within Climb.REACH ahead between CLIMB_MIN
## and Climb.MAX_HEIGHT is vaulted (up to Climb.VAULT_MAX) or climbed with the game's move_climb clips (Climb.plan:
## standvault_* / standclimbup_*, then down the far side), the rig carried along the clip's mover; anything else is
## a jump: the game's move_jump launch clip on the body (jump_launch_l, jump_launch_long_l when sprinting), the rise
## from that clip's mover (its peak over the start: launch speed sqrt(2 g h)) and the run's momentum kept in the air.
## Comfort: the view travels with the rig (the jump the player asked for); nothing turns it.
const GRAVITY := 9.8
const JUMP_DICT := "move_jump"
const CLIMB_MIN := STEP_HEIGHT + 0.05   ## m: lower ones are steps (walked up)
const JUMP_RISE_DEFAULT := 0.36         ## m: jump_launch_l's mover peak (no clip exported)
## m: a super jump's rise (SET_SUPER_JUMP_THIS_FRAME). INFERRED: the game's value is code; the cheat clears a
## two-storey roof (FORMATS "Cheats round", for the critic to measure against the bar)
const SUPER_JUMP_RISE := 8.0
## free fall and the parachute (scripts/player/fall.gd)
var fall := PlayerFall.new()
signal jumped(kind: String)
var airborne := false
var climbing := false
var _jump_queued := false
var _air_vel := Vector3.ZERO
var _air_t := 0.0
var _jump_clip := ""
var _jump_t0 := 0.0
var _climb: Dictionary = {}
## the player in water (scripts/player/swim.gd)
var swim := PlayerSwim.new()
static var _rise_cache: Dictionary = {}

func jump() -> void:
	if fall.active():
		fall.deploy()   # in free fall the jump control opens the parachute (PlayerFall)
		return
	if seated or climbing or airborne:
		return
	if swim.active():
		swim.dive_queued = swim.state == PlayerSwim.State.SURFACE   # (the game's jump input dives at the surface)
		return
	_jump_queued = true

## The clip's rise over its start (m) and the time it leaves the ground (s), from its mover.
static func jump_profile(clip: String) -> Vector2:
	if _rise_cache.has(clip):
		return _rise_cache[clip]
	var out := Vector2(JUMP_RISE_DEFAULT, 0.0)
	if ClipDicts.has_clip(JUMP_DICT, clip):
		var l := ClipDicts.clip_length(JUMP_DICT, clip)
		var y0 := ClipDicts.mover(JUMP_DICT, clip, 0.0).origin.y
		var peak := 0.0
		var off := -1.0
		var t := 0.0
		while t <= l:
			var dy := ClipDicts.mover(JUMP_DICT, clip, t).origin.y - y0
			if off < 0.0 and dy > 0.01:
				off = maxf(t - 1.0 / 30.0, 0.0)
			peak = maxf(peak, dy)
			t += 1.0 / 60.0
		if peak > 0.05:
			out = Vector2(peak, maxf(off, 0.0))
	_rise_cache[clip] = out
	return out

func _start_jump(run: Vector3, sprinting: bool) -> void:
	if seated or climbing or airborne or not is_on_floor():
		return
	if body != null and body.scripted:
		return   # a script's clip has the body
	var fwd := look_forward()
	var feet := global_position
	if _try_climb(feet, fwd):
		return
	_jump_clip = "jump_launch_long_l" if sprinting else "jump_launch_l"
	var prof := jump_profile(_jump_clip)
	_jump_t0 = prof.y
	# the launch speed is the clip's on the game's normal gravity: moon gravity jumps higher, as in the game; the
	# super-jump cheat (SET_SUPER_JUMP_THIS_FRAME) launches to SUPER_JUMP_RISE
	var rise := SUPER_JUMP_RISE if PlayerAbilities.super_jump() else prof.x
	velocity.y = sqrt(2.0 * GRAVITY * rise)
	_air_vel = Vector3(run.x, 0.0, run.z)
	_air_t = 0.0
	airborne = true
	jumped.emit("jump")
	_pose_jump()

func _pose_jump() -> void:
	if body == null or not ClipDicts.has_clip(JUMP_DICT, _jump_clip):
		return
	var l := ClipDicts.clip_length(JUMP_DICT, _jump_clip)
	body.pose_move_clip(JUMP_DICT, _jump_clip, minf(_jump_t0 + _air_t, l), _feet_root(global_position))

func _land() -> void:
	airborne = false
	_air_t = 0.0
	velocity.y = 0.0
	if body != null:
		body.end_move_clip()

## The body's ped root for feet at `feet` facing the view (VrBody.pose_move_clip's `world`).
func _feet_root(feet: Vector3) -> Transform3D:
	var f := look_forward()
	var lift := 1.0
	if body != null and body.avatar != null:
		lift = body.avatar.root_height * body.avatar.scale.y
	return Transform3D(Basis(Vector3.UP, atan2(-f.x, -f.z)), feet + Vector3(0.0, lift, 0.0))

const ClimbLib := preload("res://scripts/script_vm/climb.gd")

func _try_climb(feet: Vector3, fwd: Vector3) -> bool:
	if not ClimbLib.available():
		return false
	var h := ClimbLib.probe_height(self, feet + Vector3(0.0, 1.0, 0.0), fwd)
	if h < CLIMB_MIN or h > ClimbLib.MAX_HEIGHT:
		return false
	var yaw := atan2(-fwd.x, -fwd.z)
	# the clips start with the obstacle's face CLIMB_FACE_M ahead (INFERRED from their movers: the hands reach the
	# edge there): the rig closes the gap over the clip's first CLIMB_CLOSE_S
	var d := _face_distance(feet, fwd, h)
	var shift := fwd * maxf(d - CLIMB_FACE_M, 0.0) if d >= 0.0 else Vector3.ZERO
	_climb = {"steps": ClimbLib.plan(h), "t": 0.0, "feet": feet, "yaw": yaw, "height": h, "shift": shift}
	climbing = true
	velocity = Vector3.ZERO
	jumped.emit("vault" if h <= ClimbLib.VAULT_MAX else "climb")
	return true

## One physics step of a climb: the rig along the clip's mover, never below the floor under it (a ledge or a roof
## taken from the far side's fall). True while climbing.
func _climb_step(delta: float) -> bool:
	if not climbing:
		return false
	_climb["t"] = float(_climb["t"]) + delta
	var smp: Dictionary = ClimbLib.sample(_climb["steps"], float(_climb["t"]))
	var basis_ := Basis(Vector3.UP, float(_climb["yaw"]))
	var p: Vector3 = (_climb["feet"] as Vector3) + basis_ * (smp["offset"] as Vector3) \
		+ (_climb["shift"] as Vector3) * smoothstep(0.0, CLIMB_CLOSE_S, float(_climb["t"]))
	var fy := _floor_under(p)
	if not is_nan(fy) and p.y < fy:
		p.y = fy
	global_position = p
	velocity = Vector3.ZERO
	if body != null:
		body.pose_move_clip(ClimbLib.DICT, str(smp["clip"]), float(smp["t"]), Transform3D(basis_, p + Vector3(0.0,
			_feet_root(p).origin.y - p.y, 0.0)))
	if bool(smp.get("done", false)) or (not is_nan(fy) and p.y <= fy + 0.001 and str(smp["clip"]) in ["clamberpose_fall", "standvault_exit"] and float(smp["t"]) > 0.1):
		climbing = false
		_climb = {}
		if body != null:
			body.end_move_clip()
	return true

const CLIMB_FACE_M := 0.4
const CLIMB_CLOSE_S := 0.25

## How far ahead the obstacle's face is (m, horizontally from the feet), -1 when no ray finds it.
func _face_distance(feet: Vector3, fwd: Vector3, h: float) -> float:
	var space := get_world_3d().direct_space_state if is_inside_tree() else null
	if space == null:
		return -1.0
	var y := clampf(h * 0.5, 0.1, 0.6)
	var o := feet + Vector3(0.0, y, 0.0)
	var q := PhysicsRayQueryParameters3D.create(o, o + fwd * ClimbLib.REACH)
	q.exclude = [get_rid()]
	var hit := space.intersect_ray(q)
	return -1.0 if hit.is_empty() else ((hit.position as Vector3) - o).dot(fwd)

## The walkable floor's height under a point (a ray from 1.2 m above it, 2.5 m down), NAN for none.
func _floor_under(p: Vector3) -> float:
	var space := get_world_3d().direct_space_state if is_inside_tree() else null
	if space == null:
		return NAN
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 1.2, p + Vector3.DOWN * 1.3)
	q.exclude = [get_rid()]
	var hit := space.intersect_ray(q)
	if hit.is_empty() or (hit.normal as Vector3).angle_to(Vector3.UP) > floor_max_angle:
		return NAN
	return (hit.position as Vector3).y

var _health_node: Node = null

func _health() -> PlayerHealth:
	if _health_node == null or not is_instance_valid(_health_node):
		_health_node = get_tree().get_first_node_in_group(PlayerHealth.GROUP) if is_inside_tree() else null
	return _health_node as PlayerHealth

const STEP_HEIGHT := 0.35   # GTA kerbs are ~0.15-0.25 m; stairs without ramps ~0.2 m
const STEP_PROBE := 0.32    # capsule radius + 2 cm: where the ledge's top is sampled

## Steps onto a ledge up to STEP_HEIGHT when walking straight into it on the floor:
## blocked at foot level, free at step height, and a walkable floor found on top.
func _try_step_up(motion: Vector3) -> bool:
	if not is_on_floor() or motion.length_squared() < 1e-8:
		return false
	var xf := global_transform
	if not test_move(xf, motion):
		return false  # not blocked: walk normally
	var up := Vector3.UP * STEP_HEIGHT
	if test_move(xf, up):
		return false  # no headroom
	var raised := xf.translated(up)
	if test_move(raised, motion):
		return false  # still blocked a step higher: it's a wall, not a ledge
	var ahead := raised.translated(motion)
	var hit := KinematicCollision3D.new()
	if not test_move(ahead, -up, hit):
		return false  # nothing to stand on (drop-off): let normal movement handle it
	# The capsule's rounded bottom lands on the ledge's edge, whose contact normal
	# is tilted (~48 deg on a kerb); judge the top by the surface just past the edge.
	var dir := motion.normalized()
	var probe := raised.origin + dir * (STEP_PROBE + motion.length())
	var q := PhysicsRayQueryParameters3D.create(probe + Vector3.UP * 0.05, probe - up - Vector3.UP * 0.1)
	q.exclude = [get_rid()]
	var top := get_world_3d().direct_space_state.intersect_ray(q)
	if top.is_empty() or top.normal.angle_to(Vector3.UP) > floor_max_angle:
		return false  # not a walkable top
	global_position = ahead.origin + hit.get_travel()
	velocity.y = 0.0
	return true

## Calibrates the view so the eyes sit at EYE_HEIGHT above the body's feet, from the head
## height averaged over the first DETECT_FRAMES tracked frames (and again after a recentre).
## This covers eye-level spaces (stationary boundary, head ~0), low floor estimates and
## seated players alike. After calibration, real head movement (crouching) passes through.
func _fit_eye_height(_delta: float) -> void:
	if _detect_left <= 0:
		return
	var tracked := head.position.y  # head relative to the XR origin (tracking space)
	if head.position == Vector3.ZERO:
		return  # no pose yet
	_detect_sum += tracked
	_detect_left -= 1
	if _detect_left == 0:
		# Seated-style calibration: whatever the space (eye-level, a low floor estimate, a
		# seated player), put the eyes at standing height above the streets.
		var avg := _detect_sum / DETECT_FRAMES
		origin.position.y = EYE_HEIGHT - avg
		if body:
			body.calibrated = true
		print("[player] tracked head height %.2f m (%s space) -> eyes calibrated to %.2f m, origin offset %.2f m" % [
			avg, "eye-level" if avg < EYE_LEVEL_SPACE_MAX_Y else "floor", EYE_HEIGHT, origin.position.y])

func _on_pose_recentered() -> void:
	_detect_left = DETECT_FRAMES
	_detect_sum = 0.0
	if body:
		body.calibrated = false
	recentered.emit()

## True while a VehicleDriver holds the rig in a seat: no walking, turning,
## gravity or eye-height calibration (the driver places the rig every frame).
var seated := false:
	set(v):
		seated = v
		if v:
			swim.reset(self)
		set_physics_process(not v)

func _handle_smooth_turn(delta: float) -> void:
	var x := right_hand.get_vector2("primary").x
	if absf(x) < TURN_DEADZONE:
		return
	# Rescale past the deadzone and ease in, so small deflections turn gently.
	var t := (absf(x) - TURN_DEADZONE) / (1.0 - TURN_DEADZONE)
	_turn_around_head(-SMOOTH_TURN_SPEED * turn_speed_scale * t * t * signf(x) * delta)

# Rotate around the headset position, not the origin, so the view doesn't swing.
func _turn_around_head(angle: float) -> void:
	var pivot := head.global_position
	pivot.y = global_position.y
	global_transform = global_transform.translated(-pivot).rotated(Vector3.UP, angle).translated(pivot)
	if body:
		body.turn_by(angle)  # the body turns with the rig, not after the head's dead zone

func _handle_snap_turn() -> void:
	var x := right_hand.get_vector2("primary").x
	if absf(x) > 0.7 and _snap_ready:
		_snap_ready = false
		_turn_around_head(-SNAP_TURN * signf(x))
		SpaceWarp.skip_frame()
	elif absf(x) < 0.3:
		_snap_ready = true
