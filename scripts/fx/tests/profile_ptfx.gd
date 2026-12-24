extends SceneTree
## CPU cost of the particle runtime per effect instance per frame (the effect clock, emitter states and
## uniforms; the particles themselves run on the GPU). For the record: the CPU (GDScript) reference
## simulation in commit c51eb42 cost 14 us per particle per frame on the desktop.
## Run: Godot --headless --path . --script res://scripts/fx/tests/profile_ptfx.gd [-- effect=core:ent_amb_fountain_rodeo]

func _initialize() -> void:
	_main.call_deferred()

func _main() -> void:
	await process_frame
	var spec := "core:ent_amb_fountain_rodeo"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("effect="):
			spec = a.trim_prefix("effect=")
	var def := PtfxLibrary.effect(spec.get_slice(":", 0), spec.get_slice(":", 1))
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.position = Vector3(0, 1.7, 6)
	var inst := PtfxInstance.new()
	root.add_child(inst)
	inst.setup(def, Transform3D.IDENTITY, 1.0, true)
	var frames := 300
	var t0 := Time.get_ticks_usec()
	for f in frames:
		inst._step(1.0 / 72.0)
	var us := float(Time.get_ticks_usec() - t0) / frames
	print("[profile] %s  %d emitters  %d particle slots  CPU %.1f us / frame" % [spec, def.events.size(), inst.particle_count(), us])
	quit(0)
