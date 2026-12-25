extends RefCounted
## Mission-side natives (the top unbound ones of prologue1 and armenian1):
## PED components / weapons / tasks, synchronized scenes, task sequences,
## vehicle recordings, script cameras, audio scenes, sounds, pad input,
## post FX, entity geometry and assorted MISC.
##
## The state a script can observe lives on ScriptHost (entity_state(),
## scenes, cams, ...), so polling natives answer consistently. Where the
## engine has no data yet (story ped models, vehicle recordings, cutscenes,
## animation lengths), ScriptHost.gap() records it: those are the asset
## blockers. With ScriptHost.assume_assets (diagnostics only) such assets
## count as available so the script logic can be followed further.
##
## Signatures follow nativedb (argument order, Vector3 = three slots).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const NativesWaypoints := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
const ScenarioPoints := preload("res://scripts/script_vm/scenario_points.gd")
const ScriptProjectiles := preload("res://scripts/script_vm/script_projectiles.gd")
const ScriptExplosions := preload("res://scripts/script_vm/script_explosions.gd")
const DEFAULT_SCENE_SECONDS := 4.0  # a sync scene whose clip length is unknown
const WEAPON_ASSET_KEY := 0x5EA90000  # keeps weapon-asset requests apart from model requests in host._requested
const AF_SECONDARY := 32  # TASK_PLAY_ANIM flag: a secondary (partial-body) clip that runs beside the ped's task
## GET_CONTROL_VALUE's axis actions (127 at rest): LOOK_LR / _UD 1-2, MOVE_LR / _UD 30-31, VEH_MOVE_LR / _UD 59-60,
## FRONTEND_AXIS_X / _Y and FRONTEND_RIGHT_AXIS_X / _Y 195-198, SCRIPT_LEFT / RIGHT_AXIS
## X / Y 218-221, CURSOR_X / _Y 239-240 (INFERRED from the control names; missions round 23)
const AXIS_ACTIONS := [1, 2, 30, 31, 59, 60, 195, 196, 197, 198, 218, 219, 220, 221, 239, 240]

static func install(vm, host) -> void:
	_cutscenes(vm, host)
	_peds(vm, host)
	_scenes(vm, host)
	_recordings(vm, host)
	_cams(vm, host)
	_audio(vm, host)
	_pad(vm, host)
	_misc(vm, host)

## The weapon wheel {open, hash (the highlighted weapon, u32 joaat)}: the "qc_wheel" meta on the host (tests), else
## the player's PlayerWeapons ("Weapons" under the player: wheel_open, seg_pick by _wheel_seg)
static func _wheel(host) -> Dictionary:
	if host is Object and (host as Object).has_meta("qc_wheel"):
		return (host as Object).get_meta("qc_wheel")
	var p = host.get("player") if host is Object else null
	var w = p.get_node_or_null("Weapons") if p is Node else null
	if w == null:
		return {}
	var open := bool(w.get("wheel_open"))
	var picks = w.get("seg_pick")
	var nm := ""
	if picks is Dictionary:
		nm = str(picks.get(w.get("_wheel_seg"), ""))
	return {"open": open, "hash": (YscVm.joaat(nm.to_lower()) & 0xFFFFFFFF) if nm != "" else 0}

static func _s(v, t, p) -> String:
	return v.read_string(t, p)

# -- CUTSCENE: scripts/cutscene/natives_cutscene.gd (the cutscene runtime) -------------------------
static func _cutscenes(vm, host) -> void:
	preload("res://scripts/cutscene/natives_cutscene.gd").install(vm, host)

# -- PED / WEAPON / TASK ------------------------------------------------------------
static func _peds(vm, host) -> void:
	var create_ped := func(v, t, a: Array) -> Variant:
		return host.own(host.create_ped(v.as_int(a[1]), NativesWorld.to_godot(v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4])), v.as_float(a[5])), t)
	vm.register("CREATE_PED", create_ped)
	vm.register("CREATE_PED_INSIDE_VEHICLE", func(v, t, a: Array) -> Variant:
		var veh: Node3D = host.entity(v.as_int(a[0]))
		var at := NativesWorld.gpos(veh) if veh != null else Vector3.ZERO
		var h: int = host.own(host.create_ped(v.as_int(a[2]), at, 0.0), t)
		if h != 0:
			host.entity_state(h)["vehicle"] = v.as_int(a[0])
			host.entity_state(h)["last_vehicle"] = v.as_int(a[0])
			host.entity_state(h)["seat"] = v.as_int(a[3])
		return h)
	vm.register("DELETE_PED", func(v, t, a: Array) -> Variant:
		host.delete_entity(v.as_int(v.load_ptr(t, a[0])))
		v.store_ptr(t, a[0], 0)
		return null)
	# CREATE_OBJECT(model, x, y, z, network, script host object, dynamic) and _NO_OFFSET
	vm.register("CREATE_OBJECT", func(v, t, a: Array) -> Variant:
		return host.own(host.create_object(v.as_int(a[0]), NativesWorld.to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), true), t))
	vm.register("CREATE_OBJECT_NO_OFFSET", func(v, t, a: Array) -> Variant:
		return host.own(host.create_object(v.as_int(a[0]), NativesWorld.to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))), t))
	# FORCE_ROOM_FOR_ENTITY(entity, interior, room hash): the interior room the entity draws in (kept as state)
	vm.register("FORCE_ROOM_FOR_ENTITY", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["room"] = [v.as_int(a[1]), v.as_int(a[2])]
		return null)
	vm.register("IS_ENTITY_AN_OBJECT", func(v, _t, a: Array) -> Variant: return 1 if host.entity_kind(v.as_int(a[0])) == "object" else 0)
	var delete_object := func(v, t, a: Array) -> Variant:
		host.delete_entity(v.as_int(v.load_ptr(t, a[0])))
		v.store_ptr(t, a[0], 0)
		return null
	vm.register("DELETE_OBJECT", delete_object)
	# missions round 28: the exported scripts name 0x51C8BEA2005931AB SET_HELI_BLADES_FULL_SPEED (a skeleton vote); it is
	# DELETE_OBJECT (ysc_pins: every site passes an object's address after DOES_ENTITY_EXIST on it; The Jewel Store
	# Job's next case waits on the jewel prop being gone, 0x9AB8C). Bound by that label until the scripts are re-exported:
	# a re-export changes the fingerprinted scripts' md5 and every save made before would be refused (SaveGame)
	vm.register("SET_HELI_BLADES_FULL_SPEED", delete_object)
	vm.register("SET_VEHICLE_AS_NO_LONGER_NEEDED", func(v, t, a: Array) -> Variant:
		v.store_ptr(t, a[0], 0)  # the game clears the script's handle; the vehicle stays in the world
		return null)
	vm.register("SET_PED_COMPONENT_VARIATION", func(v, _t, a: Array) -> Variant:
		host.set_ped_component(v.as_int(a[0]), v.as_int(a[1]), v.as_int(a[2]), v.as_int(a[3]), v.as_int(a[4]))
		return null)
	vm.register("SET_PED_DEFAULT_COMPONENT_VARIATION", func(v, _t, a: Array) -> Variant:
		host.set_ped_default_components(v.as_int(a[0]))
		return null)
	vm.register("IS_PED_COMPONENT_VARIATION_VALID", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		var c: int = v.as_int(a[1])
		var d: int = v.as_int(a[2])
		return 1 if d >= 0 and d < host.ped_variation_count(h, c, -1) and v.as_int(a[3]) < host.ped_variation_count(h, c, d) else 0)
	vm.register("GET_PED_DRAWABLE_VARIATION", func(v, _t, a: Array) -> Variant:
		var c: Array = host.entity_state(v.as_int(a[0])).get("components", {}).get(v.as_int(a[1]), [0, 0, 0])
		return c[0])
	vm.register("GET_PED_TEXTURE_VARIATION", func(v, _t, a: Array) -> Variant:
		var c: Array = host.entity_state(v.as_int(a[0])).get("components", {}).get(v.as_int(a[1]), [0, 0, 0])
		return c[1])
	vm.register("GET_PED_PROP_TEXTURE_INDEX", func(v, _t, a: Array) -> Variant:
		return host.entity_state(v.as_int(a[0])).get("props", {}).get(v.as_int(a[1]), [-1, -1])[1])
	vm.register("GET_NUMBER_OF_PED_DRAWABLE_VARIATIONS", func(v, _t, a: Array) -> Variant:
		return host.ped_variation_count(v.as_int(a[0]), v.as_int(a[1]), -1))
	vm.register("GET_NUMBER_OF_PED_TEXTURE_VARIATIONS", func(v, _t, a: Array) -> Variant:
		return host.ped_variation_count(v.as_int(a[0]), v.as_int(a[1]), v.as_int(a[2])))
	vm.register("SET_PED_INTO_VEHICLE", func(v, _t, a: Array) -> Variant:
		if v.as_int(a[0]) == host.player_handle():
			host.seat_player(v.as_int(a[1]), v.as_int(a[2]))
			return null
		var st: Dictionary = host.entity_state(v.as_int(a[0]))
		st["vehicle"] = v.as_int(a[1])
		st["last_vehicle"] = v.as_int(a[1])
		st["seat"] = v.as_int(a[2])
		# missions round 28: warped into the seat, the ped's walk ends (trevor1's Wade, seated in Trevor's truck after
		# the trailer park's cutscene, kept walking to the cutscene's spot and was "abandoned" as the truck drove off)
		st.erase("move")
		return null)
	var seat_ped := func(veh: int, seat: int) -> int:
		if veh == 0:
			return 0
		if seat == -1 and host.ped_vehicle(host._player_handle) == veh:
			return host._player_handle  # the player drives the vehicle they are in
		var drives: bool = host.ped_vehicle(host._player_handle) == veh
		for h in host._state:
			if drives and h == host._player_handle:
				continue  # the player counted as the driver above sits in no other seat (a switch leaves the old seat)
			var st: Dictionary = host._state[h]
			if st.get("vehicle", 0) == veh and st.get("seat", -2) == seat and host.entity(h) != null:
				return h
		return 0
	vm.register("GET_PED_IN_VEHICLE_SEAT", func(v, _t, a: Array) -> Variant:
		return seat_ped.call(v.as_int(a[0]), v.as_int(a[1])))
	# missions round 21: (vehicle, seat, isTaskRunning) -> BOOL, nobody in that seat (GET_PED_IN_VEHICLE_SEAT's answer 0).
	# Unbound it answered FALSE and family2's rental stand (0x29A53) took Jimmy's bike for occupied every frame: his enter
	# task was cleared and his bike swapped between two, so he never got on. A ped still on its way to the seat
	# (isTaskRunning) is not counted (INFERRED: the host keeps no reservation for an enter task)
	vm.register("IS_VEHICLE_SEAT_FREE", func(v, _t, a: Array) -> Variant:
		var veh: int = v.as_int(a[0])
		if veh == 0 or host.entity(veh) == null:
			return 0
		return 1 if seat_ped.call(veh, v.as_int(a[1])) == 0 else 0)
	# headset round 11-02: (ped, vehicle, seat, side, onlyCheckHorizontal) -> BOOL, whether the seat's entry point (its door)
	# is free to walk to. Taxi_Procedural 0x8659 picks the fare's rear seat with it (right rear when the fare stands on the
	# right, else left rear, else -2 "any"); unbound (FALSE) every fare was sent to "any seat". INFERRED: the door point
	# is clear when no static collision lies between the seat and the door (a wall, a lamp post), and nobody sits there
	vm.register("IS_ENTRY_POINT_FOR_SEAT_CLEAR", func(v, _t, a: Array) -> Variant:
		var veh: int = v.as_int(a[1])
		var seat: int = v.as_int(a[2])
		var vn: Node3D = host.entity(veh)
		if vn == null:
			return 0
		var sp: int = seat_ped.call(veh, seat)
		if sp != 0 and sp != v.as_int(a[0]):
			return 0
		return 1 if NativesWaypoints.entry_clear(host, veh, seat) else 0)
	for flag in ["SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "SET_PED_KEEP_TASK", "SET_PED_CAN_PLAY_AMBIENT_ANIMS"]:
		var key: String = flag
		vm.register(key, func(v, _t, a: Array) -> Variant:
			host.entity_state(v.as_int(a[0]))[key] = v.as_int(a[1]) != 0
			return null)
	# component streaming: an exported ped loads its outfit synchronously; placeholders have nothing to stream
	vm.register("HAVE_ALL_STREAMING_REQUESTS_COMPLETED", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity(v.as_int(a[0])) != null else 0)
	# the outfit preload (SET_PED_PRELOAD_VARIATION_DATA / _PROP_DATA, then HAS_..._FINISHED before the swap): an
	# exported ped's components are loaded with it, so a preload is done at once
	for nm in ["SET_PED_PRELOAD_VARIATION_DATA", "SET_PED_PRELOAD_PROP_DATA"]:
		vm.register(nm, func(_v, _t, _a: Array) -> Variant: return 1)
	for nm in ["HAS_PED_PRELOAD_VARIATION_DATA_FINISHED", "HAS_PED_PRELOAD_PROP_DATA_FINISHED"]:
		vm.register(nm, func(v, _t, a: Array) -> Variant: return 1 if host.entity(v.as_int(a[0])) != null else 0)
	for nm in ["RELEASE_PED_PRELOAD_VARIATION_DATA", "RELEASE_PED_PRELOAD_PROP_DATA"]:
		vm.register(nm, func(_v, _t, _a: Array) -> Variant: return null)
	# vehicle assets (the entry / exit clip sets of a vehicle model): the host's seat clips are exported with the
	# vehicles (Seats), so a requested asset is loaded at once
	vm.register("REQUEST_VEHICLE_ASSET", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("HAS_VEHICLE_ASSET_LOADED", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("REMOVE_VEHICLE_ASSET", func(_v, _t, _a: Array) -> Variant: return null)
	# no parachutes in story peds yet: -1 = no parachute state (the VM default 0 reads as "free fall",
	# which kept comms_controller from ringing any queued call, so the flow never left armenian1)
	vm.register("GET_PED_PARACHUTE_STATE", func(_v, _t, _a: Array) -> Variant: return -1)
	vm.register("GET_PED_INDEX_FROM_ENTITY_INDEX", func(v, _t, a: Array) -> Variant: return v.as_int(a[0]))
	vm.register("GET_VEHICLE_INDEX_FROM_ENTITY_INDEX", func(v, _t, a: Array) -> Variant: return v.as_int(a[0]))
	vm.register("IS_ENTITY_A_PED", func(v, _t, a: Array) -> Variant: return 1 if host.is_ped(v.as_int(a[0])) else 0)
	vm.register("IS_ENTITY_A_VEHICLE", func(v, _t, a: Array) -> Variant: return 1 if host.entity_kind(v.as_int(a[0])) == "vehicle" else 0)
	# weapons
	vm.register("GIVE_WEAPON_TO_PED", func(v, _t, a: Array) -> Variant:
		var st: Dictionary = host.entity_state(v.as_int(a[0]))
		var w: Dictionary = st.get_or_add("weapons", {})
		var h: int = v.as_int(a[1])
		w[h] = w.get(h, 0) + v.as_int(a[2])
		if v.as_int(a[4]) != 0 or not st.has("weapon"):
			st["weapon"] = h
		host.combat.arm(v.as_int(a[0]))  # the weapon model in a script ped's hand (script_combat.gd)
		return null)
	# ammo, backed by GIVE_WEAPON_TO_PED's counts (no clip model yet: the clip holds what the ped has)
	vm.register("GET_AMMO_IN_PED_WEAPON", func(v, _t, a: Array) -> Variant:
		return host.entity_state(v.as_int(a[0])).get("weapons", {}).get(v.as_int(a[1]), 0))
	vm.register("GET_AMMO_IN_CLIP", func(v, t, a: Array) -> Variant:
		var w: Dictionary = host.entity_state(v.as_int(a[0])).get("weapons", {})
		var h: int = v.as_int(a[1])
		v.store_ptr(t, a[2], w.get(h, 0))
		return 1 if w.has(h) else 0)
	vm.register("SET_PED_AMMO", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).get_or_add("weapons", {})[v.as_int(a[1])] = v.as_int(a[2])
		return null)
	# weapon assets (model + anims): loaded from the frame after the request, as models are; the weapon
	# itself is drawn by the weapon system (armenian2's stage-2 asset group waits on WEAPON_PISTOL)
	# missions round 29: (weapon hash) -> its model (gamedata/weapons' "model"); chinese1 requests the carbine's model this
	# way before the lab's cutscene and waited on HAS_MODEL_LOADED(0) unbound
	vm.register("GET_WEAPONTYPE_MODEL", func(v, _t, a: Array) -> Variant: return host.weapon_model(v.as_int(a[0])))
	vm.register("REQUEST_WEAPON_ASSET", func(v, _t, a: Array) -> Variant:
		host.request_model(YscVm.wrap32(v.as_int(a[0])) ^ WEAPON_ASSET_KEY)
		return null)
	vm.register("HAS_WEAPON_ASSET_LOADED", func(v, _t, a: Array) -> Variant:
		var k: int = YscVm.wrap32(v.as_int(a[0])) ^ WEAPON_ASSET_KEY
		return 1 if host._requested.has(k) and host._requested[k] < v.frame else 0)
	vm.register("REMOVE_WEAPON_ASSET", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("HAS_PED_GOT_WEAPON", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity_state(v.as_int(a[0])).get("weapons", {}).has(v.as_int(a[1])) else 0)
	# missions round 29: weapon components, a ped's state "weapon_components" (weapon hash -> [component hashes]);
	# trevor2 waits on the sniper rifle's scope and suppressor from Ammu-Nation
	# (round 30: the player's also from the components bought at Ammu-Nation: PlayerWeapons.owned, weapon name ->
	# component names, by their hashes; QC_OLD_SHOP_GIFTS=1: the script state only)
	vm.register("HAS_PED_GOT_WEAPON_COMPONENT", func(v, _t, a: Array) -> Variant:
		var wc: Dictionary = host.entity_state(v.as_int(a[0])).get("weapon_components", {})
		if YscVm.wrap32(v.as_int(a[2])) in wc.get(YscVm.wrap32(v.as_int(a[1])), []):
			return 1
		if v.as_int(a[0]) != host.player_handle() or OS.get_environment("QC_OLD_SHOP_GIFTS") == "1" \
				or not (host is Node and (host as Node).is_inside_tree()):
			return 0
		var pw: Node = (host as Node).get_tree().get_first_node_in_group("qc_player_weapons")
		if pw == null:
			return 0
		var wh: int = YscVm.wrap32(v.as_int(a[1]))
		var ch: int = YscVm.wrap32(v.as_int(a[2]))
		var owned: Dictionary = pw.get("owned")
		for wn in owned:
			if YscVm.wrap32(YscVm.joaat(str(wn).to_lower())) == wh:
				for cn in owned[wn]:
					if YscVm.wrap32(YscVm.joaat(str(cn).to_lower())) == ch:
						return 1
		return 0)
	vm.register("GIVE_WEAPON_COMPONENT_TO_PED", func(v, _t, a: Array) -> Variant:
		var wc: Dictionary = host.entity_state(v.as_int(a[0])).get_or_add("weapon_components", {})
		var l: Array = wc.get_or_add(YscVm.wrap32(v.as_int(a[1])), [])
		if not YscVm.wrap32(v.as_int(a[2])) in l:
			l.append(YscVm.wrap32(v.as_int(a[2])))
		return null)
	vm.register("REMOVE_WEAPON_COMPONENT_FROM_PED", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).get("weapon_components", {}).get(YscVm.wrap32(v.as_int(a[1])), []).erase(YscVm.wrap32(v.as_int(a[2])))
		return null)
	vm.register("SET_CURRENT_PED_WEAPON", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["weapon"] = v.as_int(a[1])
		host.combat.arm(v.as_int(a[0]))
		return null)
	vm.register("GET_CURRENT_PED_WEAPON", func(v, t, a: Array) -> Variant:
		var w: int = host.entity_state(v.as_int(a[0])).get("weapon", YscVm.wrap32(YscVm.joaat("weapon_unarmed")))
		v.store_ptr(t, a[1], w)
		return 1 if w != YscVm.wrap32(YscVm.joaat("weapon_unarmed")) else 0)
	# tasks: the script's view of a ped's task queue (the ped AI is the engine's job)
	vm.register("CLEAR_PED_TASKS", func(v, _t, a: Array) -> Variant:
		host.clear_tasks(v.as_int(a[0]))
		return null)
	# (missions round 30: as the game, a seated script ped is put out of its vehicle at once, beside its door: trevor2's
	# Ron, in his car at the airfield, is cleared, then given a sequence of anims and a walk; left seated, the seat held
	# him and the walk ended back in the car. QC_OLD_CLEAR_IMMEDIATELY=1: the tasks only)
	vm.register("CLEAR_PED_TASKS_IMMEDIATELY", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		host.clear_tasks(h)
		var st: Dictionary = host.entity_state(h)
		if st.has("body"):
			st["body"].script_takes()   # (out of its reaction to a shot at once: script_ped_body.gd)
		# (only out of a vehicle at rest, no playback and no drive speed: family1 clears a gang member (278 in the logged
		# run, frame 15284) riding in the chase and fails FAM1_GNAFAIL if he is put out; INFERRED narrowing)
		var veh0: int = int(st.get("vehicle", 0))
		var at_rest: bool = veh0 != 0 and not host.playback_going_on(veh0) and absf(float(host.entity_state(veh0).get("speed", 0.0))) < 0.5
		if h != host.player_handle() and at_rest and OS.get_environment("QC_OLD_CLEAR_IMMEDIATELY") != "1":
			var veh: int = st["vehicle"]
			if veh != 0 and host.entity(veh) != null:
				host.move_entity(h, NativesWaypoints._seat_point(host, veh, int(st.get("seat", -1)), NativesWaypoints.DOOR_X) + Vector3(0, NativesWaypoints.DOOR_UP, 0))
			st.erase("vehicle")
			st.erase("seat")
		return null)
	vm.register("TASK_CLEAR_LOOK_AT", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0])).erase("look_at")
		return null)
	vm.register("OPEN_SEQUENCE_TASK", func(v, t, a: Array) -> Variant:
		v.store_ptr(t, a[0], host.open_sequence())
		return null)
	# (sequence, repeat): the ped starts the sequence over when it finishes (armenian2's drunk paces the alley)
	vm.register("SET_SEQUENCE_TO_REPEAT", func(v, _t, a: Array) -> Variant:
		if host.sequences.has(v.as_int(a[0])):
			host.sequences[v.as_int(a[0])]["repeat"] = v.as_int(a[1]) != 0
		return null)
	vm.register("CLOSE_SEQUENCE_TASK", func(v, _t, a: Array) -> Variant:
		host.close_sequence(v.as_int(a[0]))
		return null)
	vm.register("CLEAR_SEQUENCE_TASK", func(v, t, a: Array) -> Variant:
		host.sequences.erase(v.as_int(v.load_ptr(t, a[0])))
		v.store_ptr(t, a[0], 0)
		return null)
	vm.register("TASK_PERFORM_SEQUENCE", func(v, _t, a: Array) -> Variant:
		# the ped keeps its own copy: scripts CLEAR_SEQUENCE_TASK right after giving it (prologue1's stage 4)
		var sq: Dictionary = host.sequences.get(v.as_int(a[1]), {})
		var tasks: Array = sq.get("tasks", [])
		host.give_task(v.as_int(a[0]), ["sequence", v.as_int(a[1]), tasks.duplicate(), bool(sq.get("repeat", false))])
		return null)

# -- synchronized scenes ------------------------------------------------------------------
static func _scenes(vm, host) -> void:
	vm.register("CREATE_SYNCHRONIZED_SCENE", func(v, t, a: Array) -> Variant:
		return host.create_scene(NativesWorld.to_godot(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])),
			Vector3(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5])), int(t) if typeof(t) == TYPE_INT else 0))
	# GET_ANIM_INITIAL_OFFSET_POSITION / _ROTATION (dict, anim, x, y, z, rx, ry, rz, phase, p9) -> Vector3: unnamed in this
	# build's tables, bound by hash (ysc_pins: prologue1 stage 9 compares the position with each ped's
	# IS_ENTITY_AT_COORD before it starts set_c4_start_loop_a_* from the same origin). p8 is the clip phase (round 18,
	# INFERRED: every script passes 0..1; family1's 1.0 asks where onBoom_dropToCar_J ends)
	var offset_pos := func(v, t, a: Array) -> Variant:
		var w: Transform3D = host.anim_initial_offset(_s(v, t, a[0]), _s(v, t, a[1]),
			Vector3(v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4])), Vector3(v.as_float(a[5]), v.as_float(a[6]), v.as_float(a[7])), v.as_float(a[8]))
		var g: Array = NativesWorld.to_gta(w.origin)
		return [v.f32(g[0]), v.f32(g[1]), v.f32(g[2])]
	var offset_rot := func(v, t, a: Array) -> Variant:
		var w: Transform3D = host.anim_initial_offset(_s(v, t, a[0]), _s(v, t, a[1]),
			Vector3(v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4])), Vector3(v.as_float(a[5]), v.as_float(a[6]), v.as_float(a[7])), v.as_float(a[8]))
		return [v.f32(v.as_float(a[5])), v.f32(v.as_float(a[6])), v.f32(fposmod(rad_to_deg(w.basis.get_euler().y) + 180.0, 360.0) - 180.0)]
	vm.register("GET_ANIM_INITIAL_OFFSET_POSITION", offset_pos)
	vm.register("GET_ANIM_INITIAL_OFFSET_ROTATION", offset_rot)  # 0x7A6103DCF5EE8CC3: natives_pins
	vm.register("TASK_SYNCHRONIZED_SCENE", func(v, t, a: Array) -> Variant:
		host.cancel_sequence(v.as_int(a[0]))
		# the scene is the ped's task now: a route or a walk it was on ends (missions round 18: franklin0's D, sent along
		# hood3 and walking to its start point, went on walking through his chase event 5 scene)
		if v.as_int(a[0]) != host.player_handle():
			host.entity_state(v.as_int(a[0])).erase("waypoint")
			host.entity_state(v.as_int(a[0])).erase("move")
		host.scene_add_ped(v.as_int(a[1]), v.as_int(a[0]), _s(v, t, a[2]), _s(v, t, a[3]))
		if a.size() > 7:   # (whether a lethal shot takes the ped out of it as a body: script_shot.gd)
			host.entity_state(v.as_int(a[0]))["scene_flags"] = [v.as_int(a[6]), v.as_int(a[7])]
		return null)
	# (entity, scene, anim, dict, ...): note the clip before the dictionary, as nativedb has it
	vm.register("PLAY_SYNCHRONIZED_ENTITY_ANIM", func(v, t, a: Array) -> Variant:
		host.scene_add_entity(v.as_int(a[1]), v.as_int(a[0]), _s(v, t, a[3]), _s(v, t, a[2]))
		return 1)
	# (cam, scene, anim, dict) -> BOOL: the camera's clip runs on the scene clock (VR: the view stays the headset's)
	vm.register("PLAY_SYNCHRONIZED_CAM_ANIM", func(v, t, a: Array) -> Variant:
		if host.cams.has(v.as_int(a[0])):
			host.cams[v.as_int(a[0])]["scene_anim"] = [v.as_int(a[1]), _s(v, t, a[3]), _s(v, t, a[2])]
		return 1 if host.scene_add_cam(v.as_int(a[1]), v.as_int(a[0]), _s(v, t, a[3]), _s(v, t, a[2])) else 0)
	vm.register("STOP_SYNCHRONIZED_ENTITY_ANIM", func(v, _t, a: Array) -> Variant:
		host.scene_remove_entity(v.as_int(a[0]))
		return 1)
	vm.register("SET_SYNCHRONIZED_SCENE_RATE", func(v, _t, a: Array) -> Variant:
		var sc: Dictionary = host.scenes.get(v.as_int(a[0]), {})
		if not sc.is_empty():
			sc["rate"] = v.as_float(a[1])
		return null)
	vm.register("GET_SYNCHRONIZED_SCENE_RATE", func(v, _t, a: Array) -> Variant:
		return v.f32(host.scenes.get(v.as_int(a[0]), {}).get("rate", 1.0)))
	vm.register("SET_SYNCHRONIZED_SCENE_HOLD_LAST_FRAME", func(v, _t, a: Array) -> Variant:
		var sc: Dictionary = host.scenes.get(v.as_int(a[0]), {})
		if not sc.is_empty():
			sc["hold"] = v.as_int(a[1]) != 0
		return null)
	vm.register("IS_SYNCHRONIZED_SCENE_HOLD_LAST_FRAME", func(v, _t, a: Array) -> Variant:
		return 1 if host.scenes.get(v.as_int(a[0]), {}).get("hold", false) else 0)
	vm.register("IS_SYNCHRONIZED_SCENE_LOOPED", func(v, _t, a: Array) -> Variant:
		return 1 if host.scenes.get(v.as_int(a[0]), {}).get("looped", false) else 0)
	vm.register("SET_SYNCHRONIZED_SCENE_ORIGIN", func(v, _t, a: Array) -> Variant:
		var sc: Dictionary = host.scenes.get(v.as_int(a[0]), {})
		if not sc.is_empty():
			sc["pos"] = NativesWorld.to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
			sc["rot"] = Vector3(v.as_float(a[4]), v.as_float(a[5]), v.as_float(a[6]))
		return null)
	# the scene stays where it is in the world (its origin baked from the entity's bone frame; missions round 19)
	vm.register("DETACH_SYNCHRONIZED_SCENE", func(v, _t, a: Array) -> Variant:
		var sc: Dictionary = host.scenes.get(v.as_int(a[0]), {})
		if not sc.is_empty() and int(sc.get("attached", 0)) != 0:
			var w: Transform3D = host.scene_origin(v.as_int(a[0]))
			sc["pos"] = w.origin
			sc["rot"] = preload("res://scripts/script_vm/entity_bones.gd").gta_rotation(w.basis)
			sc["attached"] = 0
		return null)
	vm.register("TAKE_OWNERSHIP_OF_SYNCHRONIZED_SCENE", func(_v, _t, _a: Array) -> Variant: return null)
	# TASK_PLAY_ANIM(ped, dict, clip, blend in, blend out, duration ms, flags, rate, lock x / y / z)
	vm.register("TASK_PLAY_ANIM", func(v, t, a: Array) -> Variant:
		if v.as_int(a[6]) & AF_SECONDARY == 0:
			host.cancel_sequence(v.as_int(a[0]))
		host.play_anim(v.as_int(a[0]), _s(v, t, a[1]), _s(v, t, a[2]), v.as_float(a[7]), v.as_int(a[5]), v.as_int(a[6]))
		return null)
	# TASK_PLAY_ANIM_ADVANCED(ped, dict, clip, x, y, z, rx, ry, rz, blend in, blend out, duration, flags, phase, ...)
	vm.register("TASK_PLAY_ANIM_ADVANCED", func(v, t, a: Array) -> Variant:
		if v.as_int(a[12]) & AF_SECONDARY == 0:
			host.cancel_sequence(v.as_int(a[0]))
		var origin := [NativesWorld.to_godot(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5])),
			Vector3(v.as_float(a[6]), v.as_float(a[7]), v.as_float(a[8]))]
		host.play_anim(v.as_int(a[0]), _s(v, t, a[1]), _s(v, t, a[2]), 1.0, v.as_int(a[11]), v.as_int(a[12]),
			clampf(v.as_float(a[13]), 0.0, 1.0), origin)
		return null)
	# TASK_SCRIPTED_ANIMATION(ped, &low, &mid, &high, blend in, blend out) (0x70BCE9B2354D8E3D, natives_pins): the
	# struct the scripts fill (prologue1 0x82800): 0 type (1 = one clip), 1 dict, 2 clip, 3 phase, 4 rate, 5 weight,
	# (6..15 two more clip slots), 16 filter hash, 17 / 18 blend in / out, 19 duration ms (-1), 20 AF_ flags, 21 IK
	# flags. The first slot's clip plays as TASK_PLAY_ANIM would (blends, filters and IK are the animation system's)
	vm.register("TASK_SCRIPTED_ANIMATION", func(v, t, a: Array) -> Variant:
		var p: int = v.as_int(a[1])
		var slot := func(i: int) -> Variant: return v.load_ptr(t, p + i * 8)
		if v.as_int(slot.call(0)) != 1:
			return null
		var flags: int = v.as_int(slot.call(20))
		if flags & AF_SECONDARY == 0:
			host.cancel_sequence(v.as_int(a[0]))
		host.play_anim(v.as_int(a[0]), v.read_string(t, slot.call(1)), v.read_string(t, slot.call(2)), v.as_float(slot.call(4)),
			v.as_int(slot.call(19)), flags, clampf(v.as_float(slot.call(3)), 0.0, 1.0))
		return null)
	# PLAY_ENTITY_ANIM(entity, clip, dict, blend delta, loop, stay in anim, ...): objects
	vm.register("PLAY_ENTITY_ANIM", func(v, t, a: Array) -> Variant:
		var flags := (1 if v.as_int(a[4]) != 0 else 0) | (2 if v.as_int(a[5]) != 0 else 0)
		host.play_anim(v.as_int(a[0]), _s(v, t, a[2]), _s(v, t, a[1]), 1.0, -1, flags)
		return 1)
	vm.register("STOP_ANIM_TASK", func(v, t, a: Array) -> Variant:
		host.stop_anim(v.as_int(a[0]), _s(v, t, a[1]), _s(v, t, a[2]))
		return null)
	vm.register("STOP_ENTITY_ANIM", func(v, t, a: Array) -> Variant:
		host.stop_anim(v.as_int(a[0]), _s(v, t, a[2]), _s(v, t, a[1]))
		return null)
	vm.register("GET_ENTITY_ANIM_CURRENT_TIME", func(v, t, a: Array) -> Variant:
		return v.f32(maxf(host.anim_phase(v.as_int(a[0]), _s(v, t, a[1]), _s(v, t, a[2])), 0.0)))
	vm.register("SET_ENTITY_ANIM_CURRENT_TIME", func(v, t, a: Array) -> Variant:
		host.set_anim_phase(v.as_int(a[0]), _s(v, t, a[1]), _s(v, t, a[2]), v.as_float(a[3]))
		return null)
	# (entity, dict, anim, speed): the clip's rate (a scene's for a scene clip)
	vm.register("SET_ENTITY_ANIM_SPEED", func(v, t, a: Array) -> Variant:
		var st: Dictionary = host.entity_state(v.as_int(a[0]))
		var an: Array = st.get("anim", [])
		if an.size() >= 3 and an[0] == _s(v, t, a[1]).to_lower() and an[1] == _s(v, t, a[2]).to_lower():
			if an[2] >= 0 and host.scenes.has(an[2]):
				host.scenes[an[2]]["rate"] = v.as_float(a[3])
			else:
				st["anim_rate"] = v.as_float(a[3])
		return null)
	vm.register("GET_ENTITY_ANIM_TOTAL_TIME", func(v, t, a: Array) -> Variant:
		return v.f32(host.anim_length(_s(v, t, a[1]), _s(v, t, a[2])) * 1000.0))
	vm.register("GET_ANIM_DURATION", func(v, t, a: Array) -> Variant:
		return v.f32(host.anim_length(_s(v, t, a[0]), _s(v, t, a[1]))))
	vm.register("HAS_ENTITY_ANIM_FINISHED", func(v, t, a: Array) -> Variant:
		var ph: float = host.anim_phase(v.as_int(a[0]), _s(v, t, a[1]), _s(v, t, a[2]))
		return 1 if ph < 0.0 or ph >= 1.0 else 0)
	vm.register("FORCE_PED_AI_AND_ANIMATION_UPDATE", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("SET_SYNCHRONIZED_SCENE_PHASE", func(v, _t, a: Array) -> Variant:
		var sc: Dictionary = host.scenes.get(v.as_int(a[0]), {})
		if not sc.is_empty():
			sc["phase"] = clampf(v.as_float(a[1]), 0.0, 1.0)
		return null)
	vm.register("SET_SYNCHRONIZED_SCENE_LOOPED", func(v, _t, a: Array) -> Variant:
		var sc: Dictionary = host.scenes.get(v.as_int(a[0]), {})
		if not sc.is_empty():
			sc["looped"] = v.as_int(a[1]) != 0
		return null)
	vm.register("GET_SYNCHRONIZED_SCENE_PHASE", func(v, _t, a: Array) -> Variant:
		return v.f32(host.scenes.get(v.as_int(a[0]), {}).get("phase", 0.0)))
	vm.register("IS_SYNCHRONIZED_SCENE_RUNNING", func(v, _t, a: Array) -> Variant:
		return 1 if host.scene_running(v.as_int(a[0])) else 0)
	# (scene, entity, bone index): the scene's origin is an offset in that bone's frame (-1: the entity's root; missions
	# round 19, ScriptHost.scene_origin / entity_bones.gd)
	vm.register("ATTACH_SYNCHRONIZED_SCENE_TO_ENTITY", func(v, _t, a: Array) -> Variant:
		var sc: Dictionary = host.scenes.get(v.as_int(a[0]), {})
		if not sc.is_empty():
			sc["attached"] = v.as_int(a[1])
			sc["attached_bone"] = v.as_int(a[2])
		return null)
	vm.register("IS_ENTITY_PLAYING_ANIM", func(v, t, a: Array) -> Variant:
		var anim: Array = host.entity_state(v.as_int(a[0])).get("anim", [])
		if anim.size() < 3 or anim[0] != _s(v, t, a[1]).to_lower() or anim[1] != _s(v, t, a[2]).to_lower():
			return 0
		return 1 if anim[2] < 0 or host.scene_running(anim[2]) else 0)

# -- vehicle recordings ---------------------------------------------------------------------
static func _recordings(vm, host) -> void:
	vm.register("REQUEST_VEHICLE_RECORDING", func(v, t, a: Array) -> Variant:
		host.request_recording(v.as_int(a[0]), _s(v, t, a[1]))
		return null)
	vm.register("HAS_VEHICLE_RECORDING_BEEN_LOADED", func(v, t, a: Array) -> Variant:
		return 1 if host.recording_loaded(v.as_int(a[0]), _s(v, t, a[1])) else 0)
	vm.register("REMOVE_VEHICLE_RECORDING", func(_v, _t, _a: Array) -> Variant: return null)
	# the recorded vehicle follows the recording (VehicleRecording, gamedata/recordings); times are ms
	vm.register("START_PLAYBACK_RECORDED_VEHICLE", func(v, t, a: Array) -> Variant:
		host.start_playback(v.as_int(a[0]), v.as_int(a[1]), _s(v, t, a[2]))
		return null)
	vm.register("START_PLAYBACK_RECORDED_VEHICLE_WITH_FLAGS", func(v, t, a: Array) -> Variant:
		host.start_playback(v.as_int(a[0]), v.as_int(a[1]), _s(v, t, a[2]), maxf(v.as_float(a[4]), 0.0))
		return null)
	# (vehicle, recording, script, speed, driving style), missions round 21: the AI drives the recording's path at its own
	# pace from where the vehicle is (family2 0x27D9B: Jimmy's bike along the cycle path, 15 m/s, once it is at the path's
	# start; 0x290B3 / 0x2914C restart it with another driving style halfway, by Vespucci's beach). Played as the
	# recording from its point nearest the vehicle (INFERRED: no road AI; the speed argument is not modelled). Started
	# from 0 each time, Jimmy was put back at the stand at every restyle
	vm.register("START_PLAYBACK_RECORDED_VEHICLE_USING_AI", func(v, t, a: Array) -> Variant:
		var veh: int = v.as_int(a[0])
		var r: VehicleRecording = host.recording(v.as_int(a[1]), _s(v, t, a[2]))
		var n: Node3D = host.entity(veh)
		var skip := 0.0
		var cur: Dictionary = host.entity_state(veh).get("playback", {})
		if not cur.is_empty() and cur.get("data") == r and r != null:
			cur["paused"] = false  # already driving this recording: the AI carries on from where it is (a restyle)
			cur["speed"] = 1.0
			return null
		if r != null and n != null and r.duration > 0.0:
			var at: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
			var p := Vector3(float(at[0]), float(at[1]), float(at[2]))
			var best := INF
			var ts := 0.0
			while ts <= r.duration:
				var d: float = (r.sample(ts)["pos"] as Vector3).distance_squared_to(p)
				if d < best:
					best = d
					skip = ts * 1000.0
				ts += 0.25
			# refined to 10 ms around the coarse hit, never behind it: a restart must not put the vehicle back (family2's
			# two restyles are gated by an angled area; a step back across its edge restarted Jimmy every other frame)
			var c := skip / 1000.0
			ts = maxf(c - 0.25, 0.0)
			while ts <= minf(c + 0.25, r.duration):
				var d2: float = (r.sample(ts)["pos"] as Vector3).distance_squared_to(p)
				if d2 < best:
					best = d2
					skip = ts * 1000.0
				ts += 0.01
			skip = minf(skip + 20.0, r.duration * 1000.0)
		host.start_playback(veh, v.as_int(a[1]), _s(v, t, a[2]), skip)
		host.entity_state(veh).get("playback", {})["ai"] = true
		return null)
	# missions round 28: (vehicle, ms, driving style, p3) right after START_PLAYBACK_RECORDED_VEHICLE (ScriptHost)
	vm.register("SET_PLAYBACK_TO_USE_AI_TRY_TO_REVERT_BACK_LATER", func(v, _t, a: Array) -> Variant:
		host.playback_ai_revert(v.as_int(a[0]))
		return null)
	vm.register("STOP_PLAYBACK_RECORDED_VEHICLE", func(v, _t, a: Array) -> Variant:
		host.stop_playback(v.as_int(a[0]))
		return null)
	vm.register("SKIP_TO_END_AND_STOP_PLAYBACK_RECORDED_VEHICLE", func(v, _t, a: Array) -> Variant:
		var pb: Dictionary = host.entity_state(v.as_int(a[0])).get("playback", {})
		if not pb.is_empty() and pb.get("data") != null:
			pb["time"] = pb.data.duration * 1000.0
			host._apply_playback(v.as_int(a[0]))
		host.stop_playback(v.as_int(a[0]))
		return null)
	for nm in ["PAUSE_PLAYBACK_RECORDED_VEHICLE", "UNPAUSE_PLAYBACK_RECORDED_VEHICLE"]:
		var paused: bool = nm.begins_with("PAUSE")
		vm.register(nm, func(v, _t, a: Array) -> Variant:
			var pb: Dictionary = host.entity_state(v.as_int(a[0])).get("playback", {})
			if not pb.is_empty():
				pb["paused"] = paused
			return null)
	vm.register("IS_PLAYBACK_GOING_ON_FOR_VEHICLE", func(v, _t, a: Array) -> Variant:
		return 1 if host.playback_going_on(v.as_int(a[0])) else 0)
	vm.register("GET_TIME_POSITION_IN_RECORDING", func(v, _t, a: Array) -> Variant:
		return v.f32(host.entity_state(v.as_int(a[0])).get("playback", {}).get("time", 0.0)))
	vm.register("SET_PLAYBACK_SPEED", func(v, _t, a: Array) -> Variant:
		var pb: Dictionary = host.entity_state(v.as_int(a[0])).get("playback", {})
		if not pb.is_empty():
			pb["speed"] = v.as_float(a[1])
		return null)
	vm.register("SKIP_TIME_IN_PLAYBACK_RECORDED_VEHICLE", func(v, _t, a: Array) -> Variant:
		var pb: Dictionary = host.entity_state(v.as_int(a[0])).get("playback", {})
		# missions round 28 (INFERRED): an AI-driven playback (START_PLAYBACK_RECORDED_VEHICLE_USING_AI) drives the path
		# from where the vehicle is; a skip moves the AI's target, not the vehicle. Played here as no skip (The Jewel
		# Store Job's storm-drain jump skips 6 s into jhuber722 at its start, 0x95357, and waits for the bike in an area
		# 2 s along it, 0x95205: put 6 s on, the bike was past it). QC_OLD_AI_SKIP=1: the skip jumps as for the others
		if not pb.is_empty() and pb.get("ai", false) and OS.get_environment("QC_OLD_AI_SKIP") != "1":
			return null
		if not pb.is_empty():
			pb["time"] = maxf(pb.time + v.as_float(a[1]), 0.0)
			host._apply_playback(v.as_int(a[0]))
		return null)
	vm.register("SET_VEHICLE_ACTIVE_DURING_PLAYBACK", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("GET_TOTAL_DURATION_OF_VEHICLE_RECORDING", func(v, t, a: Array) -> Variant:
		var r: VehicleRecording = host.recording(v.as_int(a[0]), _s(v, t, a[1]))
		return v.f32(r.duration * 1000.0 if r != null else 0.0))
	# (recording, time ms, set)
	vm.register("GET_POSITION_OF_VEHICLE_RECORDING_AT_TIME", func(v, t, a: Array) -> Variant:
		var r: VehicleRecording = host.recording(v.as_int(a[0]), _s(v, t, a[2]))
		if r == null:
			return [0.0, 0.0, 0.0]
		var p: Vector3 = r.sample(v.as_float(a[1]) / 1000.0)["pos"]
		return [v.f32(p.x), v.f32(p.y), v.f32(p.z)])
	vm.register("GET_ROTATION_OF_VEHICLE_RECORDING_AT_TIME", func(v, t, a: Array) -> Variant:
		var r: VehicleRecording = host.recording(v.as_int(a[0]), _s(v, t, a[2]))
		if r == null:
			return [0.0, 0.0, 0.0]
		var e := VehicleRecording.gta_rotation(r.sample(v.as_float(a[1]) / 1000.0))
		return [v.f32(e.x), v.f32(e.y), v.f32(e.z)])

## A spline cam's length in ms: SET_CAM_SPLINE_DURATION's, else its nodes' lengths summed.
static func _spline_total(c: Dictionary) -> int:
	if int(c.get("spline_ms", 0)) > 0:
		return int(c["spline_ms"])
	var s := 0
	for ms in c.get("spline", []):
		s += int(ms)
	return s

## [phase 0..1, node index, node phase 0..1] of a spline cam now (elapsed game time since it was made active).
static func _spline_at(host, c: Dictionary) -> Array:
	var nodes: Array = c.get("spline", [])
	var total := _spline_total(c)
	if nodes.is_empty() or total <= 0:
		return [0.0, 0, 0.0]
	var el := clampi(int(host.vm.time_ms) - int(c.get("spline_t0", host.vm.time_ms)), 0, total)
	var scale := float(total) / float(maxi(_spline_total({"spline": nodes}), 1))   # (a set duration stretches the nodes)
	var acc := 0.0
	for i in nodes.size():
		var len_i := float(nodes[i]) * scale
		if el < acc + len_i or i == nodes.size() - 1:
			return [float(el) / float(total), i, clampf((float(el) - acc) / len_i, 0.0, 1.0) if len_i > 0.0 else 1.0]
		acc += len_i
	return [1.0, nodes.size() - 1, 1.0]

# -- script cameras (VR: the headset owns the view; script cams are kept as state) --------------
static func _cams(vm, host) -> void:
	var make := func(params: Dictionary) -> int:
		var h: int = host.next_cam
		host.next_cam += 1
		params["spline_t0"] = int(host.vm.time_ms)
		host.cams[h] = params
		return h
	vm.register("CREATE_CAM_WITH_PARAMS", func(v, t, a: Array) -> Variant:
		return make.call({"name": _s(v, t, a[0]), "pos": [v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])],
			"rot": [v.as_float(a[4]), v.as_float(a[5]), v.as_float(a[6])], "fov": v.as_float(a[7]), "active": v.as_int(a[8]) != 0}))
	vm.register("CREATE_CAMERA", func(v, _t, a: Array) -> Variant: return make.call({"hash": v.as_int(a[0]), "active": v.as_int(a[1]) != 0}))
	# missions round 28: (cam hash, x, y, z, rx, ry, rz, fov, active, rotation order), as CREATE_CAM_WITH_PARAMS by hash
	# (The Jewel Store Job's spline nodes are DEFAULT_SCRIPTED_CAMERA cams made with it; unbound, every node cam was 0)
	vm.register("CREATE_CAMERA_WITH_PARAMS", func(v, _t, a: Array) -> Variant:
		return make.call({"hash": v.as_int(a[0]), "pos": [v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])],
			"rot": [v.as_float(a[4]), v.as_float(a[5]), v.as_float(a[6])], "fov": v.as_float(a[7]), "active": v.as_int(a[8]) != 0}))
	# missions round 28: spline cams as timing only (VR: the headset owns the view). Each node's length (ms) is kept; the
	# spline runs from when the cam is made active over the nodes' total (or SET_CAM_SPLINE_DURATION's), and the phase /
	# node index / node phase answer from the elapsed game time. The Jewel Store Job's storm-drain jump (0x89D3B) waits for
	# its spline's phase to reach 1 before it gives control back; unbound, the phase read 0 forever.
	var add_node := func(cam: int, ms: int) -> void:
		if host.cams.has(cam):
			var c: Dictionary = host.cams[cam]
			var nodes: Array = c.get("spline", [])
			nodes.append(maxi(ms, 0))
			c["spline"] = nodes
	vm.register("ADD_CAM_SPLINE_NODE", func(v, _t, a: Array) -> Variant:
		add_node.call(v.as_int(a[0]), v.as_int(a[7]))
		return null)
	for nm in ["ADD_CAM_SPLINE_NODE_USING_CAMERA", "ADD_CAM_SPLINE_NODE_USING_CAMERA_FRAME"]:
		vm.register(nm, func(v, _t, a: Array) -> Variant:
			add_node.call(v.as_int(a[0]), v.as_int(a[2]))
			return null)
	vm.register("ADD_CAM_SPLINE_NODE_USING_GAMEPLAY_FRAME", func(v, _t, a: Array) -> Variant:
		add_node.call(v.as_int(a[0]), v.as_int(a[1]))
		return null)
	vm.register("SET_CAM_SPLINE_DURATION", func(v, _t, a: Array) -> Variant:
		if host.cams.has(v.as_int(a[0])):
			host.cams[v.as_int(a[0])]["spline_ms"] = v.as_int(a[1])
		return null)
	vm.register("SET_CAM_SPLINE_PHASE", func(v, _t, a: Array) -> Variant:
		var c: Dictionary = host.cams.get(v.as_int(a[0]), {})
		if not c.is_empty():
			c["spline_t0"] = int(host.vm.time_ms) - int(v.as_float(a[1]) * float(_spline_total(c)))
		return null)
	vm.register("GET_CAM_SPLINE_PHASE", func(v, _t, a: Array) -> Variant:
		return v.f32(_spline_at(host, host.cams.get(v.as_int(a[0]), {}))[0]))
	vm.register("GET_CAM_SPLINE_NODE_INDEX", func(v, _t, a: Array) -> Variant:
		return int(_spline_at(host, host.cams.get(v.as_int(a[0]), {}))[1]))
	vm.register("GET_CAM_SPLINE_NODE_PHASE", func(v, _t, a: Array) -> Variant:
		return v.f32(_spline_at(host, host.cams.get(v.as_int(a[0]), {}))[2]))
	vm.register("IS_CAM_SPLINE_PAUSED", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("CREATE_CAM", func(v, t, a: Array) -> Variant: return make.call({"name": _s(v, t, a[0]), "active": v.as_int(a[1]) != 0}))
	vm.register("DOES_CAM_EXIST", func(v, _t, a: Array) -> Variant: return 1 if host.cams.has(v.as_int(a[0])) else 0)
	vm.register("DESTROY_CAM", func(v, _t, a: Array) -> Variant:
		host.cams.erase(v.as_int(a[0]))
		return null)
	vm.register("DESTROY_ALL_CAMS", func(_v, _t, _a: Array) -> Variant:
		host.cams.clear()
		return null)
	vm.register("SET_CAM_ACTIVE", func(v, _t, a: Array) -> Variant:
		if host.cams.has(v.as_int(a[0])):
			var c: Dictionary = host.cams[v.as_int(a[0])]
			if v.as_int(a[1]) != 0 and not c.get("active", false):
				c["spline_t0"] = int(host.vm.time_ms)   # (a spline cam runs from here)
			c["active"] = v.as_int(a[1]) != 0
		return null)
	vm.register("IS_CAM_ACTIVE", func(v, _t, a: Array) -> Variant:
		return 1 if host.cams.get(v.as_int(a[0]), {}).get("active", false) else 0)
	vm.register("SET_CAM_PARAMS", func(v, _t, a: Array) -> Variant:
		if host.cams.has(v.as_int(a[0])):
			var c: Dictionary = host.cams[v.as_int(a[0])]
			c["pos"] = [v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])]
			c["rot"] = [v.as_float(a[4]), v.as_float(a[5]), v.as_float(a[6])]
			c["fov"] = v.as_float(a[7])
		return null)
	# missions round 26: a script cam's coordinates, rotation and field of view kept as its state (unbound, GET_CAM_ROT read
	# 0 and jewelry_setup1's glasses camera lost every turn of the stick; IS_ENTITY_ON_SCREEN reads them, ScriptHost.on_screen)
	vm.register("SET_CAM_COORD", func(v, _t, a: Array) -> Variant:
		if host.cams.has(v.as_int(a[0])):
			host.cams[v.as_int(a[0])]["pos"] = [v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])]
		return null)
	vm.register("SET_CAM_ROT", func(v, _t, a: Array) -> Variant:
		if host.cams.has(v.as_int(a[0])):
			host.cams[v.as_int(a[0])]["rot"] = [v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])]
		return null)
	vm.register("SET_CAM_FOV", func(v, _t, a: Array) -> Variant:
		if host.cams.has(v.as_int(a[0])):
			host.cams[v.as_int(a[0])]["fov"] = v.as_float(a[1])
		return null)
	vm.register("GET_CAM_COORD", func(v, _t, a: Array) -> Variant:
		var p: Array = host.cams.get(v.as_int(a[0]), {}).get("pos", [0.0, 0.0, 0.0])
		return [v.f32(float(p[0])), v.f32(float(p[1])), v.f32(float(p[2]))])
	vm.register("GET_CAM_ROT", func(v, _t, a: Array) -> Variant:
		var r: Array = host.cams.get(v.as_int(a[0]), {}).get("rot", [0.0, 0.0, 0.0])
		return [v.f32(float(r[0])), v.f32(float(r[1])), v.f32(float(r[2]))])
	vm.register("GET_CAM_FOV", func(v, _t, a: Array) -> Variant:
		return v.f32(float(host.cams.get(v.as_int(a[0]), {}).get("fov", 50.0))))
	vm.register("RENDER_SCRIPT_CAMS", func(v, _t, a: Array) -> Variant:
		host.script_cams_rendering = v.as_int(a[0]) != 0
		host.ui_call("camera", {"call": "RENDER_SCRIPT_CAMS", "on": host.script_cams_rendering})
		return null)
	for n in ["STOP_CAM_SHAKING", "SET_GAMEPLAY_CAM_RELATIVE_HEADING", "SET_GAMEPLAY_CAM_RELATIVE_PITCH",
			"SET_CINEMATIC_BUTTON_ACTIVE", "STOP_GAMEPLAY_HINT"]:
		vm.register(n, func(_v, _t, _a: Array) -> Variant: return null)  # the VR head pose is the player's
	vm.register("IS_GAMEPLAY_HINT_ACTIVE", func(_v, _t, _a: Array) -> Variant: return 0)

# -- audio --------------------------------------------------------------------------------------
static func _audio(vm, host) -> void:
	# the mission-complete stinger (mission_stat_watcher: SET_AUDIO_FLAG("HoldMissionCompleteWhenPrepared"),
	# PLAY_MISSION_COMPLETE_AUDIO, then it waits on IS_MISSION_COMPLETE_READY_FOR_UI before the results screen): the
	# host streams nothing for it, so it is ready at once; the sound itself goes to the UI as a "sound" call
	vm.register("SET_AUDIO_FLAG", func(v, t, a: Array) -> Variant:
		host.audio_flags[_s(v, t, a[0])] = v.as_int(a[1]) != 0
		return null)
	vm.register("PLAY_MISSION_COMPLETE_AUDIO", func(v, t, a: Array) -> Variant:
		host.ui_call("sound", {"call": "PLAY_MISSION_COMPLETE_AUDIO", "name": _s(v, t, a[0])})
		return null)
	vm.register("IS_MISSION_COMPLETE_READY_FOR_UI", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("IS_MISSION_COMPLETE_PLAYING", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("START_AUDIO_SCENE", func(v, t, a: Array) -> Variant:
		host.audio_scenes[_s(v, t, a[0]).to_upper()] = true
		return 1)
	vm.register("STOP_AUDIO_SCENE", func(v, t, a: Array) -> Variant:
		host.audio_scenes.erase(_s(v, t, a[0]).to_upper())
		return null)
	vm.register("STOP_AUDIO_SCENES", func(_v, _t, _a: Array) -> Variant:
		host.audio_scenes.clear()
		return null)
	vm.register("IS_AUDIO_SCENE_ACTIVE", func(v, t, a: Array) -> Variant:
		return 1 if host.audio_scenes.has(_s(v, t, a[0]).to_upper()) else 0)
	vm.register("GET_SOUND_ID", func(_v, _t, _a: Array) -> Variant:
		var id: int = host.next_sound
		host.next_sound += 1
		host.sounds[id] = {}
		return id)
	vm.register("RELEASE_SOUND_ID", func(v, _t, a: Array) -> Variant:
		host.sounds.erase(v.as_int(a[0]))
		return null)
	vm.register("STOP_SOUND", func(v, _t, a: Array) -> Variant:
		if host.sounds.has(v.as_int(a[0])):
			host.sounds[v.as_int(a[0])] = {}
		host.ui_call("sound", {"call": "STOP_SOUND", "id": v.as_int(a[0])})
		return null)
	vm.register("PLAY_SOUND_FROM_COORD", func(v, t, a: Array) -> Variant:
		var d := {"name": _s(v, t, a[1]), "set": _s(v, t, a[5]), "pos": [v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4])]}
		if host.sounds.has(v.as_int(a[0])):
			host.sounds[v.as_int(a[0])] = d
		host.ui_call("sound", d.merged({"call": "PLAY_SOUND_FROM_COORD", "id": v.as_int(a[0])}))
		return null)
	# script audio banks: the audio system (scripts/audio) streams banks on demand; the request
	# reports loaded so scripts proceed, and the bank names are recorded for the audio side
	for n in ["REQUEST_SCRIPT_AUDIO_BANK", "REQUEST_AMBIENT_AUDIO_BANK", "REQUEST_MISSION_AUDIO_BANK", "HINT_SCRIPT_AUDIO_BANK"]:
		vm.register(n, func(v, t, a: Array) -> Variant:
			host.audio_banks[_s(v, t, a[0]).to_upper()] = true
			return 1)
	vm.register("RELEASE_NAMED_SCRIPT_AUDIO_BANK", func(v, t, a: Array) -> Variant:
		host.audio_banks.erase(_s(v, t, a[0]).to_upper())
		return null)
	vm.register("RELEASE_SCRIPT_AUDIO_BANK", func(_v, _t, _a: Array) -> Variant:
		host.audio_banks.clear()
		return null)
	# synchronized-scene audio: prepared on request (the audio system streams it with the scene)
	vm.register("PREPARE_SYNCHRONIZED_AUDIO_EVENT", func(v, t, a: Array) -> Variant:
		host.ui_call("sound", {"call": "PREPARE_SYNCHRONIZED_AUDIO_EVENT", "event": _s(v, t, a[0])})
		return 1)
	vm.register("PREPARE_SYNCHRONIZED_AUDIO_EVENT_FOR_SCENE", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("PLAY_SYNCHRONIZED_AUDIO_EVENT", func(v, _t, a: Array) -> Variant:
		host.ui_call("sound", {"call": "PLAY_SYNCHRONIZED_AUDIO_EVENT", "scene": v.as_int(a[0])})
		return 1)
	vm.register("STOP_SYNCHRONIZED_AUDIO_EVENT", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("REGISTER_SCRIPT_WITH_AUDIO", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("UNREGISTER_SCRIPT_WITH_AUDIO", func(_v, _t, _a: Array) -> Variant: return null)
	# music events (audio's music system plays them); scripts wait on these answers (armenian2's fail
	# loop retries TRIGGER_MUSIC_EVENT("ARM2_MISSION_FAIL") until it returns true), so they always succeed
	vm.register("PREPARE_MUSIC_EVENT", func(v, t, a: Array) -> Variant:
		host.ui_call("music", {"call": "PREPARE_MUSIC_EVENT", "event": _s(v, t, a[0])})
		return 1)
	vm.register("TRIGGER_MUSIC_EVENT", func(v, t, a: Array) -> Variant:
		host.ui_call("music", {"call": "TRIGGER_MUSIC_EVENT", "event": _s(v, t, a[0])})
		return 1)
	vm.register("CANCEL_MUSIC_EVENT", func(v, t, a: Array) -> Variant:
		host.ui_call("music", {"call": "CANCEL_MUSIC_EVENT", "event": _s(v, t, a[0])})
		return 1)
	_conversations(vm, host)

# -- scripted conversations (host.conversation: script_conversation.gd) ----------------------------
static func _conversations(vm, host) -> void:
	var conv = host.conversation
	vm.register("CREATE_NEW_SCRIPTED_CONVERSATION", func(_v, _t, _a: Array) -> Variant:
		conv.create()
		return null)
	vm.register("ADD_PED_TO_CONVERSATION", func(v, t, a: Array) -> Variant:
		conv.add_ped(v.as_int(a[0]), v.as_int(a[1]), _s(v, t, a[2]))
		return null)
	# (speaker, audio filename, subtitle label, listener, volume type, is random, interruptible, ducks radio,
	#  ducks score, audibility, headset, don't interrupt for special ability, pad speaker)
	vm.register("ADD_LINE_TO_CONVERSATION", func(v, t, a: Array) -> Variant:
		var flags := []
		for k in range(5, 13):
			flags.push_back(v.as_int(a[k]) != 0 if k != 9 else v.as_int(a[k]))
		conv.add_line(v.as_int(a[0]), _s(v, t, a[1]), _s(v, t, a[2]), v.as_int(a[3]), v.as_int(a[4]), flags)
		return null)
	vm.register("START_SCRIPT_CONVERSATION", func(v, _t, a: Array) -> Variant:
		conv.start(false, v.as_int(a[0]) != 0)
		return null)
	vm.register("PRELOAD_SCRIPT_CONVERSATION", func(v, _t, a: Array) -> Variant:
		conv.preload_conversation(false, v.as_int(a[0]) != 0)
		return null)
	vm.register("START_SCRIPT_PHONE_CONVERSATION", func(v, _t, a: Array) -> Variant:
		conv.start(true, v.as_int(a[0]) != 0)
		return null)
	vm.register("PRELOAD_SCRIPT_PHONE_CONVERSATION", func(v, _t, a: Array) -> Variant:
		conv.preload_conversation(true, v.as_int(a[0]) != 0)
		return null)
	vm.register("START_PRELOADED_CONVERSATION", func(_v, _t, _a: Array) -> Variant:
		conv.start_preloaded()
		return null)
	vm.register("GET_IS_PRELOADED_CONVERSATION_READY", func(_v, _t, _a: Array) -> Variant:
		return 1 if conv.state == "preloaded" else 0)
	vm.register("IS_SCRIPTED_CONVERSATION_LOADED", func(_v, _t, _a: Array) -> Variant: return 1 if conv.loaded() else 0)
	vm.register("IS_SCRIPTED_CONVERSATION_ONGOING", func(_v, _t, _a: Array) -> Variant: return 1 if conv.ongoing() else 0)
	vm.register("IS_MOBILE_PHONE_CALL_ONGOING", func(_v, _t, _a: Array) -> Variant: return 1 if conv.phone_call_ongoing() else 0)
	vm.register("GET_CURRENT_SCRIPTED_CONVERSATION_LINE", func(_v, _t, _a: Array) -> Variant: return conv.current_line())
	vm.register("STOP_SCRIPTED_CONVERSATION", func(v, _t, a: Array) -> Variant: return conv.stop(v.as_int(a[0]) != 0))
	vm.register("PAUSE_SCRIPTED_CONVERSATION", func(v, _t, a: Array) -> Variant:
		conv.pause(true)
		return null)
	vm.register("RESTART_SCRIPTED_CONVERSATION", func(_v, _t, _a: Array) -> Variant:
		conv.pause(false)
		return null)
	vm.register("SKIP_TO_NEXT_SCRIPTED_CONVERSATION_LINE", func(_v, _t, _a: Array) -> Variant:
		conv.skip_line()
		return null)
	# text: the conversation's block (e.g. ARM1AUD) is loaded into an additional text slot; a conversation
	# root's text table entry is the line's audio filename
	var request_text := func(v, t, a: Array) -> Variant:
		conv.text_blocks[v.as_int(a[1])] = _s(v, t, a[0]).to_lower()
		return null
	vm.register("REQUEST_ADDITIONAL_TEXT", request_text)
	vm.register("REQUEST_ADDITIONAL_TEXT_FOR_DLC", request_text)
	vm.register("DOES_TEXT_BLOCK_EXIST", func(v, t, a: Array) -> Variant:
		return 1 if host.text_block_exists(_s(v, t, a[0])) else 0)
	vm.register("GET_FILENAME_FOR_AUDIO_CONVERSATION", func(v, t, a: Array) -> Variant:
		var label := _s(v, t, a[0])
		var text: String = conv.text_for(label)
		return v.string_ptr(text if text != "" else label))

# -- pad (control ids -> ScriptHost.control_state: the VR input mapping fills it) ----------------
static func _pad(vm, host) -> void:
	# IS_CONTROL_* see nothing for an action disabled this frame; IS_DISABLED_CONTROL_* see the raw input
	var enabled := func(v, a: Array, which: int) -> Variant:
		var act: int = v.as_int(a[1])
		var off: bool = host.disabled_controls.has(act) or host.disabled_controls.has(-1)
		return 1 if host.control_state(act, which) and not off else 0
	vm.register("IS_CONTROL_PRESSED", func(v, _t, a: Array) -> Variant: return enabled.call(v, a, 0))
	vm.register("IS_CONTROL_JUST_PRESSED", func(v, _t, a: Array) -> Variant: return enabled.call(v, a, 1))
	vm.register("IS_CONTROL_JUST_RELEASED", func(v, _t, a: Array) -> Variant: return enabled.call(v, a, 2))
	vm.register("IS_DISABLED_CONTROL_PRESSED", func(v, _t, a: Array) -> Variant: return 1 if host.control_state(v.as_int(a[1]), 0) else 0)
	vm.register("IS_DISABLED_CONTROL_JUST_PRESSED", func(v, _t, a: Array) -> Variant: return 1 if host.control_state(v.as_int(a[1]), 1) else 0)
	vm.register("IS_DISABLED_CONTROL_JUST_RELEASED", func(v, _t, a: Array) -> Variant: return 1 if host.control_state(v.as_int(a[1]), 2) else 0)
	vm.register("GET_CONTROL_NORMAL", func(v, _t, a: Array) -> Variant: return v.f32(host.control_axis(v.as_int(a[1]), true)))
	vm.register("GET_CONTROL_UNBOUND_NORMAL", func(v, _t, a: Array) -> Variant: return v.f32(host.control_axis(v.as_int(a[1]), true)))
	vm.register("GET_DISABLED_CONTROL_NORMAL", func(v, _t, a: Array) -> Variant: return v.f32(host.control_axis(v.as_int(a[1]), false)))
	vm.register("GET_DISABLED_CONTROL_UNBOUND_NORMAL", func(v, _t, a: Array) -> Variant: return v.f32(host.control_axis(v.as_int(a[1]), false)))
	# missions round 23: (pad, action) -> 0..255, an axis' value with 127 at rest (nativedb), a button 0 / 255. Unbound
	# it answered 0, a stick held fully over: lester1's sofa (0xEE8D: |GET_CONTROL_VALUE(2, 196) - 127| > 32 keeps
	# Michael in the remote's volume loop) never let him put the remote down, so the detonator was never reached.
	# The axis actions (sticks, triggers, the frontend and script axes) are INFERRED from the controls' names.
	var value_of := func(v, a: Array, respect: bool) -> Variant:
		var act: int = v.as_int(a[1])
		if act in AXIS_ACTIONS:
			return clampi(127 + roundi(host.control_axis(act, respect) * 128.0), 0, 255)
		var off: bool = respect and (host.disabled_controls.has(act) or host.disabled_controls.has(-1))
		return 255 if host.control_state(act, 0) and not off else 0
	vm.register("GET_CONTROL_VALUE", func(v, _t, a: Array) -> Variant: return value_of.call(v, a, true))
	vm.register("GET_DISABLED_CONTROL_VALUE", func(v, _t, a: Array) -> Variant: return value_of.call(v, a, false))
	vm.register("IS_CONTROL_ENABLED", func(v, _t, a: Array) -> Variant:
		return 0 if host.disabled_controls.has(v.as_int(a[1])) or host.disabled_controls.has(-1) else 1)
	vm.register("IS_USING_KEYBOARD_AND_MOUSE", func(_v, _t, _a: Array) -> Variant: return 0 if host.xr_input() else 1)
	vm.register("ENABLE_CONTROL_ACTION", func(v, _t, a: Array) -> Variant:
		host.disabled_controls.erase(v.as_int(a[1]))
		return null)
	vm.register("DISABLE_CONTROL_ACTION", func(v, _t, a: Array) -> Variant:
		host.disabled_controls[v.as_int(a[1])] = true
		return null)
	# (pad, action), no result: the action belongs to the script's menu this frame; recorded only (what IS_CONTROL_*
	# answer does not change)
	vm.register("SET_INPUT_EXCLUSIVE", func(v, _t, a: Array) -> Variant:
		host.exclusive_controls[v.as_int(a[1])] = true
		return null)
	vm.register("DISABLE_ALL_CONTROL_ACTIONS", func(_v, _t, _a: Array) -> Variant:
		host.disabled_controls[-1] = true
		return null)

# -- entity geometry, effects, misc ----------------------------------------------------------------
static func _misc(vm, host) -> void:
	vm.register("IS_ENTITY_IN_ANGLED_AREA", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return 0
		var gp := NativesWorld.gpos(n)
		if host.is_ped(v.as_int(a[0])):
			gp.y += NativesWorld.PED_ROOT_HEIGHT  # the ped's root, as GET_ENTITY_COORDS returns it
		var g: Array = NativesWorld.to_gta(gp)
		var p1 := Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
		var p2 := Vector3(v.as_float(a[4]), v.as_float(a[5]), v.as_float(a[6]))
		return 1 if in_angled_area(Vector3(g[0], g[1], g[2]), p1, p2, v.as_float(a[7]), v.as_int(a[9]) != 0) else 0)
	vm.register("GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return [0.0, 0.0, 0.0]
		# GTA offsets are entity-space (x right, y forward, z up)
		var local := NativesWorld.to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
		var w := NativesWorld.gxform(n) * local
		if host.is_ped(v.as_int(a[0])):
			w.y += NativesWorld.PED_ROOT_HEIGHT
		var g: Array = NativesWorld.to_gta(w)
		return [v.f32(g[0]), v.f32(g[1]), v.f32(g[2])])
	# (from xyz, to xyz, radius, flags, entity to ignore, p9) -> handle: franklin0 checks the 5 m behind the van is clear
	# before D is let out (0x799; "Find a better position to let D out" while its result is not ready / hit). A ray along
	# the capsule's axis (ScriptHost.shape_test), the radius not swept: INFERRED (missions round 17)
	vm.register("START_SHAPE_TEST_CAPSULE", func(v, _t, a: Array) -> Variant:
		var from := NativesWorld.to_godot(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var to := NativesWorld.to_godot(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5]))
		return host.shape_test(from, to, v.as_int(a[8])))
	# the inverse: a world point in the entity's own space (x right, y forward, z up); missions round 17
	vm.register("GET_OFFSET_FROM_ENTITY_GIVEN_WORLD_COORDS", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return [0.0, 0.0, 0.0]
		var w := NativesWorld.to_godot(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
		if host.is_ped(v.as_int(a[0])):
			w.y -= NativesWorld.PED_ROOT_HEIGHT
		var g: Array = NativesWorld.to_gta(NativesWorld.gxform(n).affine_inverse() * w)
		return [v.f32(g[0]), v.f32(g[1]), v.f32(g[2])])
	vm.register("GET_OFFSET_FROM_COORD_AND_HEADING_IN_WORLD_COORDS", func(v, _t, a: Array) -> Variant:
		var o := offset_from_heading(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])), v.as_float(a[3]),
			Vector3(v.as_float(a[4]), v.as_float(a[5]), v.as_float(a[6])))
		return [v.f32(o.x), v.f32(o.y), v.f32(o.z)])
	vm.register("SET_ENTITY_COLLISION", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["collision"] = v.as_int(a[1]) != 0
		return null)
	vm.register("IS_ENTITY_ON_SCREEN", func(v, _t, a: Array) -> Variant: return 1 if host.on_screen(v.as_int(a[0])) else 0)
	# missions round 30: (x, y, z, float* sx, float* sy) -> BOOL, the point's place on the screen (0..1 from the top left;
	# false, -1 / -1, behind the view or off it): the rendering script cam's view, else ScriptHost.screen_view (the scope
	# an eye is at, else the HMD's centre eye). trevor2's "Focus the sniper scope on Ron" wants Ron within 0.35 / 0.5 of
	# the middle of the zoomed screen
	vm.register("GET_SCREEN_COORD_FROM_WORLD_COORD", func(v, t, a: Array) -> Variant:
		var p := [v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])]
		var sp: Array = host.script_cam_project(p)
		if sp.is_empty() and not (host.script_cams_rendering and not host._rendering_cam().is_empty()):
			var sv: Dictionary = host.screen_view()
			if not sv.is_empty():
				sp = host.view_project(sv, p)
		var ok: bool = sp.size() == 2 and sp[0] >= 0.0 and sp[0] <= 1.0 and sp[1] >= 0.0 and sp[1] <= 1.0
		v.store_ptr(t, a[3], v.f32(float(sp[0]) if ok else -1.0))
		v.store_ptr(t, a[4], v.f32(float(sp[1]) if ok else -1.0))
		return 1 if ok else 0)
	# missions round 30: () -> float, the gameplay camera's vertical fov: through a scope its zoom (the scope camera's
	# MinFov..MaxFov, WeaponScope.fov: the sniper scope's 45 -> 7.5; trevor2 asks for under 13, zoomed in), else the
	# game's normal first-person view (50, WeaponScope.GAME_FOV: the HMD's own fov is not the game's, VR-forced; the
	# number, not the class, as the script VM compiles without the combat scripts)
	vm.register("GET_GAMEPLAY_CAM_FOV", func(v, _t, _a: Array) -> Variant:
		var sv: Dictionary = host.screen_view()
		return v.f32(float(sv["game_fov"]) if sv.get("scope", false) else 50.0))
	# missions round 27 (natives_pins INFERRED): tracked points, the game's per-point visibility queries. jewelry_setup1
	# makes one per glasses target (0x7F792: CREATE_TRACKED_POINT, then SET_TRACKED_POINT_INFO(point, x, y, z, 0.1)), asks
	# IS_TRACKED_POINT_VISIBLE before IS_ENTITY_ON_SCREEN and IS_SPHERE_VISIBLE when a photo is taken (0x7E31D) and
	# destroys them at the stage's end. Visible = in the view (the rendering script cam's, else the viewport camera's
	# frustum); the game's occlusion query is not modelled (VR-forced, as IS_ENTITY_OCCLUDED). Unbound, every point read
	# invisible and no photo ever counted: stage 3 never ended
	var tracked := {"next": 1}
	vm.register("CREATE_TRACKED_POINT", func(_v, _t, _a: Array) -> Variant:
		var id: int = tracked["next"]
		tracked["next"] = id + 1
		tracked[id] = [0.0, 0.0, 0.0, 0.0]
		return id)
	vm.register("SET_TRACKED_POINT_INFO", func(v, _t, a: Array) -> Variant:
		if tracked.has(v.as_int(a[0])):
			tracked[v.as_int(a[0])] = [v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4])]
		return null)
	vm.register("IS_TRACKED_POINT_VISIBLE", func(v, _t, a: Array) -> Variant:
		var id: int = v.as_int(a[0])
		if id == 0 or not tracked.has(id):
			return 0
		var tp: Array = tracked[id]
		var sv: int = host.sphere_in_script_view([tp[0], tp[1], tp[2]], tp[3]) if host.has_method("sphere_in_script_view") else -1
		if sv >= 0:
			return sv
		var cam: Camera3D = null
		if host is Node and (host as Node).is_inside_tree():
			cam = (host as Node).get_viewport().get_camera_3d()
		return 1 if cam != null and XrView.in_frustum(cam, NativesWorld.to_godot(tp[0], tp[1], tp[2])) else 0)
	# missions round 28: the map's scenario points (ScenarioPoints: the population tiles' own). jewelry_prep1a's trigger
	# builds its depot scene only where its points exist (mission_triggerer_A 0x77C94, DOES_SCENARIO_EXIST_IN_AREA
	# pinned INFERRED), then puts its guard on the smoking point (0xA04B); unbound, both read 0 and the mission waited
	# missions round 28: the weapon wheel as the scripts see it (The Jewel Store Job 0xA16A8: "select BZ gas" waits for
	# HUD component 19, the wheel, to be up with the gas highlighted). The player's own wheel (PlayerWeapons: wheel_open,
	# the segment's pick), or the host's "qc_wheel" meta {open, hash} (tests). Other HUD components read inactive (as
	# before: unbound)
	vm.register("IS_HUD_COMPONENT_ACTIVE", func(v, _t, a: Array) -> Variant:
		return 1 if v.as_int(a[0]) == 19 and bool(_wheel(host).get("open", false)) else 0)
	vm.register("HUD_GET_WEAPON_WHEEL_CURRENTLY_HIGHLIGHTED", func(_v, _t, _a: Array) -> Variant:
		return int(_wheel(host).get("hash", 0)))
	# missions round 28: (ped, ped) -> BOOL, trevor1 0x8578F: Ortega threatened once the player aims at him AND this of
	# (Ortega, the player); 79 sites in 41 scripts. INFERRED as CAN_PED_SEE_HATED_PED (nativedb's (Ped, Ped) -> BOOL
	# sight query): the second ped within 40 m and in front of the first (180 degrees); no occlusion (VR-forced as
	# IS_ENTITY_OCCLUDED). Unbound (0), Ortega was never threatened.
	vm.register("CAN_PED_SEE_HATED_PED", func(v, _t, a: Array) -> Variant:
		var p1: Node3D = host.entity(v.as_int(a[0]))
		var p2: Node3D = host.entity(v.as_int(a[1]))
		if p1 == null or p2 == null:
			return 0
		var d := NativesWorld.gpos(p2) - NativesWorld.gpos(p1)
		if d.length() > 40.0:
			return 0
		var y := NativesWorld.gyaw(p1)
		var fwd := Vector2(-sin(y), cos(y))   # (GTA heading convention, as natives_clothes.heading_towards)
		var g := Vector2(d.x, -d.z)
		return 1 if g.length() < 0.5 or fwd.dot(g.normalized()) >= 0.0 else 0)
	# missions round 28: explosions (ScriptExplosions: CombatExplosion's, fresh for a second, looped ones 25 s). The Jewel
	# Store Job's gas in the vent (0xA18CB: BZ gas, type 21, within 1.5 m); unbound, every query read 0
	vm.register("IS_EXPLOSION_IN_SPHERE", func(v, _t, a: Array) -> Variant:
		return 1 if ScriptExplosions.in_sphere(v.as_int(a[0]), Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), v.as_float(a[4])) else 0)
	vm.register("IS_EXPLOSION_IN_AREA", func(v, _t, a: Array) -> Variant:
		return 1 if ScriptExplosions.in_box(v.as_int(a[0]), Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])),
			Vector3(v.as_float(a[4]), v.as_float(a[5]), v.as_float(a[6]))) else 0)
	vm.register("IS_EXPLOSION_IN_ANGLED_AREA", func(v, _t, a: Array) -> Variant:
		return 1 if ScriptExplosions.in_angled(v.as_int(a[0]), Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])),
			Vector3(v.as_float(a[4]), v.as_float(a[5]), v.as_float(a[6])), v.as_float(a[7])) else 0)
	# missions round 28: thrown projectiles (ScriptProjectiles: the player's thrown weapons). The Jewel Store Job's BZ gas
	# into the roof vent (0xA1838: WEAPON_BZGAS within 1 m of (-622.43, -233.65, 58.41)); unbound, every query read 0
	vm.register("IS_PROJECTILE_TYPE_WITHIN_DISTANCE", func(v, _t, a: Array) -> Variant:
		return 1 if ScriptProjectiles.within(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])), v.as_int(a[3]),
			v.as_float(a[4]), v.as_int(a[5]) != 0) else 0)
	vm.register("IS_PROJECTILE_TYPE_IN_ANGLED_AREA", func(v, _t, a: Array) -> Variant:
		return 1 if ScriptProjectiles.in_angled(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])),
			Vector3(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5])), v.as_float(a[6]), v.as_int(a[7]), v.as_int(a[8]) != 0) else 0)
	vm.register("IS_PROJECTILE_IN_AREA", func(v, _t, a: Array) -> Variant:
		return 1 if ScriptProjectiles.in_box(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])),
			Vector3(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5])), v.as_int(a[6]) != 0) else 0)
	# (ped, weapon, distance, Vector3* out, p4) -> BOOL: the nearest such projectile within the distance of the ped
	vm.register("GET_COORDS_OF_PROJECTILE_TYPE_WITHIN_DISTANCE", func(v, t, a: Array) -> Variant:
		var pn: Node3D = host.entity(v.as_int(a[0]))
		if pn == null:
			return 0
		var g: Array = NativesWorld.to_gta(NativesWorld.gpos(pn))
		var p := ScriptProjectiles.nearest(Vector3(g[0], g[1], g[2]), v.as_int(a[1]), v.as_float(a[2]))
		if p == Vector3.INF:
			return 0
		NativesWaypoints._store_vec(v, t, a[3], p)
		return 1)
	vm.register("DOES_SCENARIO_EXIST_IN_AREA", func(v, _t, a: Array) -> Variant:
		return 1 if ScenarioPoints.count(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])), v.as_float(a[3])) > 0 else 0)
	vm.register("DOES_SCENARIO_OF_TYPE_EXIST_IN_AREA", func(v, t, a: Array) -> Variant:
		return 1 if ScenarioPoints.count(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])), v.as_float(a[4]), _s(v, t, a[3])) > 0 else 0)
	vm.register("DESTROY_TRACKED_POINT", func(v, _t, a: Array) -> Variant:
		if v.as_int(a[0]) != 0:
			tracked.erase(v.as_int(a[0]))
		return null)
	# (entity) -> BOOL, missions round 22 (pinned by hash): the entity out of the view's frustum (VR-forced / INFERRED:
	# no occlusion queries, so an entity behind a wall in front of the camera still reads visible). No camera (the
	# headless harness) sees nothing, as IS_SPHERE_VISIBLE answers 0 there. family2's canal chase loses a rider far
	# behind and occluded (0x233E4) and warps a rider's jet ski only while it is occluded (0x24818)
	vm.register("IS_ENTITY_OCCLUDED", func(v, _t, a: Array) -> Variant:
		var n = host.entity(v.as_int(a[0]))
		if n == null:
			return 0
		var cam: Camera3D = null
		if host is Node and (host as Node).is_inside_tree():
			cam = (host as Node).get_viewport().get_camera_3d()
		if cam == null:
			return 1
		return 0 if XrView.in_frustum(cam, NativesWorld.gpos(n)) else 1)   # render-thread safe (stability round)
	vm.register("IS_ENTITY_ON_FIRE", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("CLEAR_AREA", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("ANIMPOSTFX_PLAY", func(v, t, a: Array) -> Variant:
		host.post_fx[_s(v, t, a[0])] = {"until": host.vm.time_ms + v.as_int(a[1]), "looped": v.as_int(a[2]) != 0}
		host.ui_call("postfx", {"call": "ANIMPOSTFX_PLAY", "effect": _s(v, t, a[0])})
		return null)
	vm.register("ANIMPOSTFX_STOP", func(v, t, a: Array) -> Variant:
		host.post_fx.erase(_s(v, t, a[0]))
		return null)
	vm.register("ANIMPOSTFX_IS_RUNNING", func(v, t, a: Array) -> Variant:
		var fx: Dictionary = host.post_fx.get(_s(v, t, a[0]), {})
		return 1 if not fx.is_empty() and (fx.looped or host.vm.time_ms < fx.until) else 0)
	vm.register("DOES_PARTICLE_FX_LOOPED_EXIST", func(v, _t, a: Array) -> Variant: return 1 if host.ptfx.has(v.as_int(a[0])) else 0)
	vm.register("REMOVE_PARTICLE_FX", func(v, _t, a: Array) -> Variant:
		host.ptfx.erase(v.as_int(a[0]))
		return null)
	vm.register("CLEAR_TIMECYCLE_MODIFIER", func(_v, _t, _a: Array) -> Variant:
		host.ui_call("timecycle", {"call": "CLEAR_TIMECYCLE_MODIFIER"})
		return null)
	vm.register("STAT_SET_INT", func(v, _t, a: Array) -> Variant:
		host.stats[v.as_int(a[0])] = v.as_int(a[1])
		return 1)
	vm.register("STAT_GET_INT", func(v, t, a: Array) -> Variant:
		if not host.stats.has(v.as_int(a[0])):
			return 0
		v.store_ptr(t, a[1], host.stats[v.as_int(a[0])])
		return 1)
	vm.register("SET_GAME_PAUSED", func(v, _t, a: Array) -> Variant:
		host.game_paused = v.as_int(a[0]) != 0
		return null)
	vm.register("SET_MAX_WANTED_LEVEL", func(v, _t, a: Array) -> Variant:
		host.max_wanted_level = v.as_int(a[0])
		return null)
	vm.register("HIDE_HUD_COMPONENT_THIS_FRAME", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("SET_MOBILE_PHONE_POSITION", func(v, _t, a: Array) -> Variant:
		host.ui_call("phone", {"call": "SET_MOBILE_PHONE_POSITION", "pos": [v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])]})
		return null)
	# relationship groups: kept for the ped AI (who fights whom)
	vm.register("ADD_RELATIONSHIP_GROUP", func(v, t, a: Array) -> Variant:
		var h := YscVm.wrap32(YscVm.joaat(_s(v, t, a[0])))
		host.relationships.get_or_add("groups", {})[h] = _s(v, t, a[0])
		v.store_ptr(t, a[1], h)
		return 1)
	vm.register("SET_RELATIONSHIP_BETWEEN_GROUPS", func(v, _t, a: Array) -> Variant:
		host.relationships["%d|%d" % [v.as_int(a[1]), v.as_int(a[2])]] = v.as_int(a[0])
		return null)
	vm.register("CLEAR_RELATIONSHIP_BETWEEN_GROUPS", func(v, _t, a: Array) -> Variant:
		host.relationships.erase("%d|%d" % [v.as_int(a[1]), v.as_int(a[2])])
		return null)
	vm.register("GET_RELATIONSHIP_BETWEEN_GROUPS", func(v, _t, a: Array) -> Variant:
		return host.relationships.get("%d|%d" % [v.as_int(a[0]), v.as_int(a[1])], 255))
	# interiors: the Quest pack streams interiors with the map (scripts/world/quest_interiors.gd);
	# scripts get a stable handle per (type, position) and the interior is ready once the world is
	vm.register("GET_INTERIOR_AT_COORDS_WITH_TYPE", func(v, t, a: Array) -> Variant:
		return host.interior_handle(_s(v, t, a[3]), Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))))
	vm.register("PIN_INTERIOR_IN_MEMORY", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("UNPIN_INTERIOR", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("IS_INTERIOR_READY", func(v, _t, a: Array) -> Variant:
		return 1 if v.as_int(a[0]) != 0 and host.world_ready() else 0)
	vm.register("GET_INTERIOR_AT_COORDS", func(v, _t, a: Array) -> Variant:
		return host.interior_at(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))))
	vm.register("GET_INTERIOR_AT_COORDS_WITH_TYPEHASH", func(v, _t, a: Array) -> Variant:
		return host.interior_at(Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])), v.as_int(a[3])))
	vm.register("GET_INTERIOR_FROM_ENTITY", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n == null:
			return 0
		var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
		return host.interior_at(Vector3(g[0], g[1], g[2])))
	vm.register("IS_VALID_INTERIOR", func(v, _t, a: Array) -> Variant: return 1 if v.as_int(a[0]) != 0 else 0)
	# closest script entities, else the map's own placements (MapObjects, gamedata/map_objects.json)
	vm.register("GET_CLOSEST_OBJECT_OF_TYPE", func(v, _t, a: Array) -> Variant:
		var at := Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var h: int = host.closest_entity("object", at, v.as_float(a[3]), v.as_int(a[4]))
		return h if h != 0 else host.map_object(v.as_int(a[4]), at, v.as_float(a[3])))
	# (x, y, z, radius, model, p5) -> BOOL: a script or map object of the model within the radius
	vm.register("DOES_OBJECT_OF_TYPE_EXIST_AT_COORDS", func(v, _t, a: Array) -> Variant:
		var at := Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		if host.closest_entity("object", at, v.as_float(a[3]), v.as_int(a[4])) != 0:
			return 1
		return 1 if not MapObjects.nearest(v.as_int(a[4]), at, v.as_float(a[3])).is_empty() else 0)
	# (x, y, z, radius, BOOL, BOOL, Ped* out, BOOL, BOOL, pedType) -> BOOL, missions round 22 (bound by name; it was
	# never bound, so lester1's store clerk at the counter (0x3FA16: (127.11, -224.48), 2 m) was never found and the
	# store's cutscene les_1a_mcs_0 never requested): the nearest ped within the radius that is not the player,
	# written to the out pointer. INFERRED: the BOOL flags and the ped type do not filter
	vm.register("GET_CLOSEST_PED", func(v, t, a: Array) -> Variant:
		var at := Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var me: int = host.player_handle()
		var best := 0
		var best_d: float = v.as_float(a[3])
		for h in host.entity_handles_of("ped"):
			if h == me:
				continue
			var n: Node3D = host.entity(h)
			if n == null:
				continue
			var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
			var d := at.distance_to(Vector3(g[0], g[1], g[2]))
			if d <= best_d:
				best = h
				best_d = d
		if best == 0:
			return 0
		v.store_ptr(t, a[6], best)
		return 1)
	vm.register("GET_CLOSEST_VEHICLE", func(v, _t, a: Array) -> Variant:
		return host.closest_entity("vehicle", Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])), v.as_float(a[3]), v.as_int(a[4])))
	vm.register("TERMINATE_ALL_SCRIPTS_WITH_THIS_NAME", func(v, t, a: Array) -> Variant:
		var nm := _s(v, t, a[0]).to_lower()
		for row in host.thread_rows():
			if String(row[1]).to_lower() == nm:
				host.vm.kill(int(row[0]))
		return null)
	vm.register("CLEAR_AREA_OF_VEHICLES", func(_v, _t, _a: Array) -> Variant: return null)  # ambient traffic is the population's
	# entity sets (the streamer's set_entity_set / is_entity_set_active); REFRESH_INTERIOR: the streamer
	# applies set changes at its next update
	vm.register("ACTIVATE_INTERIOR_ENTITY_SET", func(v, t, a: Array) -> Variant:
		host.set_entity_set(v.as_int(a[0]), _s(v, t, a[1]), true)
		return null)
	vm.register("DEACTIVATE_INTERIOR_ENTITY_SET", func(v, t, a: Array) -> Variant:
		host.set_entity_set(v.as_int(a[0]), _s(v, t, a[1]), false)
		return null)
	vm.register("IS_INTERIOR_ENTITY_SET_ACTIVE", func(v, t, a: Array) -> Variant:
		return 1 if host.is_entity_set_active(v.as_int(a[0]), _s(v, t, a[1])) else 0)
	vm.register("REFRESH_INTERIOR", func(_v, _t, _a: Array) -> Variant: return null)
	# model-class tests from the vehicles.meta type (the converter's vehicle index); amphibious types count as
	# their land class (INFERRED)
	for pair in [["IS_THIS_MODEL_A_PLANE", ["PLANE"]], ["IS_THIS_MODEL_A_CAR", ["CAR", "AMPHIBIOUS_AUTOMOBILE"]],
			["IS_THIS_MODEL_A_BIKE", ["BIKE"]], ["IS_THIS_MODEL_A_QUADBIKE", ["QUADBIKE", "AMPHIBIOUS_QUADBIKE"]],
			["IS_THIS_MODEL_A_BICYCLE", ["BICYCLE"]], ["IS_THIS_MODEL_A_HELI", ["HELI"]], ["IS_THIS_MODEL_A_BOAT", ["BOAT"]],
			["IS_THIS_MODEL_A_TRAIN", ["TRAIN"]]]:
		var types: Array = pair[1]
		vm.register(pair[0], func(v, _t, a: Array) -> Variant: return 1 if host.vehicle_type(v.as_int(a[0])) in types else 0)
	var NativesMisc := load("res://scripts/script_vm/natives/natives_misc.gd")
	for n in ["ENABLE_DISPATCH_SERVICE", "SET_ROADS_IN_AREA", "REMOVE_SCENARIO_BLOCKING_AREA", "SET_VEHICLE_HAS_STRONG_AXLES",
			"SET_VEHICLE_RADIO_ENABLED"]:
		vm.register(n, func(_v, _t, _a: Array) -> Variant: return null)
	NativesMisc._const(vm, "GET_IS_HIDEF", 1)
	NativesMisc._const(vm, "IS_CONTENT_ITEM_LOCKED", 0)
	NativesMisc._const(vm, "GET_NUM_DLC_WEAPONS", 0)

## GTA's angled area: the box spanned by the segment p1 -> p2 (its axis),
## `width` across it; z is checked between the two points' heights when
## include_z (the game pads it like an axis-aligned slab).
static func in_angled_area(p: Vector3, p1: Vector3, p2: Vector3, width: float, include_z: bool) -> bool:
	var axis := Vector2(p2.x - p1.x, p2.y - p1.y)
	var len := axis.length()
	if len < 1e-6:
		return false
	var dir := axis / len
	var rel := Vector2(p.x - p1.x, p.y - p1.y)
	var along := rel.dot(dir)
	var across := absf(rel.dot(Vector2(-dir.y, dir.x)))
	if along < 0.0 or along > len or across > width * 0.5:
		return false
	if include_z and (p.z < minf(p1.z, p2.z) or p.z > maxf(p1.z, p2.z)):
		return false
	return true

## World position of an offset (x right, y forward, z up) from a point facing `heading`.
static func offset_from_heading(at: Vector3, heading: float, off: Vector3) -> Vector3:
	var h := deg_to_rad(heading)
	var right := Vector2(cos(h), sin(h))
	var fwd := Vector2(-sin(h), cos(h))
	return Vector3(at.x + right.x * off.x + fwd.x * off.y, at.y + right.y * off.x + fwd.y * off.y, at.z + off.z)
