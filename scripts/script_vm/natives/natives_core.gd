extends RefCounted
## Missions round 11, the shared core: natives at least 90% of the story missions reach (the shared library compiled
## into every mission: docs/MISSIONS.md "Most-needed missing natives"). The names this build has (nativedb, pins);
## the unnamed hashes of the core that this round names are aliased in natives_pins.gd (INFERRED) and resolve to the
## implementations here or elsewhere. Each answer is the single-player game's: what a running story game answers
## when nothing on our side models more (stated per native).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const VehicleGround := preload("res://scripts/script_vm/vehicle_ground.gd")

const INPUT_SPRINT := 21
const INPUT_AIM := 25
const DECOR_TYPES := {1: "float", 2: "bool", 3: "int", 5: "time"}  # DECOR_REGISTER's types (gta5.ysc_pins_bulk)

static func install(vm, host) -> void:
	_decorators(vm, host)
	_profile(vm, host)
	_entities(vm, host)
	_peds(vm, host)
	_vehicles(vm, host)
	_misc(vm, host)

static func _s(v, t, p) -> String:
	return v.read_string(t, p)

# -- DECORATOR: name -> value per entity; DECOR_REGISTER's table answers DECOR_IS_REGISTERED_AS_TYPE ------------------
static func _decorators(vm, host) -> void:
	var types: Dictionary = host.decor_types
	vm.register("DECOR_REGISTER", func(v, t, a: Array) -> Variant:
		types[_s(v, t, a[0])] = v.as_int(a[1])
		return null)
	vm.register("DECOR_REGISTER_LOCK", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("DECOR_IS_REGISTERED_AS_TYPE", func(v, t, a: Array) -> Variant:
		return 1 if int(types.get(_s(v, t, a[0]), -1)) == v.as_int(a[1]) else 0)
	var store := func(v, t, a: Array, value: Variant) -> Variant:
		var h: int = v.as_int(a[0])
		if host.entity(h) == null:
			return 0
		host.entity_state(h).get_or_add("decor", {})[_s(v, t, a[1])] = value
		return 1
	vm.register("DECOR_SET_BOOL", func(v, t, a: Array) -> Variant: return store.call(v, t, a, 1 if v.as_int(a[2]) != 0 else 0))
	vm.register("DECOR_SET_INT", func(v, t, a: Array) -> Variant: return store.call(v, t, a, v.as_int(a[2])))
	vm.register("DECOR_SET_TIME", func(v, t, a: Array) -> Variant: return store.call(v, t, a, v.as_int(a[2])))
	vm.register("DECOR_SET_FLOAT", func(v, t, a: Array) -> Variant: return store.call(v, t, a, v.as_float(a[2])))
	var read := func(v, t, a: Array) -> Variant:
		return host.entity_state(v.as_int(a[0])).get("decor", {}).get(_s(v, t, a[1]), null)
	vm.register("DECOR_EXIST_ON", func(v, t, a: Array) -> Variant: return 0 if read.call(v, t, a) == null else 1)
	vm.register("DECOR_GET_BOOL", func(v, t, a: Array) -> Variant:
		var x = read.call(v, t, a)
		return 1 if x != null and int(x) != 0 else 0)
	vm.register("DECOR_GET_INT", func(v, t, a: Array) -> Variant:
		var x = read.call(v, t, a)
		return int(x) if x != null else 0)
	vm.register("DECOR_GET_FLOAT", func(v, t, a: Array) -> Variant:
		var x = read.call(v, t, a)
		return v.f32(float(x) if x != null else 0.0))
	vm.register("DECOR_REMOVE", func(v, t, a: Array) -> Variant:
		var d: Dictionary = host.entity_state(v.as_int(a[0])).get("decor", {})
		return 1 if d.erase(_s(v, t, a[1])) else 0)

# -- profile settings: the player's frontend options; every one at its default (0) until set ------------------------
static func _profile(vm, host) -> void:
	var prof: Dictionary = host.profile_settings
	# a local profile is always loaded in single player
	vm.register("ARE_PROFILE_SETTINGS_VALID", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("GET_PROFILE_SETTING", func(v, _t, a: Array) -> Variant: return int(prof.get(v.as_int(a[0]), 0)))
	# 0xED11291F7127888E (unnamed, (int) no result, 281 sites): the scripts read setting 866, set a bit in it and hand
	# the value to this native (0x0436F7, 0x04CD71 in every mission) right after: the setting's write-back, INFERRED
	vm.register("0xED11291F7127888E", func(v, _t, a: Array) -> Variant:
		prof[866] = v.as_int(a[0])
		return null)

# -- entities -------------------------------------------------------------------------------------------------------
static func _entities(vm, host) -> void:
	# a mission entity: created by a script (CREATE_*) or claimed (SET_ENTITY_AS_MISSION_ENTITY); ambient world
	# vehicles, map objects and the player's own ped are not, until claimed
	vm.register("IS_ENTITY_A_MISSION_ENTITY", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		if host.entity(h) == null:
			return 0
		var st: Dictionary = host.entity_state(h)
		return 1 if bool(st.get("mission", not st.get("ambient", false))) else 0)
	vm.register("SET_ENTITY_AS_MISSION_ENTITY", func(v, t, a: Array) -> Variant:
		if host.entity(v.as_int(a[0])) != null:
			host.entity_state(v.as_int(a[0]))["mission"] = true
			host.own(v.as_int(a[0]), t)   # (the claiming script's from now on)
		return null)
	var release := func(v, t, a: Array) -> Variant:
		var h: int = v.as_int(v.load_ptr(t, a[0]))
		if host.entity(h) != null:
			host.entity_state(h)["mission"] = false
		v.store_ptr(t, a[0], 0)
		return null
	for n in ["SET_ENTITY_AS_NO_LONGER_NEEDED", "SET_PED_AS_NO_LONGER_NEEDED", "SET_VEHICLE_AS_NO_LONGER_NEEDED",
			"SET_OBJECT_AS_NO_LONGER_NEEDED"]:
		vm.register(n, release)
	vm.register("IS_VEHICLE_MODEL", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		return 1 if host.entity(h) != null and (host.entity_model(h) & 0xFFFFFFFF) == (v.as_int(a[1]) & 0xFFFFFFFF) else 0)
	# missions round 21: in the water when the entity's origin is under the water surface over it (the water.xml quads,
	# VehicleDynamics.water_height: sea level where no quad covers it), a ped's root less PED_ROOT_HEIGHT (its feet).
	# Was always FALSE: family2's "dive off the pier" (0x26954) never saw Michael in the sea
	vm.register("IS_ENTITY_IN_WATER", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return 0
		var at := NativesWorld.gpos(n)
		# a vehicle's origin rides about its waterline (a jet ski spawned on GET_WATER_HEIGHT sits 0.1 m above it): a hull
		# within 1 m of the surface is in it (VEHICLE_IN_WATER_M, INFERRED)
		var kind: String = host.entity_kind(v.as_int(a[0]))
		var feet := at.y - (NativesWorld.PED_ROOT_HEIGHT if host.is_ped(v.as_int(a[0])) else (1.0 if kind == "vehicle" else 0.0))
		return 1 if feet < VehicleDynamics.water_height(n, at) else 0)
	# (x, y, z, &height) -> BOOL, missions round 21: the water surface over the point (the water.xml quads, sea level where
	# none covers it; INFERRED: always TRUE, the host has no "no water here" answer away from the quads). family2 0x250AA
	# puts its jet skis on it (and loops until it answers TRUE)
	for wn in ["GET_WATER_HEIGHT", "GET_WATER_HEIGHT_NO_WAVES"]:
		vm.register(wn, func(v, t, a: Array) -> Variant:
			var at := NativesWorld.to_godot(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
			v.store_ptr(t, a[3], v.f32(VehicleDynamics.water_height(host, at)))
			return 1)
	# (x, y, z, &groundZ, ignoreWater, p5): the first collision below the point; FALSE while none is loaded there,
	# as the game answers before the map's collision streams in
	vm.register("GET_GROUND_Z_FOR_3D_COORD", func(v, t, a: Array) -> Variant:
		var z = host.ground_z(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])))
		if z == null:
			return 0
		v.store_ptr(t, a[3], v.f32(float(z)))
		return 1)

# -- peds -------------------------------------------------------------------------------------------------------------
static func _peds(vm, host) -> void:
	vm.register("SET_PED_CONFIG_FLAG", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).get_or_add("config_flags", {})[v.as_int(a[1])] = v.as_int(a[2]) != 0
		return null)
	vm.register("GET_PED_CONFIG_FLAG", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity_state(v.as_int(a[0])).get("config_flags", {}).get(v.as_int(a[1]), false) else 0)
	vm.register("CLEAR_PED_WETNESS", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("SET_PED_CAN_USE_AUTO_CONVERSATION_LOOKAT", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["auto_conversation_lookat"] = v.as_int(a[1]) != 0
		return null)
	# the player's sprint is the sprint control held while moving; other peds sprint only by their tasks (not modelled)
	vm.register("IS_PED_SPRINTING", func(v, _t, a: Array) -> Variant:
		if v.as_int(a[0]) != host.player_handle():
			return 0
		var moving: bool = absf(host.control_axis(30, true)) + absf(host.control_axis(31, true)) > 0.1
		return 1 if host.control_state(INPUT_SPRINT, 0) and moving else 0)
	vm.register("IS_PLAYER_CLIMBING", func(_v, _t, _a: Array) -> Variant:
		return 1 if host.entity_state(host.player_handle()).has("climb") else 0)
	vm.register("IS_AIM_CAM_ACTIVE", func(_v, _t, _a: Array) -> Variant:
		return 1 if host.control_state(INPUT_AIM, 0) else 0)
	# melee, free fall and bomb planting have no state on our side: the player and peds are never in them
	for n in ["IS_PED_IN_MELEE_COMBAT", "IS_PED_IN_PARACHUTE_FREE_FALL", "IS_PED_PLANTING_BOMB"]:
		vm.register(n, func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("SET_PED_GADGET", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).get_or_add("gadgets", {})[v.as_int(a[1]) & 0xFFFFFFFF] = v.as_int(a[2]) != 0
		return null)
	vm.register("GET_IS_PED_GADGET_EQUIPPED", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity_state(v.as_int(a[0])).get("gadgets", {}).get(v.as_int(a[1]) & 0xFFFFFFFF, false) else 0)
	# (ped, prop anchor, p2) -> the prop's drawable, -1 for none (GET_PED_PROP_TEXTURE_INDEX's table)
	vm.register("GET_PED_PROP_INDEX", func(v, _t, a: Array) -> Variant:
		return host.entity_state(v.as_int(a[0])).get("props", {}).get(v.as_int(a[1]), [-1, -1])[0])
	# (ped, component) -> the palette set by SET_PED_COMPONENT_VARIATION's last argument
	vm.register("GET_PED_PALETTE_VARIATION", func(v, _t, a: Array) -> Variant:
		var c: Array = host.entity_state(v.as_int(a[0])).get("components", {}).get(v.as_int(a[1]), [0, 0, 0])
		return c[2] if c.size() > 2 else 0)
	vm.register("SET_EVERYONE_IGNORE_PLAYER", func(v, _t, a: Array) -> Variant:
		host.everyone_ignore = v.as_int(a[1]) != 0
		return null)

# -- vehicles: mods and the setup getters (a stock vehicle: no mod kit, no mods, no extras, no neons) -----------------
static func _vehicles(vm, host) -> void:
	# GET_VEHICLE_MOD answers -1 (stock) for every slot; 0 would be "the first mod fitted"
	vm.register("GET_VEHICLE_MOD", func(v, _t, a: Array) -> Variant:
		return int(host.entity_state(v.as_int(a[0])).get("mods", {}).get(v.as_int(a[1]), -1)))
	vm.register("GET_NUM_VEHICLE_MODS", func(_v, _t, _a: Array) -> Variant: return 0)  # no mod kit data exported
	vm.register("GET_NUM_MOD_KITS", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("IS_TOGGLE_MOD_ON", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("GET_VEHICLE_MOD_VARIATION", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("GET_VEHICLE_XENON_LIGHT_COLOR_INDEX", func(_v, _t, _a: Array) -> Variant: return 255)  # default
	vm.register("IS_VEHICLE_EXTRA_TURNED_ON", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("GET_VEHICLE_NEON_ENABLED", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("GET_VEHICLE_LIVERY", func(_v, _t, _a: Array) -> Variant: return -1)
	vm.register("GET_VEHICLE_WINDOW_TINT", func(_v, _t, _a: Array) -> Variant: return -1)
	vm.register("GET_VEHICLE_WHEEL_TYPE", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("GET_VEHICLE_NUMBER_PLATE_TEXT_INDEX", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("GET_VEHICLE_NUMBER_PLATE_TEXT", func(v, _t, a: Array) -> Variant:
		return v.string_ptr(str(host.entity_state(v.as_int(a[0])).get("plate", "")).left(8)))
	var colours := func(v, t, a: Array, key: String, n: int) -> Variant:
		var c: Array = host.entity_state(v.as_int(a[0])).get(key, [])
		for i in n:
			v.store_ptr(t, a[i + 1], int(c[i]) if i < c.size() else 0)
		return null
	vm.register("GET_VEHICLE_COLOURS", func(v, t, a: Array) -> Variant: return colours.call(v, t, a, "colours", 2))
	vm.register("GET_VEHICLE_EXTRA_COLOURS", func(v, t, a: Array) -> Variant: return colours.call(v, t, a, "extra_colours", 2))
	vm.register("GET_VEHICLE_TYRE_SMOKE_COLOR", func(v, t, a: Array) -> Variant:
		var c: Array = host.entity_state(v.as_int(a[0])).get("tyre_smoke", [255, 255, 255])
		for i in 3:
			v.store_ptr(t, a[i + 1], int(c[i]))
		return null)
	# convertibles: the vehicle index's flags are not exported; GET_CONVERTIBLE_ROOF_STATE answers for the roofs set
	vm.register("IS_VEHICLE_A_CONVERTIBLE", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity_state(v.as_int(a[0])).has("roof") else 0)
	vm.register("GET_LANDING_GEAR_STATE", func(_v, _t, _a: Array) -> Variant: return 0)  # deployed
	# (vehicle, 5.0) -> TRUE: the vehicle set on the ground under its wheels (11-05 m: VehicleGround; FALSE with no
	# ground found under a wheel). QC_OLD_VEH_GROUND=1: TRUE and nothing done, as before
	vm.register("SET_VEHICLE_ON_GROUND_PROPERLY", func(v, _t, a: Array) -> Variant:
		var e: Node = host.entity(v.as_int(a[0]))
		if e == null:
			return 0
		if VehicleGround.OLD_VEH_GROUND or not (e is Node3D):
			return 1
		return 1 if VehicleGround.place(e as Node3D) else 0)
	vm.register("GET_LAST_PED_IN_VEHICLE_SEAT", func(v, _t, a: Array) -> Variant:
		var veh: int = v.as_int(a[0])
		var seat: int = v.as_int(a[1])
		if seat == -1 and (host.ped_vehicle(host.player_handle()) == veh or host.players_last_vehicle() == veh):
			return host.player_handle()
		for h in host._state:
			var st: Dictionary = host._state[h]
			if st.get("vehicle", 0) == veh and st.get("seat", -2) == seat and host.entity(h) != null:
				return h
		return 0)

# -- misc -----------------------------------------------------------------------------------------------------------
static func _misc(vm, host) -> void:
	# (cleanup flags) -> FALSE: our side never forces a mission's cleanup (no death / arrest / switch-out forcing yet)
	vm.register("HAS_FORCE_CLEANUP_OCCURRED", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("SET_FADE_IN_AFTER_DEATH_ARREST", func(v, _t, a: Array) -> Variant:
		host.fade_in_after_death_arrest = v.as_int(a[0]) != 0
		return null)
	# (seconds before, seconds after, flags): the replay editor's clip marker; nothing to record
	vm.register("REPLAY_RECORD_BACK_FOR_TIME", func(_v, _t, _a: Array) -> Variant: return null)
	# (dlc hash) -> the packs of the player's install the engine knows (gamedata list; none yet: the base story)
	vm.register("IS_DLC_PRESENT", func(v, _t, a: Array) -> Variant:
		return 1 if host.dlc_present.has(v.as_int(a[0]) & 0xFFFFFFFF) else 0)
	# the DLC vehicle list, empty with no pack present
	vm.register("GET_NUM_DLC_VEHICLES", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("GET_DLC_VEHICLE_DATA", func(_v, _t, _a: Array) -> Variant: return 0)
