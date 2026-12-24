extends RefCounted
## Missions round 23: the rooms of interiors the missions test the player against that the world pack does not carry
## (gamedata/script_brains/mission_interiors.json, converter/mission_interiors.py: each MLO's placements and its rooms'
## boxes in the interior's frame). lester1 compares GET_INTERIOR_FROM_ENTITY(player) with Lifeinvader's office
## (v_faceoffice, placed by the facelobby IPL): inside too early the cover is blown, outside later the mission fails. A
## point is in such an interior when it lies in one of its rooms (not the limbo room 0), the box tested in the
## placement's frame (the MLO instance's rotation applies as stored: converter/interiors.py).

const PATH := "res://gamedata/script_brains/mission_interiors.json"
const SLACK := 0.2   ## metres around a room box (a ped's root on the floor)

static var _doc = null

static func entries() -> Dictionary:
	if _doc == null:
		_doc = {}
		if FileAccess.file_exists(PATH):
			var d = JSON.parse_string(FileAccess.get_file_as_string(PATH))
			if d is Dictionary:
				_doc = d.get("interiors", {})
	return _doc

## For tests: the index from a dictionary ({name: {rooms, placements}}).
static func set_entries(d: Dictionary) -> void:
	_doc = d

static func has(name: String) -> bool:
	return entries().has(name.to_lower())

## The placement of `name` nearest a GTA point (its position), or Vector3.INF.
static func placement_near(name: String, at: Vector3) -> Vector3:
	var best := Vector3.INF
	for p in entries().get(name.to_lower(), {}).get("placements", []):
		var pos := Vector3(p["pos"][0], p["pos"][1], p["pos"][2])
		if best == Vector3.INF or pos.distance_to(at) < best.distance_to(at):
			best = pos
	return best

## The mission interior a GTA point is inside: [name, placement position], [] when none.
static func at(p: Vector3) -> Array:
	var all := entries()
	for nm in all:
		var e: Dictionary = all[nm]
		for pl in e.get("placements", []):
			var pos := Vector3(pl["pos"][0], pl["pos"][1], pl["pos"][2])
			if pos.distance_to(p) > 150.0:
				continue
			var r: Array = pl["rot"]
			var q := Quaternion(float(r[0]), float(r[1]), float(r[2]), float(r[3])).normalized()
			var lp: Vector3 = q.inverse() * (p - pos)
			for room in e.get("rooms", []):
				if bool(room.get("limbo", false)):
					continue
				var a: Array = room["bb_min"]
				var b: Array = room["bb_max"]
				if lp.x >= float(a[0]) - SLACK and lp.x <= float(b[0]) + SLACK and lp.y >= float(a[1]) - SLACK \
						and lp.y <= float(b[1]) + SLACK and lp.z >= float(a[2]) - SLACK and lp.z <= float(b[2]) + SLACK:
					return [String(nm), pos]
	return []
