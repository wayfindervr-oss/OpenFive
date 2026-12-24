extends SceneTree
## Debugging aid: boots both VMs in lockstep and reports the first instruction
## where one script's threads take different paths.
## Run: Godot --headless --path . --script res://scripts/script_vm/tests/trace_diff.gd -- --script=InGameHud --frames=40

func _init() -> void:
	var name := "InGameHud"
	var frames := 40
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--script="):
			name = a.get_slice("=", 1)
		elif a.begins_with("--frames="):
			frames = int(a.get_slice("=", 1))
	var hosts: Array[ScriptHost] = [ScriptHost.new(false), ScriptHost.new(true)]
	for h in hosts:
		h.install_natives()
		h.set_process(false)
		h.vm.trace_name = name
		h.boot()
	var i := 0  # gdscript trace position
	var j := 0  # native trace position
	for f in frames:
		for h in hosts:
			h._process(1.0 / 30.0)
		var ta: PackedInt64Array = hosts[0].vm.trace
		var tb: PackedInt64Array = hosts[1].vm.get_trace()
		while i < ta.size() and j < tb.size():
			if ta[i] == tb[j]:
				i += 1
				j += 1
				continue
			# the native VM walks through page padding (NOP / J) that the GDScript VM resolves at load
			var skipped := false
			for k in range(1, 4):
				if j + k < tb.size() and tb[j + k] == ta[i] and tb[j] < ta[i]:
					j += k
					skipped = true
					break
			if skipped:
				continue
			print("frame %d: first difference at step %d: gdscript pc 0x%X, native pc 0x%X" % [f, i, ta[i], tb[j]])
			print("  shared path before: ", Array(ta.slice(maxi(0, i - 12), i)).map(func(x): return "%X" % x))
			print("  gdscript next: ", Array(ta.slice(i, i + 6)).map(func(x): return "%X" % x))
			print("  native next:   ", Array(tb.slice(j, j + 6)).map(func(x): return "%X" % x))
			for h in hosts:
				h.free()
			quit()
			return
	print("no difference in %d frames" % frames)
	for h in hosts:
		h.free()
	quit()
