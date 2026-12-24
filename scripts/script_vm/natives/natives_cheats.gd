extends RefCounted
## The cheats round (FORMATS "Cheats round"): the natives the game's cheat_controller (and the phone's dialler in
## appcontacts) call. The cheat list, the phone numbers, the effects and the notifications are the game's scripts;
## what lives in the game's code is here: cheat entry (CheatInput), the PLAYER / MISC effect natives (PlayerAbilities,
## the vehicles' grip, the world's gravity, the time scale), the shape tests the vehicle spawn checks its space with.
##
## The natives this build leaves unnamed are bound by hash below (INFERRED: from the call sites in cheat_controller;
## the evidence per hash is the comment). None of them is a pin of converter/gta5/ysc_pins.py.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

## current-build hash -> nativedb name, INFERRED from cheat_controller (offsets in this build's script)
const INFERRED := {
	# (hash, n) -> BOOL, 33 sites, one per cheat, each beside the PC console's check of the cheat's published string
	# (0x002D11...): 30 of the 33 hashes are the joaat of the cheat's published pad sequence (CheatInput), n its length
	"0x1DBC8A6F227520FD": "HAS_CHEAT_WITH_HASH_BEEN_ACTIVATED",
	# (hash) -> BOOL, 34 sites: joaat("BUZZOFF"), ("COMET"), ("PAINKILLER") ...: the PC console's cheat strings
	"0x4590C086096F07D8": "HAS_PC_CHEAT_WITH_HASH_BEEN_ACTIVATED",
	# (0, 1) -> int after BEGIN_TEXT_COMMAND_THEFEED_POST("CHEAT_ACTIVATED") + the cheat's label; the id is kept in a
	# 10-slot ring (func 0x061A) the cleanup removes with 0xFE3A52C5B7AE3101
	"0x25ABFB435E16C7D9": "END_TEXT_COMMAND_THEFEED_POST_TICKER",
	"0xFE3A52C5B7AE3101": "THEFEED_REMOVE_ITEM",
	# (label) right after the "Cheat activated" ticker (func 0x05E8): the playstats call
	"0xDB98FB9902F6B17C": "PLAYSTATS_CHEAT_APPLIED",
	# () as each lasting cheat takes effect (fast run / swim, invincibility): the stat that marks cheating
	"0xB2C27348224E729C": "STAT_SET_CHEAT_IS_ACTIVE",
	# (ped, 1, 1, 1, 0, 0, 0, 0, 0) with SET_PLAYER_INVINCIBLE(TRUE), all 0 with FALSE (invincibility 0x1047, skyfall)
	"0xD0F1DB0E50B367AD": "SET_ENTITY_PROOFS",
	# (player) every frame while their cheat is on (flaming bullets 0x138B, explosive melee 0x142E, "CHEAT_BANG_BANG"
	# 0x1B88, super jump 0x2C4D)
	"0x6966C09904B48D54": "SET_FIRE_AMMO_THIS_FRAME",
	"0x7F2AA4BA999DE234": "SET_EXPLOSIVE_MELEE_THIS_FRAME",
	"0x35A960C1E2064D55": "SET_EXPLOSIVE_AMMO_THIS_FRAME",
	"0x353BF8D85390AA39": "SET_SUPER_JUMP_THIS_FRAME",
	# (ped, 217, TRUE) beside the super jump each frame: SET_PED_RESET_FLAG's shape (recorded only)
	"0x0FB8E752BCC547A9": "SET_PED_RESET_FLAG",
	# (player, 1.49) / (player, 1.0) in "CHEAT_FAST_SWIM" (0x23AC) and "CHEAT_FAST_RUN" (0x2489, while sprinting)
	"0x289497A4BA9049E0": "SET_SWIM_MULTIPLIER_FOR_PLAYER",
	"0xA52E1AE3848A506B": "SET_RUN_SPRINT_MULTIPLIER_FOR_PLAYER",
	# (1) as "CHEAT_GRAVITY_MOON" shows, (0) when it ends (0x1CB8, 0x1C62)
	"0x446CF90BF0024020": "SET_GRAVITY_LEVEL",
	# () -> int compared with the wanted level before raising it, 0 -> "CHEAT_NOT_NOW" (0x1EE6)
	"0xD6436470CD2C1484": "GET_MAX_WANTED_LEVEL",
	# (player, level -/+ 1, 0) then (player, 0) after "CHEAT_WANTED_DOWN" / "_UP" (0x1E77, 0x1F15, 0x1F1E)
	"0xE20A252886E4FE1D": "SET_PLAYER_WANTED_LEVEL",
	"0x42C9A22D6724F283": "SET_PLAYER_WANTED_LEVEL_NOW",
	# "CHEAT_HEALTH_ARMOR" (0x2082): (player) -> int, (ped) -> int, (ped, the difference): the armour top-up
	"0xD69C6BA96938C9C1": "GET_PLAYER_MAX_ARMOUR",
	"0xE5E6F6EFCE07789A": "GET_PED_ARMOUR",
	"0x2E20E7B6C4BBA61D": "ADD_ARMOUR_TO_PED",
	# "CHEAT_SPECIAL_ABILITY" (0x1F3E): (player model) -> BOOL, (player, 0) -> BOOL, both FALSE -> "CHEAT_NOT_NOW";
	# then (player, TRUE, FALSE)
	"0x10140D9546976B7F": "IS_SPECIAL_ABILITY_UNLOCKED",
	"0x3BBF563E688265AF": "IS_SPECIAL_ABILITY_ENABLED",
	"0x15263A2A8A135DF3": "SPECIAL_ABILITY_FILL_METER",
	# "CHEAT_GIVE_WEAPONS" (0x22CB): (ped, WEAPON_KNIFE / SMG / ASSAULTRIFLE / PUMPSHOTGUN / SNIPERRIFLE / GRENADE / RPG,
	# ammo, equip): the 4-argument weapon gift
	"0x4BD3F83B0D7E1417": "GIVE_DELAYED_WEAPON_TO_PED",
	# the weather cheat (0x2168): (name) then () for each of its nine weathers
	"0xE38A58649E049502": "SET_WEATHER_TYPE_NOW_PERSIST",
	"0xA21EFB60FCA3D0F6": "QC_CHEAT_WEATHER_RELEASE",
	# "CHEAT_SLIDEY_CARS" (0x2588): (vehicle, TRUE) on the player's car, (vehicle, FALSE) when he leaves it
	"0xF8EC8E90E8D24CA7": "SET_VEHICLE_REDUCE_GRIP",
	# the vehicle spawn's space check (func 0x063A): (x1, y1, z1, x2, y2, z2, flags, ped, 0) -> handle, read by
	# GET_SHAPE_TEST_RESULT (the proposals list's best match: SHAPETEST::START_SHAPE_TEST_LOS_PROBE)
	"0x14C30F326F5883DA": "START_SHAPE_TEST_LOS_PROBE",
}

## Unnamed natives of cheat_controller answered with what a running single-player game answers outside a minigame,
## an interior or a cutscene (INFERRED; FORMATS "Cheats round" lists each one's use)
const CONSTANTS := {
	"0x4B7DCB210992A9F7": 0,   # () -> BOOL: TRUE refuses the vehicle spawn, skyfall ("CHEAT_NOT_HERE"), super jump
	"0x7FB6C108C1694163": 0,   # (ped) -> BOOL: TRUE keeps every cheat from being entered (0x2CB8)
	"0x7830326EF9D54DBB": 1,   # (x, y, z) -> BOOL: FALSE refuses the vehicle's spawn point
	"0x9E20DC08879FF3FC": 0,   # (vehicle) -> BOOL: TRUE leaves a car out of the slidey cars
	"0xFE448E8C2209CA31": 0,   # (vehicle, int) -> BOOL: the same filter, the taxi service's car
	"0x24433628C02BED5F": 0,   # (ped) -> BOOL: TRUE keeps the fast run off while sprinting
	"0x9D6DF8F3584AAC2B": 0,   # (ped) -> BOOL: TRUE keeps the fast run on without the sprint
	"0x0E9A1CE27A31950D": 0,   # () -> BOOL: drunk mode's "the camera already shakes" checks
	"0x7F2356076C3D052D": 0,
	"0xDD87838D03B64B0A": 0,   # (cam) -> BOOL
	"0x8960847E5FD7B48F": -1,  # () -> int: the timecycle modifier now / in transition (-1: none)
	"0x765B41E82372AA97": -1,
	"0x5F9F81C08516558E": 0,   # () -> BOOL: the Social Club account checks (func 0x3A0E)
	"0x5BC93955B6EEBC0B": 0,
	"0x762604C40829DB72": 0,   # (player) -> BOOL: only in Online
}

## (no result) unnamed natives with no effect on our side: recorded in host.cheat_log by hash
const RECORDED := ["0xF6ECB54A7941386F", "0x44182C1D103A97D2", "0x9B669C0440D2AB57", "0xC30B691CAD767629",
	"0xB3CAD109683148E3", "0x9AFEC71EEA2F7754", "0xAD0E20104A60B568", "0xDB37962FDFC63FD7", "0xC5EE3F8EC7822462",
	"0x17F06E9D89A05855", "0xE31C735DEE2BF705"]

## (ped) -> BOOL, skyfall (0x0F66): TRUE ends the cheat (the player on the ground or the chute open)
const SKYFALL_DONE := "0x14E25ED5E75102C8"
## (ped) -> BOOL, slow-mo aim (0x0A57): the time scale applies while TRUE and aiming
const AIM_ON_FOOT := "0x5B3431FA66D59A4C"
## REDUCE_GRIP: the tyres' grip share (INFERRED: the game's reduced-grip tyre model is code; cars slide as on ice)
const REDUCE_GRIP_SHARE := 0.35

static func install(vm, host) -> void:
	_entry(vm, host)
	_effects(vm, host)
	_queries(vm, host)
	for k in CONSTANTS:
		var value: int = CONSTANTS[k]
		vm.register(k, func(_v, _t, _a: Array) -> Variant: return value)
	for k in RECORDED:
		var key: String = k
		vm.register(k, func(_v, _t, _a: Array) -> Variant:
			host.cheat_log.push_back([key])
			return null)
	if vm.has_method("register_alias"):
		for k in INFERRED:
			vm.register_alias(k, INFERRED[k])

static func _b(x: bool) -> int:
	return 1 if x else 0

# -- entry -------------------------------------------------------------------------------------------------------------
static func _entry(vm, host) -> void:
	vm.register("HAS_CHEAT_WITH_HASH_BEEN_ACTIVATED", func(v, _t, a: Array) -> Variant:
		return _b(host.cheat_input.check_sequence(v.as_int(a[0]), v.as_int(a[1]))))
	vm.register("HAS_PC_CHEAT_WITH_HASH_BEEN_ACTIVATED", func(v, _t, a: Array) -> Variant:
		return _b(host.cheat_input.check_text(v.as_int(a[0]))))
	vm.register("PLAYSTATS_CHEAT_APPLIED", func(v, t, a: Array) -> Variant:
		host.cheat_log.push_back(["applied", v.read_string(t, a[0])])
		return null)
	vm.register("STAT_SET_CHEAT_IS_ACTIVE", func(_v, _t, _a: Array) -> Variant:
		host.cheats_used = true
		return null)
	vm.register("THEFEED_REMOVE_ITEM", func(v, _t, a: Array) -> Variant:
		host.ui_calls.push_back({"kind": "feed_remove", "id": v.as_int(a[0]), "frame": v.frame})
		host.ui_called.emit("feed_remove", {"id": v.as_int(a[0])})
		return null)

# -- effects -----------------------------------------------------------------------------------------------------------
static func _effects(vm, host) -> void:
	var c: ScriptCombat = host.combat
	var world3d := func() -> World3D:
		return host.get_viewport().world_3d if host.is_inside_tree() and host.get_viewport() != null else null
	vm.register("SET_TIME_SCALE", func(v, _t, a: Array) -> Variant:
		PlayerAbilities.set_time_scale(v.as_float(a[0]))
		return null)
	vm.register("SET_GRAVITY_LEVEL", func(v, _t, a: Array) -> Variant:
		PlayerAbilities.set_gravity_level(v.as_int(a[0]), world3d.call())
		return null)
	vm.register("SET_SUPER_JUMP_THIS_FRAME", func(_v, _t, _a: Array) -> Variant:
		PlayerAbilities.set_super_jump_this_frame()
		return null)
	vm.register("SET_EXPLOSIVE_AMMO_THIS_FRAME", func(_v, _t, _a: Array) -> Variant:
		PlayerAbilities.set_explosive_ammo_this_frame()
		return null)
	vm.register("SET_FIRE_AMMO_THIS_FRAME", func(_v, _t, _a: Array) -> Variant:
		PlayerAbilities.set_fire_ammo_this_frame()
		return null)
	vm.register("SET_EXPLOSIVE_MELEE_THIS_FRAME", func(_v, _t, _a: Array) -> Variant:
		PlayerAbilities.set_explosive_melee_this_frame()
		return null)
	vm.register("SET_RUN_SPRINT_MULTIPLIER_FOR_PLAYER", func(v, _t, a: Array) -> Variant:
		PlayerAbilities.run_multiplier = clampf(v.as_float(a[1]), 1.0, PlayerAbilities.MULTIPLIER_MAX)
		return null)
	vm.register("SET_SWIM_MULTIPLIER_FOR_PLAYER", func(v, _t, a: Array) -> Variant:
		PlayerAbilities.swim_multiplier = clampf(v.as_float(a[1]), 1.0, PlayerAbilities.MULTIPLIER_MAX)
		return null)
	vm.register("SET_PED_RESET_FLAG", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).get_or_add("reset_flags", {})[v.as_int(a[1])] = v.frame
		return null)
	vm.register("SET_PLAYER_INVINCIBLE", func(v, _t, a: Array) -> Variant:
		c.set_invincible(host.player_handle(), v.as_int(a[1]) != 0)
		return null)
	vm.register("GET_PLAYER_INVINCIBLE", func(_v, _t, _a: Array) -> Variant:
		return _b(bool(host.entity_state(host.player_handle()).get("invincible", false))))
	vm.register("SET_ENTITY_PROOFS", func(v, _t, a: Array) -> Variant:
		var p := []
		for i in range(1, mini(a.size(), 9)):
			p.push_back(v.as_int(a[i]) != 0)
		host.entity_state(v.as_int(a[0]))["proofs"] = p
		return null)
	vm.register("GET_PLAYER_MAX_ARMOUR", func(_v, _t, _a: Array) -> Variant: return 100)
	vm.register("SET_PLAYER_MAX_ARMOUR", func(_v, _t, _a: Array) -> Variant: return null)
	# the special ability (Michael's bullet time, Franklin's driving focus, Trevor's rage): the meter only, the
	# abilities themselves are not modelled yet (FORMATS "Cheats round", open)
	vm.register("IS_SPECIAL_ABILITY_UNLOCKED", func(v, _t, a: Array) -> Variant:
		return _b(not host.special_locked.has(v.as_int(a[0]) & 0xFFFFFFFF)))
	vm.register("SPECIAL_ABILITY_LOCK", func(v, _t, a: Array) -> Variant:
		host.special_locked[v.as_int(a[0]) & 0xFFFFFFFF] = true
		return null)
	vm.register("SPECIAL_ABILITY_UNLOCK", func(v, _t, a: Array) -> Variant:
		host.special_locked.erase(v.as_int(a[0]) & 0xFFFFFFFF)
		return null)
	vm.register("IS_SPECIAL_ABILITY_ENABLED", func(_v, _t, _a: Array) -> Variant: return _b(host.special_enabled))
	vm.register("ENABLE_SPECIAL_ABILITY", func(v, _t, a: Array) -> Variant:
		host.special_enabled = v.as_int(a[1]) != 0
		return null)
	vm.register("SPECIAL_ABILITY_FILL_METER", func(_v, _t, _a: Array) -> Variant:
		host.special_meter = 1.0
		return null)
	vm.register("SPECIAL_ABILITY_DEPLETE_METER", func(_v, _t, _a: Array) -> Variant:
		host.special_meter = 0.0
		return null)
	vm.register("IS_SPECIAL_ABILITY_METER_FULL", func(_v, _t, _a: Array) -> Variant: return _b(host.special_meter >= 1.0))
	vm.register("GIVE_DELAYED_WEAPON_TO_PED", func(v, _t, a: Array) -> Variant:
		give_weapon(host, v.as_int(a[0]), v.as_int(a[1]), v.as_int(a[2]), v.as_int(a[3]) != 0)
		return null)
	# (ped, weapon, ammo, hidden, force in hand): natives_mission's record, and the player's rig carries it
	vm.register("GIVE_WEAPON_TO_PED", func(v, _t, a: Array) -> Variant:
		give_weapon(host, v.as_int(a[0]), v.as_int(a[1]), v.as_int(a[2]), a.size() > 4 and v.as_int(a[4]) != 0)
		return null)
	vm.register("REMOVE_WEAPON_FROM_PED", func(v, _t, a: Array) -> Variant:
		var ped: int = v.as_int(a[0])
		var st: Dictionary = host.entity_state(ped)
		var h: int = v.as_int(a[1])
		(st.get_or_add("weapons", {}) as Dictionary).erase(h)
		(st.get_or_add("gadgets", {}) as Dictionary).erase(h & 0xFFFFFFFF)
		if ped == host.player_handle() and (h & 0xFFFFFFFF) == PlayerAbilities.PARACHUTE:
			PlayerAbilities.has_parachute = false
		return null)
	vm.register("QC_CHEAT_WEATHER_RELEASE", func(_v, _t, _a: Array) -> Variant:
		host.weather_release_at = host.clock_minutes()
		return null)
	vm.register("SET_VEHICLE_REDUCE_GRIP", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		host.entity_state(v.as_int(a[0]))["reduce_grip"] = v.as_int(a[1]) != 0
		if n != null and "grip_scale" in n:
			n.set("grip_scale", REDUCE_GRIP_SHARE if v.as_int(a[1]) != 0 else 1.0)
		return null)
	# the camera shakes (drunk mode's DRUNK_SHAKE): VR-FORCED, the headset's view is never shaken (it is the
	# player's own head); the calls are kept for the log
	for n in ["SHAKE_GAMEPLAY_CAM", "SHAKE_CAM", "STOP_GAMEPLAY_CAM_SHAKING", "STOP_CAM_SHAKING",
			"STOP_SCRIPT_GLOBAL_SHAKING", "SHAKE_SCRIPT_GLOBAL", "SET_GAMEPLAY_CAM_SHAKE_AMPLITUDE"]:
		var nm: String = n
		vm.register(n, func(_v, _t, _a: Array) -> Variant:
			host.cheat_log.push_back([nm])
			return null)
	vm.register("IS_SCRIPT_GLOBAL_SHAKING", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("IS_GAMEPLAY_CAM_SHAKING", func(_v, _t, _a: Array) -> Variant: return 0)
	# (entity, type, x, y, z, ox, oy, oz, bone, local, ignore up, scale by mass, network, ...): skyfall pushes the
	# falling player forward; a rigid body gets the impulse, the player rig its velocity
	vm.register("APPLY_FORCE_TO_ENTITY", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return null
		var f := Vector3(v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4]))
		var local: bool = a.size() > 9 and v.as_int(a[9]) != 0
		var g := NativesWorld.to_godot(f.x, f.y, f.z)
		if local:
			g = n.global_basis * g
		if n is RigidBody3D:
			(n as RigidBody3D).apply_central_impulse(g)
		elif n is CharacterBody3D:
			(n as CharacterBody3D).velocity += g * 0.02
		return null)
	vm.register(SKYFALL_DONE, func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n is CharacterBody3D:
			return _b((n as CharacterBody3D).is_on_floor())
		return 1)
	# the player's free fall and parachute (PlayerFall): GET_PED_PARACHUTE_STATE -1 none, 0 free fall, 2 canopy open
	var fall_of := func(h: int) -> Variant:
		var n: Node3D = host.entity(h)
		return n.get("fall") if n != null and h == host.player_handle() else null
	vm.register("IS_PED_IN_PARACHUTE_FREE_FALL", func(v, _t, a: Array) -> Variant:
		var f: Variant = fall_of.call(v.as_int(a[0]))
		return _b(f is PlayerFall and (f as PlayerFall).state == PlayerFall.State.FREE_FALL))
	vm.register("GET_PED_PARACHUTE_STATE", func(v, _t, a: Array) -> Variant:
		var f: Variant = fall_of.call(v.as_int(a[0]))
		if not (f is PlayerFall) or not (f as PlayerFall).active():
			return -1
		return 0 if (f as PlayerFall).state == PlayerFall.State.FREE_FALL else 2)
	vm.register(AIM_ON_FOOT, func(v, _t, a: Array) -> Variant:
		return _b(host.ped_vehicle(v.as_int(a[0])) == 0))

# -- queries -----------------------------------------------------------------------------------------------------------
static func _queries(vm, host) -> void:
	# shape tests: a ray through the physics world at once (the game's asynchronous test answers within a frame or
	# two; this one is ready when asked). Result: (handle, &hit, &end xyz, &normal xyz, &entity) -> status 2 (ready)
	vm.register("START_SHAPE_TEST_LOS_PROBE", func(v, _t, a: Array) -> Variant:
		var from := NativesWorld.to_godot(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var to := NativesWorld.to_godot(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5]))
		return host.shape_test(from, to, v.as_int(a[7])))
	vm.register("START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE", func(v, _t, a: Array) -> Variant:
		var from := NativesWorld.to_godot(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var to := NativesWorld.to_godot(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5]))
		return host.shape_test(from, to, v.as_int(a[7])))
	vm.register("GET_SHAPE_TEST_RESULT", func(v, t, a: Array) -> Variant:
		var r: Dictionary = host.shape_tests.get(v.as_int(a[0]), {})
		if r.is_empty():
			return 0  # SHAPETEST_STATUS_NONEXISTENT
		var hit: bool = r.get("hit", false)
		v.store_ptr(t, a[1], 1 if hit else 0)
		var p: Vector3 = r.get("pos", Vector3.ZERO)
		var gp := NativesWorld.to_gta(p)
		var nrm: Vector3 = r.get("normal", Vector3.UP)
		var gn := [nrm.x, -nrm.z, nrm.y]
		for i in 3:
			v.store_ptr(t, a[2] + i * 8, v.f32(gp[i]))
			v.store_ptr(t, a[3] + i * 8, v.f32(gn[i]))
		v.store_ptr(t, a[4], int(r.get("entity", 0)))
		host.shape_tests.erase(v.as_int(a[0]))
		return 2)
	# (model, &min, &max): the model's bounding box; vehicles from their exported size, else a 2 x 5 x 1.5 m car
	vm.register("GET_MODEL_DIMENSIONS", func(v, t, a: Array) -> Variant:
		var ext: Vector3 = host.model_extent(v.as_int(a[0]))
		var mn := [-ext.x * 0.5, -ext.y * 0.5, 0.0]
		var mx := [ext.x * 0.5, ext.y * 0.5, ext.z]
		for i in 3:
			v.store_ptr(t, a[1] + i * 8, v.f32(mn[i]))
			v.store_ptr(t, a[2] + i * 8, v.f32(mx[i]))
		return null)
	# (entity, &slot) -> the script that owns the entity ("" when none: the population's)
	vm.register("GET_ENTITY_SCRIPT", func(v, _t, a: Array) -> Variant:
		var owner: String = str(host.entity_state(v.as_int(a[0])).get("script", ""))
		return v.string_ptr(owner) if owner != "" else 0)

## A weapon for a ped; for the player, carried by the rig's weapons (PlayerWeapons) with the ammo given.
static func give_weapon(host, ped: int, weapon_hash: int, rounds: int, equip: bool) -> void:
	var st: Dictionary = host.entity_state(ped)
	var w: Dictionary = st.get_or_add("weapons", {})
	w[weapon_hash] = int(w.get(weapon_hash, 0)) + maxi(rounds, 0)
	if (weapon_hash & 0xFFFFFFFF) == PlayerAbilities.PARACHUTE:
		if ped == host.player_handle():
			PlayerAbilities.has_parachute = true
		return   # a gadget, not a weapon in the hand
	if equip or not st.has("weapon"):
		st["weapon"] = weapon_hash
	if ped == host.player_handle() and host.player != null:
		var pw = host.player.get_node_or_null("Weapons")
		var nm := ScriptCombat.weapon_name(weapon_hash)
		if pw != null and nm != "" and pw.has_method("give_weapon"):
			pw.give_weapon(nm)
			if pw.has_method("add_ammo"):
				pw.add_ammo(nm, rounds)
	else:
		host.combat.arm(ped)
