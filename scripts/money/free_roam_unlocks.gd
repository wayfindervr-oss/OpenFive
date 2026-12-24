extends Node
## Free roam's shop robberies and random events (money round, 10-27), as FreeRoamShops does for the shops.
##
## In the story they unlock through code_controller's codes, which the flow queues as missions pass:
##   * code 17 (flow command 156, strand 1, right after armenian1): flow flag 56 and bitset 0 bit 12
##     (g114963.f_9094.f_99.f_58[56], .f_219[0]). shoprobberies' every-frame exit (func 0x11DE5) ends the script
##     while the save's flow is on (g114963.f_9094) and flag 56 is clear: no shop robbery before armenian1's pass;
##   * code 24 (func 0x4FF46): flow flag 74 and random events 0, 1, 2, 4, 5, 6, 8, 9, 10, 20, 25, 26, 31 (bits of
##     g114963.f_25004 / .f_1 for ids from 31, code_controller 0x4FE37). No producer of code 24 was found in the
##     scripts (missions rounds 12-13: the game expects it after family1, before franklin0 / family3);
##   * code 27 (flow command 1763, strand 31, after trevor1): random events 3, 7, 11, 12, 14-19, 21-24, 27-29 on,
##     30 off.
## Every random event script (re_atmrobbery, re_securityvan, re_shoprobbery, ...) asks the shared launch check
## (re_atmrobbery func 0xD0CB -> 0xE5A3) whether its id's bit is set, and ends itself otherwise.
##
## Free roam is a new game with the flow refused, so none of these codes ever runs there. This node gives free roam
## the state a save has past trevor1 (free roam's story point for the shops too, FreeRoamShops): it writes exactly
## what codes 17, 24 and 27 write, except flow flag 74 (a story strand's gate: franklin0 and family3 wait on it; the
## refused flow never reads it in free roam, and nothing found here needs it). Never a mission's completion. In
## story mode it does nothing. **Lead / user decision** (as the shops'): the codes are one constant (FREE_ROAM_CODES).

## code_controller: code -> [flow flags set, bitset (group, bit) set, random events on, random events off]
const CODES := {
	17: {"flags": [56], "bits": [[0, 12]], "re_on": [], "re_off": []},
	24: {"flags": [], "bits": [], "re_on": [0, 1, 26, 2, 4, 9, 5, 6, 10, 8, 20, 25, 31], "re_off": []},
	27: {"flags": [], "bits": [], "re_on": [23, 15, 29, 24, 17, 11, 16, 18, 12, 27, 19, 28, 22, 21, 14, 7, 3], "re_off": [30]},
}
const FREE_ROAM_CODES := [17, 24, 27]
const FLAG_BASE := 114963 + 9094 + 99 + 58 + 1     ## g114963.f_9094.f_99.f_58[0] (global 124215; flag 74 = 124289)
const BITSET_BASE := 114963 + 9094 + 99 + 219 + 1  ## g114963.f_9094.f_99.f_219[0]
const RE_BITS := 114963 + 25004                    ## g114963.f_25004 (ids 0-30), .f_1 (ids 31+)
const SHOP_SAVE := 114963 + 668 + 1                ## FreeRoamShops.SAVE_BASE: main's new-game init marks shop 0
const NEW_GAME_MARK := 1 << 10
const CHECK_EVERY := 30

var host
var applied := 0
var _frame := 0

static func attach(h) -> Node:
	var s: Node = (load("res://scripts/money/free_roam_unlocks.gd") as GDScript).new()
	s.name = "FreeRoamUnlocks"
	s.set("host", h)
	h.add_child.call_deferred(s)
	return s

## The writes the free-roam codes make: {global: [set mask, clear mask]} for bit fields, {global: 1} for flags.
static func writes() -> Dictionary:
	var out := {}
	for c in FREE_ROAM_CODES:
		var spec: Dictionary = CODES[c]
		for f in spec["flags"]:
			out[FLAG_BASE + int(f)] = [-1, 0]   # a flag: the whole slot = 1
		for b in spec["bits"]:
			var g := BITSET_BASE + int(b[0])
			var m: Array = out.get(g, [0, 0])
			out[g] = [int(m[0]) | (1 << int(b[1])), int(m[1])]
		for k in ["re_on", "re_off"]:
			for id in spec[k]:
				var g := RE_BITS + (0 if int(id) < 31 else 1)
				var bit := int(id) if int(id) < 31 else int(id) - 31
				var m: Array = out.get(g, [0, 0])
				if k == "re_on":
					m = [int(m[0]) | (1 << bit), int(m[1]) & ~(1 << bit)]
				else:
					m = [int(m[0]) & ~(1 << bit), int(m[1]) | (1 << bit)]
				out[g] = m
	return out

func _process(_delta: float) -> void:
	tick()

func tick() -> void:
	if host == null or not bool(host.get("free_roam")) or host.get("vm") == null:
		return
	_frame += 1
	if _frame % CHECK_EVERY != 1:
		return
	if _gread(SHOP_SAVE) & NEW_GAME_MARK == 0:
		return   # main's new-game init has not run yet
	var wrote := false
	var w := writes()
	for g in w:
		var m: Array = w[g]
		var v := _gread(int(g))
		var nv: int
		if int(m[0]) == -1:
			nv = 1
		else:
			nv = (v | int(m[0])) & ~int(m[1])
		if nv != v:
			_gwrite(int(g), nv)
			wrote = true
	if wrote:
		applied += 1
		ScriptHost.slog("[free_roam] shop robberies and random events as after armenian1 and trevor1 (codes %s)" % str(FREE_ROAM_CODES))

func _gread(i: int) -> int:
	return int(host.vm.as_int(host.vm.global_raw(i)))

func _gwrite(i: int, v: int) -> void:
	for r in host.thread_rows():
		host.vm.store_ptr(r[0], (YscVm.GLOBALS << YscVm.SHIFT) | (i * 8), v)
		return
