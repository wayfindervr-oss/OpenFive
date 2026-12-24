extends RefCounted
## Where a seated ped sits and how: the vehicle's seat bone (gamedata/vehicles/<model>/vehicle.json
## "seats", vehicle-local Godot space) and the layout seat's sitting clip (gamedata/ai/seat_clips.json,
## converter gta5/seatclips.py: vehiclelayouts.meta -> clip set -> dictionary, clip "sit").
## Script seat indices are the game's: -1 driver, 0 front passenger, 1 / 2 rear left / right; the layout
## lists seats in that order from 0.

const DATA := "res://gamedata/ai/seat_clips.json"
const SIT := "sit"
## seat bones per layout seat, in order (the first one the model has wins)
const BONES := [["seat_dside_f", "seat_f"], ["seat_pside_f", "seat_r"], ["seat_dside_r", "seat_dside_r1"],
	["seat_pside_r", "seat_pside_r1"], ["seat_dside_r1", "seat_dside_r2"], ["seat_pside_r1", "seat_pside_r2"]]

static var _data: Dictionary = {}
static var _loaded := false
static var _manifests := {}

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	if FileAccess.file_exists(DATA):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(DATA))
		if d is Dictionary:
			_data = d

static func _seats_of(model: String) -> Dictionary:
	if not _manifests.has(model):
		var s := {}
		var p := "res://gamedata/vehicles/%s/vehicle.json" % model
		if FileAccess.file_exists(p):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
			if d is Dictionary:
				s = d.get("seats", {})
		_manifests[model] = s
	return _manifests[model]

## {"bone": vehicle-local position (Godot), "dict": clip dictionary, "clip": "sit"}; {} when unknown.
static func seat(model: String, seat_index: int) -> Dictionary:
	_ensure()
	var i := seat_index + 1
	if i < 0 or i >= BONES.size():
		return {}
	var bones := _seats_of(model)
	var pos = null
	for b in BONES[i]:
		if bones.has(b):
			var a: Array = bones[b]
			pos = Vector3(float(a[0]), float(a[1]), float(a[2]))
			break
	if pos == null:
		return {}
	var out := {"bone": pos, "dict": "", "clip": SIT}
	var lay: String = _data.get("models", {}).get(model, "")
	for s in _data.get("layouts", {}).get(lay, []):
		if int(s.get("seat", -9)) == i:
			out["dict"] = str(s.get("dict", ""))
	return out
