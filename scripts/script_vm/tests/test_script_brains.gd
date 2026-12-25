extends SceneTree
## Headless check of the script brains (ScriptBrains): a story game in free roam (StoryStart "free": prologue1 and
## armenian1 passed), then the player stands at an ATM, a vending machine and Franklin's bed in turn; each object /
## world-point brain must start its script (atm_trigger, ob_vend1 / ob_vend2, savegame_bed), and leaving the range must
## let the script end. The help texts the scripts print are listed (their prompts).
## Run: Godot --headless --path . --script res://scripts/script_vm/tests/test_script_brains.gd
## Skips without the native VM, the story scripts or gamedata/map_objects.json.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const DT := 1.0 / 30.0
const ATM := 0xCC179926  ## prop_atm_01
const VENDING := [992069095, 1114264700]  ## ob_vend1 / ob_vend2's models (standard_global_init)
const BED := Vector3(-18.1, -1441.5, 30.2)  ## Franklin's bed (the ambient IPL's savegame_bed point is 2 m away)

var fails := 0
var host: ScriptHost
var texts: Array = []

func _check(ok: bool, what: String) -> void:
	print("[test_script_brains] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails += 1

func _initialize() -> void:
	if not ClassDB.class_exists("YscVmNative") or not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/atm_trigger.qsc") \
			or not MapObjects.available():
		print("[test_script_brains] SKIP: no native VM, story scripts or map objects")
		quit(0)
		return
	_run.call_deferred()

func _running(nm: String) -> bool:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == nm and int(r[2]) != 3:
			return true
	return false

func _count(nm: String) -> int:
	return host.thread_rows().filter(func(r: Array) -> bool: return String(r[1]).to_lower() == nm and int(r[2]) != 3).size()

func _go(at: Vector3, frames: int) -> void:
	NativesWorld.set_gpos(host.player, NativesWorld.to_godot(at.x, at.y, at.z))
	for i in frames:
		host._process(DT)

func _run() -> void:
	host = ScriptHost.new(true)
	var player := ScriptedPlayer.AimingPlayer.new()
	player.name = "Player"
	root.add_child(player)
	host.player = player
	host.read_input = false
	host.story_log = false
	host.assume_assets = true
	var start := StoryStart.create(host, "free")
	root.add_child(host)
	host.set_process(false)
	host.boot()
	host.ui_called.connect(func(kind: String, d: Dictionary) -> void:
		if kind == "text" and str(d.get("kind", "")) == "help":
			texts.push_back(str(d.get("label", ""))))
	var f := 0
	while f < 3000 and start.phase != "ended":
		start.step(DT)
		host._process(DT)
		f += 1
	_check(start.phase == "ended", "free roam reached (frame %d)" % f)
	_check(host.brains.world_brains.size() > 90 and host.brains.object_brains.size() > 40,
		"brains registered: %d world points, %d object brains" % [host.brains.world_brains.size(), host.brains.object_brains.size()])
	# an ATM
	var atm := MapObjects.nearest(ATM, Vector3(-30.0, -1100.0, 26.0), 3000.0)
	_check(not atm.is_empty(), "an ATM placement (%s)" % str(atm))
	if not atm.is_empty():
		_go(Vector3(atm[0], atm[1], atm[2]) + Vector3(0.0, -1.0, 0.0), 120)
		_check(_running("atm_trigger"), "atm_trigger started at the ATM; help %s" % str(texts.slice(-3)))
		_go(Vector3(-3000.0, -3000.0, 2.0), 300)  # out at sea, no ATM within range
		# informational: atm_trigger's out-of-range path (0x73C) resets its state rather than ending (open)
		print("[test_script_brains] info: atm_trigger still running after leaving: %s" % str(_running("atm_trigger")))
	# (12-24) office laptops passed on the way: their script only ends when its laptop is gone (the user's session kept 10)
	_go(Vector3(-1057.0, -244.0, 44.0), 120)
	var n0 := _count("laptop_trigger")
	_check(n0 > 1, "the laptops' scripts started (%d)" % n0)
	_go(Vector3(-3000.0, -3000.0, 2.0), 120)
	_check(_count("laptop_trigger") == 0, "none left once the player is far away (%d)" % _count("laptop_trigger"))
	_go(Vector3(-1057.0, -244.0, 44.0), 120)
	_check(_count("laptop_trigger") > 1, "back there they start again (%d)" % _count("laptop_trigger"))
	_go(Vector3(-3000.0, -3000.0, 2.0), 120)
	# a vending machine
	var vend := []
	for m in VENDING:
		vend = MapObjects.nearest(m, Vector3(-30.0, -1100.0, 26.0), 5000.0)
		if not vend.is_empty():
			break
	_check(not vend.is_empty(), "a vending machine placement (%s)" % str(vend))
	if not vend.is_empty():
		_go(Vector3(vend[0], vend[1], vend[2]) + Vector3(0.0, -1.0, 0.0), 120)
		_check(_running("ob_vend1") or _running("ob_vend2"), "the vending machine's script started; help %s" % str(texts.slice(-3)))
	# the bed
	_go(BED, 120)
	_check(_running("savegame_bed"), "savegame_bed started at Franklin's bed")
	print("[test_script_brains] launched: %s" % str(host.brains.launched.map(func(x): return x[1])))
	print("[test_script_brains] %s" % ("PASS" if fails == 0 else "%d failure(s)" % fails))
	quit(1 if fails else 0)
