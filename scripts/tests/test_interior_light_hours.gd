extends SceneTree
## Headless check (synthetic data): an interior's lights follow their own CLightAttr hour flags
## (quest_interiors.light_on / _add_lights / _relight): only the lights on at the hour are candidates for the
## MAX_LIGHTS real ones (nearest the centre first) and the rest (volumes); the pick is redone when the hour changes.
## Run: Godot --headless --path . --script res://scripts/tests/test_interior_light_hours.gd

const QI := preload("res://scripts/world/quest_interiors.gd")
const DAY := 0x0FFF80     # 07:00-19:59 (v_franklins' daylight fills)
const NIGHT := 0xF0007F   # 20:00-06:59

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _light(x: float, hours: int) -> Dictionary:
	return {"pos": [x, 0.0, 0.0], "dir": [0.0, -1.0, 0.0], "type": 1, "colour": [1.0, 1.0, 1.0], "intensity": 4.0,
		"falloff": 3.0, "falloff_exponent": 8.0, "cone_inner": 0.0, "cone_outer": 40.0, "hours": hours}

func _real(root: Node) -> Array:
	var out := []
	for c in root.get_children():
		if c is Light3D and not c.is_queued_for_deletion():
			out.append(c)
	return out

func _initialize() -> void:
	await process_frame
	check(QI.light_on({"hours": DAY}, 12) and not QI.light_on({"hours": DAY}, 22), "day fill on at 12:00, off at 22:00")
	check(QI.light_on({"hours": NIGHT}, 22) and QI.light_on({"hours": NIGHT}, 3) and not QI.light_on({"hours": NIGHT}, 12),
		"night light on at 22:00 and 03:00, off at 12:00")
	check(QI.light_on({}, 5), "no hour flags: always on")
	# 20 day fills nearest the centre, 20 night lights farther out
	var ls := []
	for i in 20:
		ls.append(_light(1.0 + i * 0.1, DAY))
	for i in 20:
		ls.append(_light(10.0 + i * 0.1, NIGHT))
	var e := {"name": "synthetic", "centre": [0.0, 0.0, 0.0], "lights": ls}
	var qi: Node3D = QI.new()
	get_root().add_child(qi)
	var root := Node3D.new()
	qi.add_child(root)
	qi._light_hour = 22
	var n: int = qi._add_lights(root, e)
	var real := _real(root)
	check(n == QI.MAX_LIGHTS and real.size() == QI.MAX_LIGHTS, "22:00: %d real lights (the budget)" % real.size())
	var all_night := true
	for l in real:
		all_night = all_night and (l as Light3D).position.x >= 9.9
	check(all_night, "22:00: the real lights are night lights only (no daylight fill)")
	var rest: Array = root.get_meta("rest")
	check(rest.size() == 4 and rest.all(func(l): return int(l["hours"]) == NIGHT), "22:00: the rest (volumes) are the 4 other night lights")
	# the hour changes to 12:00: re-picked, day fills only
	qi._loaded["proto"] = root
	qi._light_hour = 12
	qi._relight()
	real = _real(root)
	var all_day := real.size() == QI.MAX_LIGHTS
	for l in real:
		all_day = all_day and (l as Light3D).position.x < 9.9
	check(all_day, "12:00 after _relight: %d real lights, day fills only" % real.size())
	print("test_interior_light_hours: %d failures" % fails)
	quit(1 if fails > 0 else 0)
