extends SceneTree
## TEST ONLY: which IPLs (script-managed ymaps) the game's own scripts request / remove, and the rayfire states they
## set, from a new game or one of our saves. Every change is logged with its frame and the calling script.
##
## Godot --headless --path . --script res://scripts/world/tools/ipl_probe.gd -- [--load=<slot> --save-dir=res://build/saves]
##     [--frames=900] [--out=res://build/ipl_probe.txt]

var host: ScriptHost
var out: FileAccess
var _save := {}

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _init() -> void:
	var frames := int(_arg("frames", "900"))
	host = ScriptHost.new(true, _arg("script-dir", ScriptHost.SCRIPT_DIR))
	_save = SaveGame.load_requested(OS.get_cmdline_user_args())
	if not _save.is_empty():
		SaveGame.begin_load(host, _save)
	var player := Node3D.new()
	player.name = "ProbePlayer"
	get_root().add_child.call_deferred(player)
	get_root().add_child.call_deferred(host)
	host.player = player
	host.install_natives()
	out = FileAccess.open(_arg("out", "res://build/ipl_probe.txt"), FileAccess.WRITE)
	var log_ipl := func(name: String, on: bool) -> void:
		var row := "f %d %s %s (%s)" % [host.vm.frame, "REQUEST" if on else "REMOVE ", name, host.current_script_name() if host.has_method("current_script_name") else "?"]
		out.store_line(row)
	host.vm.register("REQUEST_IPL", func(v, t, a: Array) -> Variant:
		var n: String = v.read_string(t, a[0]).to_lower()
		host.ipls[n] = true
		log_ipl.call(n, true)
		return null)
	host.vm.register("REMOVE_IPL", func(v, t, a: Array) -> Variant:
		var n: String = v.read_string(t, a[0]).to_lower()
		host.ipls[n] = false
		log_ipl.call(n, false)
		return null)
	# interior entity sets (the building table's interior states: ACTIVATE / DEACTIVATE_INTERIOR_ENTITY_SET), logged
	# with the interior's MLO name as the script's handle resolves it
	var log_set := func(h: int, set_name: String, on: bool) -> void:
		host.set_entity_set(h, set_name, on)
		out.store_line("f %d %s %s:%s (%s)" % [host.vm.frame, "SET_ON " if on else "SET_OFF", host.interior_name(h),
			set_name.to_lower(), host.current_script_name() if host.has_method("current_script_name") else "?"])
	host.vm.register("ACTIVATE_INTERIOR_ENTITY_SET", func(v, t, a: Array) -> Variant:
		log_set.call(v.as_int(a[0]), v.read_string(t, a[1]), true)
		return null)
	host.vm.register("DEACTIVATE_INTERIOR_ENTITY_SET", func(v, t, a: Array) -> Variant:
		log_set.call(v.as_int(a[0]), v.read_string(t, a[1]), false)
		return null)
	host.set_process(false)
	if not _save.is_empty():
		SaveGame.finish_load(host, _save)
		out.store_line("loaded save %s" % _save.get("slot", "?"))
	host.boot()
	for f in frames:
		host._process(1.0 / 30.0)
	var names := host.ipls.keys()
	names.sort()
	out.store_line("final %d: %s" % [names.size(), " ".join(names.map(func(n): return "%s=%d" % [n, int(host.ipls[n])]))])
	var sets := host.entity_sets.keys()
	sets.sort()
	out.store_line("final sets %d: %s" % [sets.size(), " ".join(sets.map(func(n): return "%s=%d" % [n, int(host.entity_sets[n])]))])
	out.close()
	quit()
