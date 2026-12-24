extends SceneTree
## VM perf round (11-09): InteriorIndex's cell candidates give the same interior lookups as the full scans
## (ScriptHost._interior_entry with and without a type, natives_shops.room_key_at), over a grid of the map, every
## interior's centre and aabb corners and points around them, with the story layers' IPLs both ways.
##   Godot --headless --path . --script res://scripts/script_vm/tests/test_interior_index.gd
## Skips without the world's interior index or the streamed interiors.

const InteriorIndexScan := preload("res://scripts/script_vm/interior_index.gd")
const INDEX := "res://gamedata/env/interiors/index.json"   # (quest_interiors.gd's)
const Shops := preload("res://scripts/shops/natives_shops.gd")

class StubIdx extends RefCounted:
	var entries: Array = []

class StubWorld extends Node3D:
	var interiors := StubIdx.new()

var fails := 0
var checks := 0

func _initialize() -> void:
	var path := "res://gamedata/quest_interiors/interiors.json"
	if not FileAccess.file_exists(INDEX) or ScriptHost.streamed_interiors().is_empty():
		print("[test_interior_index] SKIP: no interior index")
		quit(0)
		return
	var w := StubWorld.new()
	var d = JSON.parse_string(FileAccess.get_file_as_string(INDEX))
	w.interiors.entries = d.get("interiors", []) if d is Dictionary else []
	var host := ScriptHost.new(true)
	host.world = w
	var pts: Array[Vector3] = []
	var rng := RandomNumberGenerator.new()
	rng.seed = 1109
	for x in range(-4000, 4600, 97):
		for y in range(-4000, 8200, 97):
			pts.append(Vector3(x + rng.randf() * 10.0, y + rng.randf() * 10.0, rng.randf_range(-10.0, 120.0)))
	var names: Array = []
	for e in w.interiors.entries + ScriptHost.streamed_interiors() + StoryLayers.script_index()[0]:
		var c: Array = e.get("centre", [0, 0, 0])
		var r := float(e.get("radius", 60.0)) - 25.0
		var gta := Vector3(float(c[0]), -float(c[2]), float(c[1]))
		names.append(String(e.get("name", "")))
		for k in 12:
			var a := rng.randf() * TAU
			var rr := r + rng.randf_range(-3.0, 3.0) if k < 8 else rng.randf() * maxf(r, 1.0)
			pts.append(gta + Vector3(cos(a) * rr, sin(a) * rr, rng.randf_range(-20.0, 20.0)))
		var ab: Array = e.get("aabb", [])
		if ab.size() == 2:
			for k in 8:
				var p := Vector3(float(ab[k & 1][0]), float(ab[(k >> 1) & 1][1]), float(ab[(k >> 2) & 1][2]))
				pts.append(p + Vector3(rng.randf_range(-1.5, 1.5), rng.randf_range(-1.5, 1.5), rng.randf_range(-1.5, 1.5)))
			pts.append((Vector3(float(ab[0][0]), float(ab[0][1]), float(ab[0][2])) + Vector3(float(ab[1][0]), float(ab[1][1]), float(ab[1][2]))) * 0.5)
	print("[test_interior_index] %d points, %d entries" % [pts.size(), names.size()])
	var ents: Array = StoryLayers.script_index()[0]
	for pass_i in 2:
		# the second pass: every story interior's IPL turned on (the IPL-gated candidates)
		if pass_i == 1:
			for e in ents:
				host.ipls[String(e.get("ymap", "")).to_lower()] = true
		var t_old := 0
		var t_new := 0
		for i in pts.size():
			var p := pts[i]
			var nm: String = names[i % names.size()] if i % 5 == 0 else ""
			InteriorIndexScan.OLD = true
			var t0 := Time.get_ticks_usec()
			var a1 := host._interior_entry(p, nm)
			var k1 := Shops.room_key_at(p, 0)
			var t1 := Time.get_ticks_usec()
			InteriorIndexScan.OLD = false
			var a2 := host._interior_entry(p, nm)
			var k2 := Shops.room_key_at(p, 0)
			var t2 := Time.get_ticks_usec()
			t_old += t1 - t0
			t_new += t2 - t1
			checks += 1
			if a1 != a2 or k1 != k2:
				fails += 1
				if fails < 10:
					print("[test_interior_index] FAIL at %s (%s): entry %s vs %s, room %d vs %d" % [p, nm, a1.get("name", "-"), a2.get("name", "-"), k1, k2])
		print("[test_interior_index] pass %d: old %.1f us a point, new %.1f us" % [pass_i, float(t_old) / pts.size(), float(t_new) / pts.size()])
	print("[test_interior_index] %s: %d points x 2, %d differ" % ["ok" if fails == 0 else "FAIL", checks / 2, fails])
	host.free()
	w.free()
	quit(1 if fails > 0 else 0)
