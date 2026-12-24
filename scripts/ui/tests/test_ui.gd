extends SceneTree
## Headless checks of the Scaleform runtime (scripts/ui/).
##  * synthetic (no game files): AVM1 semantics on hand-built op lists
##    (arithmetic, conversions, functions, closures, classes with Extends and
##    super, arrays/strings, try/catch), HTML text parsing, tessellation;
##  * with gamedata/ui (skipped when not exported): every exported movie
##    loads, runs its init actions and frame 1 without AS errors, and the
##    phone/HUD accept the method calls the game's scripts make.
## Run: Godot --headless --path . --script res://scripts/ui/tests/test_ui.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

var _frame := 0
var _ui_holder: Node3D
var _ui: GameUi

func _init() -> void:
	synthetic_vm()
	synthetic_classes()
	synthetic_text()
	synthetic_tess()
	synthetic_prefs()
	synthetic_pause_pages()
	game_movies()
	pause_menu_data()

func _process(_d: float) -> bool:
	# node-based checks need the tree running (_ready)
	_frame += 1
	if _frame == 1:
		if GfxLibrary.has_movie("cellphone_ifruit"):
			_ui_holder = Node3D.new()
			root.add_child(_ui_holder)
			_ui = GameUi.new()
			_ui.player = _ui_holder
			_ui_holder.add_child(_ui)
		return false
	if _frame == 3 and _ui != null:
		_game_ui()
	if _frame == 3:
		_screen_follow()
	if _frame >= 4:
		print("fails: ", fails)
		quit(1 if fails else 0)
		return true
	return false

## The VR screen panel (GfxScreen) on a rig moving at car speed and a turning head: it keeps its
## place before the eyes exactly while the rig moves, ignores small head turns, follows large ones
## without overshoot.
func _screen_follow() -> void:
	var rig := Node3D.new()
	root.add_child(rig)
	var cam := Camera3D.new()
	rig.add_child(cam)
	cam.position = Vector3(0, 1.7, 0)
	cam.current = true
	var s := GfxScreen.make(root, true, rig)
	var dt := 1.0 / 72.0
	s._place(dt)
	for i in 72:
		rig.global_position += Vector3(0, 0, -30.0 * dt)   # 30 m/s
		rig.rotate_y(0.004)                                  # the car turning
		s._place(dt)
	var local := rig.global_transform.affine_inverse() * s.panel.global_position
	var want := cam.position + Vector3(0, -GfxScreen.DROP, -GfxScreen.DIST)
	check(local.distance_to(want) < 0.01, "screen: rides with the rig at 30 m/s (%.4f m off)" % local.distance_to(want))
	var yaw0 := s._yaw
	cam.rotation.y = deg_to_rad(10.0)
	for i in 72:
		s._place(dt)
	check(absf(s._yaw - yaw0) < 1e-4, "screen: a 10 degree head turn leaves it still")
	cam.rotation.y = deg_to_rad(60.0)
	var peak := 0.0
	for i in 144:
		s._place(dt)
		peak = maxf(peak, s._yaw)
	var settled := deg_to_rad(60.0) - GfxScreen.DEADZONE_YAW
	check(absf(s._yaw - settled) < deg_to_rad(1.0) and peak <= settled + deg_to_rad(0.5),
		"screen: a 60 degree turn brings it round, no overshoot (%.1f deg, peak %.1f)" % [rad_to_deg(s._yaw), rad_to_deg(peak)])
	s.panel.queue_free()
	rig.queue_free()

# ---------------------------------------------------------------------------

func _run(ops: Array) -> Avm1:
	var vm := Avm1.new(null)
	var root := GfxSprite.new()
	var fake := GfxPlayerStub.new(vm)
	root.player = fake
	root.setup(fake, null, {"n": 1, "frames": [], "labels": {}})
	root.level_root = true
	vm.run_timeline(ops, root, null)
	fake.root = root
	return vm

func _var(vm: Avm1, name: String) -> Variant:
	return vm.global.props.get(name)

func synthetic_vm() -> void:
	# _global.r = 2 + 3 * 4; _global.s = "a" + 1; _global.t = (0.1 + 0.2 == 0.3)
	var ops := [
		[0x96, ["_global"]], [0x1C], [0x96, ["r", 2.0, 3.0, 4.0]], [0x0C], [0x47], [0x4F],
		[0x96, ["_global"]], [0x1C], [0x96, ["s", "a", 1.0]], [0x47], [0x4F],
		[0x96, ["_global"]], [0x1C], [0x96, ["n", "12"]], [0x4A], [0x96, [0.5]], [0x47], [0x4F],
		[0x96, ["_global"]], [0x1C], [0x96, ["u", {"u": 0}]], [0x4B], [0x4F],
	]
	var vm := _run(ops)
	check(is_equal_approx(float(_var(vm, "r")), 14.0), "AVM1 arithmetic 2 + 3 * 4 = 14")
	check(_var(vm, "s") == "a1", "Add2 string concatenation")
	check(is_equal_approx(float(_var(vm, "n")), 12.5), "ToNumber(\"12\") + 0.5")
	check(_var(vm, "u") == "undefined", "ToString(undefined) = \"undefined\" (SWF 7+)")
	check(Avm1.num_to_str(3.0) == "3" and Avm1.num_to_str(0.5) == "0.5" and Avm1.num_to_str(NAN) == "NaN", "number formatting")
	check(vm.equals(1.0, "1") and not vm.strict_equals(1.0, "1") and vm.equals(null, Avm1.NULL), "abstract vs strict equality")
	check(vm.errors.is_empty(), "no VM errors (%s)" % [vm.errors])

func synthetic_classes() -> void:
	# function A(x) { this.x = x; }  A.prototype.get = function() { return this.x * 2; }
	# function B(x) { super(x + 1); }  B extends A;  B.prototype.get = function() { return super.get() + 100; }
	# _global.v = new B(1).get()  -> (1 + 1) * 2 + 100 = 104
	var ops := [
		[0x8E, {"name": "A", "params": [[2, "x"]], "regs": 3, "flags": 0x0001 | 0x0008 | 0x0020, "end": 3}],
		[0x96, [{"r": 1}, "x", {"r": 2}]], [0x4F],
		[0x96, ["A"]], [0x1C], [0x96, ["prototype"]], [0x4E], [0x96, ["get"]],
		[0x8E, {"name": "", "params": [], "regs": 2, "flags": 0x0001 | 0x0008 | 0x0020, "end": 14}],
		[0x96, [{"r": 1}, "x"]], [0x4E], [0x96, [2.0]], [0x0C], [0x3E],
		[0x4F],
		[0x8E, {"name": "B", "params": [[3, "x"]], "regs": 4, "flags": 0x0001 | 0x0008 | 0x0010, "end": 23}],
		[0x96, [{"r": 3}, 1.0]], [0x47], [0x96, [1.0]], [0x96, [{"r": 2}]], [0x96, [{"u": 0}]], [0x52], [0x17],
		[0x96, ["B"]], [0x1C], [0x96, ["A"]], [0x1C], [0x69],
		[0x96, ["B"]], [0x1C], [0x96, ["prototype"]], [0x4E], [0x96, ["get"]],
		[0x8E, {"name": "", "params": [], "regs": 2, "flags": 0x0010 | 0x0002 | 0x0008, "end": 39}],
		[0x96, [0.0, {"r": 1}, "get"]], [0x52], [0x96, [100.0]], [0x47], [0x3E],
		[0x4F],
		[0x96, ["_global"]], [0x1C], [0x96, ["v", 0.0, 1.0, 1.0, "B"]], [0x40], [0x96, ["get"]], [0x52], [0x4F],
		[0x8F, {"flags": 1, "name": "e", "catch": 50, "finally": -1, "end": 55, "try_end": 50, "catch_end": 55}],
		[0x96, ["boom"]], [0x2A],
		[0x96, ["_global"]], [0x1C], [0x96, ["c", "e"]], [0x1C], [0x4F],
		[0x96, ["_global"]], [0x1C], [0x96, ["j", "-", 1.0, 0.0, 2.0, 1.0, 3.0, 3.0]], [0x42], [0x96, ["sort"]], [0x52],
		[0x96, ["join"]], [0x52], [0x4F],
		[0x96, ["_global"]], [0x1C], [0x96, ["k", 0.0, 3.0, 1.0, 2.0, "Hello"]], [0x96, ["substr"]], [0x52],
		[0x96, ["toUpperCase"]], [0x52], [0x4F],
	]
	var vm := _run(ops)
	check(is_equal_approx(float(_var(vm, "v")), 104.0), "AS2 classes: Extends + super() + super.method() = 104 (got %s)" % [_var(vm, "v")])
	check(_var(vm, "c") == "boom", "try/catch of a thrown value (got %s)" % [_var(vm, "c")])
	check(_var(vm, "j") == "1-2-3", "Array.sort().join (got %s)" % [_var(vm, "j")])
	check(_var(vm, "k") == "ELL", "String.substr/toUpperCase (got %s)" % [_var(vm, "k")])
	check(vm.errors.is_empty(), "no VM errors in class test (%s)" % [vm.errors])

func synthetic_text() -> void:
	var base := GfxTextFmt.new()
	var runs := GfxHtml.parse("<P ALIGN=\"CENTER\"><FONT FACE=\"$Font2\" SIZE=\"20\" COLOR=\"#FF0000\">Hi &amp; <B>bye</B></FONT></P><img src='button_1' width='16' height='16'>", base)
	check(runs.size() == 4, "HTML runs: text, bold text, paragraph end, image (got %d)" % runs.size())
	if runs.size() == 4:
		var f0: GfxTextFmt = runs[0][1]
		check(runs[0][0] == "Hi & " and f0.size == 20.0 and f0.align == "center" and f0.color == Color8(255, 0, 0), "HTML font/align/entity")
		check((runs[1][1] as GfxTextFmt).bold and runs[1][0] == "bye", "HTML <b>")
		check(runs[2][0] == "
" and runs[3][0] == null and runs[3][2]["src"] == "button_1", "HTML </p> + <img>")
	var gen := GfxHtml.generate([["A", base, null]], base)
	check(gen.begins_with("<P ALIGN=\"LEFT\"><FONT FACE=\"$Font2\""), "htmlText generation in Flash's shape")

func synthetic_tess() -> void:
	# a 10x10 square with a 4x4 hole (even-odd), area 84
	var segs := PackedFloat64Array([0, 0, 10, 0, 10, 0, 10, 10, 10, 10, 0, 10, 0, 10, 0, 0,
		3, 3, 7, 3, 7, 3, 7, 7, 7, 7, 3, 7, 3, 7, 3, 3])
	var tris := GfxTess.triangulate(segs, true)
	var area := 0.0
	for i in range(0, tris.size(), 3):
		area += absf((tris[i + 1] - tris[i]).cross(tris[i + 2] - tris[i])) * 0.5
	check(is_equal_approx(area, 84.0), "tessellation: square with hole area 84 (got %s)" % area)

# ---------------------------------------------------------------------------

## Pause menu settings: pausemenu.xml contexts and the launch arguments the rows write
## (scratch files, never the player's own).
func synthetic_prefs() -> void:
	var on := {"x64": true, "InSP": true}
	check(PauseMenuXml.contexts_match("*ALL*,x64", on) and not PauseMenuXml.contexts_match("*NONE*,x64", on)
		and PauseMenuXml.contexts_match("*NONE*,StreamingBuild,*ALL*,x64", on)
		and not PauseMenuXml.contexts_match("*ALL*,x64,PS4", on) and PauseMenuXml.contexts_match("", on),
		"pausemenu contexts: *ALL* / *NONE* / mixed")
	QuestPrefs.ARGS_OVERRIDE = "user://test_ui_args.txt"
	QuestPrefs.CFG_OVERRIDE = "user://test_ui_prefs.cfg"
	for f in [QuestPrefs.ARGS_OVERRIDE, QuestPrefs.CFG_OVERRIDE]:
		if FileAccess.file_exists(f):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(f))
	var p := QuestPrefs.new()
	p.load_all()
	p.set_value(QuestPrefs.PREF_GFX_PRESET, 3)   # (Very Low, Low, Normal, High: Quality.ORDER)
	p.set_value("PREF_GFX_TEXTURE_QUALITY", 2)
	p.set_value("PREF_GFX_CITY_DENSITY", 0)
	p.set_value("PREF_GFX_GRASS_QUALITY", 0)
	var restart := p.set_value("PREF_GFX_SHADER_QUALITY", 1)
	var a := QuestPrefs.read_args()
	check("--quality=high" in a and Quality.PRESET_NAMES_ARG in a and "--tex-min=512" in a and "--no-population" in a and "--no-grass" in a
		and "--vertex-lighting" in a and restart, "prefs: Graphics rows write their launch arguments (%s)" % [a])
	p.set_value("PREF_GFX_CITY_DENSITY", 6)
	a = QuestPrefs.read_args()
	check("--pop-density=0.6" in a and not "--no-population" in a, "prefs: density slider replaces its argument")
	p.restore([QuestPrefs.PREF_GFX_PRESET, "PREF_GFX_POST_FX", "PREF_GFX_TEXTURE_QUALITY", "PREF_GFX_CITY_DENSITY", "PREF_GFX_GRASS_QUALITY", "PREF_GFX_SHADER_QUALITY"])
	check(QuestPrefs.read_args().is_empty(), "prefs: Restore Defaults clears the page's arguments")
	# the Very Low / Low levels below Normal
	p.set_value(QuestPrefs.PREF_GFX_PRESET, 0)
	p.set_value("PREF_GFX_TEXTURE_QUALITY", 1)
	p.set_value("PREF_GFX_SHADER_QUALITY", 0)
	var shadows_restart := p.set_value("PREF_GFX_SHADOW_QUALITY", 0)
	p.set_value("PREF_GFX_REFLECTION_QUALITY", 1)
	a = QuestPrefs.read_args()
	check("--quality=very_low" in a and "--tex-min=256" in a and "--vlit-cutout" in a and "--no-shadows" in a
		and "--reflections=1" in a and not shadows_restart, "prefs: Very Low / Low levels write their arguments; shadows already off on the lowest preset: no restart (%s)" % [a])
	p.set_value("PREF_GFX_SHADOW_QUALITY", 2)
	a = QuestPrefs.read_args()
	check("--shadow-atlas=1024" in a and not "--no-shadows" in a, "prefs: Shadow Quality Normal is the 1024 atlas again")
	check(LaunchGuard.filter(a, 1).size() == 2 and "--quality=very_low" in LaunchGuard.filter(a, 1) and Quality.PRESET_NAMES_ARG in LaunchGuard.filter(a, 1),
		"prefs: the launch guard drops every new argument but the preset (and its names marker)")
	p.restore([QuestPrefs.PREF_GFX_PRESET, "PREF_GFX_POST_FX", "PREF_GFX_TEXTURE_QUALITY", "PREF_GFX_SHADER_QUALITY", "PREF_GFX_SHADOW_QUALITY", "PREF_GFX_REFLECTION_QUALITY"])
	synthetic_graphics_preset(p)
	# a prefs file from before the levels: its indices move up
	var old_cfg := ConfigFile.new()
	old_cfg.set_value("prefs", "PREF_GFX_POST_FX", 1)
	old_cfg.set_value("prefs", "PREF_GFX_SHADER_QUALITY", 0)
	old_cfg.set_value("prefs", "PREF_SFX_VOLUME", 4)
	old_cfg.save(QuestPrefs.CFG_OVERRIDE)
	var p2 := QuestPrefs.new()
	p2.load_all()
	check(p2.get_value("PREF_GFX_POST_FX") == 3 and p2.get_value("PREF_GFX_SHADER_QUALITY") == 1 and p2.get_value("PREF_SFX_VOLUME") == 4,
		"prefs: an older prefs file is moved up past the new levels")
	var p3 := QuestPrefs.new()
	p3.load_all()
	check(p3.get_value("PREF_GFX_POST_FX") == 3, "prefs: the move happens once")
	QuestPrefs.ARGS_OVERRIDE = ""
	QuestPrefs.CFG_OVERRIDE = ""

## The Graphics Preset row (QuestPrefs.PREF_GFX_PRESET, user-approved 10-28) and the preset names (Quality.OLD_NAMES).
func synthetic_graphics_preset(p: QuestPrefs) -> void:
	# each level sets every row it covers to that level's values, and shows the level
	var all_ok := true
	for lvl in Quality.ORDER.size():
		p.set_value("PREF_GFX_TEXTURE_QUALITY", 0 if lvl != 0 else 4)   # (a row off the level first)
		var restart := p.set_value(QuestPrefs.PREF_GFX_PRESET, lvl)
		var a := QuestPrefs.read_args()
		var rows_ok := true
		for pref in QuestPrefs.PRESET_ROWS:
			if p.get_value(pref) != QuestPrefs.level_value(pref, lvl):
				rows_ok = false
				printerr("  %s: %s shows %d, level %d" % [Quality.ORDER[lvl], pref, p.get_value(pref), QuestPrefs.level_value(pref, lvl)])
		var ok: bool = rows_ok and restart and p.get_value(QuestPrefs.PREF_GFX_PRESET) == lvl and p.preset() == Quality.ORDER[lvl] \
			and " ".join(a) == "--quality=%s %s" % [Quality.ORDER[lvl], Quality.PRESET_NAMES_ARG]
		check(ok, "graphics preset %s: every row at the level, only the preset written (%s)" % [Quality.ORDER[lvl], " ".join(a)])
		all_ok = all_ok and ok
	# the level tables: a fresh install of each preset (Very Low ... Ultra)
	var want := {
		"PREF_GFX_POST_FX": [0, 1, 2, 3, 4, 5], "PREF_GFX_TEXTURE_QUALITY": [0, 1, 2, 3, 4, 4],
		"PREF_GFX_SHADER_QUALITY": [0, 0, 1, 1, 3, 3], "PREF_GFX_SHADOW_QUALITY": [0, 0, 0, 3, 3, 3],
		"PREF_GFX_SHADOW_SOFTNESS": [2, 2, 2, 1, 2, 2], "PREF_GFX_PARTICLES_QUALITY": [0, 0, 0, 2, 2, 2],
		"PREF_GFX_GRASS_QUALITY": [0, 0, 1, 1, 2, 3], "PREF_GFX_FXAA": [0, 0, 0, 0, 0, 1], "PREF_GFX_MSAA": [1, 1, 1, 1, 1, 1],
		"PREF_GFX_REFLECTION_QUALITY": [0, 1, 2, 2, 2, 2], "PREF_GFX_CITY_DENSITY": [5, 7, 10, 10, 10, 10],
		"PREF_GFX_DIST_SCALE": [2, 3, 3, 5, 9, 10], "PREF_ADV_GFX_MAX_LOD": [2, 2, 3, 4, 6, 10],
		"PREF_GFX_SCALING": [1, 2, 2, 3, 4, 0], "QC_PREF_SPACEWARP": [0, 0, 0, 0, 0, 0],
		# High: softness 1 and scaling x0.75 (cut A, user OK 10-29). Perf round 72 on High (2): the game's presets.meta (off at every tier); Ultra the reference captures' x16
		"PREF_GFX_ANISOTROPIC_FILTERING": [0, 0, 0, 0, 0, 4]}
	var tab_ok := true
	for pref in want:
		for lvl in 6:
			if QuestPrefs.level_value(pref, lvl) != int(want[pref][lvl]):
				tab_ok = false
				printerr("  table %s level %d: %d, want %d" % [pref, lvl, QuestPrefs.level_value(pref, lvl), want[pref][lvl]])
	check(tab_ok and want.size() == QuestPrefs.PRESET_ROWS.size(), "graphics preset: the level tables (one per row, scripts/core/quality.gd)")
	# a row changed afterwards: Custom; back at the level's value: the level again; a level again resets every row
	p.set_value(QuestPrefs.PREF_GFX_PRESET, 2)
	p.set_value("PREF_GFX_MSAA", 0)
	check(p.get_value(QuestPrefs.PREF_GFX_PRESET) == QuestPrefs.PRESET_CUSTOM and "--msaa=0" in QuestPrefs.read_args(), "graphics preset: a row changed -> Custom")
	p.set_value("PREF_GFX_MSAA", 1)
	check(p.get_value(QuestPrefs.PREF_GFX_PRESET) == 2, "graphics preset: the row back at the level's value -> the level")
	p.set_value("PREF_GFX_POST_FX", 5)
	check(p.get_value(QuestPrefs.PREF_GFX_PRESET) == QuestPrefs.PRESET_CUSTOM and p.preset() == "normal",
		"graphics preset: Post FX no longer chooses the preset (a row of its own -> Custom)")
	var before := QuestPrefs.read_args()
	check(not p.set_value(QuestPrefs.PREF_GFX_PRESET, QuestPrefs.PRESET_CUSTOM) and QuestPrefs.read_args() == before, "graphics preset: choosing Custom changes nothing")
	p.set_value(QuestPrefs.PREF_GFX_PRESET, 2)
	check(p.get_value(QuestPrefs.PREF_GFX_PRESET) == 2 and p.get_value("PREF_GFX_POST_FX") == 2 and p.get_value("PREF_GFX_MSAA") == 1,
		"graphics preset: choosing the level again resets every row")
	# the pause menu's unapplied changes (GfxPauseMenu.pending): a level chosen, then a row changed
	check(p.preset_row({QuestPrefs.PREF_GFX_PRESET: 4}) == 4 and p.preset_row({QuestPrefs.PREF_GFX_PRESET: 4, "PREF_GFX_FXAA": 1}) == QuestPrefs.PRESET_CUSTOM
		and p.preset_row({"PREF_GFX_FXAA": 1}) == QuestPrefs.PRESET_CUSTOM and p.preset_row({"PREF_GFX_FXAA": 0}) == 2,
		"graphics preset: pending changes shown (level, then Custom)")
	# old names: an arguments file from before 10-28 ("low" was the menu's High)
	check(Quality.preset_from(PackedStringArray(["--quality=low"])) == "high" and Quality.preset_from(PackedStringArray(["--quality=high"])) == "ultra"
		and Quality.preset_from(PackedStringArray(["--quality=fast"])) == "normal" and Quality.preset_from(PackedStringArray(["--quality=lowest"])) == "very_low"
		and Quality.preset_from(PackedStringArray(["--quality=lower"])) == "low" and Quality.preset_from(PackedStringArray(["--quality=medium"])) == "very_high",
		"preset names: an old name without the marker is migrated")
	check(Quality.preset_from(PackedStringArray(["--quality=low", Quality.PRESET_NAMES_ARG])) == "low"
		and Quality.preset_from(PackedStringArray([Quality.PRESET_NAMES_ARG, "--quality=high"])) == "high"
		and Quality.preset_from(PackedStringArray(["--quality=normal"])) == "normal" and Quality.preset_from(PackedStringArray(["--quality=ultra"])) == "ultra"
		and Quality.preset_from(PackedStringArray(["--quality=fast", Quality.PRESET_NAMES_ARG])) == "" and Quality.preset_from(PackedStringArray(["--world=quest"])) == "",
		"preset names: marked lists are new names; new-only names need no marker; an old name under the marker is unknown")
	check(" ".join(Quality.migrate_args(PackedStringArray(["--world=quest", "--quality=low", "--msaa=2"]))) == "--world=quest --quality=high --msaa=2 " + Quality.PRESET_NAMES_ARG
		and " ".join(Quality.migrate_args(PackedStringArray(["--world=quest"]))) == "--world=quest",
		"preset names: migrate_args rewrites the preset and adds the marker")
	_write_test_file(QuestPrefs.ARGS_OVERRIDE, "--world=quest --quality=low --msaa=2")
	var old := QuestPrefs.new()
	old.load_all()
	check(old.preset() == "high" and old.get_value("PREF_GFX_MSAA") == 1, "preset names: an old arguments file's \"low\" reads as High")
	old.set_value("PREF_GFX_FXAA", 1)
	var line := FileAccess.get_file_as_string(QuestPrefs.ARGS_OVERRIDE)
	var again := QuestPrefs.new()
	again.load_all()
	check(line.contains("--quality=high") and line.contains(Quality.PRESET_NAMES_ARG) and again.preset() == "high",
		"preset names: written back in the new names with the marker (%s)" % line)
	again.set_value(QuestPrefs.PREF_GFX_PRESET, 1)
	var third := QuestPrefs.new()
	third.load_all()
	check(third.preset() == "low" and third.get_value(QuestPrefs.PREF_GFX_PRESET) == 1, "preset names: new names round trip (Low stays Low)")
	check(int(third.cfg.get_value("meta", "preset_names", 0)) == QuestPrefs.PRESET_NAMES_VERSION, "preset names: the prefs file's version key")
	third.restore([QuestPrefs.PREF_GFX_PRESET] + QuestPrefs.PRESET_ROWS)

func _write_test_file(path: String, s: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(s)
	f.close()

## Synthetic controls.xml / spstatssetupui.xml (the files' shapes, made-up labels) and the
## TextField position semantics the pause menu relies on.
func synthetic_pause_pages() -> void:
	var cpath := "user://test_controls.xml"
	var f := FileAccess.open(cpath, FileAccess.WRITE)
	f.store_string("<controls display_duration=\"2500\"><context scheme=\"S\"><labelgroups>"
		+ "<labelgroup id=\"0\"><label>A0</label><label>A1</label></labelgroup>"
		+ "<labelgroup id=\"1\"><label>B0</label><label context=\"C_OFF\">BX</label><label context=\"C_ON\">B1</label><label>B2</label></labelgroup>"
		+ "</labelgroups><controlgroups><control type=\"0\"><input labelgroup_id=\"1\" /><input labelgroup_id=\"0\" /></control>"
		+ "</controlgroups></context></controls>")
	f.close()
	var spath := "user://test_stats.xml"
	f = FileAccess.open(spath, FileAccess.WRITE)
	f.store_string("<StatsSetup><stats><Category label=\"CAT1\"><stat name=\"S1\" type=\"bar\" visible=\"ALWAYS_VISIBLE\" details=\"D1\" />"
		+ "<stat name=\"S2\" type=\"fraction\" visible=\"AFTER_INCREMENT\" characterStat=\"false\"><ReplaceLabel minValue=\"0\" maxValue=\"5\" label=\"5\" rawNumber=\"true\" /></stat>"
		+ "</Category></stats></StatsSetup>")
	f.close()
	var pp := PauseMenuPages.new()
	pp._load_controls(cpath)
	pp._load_stats(spath)
	var ctx := {"C_ON": true}
	check(pp.display_duration_ms == 2500 and pp.control_labels("S", 0, 0, ctx) == ["B0", "A0"]
		and pp.control_labels("S", 0, 1, ctx) == ["B1", "A1"] and pp.control_labels("S", 0, 3, ctx) == ["B0", "A1"]
		and pp.control_screens("S", ctx) == 3, "controls.xml: callouts per control screen, label contexts, screen count")
	var cats := pp.stat_categories
	check(cats.size() == 1 and cats[0]["label"] == "CAT1" and (cats[0]["stats"] as Array).size() == 2
		and cats[0]["stats"][0]["details"] == "D1" and not cats[0]["stats"][1]["character"]
		and cats[0]["stats"][1]["replace"] == [[0, 5, "5", true]], "spstatssetupui.xml: categories, stats, ReplaceLabel")
	check(GfxPauseMenu._thousands(30563) == "30,563" and GfxPauseMenu._thousands(-1234567) == "-1,234,567", "stats: cash grouping")
	var tf := GfxTextField.new()
	tf.rect = Rect2(-2, -2, 100, 20)
	tf.set_x(5.0)
	check(is_equal_approx(tf.matrix.origin.x, 7.0) and is_equal_approx(tf.get_x(), 5.0), "TextField._x is the field box's corner")

## The game's pausemenu.xml (skipped when not exported): the Settings pages this build shows.
func pause_menu_data() -> void:
	if not PauseMenuXml.available():
		print("skip pause menu data: gamedata/ui/pausemenu.xml not exported")
		return
	var d := PauseMenuXml.get_data()
	var pages: Array = []
	for it in d.visible_items("MENU_UNIQUE_ID_SETTINGS", GfxPauseMenu.CONTEXTS):
		if not str(it["text"]).is_empty():
			pages.append(it["text"])
	check(pages == ["PM_PANE_GPC", "PM_PANE_MCON", "PM_PANE_KEYS", "PM_PANE_AUD", "PM_PANE_CAM", "PM_PANE_DIS",
		"PM_PANE_GFX", "PM_PANE_AGFX", "MO_VOUT", "PM_PANE_FEE", "PM_PANE_RPY", "PM_PANE_SAV"],
		"pausemenu.xml: the 12 Settings pages of ui_pause_settings_* (%s)" % [pages])
	check((d.options.get("MENU_OPTION_GFX_MSAA", []) as Array).size() == 4, "pausemenu.xml: MSAA values Off / X2 / X4 / X8")

func game_movies() -> void:
	if not DirAccess.dir_exists_absolute(GfxLibrary.root + "/movies"):
		print("skip game movies: gamedata/ui not exported")
		return
	var names: Array = []
	for f in DirAccess.get_files_at(GfxLibrary.root + "/movies"):
		if f.ends_with(".json"):
			names.append(f.get_basename())
	names.sort()
	for n in names:
		var p := GfxPlayer.new()
		if n.begins_with("pause_menu_pages_"):
			# pages are child movies of the pause menu: the shared components' classes come first
			for dep in GfxPlayer.PAUSE_PAGE_DEPENDENCIES.get(n, GfxPlayer.PAUSE_PAGE_BASE):
				p.preload_classes(dep)
		var ok := p.load_movie(n)
		for i in 10:
			p.tick(1.0 / 30.0)
		var errs: Array = []
		for e in p.vm.errors:
			# a page standing alone has no pause_menu_sp_content parent to tell (this._parent._parent._parent.TIMELINE)
			if n.begins_with("pause_menu_pages_") and (e as String).begins_with("method LOADED_PAGE called on undefined"):
				continue
			errs.append(e)
		check(ok and errs.is_empty(), "movie %s loads and runs frame 1 (errors: %s)" % [n, errs.slice(0, 6)])
		if n == "cellphone_ifruit":
			_phone(p)
		p.free()

func _game_ui() -> void:
	# the VR assembly builds (phone on a panel, radar on the HUD panel) and the pause map renders
	var ui := _ui
	check(ui.phone != null and ui.phone.movie_def != null and ui.phone_panel != null, "GameUi: phone movie on a 3D panel")
	check(ui.radar != null and ui.hud_panel != null and ui.radar.main != null, "GameUi: radar on the HUD panel")
	if ui.radar == null or ui.radar.main == null:
		return
	check(ui.radar.map_clip != null, "radar: map clip registered (mapContainer.map)")
	check(ui.radar.main.vm.errors.is_empty() and ui.radar.fg.vm.errors.is_empty(),
		"radar movies run without AS errors (%s %s)" % [ui.radar.main.vm.errors.slice(0, 4), ui.radar.fg.vm.errors.slice(0, 4)])
	var m := GfxMapData.get_map()
	check(m.tiles.size() == 65 and m.layers.size() >= 4, "vector map: 65 tiles, %d layers" % m.layers.size())
	ui.show_pause(true)
	check(ui.pause != null and ui.pause.header != null and ui.pause.header.vm.errors.is_empty(), "pause map: header built without AS errors")
	_bridge(ui)

## The script bridge against the UI_CALL_SURFACE contract, with a stand-in ScriptHost.
func _bridge(ui: GameUi) -> void:
	var FakeHost := GDScript.new()
	FakeHost.source_code = "extends Node
signal ui_called(kind: String, data: Dictionary)
var ui_responder: Object = null
"
	FakeHost.reload()
	var host: Node = FakeHost.new()
	root.add_child(host)
	var br := GfxScriptBridge.new()
	br.game_ui = ui
	root.add_child(br)
	br.attach(host)
	check(host.get("ui_responder") == br, "bridge: registers as ScriptHost.ui_responder")
	check(GfxScriptBridge.blip_linkage(0) == "radar_higher" and GfxScriptBridge.blip_linkage(1) == "radar_level",
		"bridge: blip sprite ids from minimap.gfx Blips.getListOfBlips (%s, %s)" % [GfxScriptBridge.blip_linkage(0), GfxScriptBridge.blip_linkage(1)])
	host.ui_called.emit("movie_request", {"kind": "movie_request", "frame": 1, "movie": "INSTRUCTIONAL_BUTTONS", "handle": 7})
	check(br.ui_query("HAS_SCALEFORM_MOVIE_LOADED", [7, "INSTRUCTIONAL_BUTTONS"]) == true, "bridge: HAS_SCALEFORM_MOVIE_LOADED")
	host.ui_called.emit("movie_method", {"kind": "movie_method", "frame": 1, "movie": 7, "method": "GET_NUMBER_OF_ROWS", "args": [], "returns": true, "ret_id": 3})
	check(br.ui_query("IS_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_READY", [3]) == true, "bridge: method return value stored under ret_id")
	host.ui_called.emit("blip_add", {"kind": "blip_add", "frame": 1, "handle": 5, "call": "ADD_BLIP_FOR_COORD", "pos": [-300.0, -300.0, 30.0]})
	host.ui_called.emit("blip_set", {"kind": "blip_set", "frame": 1, "handle": 5, "call": "SET_BLIP_SPRITE", "args": [73]})
	br._push_blips()
	check(ui.pause.blip_list.size() == 1 and ui.pause.blip_list[0][1] == Vector2(-300, -300),
		"bridge: script blips reach the pause map (%s)" % [ui.pause.blip_list])
	host.ui_called.emit("movie_request", {"kind": "movie_request", "frame": 1, "movie": ui.phone.movie_def.name.to_upper(), "handle": 9})
	check(br.movies.has(9) and br.movies[9]["player"] == ui.phone, "bridge: the cellphone scripts drive the phone in the hand")
	host.ui_called.emit("conversation", {"kind": "conversation", "frame": 1, "call": "start", "phone": true, "lines": 1, "block": "arm1aud"})
	check(br.in_call and ui.phone_up, "bridge: a phone call raises the phone")
	host.ui_called.emit("text", {"kind": "subtitle", "frame": 1, "label": "X", "text": "~z~This is a test subtitle.", "ms": 2000, "conversation": true})
	check(br.subtitle == "~z~This is a test subtitle." and br.subtitles != null, "bridge: subtitle line shown")
	host.ui_called.emit("conversation", {"kind": "conversation", "frame": 1, "call": "end", "phone": true})
	check(not br.in_call and br.subtitle == "", "bridge: call end clears the subtitle")
	host.ui_called.emit("hud", {"kind": "hud", "frame": 1, "call": "SET_FRONTEND_ACTIVE", "args": [false]})
	check(br.ui_query("IS_PAUSE_MENU_ACTIVE", []) == false, "bridge: SET_FRONTEND_ACTIVE closes the pause menu")
	# the story path's calls as ScriptHost sends them (kind "text", the text command's kind in "type")
	host.ui_called.emit("text", {"kind": "text", "type": "help", "frame": 2, "label": "AM_H_FCAL1", "parts": [], "args": [0, 1, 1, -1]})
	check(br.help_text.contains("Simeon's call") and br.help != null and br.help.text != "",
		"bridge: looped help text from the game's text table (%s)" % br.help_text)
	check(br.ui_query("IS_THIS_HELP_MESSAGE_BEING_DISPLAYED", ["AM_H_FCAL1", []]) == true, "bridge: IS_THIS_HELP_MESSAGE_BEING_DISPLAYED")
	host.ui_called.emit("hud", {"kind": "hud", "frame": 2, "call": "CLEAR_HELP", "args": [true]})
	check(br.help_text == "", "bridge: CLEAR_HELP")
	check(GfxText.compose("STRING", [{"label": "CELL_127"}]) == "Simeon" and GfxText.compose("STRING", ["Lamar"]) == "Lamar",
		"text: STRING components (label / literal)")
	check(GfxText.strip_buttons("Press ~INPUT_CELLPHONE_SELECT~ to answer") == "Press A to answer", "text: ~INPUT~ -> Touch button")
	check(GfxText.strip_buttons("Hold ~INPUT_VEH_HEADLIGHT~ to drop off the vehicle.") == "Hold R-stick to drop off the vehicle.", "text: the tow release on the right stick click (missions round 18)")
	# the phone: the cellphone scripts' movie goes to the hand, the call view rings, the call answers
	host.ui_called.emit("movie_request", {"kind": "movie_request", "frame": 3, "movie": "cellphone_badger", "handle": 21})
	check(ui.phone != null and ui.phone.movie_def.name == "cellphone_badger" and ui.phone_up and br.phone_movie == "cellphone_badger",
		"bridge: the requested cellphone movie is the phone in the hand")
	host.ui_called.emit("movie_method", {"kind": "movie_method", "frame": 3, "movie": "cellphone_badger", "handle": 21,
		"method": "SET_DATA_SLOT", "args": [4, 0, 2, {"gxt": "CELL_127", "parts": []}, {"gxt": "CELL_327", "parts": []},
		{"gxt": "CELL_217", "parts": []}, {"gxt": "CELL_127", "parts": []}]})
	host.ui_called.emit("movie_method", {"kind": "movie_method", "frame": 3, "movie": "cellphone_badger", "handle": 21,
		"method": "DISPLAY_VIEW", "args": [4]})
	# calling a method the clip lacks is a silent no-op in Flash (createTransition's SHOW on CALLSCREEN): the VM only notes it
	var errs: Array = []
	for e in ui.phone.vm.errors:
		if not e.contains("not found on"):
			errs.append(e)
	check(br.ringing and errs.is_empty(), "bridge: the call view rings (errors %s)" % [errs.slice(0, 4)])
	host.ui_called.emit("conversation", {"kind": "conversation", "frame": 4, "call": "start", "phone": true, "lines": 1})
	check(not br.ringing and br.in_call, "bridge: the call's conversation answers it")
	host.ui_called.emit("conversation", {"kind": "conversation", "frame": 5, "call": "end", "phone": true})
	check(ui.phone_up, "bridge: the phone stays out while the scripts hold its movie")
	host.ui_called.emit("movie_method", {"kind": "movie_method", "frame": 6, "movie": "cellphone_badger", "handle": 21,
		"method": "SHUTDOWN_MOVIE", "args": []})
	check(not ui.phone_up and br.phone_movie == "", "bridge: SHUTDOWN_MOVIE puts the phone away")
	# DISPLAY_RADAR and radar blips
	host.ui_called.emit("hud", {"kind": "hud", "frame": 7, "call": "DISPLAY_RADAR", "args": [0]})
	check(not ui.radar.visible, "bridge: DISPLAY_RADAR(false) hides the radar")
	host.ui_called.emit("hud", {"kind": "hud", "frame": 7, "call": "DISPLAY_RADAR", "args": [1]})
	check(ui.radar.visible, "bridge: DISPLAY_RADAR(true) shows it")
	host.ui_called.emit("blip_add", {"kind": "blip_add", "frame": 8, "handle": 30, "call": "ADD_BLIP_FOR_COORD", "pos": [-34.1, -1095.2, 25.4]})
	br._push_blips()
	check(ui.radar.blip_list.size() >= 1, "bridge: script blips reach the radar (%d)" % ui.radar.blip_list.size())
	# GPS route over the game's road graph (Legion Square -> Simeon's dealership)
	if PopData.exists():
		var t0 := Time.get_ticks_msec()
		var rt := GfxGps.route(Vector2(195.0, -934.0), Vector2(-34.1, -1095.2))
		var ok := rt.size() > 3 and rt[0].distance_to(Vector2(195.0, -934.0)) < 80.0 and rt[rt.size() - 1].distance_to(Vector2(-34.1, -1095.2)) < 120.0
		var length := 0.0
		for i in rt.size() - 1:
			length += rt[i].distance_to(rt[i + 1])
		check(ok, "gps: road route Legion Square -> Simeon's (%d points, %.0f m, %d ms)" % [rt.size(), length, Time.get_ticks_msec() - t0])
		ui.radar.set_route(rt, Color.YELLOW)
		check(ui.radar.route.size() == rt.size(), "gps: route on the radar")

func _phone(p: GfxPlayer) -> void:
	p.vm.errors.clear()
	p.call_method("SET_THEME", [1.0])
	p.call_method("SET_TITLEBAR_TIME", [12.0, 45.0, "MON"])
	p.call_method("SET_SLEEP_MODE", [false])
	p.call_method("SET_SOFT_KEYS", [1.0, true, 4.0])
	p.call_method("SET_DATA_SLOT", [1.0, 0.0, 2.0, "Contacts"])
	p.call_method("DISPLAY_VIEW", [1.0, 0.0])
	for i in 30:
		p.tick(1.0 / 60.0)
	check(p.vm.errors.is_empty(), "phone accepts SET_THEME/SET_TITLEBAR_TIME/SET_DATA_SLOT/DISPLAY_VIEW (errors: %s)" % [p.vm.errors.slice(0, 8)])

class GfxPlayerStub:
	var vm: Avm1
	var dirty := false
	var root: GfxSprite
	func _init(p_vm: Avm1) -> void:
		vm = p_vm
	func queue_actions(_c: Variant, _d: Variant, _b: int) -> void:
		pass
	func queue_event(_c: Variant, _e: String) -> void:
		pass
	func auto_name() -> String:
		return "instance"
	func now_msec() -> float:
		return 0.0
