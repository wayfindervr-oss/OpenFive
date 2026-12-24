extends SceneTree
## VM perf round (11-09): free roam's boot run headless for a fixed number of frames (as test_cheats sets it up), timing
## vm.tick, and a state hash of the VM (every global, every thread's id / pc / state / statics / instruction count) every
## --every frames, so two VM builds or switches can be compared for identical behaviour and for speed.
##
##   Godot --headless --path . --script res://scripts/script_vm/tests/bench_vm_free_roam.gd -- [--frames=3000]
##       [--every=300] [--warm=900] [--out=<repo>/build/vmbench_<label>.txt]
## Prints `[vmbench] frame N hash H` rows and `[vmbench] vm.tick mean .. ms (frames warm..end), insns a frame ..`.
## Skips without the native VM or the game's scripts.

const DT := 1.0 / 30.0

class StubWeather extends RefCounted:
	var cur := "CLEAR"
	var nxt := "CLEAR"
	var forced := ""
	var rain := 0.0
	var snow := 0.0
	var game_minutes := 720.0
	var minutes_per_second := 2.0
	func set_weather(n: String, _m := -1.0) -> void:
		forced = n
		cur = n
	func use_cycle() -> void:
		forced = ""
	func set_time(_h: int, _m: int) -> void:
		pass

var host: ScriptHost

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _initialize() -> void:
	if not ClassDB.class_exists("YscVmNative") or not FileAccess.file_exists(ScriptHost.SCRIPT_DIR + "/main.qsc"):
		print("[vmbench] SKIP: no native VM or no game scripts")
		quit(0)
		return
	_run.call_deferred()

func _hash() -> int:
	var vm = host.vm
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_MD5)
	ctx.update(vm.globals_range(0, vm.global_count()).to_byte_array())
	var ids: PackedInt64Array = vm.thread_ids()
	for tid in ids:
		var row := PackedInt64Array([tid, vm.thread_pc(tid), vm.thread_state(tid), vm.thread_insns(tid)])
		ctx.update(row.to_byte_array())
		ctx.update(vm.thread_name(tid).to_utf8_buffer())
		ctx.update(vm.thread_statics(tid).to_byte_array())
	var d := ctx.finish()
	return d.decode_s64(0)

func _run() -> void:
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 400)
	cs.shape = box
	cs.position.y = -0.5
	ground.add_child(cs)
	root.add_child(ground)
	var player := CharacterBody3D.new()
	player.name = "Player"
	root.add_child(player)
	host = ScriptHost.new(true)
	host.player = player
	host.read_input = false
	host.story_log = false
	host.assume_assets = true
	host.free_roam = true
	host.refused_scripts = PackedStringArray(FreeRoamScripts.REFUSED)
	host.weather = StubWeather.new()
	root.add_child(host)
	host.set_process(false)
	host.boot()
	var frames := int(_arg("frames", "3000"))
	var every := int(_arg("every", "300"))
	var warm := int(_arg("warm", "900"))
	var out_path := _arg("out", "")
	var lines: PackedStringArray = []
	var sum_us := 0.0
	var n := 0
	var insns0 := 0
	var times: PackedFloat32Array = []
	var prof := _arg("profile", "1") == "1"
	for f in frames:
		if f == warm:
			insns0 = _total_insns()
			if prof:
				host.vm.profile = true
				host.vm.take_profile()
		host._process(DT)
		if f >= warm:
			sum_us += host.tick_ms * 1000.0
			times.append(host.tick_ms)
			n += 1
		if (f + 1) % every == 0:
			var l := "[vmbench] frame %d hash %016x threads %d" % [f + 1, _hash(), host.vm.thread_ids().size()]
			print(l)
			lines.append(l)
	times.sort()
	var ins := float(_total_insns() - insns0) / maxf(1.0, n)
	var l2 := "[vmbench] vm.tick mean %.3f ms median %.3f ms p95 %.3f ms (frames %d..%d), insns a frame %.0f" % [
		sum_us / 1000.0 / maxf(1.0, n), times[times.size() / 2] if n > 0 else 0.0, times[int(times.size() * 0.95)] if n > 0 else 0.0, warm, frames, ins]
	print(l2)
	lines.append(l2)
	if prof:
		var l3 := _profile_line(host.vm.take_profile())
		print(l3)
		lines.append(l3)
	if out_path != "":
		var fa := FileAccess.open(out_path, FileAccess.WRITE)
		if fa != null:
			fa.store_string("\n".join(lines) + "\n")
	quit(0)

## run / native ms a frame by script, natives by time (the profile from the warm frame on)
func _profile_line(p: Dictionary) -> String:
	var fr := maxf(1.0, float(p["frames"]))
	var rows: Array = []
	var tot := [0.0, 0.0, 0.0, 0.0]
	for k in p["scripts"]:
		var r: Array = p["scripts"][k]
		rows.append([k, r])
		for i in 4:
			tot[i] += float(r[i])
	rows.sort_custom(func(a, b): return a[1][0] > b[1][0])
	var parts: PackedStringArray = []
	for r in rows.slice(0, 20):
		parts.append("%s %.3f/%.3f/%d" % [r[0], r[1][0] / 1000.0 / fr, r[1][1] / 1000.0 / fr, int(r[1][2] / fr)])
	var nat: Array = []
	for k in p["natives"]:
		nat.append([k, p["natives"][k]])
	nat.sort_custom(func(a, b): return a[1][1] > b[1][1])
	var np: PackedStringArray = []
	for r in nat.slice(0, 40):
		np.append("%s %.1f/%.4f" % [r[0], r[1][0] / fr, r[1][1] / 1000.0 / fr])
	return "[vmbench] profile %d frames: run %.3f ms, GDScript natives %.3f ms (%.0f calls), rest %.3f ms; scripts (run/natives ms, insns): %s; natives (calls, ms): %s" % [
		int(fr), tot[0] / 1000.0 / fr, tot[1] / 1000.0 / fr, tot[3] / fr, (tot[0] - tot[1]) / 1000.0 / fr, ", ".join(parts), ", ".join(np)]

func _total_insns() -> int:
	var s := 0
	for tid in host.vm.thread_ids():
		s += int(host.vm.thread_insns(tid))
	return s
