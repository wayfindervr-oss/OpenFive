extends Node
## 11-07 playtest fixes, synthetic (no game data): the wheel spray's frame (VehicleWheelFx.fx_basis) and the window
## zone's reach along a bullet (VehicleHits.glass_limit). Run by test_playtest_1107.gd.

const WFX := preload("res://scripts/vehicles/vehicle_wheel_fx.gd")
const GODOT := Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))   ## PtfxInstance.GODOT: GTA -> Godot
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

## The direction the effect throws along (its GTA +Y) in Godot world, for a Godot effect basis.
static func throw_dir(b: Basis) -> Vector3:
	return (b * (GODOT * Vector3(0, 1, 0))).normalized()

func run() -> int:
	var car := Basis.IDENTITY   # Godot: -Z ahead, +Y up
	var w := {"normal": Vector3.UP, "steer": 0.0}
	var ahead := Vector3(0, 0, -1)
	var d_fwd := throw_dir(WFX.fx_basis(car, w, 1.0))
	check(d_fwd.dot(ahead) < -0.99, "driving ahead: the spray goes out behind the wheel (%s)" % d_fwd)
	var d_rev := throw_dir(WFX.fx_basis(car, w, -1.0))
	check(d_rev.dot(ahead) > 0.99, "reversing: the spray goes out ahead of the wheel (%s)" % d_rev)
	check(throw_dir(car).dot(ahead) > 0.99, "the old frame (the car's basis) threw ahead: the 11-07 bug")
	var b := WFX.fx_basis(car, w, 1.0)
	check(b.y.distance_to(Vector3.UP) < 1e-4 and absf(b.determinant() - 1.0) < 1e-4, "the frame is upright and right-handed")
	var turned := Basis(Vector3.UP, 0.6)
	var d_t := throw_dir(WFX.fx_basis(turned, w, 1.0))
	check(d_t.dot(turned * ahead) < -0.99, "a turned car: behind it (%s)" % d_t)
	var ws := {"normal": Vector3.UP, "steer": 0.4}
	var d_s := throw_dir(WFX.fx_basis(car, ws, 1.0))
	var wheel_ahead := ahead.rotated(Vector3.UP, -0.4)
	check(d_s.dot(wheel_ahead) < -0.99, "a steered wheel: behind the wheel's heading (%s)" % d_s)
	var slope := {"normal": Vector3(0, 1, 1).normalized(), "steer": 0.0}
	var bs := WFX.fx_basis(car, slope, 1.0)
	check(bs.y.distance_to(Vector3(0, 1, 1).normalized()) < 1e-4 and absf(throw_dir(bs).dot(bs.y)) < 1e-4,
		"on a slope: up along the road's normal, the throw along the road")
	# the window's reach
	var VH: GDScript = load("res://scripts/combat/vehicle_hits.gd")
	check(is_equal_approx(VH.glass_limit(5.0, 5.35, false), 5.0 + VH.GLASS_SLACK),
		"a window takes the bullet up to GLASS_SLACK behind the hull hit (%.2f)" % VH.glass_limit(5.0, 5.35, false))
	check(VH.GLASS_SLACK >= 0.65, "GLASS_SLACK covers the taxi's 0.6 m hull stand-off at the windscreen's foot")
	check(is_equal_approx(VH.glass_limit(5.0, 5.2, true), 5.2), "a tyre already nearer keeps the bullet")
	# the pane: a windscreen box from its foot (y 0.8, z -1.0) to its top (y 1.2, z -0.4); a level shot from ahead at
	# y 1.0 meets the glass half way (z -0.7), 0.3 m behind the box's front face (z -1.0)
	var wsb := AABB(Vector3(-0.7, 0.8, -1.0), Vector3(1.4, 0.4, 0.6))
	var ph: Dictionary = VH.pane_hit(Vector3(0, 1.0, -6.0), Vector3(0, 0, 1), wsb, "windscreen")
	check(not ph.is_empty() and absf(float(ph["t"]) - 5.3) < 1e-3, "a windscreen shot meets the pane (t %s, 5.3), not the box face (5.0)" % ph.get("t"))
	check(not ph.is_empty() and (ph["normal"] as Vector3).z < 0.0 and (ph["normal"] as Vector3).y > 0.0,
		"its normal faces the shooter, up and ahead (%s)" % ph.get("normal"))
	var rear: Dictionary = VH.pane_hit(Vector3(0, 1.0, 6.0), Vector3(0, 0, -1), AABB(Vector3(-0.7, 0.8, 0.4), Vector3(1.4, 0.4, 0.6)), "windscreen_r")
	check(not rear.is_empty() and absf(float(rear["t"]) - 5.3) < 1e-3, "a rear windscreen's foot is at its back (t %s)" % rear.get("t"))
	var side: Dictionary = VH.pane_hit(Vector3(-5, 1.0, 0.0), Vector3(1, 0, 0), AABB(Vector3(-0.85, 0.8, -0.5), Vector3(0.06, 0.4, 1.0)), "window_lf")
	check(not side.is_empty() and absf(float(side["t"]) - 4.18) < 1e-3, "a side window: its mid plane (t %s)" % side.get("t"))
	check(VH.pane_hit(Vector3(0, 3.0, -6.0), Vector3(0, 0, 1), wsb, "windscreen").is_empty(), "a ray over the box: no pane")
	return fails
