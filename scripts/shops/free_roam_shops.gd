class_name FreeRoamShops
extends Node
## The story's shops in free roam (shops round 2, 10-27).
##
## Whether a shop is open is the game's own story state. shop_controller (func 0xAE1B, every frame outside MP) opens
## shops by the missions the save has passed (g114963.f_9094.f_330[mission].f_0):
##   * armenian1 (mission 0, Franklin and Lamar) -> the barbers 0-6, Ammu-Nation 28-38, LS Customs 39-43;
##   * lester1 (44, Friend Request)               -> the clothes shops 7-20;
##   * trevor1 (62, Mr. Philips)                  -> the tattoo parlours 22-27;
##   * fbi4_prep4 (36) running or passed          -> shop 21.
## A shop it opens gets save-state bit 0 ("available", g114963.f_668[shop]; shop_controller logs "unavailable"
## without it), save bit 1 cleared, and its changed marks (g102538.f_217[shop], f_216) so the controller refreshes it
## (func 0x860C with its third argument 0, the way 0xAE1B calls it).
##
## Free roam runs as a new game with the flow refused (FreeRoamScripts), so no mission is ever passed there and
## main's new-game init (func 0x867D8) leaves every shop closed: that is a new game's state, also right after the
## prologue. This node gives free roam the shop state of a story save past those missions, and only that: it writes
## exactly what 0xAE1B would write for UNLOCKED_BY (the shops' save bits), never the missions' own completion flags
## (other scripts read those: triggers, phone contacts, random events). The story's own flow is untouched (in story
## mode this node does nothing; shop_controller opens the shops itself as the missions pass).

## shop_controller 0xAE1B: mission id (standard_global_init's table) -> the shops its pass opens
const UNLOCKED_BY := {
	0: [0, 1, 2, 3, 4, 5, 6, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43],   ## armenian1
	44: [7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20],                                ## lester1
	62: [22, 23, 24, 25, 26, 27],                                                             ## trevor1
}
## the story point free roam's shops follow (missions passed): every shop the story opens by a pass
const FREE_ROAM_PASSED := [0, 44, 62]
const SAVE_BASE := 114963 + 668 + 1        ## g114963.f_668[0] (global 115632): the shops' save state
const CHANGED_BASE := 102538 + 217 + 1     ## g102538.f_217[0]: the shop's state changed
const CHANGED_ANY := 102538 + 216          ## g102538.f_216: some shop changed
const NEW_GAME_MARK := 1 << 10             ## main 0x86933 marks shops 0, 14, 23, 28, 39 in its new-game init
const CHECK_EVERY := 30

var host   ## the ScriptHost (untyped: tests use a stand-in)
var applied := 0     ## times the state was written (tests)
var _frame := 0

static func attach(h: ScriptHost) -> FreeRoamShops:
	var s := FreeRoamShops.new()
	s.name = "FreeRoamShops"
	s.host = h
	h.add_child.call_deferred(s)
	return s

## the shops free roam opens (sorted)
static func shops() -> Array:
	var out := []
	for m in FREE_ROAM_PASSED:
		out.append_array(UNLOCKED_BY[m])
	out.sort()
	return out

func _process(_delta: float) -> void:
	tick()

## Writes the unlocked shops' save bits once main's new-game init has run (shop 0 carries its mark), and again if a
## script clears them (a new game started again); checked every CHECK_EVERY frames.
func tick() -> void:
	if host == null or not host.free_roam or host.vm == null:
		return
	_frame += 1
	if _frame % CHECK_EVERY != 1:
		return
	if _gread(SAVE_BASE) & NEW_GAME_MARK == 0:
		return   # main has not set up the shops yet (or this is not a new game's layout)
	var wrote := false
	for shop in shops():
		var v := _gread(SAVE_BASE + shop)
		if v & 1 == 0:
			_gwrite(SAVE_BASE + shop, (v | 1) & ~2)
			_gwrite(CHANGED_BASE + shop, 1)
			wrote = true
	if wrote:
		_gwrite(CHANGED_ANY, 1)
		applied += 1
		ScriptHost.slog("[free_roam] shops open as after armenian1, lester1 and trevor1 (%d shops)" % shops().size())

func _gread(i: int) -> int:
	return int(host.vm.as_int(host.vm.global_raw(i)))

func _gwrite(i: int, v: int) -> void:
	for r in host.thread_rows():   # any live thread's pointer space reaches the globals
		host.vm.store_ptr(r[0], (YscVm.GLOBALS << YscVm.SHIFT) | (i * 8), v)
		return
