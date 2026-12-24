extends SceneTree
## Speed round (11-10) (converter/FORMATS.md "Speed round (11-10)"): streaming at a car's and a jet's speed.
##  (1) Collision in reach (QC_OLD_COL_REACH=1: off): a grid square's top is the highest top of every sub-chunk box
##      overlapping it; a square is wanted within the corridor's reach of the way ahead and the vertical reach of its
##      top, kept between 1 and 1.5 x, released past it; the reach to the sides narrows with speed and widens with the
##      descent; collision_ready_at waits for nothing under a point high over its square.
##  (2) The streamer's frame budget (QC_OLD_STREAM_BUDGET=1: off): a unit baked in pieces handed over across frames is
##      the same node tree (classes, names, order, bounds, shadow flags) as handed over at once; it is not READY before
##      its last piece.
##  (3) Unload ordering (QC_OLD_UNLOAD_ORDER=1: off): only a unit whose whole box is behind the camera along its
##      velocity counts as behind.
##  (3b) Detail radii at speed (QC_OLD_SPEED_RADII=1: off): untouched up to 55 m/s, levels 1 and 2 x 55 / speed above.
##  (3c) The camera's velocity (QC_OLD_VEL_CLOCK=1: off): steady through catch-up frames, zeroed by a fast travel.
##  (4) The props layer (QC_OLD_PROPS_STREAM=1: off): the lamps' cells made on the tile's worker are _index_lamps'
##      (needs gamedata/quest/layers/props: skips without).
##  (5) The bench's jet path: four segments in order, the speeds and heights of its description.
## (1) to (4) run from test_speed_round_parts.gd, loaded at run time (the streamer's scripts need the Game autoload's
## classes compiled first). Run: Godot --headless --path . --script res://scripts/tests/test_speed_round.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_speed_round] %s %s" % ["ok  " if ok else "FAIL", what])

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	var part: RefCounted = load("res://scripts/tests/test_speed_round_parts.gd").new(self)
	# perf integration (11-10): the two parts the player can see or meet are off unless asked for
	var st: GDScript = load("res://scripts/world/streamer.gd")
	if OS.get_environment("QC_SPEED_RADII") != "1":
		check(st.get("speed_radii") == false, "default: the detail radii do not follow the speed (QC_SPEED_RADII=1 turns it on)")
	if OS.get_environment("QC_COL_CORRIDOR") != "1":
		check(st.get("col_corridor") == false, "default: no collision corridor at speed (QC_COL_CORRIDOR=1 turns it on)")
	check(st.get("col_reach") == (OS.get_environment("QC_OLD_COL_REACH") != "1"), "default: the collision height rule is on")
	part.col_reach()
	await part.budget()
	part.behind()
	part.speed_radii()
	part.velocity()
	part.props()
	part.jet_path()
	var src := FileAccess.get_file_as_string("res://scripts/world/streamer.gd")
	for k in ["QC_OLD_COL_REACH", "QC_OLD_STREAM_BUDGET", "QC_OLD_UNLOAD_ORDER", "QC_OLD_SPEED_RADII", "QC_OLD_VEL_CLOCK"]:
		check(src.contains("OS.get_environment(\"%s\") != \"1\"" % k), "%s=1 switches it off" % k)
	for k in ["QC_SPEED_RADII", "QC_COL_CORRIDOR"]:
		check(src.contains("OS.get_environment(\"%s\") == \"1\"" % k), "%s=1 switches it on" % k)
	check(FileAccess.get_file_as_string("res://scripts/physics/breakable_props.gd").contains("OS.get_environment(\"QC_OLD_PROPS_STREAM\") != \"1\""),
		"QC_OLD_PROPS_STREAM=1 switches the props layer's part off")
	print("[test_speed_round] %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
