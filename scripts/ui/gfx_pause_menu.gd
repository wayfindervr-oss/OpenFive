class_name GfxPauseMenu
extends Node2D
## The story-mode pause menu (FE_MENU_VERSION_SP_PAUSE) on a 1280 x 720 virtual screen, run
## the way the game runs it: the game's own movies (pause_menu_header,
## pause_menu_sp_content and the page movies it loads, pause_menu_instructional_buttons),
## the game's own menu definition (pausemenu.xml: tabs, Settings pages, rows, value lists,
## contexts, button prompts) and the game's own text. This script plays the part of the
## game's native CPauseMenu: it answers the content movie's ExternalInterface calls
## (LAYOUT_CHANGED, SET_PAUSE_MENU_PREF, CALL_METHOD_ON_MOVIE, EXIT_PAUSE_MENU ...) and fills
## the columns with SET_DATA_SLOT as the native code does.
##  * MAP tab: GfxPauseMap (header, map, instructional buttons) as before;
##  * other tabs: the content movie at pausemenu.xml PAUSE_MENU_SP_CONTENT (0.162, 0.222),
##    authored 1:1 for 1280 x 720, loading the tab's page movie (cGfxFilename);
##  * SETTINGS: the 12 pages of MENU_UNIQUE_ID_SETTINGS that this build shows (contexts
##    x64, InSP, ReplayEditor, Final), each page's rows from its MenuItems; rows wired to the
##    engine are listed in QuestPrefs.ENGINE, the others are shown and inert.
## Input (GameUi maps the Quest controllers and the keyboard to these, as the game maps its
## frontend inputs): up / down / left / right, accept, back, tab_left / tab_right (LB / RB),
## apply (INPUT_FRONTEND_X: Apply Changes on the Graphics pages).

signal closed
## GAME > Load Game: a save chosen and the game's "Are you sure you want to load ..." confirmed
signal load_chosen(slot: String)
## GAME > New Game confirmed
signal new_game_chosen
## the save menu (version SAVEGAME): the slot chosen and confirmed, "" = backed out (cancelled)
signal save_chosen(slot: String)

## pausemenu.xml MenuVersions: the story pause menu, and the scripts' save menu (savegame_bed, save_anywhere)
const SP_PAUSE := "FE_MENU_VERSION_SP_PAUSE"
const SAVEGAME := "FE_MENU_VERSION_SAVEGAME"
## the version's InitialScreen (its tabs) and MenuHeader
const VERSIONS := {
	SP_PAUSE: {"header": "MENU_UNIQUE_ID_HEADER", "title": "PM_PAUSE_HDR"},
	SAVEGAME: {"header": "MENU_UNIQUE_ID_HEADER_SAVE_GAME", "title": "PM_SG_PAUSE"},
}
var version := SP_PAUSE

const SCREEN := Vector2(1280, 720)
const CONTENT_POS := Vector2(0.162, 0.222)    # pausemenu.xml MovieSettings PAUSE_MENU_SP_CONTENT
## pause_menu_sp_content's PauseMenuLUT (menu state ids the movies use)
const LUT := {
	"MENU_UNIQUE_ID_MAP": 1000, "MENU_UNIQUE_ID_INFO": 1001, "MENU_UNIQUE_ID_FRIENDS": 1002,
	"MENU_UNIQUE_ID_GALLERY": 1003, "MENU_UNIQUE_ID_GAME": 1005, "MENU_UNIQUE_ID_SETTINGS": 1006,
	"MENU_UNIQUE_ID_STATS": 1010, "MENU_UNIQUE_ID_STORE": 1018, "MENU_UNIQUE_ID_SETTINGS_AUDIO": 1022,
	"MENU_UNIQUE_ID_SETTINGS_DISPLAY": 1023, "MENU_UNIQUE_ID_SETTINGS_CONTROLS": 1024,
	"MENU_UNIQUE_ID_SETTINGS_SAVEGAME": 1032, "MENU_UNIQUE_ID_MISSION_CREATOR": 1042,
	"MENU_UNIQUE_ID_SETTINGS_LIST": 1051, "MENU_UNIQUE_ID_SETTINGS_FEED": 1093,
	"MENU_UNIQUE_ID_SETTINGS_FACEBOOK": 1110, "MENU_UNIQUE_ID_SETTINGS_SIXAXIS": 1132,
	"MENU_UNIQUE_ID_SETTINGS_CAMERA": 1136, "MENU_UNIQUE_ID_SETTINGS_VIDEO": 1137,
	"MENU_UNIQUE_ID_SETTINGS_GRAPHICS": 1138, "MENU_UNIQUE_ID_SETTINGS_VOICE_CHAT": 1139,
	"MENU_UNIQUE_ID_SETTINGS_MISC_CONTROLS": 1140, "MENU_UNIQUE_ID_SETTINGS_REPLAY": 1146,
	"MENU_UNIQUE_ID_REPLAY_EDITOR": 1147, "MENU_UNIQUE_ID_KEYMAP": 1148,
	"MENU_UNIQUE_ID_SETTINGS_FIRST_PERSON": 1151, "MENU_UNIQUE_ID_SETTINGS_AGE_ASSURANCE": 1161,
	"MENU_UNIQUE_ID_HOME_MISSION": 1015, "MENU_UNIQUE_ID_HOME_HELP": 1019, "MENU_UNIQUE_ID_HOME_BRIEF": 1020,
	"MENU_UNIQUE_ID_HOME_FEED": 1021, "MENU_UNIQUE_ID_HOME_DIALOG": 1091, "MENU_UNIQUE_ID_HOME_NEWSWIRE": 1135,
	"MENU_UNIQUE_ID_STATS_CATEGORY": 1050, "MENU_UNIQUE_ID_STATS_LISTITEM": 1058,
	"MENU_UNIQUE_ID_NEW_GAME": 1025, "MENU_UNIQUE_ID_LOAD_GAME": 1026, "MENU_UNIQUE_ID_SAVE_GAME": 1027,
	"MENU_UNIQUE_ID_HEADER_SAVE_GAME": 1029, "MENU_UNIQUE_ID_SAVE_GAME_LIST": 1052,
	"MENU_UNIQUE_ID_REPLAY_MISSION": 1075, "MENU_UNIQUE_ID_REPLAY_MISSION_LIST": 1076,
	"MENU_UNIQUE_ID_REPLAY_MISSION_ACTIVITY": 1077, "MENU_UNIQUE_ID_REPLAY_RANDOM": 1133,
	"MENU_UNIQUE_ID_EXIT_TO_WINDOWS": 1143, "MENU_UNIQUE_ID_PROCESS_SAVEGAME": 1153,
	"MENU_UNIQUE_ID_IMPORT_SAVEGAME": 1155, "MENU_UNIQUE_ID_CREDITS": 1157, "MENU_UNIQUE_ID_LEGAL": 1158,
	"MENU_UNIQUE_ID_CREDITS_LEGAL": 1159,
	# not in the movies' table (the code's own id; any id the movies do not special-case works)
	"MENU_UNIQUE_ID_SETTINGS_ADVANCED_GFX": 1170,
}
## The build's active contexts (PC retail, story mode, Rockstar Editor present)
## (DisableNewswire: the PC story menu's BRIEF tab has no Newswire row, ui_pause_tabs_01)
const CONTEXTS := {"x64": true, "InSP": true, "ReplayEditor": true, "Final": true, "FB_Disabled": true,
	"NOT_ON_A_MISSION": true, "DisableNewswire": true}
## pause_menu_pages_settings PauseMenuSettingsTextItem types
const T_NONE := 0
const T_TEXT := 1
const T_SLIDER := 2
const T_RULED := 6
const T_EMPTY := 7
## GamePadConstants
const DPAD := {"up": 8, "down": 9, "left": 10, "right": 11}
const GFX_PAGES := ["MENU_UNIQUE_ID_SETTINGS_GRAPHICS", "MENU_UNIQUE_ID_SETTINGS_ADVANCED_GFX"]
## Rows QuestCity adds where the game's pages have no row for one of our options: VR-forced
## differences, justified in converter/FORMATS.md "VR differences (allowed)" and reported to
## the UI critic as such. [page, insert after row label, pref, label, option]. The label is
## ours; the value text (MO_OFF / MO_ON), the row widget and the font are the game's.
const EXTRA_ROWS := [
	# the Graphics Preset (user-approved 10-28; FORMATS "VR differences (allowed)" > "Graphics Preset"): "^" = the page's
	# first row. The level names and "Custom" are the game's text; the row label is ours (the game has no such row).
	["MENU_UNIQUE_ID_SETTINGS_GRAPHICS", "^", QuestPrefs.PREF_GFX_PRESET, "Graphics Preset", "MENU_OPTION_GFX_QUALITY"],
	["MENU_UNIQUE_ID_SETTINGS_ADVANCED_GFX", "GFX_SCALING", QuestPrefs.PREF_SPACEWARP, "Application SpaceWarp", "MENU_OPTION_DISPLAY_ON_OFF"],
	# Frame Pacing (user request 2026-11-07; FORMATS "VR differences (allowed)" > "Frame pacing"): Off / 45 fps @ 90 Hz /
	# 36 fps @ 72 Hz, a frame rate locked to half the display rate (scripts/core/frame_lock.gd). Values: the game's
	# "Off", ours for the two rates (no game list says them)
	["MENU_UNIQUE_ID_SETTINGS_ADVANCED_GFX", "GFX_SCALING", QuestPrefs.PREF_FRAME_PACING, "Frame Pacing", ""],
	# (the Refresh Rate row, 72 / 60 Hz, is not shown: the Quest 3 runtime offers apps 72 / 80 / 90 / 120 Hz only, no 60;
	# headset log 11-06. QuestPrefs.PREF_REFRESH_RATE and scripts/core/refresh_rate.gd stay for `--refresh-60` tests)
	["MENU_UNIQUE_ID_SETTINGS_CAMERA", "MO_FPS_VAC", QuestPrefs.PREF_VEH_ENTRY, "Animated Vehicle Entry", "MENU_OPTION_DISPLAY_ON_OFF"],
	# the first-person body (user-approved 2026-10-20): its two values are ours too (no game list says it)
	["MENU_UNIQUE_ID_SETTINGS_CAMERA", "MO_FPS_VAC", QuestPrefs.PREF_FP_BODY, "Body", ""],
	# the optional Realism: Fuel mode (user-approved 2026-10-20, not in GTA V; off by default): the game's Off / On list
	["MENU_UNIQUE_ID_SETTINGS_DISPLAY", "MO_HUD", QuestPrefs.PREF_REALISM_FUEL, "Realism: Fuel", "MENU_OPTION_DISPLAY_ON_OFF"],
	# the optional Online map extras mode (user-approved 2026-10-25, not in GTA V's story mode; off by default)
	["MENU_UNIQUE_ID_SETTINGS_DISPLAY", "MO_HUD", QuestPrefs.PREF_ONLINE_EXTRAS, "Online map extras", "MENU_OPTION_DISPLAY_ON_OFF"],
	# the optional World menu (user-approved 2026-10-26, not in GTA V; off by default): a hidden menu of world commands
	# (weather, time, the game's cheats ...), opened with the right grip held + the left menu button / F8 (world_menu.gd)
	["MENU_UNIQUE_ID_SETTINGS_DISPLAY", "MO_HUD", QuestPrefs.PREF_WORLD_MENU, "World menu", "MENU_OPTION_DISPLAY_ON_OFF"],
	# the FPS counter (user request 10-28; on by default): the game's Off / On list, our label
	["MENU_UNIQUE_ID_SETTINGS_DISPLAY", "MO_HUD", QuestPrefs.PREF_FPS_COUNTER, "FPS Counter", "MENU_OPTION_DISPLAY_ON_OFF"],
	# the optional Character switching mode (user-approved 2026-10-27; off by default): the game's own character wheel
	# and switch in free roam (scripts/switch/free_roam_switch.gd)
	["MENU_UNIQUE_ID_SETTINGS_DISPLAY", "MO_HUD", QuestPrefs.PREF_CHAR_SWITCH, "Character switching", "MENU_OPTION_DISPLAY_ON_OFF"],
	# the optional Physical reloading mode (user-approved 2026-11-05, not in GTA V; on by default as the user asked): the
	# VR hands drop the magazine, load a fresh one and rack the slide (scripts/combat/physical_reload_rig.gd)
	["MENU_UNIQUE_ID_SETTINGS_DISPLAY", "MO_HUD", QuestPrefs.PREF_PHYSICAL_RELOAD, "Physical reloading", "MENU_OPTION_DISPLAY_ON_OFF"],
	# the optional Hand pickup mode (user-approved 2026-11-17, not in GTA V; on by default as the user asked): the VR
	# hands take, carry and throw loose map props (scripts/physics/hand_pickup.gd)
	["MENU_UNIQUE_ID_SETTINGS_DISPLAY", "MO_HUD", QuestPrefs.PREF_HAND_PICKUP, "Hand pickup", "MENU_OPTION_DISPLAY_ON_OFF"],
	# the optional Self Radio volume match (user-approved 2026-10-30, not in GTA V; on by default as the user asked): the
	# player's tracks at the stations' loudness (GtaSelfRadio.track_gain_db), after the game's Self Radio Mode row
	["MENU_UNIQUE_ID_SETTINGS_AUDIO", "MO_UR_PLAYMODE", QuestPrefs.PREF_SR_LEVEL, "Self Radio Volume Match", "MENU_OPTION_DISPLAY_ON_OFF"],
]
## Game text known only by its hash (the tables store joaat): the restart prompt of the
## Graphics pages and its title.
const TXT_RESTART := "25de0acd"     # "In order for these settings to be applied, Grand Theft Auto V must be restarted ..."
const TXT_ALERT := "055144b8"       # "Alert"
const TXT_CUSTOM := "9d434155"      # "Custom" (the Graphics Preset row's last value)
## "You made changes but did not apply them. Would you like to apply them now? Selecting "No" will
## restore this menu to the last applied settings." (Back on a Graphics page with changes pending)
const TXT_UNAPPLIED := "76cdef83"

var map: GfxPauseMap
var content: GfxPlayer
var data: PauseMenuXml
var prefs: QuestPrefs
var tab := 0
var tab_screens: Array = []   # header tab -> MENU_UNIQUE_ID_* screen
var vr := false
## [character, line 2, line 3] for the header (GfxPauseMap.set_character)
var char_who: Array = []
## the column 1 rows on show: [{pref, item, values:Array, kind}]
var rows: Array = []
var page := ""                # the Settings page shown in column 1
var level := 0                # content depth (0 = tabs, 1 = left column, 2 = right column)
var pending: Dictionary = {}  # Graphics pages: pref -> value until Apply Changes
var warning := false          # the restart prompt is up
var log_external := false
var external_log: Array = []
var _pref_ids: Dictionary = {}   # uniqueID -> pref
var _ready_done := false

## The movies the menu's first opening loads (this one, its shared components, GfxPauseMap's header and buttons): GameUi
## has them parsed on a worker during the load (12-24; the tabs' pages, 8-19 ms each on the desktop, stay with their tabs).
const OPENING_MOVIES := ["pause_menu_sp_content", "pause_menu_shared_components", "pause_menu_shared_components_02",
	"pause_menu_shared_components_03", "pause_menu_header", "pause_menu_instructional_buttons"]

func _init() -> void:
	data = PauseMenuXml.get_data()
	prefs = QuestPrefs.get_prefs()

func _ready() -> void:
	map = GfxPauseMap.new()
	if char_who.size() == 3:
		map.set_character(char_who[0], char_who[1], char_who[2])
	if vr:
		map.cursor_pos = null
	var ver: Dictionary = VERSIONS.get(version, VERSIONS[SP_PAUSE])
	map.title_label = ver["title"]
	if version != SP_PAUSE:
		# the version's own tabs in the header (the save menu: SAVE alone)
		var labels := PackedStringArray()
		for it in data.visible_items(ver["header"], {"x64": true, "InSP": true}):
			labels.append(it["text"])
		map.tabs = labels
	add_child(map)
	content = GfxPlayer.new()
	content.clip_to_stage = false
	# GFx movie viewports sit on whole pixels (round 7: the STATS bar segments, the selected row's
	# crisp left / right edges at 285 / 680 and its partly covered top / bottom rows land on the
	# references' pixels only with the content's (285.12, 219.78) at (285, 220))
	var xf := get_global_transform_with_canvas()
	content.position = xf.affine_inverse() * (xf * (CONTENT_POS * SCREEN)).round()
	content.external_handler = _on_content_external
	add_child(content)
	if not content.load_movie("pause_menu_sp_content"):
		return
	# the shared components come in with the pages (their imports): after the content movie,
	# whose own classes (BaseScriptUI, PauseMenuContentBase ...) stay the ones in _global
	for dep in ["pause_menu_shared_components", "pause_menu_shared_components_02", "pause_menu_shared_components_03"]:
		content.preload_classes(dep)
	# tabs: MENU_UNIQUE_ID_HEADER's rows (the same list the header shows)
	tab_screens.clear()
	var ids: Array = []
	var files: Array = []
	for it in data.visible_items(ver["header"], {"x64": true, "InSP": true, "ReplayEditor": true}):
		var scr: String = it["unique"]
		tab_screens.append(scr)
		ids.append(float(LUT.get(scr, 1049)))
		var gfx: String = data.screens.get(scr, {}).get("gfx", "")
		# the MAP tab's map is drawn by GfxPauseMap (the game draws it natively too)
		if scr == "MENU_UNIQUE_ID_MAP" or not GfxLibrary.has_movie(gfx):
			gfx = ""
		files.append(gfx)
	content.vm.reset_steps()
	_route_header = false
	content.call_method("BUILD_MENU", ids)
	content.call_method("BUILD_MENU_GFX_FILES", files)
	_route_header = true
	_ready_done = true
	_show_tab(0)
	if version == SAVEGAME:
		_enter_save_list()

var _route_header := true
var _layout_uid := -1

## Tab by index (LB / RB): MENU_SECTION_JUMP, as the game's menu does on a tab change.
func _show_tab(i: int) -> void:
	tab = posmod(i, maxi(tab_screens.size(), 1))
	level = 0
	_clear_pending()
	var is_map: bool = tab_screens.is_empty() or tab_screens[tab] == "MENU_UNIQUE_ID_MAP"
	map.show_map(is_map)
	content.visible = not is_map
	# the warning panel (BRIEF's Mission text, ONLINE) belongs to the content, not the page
	if warning_tab:
		content.call_method("SHOW_WARNING_MESSAGE", [false])
		content.call_method("SHOW_COLUMN", [1.0, true])
		warning_tab = false
	info_pane = ""
	content.call_method("MENU_SECTION_JUMP", [float(tab), true, false])
	map.set_tab(tab)
	if not tab_screens.is_empty() and tab_screens[tab] == "MENU_UNIQUE_ID_MISSION_CREATOR":
		# ONLINE in story mode on PC without BattlEye: the content's full-width warning panel,
		# title "GTA Online", "BattlEye is required to play GTA Online ..." (ui_pause_tabs_05)
		content.call_method("SHOW_WARNING_MESSAGE", [true, 0.0, 3.0, _txt_hash("86ef17b9"), _txt_hash("07b8d6cb")])
		warning_tab = true
	_update_buttons()

var warning_tab := false   # the tab shows the content's warning panel (ONLINE)

## The menu opens on the MAP tab, as the game's does.
func reopen() -> void:
	warning = false
	if scan_alert:
		_close_scan_alert()
	_clear_pending()
	page = ""
	if not alert.is_empty():
		_close_alert()
	_show_tab(0)
	if version == SAVEGAME:
		_enter_save_list()

func input(action: String) -> void:
	if not _ready_done:
		return
	if not alert.is_empty():
		_alert_input(action)
		return
	if version == SAVEGAME:
		_save_menu_input(action)
		return
	if warning:
		match action:
			"accept":
				_confirm_restart(true)
			"back":
				_confirm_restart(false)
		return
	if scan_alert:
		if action in ["accept", "back"]:
			_close_scan_alert()
		return
	match action:
		"tab_left":
			_show_tab(tab - 1)
		"tab_right":
			_show_tab(tab + 1)
		"up", "down", "left", "right":
			if level == 0:
				if action == "left":
					_show_tab(tab - 1)
				elif action == "right":
					_show_tab(tab + 1)
				return
			content.call_method("SET_INPUT_EVENT", [float(DPAD[action])])
		"accept":
			if tab_screens[tab] == "MENU_UNIQUE_ID_MAP":
				return
			if tab_screens[tab] == "MENU_UNIQUE_ID_GAME" and level >= 1:
				_game_accept()
				_update_buttons()
				return
			if level == 2:
				_activate_row()
				return
			content.call_method("MENU_SHIFT_DEPTH", [1.0])
		"back":
			if level == 2 and _on_gfx_page() and not pending.is_empty():
				# the game asks before leaving a Graphics page with changes not applied
				_show_alert(_txt_hash(TXT_UNAPPLIED), _unapplied_yes, false, _txt_hash(TXT_ALERT), _unapplied_no)
				return
			content.call_method("MENU_SHIFT_DEPTH", [-1.0])
			if tab_screens[tab] == "MENU_UNIQUE_ID_MAP" or level == 0:
				# top level: the game closes the menu (BEGIN_EXIT_PAUSE_MENU -> EXIT_PAUSE_MENU)
				pass
		"apply":
			if _on_gfx_page() and not pending.is_empty():
				_apply_pending()
	_update_buttons()

func _on_gfx_page() -> bool:
	return page in GFX_PAGES

## The unapplied-changes prompt: Yes applies (through the restart prompt when needed) and leaves
## the page, No restores the page to the last applied settings and leaves it.
func _unapplied_yes() -> void:
	_apply_pending()
	if not warning:
		content.call_method("MENU_SHIFT_DEPTH", [-1.0])
	_update_buttons()

func _unapplied_no() -> void:
	_discard_pending()
	content.call_method("MENU_SHIFT_DEPTH", [-1.0])
	_update_buttons()

# ---------------------------------------------------------------------------
# the movies -> the game

func _on_content_external(name: String, args: Array) -> Variant:
	if log_external and external_log.size() < 400:
		external_log.append([name, args.duplicate()])
	match name:
		"CALL_METHOD_ON_MOVIE":
			# (type, movie, method, params...) from headerMethod / INSTRUCTIONAL_BUTTONS
			if args.size() >= 3 and _route_header:
				var mv := str(args[1]).to_upper()
				var method := str(args[2])
				var params: Array = []
				for k in range(3, args.size()):
					if args[k] is AsArray:
						params.append_array((args[k] as AsArray).items)
					else:
						params.append(args[k])
				if mv == "PAUSE_MENU_HEADER" and map.header != null and method in ["HIGHLIGHT_MENU", "SET_HEADER_ARROW_VISIBLE", "LOCK_MENU_ITEM"]:
					map.header.call_method(method, params)
			return null
		"LAYOUT_CHANGED", "LAYOUT_CHANGE_INITIAL_FILL", "LAYOUT_CHANGED_FOR_SCRIPT_ONLY":
			# (type, old state, new state, uniqueID, direction)
			var st := int(Avm1.to_number(args[2])) if args.size() > 2 else 0
			_layout_uid = int(Avm1.to_number(args[3])) if args.size() > 3 and args[3] != null else -1
			_layout_changed(st)
			return null
		"MENU_SHIFT_DEPTH_PROCESSED", "IS_NAVIGATING_CONTENT", "SET_NAVIGATING_CONTENT_FOCUS":
			_sync_level()
			return null
		"SET_PAUSE_MENU_PREF", "HANDLE_MOUSE_LEFT_RIGHT":
			# (type, uniqueID, value index)
			if args.size() >= 3:
				_pref_changed(int(Avm1.to_number(args[1])), int(Avm1.to_number(args[2])))
			return null
		"EXIT_PAUSE_MENU":
			closed.emit()
			return null
		"REFRESH_PROMPTS", "TRIGGER_PAUSE_MENU_EVENT", "PAUSE_MENU_READY_TO_RENDER", "HOVER_PAUSE_MENU_ITEM", "CLICK_PAUSE_MENU_ITEM", "PLAY_SOUND", "MENUCEPTION_KICK", "SET_MOUSE_OVER_PARAMS":
			_sync_level()
			return null
	return content.services.handle(name, args)

func _sync_level() -> void:
	var tl: Variant = content.get_value_path("TIMELINE")
	if tl is AsObject:
		level = int(Avm1.to_number((tl as AsObject).get_member(content.vm, "menuLevel")))

func _layout_changed(state: int) -> void:
	_sync_level()
	var scr := _screen_of(state)
	if scr == "MENU_UNIQUE_ID_STATS":
		_fill_stats_categories()
		_fill_stats(0)
	elif scr == "MENU_UNIQUE_ID_STATS_CATEGORY":
		_fill_stats(maxi(_layout_uid, 0))
	elif scr == "MENU_UNIQUE_ID_INFO":
		_fill_info_list()
		_show_info_pane("MENU_UNIQUE_ID_HOME_MISSION")
	elif scr.begins_with("MENU_UNIQUE_ID_HOME_"):
		_show_info_pane(scr)
	elif scr == "MENU_UNIQUE_ID_SETTINGS":
		_fill_settings_list()
		var first := _settings_pages()
		if not first.is_empty():
			_fill_page(first[0]["unique"])
	elif scr == "MENU_UNIQUE_ID_SETTINGS_LIST":
		pass   # moving inside a page's rows
	elif scr == "MENU_UNIQUE_ID_GAME":
		_fill_game_list()
	elif scr in GAME_ROWS:
		_game_row_changed(scr)
	elif scr == "MENU_UNIQUE_ID_SAVE_GAME":
		if version == SAVEGAME:
			_enter_save_list()   # the page came in: its slots, focused
		else:
			_fill_save_slots()
	elif scr.begins_with("MENU_UNIQUE_ID_SETTINGS_") or scr == "MENU_UNIQUE_ID_KEYMAP":
		if page != scr:
			_clear_pending()
		_fill_page(scr)
	_update_buttons()

func _screen_of(state: int) -> String:
	for k in LUT.keys():
		if int(LUT[k]) == state:
			return k
	return ""

# ---------------------------------------------------------------------------
# Settings: the left column (pages) and the right column (the page's rows)

## The build's contexts plus the Audio page's scan state (pausemenu.xml AUD_QSCANNING /
## AUD_FSCANNING: the scan rows become "Self Radio Scanning for Music..." while it runs).
func _contexts() -> Dictionary:
	var ctx := CONTEXTS.duplicate()
	match UserMusic.get_library().scanning:
		"quick":
			ctx["AUD_QSCANNING"] = true
		"full":
			ctx["AUD_FSCANNING"] = true
	return ctx

# ---------------------------------------------------------------------------
# Self Radio: the Audio page's scan rows (GtaUserMusic)

const UserMusic := preload("res://scripts/audio/user_music.gd")
## "Self Radio music scan complete; found ~1~ tracks." (the game's text, known by hash)
const TXT_SCAN_DONE := "7dc8d1c9"
var scan_alert := false

func _start_music_scan(full: bool) -> void:
	var lib := UserMusic.get_library()
	if not lib.scan_finished.is_connected(_on_music_scanned):
		lib.scan_finished.connect(_on_music_scanned)
	if lib.scan(full) and page == "MENU_UNIQUE_ID_SETTINGS_AUDIO":
		_fill_page(page)

## The scan's result as the game words it, in the content's alert panel (the restart
## prompt's panel; INFERRED presentation), dismissed with Select or Back.
func _on_music_scanned(count: int) -> void:
	if not is_inside_tree() or content == null:
		return
	if page == "MENU_UNIQUE_ID_SETTINGS_AUDIO":
		_fill_page(page)
	if not visible or tab_screens.is_empty() or tab_screens[tab] != "MENU_UNIQUE_ID_SETTINGS":
		return
	scan_alert = true
	var msg := _txt_hash(TXT_SCAN_DONE).replace("~1~", str(count))
	for c in [0.0, 1.0]:
		content.call_method("SHOW_COLUMN", [c, false])
	content.call_method("SHOW_WARNING_MESSAGE", [true, 0.0, 3.0, msg, _txt_hash(TXT_ALERT)])
	_update_buttons()

func _close_scan_alert() -> void:
	scan_alert = false
	for c in [0.0, 1.0]:
		content.call_method("SHOW_COLUMN", [c, true])
	content.call_method("SHOW_WARNING_MESSAGE", [false])
	_update_buttons()

func _settings_pages() -> Array:
	var out: Array = []
	for it in data.visible_items("MENU_UNIQUE_ID_SETTINGS", CONTEXTS):
		if it["action"] == "MENU_OPTION_ACTION_FILL_CONTENT" or it["text"].is_empty():
			continue
		# (settings audit 11-07) a page left with nothing to change (only Restore Defaults) is not listed
		# (the PC key bindings page, MENU_UNIQUE_ID_KEYMAP, has no pref row either: nothing in VR reads it)
		if not show_all_rows \
				and not page_rows(str(it["unique"])).any(func(r: Dictionary) -> bool: return not str(r["pref"]).is_empty()):
			continue
		out.append(it)
	return out

## Settings audit (user 2026-11-07: "if we have a setting that isn't connected to anything, then don't display it";
## FORMATS "VR differences (allowed)" > "Settings that do nothing are hidden"): a page shows the rows that do
## something here (QuestPrefs.is_active), the triggers the menu answers (Restore Defaults, the music scans) and the
## separators between what is left (none first or last, none twice). QC_OLD_SHOW_ALL_ROWS=1: every row of the game's
## pages, as before (the menu's fidelity critic runs use it).
static var show_all_rows := OS.get_environment("QC_OLD_SHOW_ALL_ROWS") == "1"
const ANSWERED_TRIGGERS := ["UR_QUICKSCAN", "UR_COMPLETESCAN"]

static func row_shown(r: Dictionary) -> bool:
	match str(r["kind"]):
		"empty", "ruled":
			return true
		"trigger":
			var uh := str((r["item"] as Dictionary).get("unique_hash", ""))
			return uh in ANSWERED_TRIGGERS or uh.begins_with("RESTORE_DEFAULTS")
	if str(r["pref"]) == QuestPrefs.PREF_ONLINE_EXTRAS and not OnlineExtras.present():
		return false
	if str(r["pref"]) == QuestPrefs.PREF_SPACEWARP and not SpaceWarp.offered():
		return false
	return QuestPrefs.is_active(str(r["pref"]))

## The rows shown: inert ones out, then the separators tidied (a ruled header stays only with rows under it).
static func shown_rows(all: Array) -> Array:
	var kept: Array = all.filter(row_shown)
	var out: Array = []
	for r in kept:
		var sep := str(r["kind"]) in ["empty", "ruled"]
		if sep and (out.is_empty() or str(out[-1]["kind"]) in ["empty", "ruled"]):
			if str(r["kind"]) == "ruled" and not out.is_empty() and str(out[-1]["kind"]) == "empty":
				out[-1] = r   # (a header replaces a blank before it)
			elif str(r["kind"]) == "ruled" and out.is_empty():
				out.append(r)
			continue
		out.append(r)
	# no separator last, nor just before Restore Defaults
	while not out.is_empty() and str(out[-1]["kind"]) in ["empty", "ruled"]:
		out.pop_back()
	var i := out.size() - 1
	while i > 0:
		var uh := str((out[i]["item"] as Dictionary).get("unique_hash", "")) if out[i]["item"] is Dictionary else ""
		if uh.begins_with("RESTORE_DEFAULTS") and str(out[i - 1]["kind"]) in ["empty", "ruled"]:
			out.remove_at(i - 1)
		i -= 1
	return out

func _fill_settings_list() -> void:
	content.call_method("SET_DATA_SLOT_EMPTY", [0.0])
	var i := 0
	for it in _settings_pages():
		var id := float(LUT.get(it["unique"], 1049))
		content.call_method("SET_DATA_SLOT", [0.0, float(i), id, id, 0.0, 0.0, 1.0, _txt(it["text"])])
		i += 1
	content.call_method("DISPLAY_DATA_SLOT", [0.0])

## Rows of a Settings page as the movie gets them (separators as empty rows, triggers as
## plain rows, the code-filled lists with this build's values).
func page_rows(scr: String) -> Array:
	var out: Array = []
	for ex in EXTRA_ROWS:
		if ex[0] == scr and ex[1] == "^":
			out.append({"item": {}, "pref": ex[2], "label": ex[3], "values": _option_values(ex[2], ex[4]), "kind": "text"})
	for it in data.visible_items(scr, _contexts()):
		var r := {"item": it, "pref": str(it["pref"]), "label": _txt(it["text"]), "values": [], "kind": "text"}
		match it["action"]:
			"MENU_OPTION_ACTION_SEPARATOR":
				r["kind"] = "ruled" if not str(it["text"]).is_empty() else "empty"
			"MENU_OPTION_ACTION_TRIGGER", "MENU_OPTION_ACTION_LINK", "MENU_OPTION_ACTION_INCEPT":
				# a trigger with a pref (Brightness: PREF_GAMMA) shows the pref as a slider
				r["kind"] = "slider" if not str(it["pref"]).is_empty() else "trigger"
			"MENU_OPTION_ACTION_PREF_CHANGE":
				if it["option"] == "MENU_OPTION_SLIDER":
					r["kind"] = "slider"
				else:
					r["values"] = _option_values(str(it["pref"]), str(it["option"]))
		out.append(r)
		for ex in EXTRA_ROWS:
			if ex[0] == scr and ex[1] == it["text"]:
				out.append({"item": {}, "pref": ex[2], "label": ex[3], "values": _option_values(ex[2], ex[4]), "kind": "text"})
	return out if show_all_rows else shown_rows(out)

## The value texts of a list row: the option's MenuDisplayOptions, or for the lists the game
## fills in code, what this build has.
func _option_values(pref: String, option: String) -> Array:
	match pref:
		QuestPrefs.PREF_FP_BODY:
			return ["Hands only", "Full arms"]
		QuestPrefs.PREF_REFRESH_RATE:
			return ["72 Hz", "60 Hz"]
		QuestPrefs.PREF_FRAME_PACING:
			return [_txt("MO_OFF"), "45 fps @ 90 Hz", "36 fps @ 72 Hz"]
		QuestPrefs.PREF_GFX_PRESET:
			# the Post FX list's six levels (Very Low ... Ultra: QuestPrefs.PRESETS), then the game's "Custom"
			var lv := _option_values("PREF_GFX_POST_FX", option)
			var custom := _txt_hash(TXT_CUSTOM)
			lv.append(custom if not custom.is_empty() else "Custom")
			return lv
		"PREF_RADIO_STATION":
			var out: Array = [_txt("RADIO_OFF")]
			for k in QuestPrefs.radio_stations():
				out.append(_txt(str(k).to_upper()))
			return out
		"PREF_VID_RESOLUTION":
			return ["%d x %d" % [_eye_size().x, _eye_size().y]]
		"PREF_VID_REFRESH":
			return ["%dHz" % _refresh_hz()]
		"PREF_VID_MONITOR", "PREF_VOICE_OUTPUT_DEVICE", "PREF_VOICE_INPUT_DEVICE":
			return ["1"]
		"PREF_SPEAKER_OUTPUT":
			# the PC list the code fills (pausemenu.xml has MENU_OPTION_DISPLAY_SPEAKER_OUTPUT commented
			# out): "Stereo Speakers" (the Quest's built-in strap speakers, the default here and the
			# value on ui_pause_settings_07), "Headphones" (MO_SHEAD), "Surround Speakers" (MO_SPEAKERS)
			return [_txt_hash("4226c7e0"), _txt("MO_SHEAD"), _txt("MO_SPEAKERS")]
	var labels: Array = data.options.get(option, [])
	var out2: Array = []
	# the Very Low / Low levels in front of the game's list (QuestPrefs.LOWER; the game's own text)
	var n_low := int(QuestPrefs.LOWER.get(pref, 0))
	for i in n_low:
		out2.append(_txt_hash(str(QuestPrefs.LOWER_LABELS[QuestPrefs.LOWER_LABELS.size() - n_low + i])))
	for l in labels:
		out2.append(_txt(l))
	if out2.is_empty():
		out2 = [_txt("MO_OFF")]
	return out2

func _eye_size() -> Vector2i:
	var xr := XRServer.primary_interface
	if xr != null and xr.is_initialized():
		return Vector2i(xr.get_render_target_size())
	return Vector2i(get_tree().root.size) if is_inside_tree() else Vector2i(1280, 720)

func _refresh_hz() -> int:
	var xr := XRServer.primary_interface
	if xr != null and xr.is_initialized() and xr.has_method("get_display_refresh_rate"):
		var hz: float = xr.call("get_display_refresh_rate")
		if hz > 0.0:
			return roundi(hz)
	return roundi(DisplayServer.screen_get_refresh_rate()) if DisplayServer.screen_get_refresh_rate() > 0.0 else 72

## inert sliders (no engine value) sit at the middle step
func _value_of(pref: String, fallback := 0) -> int:
	if pref == QuestPrefs.PREF_GFX_PRESET:
		return prefs.preset_row(pending)
	if pending.has(pref):
		return int(pending[pref])
	return prefs.get_value(pref, fallback)

func _fill_page(scr: String) -> void:
	var changed_page := page != scr
	var keep := -1
	if not changed_page and level == 2:
		var sel: Variant = content.call_method("GET_COLUMN_SELECTION", [1.0])
		keep = int(Avm1.to_number(sel)) if sel != null else -1
	page = scr
	rows = page_rows(scr)
	# the page movie switches its right column's custom part by state (controller picture on
	# Gamepad, audio / video memory items): the game answers a layout change with this
	if changed_page:
		content.call_method("MENU_INTERACTION_RESPONSE", [float(LUT.get(scr, 0))])
	if scr in GFX_PAGES:
		_video_memory_bar()
	_pref_ids.clear()
	content.call_method("SET_DATA_SLOT_EMPTY", [1.0])
	# the Graphics page's first entry is the video memory bar (SET_VIDEO_MEMORY_BAR), the
	# Gamepad page shows the controller picture: both are the movie's custom items
	var col_state := 0.0
	var i := 0
	for r in rows:
		var pref: String = r["pref"]
		var uid := float(1000 + i)    # >= menuPrefOffset: rows that are not prefs
		if not pref.is_empty():
			uid = float(i)
			_pref_ids[i] = pref
		var slot: Array = [1.0, float(i), float(LUT["MENU_UNIQUE_ID_SETTINGS_LIST"]), uid]
		match r["kind"]:
			"empty":
				# a blank, unselectable row of the panel: the movie's emptyType (7) would cut the
				# page's background into islands (arrangeBG), the game's Graphics page keeps one
				# continuous panel with an empty row there (ui_pause_settings_10)
				slot.append_array([float(T_NONE), 0.0, 0.0, "", ""])
			"ruled":
				slot.append_array([float(T_RULED), 0.0, 0.0, r["label"]])
			"trigger":
				# InitiallyDisabled rows (the Audio page's scan rows while a scan runs) are greyed
				var on := 0.0 if str(r["item"].get("flags", "")).contains("InitiallyDisabled") else 1.0
				slot.append_array([float(T_NONE), 0.0, on, r["label"], ""])
			"slider":
				# Extended Shadows Distance is only adjustable with Long Shadows on (greyed out
				# otherwise, ui_pause_advgraphics_*)
				var sel := 1.0
				if pref == "PREF_ADV_GFX_SHADOWS_DIST_MULT" and _value_of("PREF_ADV_GFX_LONG_SHADOWS") == 0:
					sel = 0.0
				var n := QuestPrefs.slider_steps(pref)
				slot.append_array([float(T_SLIDER), float(_value_of(pref, n / 2)), sel, r["label"], float(n), _char_colour()])
			_:
				var vals: Array = r["values"]
				var v := clampi(_value_of(pref), 0, maxi(vals.size() - 1, 0))
				slot.append_array([float(T_TEXT), float(v), 1.0, r["label"]])
				slot.append_array(vals)
		content.call_method("SET_DATA_SLOT", slot)
		i += 1
	content.call_method("DISPLAY_DATA_SLOT", [1.0])
	# Gamepad: the controller picture and its callouts above the rows (the page's custom item)
	if scr == "MENU_UNIQUE_ID_SETTINGS_CONTROLS":
		if changed_page:
			_ctrl_screen = 0
			_ctrl_time = 0.0
		_fill_controller()
	# ScrollBarFlags Width_2: the scroll footer under the two right-hand columns when the
	# rows do not fit (Graphics, Gamepad ...), hidden otherwise. The component's INIT_SCROLL_BAR
	# drops forceInvisible; the code hides the footer with SET_COLUMN_SCROLL's forceInvisible.
	if keep >= 0:
		content.call_method("SET_COLUMN_HIGHLIGHT", [1.0, float(keep), false, false])
	var vis_rows := _visible_rows()
	var fits := rows.size() <= vis_rows
	content.call_method("INIT_COLUMN_SCROLL", [1.0, not fits, 2.0, 1.0, 1.0, false, 0.0, fits])   # up/down, centred
	content.call_method("SET_COLUMN_SCROLL", [1.0, float(maxi(keep, 0)), float(rows.size()), float(vis_rows), "", fits])
	for p in pending.keys():
		var idx := _row_index(p)
		if idx >= 0:
			content.call_method("SET_INDEX_CHANGED", [float(idx), true])

## Rows the right column shows at once (its view's visibleItems, set by the page state).
func _visible_rows() -> int:
	var col: Variant = content.call_method("GET_COLUMN", [1.0])
	if col is AsObject:
		var model: Variant = (col as AsObject).get_member(content.vm, "model")
		if model is AsObject:
			var v: Variant = content.vm.call_method_on(model, "getCurrentView", [])
			if v is AsObject:
				return int(Avm1.to_number((v as AsObject).get_member(content.vm, "visibleItems")))
	return 16

## Graphics: "Video Memory: <used> MB / <total> MB" (the game's label, our numbers: the
## renderer's video memory in use and the Quest's budget).
func _video_memory_bar() -> void:
	# the game writes "<Video Memory>: <n> MB / <n> MB" in code; ours: the renderer's video
	# memory in use over the device's physical memory (the Quest's GPU shares it)
	var used := int(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0)
	var total := int(float(OS.get_memory_info().get("physical", 8589934592)) / 1048576.0)
	var txt := "%s: %d MB / %d MB" % [_txt_hash("60110a3c"), used, total]
	content.call_method("SET_VIDEO_MEMORY_BAR", [true, txt, 100.0 * float(used) / float(maxi(total, 1)), 18.0])

func _row_index(pref: String) -> int:
	for k in _pref_ids.keys():
		if _pref_ids[k] == pref:
			return int(k)
	return -1

func _pref_changed(uid: int, v: int) -> void:
	var pref: String = _pref_ids.get(uid, "")
	if pref.is_empty():
		return
	if _on_gfx_page():
		# the Graphics pages hold their changes until Apply Changes (MO_GFX_APPLY, GFX_Dirty)
		pending[pref] = v
		content.call_method("SET_INDEX_CHANGED", [float(uid), true])
		if pref == QuestPrefs.PREF_GFX_PRESET and v < QuestPrefs.PRESET_CUSTOM:
			# a level: every row it sets shows that level's value (QuestPrefs.set_preset on Apply)
			for p in QuestPrefs.PRESET_ROWS:
				var lv := QuestPrefs.level_value(p, v)
				if lv != prefs.get_value(p):
					pending[p] = lv
				else:
					pending.erase(p)
			_fill_page(page)
		elif pref in QuestPrefs.PRESET_ROWS and _row_index(QuestPrefs.PREF_GFX_PRESET) >= 0:
			_fill_page(page)   # (the preset row: the level or Custom)
		_update_buttons()
		return
	prefs.set_value(pref, v)
	if page == "MENU_UNIQUE_ID_SETTINGS_CONTROLS" and pref in ["PREF_CONTROLS_CONTEXT", "PREF_CONTROL_CONFIG", "PREF_CONTROL_CONFIG_FPS"]:
		_fill_controller()

var _restart_after_apply := false

func _apply_pending() -> void:
	var restart := false
	for p in pending.keys():
		var knob: String = QuestPrefs.ENGINE.get(p, "")
		if p == QuestPrefs.PREF_GFX_PRESET and int(pending[p]) >= QuestPrefs.PRESET_CUSTOM:
			continue   # (Custom: nothing of its own)
		if knob in QuestPrefs.RESTART or (knob == "atlas" and (int(pending[p]) == 0) != (prefs.get_value(p) == 0)):
			restart = true
	if restart:
		_show_restart_prompt(true)
		return
	_commit_pending()

func _commit_pending() -> void:
	var restoring := not _restore_list.is_empty()
	if restoring:
		# Restore Defaults applied: the rows' stored choices and launch arguments dropped (the
		# engine's own values again), then any row changed after it
		prefs.restore(_restore_list)
	# a Graphics Preset level first (it puts every row back to the level), then the rows changed after it
	var leveled := pending.has(QuestPrefs.PREF_GFX_PRESET) and int(pending[QuestPrefs.PREF_GFX_PRESET]) < QuestPrefs.PRESET_CUSTOM
	if leveled:
		prefs.set_value(QuestPrefs.PREF_GFX_PRESET, int(pending[QuestPrefs.PREF_GFX_PRESET]))
	for p in pending.keys():
		if p == QuestPrefs.PREF_GFX_PRESET:
			continue
		if not (restoring or leveled) or prefs.get_value(p) != int(pending[p]):
			prefs.set_value(p, int(pending[p]))
	_clear_pending()
	content.call_method("REFRESH_CHANGED", [])
	_fill_page(page)
	_update_buttons()

func _discard_pending() -> void:
	_clear_pending()
	_fill_page(page)

## Pending Graphics changes dropped (applied, discarded, or the page left).
func _clear_pending() -> void:
	pending.clear()
	_restore_list = []

## The prefs Restore Defaults put in `pending` (a Graphics page): restored as a page on Apply.
var _restore_list: Array = []

## The game's prompt (title "Alert", the restart text) in the content movie's warning panel
## over the right-hand columns; Yes (accept) saves and closes the game, No (back) drops the
## changes, as the game's prompt does.
func _show_restart_prompt(on: bool) -> void:
	warning = on
	# full width (columnIndex 0, 3 columns) like the menu's other warning screens; the page's
	# columns are hidden under it
	for c in [0.0, 1.0]:
		content.call_method("SHOW_COLUMN", [c, not on])
	content.call_method("SHOW_WARNING_MESSAGE", [on, 0.0, 3.0, _txt_hash(TXT_RESTART), _txt_hash(TXT_ALERT)])
	_update_buttons()

func _confirm_restart(yes: bool) -> void:
	_show_restart_prompt(false)
	if yes:
		_commit_pending()
		restart_requested = true
		if is_inside_tree() and not Engine.has_meta("pause_menu_no_quit"):
			get_tree().quit()
	else:
		_discard_pending()

var restart_requested := false
## The STATS tab's values (stat name without the character prefix, e.g. "STAMINA" -> 0..100): the
## save's stats as the engine tracks them. Unset stats read as the story save's zero / default.
var stats: Dictionary = {}
## Optional live source: stat_source.call(name, character prefix "SP0_" / "SP1_" / "SP2_") -> value
## or null (e.g. the script host's STAT_SET_INT store, keyed by joaat(prefix + name)).
var stat_source: Callable
var stats_category := 0
var info_pane := ""

func _activate_row() -> void:
	# accept on a right-column row: Restore Defaults (the page's rows back to the engine's own
	# values); the other triggers (Brightness calibration, Gamepad Calibration, scans ...)
	# have no meaning here and do nothing
	var sel: Variant = content.call_method("GET_COLUMN_SELECTION", [1.0])
	var idx := int(Avm1.to_number(sel)) if sel != null else -1
	if idx < 0 or idx >= rows.size():
		return
	var it: Dictionary = rows[idx]["item"]
	if str(it.get("flags", "")).contains("InitiallyDisabled"):
		return
	if it.get("unique_hash", "") in ["UR_QUICKSCAN", "UR_COMPLETESCAN"]:
		_start_music_scan(it["unique_hash"] == "UR_COMPLETESCAN")
		return
	if it.get("unique_hash", "").begins_with("RESTORE_DEFAULTS"):
		_restore_defaults()

## Restore Defaults: every row of the page back to the engine's own value. On the Graphics pages
## the defaults become the page's changes, as if the player had set each row: marked as changed,
## Apply Changes (GFX_Dirty) commits them, through the restart prompt when one of them needs a
## restart; Back asks first (TXT_UNAPPLIED). The other pages apply at once.
func _restore_defaults() -> void:
	var fallbacks := {}
	for r in rows:
		var p: String = r["pref"]
		if not p.is_empty():
			fallbacks[p] = QuestPrefs.slider_steps(p) / 2 if r["kind"] == "slider" else 0
	if _on_gfx_page():
		var d := prefs.defaults_of(fallbacks)
		pending.clear()
		for p in d:
			if int(d[p]) != prefs.get_value(p, int(fallbacks[p])):
				pending[p] = int(d[p])
		_restore_list = fallbacks.keys() if not pending.is_empty() else []
		_fill_page(page)
		_update_buttons()
		return
	_clear_pending()
	prefs.restore(fallbacks.keys())
	_fill_page(page)

# ---------------------------------------------------------------------------
# Gamepad page: the controller diagram (controls.xml, pause_menu_pages_settings_pc.ytd)

## controls.xml scheme per PREF_CONTROLS_CONTEXT value (MENU_OPTION_CONTROLS_CONTEXT: on foot,
## in vehicle, in aircraft, each third / first person, then the Creator) and the scheme's title
## (the game's upper-case "ON FOOT" ... strings, known by hash)
const CONTROL_SCHEMES := ["INPUT_TYPE_ON_FOOT", "INPUT_TYPE_IN_VEHICLE", "INPUT_TYPE_IN_PLANE"]
const CONTROL_TITLES := {"INPUT_TYPE_ON_FOOT": "ad0259ab", "INPUT_TYPE_IN_VEHICLE": "e8ba3bcd",
	"INPUT_TYPE_IN_PLANE": "125a75b1", "INPUT_TYPE_CREATOR": "1afee5cc"}
## GET_CONTROLLER_IMG on PC: the pad picture of scaleform_platform_pc (the _360 copy is the same)
const CONTROLLER_TXD := "pause_menu_pages_settings_pc"

## SET_DESCRIPTION shows the page's custom item (rows move below it, 8 visible), then the 18
## callouts (SET_CONTROL_LABELS: L2, L1, select, d-pad up / left / down / right, L3, left stick,
## R2, R1, start, Y, B, X, A, right stick, R3, then the title) and the picture.
## label contexts of controls.xml that hold on this build (ui_pause_settings_04's second screen
## shows "SNIPER / CAMERA ZOOM" in the character-wheel group, not in the move group)
const CONTROL_CONTEXTS := {"ALLOW_MOVE_WHEN_ZOOMED": true}
var _ctrl_screen := 0
var _ctrl_time := 0.0

func _ctrl_scheme() -> String:
	var ctx := _value_of("PREF_CONTROLS_CONTEXT")
	return "INPUT_TYPE_CREATOR" if ctx >= 6 else CONTROL_SCHEMES[ctx % 3]

func _fill_controller() -> void:
	var title := _txt_hash(CONTROL_TITLES[_ctrl_scheme()])
	content.call_method("SET_DESCRIPTION", [1.0, title])
	_set_control_labels()
	content.call_method("SET_CONTROL_IMAGE", [CONTROLLER_TXD, "controller"])

func _set_control_labels() -> void:
	var ctx := _value_of("PREF_CONTROLS_CONTEXT")
	var scheme := _ctrl_scheme()
	var fps := ctx >= 3 and ctx < 6
	var ctype := _value_of("PREF_CONTROL_CONFIG_FPS") + 4 if fps else _value_of("PREF_CONTROL_CONFIG")
	var labels: Array = []
	for l in PauseMenuPages.get_data().control_labels(scheme, ctype, _ctrl_screen, CONTROL_CONTEXTS):
		labels.append(_txt(l) if not str(l).is_empty() else "")
	labels.resize(18)
	for i in labels.size():
		if labels[i] == null:
			labels[i] = ""
	labels.append(_txt_hash(CONTROL_TITLES[scheme]))
	content.call_method("SET_CONTROL_LABELS", labels)

## The Gamepad page cycles its control screens (controls.xml display_duration) while it is up.
func _process(delta: float) -> void:
	if page != "MENU_UNIQUE_ID_SETTINGS_CONTROLS" or tab_screens.is_empty() or tab_screens[tab] != "MENU_UNIQUE_ID_SETTINGS":
		return
	var pd := PauseMenuPages.get_data()
	_ctrl_time += delta * 1000.0
	if _ctrl_time >= float(pd.display_duration_ms):
		_ctrl_time = 0.0
		_ctrl_screen = (_ctrl_screen + 1) % pd.control_screens(_ctrl_scheme(), CONTROL_CONTEXTS)
		_set_control_labels()

# ---------------------------------------------------------------------------
# STATS (common/data/ui/spstatssetupui.xml) and BRIEF (pausemenu.xml MENU_UNIQUE_ID_INFO)

func _char_prefix() -> String:
	var who := str(char_who[0]).to_lower() if not char_who.is_empty() else "michael"
	return {"michael": "SP0_", "franklin": "SP1_", "trevor": "SP2_"}.get(who, "SP0_")

## A stat of the current character: the live source, then `stats`, then the save's zero.
func stat_value(stat_name: String) -> float:
	if stat_source.is_valid():
		var v: Variant = stat_source.call(stat_name, _char_prefix())
		if v != null:
			return float(v)
	return float(stats.get(stat_name, 0))

func _fill_stats_categories() -> void:
	var cats: Array = PauseMenuPages.get_data().stat_categories
	content.call_method("SET_DATA_SLOT_EMPTY", [0.0])
	for i in cats.size():
		content.call_method("SET_DATA_SLOT", [0.0, float(i), float(LUT["MENU_UNIQUE_ID_STATS_CATEGORY"]), float(i),
			0.0, 0.0, 1.0, _txt(cats[i]["label"])])
	content.call_method("DISPLAY_DATA_SLOT", [0.0])

## Column 1: the category's visible stats. Bars (type "bar", 0..100) go as PauseMenuStatsListItem
## type 1 with the character's HUD colour; the others as type 0 with the value text. The
## description box shows the highlighted stat's details text (<prefix><details>).
func _fill_stats(cat: int) -> void:
	var cats: Array = PauseMenuPages.get_data().stat_categories
	if cat < 0 or cat >= cats.size():
		return
	stats_category = cat
	content.call_method("SET_DATA_SLOT_EMPTY", [1.0])
	var i := 0
	var desc := ""
	for st in cats[cat]["stats"]:
		if st["visible"] == "NEVER_VISIBLE":
			continue
		var v := stat_value(st["name"])
		if st["visible"] == "AFTER_INCREMENT" and v == 0.0:
			continue
		var label := _txt(st["label"] if not str(st["label"]).is_empty() else st["name"])
		var slot: Array = [1.0, float(i), float(LUT["MENU_UNIQUE_ID_STATS_LISTITEM"]), float(i)]
		if st["type"] == "bar":
			slot.append_array([1.0, 0.0, 1.0, label, v, _char_colour()])
		else:
			slot.append_array([0.0, 0.0, 1.0, label, _stat_text(st, v)])
		content.call_method("SET_DATA_SLOT", slot)
		if i == 0 and not str(st["details"]).is_empty():
			desc = _txt(_char_prefix() + st["details"])
		i += 1
	content.call_method("DISPLAY_DATA_SLOT", [1.0])
	content.call_method("SET_DESCRIPTION", [1.0, desc])

## The value text of a non-bar stat (spstatssetupui.xml types). Only zero / default values reach
## this until the engine tracks the stat; the formats follow the types' descriptions in the file.
func _stat_text(st: Dictionary, v: float) -> String:
	var n := int(v)
	match st["type"]:
		"cash":
			return "$" + _thousands(n)
		"percent":
			return "%d%%" % n
		"fraction":
			var of: Array = st["replace"][0] if not (st["replace"] as Array).is_empty() else [0, 0, "0", true]
			return "%d/%s" % [n, of[2]]
		"time":
			return "%02d:%02d:%02d" % [n / 3600000, (n / 60000) % 60, (n / 1000) % 60]
		"distance", "short_distance":
			return "%.2f" % v
		"float":
			return "%.2f" % v
		"bool":
			return _txt("MO_NO") if n == 0 else _txt("MO_YES")
		"checklist":
			return "0%"
	return str(n)

static func _thousands(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out

func _fill_info_list() -> void:
	content.call_method("SET_DATA_SLOT_EMPTY", [0.0])
	var i := 0
	for it in data.visible_items("MENU_UNIQUE_ID_INFO", CONTEXTS):
		var id := float(LUT.get(it["unique"], 1049))
		content.call_method("SET_DATA_SLOT", [0.0, float(i), id, id, 0.0, 0.0, 1.0, _txt(it["text"])])
		i += 1
	content.call_method("DISPLAY_DATA_SLOT", [0.0])

## BRIEF's right-hand side. Mission, outside a mission: the content's warning panel over the two
## right-hand columns, title "Mission" (PM_PANE_MIS) and the game's "You are not currently
## playing a Mission ..." (ui_pause_tabs_01). Help / Dialogue / Notifications: the engine keeps
## no history yet, their lists stay empty.
func _show_info_pane(scr: String) -> void:
	info_pane = scr
	# the page's own column under the panel is hidden, as for the restart prompt: on
	# ui_pause_tabs_01 the panel passes 0.635 of the world behind it (one PAUSE_BG layer); with the
	# column's background left under it ours passed 0.404 (= 0.635^2)
	if scr == "MENU_UNIQUE_ID_HOME_MISSION":
		content.call_method("SHOW_COLUMN", [1.0, false])
		content.call_method("SHOW_WARNING_MESSAGE", [true, 1.0, 2.0, _txt_hash(TXT_NO_MISSION), _txt("PM_PANE_MIS")])
		warning_tab = true
	elif warning_tab:
		content.call_method("SHOW_WARNING_MESSAGE", [false])
		content.call_method("SHOW_COLUMN", [1.0, true])
		warning_tab = false

const TXT_NO_MISSION := "a729993b"   # "You are not currently playing a Mission. During a Mission ..."

# ---------------------------------------------------------------------------
# GAME (MENU_UNIQUE_ID_GAME: Load Game, New Game, Quit Game ...) and the save menu (FE_MENU_VERSION_SAVEGAME)
#
# pause_menu_pages_game: column 1 (replayMenuList) the GAME rows; Load Game shows column 2 (settingsList, x 290) with
# the saves, as its stateChanged does for LOAD_GAME / SAVE_GAME_LIST. pause_menu_pages_save: one full-width column
# (PAUSE_MENU_TEXT_LIST_FULL, PauseMenuTextListFullItem: left text, right text) with the slots. The confirmations are
# the game's own texts in the content's warning panel (title SG_HDNG "Alert"), as the Graphics restart prompt.

## the GAME rows' screens (LAYOUT_CHANGED states while moving in the GAME column or the Load Game list)
const GAME_ROWS := ["MENU_UNIQUE_ID_LOAD_GAME", "MENU_UNIQUE_ID_NEW_GAME", "MENU_UNIQUE_ID_REPLAY_MISSION",
	"MENU_UNIQUE_ID_REPLAY_RANDOM", "MENU_UNIQUE_ID_EXIT_TO_WINDOWS", "MENU_UNIQUE_ID_SAVE_GAME_LIST"]
## the game's texts, known by hash
const TXT_LOAD_CONFIRM := "73142a4d"   # "Are you sure you want to load this save game data? Doing so will lose ..."
const TXT_NEW_CONFIRM := "adc2efe6"    # "Are you sure you want to start a new game?~n~All unsaved progress will be lost."
const TXT_QUIT_CONFIRM := "11938b7f"   # "Are you sure you want to quit the game and return to desktop?" (INFERRED which)
## "You cannot access this menu while on a mission." (INFERRED: the game's text for Load / New Game on a mission)
const TXT_ON_MISSION := "090ae2b6"
const TXT_OVERWRITE := "df5bc432"      # "The selected slot already contains "~a~" saved on ~a~. Do you want to overwrite ..."
const TXT_NEW_SLOT := "63cb8477"       # "Are you sure you want to save your current game progress in a new slot?"
const TXT_DAMAGED_SLOT := "acc398ab"   # "The selected slot contains damaged save game data. Do you want to overwrite ..."
const TXT_DAMAGED_LOAD := "dcfec2c7"   # "The selected save game data cannot be loaded because it is damaged."

## () -> bool: a mission is running (StorySession.on_mission): Load Game and New Game are refused then
var mission_check: Callable
var game_rows: Array = []      # the GAME column's rows (pausemenu.xml items)
var game_saves: Array = []     # the Load Game column: SaveGame metas in slot order (autosave, 1 .. 15)
var save_slots: Array = []     # the save menu's rows: slot names "1" .. "15"
## the warning panel's prompt: {"yes": Callable, "ok": bool (one OK button)}; {} = none
var alert: Dictionary = {}

func _on_mission() -> bool:
	return mission_check.is_valid() and bool(mission_check.call())

func _fill_game_list() -> void:
	game_rows.clear()
	content.call_method("SET_DATA_SLOT_EMPTY", [0.0])
	for it in data.visible_items("MENU_UNIQUE_ID_GAME", CONTEXTS):
		if it["action"] == "MENU_OPTION_ACTION_FILL_CONTENT" or str(it["text"]).is_empty():
			continue
		var id := float(LUT.get(it["unique"], 1049))
		content.call_method("SET_DATA_SLOT", [0.0, float(game_rows.size()), id, id, 0.0, 0.0, 1.0, _txt(it["text"])])
		game_rows.append(it)
	content.call_method("DISPLAY_DATA_SLOT", [0.0])
	if not game_rows.is_empty():
		_game_row_changed(str(game_rows[0]["unique"]))

func _game_row_changed(scr: String) -> void:
	if scr == "MENU_UNIQUE_ID_SAVE_GAME_LIST":
		return   # moving inside the Load Game list
	# the page's stateChanged picks its columns by the row (LOAD_GAME: the rows and the saves; the replays: their list
	# and card), as the game's code answers a layout change
	content.call_method("MENU_INTERACTION_RESPONSE", [float(LUT.get(scr, 0))])
	if scr == "MENU_UNIQUE_ID_LOAD_GAME":
		_fill_load_list()

## Load Game's column: every save there is, the autosave first, then the slots in order; a save that cannot be loaded
## (another format, other scripts, damaged) is dimmed.
func _fill_load_list() -> void:
	game_saves.clear()
	for slot in SaveGame.slots():
		var s := SaveGame.read(slot)
		if s.is_empty():
			continue
		var m: Dictionary = s.get("meta", {}).duplicate()
		m["slot"] = slot
		if s.has("error"):
			m["error"] = s["error"]
		game_saves.append(m)
	content.call_method("SET_DATA_SLOT_EMPTY", [1.0])
	var list_id := float(LUT["MENU_UNIQUE_ID_SAVE_GAME_LIST"])
	if game_saves.is_empty():
		content.call_method("SET_DATA_SLOT", [1.0, 0.0, list_id, 0.0, float(T_NONE), 0.0, 0.0, _txt("MO_NO_SAVES"), ""])
	for i in game_saves.size():
		var m: Dictionary = game_saves[i]
		var t := SaveGame.row_texts(str(m["slot"]), m)
		content.call_method("SET_DATA_SLOT", [1.0, float(i), list_id, float(i), float(T_NONE), 0.0,
			0.0 if m.has("error") else 1.0, GfxText.to_scaleform(t[0]), GfxText.to_scaleform(t[1])])
	content.call_method("DISPLAY_DATA_SLOT", [1.0])

func _game_accept() -> void:
	if level >= 2:
		# a save in the Load Game list
		var sel := _selection(1.0)
		if sel < 0 or sel >= game_saves.size():
			return
		var m: Dictionary = game_saves[sel]
		if m.has("error"):
			_show_alert(_txt_hash(TXT_DAMAGED_LOAD), Callable(), true)
			return
		var slot := str(m["slot"])
		_show_alert(_txt_hash(TXT_LOAD_CONFIRM), func() -> void: load_chosen.emit(slot))
		return
	var row := _selection(0.0)
	if row < 0 or row >= game_rows.size():
		return
	match str(game_rows[row]["unique"]):
		"MENU_UNIQUE_ID_LOAD_GAME":
			if _on_mission():
				_show_alert(_txt_hash(TXT_ON_MISSION), Callable(), true)
			elif not game_saves.is_empty():
				content.call_method("MENU_SHIFT_DEPTH", [1.0])
		"MENU_UNIQUE_ID_NEW_GAME":
			if _on_mission():
				_show_alert(_txt_hash(TXT_ON_MISSION), Callable(), true)
			else:
				_show_alert(_txt_hash(TXT_NEW_CONFIRM), func() -> void: new_game_chosen.emit())
		"MENU_UNIQUE_ID_EXIT_TO_WINDOWS":
			_show_alert(_txt_hash(TXT_QUIT_CONFIRM), func() -> void:
				if is_inside_tree() and not Engine.has_meta("pause_menu_no_quit"):
					get_tree().quit())

## The text's ~a~ tokens filled in order (the game's string substitution).
static func _fill_tokens(raw: String, parts: Array) -> String:
	var out := raw
	for p in parts:
		var at := out.find("~a~")
		if at < 0:
			break
		out = out.substr(0, at) + str(p) + out.substr(at + 3)
	return out

func _selection(column: float) -> int:
	var sel: Variant = content.call_method("GET_COLUMN_SELECTION", [column])
	return int(Avm1.to_number(sel)) if sel != null else -1

## The game's prompt in the content's warning panel over the columns: Yes runs `yes`, No closes it; `ok_only`: one OK.
func _show_alert(text: String, yes: Callable, ok_only := false, title := "", no := Callable()) -> void:
	alert = {"yes": yes, "ok": ok_only, "no": no}
	for c in [0.0, 1.0]:
		content.call_method("SHOW_COLUMN", [c, false])
	content.call_method("SHOW_WARNING_MESSAGE", [true, 0.0, 3.0, text, title if not title.is_empty() else _txt("SG_HDNG")])
	_update_buttons()

func _close_alert() -> void:
	alert = {}
	for c in [0.0, 1.0]:
		content.call_method("SHOW_COLUMN", [c, true])
	content.call_method("SHOW_WARNING_MESSAGE", [false])
	_update_buttons()

func _alert_input(action: String) -> void:
	match action:
		"accept":
			var yes: Callable = alert.get("yes", Callable())
			var ok_only := bool(alert.get("ok", false))
			_close_alert()
			if not ok_only and yes.is_valid():
				yes.call()
		"back":
			var no: Callable = alert.get("no", Callable())
			_close_alert()
			if no.is_valid():
				no.call()

## The save menu opens with its slot list focused (the only tab).
var _entering := false

func _enter_save_list() -> void:
	if _entering:
		return
	_entering = true
	_enter_save_list_body()
	_entering = false

func _enter_save_list_body() -> void:
	# one tab: the header's scroll arrows have nothing to scroll to
	for a in map._arrows:
		(a as CanvasItem).visible = false
	content.call_method("MENU_INTERACTION_RESPONSE", [float(LUT["MENU_UNIQUE_ID_SAVE_GAME"])])
	_fill_save_slots()
	_sync_level()
	if level == 0:
		content.call_method("MENU_SHIFT_DEPTH", [1.0])
	content.call_method("SET_COLUMN_HIGHLIGHT", [0.0, 0.0, true, false])
	# the content has the focus (not dimmed with HUD_COLOUR_PAUSE_DESELECT as under a focused tab bar)
	# (the save menu has no tab bar to take the focus back: it stays undimmed)
	content.call_method("SET_DIMMABLE", [true])
	content.call_method("FOCUS_CONTENT", [true])
	content.call_method("SET_DIMMABLE", [false])
	_sync_level()
	_update_buttons()

## The save menu's rows: the 15 manual slots (the autosave slot is the game's own), "<n> - <last mission>" and the time
## of saving, or "<n> - Empty Slot" (INFERRED row wording; SaveGame.row_texts).
func _fill_save_slots() -> void:
	save_slots.clear()
	content.call_method("SET_DATA_SLOT_EMPTY", [0.0])
	var list_id := float(LUT["MENU_UNIQUE_ID_SAVE_GAME_LIST"])
	for i in SaveGame.MANUAL_SLOTS:
		var slot := str(i + 1)
		var s := SaveGame.read(slot)
		var t := SaveGame.row_texts(slot, s.get("meta", {}) if not s.is_empty() else {}, s.is_empty())
		content.call_method("SET_DATA_SLOT", [0.0, float(i), list_id, float(i), 0.0, 0.0, 1.0,
			GfxText.to_scaleform(t[0]), GfxText.to_scaleform(t[1])])
		save_slots.append(slot)
	content.call_method("DISPLAY_DATA_SLOT", [0.0])

func _save_menu_input(action: String) -> void:
	match action:
		"up", "down":
			content.call_method("SET_INPUT_EVENT", [float(DPAD[action])])
		"accept":
			var sel := _selection(0.0)
			if sel < 0 or sel >= save_slots.size():
				return
			var slot: String = save_slots[sel]
			var s := SaveGame.read(slot)
			var yes := func() -> void: save_chosen.emit(slot)
			if s.is_empty():
				_show_alert(_txt_hash(TXT_NEW_SLOT), yes)
			elif s.has("error"):
				_show_alert(_txt_hash(TXT_DAMAGED_SLOT), yes)
			else:
				var m: Dictionary = s.get("meta", {})
				var raw := _fill_tokens(str(GfxText._table("global").get_text(TXT_OVERWRITE, "")),
					[str(m.get("title", "")), SaveGame.saved_on(m)])
				_show_alert(GfxText.to_scaleform(raw), yes)
		"back":
			save_chosen.emit("")
			closed.emit()
	_update_buttons()

# ---------------------------------------------------------------------------
# instructional buttons (the screen's ButtonList, contexts as the game evaluates them)

## The character's HUD colour index (sliders: Trevor orange on the references).
func _char_colour() -> float:
	var names: Array = GfxGameServices.hud_colours()["names"]
	return float(maxi(names.find(map.char_colour if map != null else "HUD_COLOUR_MICHAEL"), 0))

func _update_buttons() -> void:
	if map == null or map.buttons == null:
		return
	if content != null and content.movie_def != null:
		_sync_level()
	var ctx := CONTEXTS.duplicate()
	if _on_gfx_page() and not pending.is_empty():
		ctx["GFX_Dirty"] = true
	if _on_gfx_page():
		ctx["ON_VID_GFX_MENU"] = true
	var slots: Array = []
	if not alert.is_empty():
		if bool(alert.get("ok", false)):
			slots = [[0, [30 if vr else "b_1003"], "IB_OK"]]
		else:
			slots = [[0, [30 if vr else "b_1003"], _txt_hash("6d51d1e0")], [1, [31 if vr else "t_Esc"], _txt_hash("1c4e6abc")]]
	elif version == SAVEGAME:
		# the save page's ButtonList IncludeDefaults: Select, Back (its Delete prompt needs DELETE_SAVEGAME, not set)
		slots = [[0, [30 if vr else "b_1003"], "IB_SELECT"], [1, [31 if vr else "t_Esc"], "IB_BACK"]]
	elif warning:
		slots = [[0, [30 if vr else "b_1003"], _txt_hash("6d51d1e0")], [1, [31 if vr else "t_Esc"], _txt_hash("1c4e6abc")]]
	elif scan_alert:
		slots = [[0, [30 if vr else "b_1003"], "IB_OK"]]
	elif tab_screens.is_empty() or tab_screens[tab] == "MENU_UNIQUE_ID_MAP":
		slots = map.button_slots.duplicate(true)
	elif level == 0:
		# the tab bar has focus: the menu's default prompts (as on the MAP tab); on ONLINE (the
		# full-width warning, nothing to enter) without Select (ui_pause_tabs_05)
		slots = map.button_slots.duplicate(true)
		if tab_screens[tab] == "MENU_UNIQUE_ID_MISSION_CREATOR":
			slots = slots.filter(func(b: Array) -> bool: return b[2] != "IB_SELECT")
			for i in slots.size():
				slots[i][0] = i
	else:
		var scr: String = "MENU_UNIQUE_ID_SETTINGS" if tab_screens[tab] == "MENU_UNIQUE_ID_SETTINGS" else tab_screens[tab]
		var list: Array = data.screens.get(scr, {}).get("buttons", [])
		# slot 0 is drawn rightmost: Select, then Back, then the page's own prompts (the
		# references: "Run Benchmark Tests | Back | Select" on Graphics)
		var picked: Array = []
		for b in list:
			if PauseMenuXml.contexts_match(b["contexts"], ctx):
				picked.append(b)
		var ordered: Array = []
		for key in ["INPUT_FRONTEND_ACCEPT", "INPUT_FRONTEND_CANCEL"]:
			for b in picked:
				if b["input"] == key:
					ordered.append(b)
		var rest: Array = picked.filter(func(b: Dictionary) -> bool: return not b in ordered)
		rest.reverse()
		ordered.append_array(rest)
		var n := 0
		for b in ordered:
			slots.append([n, [_glyph(b)], b["hash"]])
			n += 1
	if vr:
		slots = slots.map(_vr_slot).filter(func(b: Array) -> bool: return not b.is_empty())
		for i in slots.size():
			slots[i][0] = i
	map.set_buttons(slots)

## The MAP tab's / tab bar's default prompts in VR: the keyboard glyphs become the game's pad
## glyphs of the Touch buttons that do the same (Select A, Back B, the bumpers = grips); Hide
## Menu and Social Club have no VR input and are left out.
func _vr_slot(b: Array) -> Array:
	var keys := {"b_1003": 30, "t_Enter": 30, "t_Esc": 31, "t_Space": 32, "t_Tab": 33, "t_E": 36, "t_Q": 34,
		"b_2000": 19}
	var g: Array = []
	for x in b[1]:
		if x is String and keys.has(x):
			g.append(keys[x])
		elif not (x is String):
			g.append(x)
	if g.is_empty():
		return []
	return [b[0], g, b[2]]

## PC keyboard glyphs of the frontend inputs (as on the MAP tab: font_lib_efigs_pc button_<n>
## or a key cap "t_<key>"), measured on the references (ui_pause_graphics_*: Tab, Esc, Enter).
func _glyph(b: Dictionary) -> Variant:
	if vr:
		# headset: the game's own pad glyphs (instructional_buttons numeric icons: 30 A, 31 B,
		# 32 X, 33 Y, 34 LB, 36 RB, 19 left stick left / right), which the Touch controllers
		# carry under the same letters: right A accept, right B back, left X apply (Apply
		# Changes), left Y, grips = LB / RB (GameUi._on_hand_button)
		match b["input"]:
			"INPUT_FRONTEND_ACCEPT": return 30
			"INPUT_FRONTEND_CANCEL": return 31
			"INPUT_FRONTEND_X": return 32
			"INPUT_FRONTEND_Y": return 33
			"INPUT_FRONTEND_LB": return 34
			"INPUT_FRONTEND_RB": return 36
		if b["icon"] == "ARROW_LEFTRIGHT":
			return 19
		return 30
	match b["input"]:
		"INPUT_FRONTEND_ACCEPT": return "b_1003"
		"INPUT_FRONTEND_CANCEL": return "t_Esc"
		"INPUT_FRONTEND_Y": return "t_Tab"
		"INPUT_FRONTEND_X": return "t_Space"
	if b["icon"] == "ARROW_LEFTRIGHT":
		return "b_2000"
	return "t_Enter"

# ---------------------------------------------------------------------------
# text

static func _txt(label: String) -> String:
	var s := GfxText.raw(label)
	return GfxText.to_scaleform(s) if not s.is_empty() else label

static func _txt_hash(h: String) -> String:
	var t := GfxText._table("global")
	return GfxText.to_scaleform(str(t.get_text(h, ""))) if t.has(h) else ""
