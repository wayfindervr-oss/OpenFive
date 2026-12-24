extends SceneTree
## Shops round 2 (10-27) on stand-ins (no game data): FreeRoamShops opens the shops shop_controller opens for the
## missions free roam counts as passed (only after main's new-game init, only in free roam, once); the room key of a
## point in a rotated interior (GET_ROOM_KEY_FROM_ENTITY); the camera clip phase (GET_CAM_ANIM_CURRENT_PHASE); the
## text metrics the measuring natives use (widths, the lines a text wraps to, the line height).
## Run: Godot --headless --path . --script res://scripts/shops/tests/test_shops_round2.gd

const NativesShops := preload("res://scripts/shops/natives_shops.gd")

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		fails += 1

const VM_SRC := """extends RefCounted
var globals := {}
var time_ms := 0
func as_int(x) -> int:
	return int(x)
func global_raw(i: int) -> int:
	return int(globals.get(i, 0))
func store_ptr(_t, p: int, v) -> void:
	globals[(p - (YscVm.GLOBALS << YscVm.SHIFT)) / 8] = int(v)
"""

const HOST_SRC := """extends Node
var vm
var free_roam := true
var cams := {}
func thread_rows() -> Array:
	return [[1, "main", 1]]
"""

func _initialize() -> void:
	var vs := GDScript.new()
	vs.source_code = VM_SRC
	vs.reload()
	var hs := GDScript.new()
	hs.source_code = HOST_SRC
	hs.reload()
	var vm: RefCounted = vs.new()
	var host: Node = Node.new()
	host.set_script(hs)
	host.set("vm", vm)
	root.add_child(host)
	_free_roam_shops(host, vm)
	_room_key()
	_cam_phase(host, vm)
	_metrics()
	print("%d failures" % fails)
	quit(1 if fails > 0 else 0)

func _free_roam_shops(host: Node, vm: RefCounted) -> void:
	var s := FreeRoamShops.new()
	s.host = host
	var save := FreeRoamShops.SAVE_BASE
	for i in 3:
		s.tick()
	check(int(vm.globals.get(save + 1, 0)) == 0, "nothing written before main's new-game init marks shop 0")
	vm.globals[save] = FreeRoamShops.NEW_GAME_MARK
	vm.globals[save + 30] = 2   # a stale "save bit 1" on an Ammu-Nation
	for i in FreeRoamShops.CHECK_EVERY:
		s.tick()
	var opened := true
	for shop in FreeRoamShops.shops():
		opened = opened and int(vm.globals.get(save + shop, 0)) & 1 == 1
	check(opened, "every shop of armenian1 / lester1 / trevor1 has save bit 0 (%d shops)" % FreeRoamShops.shops().size())
	check(FreeRoamShops.shops().size() == 43 and not 21 in FreeRoamShops.shops() and not 44 in FreeRoamShops.shops(),
		"43 shops: not shop 21 (fbi4_prep4) nor the MP ones")
	check(int(vm.globals[save]) == FreeRoamShops.NEW_GAME_MARK | 1, "shop 0 keeps main's mark")
	check(int(vm.globals[save + 30]) == 1, "save bit 1 cleared, as shop_controller 0x860C does")
	check(int(vm.globals.get(FreeRoamShops.CHANGED_BASE + 39, 0)) == 1 and int(vm.globals.get(FreeRoamShops.CHANGED_ANY, 0)) == 1,
		"the changed marks set (g102538.f_217[shop], f_216)")
	var applied := s.applied
	for i in FreeRoamShops.CHECK_EVERY * 2:
		s.tick()
	check(s.applied == applied, "written once while the bits stay")
	vm.globals[save + 7] = 0   # a script closed a clothes shop again
	for i in FreeRoamShops.CHECK_EVERY:
		s.tick()
	check(int(vm.globals[save + 7]) & 1 == 1, "re-opened when a script clears it")
	var vm2: RefCounted = (vm.get_script() as GDScript).new()
	host.set("vm", vm2)
	host.set("free_roam", false)
	vm2.globals[save] = FreeRoamShops.NEW_GAME_MARK
	for i in FreeRoamShops.CHECK_EVERY * 2:
		s.tick()
	check(int(vm2.globals.get(save + 1, 0)) == 0, "story mode: nothing written (the missions open the shops)")
	host.set("vm", vm)
	host.set("free_roam", true)
	s.free()

func _room_key() -> void:
	# an interior turned 90 degrees (its x axis along Godot -z) at (100, 10, -200): a 4 x 2 m room "ShopRm" and,
	# inside it, a 1 x 1 m "BackRm"
	ScriptHost._streamed_interiors = [{
		"name": "v_test", "aabb": [[90.0, 0.0, -210.0], [110.0, 20.0, -190.0]],
		"xf": [0.0, 0.0, -1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 0.0, 100.0, 10.0, -200.0],
		"rooms": [
			{"name": "limbo", "limbo": true, "box": [[-50.0, -50.0, -50.0], [50.0, 50.0, 50.0]]},
			{"name": "ShopRm", "limbo": false, "box": [[-2.0, -1.0, 0.0], [2.0, 1.0, 3.0]]},
			{"name": "BackRm", "limbo": false, "box": [[1.0, -0.5, 0.0], [2.0, 0.5, 3.0]]}]}]
	# local GTA (x, y, z) -> Godot local (x, z, -y) -> world: origin + x * row0 + y * row1 + z * row2
	var at := func(lx: float, ly: float, lz: float) -> Vector3:
		return Vector3(100, 10, -200) + lx * Vector3(0, 0, -1) + lz * Vector3(0, 1, 0) + (-ly) * Vector3(1, 0, 0)
	check(NativesShops.room_key_at(at.call(0.0, 0.0, 1.0)) == YscVm.wrap32(YscVm.joaat("ShopRm")), "a point on the floor: ShopRm's key")
	check(NativesShops.room_key_at(at.call(1.5, 0.0, 1.0)) == YscVm.wrap32(YscVm.joaat("BackRm")), "the smaller room inside wins")
	check(NativesShops.room_key_at(at.call(1.5, 0.0, 1.0), YscVm.wrap32(YscVm.joaat("ShopRm"))) == YscVm.wrap32(YscVm.joaat("ShopRm")),
		"an entity already in ShopRm stays there in the overlap (the portals' stand-in)")
	check(NativesShops.room_key_at(at.call(0.0, 3.0, 1.0)) == 0, "beside the room (in the interior's world box): 0")
	check(NativesShops.room_key_at(Vector3(0, 0, 0)) == 0, "outside every interior: 0")
	ScriptHost._streamed_interiors = null

func _cam_phase(host: Node, vm: RefCounted) -> void:
	host.cams[7] = {}
	host.cams[7]["cam_anim"] = {"dict": "d", "anim": "a", "start": 1000, "length": 4.0}
	vm.time_ms = 2000
	check(is_equal_approx(NativesShops.cam_anim_phase(host, 7), 0.25), "1 s into a 4 s clip: phase 0.25")
	vm.time_ms = 9000
	check(NativesShops.cam_anim_phase(host, 7) == 1.0, "past its end: 1")
	check(NativesShops.cam_anim_phase(host, 8) == 0.0, "a camera playing no clip: 0")

func _metrics() -> void:
	var f := GfxFont.new()   # no glyphs: every advance is 0.3 em
	var k := ScriptDrawStage.font_k(f, 1.0)
	check(is_equal_approx(ScriptDrawStage.text_width_px(f, "aaa", k), 3.0 * 0.3 * ScriptDrawStage.EM_PX_PER_SCALE),
		"width: advances x scale")
	var lines := ScriptDrawStage.wrap_lines(f, "aaa bbb ccc", k, 100.0)
	check(lines.size() == 2 and lines[0] == "aaa bbb" and lines[1] == "ccc", "wrapped at 100 px: 'aaa bbb' / 'ccc'")
	check(ScriptDrawStage.wrap_lines(f, "aaa~bbb", k, 1000.0).size() == 1 and ScriptDrawStage.wrap_lines(f, "a\nb", k, 1000.0).size() == 2,
		"line breaks split, a long line stays one")
	check(is_equal_approx(ScriptDrawStage.avail_px(256.0, [0.1, 0.3], 1), 0.3 * 1280.0 - 256.0)
		and is_equal_approx(ScriptDrawStage.avail_px(256.0, [0.1, 0.3], 2), 0.2 * 1280.0),
		"left text wraps from its x, right-justified text over the wrap span")
	check(is_equal_approx(ScriptDrawStage.line_height(f, k), f.em * k * 1.2), "line height without font metrics: 1.2 em")
