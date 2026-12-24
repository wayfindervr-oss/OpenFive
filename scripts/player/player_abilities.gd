class_name PlayerAbilities
extends RefCounted
## What scripts switch on the player through the PLAYER / MISC natives (cheat_controller's cheats, missions): read by
## the rig (player.gd, swim.gd), the weapons (player_weapons.gd) and the world. Static: one player, the natives write
## it without a node path. ScriptHost resets it when a session ends (StorySession.teardown, free roam's exit).
##
##   SET_RUN_SPRINT_MULTIPLIER_FOR_PLAYER  run_multiplier (1.0 .. 1.49, the native's documented range)
##   SET_SWIM_MULTIPLIER_FOR_PLAYER        swim_multiplier (1.0 .. 1.49)
##   SET_SUPER_JUMP_THIS_FRAME             a jump this frame or the next is a super jump
##   SET_EXPLOSIVE_AMMO_THIS_FRAME         the player's bullets explode where they hit
##   SET_FIRE_AMMO_THIS_FRAME              the player's bullets set fire where they hit
##   SET_EXPLOSIVE_MELEE_THIS_FRAME        the player's punches and melee hits explode
##   SET_GRAVITY_LEVEL                     gravity (the world's, the player's fall)
##   SET_TIME_SCALE                        Engine.time_scale (and the audio's playback speed)

## SET_GRAVITY_LEVEL: level -> m/s^2 (nativedb: 0 9.8, 1 2.4, 2 0.1, 3 0.0)
const GRAVITY_LEVELS := [9.8, 2.4, 0.1, 0.0]
const MULTIPLIER_MAX := 1.49

## GADGET_PARACHUTE carried (GIVE_WEAPON_TO_PED / GIVE_DELAYED_WEAPON_TO_PED on the player; PlayerFall opens it)
const PARACHUTE := 0xFBAB5776
static var has_parachute := false
static var run_multiplier := 1.0
static var swim_multiplier := 1.0
static var gravity_level := 0
static var time_scale := 1.0
static var _super_jump_frame := -10
static var _explosive_ammo_frame := -10
static var _fire_ammo_frame := -10
static var _explosive_melee_frame := -10

static func _now() -> int:
	return Engine.get_process_frames()

## A *_THIS_FRAME native holds for the frame it was called and the next (the rig's physics tick may come first).
static func _on(frame: int) -> bool:
	return _now() - frame <= 1

static func set_super_jump_this_frame() -> void:
	_super_jump_frame = _now()

static func super_jump() -> bool:
	return _on(_super_jump_frame)

static func set_explosive_ammo_this_frame() -> void:
	_explosive_ammo_frame = _now()

static func explosive_ammo() -> bool:
	return _on(_explosive_ammo_frame)

static func set_fire_ammo_this_frame() -> void:
	_fire_ammo_frame = _now()

static func fire_ammo() -> bool:
	return _on(_fire_ammo_frame)

static func set_explosive_melee_this_frame() -> void:
	_explosive_melee_frame = _now()

static func explosive_melee() -> bool:
	return _on(_explosive_melee_frame)

static func gravity() -> float:
	return GRAVITY_LEVELS[clampi(gravity_level, 0, GRAVITY_LEVELS.size() - 1)]

## The world's gravity follows (rigid bodies: vehicles, props, ragdolls).
static func set_gravity_level(level: int, world: World3D = null) -> void:
	gravity_level = clampi(level, 0, GRAVITY_LEVELS.size() - 1)
	if world != null:
		PhysicsServer3D.area_set_param(world.space, PhysicsServer3D.AREA_PARAM_GRAVITY, gravity())

## The game's time scale (SET_TIME_SCALE, 0..1): the whole game slows (physics, animation, the scripts' timers, the
## audio). VR-FORCED: the head and hands are tracked in real time (the headset's poses are not the game's to slow).
static func set_time_scale(s: float) -> void:
	time_scale = clampf(s, 0.0, 1.0)
	Engine.time_scale = time_scale
	AudioServer.playback_speed_scale = maxf(time_scale, 0.01)

static func reset(world: World3D = null) -> void:
	has_parachute = false
	run_multiplier = 1.0
	swim_multiplier = 1.0
	_super_jump_frame = -10
	_explosive_ammo_frame = -10
	_fire_ammo_frame = -10
	_explosive_melee_frame = -10
	set_gravity_level(0, world)
	set_time_scale(1.0)
