class_name PoliceTyres
extends Node3D
## Police round 2 (11-05): a unit car's tyre squeal while it is driven by the physics (child of the car). The unit
## cars are not traffic children, so GtaAudio gives them no GtaVehicleSfx (NPC engines go only to the traffic's
## cars); this plays the same two loops the player's car has: the surface's CollisionMaterialSettings main skid and
## side skid (GtaSurfaces under the car), their levels from PoliceApproach.skid_levels. Gone with the car; silent
## while it is frozen (on the rails or parked).

const Voice := preload("res://scripts/audio/sound_voice.gd")
const Surfaces := preload("res://scripts/audio/surfaces.gd")
const MAT_TICK := 0.15
const UNIT_SIZE := 6.0   ## INFERRED: as the player car's loops (3 m) carried further: heard from the kerb

var car: GtaVehicle
var _sounds: Dictionary = {}
var _mat: Dictionary = Surfaces.material(0)   ## (until a row is known: the default material)
var _mat_row := -2
var _mat_t := 0.0
var _loops: Dictionary = {}
var _rng := RandomNumberGenerator.new()
var _v_prev := 0.0
var _decel := 0.0
var _slip := 0.0
const SLIP_TAU := 0.25   ## INFERRED: s
var level := Vector2.ZERO   ## the last levels (main, side): for the capture's log

static func fit(p_car: GtaVehicle) -> PoliceTyres:
	if p_car == null or p_car.get_node_or_null("PoliceTyres") != null:
		return null
	var t := PoliceTyres.new()
	t.name = "PoliceTyres"
	t.car = p_car
	p_car.add_child(t)
	return t

func _ready() -> void:
	_rng.randomize()
	_sounds = Voice.table("world_sounds.json")

func _process(delta: float) -> void:
	if car == null or not is_instance_valid(car) or car.freeze:
		_stop_all()
		return
	var v := absf(car.speed)
	if delta > 0.0:
		_decel = lerpf(_decel, (_v_prev - v) / delta, clampf(delta * 10.0, 0.0, 1.0))
	_v_prev = v
	var contact := false
	var slip := 0.0
	for w in car.wheels:
		if bool(w.get("contact", false)):
			contact = true
			slip = maxf(slip, float(w.get("slip", 0.0)))
	var side := absf(car.linear_velocity.dot(car.global_basis.x))
	# (low-passed: the wheels' slip spikes for a frame or two over a bump or a seam at speed)
	_slip = lerpf(_slip, slip if contact else 0.0, clampf(delta / SLIP_TAU, 0.0, 1.0))
	level = PoliceApproach.skid_levels(_slip, side, _decel, car.brake, v, car.handbrake) if contact else Vector2.ZERO
	_mat_t -= delta
	if _mat_t <= 0.0:
		_mat_t = MAT_TICK
		var p := car.global_position
		var row := Surfaces.row_near(Vector3(p.x, -p.z, p.y))   # (row_near: not the footsteps' last good answer)
		if row >= 0 and row != _mat_row:
			_mat_row = row
			_mat = Surfaces.material(row)
	_loop("skid", str(_mat.get("skid", "")), level.x)
	_loop("side_skid", str(_mat.get("side_skid", "")), level.y)

func _loop(role: String, h: String, gain: float) -> void:
	var l: Dictionary = _loops.get(role, {})
	if gain <= 0.002 or h.is_empty():
		if not l.is_empty():
			Voice.stop(l["players"])
			_loops.erase(role)
		return
	if l.is_empty() or l["hash"] != h:
		if not l.is_empty():
			Voice.stop(l["players"])
		var ps: Array = Voice.play(_sounds, h, self, self, true, -80.0, UNIT_SIZE, _rng)
		# (the synth layers read game variables we do not drive: the recorded layers only, as GtaVehicleSfx)
		for p in ps.duplicate():
			if p.get_meta("synth", false):
				ps.erase(p)
				p.queue_free()
		l = {"hash": h, "players": ps}
		_loops[role] = l
	Voice.drive(l["players"], gain, 1.0)

func _stop_all() -> void:
	for role in _loops.keys():
		Voice.stop(_loops[role]["players"])
	_loops.clear()
	level = Vector2.ZERO

func _exit_tree() -> void:
	_stop_all()
