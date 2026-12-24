extends SceneTree
## The head lamps' light on the road (vehicles round 10-26, user's night headset run: the light "looked like it was
## coming from the ground at the bottom of the car"). Headless, no rendering:
##  * beam: the lamp field's light model (VehicleLightField.lamp_light, the shader's gta_vl_one line for line) on a flat
##    road ahead of a lamp 0.65 m up, for every projector texture's beam fit (gamedata/env/vehicle_lights.json), with
##    the projector's fall below the axis (beam "lobe") and without: where the road is brightest, and the light right
##    ahead of the bumper against the light 10 m out;
##  * origin: every exported car / bike / quad's head lamp (VehicleHeadlight._build) sits at its headlight bones
##    (the mean of headlight_l / headlight_r, 0.1 m ahead), at the lamps' height above the road (0.3-2.5 m: the
##    forklift's are 2.2 m up; not the hull bottom or the model origin), its axis level forward with the car.headlights.angle dip (down).
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_headlight_field.gd
## QC_TEST_ONLY=tailgater,bati limits the origin check's models.

const VehicleHeadlight := preload("res://scripts/vehicles/vehicle_headlight.gd")
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_beam()
	await _origins()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## Road light at distance r ahead of the lamp (the lamp at height h, the beam dipped `dip` deg).
static func road_light(h: float, r: float, beam: Dictionary, lobe: float, head: Dictionary) -> float:
	var dip := deg_to_rad(VehicleHeadlight.DIP_DEG)
	var dir := Vector3(0.0, -sin(dip), -cos(dip))
	var outer := clampf(float(beam.get("outer", 53.0)) * clampf(float(head.get("outerConeAngle", 60.0)), 1.0, 89.0) / 60.0, 1.0, 89.0)
	var rng := float(head.get("falloffMax", 35.0)) * VehicleHeadlight.PLAYER_DIST * VehicleHeadlight.FIELD_REACH_K
	var k := float(head.get("falloffExponent", 16.0)) * VehicleHeadlight.FIELD_FALLOFF_K
	var L := VehicleLightField.lamp_projection(Vector3(0, h, 0), dir, Color(1, 1, 1), rng, cos(deg_to_rad(outer)), 1.0,
		maxf(float(beam.get("p", 3.0)), 0.05), k, tan(deg_to_rad(VehicleHeadlight.CUTOFF_DEG)), lobe)
	return VehicleLightField.lamp_light(L, Vector3(0, 0, -r), Vector3.UP).x

func _beam() -> void:
	var path := VehicleHeadlight.LIGHTS_JSON
	if not FileAccess.file_exists(path):
		print("skip  beam (gamedata/env/vehicle_lights.json not exported)")
		return
	var head := VehicleHeadlight.head_light("")
	var beams: Dictionary = (JSON.parse_string(FileAccess.get_file_as_string(path)) as Dictionary).get("beams", {})
	var rs: Array[float] = [0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 4.0, 6.0, 8.0, 10.0, 15.0, 20.0, 30.0, 40.0]
	for n in beams:
		var b: Dictionary = beams[n]
		if not str(n).begins_with("vehiclelight_car"):
			continue
		var lobe := float(b.get("lobe", 0.0))
		var line := PackedStringArray()
		var peak := [0.0, 0.0, 0.0, 0.0]   # r, value with lobe; r, value without
		for r in rs:
			var a := road_light(0.65, r, b, lobe, head)
			var o := road_light(0.65, r, b, 0.0, head)
			if a > peak[1]:
				peak[0] = r
				peak[1] = a
			if o > peak[3]:
				peak[2] = r
				peak[3] = o
			line.append("%.0f:%.3f/%.3f" % [r * 10.0, a, o])
		var near := road_light(0.65, 1.0, b, lobe, head) / maxf(road_light(0.65, 10.0, b, lobe, head), 1e-9)
		var near0 := road_light(0.65, 1.0, b, 0.0, head) / maxf(road_light(0.65, 10.0, b, 0.0, head), 1e-9)
		print("  %s lobe %.1f: brightest at %.1f m (without the lobe %.1f m); 1 m / 10 m %.2f (without %.2f)" % [n, lobe,
			peak[0], peak[2], near, near0])
		print("    r(dm):with/without ", " ".join(line))
		if lobe > 1.0:
			check(near < near0, "%s: the projector's fall below the axis dims the road right ahead of the bumper" % n)
		check(road_light(0.65, 0.25, b, lobe, head) < peak[1], "%s: the road under the bumper is not the beam's brightest" % n)

func _origins() -> void:
	var f := FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ)
	if f == null:
		print("skip  origins (gamedata/vehicles not exported)")
		return
	var models: Dictionary = JSON.parse_string(f.get_as_text())
	var only: PackedStringArray = OS.get_environment("QC_TEST_ONLY").split(",") if OS.has_environment("QC_TEST_ONLY") else PackedStringArray()
	var n_ok := 0
	var n_all := 0
	var no_bones: Array[String] = []
	for m in models:
		if not only.is_empty() and not (m in only):
			continue
		if str(models[m].get("type", "")) not in ["VEHICLE_TYPE_CAR", "VEHICLE_TYPE_BIKE", "VEHICLE_TYPE_QUADBIKE"]:
			continue
		var v := GtaVehicle.new()
		root.add_child(v)
		if not v.spawn(m):
			v.queue_free()
			continue
		v.freeze = true
		n_all += 1
		var mid := Vector3.ZERO
		var nb := 0
		for b in ["headlight_l", "headlight_r"]:
			if v.model.bone_index(b) >= 0:
				mid += v.model.bone_position(b)
				nb += 1
		if nb == 0:
			no_bones.append(m)
			v.queue_free()
			await process_frame
			continue
		mid /= float(nb)
		var hl := VehicleHeadlight.new()
		hl._build(v)
		var ground := INF
		for w in v.wheels:
			ground = minf(ground, float((w["pos"] as Vector3).y) + float(w["rest"]) - float(w["radius"]))
		var o := hl.spot.transform.origin
		var ax := -hl.spot.transform.basis.z
		var h := o.y - ground
		var dip := rad_to_deg(asin(clampf(-ax.y, -1.0, 1.0)))
		var good := o.distance_to(mid + Vector3(0, 0, -0.1)) < 0.02 and h > 0.3 and h < 2.5 and dip > 0.0 and dip < 2.0 and ax.z < -0.99
		if good:
			n_ok += 1
		else:
			printerr("  %s: lamp at %s (bones' mid %s), %.2f m above the road, axis %s (dip %.2f deg)" % [m, o, mid, h, ax, dip])
		v.queue_free()
		await process_frame
	print("  head lamps at their bones, at lamp height, dipped forward: %d of %d (%d without headlight bones: %s)" % [
		n_ok, n_all - no_bones.size(), no_bones.size(), ", ".join(no_bones)])
	check(n_ok == n_all - no_bones.size(), "every head lamp's origin is its headlight bones")
