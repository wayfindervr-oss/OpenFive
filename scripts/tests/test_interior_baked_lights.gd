extends SceneTree
## Headless check (synthetic data), interiors round 2: a baked interior's lights (quest_lights baked_interiors.json)
## light only peds and vehicles live (no map layer, no volumes), the unbaked ones are as before, and the light meter's
## baked-light model (QuestEnvironment.baked_light_at) follows the converter's (gta5/bakedlights.py light_sum).
## Run: Godot --headless --path . --script res://scripts/tests/test_interior_baked_lights.gd

const QI := preload("res://scripts/world/quest_interiors.gd")
const QL := preload("res://scripts/world/quest_lights.gd")
const QE := preload("res://scripts/world/quest_environment.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _light(x: float) -> Dictionary:
	return {"pos": [x, 3.0, 0.0], "dir": [0.0, -1.0, 0.0], "type": 2, "colour": [1.0, 1.0, 1.0], "intensity": 8.0,
		"falloff": 10.0, "falloff_exponent": 32.0, "cone_inner": 0.0, "cone_outer": 60.0, "hours": 0xFFFFFF}

func _entry(id: String, n: int) -> Dictionary:
	var ls := []
	for i in n:
		ls.append(_light(float(i)))
	return {"id": id, "name": id.get_slice("#", 0), "centre": [0.0, 0.0, 0.0], "radius": 60.0, "lights": ls}

func _real(root: Node) -> Array:
	return root.get_children().filter(func(c): return c is Light3D)

func _initialize() -> void:
	await process_frame
	var holder_s := GDScript.new()
	holder_s.source_code = "extends Node3D\nvar lights\nvar interiors\n"
	holder_s.reload()
	var holder: Node3D = holder_s.new()
	get_root().add_child(holder)
	var ql = QL.new()   # not in the tree: no _ready (no lights.bin needed)
	ql.baked_interiors = {"park#0": 20}
	holder.lights = ql
	var qi: Node3D = QI.new()
	holder.add_child(qi)
	holder.interiors = qi
	qi._light_hour = 12
	check(ql.interior_baked("park#0") and not ql.interior_baked("shop#0"), "quest_lights names the baked interior")
	check(ql.interior_bake_k() > 0.0, "interior bake scale %.4f" % ql.interior_bake_k())
	# baked: 16 real lights for peds / vehicles only, no volumes, the lights for the meter
	var rb := Node3D.new()
	qi.add_child(rb)
	qi._loaded["s:park#0"] = rb
	var nb: int = qi._streamed_root_lights("s:park#0", rb, _entry("park#0", 20))
	var real := _real(rb)
	check(nb == QI.MAX_LIGHTS and real.size() == QI.MAX_LIGHTS, "baked: %d real lights" % real.size())
	check(real.all(func(l): return (l.light_cull_mask & 1) == 0 and (l.light_cull_mask & (1 << 16)) == 0 \
		and (l.light_cull_mask & (1 << 19)) != 0), "baked: real lights skip the map layers (1, ROOM_LAYER), light peds")
	check((qi._extra["s:park#0"] as Array).is_empty(), "baked: no volumes for the rest")
	check(qi.baked_light_dicts().size() == 20, "baked: all 20 lights go to the light meter")
	check(qi.real_lights().is_empty(), "baked: real_lights() (the meter's live lamps) leaves them out")
	# the day / night mask switch keeps the map layers off
	qi._light_masks(false, true)
	check(real.all(func(l): return (l.light_cull_mask & ((1 << 16) | 1)) == 0), "baked: masks after _light_masks")
	# unbaked: as before
	var ru := Node3D.new()
	qi.add_child(ru)
	qi._loaded["s:shop#0"] = ru
	qi._streamed_root_lights("s:shop#0", ru, _entry("shop#0", 20))
	var realu := _real(ru)
	check(realu.size() == QI.MAX_LIGHTS and realu.all(func(l): return (l.light_cull_mask & (1 << 16)) != 0),
		"unbaked: real lights light the rooms")
	check((qi._extra["s:shop#0"] as Array).size() == 4, "unbaked: the 4 others are volumes")
	check(qi.real_lights().size() == QI.MAX_LIGHTS, "unbaked: real_lights() has them")
	# the meter's model: straight under the spot at 3 m (x = 0.3, k 32), N.L 1, cone 1
	var l := _light(0.0)
	var v: float = QE.baked_light_at(l, Vector3(0, 0, 0), Vector3.UP)
	var want := 8.0 * (1.0 - 0.3) / (1.0 + 32.0 * 0.09)
	check(absf(v - want) < 1e-4, "baked_light_at under the spot: %.5f (want %.5f)" % [v, want])
	check(QE.baked_light_at(l, Vector3(0, 0, 0), Vector3.DOWN) == 0.0, "facing away: 0")
	check(QE.baked_light_at(l, Vector3(0, -8, 0), Vector3.UP) == 0.0, "out of range: 0")
	check(QE.baked_light_at(l, Vector3(8, 2, 0), Vector3.UP) == 0.0, "outside the cone: 0")
	print("test_interior_baked_lights: %d failures" % fails)
	ql.free()
	quit(1 if fails > 0 else 0)
