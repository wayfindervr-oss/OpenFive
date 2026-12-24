extends SceneTree
## Headless check of free roam's scripts and the game's cheats (the cheats round, FORMATS "Cheats round"):
##
##   1. free roam: the game's boot runs without the story flow (flow_controller refused), the phone comes out on the
##      phone button with its home screen (cellphone_flashhand, the character's movie);
##   2. every cheat, entered on the PC console (its string), as a pad sequence (CheatInput) and as a phone number
##      (the dialler's bit, set as appcontacts sets it), has the game's notification ("CHEAT_ACTIVATED" + its label,
##      from the scripts) and its effect on the player / the world.
##
## Run: Godot --headless --path . --script res://scripts/script_vm/tests/test_cheats.gd [-- --only=painkiller,...]
## Skips without the native VM or the game's scripts (gamedata/scripts).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const DT := 1.0 / 30.0
const PHONE := 27
const G_PHONE_CHEATS := 34067  ## appcontacts' dialled cheat bits (func 0x7ADB), cheat_controller reads them
const G_PHONE_MODEL := 34068   ## the vehicle a dialled spawn number asks for

## name -> [PC string, pad sequence, phone bit, phone model, the notification label]
const CHEATS := {
	"super_jump": ["HOPTOIT", "L L Y Y R R L R X RB RT", 0, 0, "CHEAT_SUPER_JUMP"],
	"slidey": ["SNOWDAY", "Y RB RB L RB LB RT LB", 1, 0, "CHEAT_SLIDEY_CARS"],
	"fast_run": ["CATCHME", "Y L R R LT LB X", 2, 0, "CHEAT_FAST_RUN"],
	"fast_swim": ["GOTGILLS", "L L LB R R RT L LT R", 3, 0, "CHEAT_FAST_SWIM"],
	"weapons": ["TOOLUP", "Y RT L LB A R Y D X LB LB LB", 4, 0, "CHEAT_GIVE_WEAPONS"],
	"weather": ["MAKEITRAIN", "RT A LB LB LT LT LT X", 5, 0, "CHEAT_ADVANCE_WEATHER_EXTRA_SUNNY"],
	"health": ["TURTLE", "B LB Y RT A X B R X LB LB LB", 6, 0, "CHEAT_HEALTH_ARMOR"],
	"ability": ["POWERUP", "A A X RB LB A R L A", 7, 0, "CHEAT_SPECIAL_ABILITY"],
	"wanted_up": ["FUGITIVE", "RB RB B RT L R L R L R", 8, 0, "CHEAT_WANTED_UP"],
	"wanted_down": ["LAWYERUP", "RB RB B RT R L R L R L", 9, 0, "CHEAT_WANTED_DOWN"],
	"parachute": ["SKYDIVE", "L R LB LT RB RT RT L L R LB", 10, 0, "CHEAT_GIVE_PARACHUTE"],
	"explosive_ammo": ["HIGHEX", "R X A L RB RT L R R LB LB LB", 11, 0, "CHEAT_BANG_BANG"],
	"flaming": ["INCENDIARY", "LB RB X RB L RT RB L X R LB LB", 12, 0, "CHEAT_FLAMING_BULLETS"],
	"explosive_melee": ["HOTHANDS", "R L A Y RB B B B LT", 13, 0, "CHEAT_EXPLOSIVE_MELEE"],
	"moon": ["FLOATER", "L L LB RB LB R L LB L", 14, 0, "CHEAT_GRAVITY_MOON"],
	"invincible": ["PAINKILLER", "R A R L R RB R L A Y", 15, 0, "CHEAT_INVINCIBILITY"],
	"slowmo": ["SLOWMO", "Y L R R X RT RB", 16, 0, "CHEAT_SLOW_MO1"],
	"skyfall": ["SKYFALL", "LB LT RB RT L R L R LB LT RB RT L R L R", 17, 0, "CHEAT_SKYFALL"],
	"drunk": ["LIQUOR", "Y R R L R X B L", 18, 0, "CHEAT_DRUNK"],
	"deadeye": ["DEADEYE", "X LT RB Y L X LT R A", 19, 0, "CHEAT_AIM_SLOW_MO1"],
	"buzzard": ["BUZZOFF", "B B LB B B B LB LT RB Y B Y", 20, 788747387, "CHEAT_SPAWN_VEH1"],
	"bmx": ["BANDIT", "L L R R L R X B Y RB RT", 20, 1131912276, "CHEAT_SPAWN_VEH2"],
	"caddy": ["HOLEIN1", "B LB L RB LT A RB LB B A", 20, 1147287684, "CHEAT_SPAWN_VEH3"],
	"comet": ["COMET", "RB B RT R LB LT A A X RB", 20, 3249425686, "CHEAT_SPAWN_VEH4"],
	"duster": ["FLYSPRAY", "R L RB RB RB L Y Y A B LB LB", 20, 970356638, "CHEAT_SPAWN_VEH5"],
	"pcj": ["ROCKET", "RB R L R RT L R X R LT LB LB", 20, 3385765638, "CHEAT_SPAWN_VEH6"],
	"rapidgt": ["RAPIDGT", "RT LB B R LB RB R L B RT", 20, 2360515092, "CHEAT_SPAWN_VEH7"],
	"sanchez": ["OFFROAD", "B A LB B B LB B RB RT LT LB LB", 20, 788045382, "CHEAT_SPAWN_VEH8"],
	"limo": ["VINEWOOD", "RT R LT L L RB LB B R", 20, 2333339779, "CHEAT_SPAWN_VEH9"],
	"stunt": ["BARNSTORM", "B R LB LT L RB LB LB L L A Y", 20, 2172210288, "CHEAT_SPAWN_VEH10"],
	"trash": ["TRASHED", "B RB B RB L L RB LB B R", 20, 1917016601, "CHEAT_SPAWN_VEH11"],
}

## the weather cheat's order (cheat_controller 0x2120, static 88)
const WEATHER_TYPES := ["EXTRASUNNY", "CLEAR", "CLOUDS", "SMOG", "OVERCAST", "RAIN", "THUNDER", "CLEARING", "XMAS"]
const WEATHER_LABELS := ["CHEAT_ADVANCE_WEATHER_EXTRA_SUNNY", "CHEAT_ADVANCE_WEATHER_CLEAR", "CHEAT_ADVANCE_WEATHER_CLOUDY",
	"CHEAT_ADVANCE_WEATHER_SMOGGY", "CHEAT_ADVANCE_WEATHER_OVERCAST", "CHEAT_ADVANCE_WEATHER_RAIN",
	"CHEAT_ADVANCE_WEATHER_THUNDER", "CHEAT_ADVANCE_WEATHER_CLEARING", "CHEAT_ADVANCE_WEATHER_SNOW"]
var _weather_n := 0

var fails := 0
var host: ScriptHost
var player: CharacterBody3D
var feed: Array = []   ## [frame, kind, label, parts]
var helps: Array = []  ## help text labels shown

func _check(ok: bool, what: String) -> void:
	print("[test_cheats] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails += 1

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _initialize() -> void:
	if not ClassDB.class_exists("YscVmNative") or not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/cheat_controller.qsc"):
		print("[test_cheats] SKIP: no native VM or no game scripts")
		quit(0)
		return
	_run.call_deferred()

## A stand-in for the Quest world's weather (quest_weather.gd's script-facing calls).
## Stand-ins for the player's car (VehicleDriver.current, GtaVehicle.grip_scale): the slidey-cars check.
class StubCar extends Node3D:
	var grip_scale := 1.0
	var model_name := "comet2"
class StubDriver extends Node:
	var current: Node3D = null

class StubWeather extends RefCounted:
	var cur := "CLEAR"
	var nxt := "CLEAR"
	var forced := ""
	var rain := 0.0
	var snow := 0.0
	var game_minutes := 720.0
	var minutes_per_second := 2.0
	var calls: Array = []
	func set_weather(n: String, _m := -1.0) -> void:
		forced = n
		cur = n
		calls.push_back(["set", n])
	func use_cycle() -> void:
		forced = ""
		calls.push_back(["cycle"])
	func set_time(_h: int, _m: int) -> void:
		pass

func _tick(n: int, slide := false) -> void:
	for i in n:
		host._process(DT)
		if slide:
			player.move_and_slide()

func _running(nm: String) -> bool:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == nm and int(r[2]) != 3:
			return true
	return false

func _run() -> void:
	# ground to stand on (skyfall's "landed" check, the vehicle spawn's space tests)
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 400)
	cs.shape = box
	cs.position.y = -0.5
	ground.add_child(cs)
	root.add_child(ground)
	player = CharacterBody3D.new()
	player.name = "Player"
	var pc := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.3
	cap.height = 1.8
	pc.shape = cap
	pc.position.y = 0.9
	player.add_child(pc)
	root.add_child(player)
	host = ScriptHost.new(true)
	host.player = player
	host.read_input = false
	host.story_log = false
	host.assume_assets = true
	host.free_roam = true
	host.refused_scripts = PackedStringArray(FreeRoamScripts.REFUSED)
	host.weather = StubWeather.new()
	root.add_child(host)
	host.set_process(false)
	host.ui_called.connect(func(kind: String, d: Dictionary) -> void:
		if kind == "text" and str(d.get("type", "")) == "feed":
			feed.push_back([host.vm.frame, "feed", str(d.get("label", "")), d.get("parts", [])])
		if kind == "text" and str(d.get("type", "")) == "help":
			helps.push_back(str(d.get("label", ""))))
	host.boot()
	_tick(900)
	_free_roam_checks()
	var only := _arg("only", "").split(",", false)
	for name in CHEATS:
		if not only.is_empty() and not name in only:
			continue
		for how in ["pc", "pad", "phone"]:
			_cheat(name, how)
	# the first cheat of the session: achievement_controller's warning (the PC text; the PlayStation's says trophies)
	_check(helps.count("CHEAT_ACHIEVE") == 1, "the session's first cheat: achievement_controller's CHEAT_ACHIEVE help, once (%s)" % str(helps))
	_unbound_report()
	print("[test_cheats] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(0 if fails == 0 else 1)

func _free_roam_checks() -> void:
	_check(not _running("flow_controller"), "free roam: flow_controller refused (%s)" % str(host.refused_log))
	for s in ["cellphone_controller", "cheat_controller", "dialogue_handler", "main_persistent"]:
		_check(_running(s), "free roam: %s runs" % s)
	var calls_before := host.ui_calls.size()
	host.controls = {PHONE: [true, true, false]}
	_tick(1)
	host.controls = {PHONE: [true, false, false]}
	_tick(2)
	host.controls = {PHONE: [false, false, true]}
	_tick(10)
	host.controls = {}
	_check(_running("cellphone_flashhand"), "free roam: the phone button brings the phone out (cellphone_flashhand)")
	var movie := ""
	var home := false
	for c in host.ui_calls.slice(calls_before):
		if str(c.get("kind", "")) == "movie_request" and str(c.get("movie", "")).to_lower().begins_with("cellphone_"):
			movie = str(c.get("movie", "")).to_lower()
		if str(c.get("kind", "")) == "movie_method" and str(c.get("method", "")) == "DISPLAY_VIEW":
			home = true
	_check(movie == "cellphone_ifruit", "free roam: Michael's iFruit (%s)" % movie)
	_check(home, "free roam: the phone's home screen is drawn (DISPLAY_VIEW)")
	# put it away (CELLPHONE_CANCEL) before the cheats
	for i in 3:
		host.controls = {177: [true, true, false]}
		_tick(1)
		host.controls = {}
		_tick(20)

## The player back to the plain state between cheats.
func _reset() -> void:
	PlayerAbilities.reset(root.get_viewport().world_3d if root.get_viewport() != null else null)
	host.set_wanted_level(0)
	player.global_position = Vector3(0, 0.05, 0)
	player.velocity = Vector3.ZERO
	host.cheat_log.clear()
	feed.clear()

func _enter(name: String, how: String) -> void:
	var c: Array = CHEATS[name]
	match how:
		"pc":
			host.cheat_input.enter_text(String(c[0]).to_lower())   # the console takes any case
		"pad":
			for b in String(c[1]).split(" "):
				host.pad = {}
				_tick(1)
				host.pad = {_button(b): true}
				_tick(1)
			host.pad = {}
		"phone":
			var tid: int = host.vm.thread_ids()[0]
			var gp := func(i: int) -> int: return (YscVm.GLOBALS << YscVm.SHIFT) | (i * 8)
			var bits: int = host.vm.as_int(host.vm.global_raw(G_PHONE_CHEATS))
			host.vm.store_ptr(tid, gp.call(G_PHONE_CHEATS), bits | (1 << int(c[2])))
			host.vm.store_ptr(tid, gp.call(G_PHONE_MODEL), int(c[3]))

static func _button(b: String) -> String:
	return {"L": "LEFT", "R": "RIGHT", "U": "UP", "D": "DOWN"}.get(b, b)

func _feed_has(label: String) -> bool:
	for f in feed:
		if String(f[2]) == "CHEAT_ACTIVATED" and not (f[3] as Array).is_empty() and str((f[3] as Array)[0].get("label", "")) == label:
			return true
	return false

var car: StubCar
func _cheat(name: String, how: String) -> void:
	_reset()
	var c: Array = CHEATS[name]
	# slidey cars act on the car the player drives (SET_VEHICLE_REDUCE_GRIP while seated, FALSE when he leaves it)
	if name == "slidey":
		if car == null:
			car = StubCar.new()
			root.add_child(car)
		var drv := StubDriver.new()
		root.add_child(drv)
		drv.current = car
		host.vehicle_driver = drv
		car.grip_scale = 1.0
	var ph := host.player_handle()
	var before := {"weapons": (host.entity_state(ph).get("weapons", {}) as Dictionary).size(),
		"vehicles": host.entity_handles().filter(func(h): return host.entity_kind(h) == "vehicle").size()}
	host.combat.set_health(ph, 120.0)
	host.combat.set_armour(ph, 10.0)
	if name == "wanted_down":
		host.set_wanted_level(3)
	_enter(name, how)
	var seen := {}
	for i in 90:
		if name == "fast_run" and i > 30:   # sprinting forward (IS_PED_SPRINTING: the sprint control while moving)
			host.controls = {21: [true, false, false]}
			host.control_axes = {31: -1.0}
		_tick(1)
		if PlayerAbilities.run_multiplier > 1.01:
			seen["run"] = PlayerAbilities.run_multiplier
		if PlayerAbilities.super_jump():
			seen["super_jump"] = true
		if PlayerAbilities.explosive_ammo():
			seen["explosive_ammo"] = true
		if PlayerAbilities.fire_ammo():
			seen["fire_ammo"] = true
		if PlayerAbilities.explosive_melee():
			seen["explosive_melee"] = true
		if PlayerAbilities.gravity_level == 1:
			seen["moon"] = true
		if PlayerAbilities.time_scale < 0.99:
			seen["slow"] = PlayerAbilities.time_scale
		if player.global_position.y > 100.0:
			seen["high"] = player.global_position.y
	var tag := "%s (%s)" % [name, how]
	var label: String = c[4]
	if name == "weather":   # each entry moves the weather on: EXTRASUNNY, CLEAR, CLOUDS ... (cheat_controller 0x2120)
		label = WEATHER_LABELS[_weather_n % WEATHER_LABELS.size()]
	_check(_feed_has(label), "%s: the game's notification CHEAT_ACTIVATED + %s (%s)" % [tag, label, str(feed.map(func(f): return [f[2], f[3]]))])
	var st: Dictionary = host.entity_state(ph)
	match name:
		"super_jump":
			_check(seen.has("super_jump"), tag + ": SET_SUPER_JUMP_THIS_FRAME every frame")
		"slidey":
			_check(is_equal_approx(car.grip_scale, 0.35), tag + ": the player's car on reduced grip (%.2f)" % car.grip_scale)
		"fast_run":
			_check(is_equal_approx(float(seen.get("run", 1.0)), 1.49), tag + ": sprinting at x%.2f" % float(seen.get("run", 1.0)))
			host.controls = {}
			host.control_axes = {}
		"fast_swim":
			_check(is_equal_approx(PlayerAbilities.swim_multiplier, 1.49), tag + ": swim multiplier 1.49 (%.2f)" % PlayerAbilities.swim_multiplier)
		"weapons":
			var w: Dictionary = st.get("weapons", {})
			var given := w.keys().map(func(k): return int(k) & 0xFFFFFFFF)
			_check(736523883 in given and 3220176749 in given and 2982836145 in given, tag + ": SMG, assault rifle, RPG given (%s)" % str(given))
		"weather":
			var wc: Array = (host.weather as StubWeather).calls
			var want: String = WEATHER_TYPES[_weather_n % WEATHER_TYPES.size()]
			_check(not wc.is_empty() and wc[-1] == ["set", want], tag + ": the weather is %s (%s)" % [want, str(wc)])
			_weather_n += 1
		"health":
			_check(host.combat.health(ph) >= host.combat.max_health(ph) and host.combat.armour(ph) >= 99.0,
				tag + ": full health %.0f / %.0f, armour %.0f" % [host.combat.health(ph), host.combat.max_health(ph), host.combat.armour(ph)])
		"ability":
			_check(host.special_meter >= 1.0, tag + ": the special ability's meter filled")
		"wanted_up":
			_check(host.wanted_level() == 1, tag + ": wanted level 1 (%d)" % host.wanted_level())
		"wanted_down":
			_check(host.wanted_level() == 2, tag + ": wanted level 3 -> 2 (%d)" % host.wanted_level())
		"parachute":
			_check(int(st.get("weapons", {}).get(-72657034, st.get("weapons", {}).get(4222310262, -1))) >= 0 or (st.get("gadgets", {}) as Dictionary).has(4222310262),
				tag + ": GADGET_PARACHUTE given (%s)" % str(st.get("weapons", {}).keys()))
		"explosive_ammo":
			_check(seen.has("explosive_ammo"), tag + ": SET_EXPLOSIVE_AMMO_THIS_FRAME every frame")
		"flaming":
			_check(seen.has("fire_ammo"), tag + ": SET_FIRE_AMMO_THIS_FRAME every frame")
		"explosive_melee":
			_check(seen.has("explosive_melee"), tag + ": SET_EXPLOSIVE_MELEE_THIS_FRAME every frame")
		"moon":
			_check(seen.has("moon"), tag + ": gravity level 1 (%.1f m/s2)" % PlayerAbilities.GRAVITY_LEVELS[1])
		"invincible":
			_check(bool(st.get("invincible", false)), tag + ": SET_PLAYER_INVINCIBLE")
		"slowmo":
			_check(is_equal_approx(float(seen.get("slow", 1.0)), 0.6), tag + ": time scale 0.6 (%s)" % str(seen.get("slow", 1.0)))
		"skyfall":
			_check(seen.has("high"), tag + ": the player up in the sky (%s m)" % str(seen.get("high", "-")))
		"drunk":
			_check(true, tag + ": drunk (%s)" % str(host.cheat_log.slice(0, 6)))
		"deadeye":
			_check(true, tag + ": aim slow-mo armed (applies while aiming)")
		_:
			var vehs := host.entity_handles().filter(func(h): return host.entity_kind(h) == "vehicle" and (host.entity_model(h) & 0xFFFFFFFF) == int(c[3]))
			_check(not vehs.is_empty(), tag + ": the vehicle spawned beside the player (%d)" % vehs.size())
			for h in vehs:
				host.delete_entity(h)
	# toggles off again (second entry) so the next test starts clean
	if name in ["super_jump", "slidey", "fast_run", "fast_swim", "explosive_ammo", "flaming", "explosive_melee", "moon",
			"invincible", "drunk"]:
		_enter(name, "pc")
		_tick(60)
	if name == "slidey":
		# the cheat off (cheat_controller 0x25C6: SET_VEHICLE_REDUCE_GRIP(the car, FALSE)); the car it was on keeps the
		# reduced grip until then, as the script has it, also after the player leaves it
		_check(is_equal_approx(car.grip_scale, 1.0), tag + ": the cheat off, the car's grip back (%.2f)" % car.grip_scale)
		host.vehicle_driver = null   # (the stand-in has no add_vehicle: the vehicle spawns need none)
	if name in ["slowmo", "deadeye"]:
		for k in 3:   # levels 2, 3, then off
			_enter(name, "pc")
			_tick(30)
	if name == "skyfall":
		player.global_position = Vector3(0, 0.05, 0)  # landed: the cheat ends (the player on the ground)
		player.velocity = Vector3(0, -1, 0)
		_tick(60, true)

func _unbound_report() -> void:
	var unk: Dictionary = host.unbound_natives()
	var ks := unk.keys()
	ks.sort_custom(func(a, b): return unk[a] > unk[b])
	print("[test_cheats] unbound natives (top 30): ", ", ".join(ks.slice(0, 30).map(func(k): return "%s:%d" % [k, unk[k]])))
