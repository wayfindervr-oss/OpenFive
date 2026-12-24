extends SceneTree
## Release 0.1 (12-23): the interior light meter takes a nearly pure colour by its strongest channel, room light by luminance.
## Run: Godot --headless --path . --script res://scripts/tests/test_meter_colour.gd
const Env := preload("res://scripts/world/quest_environment.gd")
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	Env.OLD_METER_COLOUR = false
	check(is_equal_approx(Env.meter_level(Vector3.ONE), 1.0), "white: its luminance")
	var hall := Vector3(0.216, 0.177, 0.090)   # Franklin's hall, the room the meter was fitted on
	check(is_equal_approx(Env.meter_level(hall), hall.dot(Vector3(0.2126, 0.7152, 0.0722))), "Franklin's hall: its luminance, as fitted")
	check(Env.meter_level(Vector3(1, 0.004, 0)) > 0.99, "red emergency light: its red")
	check(Env.meter_level(Vector3.ZERO) == 0.0, "no light: 0")
	Env.OLD_METER_COLOUR = true
	check(is_equal_approx(Env.meter_level(Vector3(1, 0, 0)), 0.2126), "QC_OLD_METER_COLOUR=1: luminance")
	print("test_meter_colour: ", "PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(1 if fails > 0 else 0)
