extends Node
## Free roam's odd jobs (money round 2, 10-27): the state a save has once the story and the strangers missions have
## unlocked hunting, the taxi jobs, the street races, trafficking, towing and the bail bonds, as FreeRoamShops /
## FreeRoamUnlocks do for the shops and the random events. Free roam is a new game with the flow refused, so neither
## the flow's strand commands nor the strangers missions' passes (the randomchar library: each pass queues its
## entry's code_controller code, f_22, and starts its script, f_16) ever run there. This node writes what the game's
## own code writes for each unlock and nothing else (never a mission's completion, never a property's ownership),
## once main's new-game init has run; in story mode it does nothing. See FORMATS "Money round 2, 10-27".
##
## **Lead / user decision** (as the shops'): which odd jobs free roam has is one constant, FREE_ROAM_ODD_JOBS.

const SAVE := 114963                               ## g114963: the save block
const BITSET := SAVE + 9094 + 99 + 219 + 1         ## g114963.f_9094.f_99.f_219[0]: code_controller 0x341FE's bitsets
const RACES := SAVE + 24988 + 1                    ## g114963.f_24988.f_1: the street races unlocked (bits 0-4)
const PROPERTY_SALE := SAVE + 24913 + 65           ## g114963.f_24913.f_65: the properties' sale flags (main)
const STATIC_BLIPS := 34195 + 1                    ## g34195[id] (23 slots each): blip_controller's static blips
const BLIP_SLOTS := 23
const BLIPS_CHANGED := 34192                       ## g34192 / g34193: blip_controller's "update" marks
const BLIPS_CHANGED_AGAIN := 34193
## g34194: standard_global_init sets it (0x20E) and only flow_controller's init clears it (0xA72CD, after copying the
## characters' save data); blip_controller waits on it (0xE7) before it shows any static blip. Free roam refuses
## flow_controller, so no static blip (the minigames, Cletus, the races, the properties for sale) ever showed: it is
## cleared here as that init clears it (nothing else of the init is written).
const BLIPS_WAIT := 34194

## job -> what unlocks it:
##   "sets":   [global, bit] set (and kept set);
##   "blips":  static blips made active as code_controller's 0x24458(id, TRUE, FALSE) does: g34195[id].f_11 bits 0,
##             3, 15 and the change bit 18, g34192 = 1 (g34193 = 1 when g34192 already was);
##   "start":  [script, stack] started as the flow (start_script commands) or a strangers pass (func 0x27B1B: stack
##             1424, controller_Races 128 and only when not running) start them, once, when not running.
const JOBS := {
	# Hunting (Trevor only: launcher_Hunting_Ambient 0x54D, the current character == 2): code_controller code 7
	# (func 0x50351), queued by Hunting2's pass (randomchar_controller's Hunting2 entry, f_22 = 7): bitset 0 bit 3,
	# the launcher's gate (0x2A5D: func 0x27DF(0, 3)), and static blip 69 (Cletus's trailer). Not written: code 7's
	# one-shot notices (Cletus's text, comms 0x39BA(12, 20), the help AM_H_HUNT and the blip's flash).
	"hunting": {"sets": [[BITSET + 0, 3]], "blips": [69], "start": []},
	# Taxi jobs: flow strand 1 command 154 (start_script controller_taxi, 1424), after armenian1. Taking a taxi as
	# its driver offers the jobs (TC_HOWTOSTART; the horn, INPUT_VEH_HORN, asks dispatch: Taxi_Procedural and the
	# named fares).
	"taxi": {"sets": [], "blips": [], "start": [["controller_taxi", 1424]]},
	# Street races: flow strand 19 command 1170 (start_script controller_Races, 128) after franklin1, and Hao1's
	# pass (its entry's f_16 = controller_Races, f_22 = code 13). Code 13 (func 0x501CF): bitset 0 bit 8 (the race
	# launcher's gate for street races, launcher_Racing 0xD7: func 0xC026(0, 8)) and races 0 and 1 unlocked
	# (g114963.f_24988.f_1 bits 0, 1; launcher_Racing 0xBFA2). Its f_24988.f_3 bits (set only while the player is
	# within 209 m of blips 86 / 87) are not written. The races run at night (20:00-05:00, launcher 0x9B5D).
	"races": {"sets": [[BITSET + 0, 8], [RACES, 0], [RACES, 1]], "blips": [], "start": [["controller_Races", 128]]},
	# Trafficking (Trevor, McKenzie Field): flow strand 31 command 1792 (start_script controller_Trafficking, 1424)
	# after trevor1's chain, and code 19 (func 0x503CE: bitset 0 bits 15 and 16; controller_Trafficking's gate 0xD30E:
	# bit 15), which main queues at the end of the McKenzie Field hangar's purchase scene (0xAB7D0 -> 0xACC62, property
	# 2). The hangar itself is not given (its sale needs mission 63 passed: main 0xB9EB0). Not written: code 19's
	# blip flashes (105, 106).
	"trafficking": {"sets": [[BITSET + 0, 15], [BITSET + 0, 16]], "blips": [], "start": [["controller_Trafficking", 1424]]},
	# Towing (Franklin): the jobs need the Towing Impound owned (controller_towing 0xA8E7: property 0's owner == 1,
	# bitset 0 bit 14). Main's purchase (at the impound's sign, 408.3, -1623.8: PROPR_PUR_TOWI, $150,000 from the
	# character's cash) writes the owner, queues code 18 (bit 14) and starts controller_Towing (0xACCAC(0)). What the
	# story unlocks is the sale: main 0xB9829 sets g114963.f_24913.f_65 bit 3 after Tonya's call (trevor3 and a Tonya
	# mission passed). Free roam gets that sale flag only; buying it is the player's.
	"towing": {"sets": [[PROPERTY_SALE, 3]], "blips": [], "start": []},
	# Bail bonds (Trevor): Maude1's pass starts BailBond_Launcher (its entry's f_16; f_22 = 0, no code). The
	# launcher sends Maude's emails itself (state g114963.f_24995.f_2: 4 waits for its date, 0 mails once the
	# player is 50 m from Maude's, 1 a target is active).
	"bailbonds": {"sets": [], "blips": [], "start": [["BailBond_Launcher", 1424]]},
}
const FREE_ROAM_ODD_JOBS := ["hunting", "taxi", "races", "trafficking", "towing", "bailbonds"]
const SHOP_SAVE := SAVE + 668 + 1                  ## main's new-game init marks shop 0 (FreeRoamShops.SAVE_BASE)
const NEW_GAME_MARK := 1 << 10
const CHECK_EVERY := 30

var host
var applied := 0
var started: Array = []  ## scripts this node started
var _frame := 0

static func attach(h) -> Node:
	var s: Node = (load("res://scripts/money/free_roam_odd_jobs.gd") as GDScript).new()
	s.name = "FreeRoamOddJobs"
	s.set("host", h)
	h.add_child.call_deferred(s)
	return s

## {global: set mask} for the jobs' flag writes (blips not included).
static func writes(jobs: Array = FREE_ROAM_ODD_JOBS) -> Dictionary:
	var out := {}
	for j in jobs:
		for b in (JOBS[j] as Dictionary).get("sets", []):
			out[int(b[0])] = int(out.get(int(b[0]), 0)) | (1 << int(b[1]))
	return out

static func blips(jobs: Array = FREE_ROAM_ODD_JOBS) -> Array:
	var out: Array = []
	for j in jobs:
		for id in (JOBS[j] as Dictionary).get("blips", []):
			if not out.has(int(id)):
				out.append(int(id))
	return out

static func scripts(jobs: Array = FREE_ROAM_ODD_JOBS) -> Array:
	var out: Array = []
	for j in jobs:
		for s in (JOBS[j] as Dictionary).get("start", []):
			out.append(s)
	return out

## The static blip's flags slot (g34195[id].f_11).
static func blip_flags(id: int) -> int:
	return STATIC_BLIPS + id * BLIP_SLOTS + 11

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
	if _gread(BLIPS_WAIT) != 0:
		_gwrite(BLIPS_WAIT, 0)
		wrote = true
	var w := writes()
	for g in w:
		var v := _gread(int(g))
		if v | int(w[g]) != v:
			_gwrite(int(g), v | int(w[g]))
			wrote = true
	for id in blips():
		var fg := blip_flags(int(id))
		var v := _gread(fg)
		if v & (1 << 15) != 0:
			continue   # 0x24458: already in the asked state
		var nv := v | 1 | (1 << 3) | (1 << 15)
		if v & 1 == 0:
			nv |= 1 << 18
			if _gread(BLIPS_CHANGED) == 1:
				_gwrite(BLIPS_CHANGED_AGAIN, 1)
			_gwrite(BLIPS_CHANGED, 1)
		_gwrite(fg, nv)
		wrote = true
	for s in scripts():
		var nm := str(s[0])
		if started.has(nm):
			continue
		started.append(nm)
		if not _running(nm):
			host.vm.start_thread(nm, [])
			wrote = true
	if wrote:
		applied += 1
		ScriptHost.slog("[free_roam] odd jobs as after their unlocks (%s)" % ", ".join(FREE_ROAM_ODD_JOBS))

func _running(nm: String) -> bool:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == nm.to_lower() and int(r[2]) != 3:
			return true
	return false

func _gread(i: int) -> int:
	return int(host.vm.as_int(host.vm.global_raw(i)))

func _gwrite(i: int, v: int) -> void:
	for r in host.thread_rows():
		host.vm.store_ptr(r[0], (YscVm.GLOBALS << YscVm.SHIFT) | (i * 8), v)
		return
