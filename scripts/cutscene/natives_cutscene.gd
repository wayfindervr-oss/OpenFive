extends RefCounted
## The CUTSCENE natives, on CutsceneRuntime (host.cutscene_runtime). Signatures follow nativedb.
## Names that are only candidates so far (converter/gta5/cutnatives.py OVERLAY, the script builder's
## inference) are logged with the cutscene clock in CutsceneRuntime.native_log: the evidence that
## settles their twins.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

## Names whose calls are logged (candidates and the ones they are told apart from).
const LOGGED := ["SET_SCRIPT_CAN_START_CUTSCENE", "GET_CUTSCENE_TIME", "HAS_CUTSCENE_CUT_THIS_FRAME", "WAS_CUTSCENE_SKIPPED", "HAS_CUTSCENE_FINISHED",
	"SET_CUTSCENE_FADE_VALUES", "GET_ENTITY_INDEX_OF_REGISTERED_ENTITY", "GET_ENTITY_INDEX_OF_CUTSCENE_ENTITY",
	"DOES_CUTSCENE_ENTITY_EXIST", "CAN_SET_ENTER_STATE_FOR_REGISTERED_ENTITY", "CAN_SET_EXIT_STATE_FOR_REGISTERED_ENTITY",
	"CAN_SET_EXIT_STATE_FOR_CAMERA", "REGISTER_ENTITY_FOR_CUTSCENE", "START_CUTSCENE", "START_CUTSCENE_AT_COORDS",
	"REQUEST_CUTSCENE", "REQUEST_CUTSCENE_WITH_PLAYBACK_LIST", "STOP_CUTSCENE", "STOP_CUTSCENE_IMMEDIATELY", "REMOVE_CUTSCENE",
	"SET_CUTSCENE_PED_COMPONENT_VARIATION_FROM_PED", "GET_CUTSCENE_TOTAL_DURATION", "GET_CUTSCENE_PLAY_DURATION"]

static func install(vm, host) -> void:
	var rt := CutsceneRuntime.new(host)
	host.cutscene_runtime = rt
	var reg := func(nm: String, fn: Callable) -> void:
		if nm in LOGGED:
			vm.register(nm, func(v, t, a: Array) -> Variant:
				var r = fn.call(v, t, a)
				var shown := []
				for x in a:
					shown.push_back(v.read_string(t, x) if x >= (1 << 32) and ((x >> 32) & 0xF000) == YscVm.STRINGS else x)
				rt.log_native(nm, shown, r)
				return r)
		else:
			vm.register(nm, fn)
	var s := func(v, t, p) -> String: return v.read_string(t, p)
	var b := func(x: bool) -> int: return 1 if x else 0

	# -- loading --------------------------------------------------------------------------------
	reg.call("REQUEST_CUTSCENE", func(v, t, a: Array) -> Variant:
		rt.request(s.call(v, t, a[0]), v.as_int(a[1]) if a.size() > 1 else 0)
		rt.owner_thread = int(t) if typeof(t) == TYPE_INT else 0
		host.request_cutscene(s.call(v, t, a[0]))  # the host's record (run dumps, gaps)
		return null)
	reg.call("REQUEST_CUTSCENE_WITH_PLAYBACK_LIST", func(v, t, a: Array) -> Variant:
		rt.request(s.call(v, t, a[0]), v.as_int(a[2]) if a.size() > 2 else 0)
		rt.owner_thread = int(t) if typeof(t) == TYPE_INT else 0
		host.request_cutscene(s.call(v, t, a[0]))
		return null)
	reg.call("HAS_CUTSCENE_LOADED", func(_v, _t, _a: Array) -> Variant: return b.call(rt.loaded()))
	reg.call("HAS_THIS_CUTSCENE_LOADED", func(v, t, a: Array) -> Variant: return b.call(rt.loaded(s.call(v, t, a[0]))))
	reg.call("REMOVE_CUTSCENE", func(_v, _t, _a: Array) -> Variant:
		rt.remove()
		return null)
	reg.call("CAN_REQUEST_ASSETS_FOR_CUTSCENE_ENTITY", func(_v, _t, _a: Array) -> Variant:
		return b.call(rt.state == CutsceneRuntime.State.REQUESTED))
	reg.call("IS_CUTSCENE_PLAYBACK_FLAG_SET", func(_v, _t, _a: Array) -> Variant: return 0)
	reg.call("SET_CUTSCENE_ENTITY_STREAMING_FLAGS", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("REQUEST_CUT_FILE", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("HAS_CUT_FILE_LOADED", func(v, t, a: Array) -> Variant: return b.call(CutsceneData.exists(s.call(v, t, a[0]))))
	reg.call("REMOVE_CUT_FILE", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("GET_CUT_FILE_CONCAT_COUNT", func(v, t, a: Array) -> Variant:
		var d := CutsceneData.open(s.call(v, t, a[0]))
		return (d.scene.get("concat", []) as Array).size() if d != null else 0)
	reg.call("IS_CUTSCENE_AUTHORIZED", func(_v, _t, _a: Array) -> Variant: return 1)
		# the lead-in hand-over: flow_controller / launcher_* request a mission's intro cutscene, start the mission
	# thread and pass it the cutscene (the mission then starts the loaded cutscene). The runtime keeps one
	# cutscene for everyone, so this only records the owner (diagnostics). 0xA82578E07F14DD90, pinned on scripts-round3 dafe9fd.
	reg.call("SET_SCRIPT_CAN_START_CUTSCENE", func(v, _t, a: Array) -> Variant:
		rt.owner_thread = v.as_int(a[0]) if a.size() > 0 else rt.owner_thread
		return null)

	# -- entities -------------------------------------------------------------------------------
	reg.call("REGISTER_ENTITY_FOR_CUTSCENE", func(v, t, a: Array) -> Variant:
		rt.register_entity(v.as_int(a[0]), s.call(v, t, a[1]), v.as_int(a[2]), v.as_int(a[3]), v.as_int(a[4]))
		return null)
	reg.call("SET_CUTSCENE_PED_COMPONENT_VARIATION", func(v, t, a: Array) -> Variant:
		rt.set_component(s.call(v, t, a[0]), v.as_int(a[1]), v.as_int(a[2]), v.as_int(a[3]))
		host.cutscene.get_or_add("components", {})["%s|%d" % [s.call(v, t, a[0]), v.as_int(a[1])]] = [v.as_int(a[2]), v.as_int(a[3])]
		return null)
	reg.call("SET_CUTSCENE_PED_COMPONENT_VARIATION_FROM_PED", func(v, t, a: Array) -> Variant:
		var comps: Dictionary = host.entity_state(v.as_int(a[1])).get("components", {})
		for c in comps:
			rt.set_component(s.call(v, t, a[0]), int(c), comps[c][0], comps[c][1])
		return null)
	reg.call("SET_CUTSCENE_PED_PROP_VARIATION", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("GET_ENTITY_INDEX_OF_REGISTERED_ENTITY", func(v, t, a: Array) -> Variant:
		return rt.entity_for(s.call(v, t, a[0]), v.as_int(a[1])))
	reg.call("GET_ENTITY_INDEX_OF_CUTSCENE_ENTITY", func(v, t, a: Array) -> Variant:
		return rt.entity_for(s.call(v, t, a[0]), v.as_int(a[1])))
	reg.call("DOES_CUTSCENE_ENTITY_EXIST", func(v, t, a: Array) -> Variant:
		return b.call(rt.entity_exists(s.call(v, t, a[0]), v.as_int(a[1]))))
	reg.call("CAN_SET_ENTER_STATE_FOR_REGISTERED_ENTITY", func(v, t, a: Array) -> Variant:
		return b.call(rt.playing() and rt.entity_exists(s.call(v, t, a[0]), v.as_int(a[1]))))
	reg.call("CAN_SET_EXIT_STATE_FOR_REGISTERED_ENTITY", func(v, t, a: Array) -> Variant:
		return b.call(rt.can_exit(s.call(v, t, a[0]), v.as_int(a[1]))))
	reg.call("CAN_SET_EXIT_STATE_FOR_CAMERA", func(_v, _t, _a: Array) -> Variant: return b.call(rt.camera_can_exit()))
	reg.call("DOES_CUTSCENE_HANDLE_EXIST", func(_v, _t, _a: Array) -> Variant: return 0)
	reg.call("SET_VEHICLE_MODEL_PLAYER_WILL_EXIT_SCENE", func(_v, _t, _a: Array) -> Variant: return null)

	# -- playback -------------------------------------------------------------------------------
	reg.call("START_CUTSCENE", func(v, _t, a: Array) -> Variant:
		rt.start(v.as_int(a[0]) if a.size() > 0 else 0)
		host.cutscene["playing"] = rt.playing()
		return null)
	reg.call("START_CUTSCENE_AT_COORDS", func(v, _t, a: Array) -> Variant:
		rt.start(v.as_int(a[3]), NativesWorld.to_godot(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])))
		host.cutscene["playing"] = rt.playing()
		return null)
	reg.call("STOP_CUTSCENE", func(_v, _t, _a: Array) -> Variant:
		rt.stop(false)
		return null)
	reg.call("STOP_CUTSCENE_IMMEDIATELY", func(_v, _t, _a: Array) -> Variant:
		rt.stop(true)
		return null)
	reg.call("IS_CUTSCENE_ACTIVE", func(_v, _t, _a: Array) -> Variant: return b.call(rt.active()))
	reg.call("IS_CUTSCENE_PLAYING", func(_v, _t, _a: Array) -> Variant: return b.call(rt.playing()))
	reg.call("HAS_CUTSCENE_FINISHED", func(_v, _t, _a: Array) -> Variant:
		return b.call(rt.state == CutsceneRuntime.State.FINISHED))
	reg.call("WAS_CUTSCENE_SKIPPED", func(_v, _t, _a: Array) -> Variant: return b.call(rt.skipped))
	reg.call("HAS_CUTSCENE_CUT_THIS_FRAME", func(_v, _t, _a: Array) -> Variant: return b.call(rt.cut_this_frame))
	reg.call("GET_CUTSCENE_TIME", func(_v, _t, _a: Array) -> Variant: return rt.time_ms())
	reg.call("GET_CUTSCENE_PLAY_TIME", func(_v, _t, _a: Array) -> Variant: return rt.time_ms())
	reg.call("GET_CUTSCENE_TOTAL_DURATION", func(_v, _t, _a: Array) -> Variant: return rt.duration_ms())
	reg.call("GET_CUTSCENE_END_TIME", func(_v, _t, _a: Array) -> Variant: return rt.duration_ms())
	reg.call("GET_CUTSCENE_PLAY_DURATION", func(_v, _t, _a: Array) -> Variant: return rt.duration_ms())
	reg.call("GET_CUTSCENE_SECTION_PLAYING", func(_v, _t, _a: Array) -> Variant:
		return rt.data.section_at(rt.t + rt.data.clip_start) if rt.data != null and rt.playing() else 0)
	reg.call("GET_CUTSCENE_CONCAT_SECTION_PLAYING", func(_v, _t, _a: Array) -> Variant: return _concat_section(rt))
	reg.call("SET_CUTSCENE_CAN_BE_SKIPPED", func(v, _t, a: Array) -> Variant:
		rt.can_skip = v.as_int(a[0]) != 0
		return null)
	reg.call("SET_CUTSCENE_FADE_VALUES", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("SET_CUTSCENE_ORIGIN", func(v, _t, a: Array) -> Variant:
		rt.override_origin(Transform3D(Basis(Vector3.UP, deg_to_rad(v.as_float(a[3]))), NativesWorld.to_godot(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))))
		return null)
	reg.call("SET_CUTSCENE_TRIGGER_AREA", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("SET_PAD_CAN_SHAKE_DURING_CUTSCENE", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("SET_CAR_GENERATORS_CAN_UPDATE_DURING_CUTSCENE", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("CAN_USE_MOBILE_PHONE_DURING_CUTSCENE", func(_v, _t, _a: Array) -> Variant: return 0)
	reg.call("SET_CAN_DISPLAY_MINIMAP_DURING_CUTSCENE_THIS_UPDATE", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("SET_CUTSCENE_CAM_FAR_CLIP_THIS_UPDATE", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("SET_CUTSCENE_MULTIHEAD_FADE", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("SET_CUTSCENE_MULTIHEAD_FADE_MANUAL", func(_v, _t, _a: Array) -> Variant: return null)
	reg.call("IS_MULTIHEAD_FADE_UP", func(_v, _t, _a: Array) -> Variant: return 0)

## Which part of a concatenated cutscene is playing (concatDataList fStartTime).
static func _concat_section(rt: CutsceneRuntime) -> int:
	if rt.data == null or not rt.playing():
		return 0
	var parts: Array = rt.data.scene.get("concat", [])
	var k := 0
	for i in parts.size():
		if float(parts[i].get("fStartTime", 0.0)) <= rt.t:
			k = i
	return k
