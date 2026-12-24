extends SceneTree
## Headless checks of the WASTED / BUSTED anim postfx (DeathPostFx) on synthetic effects, then (when the player's
## respawn.json carries the "postfx" section) the game's own: the Out greys the frame with a heavy vignette and grain,
## the Trevor In and Respawn tint it warm, the Respawn runs out, the In holds until stopped.
## Run: Godot --headless --path . --script res://scripts/tests/test_death_postfx.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _initialize() -> void:
	_synthetic()
	_game()
	print("test_death_postfx: ", "PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(1 if fails > 0 else 0)

func _synthetic() -> void:
	var flash := {"mod": "a", "mode": 1, "delay": 0, "in": 0, "hold": 150, "out": 450}
	check(is_equal_approx(DeathPostFx.layer_weight(flash, 100.0), 1.0), "in / hold / out: held")
	check(DeathPostFx.layer_weight(flash, 375.0) > 0.2 and DeathPostFx.layer_weight(flash, 375.0) < 0.8, "in / hold / out: halfway out")
	check(DeathPostFx.layer_weight(flash, 700.0) == 0.0, "in / hold / out: done")
	var ease_out := {"mod": "b", "mode": 3, "out": 300}
	check(DeathPostFx.layer_weight(ease_out, 0.0) == 1.0 and DeathPostFx.layer_weight(ease_out, 400.0) == 0.0, "ease out")
	var ease_in := {"mod": "c", "mode": 2, "in": 150}
	check(DeathPostFx.layer_weight(ease_in, 0.0) == 0.0 and DeathPostFx.layer_weight(ease_in, 1000.0) == 1.0, "ease in and stay")
	var fx := DeathPostFx.new({
		"effects": {"Hold": {"layers": [{"mod": "grey", "mode": 0, "hold": 100000}]},
			"Flash": {"layers": [flash.merged({"mod": "warm"}, true)]}},
		"modifiers": {"grey": {"postfx_desaturation": [0.5, 0.0], "postfx_vignetting_intensity": [0.8, 0.0]},
			"warm": {"postfx_correct_col_r": [1.0, 0.0], "postfx_correct_col_g": [0.9, 0.0], "postfx_correct_col_b": [0.2, 0.0],
				"postfx_desaturation": [1.0, 0.0]}}})
	fx.play("Hold", 0.0)
	fx.play("Flash", 0.0)
	var l := fx.look(100.0)
	check(is_equal_approx(l["desat"], 1.0) and is_equal_approx(l["vig_i"], 0.8), "stack: the later layer wins at full weight, the earlier one's other values stay")
	check(l["tint_b"] < l["tint_g"] and l["tint_g"] < l["tint_r"], "stack: the correct colour tints")
	l = fx.look(1000.0)
	check(is_equal_approx(l["desat"], 0.5) and is_equal_approx(l["tint_b"], 1.0), "stack: the flash gone, the hold remains")
	check(fx.is_playing(5000.0), "a constant layer keeps its effect playing")
	fx.stop("Hold")
	check(not fx.is_playing(5000.0), "a run-out envelope ends its effect")

func _game() -> void:
	if not DeathFlow.exists() or not (DeathFlow.data().get("postfx", {}) as Dictionary).has("effects"):
		print("skip  the game's postfx (respawn.json without its postfx section: re-run converter/respawn_data.py)")
		return
	var fx := DeathPostFx.new(DeathFlow.data()["postfx"])
	for n in ["DeathFailTrevorIn", "DeathFailOut", "RespawnTrevor"]:
		check(fx.has_effect(n), "effect %s" % n)
	fx.play("DeathFailOut", 0.0)
	var o := fx.look(700.0)
	check(o["desat"] > 0.99 and o["vig_i"] > 0.9 and o["grain"] > 0.05 and o["contrast"] > 1.1 and o["gain"] > 1.3, "Out: grey, vignetted, grain, contrast (%s)" % o)
	fx.stop_all()
	fx.play("DeathFailTrevorIn", 0.0)
	var i := fx.look(100.0)
	check(i["tint_b"] < 0.85 and i["tint_r"] > 0.95 and i["desat"] > 0.4, "Trevor In: warm tint, desaturated (%s)" % i)
	check(fx.is_playing(60000.0), "the In holds until the Out replaces it")
	fx.stop_all()
	fx.play("RespawnTrevor", 0.0)
	check(fx.look(200.0)["tint_b"] < 0.85, "Respawn: the colour code at first")
	check(not fx.is_playing(2000.0), "Respawn: run out after its 1.5 s")
