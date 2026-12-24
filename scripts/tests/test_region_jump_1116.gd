extends SceneTree
## Headless checks of the world's region guard (11-16; converter/FORMATS.md "Region jumps by any mover"). Synthetic, no
## game files: a stand-in streamer and rig, the guard of a QuestWorld whose fast travel and pack check are recorded.
##  * QuestWorld.region_jump: a jump (> REGION_JUMP_M) into the region the streamer does not hold, whose pack is
##    mounted, names that region; a short move, a jump inside the streamed region, a region with no pack: none.
##  * QuestWorld._region_guard over frames, as prologue1 on the headset: the rig at Legion Square while the world still
##    loads, then stood in the North Yankton bank in one frame by something other than the world (VrBody placing the
##    view at PRO_IG_1's ped): one fast travel to that very spot, the region switched; later frames there, a recovery
##    inside the region, a fly past the island's edge in small steps: none; the flow's jump back to the island: one.
##    Flying (the debug fly) and QC_OLD_REGION_GUARD=1: none.
## Run: Godot --headless --path . --script res://scripts/tests/test_region_jump_1116.gd

## (loaded at run time: quest_world.gd needs the Game autoload to compile)
var QuestWorldScript: GDScript
var FakeWorld: GDScript

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

class FakeStreamer extends Node3D:
	var region := "island"

# Godot coordinates (x, z up, -y): Legion Square and the prologue's bank (the headset log's rig positions)
const LEGION := Vector3(195.0, 29.69, 934.0)
const BANK := Vector3(5306.19, 82.48, 5208.52)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	QuestWorldScript = load("res://scripts/world/quest_world.gd")
	FakeWorld = load("res://scripts/tests/region_jump_fake_world.gd")
	_decisions()
	_frames()
	print("region jump tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)

func _decisions() -> void:
	var both := func(_r: String) -> bool: return true
	var island_only := func(r: String) -> bool: return r == "island"
	check(QuestWorldScript.region_for(BANK) == "yankton" and QuestWorldScript.region_for(LEGION) == "island",
		"region_for: the bank is North Yankton, Legion Square the island")
	check(QuestWorldScript.region_jump(LEGION, BANK, "island", both) == "yankton", "a jump from Legion into the bank: yankton")
	check(QuestWorldScript.region_jump(BANK, LEGION, "yankton", both) == "island", "the jump back: island")
	check(QuestWorldScript.region_jump(Vector3.INF, BANK, "island", both) == "", "no previous position: no jump")
	check(QuestWorldScript.region_jump(BANK, BANK + Vector3(3, 0, 2), "island", both) == "",
		"a short move inside the other region: no jump (the guard acts on the jump only)")
	check(QuestWorldScript.region_jump(LEGION, LEGION + Vector3(400, 0, 0), "island", both) == "",
		"a jump inside the streamed region: none")
	check(QuestWorldScript.region_jump(LEGION, BANK, "yankton", both) == "", "a jump into the streamed region: none")
	check(QuestWorldScript.region_jump(LEGION, BANK, "island", island_only) == "", "no North Yankton pack mounted: none")
	# the box's corner: just inside / outside it (GTA x > 2500, y < -4300)
	check(QuestWorldScript.region_jump(LEGION, Vector3(2501, 50, 4301), "island", both) == "yankton", "just inside the box")
	check(QuestWorldScript.region_jump(LEGION, Vector3(2499, 50, 4301), "island", both) == "", "just outside it (x)")

func _frames() -> void:
	var w = FakeWorld.new()   # (untyped: the fake's own members)
	var st := FakeStreamer.new()
	var rig := Node3D.new()
	root.add_child(rig)
	root.add_child(st)
	w.streamer = st
	w.player = rig
	rig.global_position = LEGION
	rig.rotation.y = deg_to_rad(30.0)
	w.loaded = false   # the headset's first load was still running
	for i in 60:
		w._region_guard()
	check(w.travels.is_empty(), "standing at Legion while the world loads: no fast travel")
	# VrBody stands the view at PRO_IG_1's ped in the bank: one frame, 6.6 km
	rig.global_position = BANK
	w._region_guard()
	check(w.travels.size() == 1 and (w.travels[0][0] as Vector3).is_equal_approx(BANK),
		"the jump into the bank: one fast travel to that spot (%s)" % str(w.travels))
	check(w.travels.size() == 1 and absf(float(w.travels[0][1]) - 30.0) < 0.01, "the rig's heading kept")
	check(st.region == "yankton", "the streamer holds North Yankton")
	check(w.region_jumps == 1, "counted once")
	for i in 120:
		rig.global_position = BANK + Vector3(0.01 * i, 0, 0)   # the scene's drift re-placements
		w._region_guard()
	check(w.travels.size() == 1, "frames in the bank afterwards: no more fast travels")
	rig.global_position = BANK + Vector3(0, 0, 200)   # a recovery / respawn inside the region
	w._region_guard()
	check(w.travels.size() == 1, "a jump inside North Yankton: none")
	rig.global_position = LEGION   # the flow takes him back to the island
	w._region_guard()
	check(w.travels.size() == 2 and st.region == "island", "the jump back to the island: a fast travel, the island streamed")
	# flying (or a plane) past the island's edge into the box in small steps: the game streams no North Yankton there
	var p := Vector3(2400.0, 300.0, 4200.0)
	rig.global_position = p
	w._region_guard()
	w.travels.clear()
	for i in 400:
		p += Vector3(2.0, 0.0, 2.0)
		rig.global_position = p
		w._region_guard()
	check(w.travels.is_empty() and st.region == "island", "flying into the box in 2.8 m steps: no fast travel")
	# the debug fly: no guard
	rig.global_position = LEGION
	w._region_guard()
	w.flying = true
	rig.global_position = BANK
	w._region_guard()
	check(w.travels.is_empty(), "flying: no fast travel")
	w.flying = false
	# QC_OLD_REGION_GUARD=1 (the guard reads it once: set as it would have been read)
	rig.global_position = LEGION
	w._region_guard()
	w._region_guard_on = 0
	rig.global_position = BANK
	w._region_guard()
	check(w.travels.is_empty(), "QC_OLD_REGION_GUARD=1: no fast travel (as before)")
	w._region_guard_on = 1
	# no North Yankton pack mounted: nothing the world could stream, the jump stays as it was
	w.packs.erase("yankton")
	rig.global_position = LEGION
	w._region_guard()
	rig.global_position = BANK
	w._region_guard()
	check(w.travels.is_empty(), "no North Yankton pack: no fast travel")
	w.free()
	rig.queue_free()
	st.queue_free()
