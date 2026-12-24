extends SceneTree
## Headset round 11-02: boats stay upright and right themselves (the Marquis capsized turning out of the docks, its
## 19.7 m mast in the water). Headless, on the open sea (sea level 0, no world): per boat (QC_TEST_MODEL, default
## marquis, jetmax, dinghy, tropic):
##   * at rest: level, at its rest height (VehicleDynamics.float_origin_above_water);
##   * full throttle 8 s, then full rudder 15 s: the heel stays under MAX_TURN_HEEL;
##   * laid on its side (100 deg) and capsized (170 deg): back upright within RIGHT_S.
## Prints the measures. Run: Godot --headless --path . --script res://scripts/tests/test_boat_stability.gd

const MAX_TURN_HEEL := 35.0
const RIGHT_S := 15.0
var fails := 0
var GV: GDScript

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _seconds(s: float) -> void:
	for i in int(s * Engine.physics_ticks_per_second):
		await physics_frame

func _heel(b) -> float:
	return rad_to_deg(acos(clampf(b.global_basis.y.dot(Vector3.UP), -1.0, 1.0)))

func _spawn(m: String, x: float, roll_deg: float):
	var b = GV.new()
	root.add_child(b)
	b.spawn(m)
	var y: float = VehicleDynamics.float_origin_above_water(b)
	b.global_transform = Transform3D(Basis(Vector3.FORWARD, deg_to_rad(roll_deg)), Vector3(x, y if roll_deg == 0.0 else 0.5, 0))
	b.engine_on = true
	return b

func _run() -> void:
	var models: PackedStringArray = OS.get_environment("QC_TEST_MODEL").split(",") if OS.has_environment("QC_TEST_MODEL") else PackedStringArray(["marquis", "jetmax", "dinghy", "tropic"])
	if not FileAccess.file_exists("res://gamedata/vehicles/marquis/vehicle.json"):
		print("skip  (gamedata vehicles not exported)")
		quit(0)
		return
	GV = load("res://scripts/vehicles/gta_vehicle.gd")
	var x := 0.0
	for m in models:
		var b = _spawn(m, x, 0.0)
		var rest_y: float = b.global_position.y
		await _seconds(4.0)
		var drift: float = b.global_position.y - rest_y
		var tilt := _heel(b)
		check(absf(drift) < 0.3 and tilt < 4.0, "%s at rest: level at its rest height (%+.2f m, %.1f deg)" % [m, drift, tilt])
		b.throttle = 1.0
		await _seconds(8.0)
		var v: float = b.speed
		b.steer = 1.0
		var max_heel := 0.0
		for i in 60:
			await _seconds(0.25)
			max_heel = maxf(max_heel, _heel(b))
		b.throttle = 0.0
		b.steer = 0.0
		print("     %s: %.1f m/s, full rudder 15 s: max heel %.1f deg" % [m, v, max_heel])
		check(max_heel < MAX_TURN_HEEL, "%s: full rudder at speed does not capsize it (max heel %.1f deg)" % [m, max_heel])
		b.queue_free()
		x += 80.0
		for roll in [100.0, 170.0]:
			var c = _spawn(m, x, roll)
			var t := 0.0
			while t < RIGHT_S and _heel(c) > 20.0:
				await _seconds(0.25)
				t += 0.25
			await _seconds(8.0)
			print("     %s laid at %.0f deg: heel %.1f deg after %.1f s (+8 s)" % [m, roll, _heel(c), t])
			check(t < RIGHT_S and _heel(c) < 8.0, "%s laid at %.0f deg: rights itself within %.0f s and settles level (%.1f deg, %.1f s)" % [m, roll, RIGHT_S, _heel(c), t])
			c.queue_free()
			x += 80.0
	await _board_from_water()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## The player's swim as VehicleDriver reads it (active, the surface height).
class FakeSwim:
	var water_y := 0.0
	var on := true
	func active() -> bool:
		return on

## A swimmer beside the Marquis' hull (rig origin 1.5 m under the surface, as PlayerSwim holds it) finds the boat to
## board; the same rig standing on a floor that low (not swimming) does not.
func _board_from_water() -> void:
	var b = _spawn("marquis", 2000.0, 0.0)
	await _seconds(2.0)
	var rig := CharacterBody3D.new()
	rig.set_script(load("res://scripts/tests/_rig_stub.gd"))
	var cam := Camera3D.new()
	rig.add_child(cam)
	rig.set_meta("head", cam)
	root.add_child(rig)
	var sw := FakeSwim.new()
	rig.set_meta("swim_obj", sw)
	var d := VehicleDriver.new()
	d.player = rig
	root.add_child(d)
	var pts: Array = VehicleDriver.entry_points(b)
	var q: Vector3 = pts[pts.size() - 1]
	rig.global_position = Vector3(q.x, -1.5, q.z)
	var swimmer := SwimRig.new()
	swimmer.swim = sw
	root.add_child(swimmer)
	swimmer.global_position = rig.global_position
	d.player = swimmer
	var found_swim: bool = d.nearest_enterable() == b
	sw.on = false
	var found_dry: bool = d.nearest_enterable() == b
	print("     marquis from the water: entry point %.2f m over the surface; found swimming %s, not swimming %s" % [q.y, found_swim, found_dry])
	check(found_swim, "a swimmer beside the Marquis can board it (entry %.2f m over the surface)" % q.y)
	check(not found_dry, "not swimming, the same spot 1.5 m under the deck is out of reach")
	d.queue_free()
	rig.queue_free()
	swimmer.queue_free()
	b.queue_free()

class SwimRig extends CharacterBody3D:
	signal interacted
	var seated := false
	var head: Camera3D = null
	var swim = null
