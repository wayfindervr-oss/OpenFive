extends SceneTree
## Headless checks of precipitation interior occlusion (quest_precipitation.gd
## _sheltered) on synthetic collision and a synthetic interior index (no game
## files): open sky -> drawn; a roof over every ray -> sheltered; a narrow
## awning (only the centre ray blocked) -> still drawn; inside an MLO of the
## interior index or with env.inside -> sheltered.
## Run: Godot --headless --path . --script res://scripts/tests/test_precipitation.gd

const Precip := preload("res://scripts/world/quest_precipitation.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _stub(src: String) -> Object:
	var s := GDScript.new()
	s.source_code = src
	s.reload()
	return s.new()

func _box(size: Vector3, pos: Vector3) -> StaticBody3D:
	var b := StaticBody3D.new()
	var c := CollisionShape3D.new()
	var sh := BoxShape3D.new()
	sh.size = size
	c.shape = sh
	b.add_child(c)
	b.position = pos
	root.add_child(b)
	return b

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var world: Node = _stub("extends Node\nvar env\nvar interiors\nvar streamer\n")
	root.add_child(world)
	var p := Precip.new()
	p.world = world
	root.add_child(p)
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.global_position = Vector3(0, 1.7, 0)
	await physics_frame
	check(not p._sheltered(cam), "open sky: precipitation drawn")

	var roof := _box(Vector3(20, 0.5, 20), Vector3(0, 6, 0))
	await physics_frame
	await physics_frame
	check(p._sheltered(cam), "roof over the head and 3 m around: sheltered")
	roof.free()

	var awning := _box(Vector3(2, 0.3, 2), Vector3(0, 3, 0))
	await physics_frame
	await physics_frame
	check(not p._sheltered(cam), "narrow awning (centre ray only): still drawn")
	awning.free()

	var high := _box(Vector3(20, 0.5, 20), Vector3(0, 1.7 + Precip.SHELTER_HEIGHT + 5.0, 0))
	await physics_frame
	await physics_frame
	check(not p._sheltered(cam), "cover above SHELTER_HEIGHT: still drawn")
	high.free()

	var idx := _stub("extends RefCounted\nvar entries := []\n")
	idx.entries = [{"name": "test_mlo", "centre": [100.0, 0.0, 0.0], "radius": 60.0}]
	world.interiors = idx
	cam.global_position = Vector3(110, 1.7, 0)
	await physics_frame
	check(p._sheltered(cam), "inside an MLO extent (radius - 25 m): sheltered")
	cam.global_position = Vector3(140, 1.7, 0)
	check(not p._sheltered(cam), "outside the MLO extent: drawn")

	var qi: Node = preload("res://scripts/world/quest_interiors.gd").new()
	qi.entries = [{"name": "test_mlo2", "centre": [-200.0, 0.0, 0.0], "radius": 50.0}]
	world.interiors = qi
	cam.global_position = Vector3(-190, 1.7, 0)
	check(p._sheltered(cam), "quest_interiors.entry_at (GET_INTERIOR_AT_COORDS rule): sheltered")
	cam.global_position = Vector3(-170, 1.7, 0)
	check(not p._sheltered(cam), "quest_interiors.entry_at: outside the rooms' extent, drawn")
	qi.free()

	world.interiors = null
	var st := _stub("extends RefCounted\nfunc interior_entry_at(p: Vector3) -> Dictionary:\n\treturn {\"name\": \"v_cashdepot\", \"room\": 1} if absf(p.x - 300.0) < 5.0 else {}\n")
	world.streamer = st
	cam.global_position = Vector3(300, 1.7, 0)
	check(p._sheltered(cam), "streamer.interior_entry_at (pack interiors.json room box): sheltered")
	cam.global_position = Vector3(320, 1.7, 0)
	check(not p._sheltered(cam), "streamer.interior_entry_at: outside every room, drawn")

	var env := _stub("extends RefCounted\nvar inside := true\n")
	world.env = env
	check(p._sheltered(cam), "env.inside: sheltered")

	quit(1 if fails else 0)
