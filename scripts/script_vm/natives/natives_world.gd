extends RefCounted
## CLOCK, PLAYER, ENTITY, PED, VEHICLE and STREAMING natives, bound to the
## engine through ScriptHost (player rig, quest_weather clock, vehicle
## spawner, exported model lists).
##
## Coordinates: scripts use GTA world space (X east, Y north, Z up); Godot is
## (x, z, -y) (FORMATS.md "Axes"). Headings are degrees, 0 = north, growing
## to the left, which is Godot's yaw. Ped coordinates are the ped's root
## (about 1 m above the feet), so the player's feet position is offset.
##
## Handles: every entity a script can see gets an int handle from
## ScriptHost.entities; handle 0 means "none", like the game.

const PED_ROOT_HEIGHT := 1.0
const MS_PER_GAME_MINUTE := 2000  # the game's default clock rate

static func to_godot(x: float, y: float, z: float) -> Vector3:
	return Vector3(x, z, -y)

static func to_gta(p: Vector3) -> Array:
	return [p.x, -p.z, p.y]

## Entity transforms that also work for logical entities outside the scene tree
## (headless runs, placeholders): the local transform stands in for the global one.
static func gpos(n: Node3D) -> Vector3:
	return n.global_position if n.is_inside_tree() else n.position

static func set_gpos(n: Node3D, p: Vector3) -> void:
	if n.is_inside_tree():
		n.global_position = p
	else:
		n.position = p

static func gyaw(n: Node3D) -> float:
	return n.global_rotation.y if n.is_inside_tree() else n.rotation.y

static func set_gyaw(n: Node3D, y: float) -> void:
	if n.is_inside_tree():
		n.global_rotation.y = y
	else:
		n.rotation.y = y

static func gxform(n: Node3D) -> Transform3D:
	return n.global_transform if n.is_inside_tree() else n.transform

static func install(vm, host) -> void:
	_install_clock(vm, host)
	_install_entities(vm, host)
	_install_streaming(vm, host)
	_install_doors(vm, host)

# -- the door system (ScriptHost.doors: hash -> {model, pos (GTA), state, ratio}; the map's door props follow it
# through the "door" UI call: the world side opens / locks the placed door nearest pos) --------------------------
static func _install_doors(vm, host) -> void:
	vm.register("ADD_DOOR_TO_SYSTEM", func(v, _t, a: Array) -> Variant:
		host.doors[v.as_int(a[0])] = {"model": v.as_int(a[1]), "pos": [v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4])],
			"state": 0, "ratio": 0.0}
		return null)
	vm.register("REMOVE_DOOR_FROM_SYSTEM", func(v, _t, a: Array) -> Variant:
		host.doors.erase(v.as_int(a[0]))
		return null)
	vm.register("IS_DOOR_REGISTERED_WITH_SYSTEM", func(v, _t, a: Array) -> Variant: return 1 if host.doors.has(v.as_int(a[0])) else 0)
	vm.register("DOOR_SYSTEM_SET_DOOR_STATE", func(v, _t, a: Array) -> Variant:
		var d: Dictionary = host.doors.get(v.as_int(a[0]), {})
		if not d.is_empty():
			d["state"] = v.as_int(a[1])
			host.ui_call("door", {"call": "DOOR_SYSTEM_SET_DOOR_STATE", "door": v.as_int(a[0]), "model": d.model, "pos": d.pos, "state": d.state})
		return null)
	vm.register("DOOR_SYSTEM_GET_DOOR_STATE", func(v, _t, a: Array) -> Variant:
		return int(host.doors.get(v.as_int(a[0]), {}).get("state", 0)))
	vm.register("DOOR_SYSTEM_SET_OPEN_RATIO", func(v, _t, a: Array) -> Variant:
		var d: Dictionary = host.doors.get(v.as_int(a[0]), {})
		if not d.is_empty():
			d["ratio"] = v.as_float(a[1])
		return null)
	vm.register("DOOR_SYSTEM_GET_OPEN_RATIO", func(v, _t, a: Array) -> Variant:
		# the placed door's own ratio while the world has it (DoorSystem writes "open"), else the one set
		var e: Dictionary = host.doors.get(v.as_int(a[0]), {})
		return v.f32(float(e.get("open", e.get("ratio", 0.0)))))
	# the older closest-door pair (type = model hash, x, y, z, locked, open ratio, p6), as tattoo_shop calls it
	# (doors round 10-27): kept in host.doors under a key of its own, which DoorSystem applies like the others
	var closest_key := func(model: int, x: float, y: float, z: float) -> String:
		return "closest:%d:%d,%d,%d" % [model & 0xFFFFFFFF, roundi(x * 2.0), roundi(y * 2.0), roundi(z * 2.0)]
	vm.register("SET_STATE_OF_CLOSEST_DOOR_OF_TYPE", func(v, _t, a: Array) -> Variant:
		var k: String = closest_key.call(v.as_int(a[0]), v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
		host.doors[k] = {"model": v.as_int(a[0]), "pos": [v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])],
			"state": 1 if v.as_int(a[4]) != 0 else 0, "ratio": v.as_float(a[5])}
		return null)
	vm.register("GET_STATE_OF_CLOSEST_DOOR_OF_TYPE", func(v, t, a: Array) -> Variant:
		var e: Dictionary = host.doors.get(closest_key.call(v.as_int(a[0]), v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), {})
		v.store_ptr(t, a[4], 1 if int(e.get("state", 0)) != 0 else 0)
		v.store_ptr(t, a[5], v.f32(float(e.get("open", e.get("ratio", 0.0)))))
		return null)

# -- CLOCK ----------------------------------------------------------------------
static func _install_clock(vm, host) -> void:
	vm.register("GET_CLOCK_HOURS", func(_v, _t, _a: Array) -> Variant: return int(host.clock_minutes() / 60.0) % 24)
	vm.register("GET_CLOCK_MINUTES", func(_v, _t, _a: Array) -> Variant: return int(host.clock_minutes()) % 60)
	vm.register("GET_CLOCK_SECONDS", func(_v, _t, _a: Array) -> Variant: return int(host.clock_minutes() * 60.0) % 60)
	vm.register("SET_CLOCK_TIME", func(v, _t, a: Array) -> Variant:
		host.set_clock(v.as_int(a[0]), v.as_int(a[1]), v.as_int(a[2]))
		return null)
	vm.register("ADD_TO_CLOCK_TIME", func(v, _t, a: Array) -> Variant:
		host.add_clock(v.as_int(a[0]) * 3600 + v.as_int(a[1]) * 60 + v.as_int(a[2]))
		return null)
	# missions round 29: the clock moved forward to h:m:s (the next such time; the date moves on past midnight)
	# missions round 30: the mission triggerers' time-lapse (mission_triggerer_b's TIME_LAPSE spline camera and its
	# faded-screen skip take the clock to the launching mission's hours). Only a mission_triggerer_* thread moves the
	# clock this way (the six sites found are mission_triggerer_b's), so no other script can push the clock out of a
	# later mission's window. QC_OLD_TIME_LAPSE=1: ignored, as before round 30
	vm.register("ADVANCE_CLOCK_TIME_TO", func(v, t, a: Array) -> Variant:
		var caller: String = (String(v.thread_name(t)) if t is int and v.has_method("thread_name") else (String(t.name) if t != null else "")).to_lower()
		if OS.get_environment("QC_OLD_TIME_LAPSE") == "1" or not caller.begins_with("mission_triggerer"):
			return null
		var to: int = v.as_int(a[0]) * 3600 + v.as_int(a[1]) * 60 + v.as_int(a[2])
		var now: int = int(host.clock_minutes() * 60.0)
		host.add_clock(posmod(to - now, 24 * 3600))
		return null)
	vm.register("PAUSE_CLOCK", func(v, _t, a: Array) -> Variant:
		host.pause_clock(v.as_int(a[0]) != 0)
		return null)
	vm.register("GET_MILLISECONDS_PER_GAME_MINUTE", func(_v, _t, _a: Array) -> Variant: return MS_PER_GAME_MINUTE)
	vm.register("GET_CLOCK_DAY_OF_WEEK", func(_v, _t, _a: Array) -> Variant: return host.clock_day % 7)
	vm.register("GET_CLOCK_DAY_OF_MONTH", func(_v, _t, _a: Array) -> Variant: return host.clock_date[0])
	vm.register("GET_CLOCK_MONTH", func(_v, _t, _a: Array) -> Variant: return host.clock_date[1])
	vm.register("GET_CLOCK_YEAR", func(_v, _t, _a: Array) -> Variant: return host.clock_date[2])
	vm.register("SET_CLOCK_DATE", func(v, _t, a: Array) -> Variant:
		host.clock_date = [v.as_int(a[0]), v.as_int(a[1]), v.as_int(a[2])]
		return null)

# -- PLAYER / ENTITY / PED / VEHICLE --------------------------------------------
## Missions round 32: a script ped warped with SET_ENTITY_COORDS while seated is out of its vehicle at the new coords,
## as in the game (trevor3 warps Wade from Trevor's truck to the top of Floyd's stairs, 0x13EAE; left seated, the seat
## pinned him back in the truck). The player is left to the player's own vehicle code. QC_OLD_COORDS_UNSEAT=1: as before
static var OLD_COORDS_UNSEAT := OS.get_environment("QC_OLD_COORDS_UNSEAT") == "1"

static func _unseat_warped(host, h: int) -> void:
	if OLD_COORDS_UNSEAT or h == host.player_handle() or not host.is_ped(h):
		return
	var st: Dictionary = host.entity_state(h)
	if int(st.get("vehicle", 0)) != 0:
		st.erase("vehicle")
		st.erase("seat")
		st.erase("move")

static func _install_entities(vm, host) -> void:
	# single player: player index 0, and the player's ped handle is fixed once the rig exists
	var NativesMisc := load("res://scripts/script_vm/natives/natives_misc.gd")
	NativesMisc._const(vm, "PLAYER_ID", 0)
	NativesMisc._const(vm, "GET_PLAYER_INDEX", 0)
	NativesMisc._const(vm, "PLAYER_PED_ID", host.player_handle())
	NativesMisc._const(vm, "GET_PLAYER_PED", host.player_handle())
	# CHANGE_PLAYER_PED (player, ped, b, reset damage): unnamed in this build's tables, bound by its hash (ysc_pins has
	# the evidence); ScriptHost.change_player_ped swaps the characters
	var change_ped := func(v, _t, a: Array) -> Variant:
		host.change_player_ped(v.as_int(a[1]))
		return null
	vm.register("CHANGE_PLAYER_PED", change_ped)  # scripts exported with the pin
	vm.register("0x43892D65E9AE6F1B", change_ped)
	# GET_ANGLE_BETWEEN_2D_VECTORS (x1, y1, x2, y2) -> degrees 0..180: the selector turns the wheel stick into a slot
	# with it ((0, -1) against the stick, then 360 - angle when the stick points down; sectors of 90 degrees)
	var angle2d := func(v, _t, a: Array) -> Variant:
		var u := Vector2(v.as_float(a[0]), v.as_float(a[1]))
		var w := Vector2(v.as_float(a[2]), v.as_float(a[3]))
		if u.length() < 1e-6 or w.length() < 1e-6:
			return v.f32(0.0)
		return v.f32(rad_to_deg(acos(clampf(u.normalized().dot(w.normalized()), -1.0, 1.0))))
	vm.register("GET_ANGLE_BETWEEN_2D_VECTORS", angle2d)
	# the player switch (ScriptHost.player_switch, a short switch: the game's camera cut between the characters is
	# not reproduced in VR). START_PLAYER_SWITCH (from, to, flags, type) is the one 4-argument call before the swap in
	# prologue1's switch routine (0x856DA, args: the current ped, the target ped, 0, 3 = SWITCH_TYPE_SHORT); the
	# routine then reads the type (compared with 3) and the short switch state (0 / 1, >= 1 before the ped swap):
	# INFERRED identities from that use, bound by hash.
	# Round 12: the long switch too (types 0 auto / 1 long / 2 medium: player_controller_b 0x1875A, the free-roam switch
	# from the character wheel, passes GET_IDEAL_PLAYER_SWITCH_TYPE's answer), ScriptHost.start_player_switch.
	vm.register("0x8DD44A3F0D8EBD63", func(v, _t, a: Array) -> Variant:
		host.start_player_switch(v.as_int(a[0]), v.as_int(a[1]), v.as_int(a[2]), v.as_int(a[3]))
		return null)
	# GET_IDEAL_PLAYER_SWITCH_TYPE (INFERRED, 0xE4B27F02458924A3: (x1, y1, z1, x2, y2, z2) -> int, the two characters'
	# GET_ENTITY_COORDS in player_controller_b, its answer compared with 3 (short) and passed to START_PLAYER_SWITCH)
	vm.register("0xE4B27F02458924A3", func(v, _t, a: Array) -> Variant:
		return host.ideal_switch_type(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])),
			Vector3(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5]))))
	vm.register("IS_PLAYER_SWITCH_IN_PROGRESS", func(_v, _t, _a: Array) -> Variant:
		return 1 if not host.player_switch.is_empty() else 0)
	var switch_type := func(_v, _t, _a: Array) -> Variant:
		return int(host.player_switch.get("type", 0))
	vm.register("0x1403FEB4554982F8", switch_type)  # GET_PLAYER_SWITCH_TYPE
	vm.register("0x1F32174C38BEB883", func(_v, _t, _a: Array) -> Variant:  # GET_PLAYER_SHORT_SWITCH_STATE
		return host.short_switch_state())
	# GET_PLAYER_SWITCH_STATE (0x6D231A0D52134FC1, compared with >= 8 before the swap of a long switch and == 8 by
	# the library code that waits on it): 0..12 over the switch
	vm.register("0x6D231A0D52134FC1", func(_v, _t, _a: Array) -> Variant:
		return host.switch_state())
	# IS_PED_IN_COVER (0xD6179D448A06A77F, (ped, BOOL) -> BOOL; FORMATS "Scripts round 4" lead): prologue1 stage 9
	# waits on it for the player at its cover spots behind the depot desks. The game's cover system is code; the
	# player is in cover while the cover control (INPUT_COVER 44) is held or, in VR, while crouched (ScriptHost.
	# player_in_cover: a VR-forced difference); script peds are never in cover (their cover is not modelled).
	# missions round 29: a script ped put into cover by TASK_PUT_PED_DIRECTLY_INTO_COVER is in cover while it stays at
	# that point with no other move (chinese1's Chef: the lab's defence re-tasked him every frame while this read 0;
	# QC_OLD_PED_COVER=1: script peds never in cover, as before)
	var in_cover := func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		if h == host.player_handle():
			return 1 if host.player_in_cover() else 0
		var st: Dictionary = host.entity_state(h)
		var n: Node3D = host.entity(h)
		if OS.get_environment("QC_OLD_PED_COVER") == "1" or not st.has("cover") or st.has("move") or n == null:
			return 0
		var g := to_gta(gpos(n))
		return 1 if Vector3(g[0], g[1], g[2] + PED_ROOT_HEIGHT).distance_to(st["cover"]) < 1.5 else 0
	# (ped, x, y, z, time, allowPeekingAndFiring, blendIn, p7, p8, p9, p10): the ped is put at the point, in cover
	vm.register("TASK_PUT_PED_DIRECTLY_INTO_COVER", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		if h == host.player_handle() or host.entity(h) == null:
			return null
		var p := Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
		var st: Dictionary = host.entity_state(h)
		st.erase("move")
		st["cover"] = p
		host.move_entity(h, to_godot(p.x, p.y, p.z))
		return null)
	vm.register("IS_PED_IN_COVER", in_cover)
	vm.register("0xD6179D448A06A77F", in_cover)
	vm.register("0x20A3B1C2EC4167BB", angle2d)
	# 0xB032847A7F7F0BFE () -> BOOL, INFERRED IS_GAMEPLAY_CAM_RENDERING: the selector (0x5DBB) refuses the character
	# wheel while it is false, and its other blockers are all "the player cannot act now" states; unbound (0) the
	# wheel never opened, so prologue1's switch to Trevor (stage 8) could not happen. False while a script camera
	# or a cutscene renders.
	var gameplay_cam := func(_v, _t, _a: Array) -> Variant:
		var cut: bool = host.cutscene_runtime != null and host.cutscene_runtime.playing()
		# a cutscene only: prologue1 stage 8 renders a script camera (RENDER_SCRIPT_CAMS(TRUE), 0x3914) while it waits for
		# the switch to Trevor, so the wheel must open under script cameras (before the naming round bound
		# RENDER_SCRIPT_CAMS the flag was never set; with it the wheel stayed shut and stage 9 failed: INFERRED)
		return 0 if cut else 1
	vm.register("0xB032847A7F7F0BFE", gameplay_cam)
	# 0x174DBD3C5DB3557B () -> BOOL (1,093 sites in 74 scripts), INFERRED a "gameplay camera is live" query of the same
	# kind: armenian3 stage 10 (0x2A383) moves on to the beat-down once, after Armenian_3_mcs_8 has finished, it is true
	# and 0xE976C85F4B1CF1A2 () is false (the usual "gameplay cam rendering and not interpolating from script cams"
	# shape); prologue1 0x9A410 pairs it with IS_SCREEN_FADED_IN. Which of the camera queries it is stays open, so it
	# answers as 0xB032847A7F7F0BFE does (0xE976C85F4B1CF1A2 stays unbound: 0).
	vm.register("0x174DBD3C5DB3557B", gameplay_cam)
	NativesMisc._const(vm, "GET_PLAYER_PED_SCRIPT_INDEX", host.player_handle())
	NativesMisc._const(vm, "IS_PLAYER_PLAYING", 1)
	vm.register("IS_PLAYER_CONTROL_ON", func(_v, _t, _a: Array) -> Variant: return 1 if host.player_control else 0)
	vm.register("SET_PLAYER_CONTROL", func(v, _t, a: Array) -> Variant:
		host.player_control = v.as_int(a[1]) != 0
		return null)
	vm.register("IS_PLAYER_DEAD", func(_v, _t, _a: Array) -> Variant: return 0)
	# IS_PLAYER_BEING_ARRESTED (player, at arresting): the host has no arrest yet. TODO: true while the police cuff the player
	vm.register("IS_PLAYER_BEING_ARRESTED", func(_v, _t, _a: Array) -> Variant: return 0)
	# the game's readiness gates (prologue1 / armenian1 / launchers: "player free for the scripted moment").
	# Measured in the game (native probe): READY_FOR_CUTSCENE is false while the player ragdolls and true on
	# foot, in vehicles, with control off, phone up, in a scenario or a cutscene; CAN_PLAYER_START_MISSION was
	# true in all 19 states. The host has no ragdoll or arrest yet, so both read true while the player lives.
	# TODO: false while the player ragdolls / is being arrested / is dead once the host models those states.
	vm.register("IS_PLAYER_READY_FOR_CUTSCENE", func(_v, _t, _a: Array) -> Variant: return 1)
	# IS_PED_RAGDOLL (0x8BF5256C439DF778, probe-eliminated: true only while ragdolling). The host has no ragdoll
	# physics, so no ped ever ragdolls. TODO: true while a ped is in a ragdoll / knocked-down state once it has one.
	# true while a ped stumbles from a shove (ped_events.gd), and while the physics has the body of one that was shot
	# (script_ped_body.gd, 12-24): staggering or falling, not getting up; INFERRED: not of a corpse at rest
	vm.register("IS_PED_RAGDOLL", func(v, _t, a: Array) -> Variant:
		var st: Dictionary = host.entity_state(v.as_int(a[0]))
		return 1 if float(st.get("ragdoll", 0.0)) > 0.0 or st.has("body") and st["body"].ragdolling() else 0)
	vm.register("CAN_PLAYER_START_MISSION", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("GET_PLAYER_WANTED_LEVEL", func(_v, _t, _a: Array) -> Variant: return host.wanted_level())
	vm.register("SET_PLAYER_WANTED_LEVEL", func(v, _t, a: Array) -> Variant:
		host.set_wanted_level(v.as_int(a[1]))
		return null)
	vm.register("SET_PLAYER_WANTED_LEVEL_NOW", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("CLEAR_PLAYER_WANTED_LEVEL", func(_v, _t, _a: Array) -> Variant:
		host.set_wanted_level(0)
		return null)

	vm.register("DOES_ENTITY_EXIST", func(v, _t, a: Array) -> Variant: return 1 if host.entity(v.as_int(a[0])) != null else 0)
	# missions round 26 (natives_pins INFERRED 0xF98CC1C0E657B6CB): an entity the host holds has its drawable (models load
	# whole before an entity is made); map objects from GET_CLOSEST_OBJECT_OF_TYPE included
	vm.register("DOES_ENTITY_HAVE_DRAWABLE", func(v, _t, a: Array) -> Variant: return 1 if host.entity(v.as_int(a[0])) != null else 0)
	# missions round 26 (INFERRED 0xB75A7F8E568F3BE6): (x, y, z, radius, model, scene, anim, dict, blend in, blend out,
	# flags, mover blend) -> BOOL. The map object's part of a synchronized scene (jewelry_setup1's factory door with
	# Lester's lead-in): answered as started; the door's own clip is not played by the host yet (a gap: the door stays shut)
	vm.register("PLAY_SYNCHRONIZED_MAP_ENTITY_ANIM", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("IS_ENTITY_DEAD", func(v, _t, a: Array) -> Variant: return 0 if host.entity(v.as_int(a[0])) != null else 1)
	vm.register("IS_PED_INJURED", func(v, _t, a: Array) -> Variant: return 0 if host.entity(v.as_int(a[0])) != null else 1)
	vm.register("IS_PED_DEAD_OR_DYING", func(v, _t, a: Array) -> Variant: return 0 if host.entity(v.as_int(a[0])) != null else 1)
	vm.register("GET_ENTITY_COORDS", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return [0.0, 0.0, 0.0]
		var p := gpos(n)
		if host.is_ped(v.as_int(a[0])):
			p.y += PED_ROOT_HEIGHT
		var g := to_gta(p)
		return [v.f32(g[0]), v.f32(g[1]), v.f32(g[2])])
	vm.register("SET_ENTITY_COORDS", func(v, _t, a: Array) -> Variant:
		_unseat_warped(host, v.as_int(a[0]))
		host.move_entity(v.as_int(a[0]), to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])))
		return null)
	vm.register("SET_ENTITY_COORDS_NO_OFFSET", func(v, _t, a: Array) -> Variant:
		_unseat_warped(host, v.as_int(a[0]))
		host.move_entity(v.as_int(a[0]), to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])))
		return null)
	vm.register("GET_ENTITY_HEADING", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		return v.f32(fposmod(rad_to_deg(gyaw(n)), 360.0)) if n != null else 0.0)
	vm.register("SET_ENTITY_HEADING", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n != null:
			set_gyaw(n, deg_to_rad(v.as_float(a[1])))
		return null)
	vm.register("FREEZE_ENTITY_POSITION", func(v, _t, a: Array) -> Variant:
		host.freeze_entity(v.as_int(a[0]), v.as_int(a[1]) != 0)
		return null)
	vm.register("SET_ENTITY_VISIBLE", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n != null:
			n.visible = v.as_int(a[1]) != 0
		return null)
	vm.register("IS_ENTITY_VISIBLE", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		return 1 if n != null and n.visible else 0)
	vm.register("GET_ENTITY_MODEL", func(v, _t, a: Array) -> Variant: return host.entity_model(v.as_int(a[0])))
	vm.register("SET_ENTITY_AS_MISSION_ENTITY", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("SET_ENTITY_AS_NO_LONGER_NEEDED", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("IS_ENTITY_AT_COORD", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return 0
		var p := gpos(n)
		if host.is_ped(v.as_int(a[0])):
			p.y += PED_ROOT_HEIGHT  # a ped's coordinates are its root, as GET_ENTITY_COORDS returns them
		var g := to_gta(p)
		var ok: bool = absf(g[0] - v.as_float(a[1])) <= v.as_float(a[4]) and absf(g[1] - v.as_float(a[2])) <= v.as_float(a[5]) \
			and absf(g[2] - v.as_float(a[3])) <= v.as_float(a[6])
		return 1 if ok else 0)
	# how upright an entity stands: its up axis along the world's (1 upright, 0 on its side, -1 upside down)
	vm.register("GET_ENTITY_UPRIGHT_VALUE", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return 0.0
		var b := n.global_transform.basis if n.is_inside_tree() else n.transform.basis
		return v.f32(b.y.normalized().dot(Vector3.UP)))
	# (entity, other entity, size x, y, z (box half-extents, world axes), draw, 3D check, flags)
	vm.register("IS_ENTITY_AT_ENTITY", func(v, _t, a: Array) -> Variant:
		var h1: int = v.as_int(a[0])
		var h2: int = v.as_int(a[1])
		var n1: Node3D = host.entity(h1)
		var n2: Node3D = host.entity(h2)
		if n1 == null or n2 == null:
			return 0
		var p1 := gpos(n1) + Vector3(0, PED_ROOT_HEIGHT if host.is_ped(h1) else 0.0, 0)
		var p2 := gpos(n2) + Vector3(0, PED_ROOT_HEIGHT if host.is_ped(h2) else 0.0, 0)
		var g1 := to_gta(p1)
		var g2 := to_gta(p2)
		var ok: bool = absf(g1[0] - g2[0]) <= v.as_float(a[2]) and absf(g1[1] - g2[1]) <= v.as_float(a[3]) \
			and (v.as_int(a[6]) == 0 or absf(g1[2] - g2[2]) <= v.as_float(a[4]))
		return 1 if ok else 0)

	vm.register("IS_PED_IN_ANY_VEHICLE", func(v, _t, a: Array) -> Variant:
		return 1 if host.ped_vehicle(v.as_int(a[0])) != 0 else 0)
	vm.register("GET_VEHICLE_PED_IS_IN", func(v, _t, a: Array) -> Variant: return host.ped_vehicle(v.as_int(a[0])))
	vm.register("GET_VEHICLE_PED_IS_USING", func(v, _t, a: Array) -> Variant: return host.ped_vehicle(v.as_int(a[0])))
	vm.register("IS_PED_IN_VEHICLE", func(v, _t, a: Array) -> Variant:
		return 1 if host.ped_vehicle(v.as_int(a[0])) == v.as_int(a[1]) and v.as_int(a[1]) != 0 else 0)
	vm.register("IS_PED_MODEL", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity_model(v.as_int(a[0])) == v.as_int(a[1]) else 0)

	vm.register("CREATE_VEHICLE", func(v, t, a: Array) -> Variant:
		return host.own(host.create_vehicle(v.as_int(a[0]), to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), v.as_float(a[4])), t))
	vm.register("DELETE_VEHICLE", func(v, t, a: Array) -> Variant:
		host.delete_entity(v.as_int(v.load_ptr(t, a[0])))
		v.store_ptr(t, a[0], 0)
		return null)
	vm.register("DELETE_ENTITY", func(v, t, a: Array) -> Variant:
		host.delete_entity(v.as_int(v.load_ptr(t, a[0])))
		v.store_ptr(t, a[0], 0)
		return null)
	vm.register("IS_VEHICLE_DRIVEABLE", func(v, _t, a: Array) -> Variant: return 1 if host.entity(v.as_int(a[0])) != null else 0)
	# the vehicle the player is in, else the last one he was in (still existing); 0 when none. carmod_shop finds the car
	# to repair this way (unbound, Los Santos Customs refused every car: "This vehicle cannot be modified")
	vm.register("GET_PLAYERS_LAST_VEHICLE", func(_v, _t, _a: Array) -> Variant: return host.players_last_vehicle())
	# physics bodies: their velocity; script-moved entities (recordings, routes, move tasks): their speed
	# over the last frame (natives_waypoints.advance keeps it)
	vm.register("GET_ENTITY_SPEED", func(v, _t, a: Array) -> Variant:
		var n = host.entity(v.as_int(a[0]))
		if n is RigidBody3D and not (n as RigidBody3D).freeze:
			return v.f32(n.linear_velocity.length())
		return v.f32(float(host.entity_state(v.as_int(a[0])).get("speed", 0.0))) if n != null else 0.0)
	# missions round 28 (natives_pins INFERRED 0x1CE980E99A2A6FB6): the vehicle not moving, by the speed GET_ENTITY_SPEED
	# reads (a body at rest, or a script-moved vehicle the host keeps standing). QC_OLD_VEH_STOPPED=1: unbound (0)
	if OS.get_environment("QC_OLD_VEH_STOPPED") != "1":
		vm.register("IS_VEHICLE_STOPPED", func(v, _t, a: Array) -> Variant:
			var n = host.entity(v.as_int(a[0]))
			if n == null:
				return 0
			var spd := 0.0
			if n is RigidBody3D and not (n as RigidBody3D).freeze:
				spd = (n as RigidBody3D).linear_velocity.length()
			else:
				spd = float(host.entity_state(v.as_int(a[0])).get("speed", 0.0))
			return 1 if spd < 0.1 else 0)
	# the entity's forward axis (GTA +Y turned by its heading), unit length
	vm.register("GET_ENTITY_FORWARD_VECTOR", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return [0.0, 0.0, 0.0]
		var y := gyaw(n)
		return [v.f32(-sin(y)), v.f32(cos(y)), 0.0])
	# (entity, angle in degrees) -> BOOL: the entity's up axis within the angle of the world's (0xE99B9AC112F55D16:
	# ysc_pins; armenian3's stolen-car watch resets its 10 s "stuck" timer while it is true, 0x2EF46)
	var tilt := func(n: Node3D) -> float:
		return rad_to_deg(n.global_basis.y.normalized().angle_to(Vector3.UP)) if n != null and n.is_inside_tree() else 0.0
	var upright := func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		return 1 if n != null and tilt.call(n) <= v.as_float(a[1]) else 0
	vm.register("IS_ENTITY_UPRIGHT", upright)
	vm.register("IS_ENTITY_UPSIDEDOWN", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		return 1 if n != null and tilt.call(n) > 90.0 else 0)
	# convertible roofs: 0 raised, 1 lowering, 2 lowered, 3 raising (nativedb). The roof animation is the vehicle's
	# (not modelled yet); the state runs as the game reports it, a non-instant change taking ROOF_FRAMES frames (2 s).
	const ROOF_FRAMES := 60
	var roof := func(h: int) -> int:
		var st: Dictionary = host.entity_state(h)
		var s: int = int(st.get("roof", 0))
		if (s == 1 or s == 3) and host.vm.frame >= int(st.get("roof_done", 0)):
			s = 2 if s == 1 else 0
			st["roof"] = s
		return s
	vm.register("GET_CONVERTIBLE_ROOF_STATE", func(v, _t, a: Array) -> Variant: return roof.call(v.as_int(a[0])))
	for spec in [["LOWER_CONVERTIBLE_ROOF", 1, 2], ["RAISE_CONVERTIBLE_ROOF", 3, 0]]:
		var moving: int = spec[1]
		var final: int = spec[2]
		vm.register(spec[0], func(v, _t, a: Array) -> Variant:
			var st: Dictionary = host.entity_state(v.as_int(a[0]))
			if v.as_int(a[1]) != 0:
				st["roof"] = final
			elif int(st.get("roof", 0)) != final:
				st["roof"] = moving
				st["roof_done"] = host.vm.frame + ROOF_FRAMES
			return null)
	# no wheel contact model: a vehicle stands on its wheels while it is upright within 30 degrees
	vm.register("IS_VEHICLE_ON_ALL_WHEELS", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		return 1 if n != null and tilt.call(n) <= 30.0 else 0)
	# the vehicle's engine and petrol tank health (the game's -4000..1000, 1000 new; kept per vehicle, no damage model
	# feeds them yet: scripts set them, family1's breakdown to 70, a repair to 1000) and SET_VEHICLE_FIXED (the repair
	# carmod_shop does: body, engine and tank back to 1000, as its own follow-up calls set them, 0x11AF71)
	for part in ["ENGINE", "PETROL_TANK", "BODY"]:
		var key: String = part.to_lower() + "_health"
		vm.register("GET_VEHICLE_%s_HEALTH" % part, func(v, _t, a: Array) -> Variant:
			return v.f32(float(host.entity_state(v.as_int(a[0])).get(key, 1000.0))))
		vm.register("SET_VEHICLE_%s_HEALTH" % part, func(v, _t, a: Array) -> Variant:
			host.entity_state(v.as_int(a[0]))[key] = v.as_float(a[1])
			return null)
	vm.register("SET_VEHICLE_FIXED", func(v, _t, a: Array) -> Variant:
		var st: Dictionary = host.entity_state(v.as_int(a[0]))
		for k in ["engine_health", "petrol_tank_health", "body_health"]:
			st[k] = 1000.0
		if float(st.get("health", 1000.0)) < 1000.0:
			st["health"] = 1000.0
		return null)

# -- STREAMING --------------------------------------------------------------------
static func _install_streaming(vm, host) -> void:
	# Models: requested -> available the next frame if the converter exported
	# them (vehicles today; peds and props as their exports land). Models we
	# cannot provide stay "not loaded" so mission scripts keep waiting rather
	# than spawning nothing; ScriptHost logs them (they are blockers).
	vm.register("REQUEST_MODEL", func(v, _t, a: Array) -> Variant:
		host.request_model(v.as_int(a[0]))
		return null)
	vm.register("HAS_MODEL_LOADED", func(v, _t, a: Array) -> Variant: return 1 if host.model_loaded(v.as_int(a[0])) else 0)
	vm.register("SET_MODEL_AS_NO_LONGER_NEEDED", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("IS_MODEL_IN_CDIMAGE", func(v, _t, a: Array) -> Variant: return 1 if host.model_known(v.as_int(a[0])) else 0)
	vm.register("IS_MODEL_VALID", func(v, _t, a: Array) -> Variant:
		var m: int = v.as_int(a[0])
		return 1 if host.model_known(m) or host.vehicle_type(m) != "" else 0)
	vm.register("IS_MODEL_A_VEHICLE", func(v, _t, a: Array) -> Variant: return 1 if host.is_vehicle_model(v.as_int(a[0])) else 0)
	# IPLs: recorded on the host (the Online extras read them) and switched on the map (MapState: the story-state
	# layers, scripts/world/story_layers.gd)
	vm.register("REQUEST_IPL", func(v, t, a: Array) -> Variant:
		host.ipls[v.read_string(t, a[0]).to_lower()] = true
		MapState.set_ipl(v.read_string(t, a[0]), true, host)
		return null)
	vm.register("REMOVE_IPL", func(v, t, a: Array) -> Variant:
		host.ipls[v.read_string(t, a[0]).to_lower()] = false
		MapState.set_ipl(v.read_string(t, a[0]), false, host)
		return null)
	vm.register("IS_IPL_ACTIVE", func(v, t, a: Array) -> Variant:
		return 1 if MapState.ipl_active_for(host, v.read_string(t, a[0])) else 0)
	# Collision / scene streaming: the Quest streamer loads around the player
	# on its own; report ready once the world says it has loaded.
	# clip dictionaries: exported ones (gamedata/anims) load the frame after the request; others are gaps
	vm.register("REQUEST_ANIM_DICT", func(v, t, a: Array) -> Variant:
		host.request_anim_dict(v.read_string(t, a[0]))
		return null)
	vm.register("HAS_ANIM_DICT_LOADED", func(v, t, a: Array) -> Variant:
		return 1 if host.anim_dict_loaded(v.read_string(t, a[0])) else 0)
	vm.register("REMOVE_ANIM_DICT", func(v, t, a: Array) -> Variant:
		host.anim_dicts.erase(v.read_string(t, a[0]).to_lower())
		ClipDicts.release(v.read_string(t, a[0]), host.get_instance_id())
		return null)
	vm.register("DOES_ANIM_DICT_EXIST", func(v, t, a: Array) -> Variant:
		return 1 if ClipDicts.has_dict(v.read_string(t, a[0])) else 0)
	vm.register("IS_MODEL_A_PED", func(v, _t, a: Array) -> Variant: return 1 if host.is_ped_model(v.as_int(a[0])) else 0)
	for n in ["IS_NEW_LOAD_SCENE_LOADED", "HAS_COLLISION_LOADED_AROUND_ENTITY", "IS_SRL_LOADED",
			"HAS_CLIP_SET_LOADED", "HAS_PTFX_ASSET_LOADED", "HAS_NAMED_PTFX_ASSET_LOADED", "HAS_STREAMED_TEXTURE_DICT_LOADED",
			"HAS_ANIM_SET_LOADED", "HAS_THIS_ADDITIONAL_TEXT_LOADED", "HAS_ADDITIONAL_TEXT_LOADED", "HAS_ACTION_MODE_ASSET_LOADED"]:
		var ready_value := 0 if n == "IS_PLAYER_SWITCH_IN_PROGRESS" else 1
		vm.register(n, func(_v, _t, _a: Array) -> Variant: return ready_value if host.world_ready() else 0)
	for n in ["REQUEST_CLIP_SET", "REQUEST_PTFX_ASSET", "REQUEST_NAMED_PTFX_ASSET", "REQUEST_STREAMED_TEXTURE_DICT",
			"SET_STREAMED_TEXTURE_DICT_AS_NO_LONGER_NEEDED", "REQUEST_ADDITIONAL_TEXT", "REQUEST_COLLISION_AT_COORD",
			"LOAD_SCENE", "SET_FOCUS_POS_AND_VEL", "CLEAR_FOCUS", "PREFETCH_SRL", "REQUEST_ACTION_MODE_ASSET", "REQUEST_ANIM_SET"]:
		vm.register(n, func(_v, _t, _a: Array) -> Variant: return null)
	# a new load scene (NEW_LOAD_SCENE_START / _SPHERE ... NEW_LOAD_SCENE_STOP): active from its start until stopped, as in
	# the game; loaded once the world has streamed (IS_NEW_LOAD_SCENE_LOADED above). SH_Intro_M_Home starts one around
	# Michael's house and restarts it every frame while IS_NEW_LOAD_SCENE_ACTIVE is false (it never reached its intro).
	var load_scene := [false]
	for n in ["NEW_LOAD_SCENE_START", "NEW_LOAD_SCENE_START_SPHERE"]:
		vm.register(n, func(_v, _t, _a: Array) -> Variant:
			load_scene[0] = true
			return 1)
	vm.register("NEW_LOAD_SCENE_STOP", func(_v, _t, _a: Array) -> Variant:
		load_scene[0] = false
		return null)
	vm.register("IS_NEW_LOAD_SCENE_ACTIVE", func(_v, _t, _a: Array) -> Variant: return 1 if load_scene[0] else 0)
