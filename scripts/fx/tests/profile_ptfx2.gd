extends SceneTree
func _initialize() -> void:
	var def := PtfxLibrary.effect("core", "ent_amb_fountain_rodeo")
	var inst := PtfxInstance.new()
	root.add_child(inst)
	inst.setup(def, Transform3D.IDENTITY, 1.0, true)
	var te := 0
	var tu := 0
	for f in 300:
		var ratio: float = inst._t / inst._dur
		for e in inst._em:
			var t0 := Time.get_ticks_usec()
			inst._emit_state(e, ratio)
			var t1 := Time.get_ticks_usec()
			inst._uniforms(e, ratio)
			tu += Time.get_ticks_usec() - t1
			te += t1 - t0
		inst._t = fmod(inst._t + 1.0 / 72.0, inst._dur)
	print("[profile2] emit %.1f us  uniforms %.1f us per frame" % [te / 300.0, tu / 300.0])
	quit(0)
