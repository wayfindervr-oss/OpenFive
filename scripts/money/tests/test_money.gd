extends SceneTree
## Money round (10-27), headless: a dead ped's cash (PICKUP_MONEY_VARIABLE beside the body, picked up within the
## first-person radius, added to the cash), the non-rewarding models, a script's pickup (DOES / HAS / REMOVE), the
## HUD's cash and change (hud.gfx HUD_CASH / HUD_CASH_CHANGED on WeaponHud's movie, the list order), and the free-roam
## unlock writes (codes 17 / 24 / 27). Skips the parts needing gamedata/weapons/money.json or hud.gfx without them.
## Run: Godot --headless --path . --script res://scripts/money/tests/test_money.gd

const Data := preload("res://scripts/money/money_data.gd")
const Wallet := preload("res://scripts/money/wallet.gd")
const PedMoney := preload("res://scripts/money/ped_money.gd")
const Pickups := preload("res://scripts/money/pickups.gd")
const Unlocks := preload("res://scripts/money/free_roam_unlocks.gd")

var fails := 0
var world: Node3D
var cam: Camera3D

func check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		fails += 1

func _initialize() -> void:
	_run.call_deferred()

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _run() -> void:
	_unlocks()
	if not Data.available():
		print("SKIP  pickups / drops: no gamedata/weapons/money.json (converter/money_data.py)")
		_done()
		return
	_data()
	world = Node3D.new()
	world.name = "World"
	root.add_child(world)
	current_scene = world
	var floor := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(200, 1, 200)
	cs.shape = box
	floor.add_child(cs)
	floor.position = Vector3(0, -0.5, 0)
	world.add_child(floor)
	cam = Camera3D.new()
	world.add_child(cam)
	cam.current = true
	cam.global_position = Vector3(20, 1.7, 0)
	await _frames(2)
	Wallet.set_host(null)
	Wallet.reset_fallback()
	await _drop()
	await _script_pickup()
	await _hud()
	_done()

func _done() -> void:
	print("%d failures" % fails)
	quit(1 if fails > 0 else 0)

func _data() -> void:
	var p := Data.pickup("PICKUP_MONEY_VARIABLE")
	check(str(p.get("model", "")) == "prop_cash_pile_01", "PICKUP_MONEY_VARIABLE's model is prop_cash_pile_01")
	check(is_equal_approx(float(p.get("radius_first_person", 0)), 2.0), "first-person collection radius 2.0 m")
	check(Data.is_money("PICKUP_MONEY_VARIABLE") and Data.is_money("PICKUP_MONEY_PAPER_BAG"), "money pickups listed")
	check(not Data.rewards_money("a_c_deer") and Data.rewards_money("a_m_y_hipster_01"), "deer no reward, hipster rewards")
	check(Data.pickup_name(Data._joaat("PICKUP_MONEY_PAPER_BAG")) == "PICKUP_MONEY_PAPER_BAG", "pickup hash -> name")
	check(Data.pickup_sound("PICKUP_MONEY_VARIABLE") != "", "the money pick-up sound (HUD_CUSTOM_PICK_UP_MONEY_MASTER)")

func _ped(model: String, at: Vector3) -> Node3D:
	var s := GDScript.new()
	s.source_code = "extends Node3D\nvar model := \"%s\"\n" % model
	s.reload()
	var p := Node3D.new()
	p.set_script(s)
	world.add_child(p)
	p.global_position = at
	return p

func _drop() -> void:
	PedMoney.rng().seed = 7
	var ped := _ped("a_m_y_hipster_01", Vector3(0, 0, 0))
	var carried := PedMoney.money_of(ped)
	check(carried >= PedMoney.AMBIENT_MONEY.x and carried <= PedMoney.AMBIENT_MONEY.y, "an ambient ped carries $%d" % carried)
	var before := PedMoney.drops
	CombatDeath.kill(ped, Vector3(0, 0, 1), "", "")
	var pk: Node = Pickups.of(self)
	check(pk != null and PedMoney.drops == before + 1 and pk.pickups.size() == 1, "the death drops one pickup")
	var h: int = pk.pickups.keys()[0] if pk != null and not pk.pickups.is_empty() else 0
	var at: Vector3 = pk.position_of(h) if h != 0 else Vector3.INF
	check(at != Vector3.INF and at.distance_to(Vector3.ZERO) < 1.0 and absf(at.y) < 0.2, "beside the body on the ground: %s" % str(at))
	check(PedMoney.money_of(ped) == 0, "the ped's money is in the pickup")
	var nd: Node3D = pk.node_of(h)
	check(nd != null and nd.get_child_count() >= 1, "the pickup has the model / glow")
	# out of reach: stays
	await _frames(3)
	check(pk.exists(h) and Wallet.cash(self) == 0, "out of reach (20 m): not collected")
	# 1.8 m away (head height): inside the first-person radius 2.0
	cam.global_position = at + Vector3(1.8, 1.7, 0)
	await _frames(2)
	check(not pk.exists(h) and pk.was_collected(h), "walked up: collected")
	check(Wallet.cash(self) == carried, "cash $%d after the pickup" % Wallet.cash(self))
	# a deer drops nothing
	var deer := _ped("a_c_deer", Vector3(5, 0, 0))
	deer.set_meta(PedMoney.META, 25)   # even with money set
	var n0: int = pk.pickups.size()
	PedMoney.on_death(deer)
	check(pk.pickups.size() == n0, "an animal drops no cash")
	# a script ped without SET_PED_MONEY: nothing; with it: its amount
	var sp := _ped("s_m_y_cop_01", Vector3(-5, 0, 0))
	sp.set_meta("qc_script_ped", true)
	check(PedMoney.money_of(sp) == 0, "a script ped carries nothing unless SET_PED_MONEY")
	PedMoney.set_money(sp, 120)
	check(PedMoney.on_death(sp) != 0, "a script ped with SET_PED_MONEY 120 drops")
	# left behind: past the GenerationRange (80 m) an engine pickup goes
	cam.global_position = Vector3(-5, 1.7, 100)
	await _frames(2)
	check(pk.pickups.is_empty(), "an engine pickup left 100 m behind is removed")

func _script_pickup() -> void:
	var pk: Node = Pickups.of(self)
	cam.global_position = Vector3(30, 1.7, 30)
	var h: int = pk.create("PICKUP_MONEY_PAPER_BAG", Vector3(0, 1.0, 0), 300, true, true)
	check(h != 0 and pk.exists(h) and not pk.was_collected(h), "a script's bag pickup exists")
	await _frames(2)
	check(pk.exists(h), "a script pickup stays when the player is far")
	var c0 := Wallet.cash(self)
	cam.global_position = Vector3(0.5, 1.7, 0.5)
	await _frames(2)
	check(pk.was_collected(h) and Wallet.cash(self) == c0 + 300, "the bag's $300 collected")
	var h2: int = pk.create("PICKUP_MONEY_VARIABLE", Vector3(40, 0, 0), 10, true)
	pk.remove(h2)
	check(not pk.exists(h2) and not pk.was_collected(h2), "REMOVE_PICKUP: gone, not collected")
	check(pk.create("PICKUP_NOT_A_TYPE", Vector3.ZERO, 1) == 0, "an unknown type makes nothing")

func _hud() -> void:
	if not GfxLibrary.has_movie("hud"):
		print("SKIP  hud: no hud.gfx export")
		return
	var wh := WeaponHud.new()
	world.add_child(wh)
	await _frames(2)
	var mh: Node = wh.get_node_or_null("MoneyHud")
	check(mh != null and mh.get("cash") != null and mh.get("change") != null, "HUD_CASH and HUD_CASH_CHANGED attached")
	if mh == null or mh.get("cash") == null:
		return
	await _frames(2)
	check(not mh.is_showing(), "nothing shown before a change")
	Wallet.add(self, 1234)
	await _frames(3)
	var vm = mh.gfx.vm
	var tf: Variant = vm.get_member(vm.get_member(mh.cash, "CONTENT"), "cashTF")
	var txt := str(vm.to_str(vm.get_member(tf, "text"))) if tf != null else ""
	check(txt.begins_with("$") and txt.contains("1,"), "the total shows: %s" % txt)
	var ctf: Variant = vm.get_member(vm.get_member(mh.change, "CONTENT"), "cashTF")
	var ctxt := str(vm.to_str(vm.get_member(ctf, "text"))) if ctf != null else ""
	check(ctxt == "+$1,234", "the change shows: %s" % ctxt)
	await _frames(20)
	check(mh.is_showing() and wh.is_showing(), "shown, the HUD panel kept up")
	var cy := float(vm.get_member(mh.cash, "_y"))
	var chy := float(vm.get_member(mh.change, "_y"))
	var iy := float(vm.get_member(wh.icon, "_y"))
	check(chy > cy and iy > chy, "list order: cash %.0f, change %.0f, weapon icon %.0f" % [cy, chy, iy])
	Wallet.add(self, -50)
	await _frames(3)
	ctxt = str(vm.to_str(vm.get_member(ctf, "text"))) if ctf != null else ""
	check(ctxt == "-$50", "a spend shows -$50: %s" % ctxt)
	check(PedMoney.AMBIENT_MONEY.x > 0 and MoneyHudGroup.ok(), "grouping")

class MoneyHudGroup:
	static func ok() -> bool:
		var g := preload("res://scripts/money/money_hud.gd")
		return g.group(1234567) == "1,234,567" and g.group(50) == "50" and g.group(-1000) == "-1,000"

func _natives_helpers() -> void:
	var NM := preload("res://scripts/money/natives_money.gd")
	check(NM.armed_kind(YscVm.wrap32(YscVm.joaat("weapon_unarmed"))) == 0 and NM.armed_kind(YscVm.wrap32(YscVm.joaat("weapon_pistol"))) == 4
		and NM.armed_kind(YscVm.wrap32(YscVm.joaat("weapon_knife"))) == 1 and NM.armed_kind(YscVm.wrap32(YscVm.joaat("weapon_grenade"))) == 2,
		"IS_PED_ARMED kinds: unarmed 0, pistol 4, knife 1, grenade 2")
	var a := Node3D.new()
	var b := Node3D.new()
	a.position = NativesWorld.to_godot(0, 0, 0)
	b.position = NativesWorld.to_godot(0, 10, 0)   # 10 m north
	a.rotation.y = 0.0   # heading 0: north
	check(NM.facing(a, b, 45.0), "heading north faces a ped to the north")
	a.rotation.y = deg_to_rad(90.0)   # west
	check(not NM.facing(a, b, 45.0) and NM.facing(a, b, 91.0), "heading west: not within 45, within 91")
	a.free()
	b.free()

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

func _unlocks() -> void:
	_natives_helpers()
	var w := Unlocks.writes()
	check(w.has(Unlocks.FLAG_BASE + 56), "code 17: flow flag 56 (shop robberies)")
	check(not w.has(Unlocks.FLAG_BASE + 74), "flow flag 74 left alone")
	var re: Array = w.get(Unlocks.RE_BITS, [0, 0])
	check(int(re[0]) & (1 << 1) != 0 and int(re[0]) & (1 << 30) == 0 and int(re[1]) & (1 << 30) != 0, "RE 1 (ATM robbery) on, RE 30 off")
	var re2: Array = w.get(Unlocks.RE_BITS + 1, [0, 0])
	check(int(re2[0]) & 1 != 0, "RE 31 in f_25004.f_1 bit 0")
	check(Unlocks.FLAG_BASE + 74 == 124289, "flag 74 at global 124289 (FORMATS)")
