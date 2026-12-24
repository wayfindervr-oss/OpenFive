extends SceneTree
## Dumps the flow's mission table (global 93249: count, then 34-slot entries) and the launch-slot
## array (global 93213) after the boot, as raw signed ints, to build/flow_table.json (read by python -m gta5.ysc_flow).
## Needs the native VM (YscVmNative, scripts/script_vm/bin): the GDScript fallback has no global_raw, so without the
## library every read failed and an empty table was written (the 12-07 clean rebuild: "missions 0", and
## gta5.mapobjects then listed no mission script). It exits 1 without the library or with an empty table, and writes
## no file then.

func _init() -> void:
	if not ClassDB.class_exists("YscVmNative"):
		push_error("flow_dump: the native script VM (YscVmNative: scripts/script_vm/bin/libysc.*) is not loaded; "
			+ "the GDScript VM cannot dump the flow table")
		quit(1)
		return
	var host := ScriptHost.new(true)
	var player := Node3D.new()
	host.player = player
	host.install_natives()
	host.set_process(false)
	host.boot()
	var frames := 200
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--frames="):
			frames = int(a.get_slice("=", 1))
	for f in frames:
		host._process(1.0 / 30.0)
	var g := func(i: int) -> int: return host.vm.as_int(host.vm.global_raw(i))
	var n: int = g.call(93249)
	if n <= 0 or n > 512:
		push_error("flow_dump: the flow's mission table holds %d entries after %d frames (expected about 100): not written" % [n, frames])
		quit(1)
		return
	var rows := []
	for k in n:
		var row := []
		for j in 34:
			row.push_back(g.call(93249 + 1 + k * 34 + j))
		rows.push_back(row)
	var slots := []
	for k in 7:
		var row := []
		for j in 5:
			row.push_back(g.call(93213 + 1 + k * 5 + j))
		slots.push_back(row)
	# --block=1: the flow command block too (global 80608: f_6825 the commands, 3 slots each [type, ?, arg index];
	# the argument tables f_10 / f_43 / f_76 (1), f_109 (4), f_3590 (2), f_4160 (12), f_4824 (11), f_6684 (14), each
	# a count then entries; f_12526 the strands' command ranges) -> build/flow_block.json
	if "--block=1" in OS.get_cmdline_user_args():
		var blk := []
		for i in 12700:
			blk.push_back(g.call(80608 + i))
		var fb := FileAccess.open("res://build/flow_block.json", FileAccess.WRITE)
		fb.store_string(JSON.stringify({"base": 80608, "slots": blk}))
	var fo := FileAccess.open("res://build/flow_table.json", FileAccess.WRITE)
	fo.store_string(JSON.stringify({"count": n, "missions": rows, "slots": slots}))
	print("missions ", n)
	quit()
