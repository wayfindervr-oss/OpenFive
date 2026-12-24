class_name SaveRegistry
extends RefCounted
## What the story scripts register to save (natives_save.gd): the save blocks (START_SAVE_DATA ... STOP_SAVE_DATA)
## and their registered fields, as global slot runs; plus the save state the natives answer (an autosave in progress,
## the save menu, the fade-in-after-load flag). One per ScriptHost (`SaveRegistry.of(host)`).
##
## Loading: `pending` holds a save's globals (SaveGame.read); each block's saved values are written back at that block's
## STOP_SAVE_DATA, onto the fields registered now (a field the save has and the scripts no longer register is left
## out, one they register that the save lacks keeps its boot value).

signal auto_save_requested
signal save_menu_requested(ignore_vehicle: bool)
## a save was written (or failed): kind "auto" | "manual"
signal save_written(kind: String, slot: String, ok: bool)

const META := "save_registry"
## how long IS_AUTO_SAVE_IN_PROGRESS stays true after DO_AUTO_SAVE (INFERRED: the game shows its saving spinner for
## about this long; the flow does not step its strands meanwhile)
const AUTO_SAVE_MS := 1500

var host: Node
## base global index -> {"size": int, "leaves": {index: slots}, "names": {index: "path.name"}}
var blocks := {}
var fade_in_after_load := true
## a save's "globals" (SaveGame format) to put back at STOP_SAVE_DATA; restored blocks are listed in `restored`
var pending := {}
## the boot is a load (SaveGame.begin_load): natives_save's GET_SAVE_HOUSE_DETAILS_AFTER_SUCCESSFUL_LOAD
var booted_from_save := false
## the loaded player's place (GTA coordinates) and heading (degrees), as the save kept them
var load_pos := Vector3.ZERO
var load_heading := 0.0
var restored := PackedInt64Array()
var restored_slots := 0
## autosaves the scripts asked for (DO_AUTO_SAVE), and the frame time (ms) the current one ends
var auto_saves := 0
var _auto_until := -1
## the save menu (SET_SAVE_MENU_ACTIVE): open while a slot is chosen and written; GET_STATUS_OF_MANUAL_SAVE
var menu_open := false
var menu_ignore_vehicle := false
var manual_saves := 0
## the writer: Callable(kind: "auto" | "manual", slot: String) -> bool (SaveGame.attach sets it)
var writer := Callable()
## SET_MISSION_FLAG: a mission is running ("If true, the player can't save the game"): the pause menu refuses Load Game
## and New Game then (StorySession.on_mission)
var mission_flag := false
var mission_thread := -1   # the thread that set it (-1 unknown)

## On a mission: the flag is set and the script that set it still runs.
func on_mission() -> bool:
	if not mission_flag:
		return false
	if mission_thread >= 0 and host != null and host.vm != null and host.vm.has_method("is_alive") \
			and not bool(host.vm.is_alive(mission_thread)):
		mission_flag = false
		mission_thread = -1
	return mission_flag
## the frame time (ms) the saving indicator (SavingHud) goes off: an autosave's AUTO_SAVE_MS, a manual save's too
var _indicator_until := -1

var _open := -1  # base of the block being registered
var _path: PackedStringArray = []

static func attach(h: Node) -> SaveRegistry:
	if h.has_meta(META):
		return h.get_meta(META)
	var r := SaveRegistry.new()
	r.host = h
	h.set_meta(META, r)
	return r

static func of(h: Node) -> SaveRegistry:
	return h.get_meta(META) if h != null and h.has_meta(META) else null

## Global slot index of a script pointer, -1 when it does not point into the globals.
static func global_index(ptr: int) -> int:
	if (ptr >> YscVm.SHIFT) != YscVm.GLOBALS:
		return -1
	return (ptr & 0xFFFFFFFF) >> 3

# -- registration ---------------------------------------------------------------------------------------------------

func start_data(ptr: int, size: int, _p2: bool) -> void:
	var g := global_index(ptr)
	if g < 0:
		push_warning("[save] START_SAVE_DATA outside the globals (0x%X)" % ptr)
		return
	_open = g
	_path = []
	var b: Dictionary = blocks.get_or_add(g, {"size": 0, "leaves": {}, "names": {}})
	b["size"] = maxi(int(b["size"]), size)

func push(_ptr: int, _size: int, name: String) -> void:
	_path.push_back(name)

func pop() -> void:
	if not _path.is_empty():
		_path.remove_at(_path.size() - 1)

func leaf(ptr: int, slots: int, _kind: String, name: String) -> void:
	var g := global_index(ptr)
	if _open < 0 or g < 0:
		return
	var b: Dictionary = blocks[_open]
	b["leaves"][g] = slots
	if b["names"].size() < 200000:
		b["names"][g] = ".".join(_path + PackedStringArray([name]))

func stop_data(v, t) -> void:
	if _open < 0:
		return
	var base := _open
	_open = -1
	_path = []
	if not pending.is_empty():
		_restore_block(v, t, base)

## Sorted [start, count] runs of every registered slot of a block.
func runs(base: int) -> Array:
	var b: Dictionary = blocks.get(base, {})
	var idx: Array = b.get("leaves", {}).keys()
	idx.sort()
	var out: Array = []
	for i in idx:
		var n: int = b["leaves"][i]
		if not out.is_empty() and int(out[-1][0]) + int(out[-1][1]) >= i:
			var last: Array = out[-1]
			last[1] = maxi(int(last[1]), i + n - int(last[0]))
		else:
			out.append([i, n])
	return out

func registered_slots() -> int:
	var n := 0
	for base in blocks:
		for r in runs(base):
			n += int(r[1])
	return n

func _restore_block(v, t, base: int) -> void:
	var saved: Dictionary = pending.get(str(base), {})
	if saved.is_empty():
		return
	var values: PackedInt64Array = saved.get("values", PackedInt64Array())
	var sruns: Array = saved.get("runs", [])
	# the slots registered now (only those are put back)
	var now := {}
	for r in runs(base):
		for k in int(r[1]):
			now[int(r[0]) + k] = true
	var at := 0
	var n := 0
	for r in sruns:
		var start := int(r[0])
		for k in int(r[1]):
			if at >= values.size():
				break
			if now.has(start + k):
				v.store_ptr(t, (YscVm.GLOBALS << YscVm.SHIFT) | ((start + k) * 8), values[at])
				n += 1
			at += 1
	restored.append(base)
	restored_slots += n
	print("[save] restored %d saved slots of block g%d (%d registered now)" % [n, base, now.size()])

# -- saving ---------------------------------------------------------------------------------------------------------

func do_auto_save() -> void:
	auto_saves += 1
	var now := _time_ms()
	_auto_until = now + AUTO_SAVE_MS
	_indicator_until = _auto_until
	var ok := writer.is_valid() and bool(writer.call("auto", "autosave"))
	print("[save] DO_AUTO_SAVE #%d at frame %d: %s" % [auto_saves, host.vm.frame if host != null and host.vm != null else -1,
		"written" if ok else "not written"])
	auto_save_requested.emit()
	save_written.emit("auto", "autosave", ok)

## The saving indicator is up (SavingHud): while an autosave is in progress and for as long after a manual save.
func indicator_on() -> bool:
	return _indicator_until >= 0 and _time_ms() < _indicator_until

func auto_save_in_progress() -> bool:
	return _auto_until >= 0 and _time_ms() < _auto_until

func open_save_menu(ignore_vehicle: bool) -> void:
	menu_open = true
	menu_ignore_vehicle = ignore_vehicle
	print("[save] SET_SAVE_MENU_ACTIVE(%s)" % str(ignore_vehicle))
	if save_menu_requested.get_connections().is_empty():
		# no save menu UI in this run (headless, or not built yet): cancelled, so savegame_bed carries on
		push_warning("[save] no save menu to show: the save is cancelled")
		menu_open = false
		return
	save_menu_requested.emit(ignore_vehicle)

## The save menu's result: the slot chosen ("" = cancelled); writes it and closes the menu.
func finish_save_menu(slot: String) -> bool:
	var ok := false
	if slot != "" and writer.is_valid():
		_indicator_until = _time_ms() + AUTO_SAVE_MS
		ok = bool(writer.call("manual", slot))
		if ok:
			manual_saves += 1
		save_written.emit("manual", slot, ok)
	print("[save] save menu closed: %s" % ("slot " + slot + (" written" if ok else " not written") if slot != "" else "cancelled"))
	menu_open = false
	return ok

## GET_STATUS_OF_MANUAL_SAVE: 1 while the save menu is up (savegame_bed waits while it is 1), else 0. INFERRED values:
## the bed only tests for 1.
func manual_save_status() -> int:
	return 1 if menu_open else 0

func _time_ms() -> int:
	return int(host.vm.time_ms) if host != null and host.vm != null else Time.get_ticks_msec()
