extends RefCounted
## Boats round 11-04 (the user: "nobody drives them"): the driver seated in an ambient boat (AmbientAirSea's scenario
## boats; before, every one sailed empty).
## * Who: the boat's own driver from vehicles.meta `drivers` (seashark and dinghy: a_m_y_jetski_01; predator:
##   s_m_y_uscg_01), when that ped is exported (ScriptPed, gamedata/peds/<model>); otherwise, and for the boats with
##   none (jetmax, suntrap, tropic, squalo, marquis), a ped of the area's popgroups, as the traffic's drivers
##   (PedPopulation.acquire_driver: the zone schedule's ped choices).
## * Pose: the seat's own sitting clip (VehicleDriver.driver_seat_dict / seat_clip_name: the jet ski's
##   veh@boat@jetski@front@base sit_idle, the speedboats' veh@boat@speed@fds@base sit_idle ...), the ped root on the
##   seat bone, as the traffic's drivers sit.
## * When: within DRIVER_RANGE of the camera (the traffic's SEATED_RANGE for an open seat: a boat's driver is always in
##   sight), released past it x 1.2, when the boat goes, or when the player takes the boat (the game's jet ski and dinghy
##   layouts carry DisableJackingAndBusting; here the driver is simply gone: INFERRED, the jack from a boat is not
##   done).
## QC_BOAT_DRIVERS=0: none (as before).

const DRIVER_RANGE := 320.0

static func enabled() -> bool:
	return OS.get_environment("QC_BOAT_DRIVERS") != "0"

## The vehicle's own driver model ("" none): vehicles.meta drivers[0].driverName, lower case.
static func own_driver(car: GtaVehicle) -> String:
	var dl: Variant = (car.model.manifest.get("vehicle", {}) as Dictionary).get("drivers", [])
	if dl is Array and not (dl as Array).is_empty() and (dl as Array)[0] is Dictionary:
		return str(((dl as Array)[0] as Dictionary).get("driverName", "")).to_lower()
	return ""

## Keeps `car`'s driver per the distance `d` to the camera; `peds` the PedPopulation (or null). Returns the driver.
static func update(car: GtaVehicle, d: float, peds: Node) -> Node3D:
	if not enabled() or car == null or car.model == null:
		return null
	var drv: Node3D = car.get_meta("boat_driver") if car.has_meta("boat_driver") else null
	if drv != null and not is_instance_valid(drv):
		car.remove_meta("boat_driver")
		drv = null
	if drv != null:
		if d > DRIVER_RANGE * 1.2:
			release(car, peds)
			return null
		if drv is ScriptPed and not drv.has_meta("posed"):
			_pose(car, drv)
		return drv
	if d > DRIVER_RANGE:
		return null
	var dict := VehicleDriver.driver_seat_dict(car)
	var clip := VehicleDriver.seat_clip_name(dict)
	var own := own_driver(car)
	if own != "" and ScriptPed.exists(own):
		# streamed: its textures and parts off the main thread first (ScriptPed.prefetch), its seat clips requested
		ClipDicts.request(dict)
		if not ScriptPed.prefetch(own) or not ClipDicts.ready(dict):
			return null
		if not FrameProbe.claim_heavy():
			return null
		var sp := ScriptPed.new()
		if not sp.setup(own):
			return null
		sp.name = "BoatDriver"
		car.add_child(sp)
		sp.set_meta("boat_dict", dict)
		sp.set_meta("boat_clip", clip)
		car.set_meta("boat_driver", sp)
		_seat(car, sp, sp.root_height)
		_pose(car, sp)
		return sp
	if peds != null and peds.has_method("acquire_driver"):
		var p: Node3D = peds.call("acquire_driver", dict, clip)
		if p == null:
			return null
		p.reparent(car)
		car.set_meta("boat_driver", p)
		_seat(car, p, float(p.get("root_height")))
		return p
	return null

static func _seat(car: GtaVehicle, p: Node3D, root_h: float) -> void:
	var bone := "seat_dside_f" if car.model.bone_index("seat_dside_f") >= 0 else "seat_f"
	p.transform = Transform3D(Basis(), car.model.bone_position(bone) - Vector3(0, root_h, 0))

static func _pose(_car: GtaVehicle, sp: Node3D) -> void:
	var s := sp as ScriptPed
	# (the clip plays through once and holds its last frame: the seated idle; the shared clip is not changed)
	if s.pose_clip(str(sp.get_meta("boat_dict")), str(sp.get_meta("boat_clip")), 0.0):
		sp.set_meta("posed", true)

## The driver out of `car` (back to the ped pool, or freed).
static func release(car: GtaVehicle, peds: Node) -> void:
	if car == null or not car.has_meta("boat_driver"):
		return
	var drv: Node3D = car.get_meta("boat_driver")
	car.remove_meta("boat_driver")
	if drv == null or not is_instance_valid(drv):
		return
	if drv is ScriptPed:
		drv.queue_free()
	elif peds != null and peds.has_method("release_driver"):
		peds.call("release_driver", drv)
	else:
		drv.queue_free()
