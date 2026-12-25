extends RefCounted
## Health, damage, relationship groups, combat tasks and the wanted level (ScriptHost.combat:
## script_combat.gd; the player's side: scripts/combat PlayerHealth / Wanted). Signatures follow nativedb
## (b2944+ arities where they grew: SET_ENTITY_HEALTH takes 4 arguments). Many of these are unnamed in this
## build; gta5/ysc_pins.py names the ones on the armenian2 path, with their call-site evidence.
## Natives that only exist for GTA Online stay unbound.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

static func install(vm, host) -> void:
	_health(vm, host)
	_relationships(vm, host)
	_combat(vm, host)
	_wanted(vm, host)

static func _b(x: bool) -> int:
	return 1 if x else 0

# -- health / damage --------------------------------------------------------------------------------------------
static func _health(vm, host) -> void:
	var c: ScriptCombat = host.combat
	vm.register("GET_ENTITY_HEALTH", func(v, _t, a: Array) -> Variant: return int(round(c.health(v.as_int(a[0])))))
	vm.register("SET_ENTITY_HEALTH", func(v, _t, a: Array) -> Variant:
		c.set_health(v.as_int(a[0]), float(v.as_int(a[1])))
		return null)
	vm.register("GET_ENTITY_MAX_HEALTH", func(v, _t, a: Array) -> Variant: return int(c.max_health(v.as_int(a[0]))))
	var set_max := func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["max_health"] = float(v.as_int(a[1]))
		return null
	vm.register("SET_ENTITY_MAX_HEALTH", set_max)
	vm.register("SET_PED_MAX_HEALTH", set_max)
	vm.register("GET_PED_MAX_HEALTH", func(v, _t, a: Array) -> Variant: return int(c.max_health(v.as_int(a[0]))))
	vm.register("ADD_ARMOUR_TO_PED", func(v, _t, a: Array) -> Variant:
		c.set_armour(v.as_int(a[0]), minf(c.armour(v.as_int(a[0])) + v.as_int(a[1]), 100.0))
		return null)
	vm.register("SET_PED_ARMOUR", func(v, _t, a: Array) -> Variant:
		c.set_armour(v.as_int(a[0]), float(v.as_int(a[1])))
		return null)
	vm.register("GET_PED_ARMOUR", func(v, _t, a: Array) -> Variant: return int(c.armour(v.as_int(a[0]))))
	vm.register("IS_ENTITY_DEAD", func(v, _t, a: Array) -> Variant: return _b(c.is_dead(v.as_int(a[0]))))
	vm.register("IS_PED_INJURED", func(v, _t, a: Array) -> Variant: return _b(c.is_dead(v.as_int(a[0]))))
	vm.register("IS_PED_DEAD_OR_DYING", func(v, _t, a: Array) -> Variant: return _b(c.is_dead(v.as_int(a[0]))))
	vm.register("IS_PED_FATALLY_INJURED", func(v, _t, a: Array) -> Variant: return _b(c.is_dead(v.as_int(a[0]))))
	vm.register("IS_PLAYER_DEAD", func(_v, _t, _a: Array) -> Variant: return _b(c.is_dead(host.player_handle())))
	# a vehicle stays driveable until it is destroyed (its health record at 0: explosions, ScriptCombat)
	vm.register("IS_VEHICLE_DRIVEABLE", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		return _b(host.entity(h) != null and float(host.entity_state(h).get("health", 1000.0)) > 0.0))
	# missions round 30: (plane) -> BOOL, intact while it is driveable (no per-part plane damage modelled: a wreck has
	# lost them); trevor2's wing ride and the cargo plane's chase fail "The plane was badly damaged" on false
	vm.register("ARE_PLANE_PROPELLERS_INTACT", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		return _b(host.entity(h) != null and float(host.entity_state(h).get("health", 1000.0)) > 0.0))
	# (the same for the landing gear: trevor2 fails "The plane's landing gear was badly damaged" on false)
	vm.register("IS_PLANE_LANDING_GEAR_INTACT", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		return _b(host.entity(h) != null and float(host.entity_state(h).get("health", 1000.0)) > 0.0))
	vm.register("SET_ENTITY_INVINCIBLE", func(v, _t, a: Array) -> Variant:
		c.set_invincible(v.as_int(a[0]), v.as_int(a[1]) != 0)
		return null)
	vm.register("SET_ENTITY_CAN_BE_DAMAGED", func(v, _t, a: Array) -> Variant:
		c.set_invincible(v.as_int(a[0]), v.as_int(a[1]) == 0)
		return null)
	# (entity, damager, p2) -> BOOL: damaged by that entity since the record was last cleared
	vm.register("HAS_ENTITY_BEEN_DAMAGED_BY_ENTITY", func(v, _t, a: Array) -> Variant:
		return _b(host.entity_state(v.as_int(a[0])).get("damaged_by", {}).has(v.as_int(a[1]))))
	vm.register("HAS_ENTITY_BEEN_DAMAGED_BY_ANY_PED", func(v, _t, a: Array) -> Variant:
		return _b(host.entity_state(v.as_int(a[0])).get("damaged_by", {}).has(-1)))
	vm.register("HAS_ENTITY_BEEN_DAMAGED_BY_ANY_VEHICLE", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("HAS_ENTITY_BEEN_DAMAGED_BY_ANY_OBJECT", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("CLEAR_ENTITY_LAST_DAMAGE_ENTITY", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).erase("damaged_by")
		return null)
	# (ped, weapon hash, weapon type) -> BOOL: weapon 0 with a type: any weapon (the type groups are not kept)
	var by_weapon := func(v, _t, a: Array) -> Variant:
		var d: Dictionary = host.entity_state(v.as_int(a[0])).get("damaged_by", {})
		var w: int = YscVm.wrap32(v.as_int(a[1]))
		if w == 0:
			return _b(not d.is_empty())
		for k in d:
			if YscVm.wrap32(int(d[k])) == w:
				return 1
		return 0
	vm.register("HAS_PED_BEEN_DAMAGED_BY_WEAPON", by_weapon)
	vm.register("HAS_ENTITY_BEEN_DAMAGED_BY_WEAPON", by_weapon)
	vm.register("CLEAR_PED_LAST_WEAPON_DAMAGE", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).erase("damaged_by")
		return null)
	vm.register("CLEAR_ENTITY_LAST_WEAPON_DAMAGE", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).erase("damaged_by")
		return null)
	vm.register("GET_PED_SOURCE_OF_DEATH", func(v, _t, a: Array) -> Variant:
		return int(host.entity_state(v.as_int(a[0])).get("death", {}).get("source", 0)))
	vm.register("GET_PED_CAUSE_OF_DEATH", func(v, _t, a: Array) -> Variant:
		return int(host.entity_state(v.as_int(a[0])).get("death", {}).get("weapon", 0)))
	vm.register("GET_PED_TIME_OF_DEATH", func(v, _t, a: Array) -> Variant:
		return int(host.entity_state(v.as_int(a[0])).get("death", {}).get("frame", 0)))
	# (ped, damage, armour first, ...)
	vm.register("APPLY_DAMAGE_TO_PED", func(v, _t, a: Array) -> Variant:
		c.damage(v.as_int(a[0]), float(v.as_int(a[1])), 0, 0)
		return null)
	vm.register("EXPLODE_PED_HEAD", func(v, _t, a: Array) -> Variant:
		c.damage(v.as_int(a[0]), 1000.0, 0, v.as_int(a[1]))
		return null)
	# (ped, bits): 1 << eRagdollBlockingFlags; script_shot.gd reads the bullets' bit. Like SET_PED_CAN_RAGDOLL below, by
	# name only: their hashes in this build are not known, so the game's scripts do not reach them yet
	vm.register("SET_RAGDOLL_BLOCKING_FLAGS", func(v, _t, a: Array) -> Variant:
		var st: Dictionary = host.entity_state(v.as_int(a[0]))
		st["ragdoll_block"] = int(st.get("ragdoll_block", 0)) | v.as_int(a[1])
		return null)
	vm.register("CLEAR_RAGDOLL_BLOCKING_FLAGS", func(v, _t, a: Array) -> Variant:
		var st: Dictionary = host.entity_state(v.as_int(a[0]))
		st["ragdoll_block"] = int(st.get("ragdoll_block", 0)) & ~v.as_int(a[1])
		return null)
	for n in ["SET_PED_SUFFERS_CRITICAL_HITS", "SET_PED_CAN_RAGDOLL", "SET_PED_CAN_RAGDOLL_FROM_PLAYER_IMPACT",
			"SET_PED_DIES_WHEN_INJURED", "SET_PED_DIES_IN_WATER", "SET_PED_CAN_BE_TARGETTED", "SET_PED_DROPS_WEAPONS_WHEN_DEAD",
			"SET_PED_CONFIG_FLAG", "SET_ENTITY_PROOFS", "SET_PED_CAN_BE_KNOCKED_OFF_VEHICLE", "SET_PED_GET_OUT_UPSIDE_DOWN_VEHICLE",
			"SET_PED_CAN_SWITCH_WEAPON", "SET_PED_INFINITE_AMMO_CLIP", "SET_PED_INFINITE_AMMO", "SET_PED_SEEING_RANGE",
			"SET_PED_HEARING_RANGE", "SET_PED_COMBAT_ABILITY", "SET_PED_COMBAT_RANGE", "SET_PED_COMBAT_MOVEMENT",
			"SET_COMBAT_FLOAT", "SET_PED_FIRING_PATTERN", "SET_PED_SHOOT_RATE", "SET_PED_TO_INFORM_RESPECTED_FRIENDS",
			"SET_PED_FLEE_ATTRIBUTES", "SET_PED_TARGET_LOSS_RESPONSE", "REGISTER_TARGET", "SET_PED_COMBAT_ATTRIBUTES"]:
		var key: String = n
		vm.register(key, func(v, _t, a: Array) -> Variant:
			if a.size() >= 2:
				host.entity_state(v.as_int(a[0])).get_or_add("combat_settings", {})[key + (":%d" % v.as_int(a[1]) if a.size() > 2 else "")] = a[a.size() - 1]
			return null)

# -- relationship groups -------------------------------------------------------------------------------------------
static func _relationships(vm, host) -> void:
	var c: ScriptCombat = host.combat
	var set_group := func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["rel_group"] = YscVm.wrap32(v.as_int(a[1]))
		return null
	vm.register("SET_PED_RELATIONSHIP_GROUP_HASH", set_group)
	vm.register("SET_PED_RELATIONSHIP_GROUP_DEFAULT_HASH", set_group)
	vm.register("GET_PED_RELATIONSHIP_GROUP_HASH", func(v, _t, a: Array) -> Variant: return c.group_of(v.as_int(a[0])))
	vm.register("GET_PED_RELATIONSHIP_GROUP_DEFAULT_HASH", func(v, _t, a: Array) -> Variant: return c.group_of(v.as_int(a[0])))
	vm.register("GET_RELATIONSHIP_BETWEEN_PEDS", func(v, _t, a: Array) -> Variant: return c.relationship(v.as_int(a[0]), v.as_int(a[1])))
	vm.register("REMOVE_RELATIONSHIP_GROUP", func(v, _t, a: Array) -> Variant:
		host.relationships.get_or_add("groups", {}).erase(YscVm.wrap32(v.as_int(a[0])))
		return null)
	vm.register("DOES_RELATIONSHIP_GROUP_EXIST", func(v, _t, a: Array) -> Variant:
		return _b(host.relationships.get("groups", {}).has(YscVm.wrap32(v.as_int(a[0])))))

# -- combat tasks -----------------------------------------------------------------------------------------------------
static func _combat(vm, host) -> void:
	var c: ScriptCombat = host.combat
	# (ped, target, p2, p3)
	vm.register("TASK_COMBAT_PED", func(v, _t, a: Array) -> Variant:
		c.order(v.as_int(a[0]), {"kind": "ped", "target": v.as_int(a[1]), "ms": -1})
		return null)
	# the hash natives_pins INFERRED (11-15): the random events' scripts only (natives_waypoints.re_task_scope);
	# QC_OLD_RE_TASKS=1: unbound everywhere, as before
	vm.register("TASK_COMBAT_PED_RE", func(v, t, a: Array) -> Variant:
		var nw: GDScript = load("res://scripts/script_vm/natives/natives_waypoints.gd")
		if nw.old_re_tasks() or not nw.re_task_scope(t, v):
			return null
		c.order(v.as_int(a[0]), {"kind": "ped", "target": v.as_int(a[1]), "ms": -1})
		return null)
	vm.register("TASK_COMBAT_PED_TIMED", func(v, _t, a: Array) -> Variant:
		c.order(v.as_int(a[0]), {"kind": "ped", "target": v.as_int(a[1]), "ms": v.as_int(a[2])})
		return null)
	# (ped, radius, flags)
	vm.register("TASK_COMBAT_HATED_TARGETS_AROUND_PED", func(v, _t, a: Array) -> Variant:
		c.order(v.as_int(a[0]), {"kind": "hated", "radius": v.as_float(a[1]), "ms": -1})
		return null)
	# (ped, radius, time ms, flags)
	vm.register("TASK_COMBAT_HATED_TARGETS_AROUND_PED_TIMED", func(v, _t, a: Array) -> Variant:
		c.order(v.as_int(a[0]), {"kind": "hated", "radius": v.as_float(a[1]), "ms": v.as_int(a[2])})
		return null)
	# (ped, x, y, z, radius, flags)
	vm.register("TASK_COMBAT_HATED_TARGETS_IN_AREA", func(v, _t, a: Array) -> Variant:
		c.order(v.as_int(a[0]), {"kind": "hated", "radius": v.as_float(a[4]), "ms": -1})
		return null)
	# (ped, x, y, z, duration ms, firing pattern)
	vm.register("TASK_SHOOT_AT_COORD", func(v, _t, a: Array) -> Variant:
		c.order(v.as_int(a[0]), {"kind": "coord", "pos": NativesWorld.to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])),
			"ms": v.as_int(a[4])})
		return null)
	# (ped, target, duration ms, firing pattern)
	vm.register("TASK_SHOOT_AT_ENTITY", func(v, _t, a: Array) -> Variant:
		c.order(v.as_int(a[0]), {"kind": "ped", "target": v.as_int(a[1]), "ms": v.as_int(a[2])})
		return null)
	# (ped, target) -> BOOL; target 0: in any combat
	vm.register("IS_PED_IN_COMBAT", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		if not c.in_combat(h):
			return 0
		return _b(v.as_int(a[1]) == 0 or int(host.entity_state(h).combat.get("target", 0)) == v.as_int(a[1])))
	vm.register("SET_PED_ACCURACY", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["accuracy"] = v.as_int(a[1])
		return null)
	vm.register("GET_PED_ACCURACY", func(v, _t, a: Array) -> Variant:
		return int(host.entity_state(v.as_int(a[0])).get("accuracy", ScriptCombat.DEFAULT_ACCURACY)))
	# (ped, x, y, z, radius, p5, p6)
	vm.register("SET_PED_SPHERE_DEFENSIVE_AREA", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["defensive_sphere"] = [NativesWorld.to_godot(v.as_float(a[1]), v.as_float(a[2]),
			v.as_float(a[3])), v.as_float(a[4])]
		return null)
	vm.register("REMOVE_PED_DEFENSIVE_AREA", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).erase("defensive_sphere")
		return null)
	# inside a sequence: the ped ignores (1) / responds to (0) events from that step on (the flag, kept)
	vm.register("TASK_SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", func(v, _t, a: Array) -> Variant:
		if v.as_int(a[0]) != 0:
			host.entity_state(v.as_int(a[0]))["SET_BLOCKING_OF_NON_TEMPORARY_EVENTS"] = v.as_int(a[1]) != 0
		return null)
	vm.register("IS_PED_SHOOTING", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		if h == host.player_handle():
			return _b(host.control_state(24, 0))  # INPUT_ATTACK held
		return _b(c.in_combat(h)))

# -- wanted level (the player's Wanted when the combat stack runs, else the host's record) ---------------------------
static func _wanted(vm, host) -> void:
	vm.register("GET_PLAYER_WANTED_LEVEL", func(_v, _t, _a: Array) -> Variant: return host.wanted_level())
	vm.register("SET_PLAYER_WANTED_LEVEL", func(v, _t, a: Array) -> Variant:
		host.set_wanted_level(mini(v.as_int(a[1]), host.max_wanted_level))
		return null)
	vm.register("SET_PLAYER_WANTED_LEVEL_NO_DROP", func(v, _t, a: Array) -> Variant:
		host.set_wanted_level(mini(v.as_int(a[1]), host.max_wanted_level))
		return null)
	vm.register("SET_PLAYER_WANTED_LEVEL_NOW", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("CLEAR_PLAYER_WANTED_LEVEL", func(_v, _t, _a: Array) -> Variant:
		host.set_wanted_level(0)
		return null)
	vm.register("IS_PLAYER_WANTED_LEVEL_GREATER", func(v, _t, a: Array) -> Variant: return _b(host.wanted_level() > v.as_int(a[1])))
	vm.register("SET_MAX_WANTED_LEVEL", func(v, _t, a: Array) -> Variant:
		host.max_wanted_level = v.as_int(a[0])
		var w = host.wanted_node()
		if w != null:
			w.max_level = clampi(host.max_wanted_level, 0, 5)
			if w.level > w.max_level:
				w.set_level(w.max_level)
		return null)
	vm.register("GET_MAX_WANTED_LEVEL", func(_v, _t, _a: Array) -> Variant: return host.max_wanted_level)
	vm.register("SET_POLICE_IGNORE_PLAYER", func(v, _t, a: Array) -> Variant:
		host.police_ignore = v.as_int(a[1]) != 0
		var w = host.wanted_node()
		if w != null:
			w.police_ignore = host.police_ignore
		return null)
	for n in ["SET_WANTED_LEVEL_MULTIPLIER", "SET_PLAYER_WANTED_CENTRE_POSITION", "SET_DISPATCH_COPS_FOR_PLAYER",
			"SET_WANTED_LEVEL_DIFFICULTY", "RESET_WANTED_LEVEL_DIFFICULTY", "SET_EVERYONE_IGNORE_PLAYER"]:
		vm.register(n, func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("ARE_PLAYER_STARS_GREYED_OUT", func(_v, _t, _a: Array) -> Variant:
		var w = host.wanted_node()
		return _b(w != null and not bool(w.seen)))
