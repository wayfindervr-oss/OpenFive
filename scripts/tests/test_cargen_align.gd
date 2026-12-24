extends SceneTree
## Headset round 11-02: car generators with Align Left / Right put their car at that side of the road
## (PopData.kerb_offset; TrafficPopulation._spawn_parked). Needs gamedata/population (skips without it):
##   * the Legion Square generator the taxi came from (236.11, -973.02; flags 0x70000760: Align Right), between the
##     two lanes of a one-way road: moved ~3.3 m right, out of the lanes' centres;
##   * an Align Right kerb-side spot (251.07, -995.05; flags 3936) already within a car's half width of the edge: not moved;
##   * a point off the road (no lane between its edges): not moved.
## Run: Godot --headless --path . --script res://scripts/tests/test_cargen_align.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	var d := PopData.new()
	if not FileAccess.file_exists("res://gamedata/population/areas/legion.json") or not d.load_area("legion"):
		print("skip  (gamedata population not exported)")
		quit(0)
		return
	var half := 0.95
	var taxi := _find(d, 236.11, -973.02)
	var kerb := _find(d, 251.07, -995.05)
	check(not taxi.is_empty() and int(taxi["flags"]) & TrafficPopulation.CG_ALIGN_RIGHT != 0, "the taxi's generator: Align Right (flags %d)" % int(taxi.get("flags", 0)))
	var o1 := _off(d, taxi, half)
	print("     taxi generator: %.2f m right" % o1)
	check(o1 > 2.5 and o1 < 4.0, "between the lanes of a one-way road: to the right kerb (%.2f m)" % o1)
	var p1: Vector3 = taxi["pos"] + _right(taxi) * o1
	var near_centre := INF
	for li in d.lane_a.size():
		var q := Geometry3D.get_closest_point_to_segment(p1, d.lane_a[li], d.lane_b[li])
		if absf(q.y - p1.y) < 3.0:
			near_centre = minf(near_centre, Vector2(q.x - p1.x, q.z - p1.z).length())
	check(near_centre > 1.2, "the car no longer sits on a lane's centre (%.2f m from the nearest)" % near_centre)
	var o2 := _off(d, kerb, half)
	check(absf(o2) < 0.01, "a kerb-side Align Right spot stays (%.2f m)" % o2)
	var off_road := {"pos": PopData.gta(300.0, -900.0, 29.0), "yaw": 0.0}
	var o3 := d.kerb_offset(off_road["pos"], Basis.from_euler(Vector3(0, 0, 0)) * Vector3.FORWARD, true, half)
	print("     off the road (300, -900): %.2f m" % o3)
	# the area's aligned generators: how many move, how far
	var n := 0
	var moved := 0
	var mx := 0.0
	for c in d.parked:
		if int(c["flags"]) & (TrafficPopulation.CG_ALIGN_LEFT | TrafficPopulation.CG_ALIGN_RIGHT) == 0:
			continue
		n += 1
		var o := absf(_off(d, c, half))
		if o > 0.05:
			moved += 1
			mx = maxf(mx, o)
	print("     legion: %d aligned generators, %d moved (at most %.2f m)" % [n, moved, mx])
	check(mx < 6.0, "no aligned generator moves further than a lane's width (%.2f m)" % mx)
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _find(d: PopData, x: float, y: float) -> Dictionary:
	var p := PopData.gta(x, y, 29.89)
	for c in d.parked:
		if Vector2((c["pos"] as Vector3).x - p.x, (c["pos"] as Vector3).z - p.z).length() < 0.2:
			return c
	return {}

func _right(c: Dictionary) -> Vector3:
	return (Basis.from_euler(Vector3(0.0, float(c["yaw"]), 0.0)) * Vector3.FORWARD).cross(Vector3.UP).normalized()

func _off(d: PopData, c: Dictionary, half: float) -> float:
	if c.is_empty():
		return NAN
	var fwd := Basis.from_euler(Vector3(0.0, float(c["yaw"]), 0.0)) * Vector3.FORWARD
	return d.kerb_offset(c["pos"], fwd, int(c["flags"]) & TrafficPopulation.CG_ALIGN_RIGHT != 0, half)
