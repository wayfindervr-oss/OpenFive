extends SceneTree
## Paleto shop-row hole (converter/FORMATS.md "Paleto shop-row hole (10-30)"):
##  (1) Synthetic: a sub-chunk shows its 60 m variant (camera at 44 m on High's hd_scale 0.5: the 30 / 45 m steps), the
##      camera moves to 47 m: the variant hysteresis (3 m) keeps that variant, as the five-pose probe's bad load order
##      left s21711 at Paleto. That variant's unit holds a LOD family model alone with its cross-fade code (-69, no
##      child with +69). With the fades off (the headset presets) the map shaders' vertex rule, emulated here, must
##      draw that model: the unit's instance gets qc_fade_solo from the pack's fade_solo.json (Streamer._unit_params).
##      Before the fix the rule collapsed every fade-in vertex: 0 of the model's vertices drawn (the hole).
##      A paired model (its children in the unit: the cross-fade variant) is still collapsed, as before.
##  (2) The four map shaders carry the same rule (qc_fade_solo, !fade_alone on the fades-off collapse, fade_alone on
##      the fades-on dither); fade_solo.gd's scan finds a lone code and not a paired one.
##  (3) With the pack and its fade_solo.json (skips without): s21711d2, the Paleto unit, is listed with code 69, and
##      a streamer on the pack sets it on that unit's instance.
## (1) to (3) run from test_paleto_hole_parts.gd, loaded at run time (the streamer's static switches need the Game
## autoload first).
## Run: Godot --headless --path . --script res://scripts/tests/test_paleto_hole.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_paleto_hole] %s %s" % ["ok  " if ok else "FAIL", what])

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	var scr: GDScript = load("res://scripts/tests/test_paleto_hole_parts.gd")
	if scr == null or not scr.can_instantiate():
		check(false, "test_paleto_hole_parts.gd loads")
		quit(1)
		return
	var part: RefCounted = scr.new(self)
	# (each part returns true when it ran to its end: a script error in one, e.g. a streamer without the fix, fails)
	check(part.synthetic() == true, "the synthetic part ran")
	check(part.shaders() == true, "the shader part ran")
	check(part.pack() == true, "the pack part ran (or skipped)")
	print("[test_paleto_hole] %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
