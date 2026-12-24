extends SceneTree
## Water round 10-27 probe: the minimap movie's SET_AIR_BAR / HIDE_AIR_BAR (their parameters and what they do to
## AIR_BAR_MC), so GfxRadar.air calls them the way the movie expects. Skips without gamedata/ui.
## Run: Godot --headless --path . --script res://scripts/tests/probe_air_bar.gd

func _init() -> void:
	_run.call_deferred()

func _find(fg: GfxPlayer, fname: String) -> AsFunction:
	var ro := (fg.levels.get(0) as GfxSprite).as_object()
	var fn: Variant = ro.get_member(fg.vm, fname)
	if fn is AsFunction:
		return fn
	var tl: Variant = ro.get_member(fg.vm, "TIMELINE")
	if tl is AsObject and (tl as AsObject).get_member(fg.vm, fname) is AsFunction:
		return (tl as AsObject).get_member(fg.vm, fname)
	return null

func _run() -> void:
	if not GfxLibrary.has_movie("minimap"):
		print("[probe_air_bar] skip: no gamedata/ui")
		quit(0)
		return
	var radar := GfxRadar.new()
	var hud_root := Node2D.new()
	hud_root.add_child(radar)
	root.add_child(hud_root)
	for i in 3:
		await process_frame
	var fg := radar.fg
	for n in ["SET_AIR_BAR", "HIDE_AIR_BAR", "SET_PLAYER_ARMOUR"]:
		var f := _find(fg, n)
		if f == null:
			print(n, ": not found")
			continue
		print(n, " params=", f.params, " v2=", f.v2, " ops=", f.end - f.start)
		var lines := []
		for k in range(f.start, mini(f.end, f.start + 60)):
			lines.append(str(f.ops[k]))
		print("  ", "\n  ".join(lines))
	quit(0)
