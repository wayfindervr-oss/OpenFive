class_name AnimalData
extends RefCounted
## The game's animal data (animals round 10-27; converter/animals.py -> gamedata/population):
##   animals.json         the animal scenario types (scenarios.meta: Models set, SpawnProbability, MaxNoInRange / Range,
##                        TimeTilPedLeaves, NextIdleTime, flags, conditions, base / enter / exit / idle clips), the
##                        popgroups' animal groups (Birds_* with their flags), each model's movement set, gaits, attack
##                        (results.meta AR_<x>_attack and its damages.meta damage), body capsule, relationship group,
##                        combat behaviour flags and decision maker, the decision makers' responses (events.meta), and
##                        the models' outfits and clips (merged into the population document: PopData._add_animals)
##   animal_points.json   the island's land animal scenario points on a 200 m grid, read on a worker (warm)
## Coordinates in the points are GTA's (x, y, z); Godot = (x, z, -y).

const ROOT := "res://gamedata/population"
const META := ROOT + "/animals.json"
## (measurement / tests) QC_ANIMAL_POINTS=<path>: the points from another export (vehicles and wildlife round 10-31: the
## base regions' points written beside the pack before it is rebuilt)
## (a function, not a static var: a headless --script test compiles this before the Game autoload exists and skips
## the static initialisers)
const POINTS := ROOT + "/animal_points.json"

static func points_path() -> String:
	return OS.get_environment("QC_ANIMAL_POINTS") if OS.has_environment("QC_ANIMAL_POINTS") else POINTS

## row fields of animal_points.json
enum { R_TYPE, R_X, R_Y, R_Z, R_HEADING, R_START, R_END, R_PROB, R_SET, R_TTL, R_RADIUS }

static var _meta: Variant = null
static var _pts: Dictionary = {}
static var _task := -1
static var _warming := false   ## (a flag that defaults right when the static initialisers are skipped)
static var _mutex := Mutex.new()
static var _out: Variant = null

static func exists() -> bool:
	return FileAccess.file_exists(META)

## animals.json, parsed once (small: no points).
static func meta() -> Dictionary:
	if _meta == null:
		var t := FileAccess.get_file_as_string(META) if exists() else ""
		var d: Variant = JSON.parse_string(t) if not t.is_empty() else null
		_meta = d if d is Dictionary else {}
	return _meta

## Starts reading the points on a worker (11k rows: ~40 ms of JSON on the desktop proxy, several times that on the
## headset; never on the main thread in play).
static func warm() -> void:
	var path := points_path()
	if _mutex == null:
		_mutex = Mutex.new()   # (static initialisers skipped: a headless --script test's compile chain)
	if _warming or not _pts.is_empty() or not FileAccess.file_exists(path):
		return
	_warming = true
	_task = LoaderWatch.add_task(func() -> void:
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		_mutex.lock()
		_out = d if d is Dictionary else {}
		_mutex.unlock(), false, "animal points")

## True once the points are in (commits the worker's result on the main thread).
static func points_ready() -> bool:
	if not _pts.is_empty():
		return true
	if not _warming:
		warm()
		return false
	if not WorkerThreadPool.is_task_completed(_task):
		return false
	FrameProbe.wait_task(_task, "animal_data")
	_task = -1
	_warming = false
	_mutex.lock()
	_pts = _out if _out is Dictionary else {}
	_out = null
	_mutex.unlock()
	if _pts.is_empty():
		_pts = {"points": [], "type_names": [], "set_names": [], "cells": {"size": 200.0, "index": {}}}
	return true

## Tests: the points from a dictionary (no file).
static func use_points(d: Dictionary) -> void:
	_pts = d

static func use_meta(d: Dictionary) -> void:
	_meta = d

static func points() -> Array:
	return _pts.get("points", [])

static func type_name(row: Array) -> String:
	var names: Array = _pts.get("type_names", [])
	var i := int(row[R_TYPE])
	return str(names[i]) if i >= 0 and i < names.size() else ""

static func type_info(name: String) -> Dictionary:
	return (meta().get("types", {}) as Dictionary).get(name, {})

static func has_type(name: String) -> bool:
	return (meta().get("types", {}) as Dictionary).has(name)

## The point's model set (its own, else its type's Models set).
static func set_of(row: Array) -> String:
	var si := int(row[R_SET])
	var names: Array = _pts.get("set_names", [])
	if si >= 0 and si < names.size():
		return str(names[si])
	return str(type_info(type_name(row)).get("models", ""))

static func models_of_set(set_name: String) -> Array:
	return (meta().get("model_sets", {}) as Dictionary).get(set_name, [])

static func model(m: String) -> Dictionary:
	return (meta().get("models", {}) as Dictionary).get(m, {})

static func is_animal(m: String) -> bool:
	return m.begins_with("a_c_")

## The decisions of a decision maker for an event ([] when it does not respond).
static func decisions(dm: String, event: String) -> Array:
	return ((meta().get("reactions", {}) as Dictionary).get(dm, {}) as Dictionary).get(event, [])

## GTA (x, y, z) -> Godot.
static func to_godot(x: float, y: float, z: float) -> Vector3:
	return Vector3(x, z, -y)

## Point row -> its Godot position.
static func row_pos(row: Array) -> Vector3:
	return to_godot(float(row[R_X]), float(row[R_Y]), float(row[R_Z]))

## Indices of the point rows within r m (horizontal) of a Godot position, from the grid.
static func near(pos: Vector3, r: float) -> PackedInt32Array:
	var out := PackedInt32Array()
	var cells: Dictionary = _pts.get("cells", {})
	var size := float(cells.get("size", 200.0))
	var idx: Dictionary = cells.get("index", {})
	var rows: Array = points()
	var gx := pos.x
	var gy := -pos.z
	var i0 := floori((gx - r) / size)
	var i1 := floori((gx + r) / size)
	var j0 := floori((gy - r) / size)
	var j1 := floori((gy + r) / size)
	var r2 := r * r
	for i in range(i0, i1 + 1):
		for j in range(j0, j1 + 1):
			var c: Array = idx.get("%d,%d" % [i, j], [])
			if c.is_empty():
				continue
			for k in range(int(c[0]), int(c[0]) + int(c[1])):
				var row: Array = rows[k]
				var dx := float(row[R_X]) - gx
				var dy := float(row[R_Y]) - gy
				if dx * dx + dy * dy <= r2:
					out.append(k)
	return out

## Hours as gta5/population.hours_active (start == end: always).
static func hours_ok(row: Array, hour: float) -> bool:
	return PopData.hours_active(int(row[R_START]), int(row[R_END]), hour)

## The popgroups' animal groups: name -> {flags, models}.
static func groups() -> Dictionary:
	return meta().get("groups", {})

static func flag(name: String) -> int:
	return int((meta().get("flags", {}) as Dictionary).get(name, 0))
