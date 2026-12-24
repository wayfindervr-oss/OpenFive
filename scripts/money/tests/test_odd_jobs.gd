extends SceneTree
## Money round 2 (10-27), headless and synthetic: FreeRoamOddJobs' writes (the bitset bits, the street races' bits,
## the impound's sale flag, static blip 69 as code_controller's 0x24458 marks it, blip_controller's wait cleared),
## the scripts it starts once, nothing before main's new-game init or in story mode; natives_odd_jobs'
## IS_ENTITY_IN_AREA (corners in either order, heights only with p8) and IS_PLAYER_SCRIPT_CONTROL_ON; the world
## brains' REACTIVATE_NAMED_WORLD_BRAINS_WAITING_TILL_OUT_OF_RANGE; Wallet keeping the game's cash cache g62237.
## Run: Godot --headless --path . --script res://scripts/money/tests/test_odd_jobs.gd

## loaded at run time (the scripts that name ScriptHost compile after the `Game` cascade of a --script run)
var OddJobs: GDScript
var OddNatives: GDScript
var Wallet: GDScript
var ScriptBrains: GDScript
var NativesWorld: GDScript

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		fails += 1

## A VM stand-in: globals in a dictionary, natives registered by name, raw slots as plain values.
class FakeVm:
	var globals := {}
	var natives := {}
	var threads: Array = []
	var frame := 0
	func global_raw(i: int) -> int:
		return int(globals.get(i, 0))
	func as_int(v) -> int:
		return int(v)
	func as_float(v) -> float:
		return float(v)
	func store_ptr(_tid, ptr: int, v: Variant) -> void:
		globals[(ptr & ((1 << YscVm.SHIFT) - 1)) / 8] = v
	func f32(x: float) -> float:
		return x
	func start_thread(nm: String, _args: Array) -> int:
		threads.append(nm)
		return threads.size()
	func register(nm: String, f: Callable) -> void:
		natives[nm] = f
	func read_string(_t, s) -> String:
		return str(s)

class FakeHost:
	extends Node
	var vm := FakeVm.new()
	var free_roam := true
	var player_control := true
	var stats := {}
	var player_model := "player_one"
	var ents := {}
	func thread_rows() -> Array:
		var rows: Array = [[1, "main", 0]]
		for i in vm.threads.size():
			rows.append([i + 2, vm.threads[i], 0])
		return rows
	func entity(h: int) -> Node3D:
		return ents.get(h)

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	OddJobs = load("res://scripts/money/free_roam_odd_jobs.gd")
	OddNatives = load("res://scripts/money/natives_odd_jobs.gd")
	Wallet = load("res://scripts/money/wallet.gd")
	ScriptBrains = load("res://scripts/script_vm/script_brains.gd")
	NativesWorld = load("res://scripts/script_vm/natives/natives_world.gd")
	_writes()
	_tick()
	_natives()
	_brains()
	_wallet()
	_round1()
	print("[test_odd_jobs] %s (%d failures)" % ["OK" if fails == 0 else "FAILED", fails])
	quit(1 if fails > 0 else 0)

func _writes() -> void:
	check(OddJobs.BITSET == 124376, "the bitset g114963.f_9094.f_99.f_219[0] at global 124376")
	var w: Dictionary = OddJobs.writes()
	check(int(w.get(OddJobs.BITSET, 0)) == (1 << 3) | (1 << 8) | (1 << 15) | (1 << 16), "bitset 0: bits 3 (hunting), 8 (street races), 15 and 16 (trafficking)")
	check(int(w.get(OddJobs.RACES, 0)) == 3, "street races 0 and 1 unlocked (g114963.f_24988.f_1, code 13)")
	check(int(w.get(OddJobs.PROPERTY_SALE, 0)) == 8, "the Towing Impound for sale (g114963.f_24913.f_65 bit 3), not owned")
	check(not w.has(OddJobs.BITSET + 0) or int(w[OddJobs.BITSET]) & (1 << 14) == 0, "towing's bit 14 (code 18) left to the purchase")
	check(OddJobs.blips() == [69], "hunting's static blip 69")
	check(OddJobs.blip_flags(69) == 34196 + 69 * 23 + 11, "blip 69's flags at g34195[69].f_11")
	var names: Array = OddJobs.scripts().map(func(s): return s[0])
	check(names == ["controller_taxi", "controller_Races", "controller_Trafficking", "BailBond_Launcher"], "the scripts the flow / the strangers passes start: %s" % str(names))
	check(OddJobs.scripts(["races"])[0][1] == 128, "controller_Races on the flow's stack 128")
	check(OddJobs.writes([]).is_empty() and OddJobs.scripts([]).is_empty(), "an empty list writes nothing (a new game's state)")

func _tick() -> void:
	var h := FakeHost.new()
	var foj: Node = OddJobs.new()
	foj.set("host", h)
	h.vm.globals[OddJobs.BLIPS_WAIT] = 1
	foj.tick()
	check(h.vm.globals.get(OddJobs.BITSET, 0) == 0 and h.vm.threads.is_empty(), "nothing before main's new-game init (shop 0's mark)")
	h.vm.globals[OddJobs.SHOP_SAVE] = OddJobs.NEW_GAME_MARK
	h.vm.globals[OddJobs.BITSET] = 1 << 12   # code 17's bit (FreeRoamUnlocks) kept
	h.vm.globals[OddJobs.BLIPS_CHANGED] = 1
	for i in OddJobs.CHECK_EVERY:
		foj.tick()
	check(int(h.vm.globals[OddJobs.BITSET]) == (1 << 12) | (1 << 3) | (1 << 8) | (1 << 15) | (1 << 16), "the bits set, the others kept")
	var bf := int(h.vm.globals.get(OddJobs.blip_flags(69), 0))
	check(bf == 1 | (1 << 3) | (1 << 15) | (1 << 18), "blip 69: on (bits 0, 3, 15) and changed (18): %d" % bf)
	check(int(h.vm.globals.get(OddJobs.BLIPS_CHANGED_AGAIN, 0)) == 1, "g34193 marked when g34192 already was (0x24458)")
	check(int(h.vm.globals.get(OddJobs.BLIPS_WAIT, 1)) == 0, "blip_controller's wait (g34194) cleared as flow_controller's init clears it")
	check(h.vm.threads.size() == 4, "four scripts started: %s" % str(h.vm.threads))
	h.vm.globals[OddJobs.BITSET] = 0
	for i in OddJobs.CHECK_EVERY:
		foj.tick()
	check(int(h.vm.globals[OddJobs.BITSET]) & (1 << 3) != 0, "written again when a script clears them")
	check(h.vm.threads.size() == 4, "the scripts are started once")
	var story := FakeHost.new()
	story.free_roam = false
	story.vm.globals[OddJobs.SHOP_SAVE] = OddJobs.NEW_GAME_MARK
	var s2: Node = OddJobs.new()
	s2.set("host", story)
	for i in OddJobs.CHECK_EVERY:
		s2.tick()
	check(story.vm.globals.get(OddJobs.BITSET, 0) == 0 and story.vm.threads.is_empty(), "story mode: nothing")
	foj.free()
	s2.free()
	h.free()
	story.free()

func _natives() -> void:
	var h := FakeHost.new()
	var vm := h.vm
	OddNatives.install(vm, h)
	var ped := Node3D.new()
	h.ents[300] = ped
	NativesWorld.set_gpos(ped, NativesWorld.to_godot(894.0, -178.7, 74.5))
	var area: Callable = vm.natives["IS_ENTITY_IN_AREA"]
	# taxi_procedural's fare box 7: x 500..1550 (corners swapped), y -1280..227, z 25..-20, p8 FALSE
	check(area.call(vm, null, [300, 500.0, 227.0, 25.0, 1550.0, -1280.0, -20.0, 0, 0, 0]) == 1, "IS_ENTITY_IN_AREA: corners in either order, height ignored without p8")
	check(area.call(vm, null, [300, 500.0, 227.0, 25.0, 1550.0, -1280.0, -20.0, 0, 1, 0]) == 0, "IS_ENTITY_IN_AREA: with p8 the height counts (74.5 above 25)")
	check(area.call(vm, null, [300, -1902.0, -1280.0, 20.0, -373.0, -3533.0, -20.0, 0, 0, 0]) == 0, "IS_ENTITY_IN_AREA: outside box 1")
	check(area.call(vm, null, [999, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0, 0, 0, 0]) == 0, "IS_ENTITY_IN_AREA: no entity")
	var sc: Callable = vm.natives["IS_PLAYER_SCRIPT_CONTROL_ON"]
	check(sc.call(vm, null, [0]) == 1, "IS_PLAYER_SCRIPT_CONTROL_ON follows the player control (on)")
	h.player_control = false
	check(sc.call(vm, null, [0]) == 0, "IS_PLAYER_SCRIPT_CONTROL_ON (off)")
	ped.free()
	h.free()

func _brains() -> void:
	var b = ScriptBrains.new(null)
	b._points_loaded = true
	b._points = [{"script": "launcher_hunting_ambient", "pos": Vector3(-1703.17, 4664.09, 22.31), "flags": 0},
		{"script": "launcher_golf", "pos": Vector3(-1370.6, 56.1, 52.7), "flags": 0}]
	b._point_armed = {0: false, 1: false}
	b.reactivate("launcher_Hunting_Ambient")
	check(b._point_armed[0] == true and b._point_armed[1] == false, "REACTIVATE_NAMED_WORLD_BRAINS_WAITING_TILL_OUT_OF_RANGE re-arms that script's points only")
	b._point_threads[0] = 7
	b._point_armed[0] = false
	b.reactivate("launcher_hunting_ambient")
	check(b._point_armed[0] == false, "a point whose thread runs stays as it is")

func _wallet() -> void:
	var h := FakeHost.new()
	h.name = "ScriptHost"
	root.add_child(h)
	Wallet.set_host(h)
	Wallet.add(self, 538)
	check(Wallet.cash(self) == 538, "Wallet: the stat SP1_TOTAL_CASH")
	check(int(h.vm.globals.get(Wallet.CASH_CACHE + 1, 0)) == 538, "Wallet: the game's cash cache g62237[1] holds the same total (main 0xAB8BE debits it)")
	Wallet.add(self, -38)
	check(int(h.vm.globals.get(Wallet.CASH_CACHE + 1, 0)) == 500 and int(h.vm.globals.get(Wallet.CASH_CACHE, 0)) == 0, "Wallet: a spend too; Michael's slot untouched")
	Wallet.set_host(null)
	h.queue_free()

## Odd jobs round 1 (11-09): a host as DrivingStats reads it (the player, his vehicle and seat, the model's type).
class DriveHost:
	extends Node
	var player: Node3D = Node3D.new()
	var player_model := "player_two"
	var stats := {}
	var veh := 0
	var seat := -1
	var car := Node3D.new()
	var vtype := "CAR"
	func player_handle() -> int:
		return 1
	func ped_vehicle(_h: int) -> int:
		return veh
	func entity_state(_h: int) -> Dictionary:
		return {"seat": seat} if seat != -1 else {}
	func entity(h: int) -> Node3D:
		return car if h == 7 else null
	func entity_model(_h: int) -> int:
		return 1
	func vehicle_type(_m: int) -> String:
		return vtype

func _round1() -> void:
	var DrivingStats: GDScript = load("res://scripts/money/driving_stats.gd")
	var h := DriveHost.new()
	var key: int = YscVm.wrap32(YscVm.joaat("SP2_DIST_DRIVING_CAR"))
	check(key == -2126549106, "SP2_DIST_DRIVING_CAR is the stat Taxi_Procedural reads (0x813F6F8E)")
	h.veh = 7
	NativesWorld.set_gpos(h.car, NativesWorld.to_godot(0.0, 0.0, 10.0))
	DrivingStats.tick(h)
	NativesWorld.set_gpos(h.car, NativesWorld.to_godot(3.0, 4.0, 10.0))
	DrivingStats.tick(h)
	check(absf(float(h.stats.get(key, 0.0)) - 5.0) < 0.01, "DrivingStats: 5 m driven onto SP2_DIST_DRIVING_CAR (%s)" % str(h.stats.get(key)))
	NativesWorld.set_gpos(h.car, NativesWorld.to_godot(3.0, 400.0, 10.0))
	DrivingStats.tick(h)
	check(absf(float(h.stats.get(key, 0.0)) - 5.0) < 0.01, "DrivingStats: a 396 m jump in one frame is not distance driven")
	h.seat = 0
	NativesWorld.set_gpos(h.car, NativesWorld.to_godot(3.0, 410.0, 10.0))
	DrivingStats.tick(h)
	h.seat = -1
	DrivingStats.tick(h)
	check(absf(float(h.stats.get(key, 0.0)) - 5.0) < 0.01, "DrivingStats: not as a passenger (the first frame back at the wheel only marks the start)")
	h.vtype = "BIKE"
	NativesWorld.set_gpos(h.car, NativesWorld.to_godot(3.0, 412.0, 10.0))
	DrivingStats.tick(h)
	check(absf(float(h.stats.get(YscVm.wrap32(YscVm.joaat("SP2_DIST_DRIVING_BIKE")), 0.0)) - 2.0) < 0.01, "DrivingStats: a bike's distance onto SP2_DIST_DRIVING_BIKE")
	h.vtype = "TRAILER"
	NativesWorld.set_gpos(h.car, NativesWorld.to_godot(3.0, 420.0, 10.0))
	DrivingStats.tick(h)
	check(h.stats.size() == 2, "DrivingStats: no stat for a type the game keeps none for")
	h.player.free()
	h.car.free()
	h.free()
	# the float stats and the stats-loaded gate
	var fh := FakeHost.new()
	var vm = fh.vm
	OddNatives.install(vm, fh)
	var gf: Callable = vm.natives["STAT_GET_FLOAT"]
	var sf: Callable = vm.natives["STAT_SET_FLOAT"]
	check(gf.call(vm, null, [key, 8 * 50, -1]) == 0 and float(vm.globals.get(50, -1.0)) == 0.0, "STAT_GET_FLOAT: a stat never written reads 0.0 (FALSE)")
	sf.call(vm, null, [key, 1234.5, 1])
	check(gf.call(vm, null, [key, 8 * 51, -1]) == 1 and absf(float(vm.globals.get(51, 0.0)) - 1234.5) < 0.01, "STAT_SET_FLOAT / STAT_GET_FLOAT round trip")
	var gate: Callable = vm.natives[OddNatives.STATS_LOADED]
	check(gate.call(vm, null, []) == 0, "the stats-loaded gate (main 0x71AD5) reads FALSE in free roam (its cash is its own)")
	fh.free_roam = false
	check(gate.call(vm, null, []) == 1, "... and TRUE in story mode: main's boot keeps a loaded save's cash")
	fh.free()
	# GET_POSITION_IN_RECORDING (Traffick_Ground's drop plane): metres along the recording at the playback's time
	var rec := FakeRecording.new()
	rec.rows = [[0.0, 0.0, 0.0, 0.0], [1.0, 30.0, 40.0, 0.0], [3.0, 30.0, 40.0, 100.0]]
	rec.times = PackedFloat32Array([0.0, 1.0, 3.0])
	rec.duration = 3.0
	check(absf(OddNatives.recording_distance(rec, 0.5) - 25.0) < 0.01, "recording distance: halfway along the first 50 m segment (25 m)")
	check(absf(OddNatives.recording_distance(rec, 2.0) - 100.0) < 0.01, "recording distance: 50 m + half of the 100 m climb (100 m)")
	check(absf(OddNatives.recording_distance(rec, 9.0) - 150.0) < 0.01, "recording distance: clamped at the end (150 m)")
	check(OddNatives.recording_distance(null, 1.0) == 0.0, "recording distance: no recording reads 0")

## A VehicleRecording stand-in (rows [t, px, py, pz], times, duration).
class FakeRecording:
	extends RefCounted
	var rows: Array = []
	var times := PackedFloat32Array()
	var duration := 0.0
