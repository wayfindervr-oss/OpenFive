extends SceneTree
## Missions round 23 on stand-ins (no game data): the story scripts' clothing item numbers (ClothesItems), the browse
## locates' heading test (IS_PED_HEADING_TOWARDS_POSITION), CLONE_PED's copy, and the VR laser's menu rows
## (ScriptDrawPointer).
## Run: Godot --headless --path . --script res://scripts/shops/tests/test_clothes_shop.gd

const ClothesItems := preload("res://scripts/shops/clothes_items.gd")
const NativesClothes := preload("res://scripts/shops/natives_clothes.gd")
const Pointer := preload("res://scripts/shops/script_draw_pointer.gd")
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		fails += 1

const HOST_SRC := """extends Node
var vm = {"frame": 10}
var _requested := {}
var nodes := {}
var models := {}
var states := {}
var next := 300
## component 4: drawables with 3, 2 and 4 textures
func ped_variation_count(_ped: int, comp: int, d: int) -> int:
	if comp != 4:
		return 0
	return 3 if d < 0 else [3, 2, 4][d]
func entity(h: int):
	return nodes.get(h)
func entity_model(h: int) -> int:
	return models.get(h, 0)
func entity_state(h: int) -> Dictionary:
	return states.get_or_add(h, {})
func create_ped(model: int, at: Vector3, heading: float) -> int:
	if not _requested.has(model):
		return 0
	var n := Node3D.new()
	n.position = at
	n.rotation.y = deg_to_rad(heading)
	add_child(n)
	var h := next
	next += 1
	nodes[h] = n
	models[h] = model
	return h
func set_ped_component(h: int, c: int, d: int, t: int, p: int) -> void:
	entity_state(h).get_or_add("components", {})[c] = [d, t, p]
"""

func _initialize() -> void:
	var hs := GDScript.new()
	hs.source_code = HOST_SRC
	hs.reload()
	var host: Node = Node.new()
	host.set_script(hs)
	root.add_child(host)
	_items(host)
	_heading()
	_clone(host)
	_pointer()
	_mission_interiors()
	print("%d failures" % fails)
	quit(1 if fails > 0 else 0)

func _items(host: Node) -> void:
	check(ClothesItems.item_index(host, 1, 4, 0, 2) == 2, "item number: drawable 0 texture 2 = 2")
	check(ClothesItems.item_index(host, 1, 4, 1, 0) == 3, "drawable 1 texture 0 = 3 (drawable 0's three textures before it)")
	check(ClothesItems.item_index(host, 1, 4, 2, 3) == 8, "drawable 2 texture 3 = 3 + 2 + 3")
	check(ClothesItems.item_index(host, 1, 4, 3, 0) == -99, "past the last drawable: -99 (lester1 0x382B9)")
	check(ClothesItems.item_variation(host, 1, 4, 4) == [1, 1], "item 4 = drawable 1 texture 1")
	check(ClothesItems.item_variation(host, 1, 4, 9).is_empty(), "item 9: none")
	for i in 9:
		var dt: Array = ClothesItems.item_variation(host, 1, 4, i)
		if ClothesItems.item_index(host, 1, 4, dt[0], dt[1]) != i:
			check(false, "item %d round trip" % i)

func _heading() -> void:
	var n := Node3D.new()
	root.add_child(n)
	NativesWorld.set_gpos(n, NativesWorld.to_godot(10.0, 10.0, 0.0))
	NativesWorld.set_gyaw(n, 0.0)   # GTA heading 0: facing +Y (north)
	check(NativesClothes.heading_towards(n, Vector3(10.0, 15.0, 0.0), 10.0), "heading 0 faces a point to the north")
	check(not NativesClothes.heading_towards(n, Vector3(10.0, 5.0, 0.0), 135.0), "a point behind is outside 135")
	check(NativesClothes.heading_towards(n, Vector3(15.0, 10.0, 0.0), 135.0), "a point to the east is within 135")
	check(not NativesClothes.heading_towards(n, Vector3(15.0, 10.0, 0.0), 45.0), "but not within 45")
	NativesWorld.set_gyaw(n, deg_to_rad(90.0))   # heading 90: facing -X (west)
	check(NativesClothes.heading_towards(n, Vector3(5.0, 10.0, 0.0), 10.0), "heading 90 faces west")

func _clone(host: Node) -> void:
	var src := Node3D.new()
	host.add_child(src)
	NativesWorld.set_gpos(src, NativesWorld.to_godot(120.0, -220.0, 54.0))
	host.nodes[256] = src
	host.models[256] = 0x0D7114C9
	host.entity_state(256)["components"] = {3: [14, 2, 0], 4: [13, 1, 0]}
	host.entity_state(256)["props"] = {0: [5, 0]}
	var h := NativesClothes.clone_ped(host, 256)
	check(h != 0, "CLONE_PED makes a ped (the source's model counted resident)")
	check(host.entity_model(h) == 0x0D7114C9, "of the source's model")
	check(host.entity_state(h).get("components", {}) == {3: [14, 2, 0], 4: [13, 1, 0]}, "wearing the source's components")
	check(host.entity_state(h).get("props", {}) == {0: [5, 0]}, "and its props")
	check(NativesClothes.clone_ped(host, 999) == 0, "no source: 0")

## MissionInteriors (scripts/script_vm/mission_interiors.gd): a point is in an interior the pack does not carry only
## inside one of its rooms (in the placement's rotated frame), never in the limbo room.
func _mission_interiors() -> void:
	var MI := preload("res://scripts/script_vm/mission_interiors.gd")
	var q := Quaternion(Vector3(0, 0, 1), deg_to_rad(90.0))   # the instance turned 90 degrees about z
	MI.set_entries({"v_test": {"rooms": [
		{"name": "limbo", "bb_min": [-50, -50, -10], "bb_max": [50, 50, 20], "limbo": true},
		{"name": "Hall", "bb_min": [0, -2, 0], "bb_max": [10, 2, 4], "limbo": false}],
		"placements": [{"pos": [100.0, 200.0, 30.0], "rot": [q.x, q.y, q.z, q.w]}]}})
	check(MI.at(Vector3(100.0, 205.0, 31.0)) == ["v_test", Vector3(100, 200, 30)], "inside the hall (local x 5 turned onto world +y)")
	check(MI.at(Vector3(105.0, 200.0, 31.0)).is_empty(), "local x 5 unturned: outside (the rotation applies)")
	check(MI.at(Vector3(100.0, 230.0, 31.0)).is_empty(), "in the limbo room only: not inside")
	check(MI.placement_near("V_TEST", Vector3(90, 190, 30)) == Vector3(100, 200, 30), "the placement by name")
	MI.set_entries({})

func _pointer() -> void:
	var white := Color(0.94, 0.94, 0.94, 1.0)
	var dark := Color(0.0, 0.0, 0.0, 0.8)
	var cmds := [
		{"k": "sprite", "x": 0.16, "y": 0.1},
		{"k": "text", "label": "CSHOP_TITLE13", "x": 0.054, "y": 0.154, "c": white},
		{"k": "text", "label": "LEGS_P0_13_0", "x": 0.055, "y": 0.187, "c": white},
		{"k": "text", "label": "ITEM_COST", "x": 0.271, "y": 0.187, "c": white},
		{"k": "text", "label": "LEGS_P0_13_1", "x": 0.055, "y": 0.222, "c": dark},
		{"k": "text", "label": "LEGS_P0_13_2", "x": 0.055, "y": 0.257, "c": white},
		{"k": "text", "label": "LEGS_P0_13_3", "x": 0.055, "y": 0.292, "c": white},
	]
	var m := Pointer.menu_of(cmds)
	check(not m.is_empty() and is_equal_approx(float(m["hl"]), 0.222), "the highlighted row: the dark text")
	check(m["rows"].size() == 5 and is_equal_approx(float(m["h"]), 0.033), "the column's rows (the title among them), pitch 0.033")
	check(is_equal_approx(Pointer.row_at(m, Vector2(0.10, 0.300)), 0.292), "a point on the last row")
	check(Pointer.row_at(m, Vector2(0.50, 0.300)) < 0.0, "right of the menu: no row")
	check(Pointer.step_toward(m, Pointer.row_at(m, Vector2(0.10, 0.300))) == Pointer.FRONTEND_DOWN, "a row below: FRONTEND_DOWN")
	check(Pointer.step_toward(m, Pointer.row_at(m, Vector2(0.10, 0.195))) == Pointer.FRONTEND_UP, "a row above: FRONTEND_UP")
	check(Pointer.step_toward(m, Pointer.row_at(m, Vector2(0.10, 0.235))) == 0, "the highlighted row: no step (the trigger accepts)")
	check(Pointer.menu_of([{"k": "text", "label": "X", "x": 0.1, "y": 0.1, "c": white}]).is_empty(), "no dark row: no menu")
