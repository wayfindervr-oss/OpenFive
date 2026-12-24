extends SceneTree
## Missions round 23: lester1's computer movie (desktop_pc, gamedata/ui/movies) on our Scaleform player, headless: its
## buttons after the mission's set-up, and what SET_INPUT_EVENT(16) (the mission's click) answers with the cursor put
## on each (the PCAppLUT type under the cursor). Skips without the exported movie.
##     Godot --headless --path . --script res://scripts/script_vm/tests/run_desktop_pc.gd

func _initialize() -> void:
	if not GfxLibrary.has_movie("desktop_pc"):
		print("[desktop_pc] SKIP: movie not exported")
		quit(0)
		return
	var p := GfxPlayer.new()
	root.add_child(p)
	print("[desktop_pc] load ", p.load_movie("desktop_pc"))
	for i in 5:
		p.tick(1.0 / 30.0)
	p.call_method("ADD_PROGRAM", [0.0, 2.0, "LES1A_ANTVI"])
	p.call_method("ADD_PROGRAM", [1.0, 1.0, "LES1A_MYCOM"])
	p.call_method("RUN_PROGRAM", [3.0])   # PC_VIRUS: the popups' app (lester1 0x1EE8D opens popups into it)
	for k in 3:
		p.call_method("OPEN_POPUP", [float(k)])
	for i in 120:
		p.tick(1.0 / 30.0)
	var sz := p.stage_size()
	for n in ["buttonsList", "desktopIconsList"]:
		var l = p.get_value_path(n)
		if not l is AsArray:
			l = p.get_value_path("TIMELINE." + n)
		if not l is AsArray:
			print("[desktop_pc] %s: %s" % [n, str(l)])
			continue
		for b in (l as AsArray).items:
			var ty := int(Avm1.to_number(p.vm.get_member(b, "type")))
			var mc = p.vm.get_member(b, "mc")
			var d = (mc as AsObject).display() if mc is AsObject else null
			var c := Vector2(-1, -1)
			if d is GfxDisplayObject:
				var dob := d as GfxDisplayObject
				c = dob.bounds_in(dob.parent.world_matrix() if dob.parent != null else Transform2D.IDENTITY).get_center()
				p.call_method("SET_CURSOR", [c.x / sz.x, c.y / sz.y])
			var r = p.call_method("SET_INPUT_EVENT", [16])
			print("[desktop_pc] %s type %d at %s: click -> %s" % [n, ty, str(c), str(r)])
	print("[desktop_pc] errors ", p.vm.errors.slice(0, 10))
	# through the script bridge, as the harness's --movies=1 runs it: a return value is stored under its id
	var FakeHost := GDScript.new()
	FakeHost.source_code = "extends Node\nsignal ui_called(kind: String, data: Dictionary)\nvar ui_responder: Object = null\n"
	FakeHost.reload()
	var host: Node = FakeHost.new()
	root.add_child(host)
	var br := GfxScriptBridge.new()
	br.attach(host)
	host.ui_called.emit("movie_request", {"movie": "desktop_pc", "handle": 5})
	host.ui_called.emit("movie_method", {"movie": "desktop_pc", "handle": 5, "method": "SET_INPUT_EVENT", "args": [16], "returns": true, "ret_id": 9})
	print("[desktop_pc] bridge: movies %s returns %s" % [str(br.movies.keys()), str(br.returns)])
	quit(0)
