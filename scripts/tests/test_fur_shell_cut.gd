extends SceneTree
## Env round 33 (the headset's "green bars"): the headset fur shells collapse past their fade per SURFACE, never per
## vertex: every vertex of one lawn surface carries the same CUSTOM0 (its box centre and layer + 8 x ceil(radius)),
## so a triangle can never have one vertex collapsed to the origin and the others in place.
##   Godot --headless --path . --script res://scripts/tests/test_fur_shell_cut.gd
const G := preload("res://scripts/world/quest_grass.gd")

var _fails := 0

func check(ok: bool, what: String) -> void:
	print(("PASS " if ok else "FAIL ") + what)
	if not ok:
		_fails += 1

func _init() -> void:
	var wv := PackedVector3Array([Vector3(10, 0, 0), Vector3(50, 0, 0), Vector3(10, 0, 30), Vector3(50, 1, 30)])
	var c := G.fur_centre(wv)
	check(c.is_equal_approx(Vector3(30, 0.5, 15)), "centre of the surface box %s" % c)
	var rq := G.fur_radius_code(wv, c)
	check(is_equal_approx(rq, 8.0 * 26.0), "radius code 8 x ceil(25.0) = %s" % rq)
	for l in [0, 2, 4, 6]:
		var cu := G.fur_custom0(c, float(l) + rq, wv.size())
		check(cu.size() == wv.size() * 4, "4 floats per vertex")
		var same := true
		for i in wv.size():
			same = same and cu[i * 4] == cu[0] and cu[i * 4 + 1] == cu[1] and cu[i * 4 + 2] == cu[2] and cu[i * 4 + 3] == cu[3]
		check(same, "layer %d: one CUSTOM0 for the whole surface" % l)
		# the shader's decode (quest_fur_shells.gdshader vertex())
		var w := cu[3] + 0.5
		check(int(fmod(w, 8.0)) == l and is_equal_approx(floorf(w / 8.0), 26.0), "layer %d decodes (layer, radius)" % l)
	var sh: Shader = load("res://scripts/world/shaders/quest_fur_shells.gdshader")
	check(sh.code.contains("distance(wc, cam) - rad") and not sh.code.contains("distance(wv, cam) > alpha_distance"),
		"the shader cuts by the surface's sphere")
	print("test_fur_shell_cut: %s" % ("OK" if _fails == 0 else "%d FAILED" % _fails))
	quit(1 if _fails > 0 else 0)
