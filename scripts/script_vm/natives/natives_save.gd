extends RefCounted
## The savegame natives (MISC): what the story scripts call to say what the game saves and when.
##
## * Registration. At boot, standard_global_reg (launched by startup) opens the single-player save block with
##   START_SAVE_DATA(&g_114963, 38594, 1) and registers every saved field of it (REGISTER_INT / BOOL / ENUM / FLOAT /
##   TEXT_LABEL_TO_SAVE, nested in START_SAVE_STRUCT_WITH_SIZE / START_SAVE_ARRAY_WITH_SIZE ... STOP_*), then
##   STOP_SAVE_DATA. startup registers fSaveVersion again and the MP block; sp_dlc_registration and
##   sp_pilotschool_reg their own. scripts/save/save_registry.gd keeps that list: those fields are exactly the
##   script state a save holds. Loading puts the saved values back at STOP_SAVE_DATA, as the game fills its
##   registered globals from the loaded file before the scripts read them (standard_global_reg reads the flow's
##   strand bits right after its STOP_SAVE_DATA).
## * Saving. autosave_controller calls DO_AUTO_SAVE when the flow asks for one and polls IS_AUTO_SAVE_IN_PROGRESS;
##   savegame_bed / save_anywhere open the save menu (SET_SAVE_MENU_ACTIVE) and poll GET_STATUS_OF_MANUAL_SAVE.
##   SaveGame (scripts/save/save_game.gd) writes our own save file (user://saves).
##
## Every native here is unnamed in build 1.0.3889.0's tables: bound by its hash (HASHES; converter/gta5/ysc_pins_save.py
## holds each pin's evidence, test_ysc_pins_save checks the two agree) and by name for scripts exported with names.

const SaveRegistryScript := preload("res://scripts/save/save_registry.gd")

## current-build hash -> nativedb name (pinned: ysc_pins_save.SAVE_PINS)
const HASHES := {
	"0xA2CDB686AB549D8A": "START_SAVE_DATA",
	"0xB6F769D890A34B99": "STOP_SAVE_DATA",
	"0x2714FB94E6EAC372": "START_SAVE_STRUCT_WITH_SIZE",
	"0x648D295A649ED2C3": "STOP_SAVE_STRUCT",
	"0x54DF17092B1F59BA": "START_SAVE_ARRAY_WITH_SIZE",
	"0x6C29B075C8530441": "STOP_SAVE_ARRAY",
	"0xA40FAFA53DFF4362": "REGISTER_INT_TO_SAVE",
	"0x929D7CE0F2CAD21C": "REGISTER_BOOL_TO_SAVE",
	"0x93C679A3AE20C964": "REGISTER_ENUM_TO_SAVE",
	"0x3C17D57F8A1F4336": "REGISTER_FLOAT_TO_SAVE",
	"0x70972D3D43C1B5EB": "REGISTER_TEXT_LABEL_TO_SAVE",
	"0x385F74AF4024D51A": "REGISTER_INT64_TO_SAVE",
	"0xE3BCCCA3244EDF82": "DO_AUTO_SAVE",
	"0x46150A5112561134": "IS_AUTO_SAVE_IN_PROGRESS",
	"0xC83C5315C571C2FE": "SET_FADE_IN_AFTER_LOAD",
	"0x20D668730B14B5F4": "SET_SAVE_MENU_ACTIVE",
	"0xDEBBFB8E738665F4": "GET_STATUS_OF_MANUAL_SAVE",
}
## INFERRED, bound by hash without a pin: the use fits, the evidence does not single the name out
const INFERRED := {
	# (6 | 8 | 12, 0, 0) by savegame_bed after its fade-out, by the sleeping character (static 270: Michael 6 h,
	# Franklin 8 h, Trevor 12 h, the hours each one sleeps in the game); trevor2 (h, 30 | 5 | 15, 0). ADD_TO_CLOCK_TIME
	# and ADVANCE_CLOCK_TIME_TO share the (int, int, int) shape; a relative sleep is ADD_TO_CLOCK_TIME's
	"0x2C9A2F8762B95F5C": "ADD_TO_CLOCK_TIME",
	# (&vec3, &float, &bool, &bool) -> BOOL: startup_positioning's first call (locals 2 / 5 / 7 / 8, the result in
	# local 6); on true with the saved position g114963.f_25093 set it skips the new game's fixed spawn and places the
	# player from those outs. The shape of MISC::GET_SAVE_HOUSE_DETAILS_AFTER_SUCCESSFUL_LOAD (nativedb 0xA4A0065E39C9F25C:
	# position, heading, fade_in_after_load, p3): true on a load (the saved place), false on a new game
	"0xD1CA4C3A111D9BBF": "GET_SAVE_HOUSE_DETAILS_AFTER_SUCCESSFUL_LOAD",
	# () -> BOOL, called only by startup (twice) and standard_global_reg (once): ORed with three MP-transition queries
	# (gb / fm / maintransition) into g3, which the selector reads as "coming from Online" (MainTransition: weapons
	# removed, the phone disabled). A story boot, new or loaded, answers false (rounds 13-14: answering true on a load
	# disabled the loaded game's phone). No nativedb name singled out.
	"0x8EE7901EEE84F67E": "QC_MP_TRANSITION_QUERY",
}
## REGISTER_*_TO_SAVE: slots one registered field takes (a TEXT_LABEL_15 is 16 bytes: two 8-byte slots)
const LEAF_SLOTS := {"REGISTER_TEXT_LABEL_TO_SAVE": 2}

static func install(vm, host) -> void:
	var reg = SaveRegistryScript.attach(host)
	preload("res://scripts/save/save_game.gd").attach(host)  # DO_AUTO_SAVE / the save menu write SaveGame files
	preload("res://scripts/save/save_ui.gd").attach(host)  # the save menu and the saving indicator
	var bind := func(name: String, fn: Callable) -> void:
		vm.register(name, fn)
		for h in HASHES:
			if HASHES[h] == name:
				vm.register(h, fn)
	bind.call("START_SAVE_DATA", func(v, t, a: Array) -> Variant:
		reg.start_data(v.as_int(a[0]), v.as_int(a[1]), v.as_int(a[2]) != 0)
		return null)
	bind.call("STOP_SAVE_DATA", func(v, t, _a: Array) -> Variant:
		reg.stop_data(v, t)
		return null)
	for nm in ["START_SAVE_STRUCT_WITH_SIZE", "START_SAVE_ARRAY_WITH_SIZE"]:
		bind.call(nm, func(v, t, a: Array) -> Variant:
			reg.push(v.as_int(a[0]), v.as_int(a[1]), v.read_string(t, a[2]))
			return null)
	for nm in ["STOP_SAVE_STRUCT", "STOP_SAVE_ARRAY"]:
		bind.call(nm, func(_v, _t, _a: Array) -> Variant:
			reg.pop()
			return null)
	for nm in ["REGISTER_INT_TO_SAVE", "REGISTER_BOOL_TO_SAVE", "REGISTER_ENUM_TO_SAVE", "REGISTER_FLOAT_TO_SAVE",
			"REGISTER_TEXT_LABEL_TO_SAVE", "REGISTER_INT64_TO_SAVE"]:
		var slots: int = LEAF_SLOTS.get(nm, 1)
		var kind: String = nm.trim_prefix("REGISTER_").trim_suffix("_TO_SAVE").to_lower()
		bind.call(nm, func(v, t, a: Array) -> Variant:
			reg.leaf(v.as_int(a[0]), slots, kind, v.read_string(t, a[1]))
			return null)
	bind.call("DO_AUTO_SAVE", func(_v, _t, _a: Array) -> Variant:
		reg.do_auto_save()
		return null)
	bind.call("IS_AUTO_SAVE_IN_PROGRESS", func(_v, _t, _a: Array) -> Variant:
		return 1 if reg.auto_save_in_progress() else 0)
	bind.call("SET_FADE_IN_AFTER_LOAD", func(v, _t, a: Array) -> Variant:
		reg.fade_in_after_load = v.as_int(a[0]) != 0
		return null)
	bind.call("SET_SAVE_MENU_ACTIVE", func(v, _t, a: Array) -> Variant:
		reg.open_save_menu(v.as_int(a[0]) != 0)
		return null)
	bind.call("GET_STATUS_OF_MANUAL_SAVE", func(_v, _t, _a: Array) -> Variant:
		return reg.manual_save_status())
	# named in this build's tables. nativedb: "If true, the player can't save the game": the missions set it at their
	# start and clear it at their cleanup; the pause menu's Load Game / New Game are refused while it is set
	# The flag goes with the script that set it (INFERRED: a mission killed without its cleanup, as StoryStart's
	# shortcut does, must not leave the game unsaveable)
	vm.register("SET_MISSION_FLAG", func(v, t, a: Array) -> Variant:
		var on: bool = v.as_int(a[0]) != 0
		if on != reg.on_mission():
			print("[save] SET_MISSION_FLAG(%s) by %s" % [str(on), str(v.thread_name(t)) if v.has_method("thread_name") and t is int else "?"])
		reg.mission_flag = on
		reg.mission_thread = t if on and t is int else -1
		return null)
	vm.register("GET_MISSION_FLAG", func(_v, _t, _a: Array) -> Variant: return 1 if reg.on_mission() else 0)
	vm.register("0x8EE7901EEE84F67E", func(_v, _t, _a: Array) -> Variant: return 0)
	vm.register("0xD1CA4C3A111D9BBF", func(v, t, a: Array) -> Variant:
		if not reg.booted_from_save:
			return 0
		var p: Vector3 = reg.load_pos
		v.store_ptr(t, a[0], v.f32(p.x))
		v.store_ptr(t, v.as_int(a[0]) + 8, v.f32(p.y))
		v.store_ptr(t, v.as_int(a[0]) + 16, v.f32(p.z))
		v.store_ptr(t, a[1], v.f32(reg.load_heading))
		v.store_ptr(t, a[2], 1 if reg.fade_in_after_load else 0)
		v.store_ptr(t, a[3], 0)
		return 1)
	for h in INFERRED:
		if INFERRED[h] == "ADD_TO_CLOCK_TIME":
			vm.register(h, func(v, _t, a: Array) -> Variant:
				host.add_clock(v.as_int(a[0]) * 3600 + v.as_int(a[1]) * 60 + v.as_int(a[2]))
				return null)
