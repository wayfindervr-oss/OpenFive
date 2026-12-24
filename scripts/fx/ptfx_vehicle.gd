class_name PtfxVehicle
extends Node
## A vehicle's particle effects from vfxvehicleinfo.ymt (gamedata/ptfx/vehicle_fx.json, converter
## gta5/ptfx_world.py): the looped exhaust on every exhaust bone (exhaust, exhaust_2 ..) while the
## engine runs, within exhaustPtFxRange of the camera and below exhaustPtFxCutOffSpeed, scaled by
## exhaustPtFxScale, with the effect's evolutions driven by the vehicle:
## * speed: |forward speed| between exhaustPtFxSpeedEvoMin..Max (m/s);
## * throttle: the throttle input; with exhaustPtFxThrottleEvoOnGearChange a gear change also kicks it
##   to 1 for GEAR_KICK s (INFERRED from the flag's name: the puff on a shift);
## * damage: engine damage, 1 - engine health / 1000 (INFERRED scale; the game's engine health is 1000
##   new, 0 dead);
## * temp: 0 (gap: engine temperature is not simulated; exhaustPtFxTempEvoMin / Max are exported).
## The "lod" evolution comes from the camera distance as for every effect (ptfx_instance.gd).
##
##   PtfxVehicle.attach(vehicle)   # once the vehicle is spawned and in the tree (GtaVehicle)

const GEAR_KICK := 0.35
const BONES := ["exhaust", "exhaust_2", "exhaust_3", "exhaust_4", "exhaust_5", "exhaust_6", "exhaust_7",
	"exhaust_8", "exhaust_9", "exhaust_10", "exhaust_11", "exhaust_12", "exhaust_13", "exhaust_14",
	"exhaust_15", "exhaust_16"]

static var _table: Dictionary = {}
static var _loaded := false

var vehicle: Node3D                  ## GtaVehicle
var info: Dictionary = {}
var handles: Array[int] = []
var _offsets: Array[Transform3D] = []
var _kick := 0.0
var _check := 0.0

## The vfxvehicleinfo record of a vfxInfoName ({} when unknown): by name, else by its hash.
static func info_for(name: String) -> Dictionary:
	if not _loaded:
		_loaded = true
		var p := "res://gamedata/ptfx/vehicle_fx.json"
		if FileAccess.file_exists(p):
			var d = JSON.parse_string(FileAccess.get_file_as_string(p))
			if d is Dictionary:
				_table = d.get("infos", {})
	if _table.has(name):
		return _table[name]
	for h in [joaat(name.to_lower()), joaat(name)]:
		var k := "0x%08X" % h
		if _table.has(k):
			return _table[k]
	return {}

## Jenkins one-at-a-time (the game's string hash).
static func joaat(s: String) -> int:
	var h := 0
	for b in s.to_utf8_buffer():
		h = (h + b) & 0xFFFFFFFF
		h = (h + (h << 10)) & 0xFFFFFFFF
		h ^= h >> 6
	h = (h + (h << 3)) & 0xFFFFFFFF
	h ^= h >> 11
	h = (h + (h << 15)) & 0xFFFFFFFF
	return h

static func attach(v: Node3D) -> PtfxVehicle:
	var model = v.get("model")
	if model == null:
		return null
	var man: Dictionary = model.get("manifest") if model.get("manifest") is Dictionary else {}
	var vi := String((man.get("vehicle", {}) as Dictionary).get("vfxInfoName", man.get("vfxInfoName", "VFXVEHICLEINFO_CAR_GENERIC")))
	var inf := info_for(vi)
	if inf.is_empty():
		return null
	var n := PtfxVehicle.new()
	n.name = "PtfxVehicle"
	n.vehicle = v
	n.info = inf
	v.add_child(n)
	if v.has_signal("gear_changed"):
		v.connect("gear_changed", n._on_gear)
	return n

func _ready() -> void:
	var model = vehicle.get("model")
	var sk: Skeleton3D = model.get("skeleton") if model != null else null
	if sk == null:
		return
	for b in BONES:
		var i := sk.find_bone(b)
		if i < 0:
			continue
		# the bone's rest in the model node's frame (the effect follows the model)
		var rel: Transform3D = (model as Node3D).global_transform.affine_inverse() * sk.global_transform * sk.get_bone_global_rest(i)
		_offsets.append(rel)

func _on_gear(_g: int) -> void:
	if bool(info.get("exhaustPtFxThrottleEvoOnGearChange", false)):
		_kick = GEAR_KICK

func _exit_tree() -> void:
	_stop()

## Frontload round: a pooled car (TrafficPopulation._dormant: hidden at y -1000, its processing disabled) stops its
## exhaust. Until now its looped effects kept running in the PtfxManager (stepped, culled, never seen) for the rest of
## the session: the 10-22 headset's root/PtfxManager subtree grew to 5-7 ms a frame by the 15th minute as the pool
## filled with cars pooled with their engine on. Woken again, the car starts its exhaust afresh (as a new car's).
func _notification(what: int) -> void:
	if what == NOTIFICATION_DISABLED and FrameProbe.frontload:
		_stop()

func _stop() -> void:
	if handles.is_empty():
		return
	var m := PtfxManager.of(self)
	for h in handles:
		m.stop(h)
	handles.clear()

func _want() -> bool:
	if not bool(info.get("exhaustPtFxEnabled", false)) or _offsets.is_empty():
		return false
	if vehicle.has_method("engine_running") and not vehicle.engine_running():
		return false
	var sp := absf(float(vehicle.get("speed")))
	if sp > float(info.get("exhaustPtFxCutOffSpeed", 1e9)):
		return false
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam != null and cam.global_position.distance_to(vehicle.global_position) > float(info.get("exhaustPtFxRange", 60.0)):
		return false
	return true

func _process(delta: float) -> void:
	_kick = maxf(0.0, _kick - delta)
	_check -= delta
	if _check <= 0.0:
		_check = 0.25
		var want := _want()
		if want and handles.is_empty():
			var m := PtfxManager.of(self)
			var model: Node3D = vehicle.get("model")
			var fx := String(info.get("exhaustPtFxName", ""))
			for o in _offsets:
				var h := m.start("core", fx, model.global_transform * o, float(info.get("exhaustPtFxScale", 1.0)), true, model, o)
				if h != 0:
					handles.append(h)
		elif not want:
			_stop()
	if handles.is_empty():
		return
	var lo := float(info.get("exhaustPtFxSpeedEvoMin", 0.0))
	var hi := float(info.get("exhaustPtFxSpeedEvoMax", 1.0))
	var sp := absf(float(vehicle.get("speed")))
	var evo := {
		"speed": clampf((sp - lo) / maxf(hi - lo, 0.001), 0.0, 1.0),
		"throttle": 1.0 if _kick > 0.0 else clampf(float(vehicle.get("throttle")), 0.0, 1.0),
		"damage": clampf(1.0 - float(vehicle.get("engine_health")) / 1000.0, 0.0, 1.0),
		"temp": 0.0,
	}
	var m := PtfxManager.of(self)
	for h in handles:
		for k in evo:
			m.set_evolution(h, k, evo[k])
