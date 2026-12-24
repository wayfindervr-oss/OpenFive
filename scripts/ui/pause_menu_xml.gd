class_name PauseMenuXml
extends RefCounted
## The game's pause menu definition, read at run time from the player's own
## common/data/ui/pausemenu.xml (exported to gamedata/ui/pausemenu.xml): every
## screen (MENU_UNIQUE_ID_*), its movie (cGfxFilename), its rows (cTextId,
## MenuAction, MenuPref, MenuOption, MenuUniqueId, Contexts, platform) and its
## button prompts, plus the value lists of every MenuOption (MenuDisplayOptions).
## The pause menu (GfxPauseMenu) builds its pages from this exactly as the
## game's CPauseMenu does: nothing about the menu's structure or text is ours.

static var _cache: PauseMenuXml

## screen name -> {"gfx": String, "items": Array[Dictionary], "buttons": Array[Dictionary], "flags": String}
var screens: Dictionary = {}
## MENU_OPTION_* -> Array[String] of text labels
var options: Dictionary = {}

static func get_data() -> PauseMenuXml:
	if _cache == null:
		var d := PauseMenuXml.new()
		d.load_file(GfxLibrary.root + "/pausemenu.xml")
		# a menu built before the headset's UI pack is mounted gets an empty one, not cached (as GfxLibrary's misses):
		# the next menu reads the mounted file (an empty cached copy would leave every later menu without its rows)
		if not available():
			return d
		_cache = d
	return _cache

static func available() -> bool:
	return FileAccess.file_exists(GfxLibrary.root + "/pausemenu.xml")

func load_file(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var p := XMLParser.new()
	if p.open(path) != OK:
		return false
	# a light tree walk: element stack, current screen / item / option being filled
	var stack: Array[String] = []
	var screen: Dictionary = {}
	var item: Dictionary = {}
	var button: Dictionary = {}
	var option_name := ""
	var option_items: Array = []
	var in_display_options := false
	var text := ""
	while p.read() == OK:
		match p.get_node_type():
			XMLParser.NODE_ELEMENT:
				var nm := p.get_node_name()
				var empty := p.is_empty()
				var parent: String = stack[-1] if not stack.is_empty() else ""
				text = ""
				if nm == "Item" and parent == "MenuScreens":
					screen = {"gfx": "", "items": [], "buttons": [], "flags": "", "name": ""}
				elif nm == "Item" and parent == "MenuItems" and not screen.is_empty():
					item = {"text": "", "action": "", "pref": "", "option": "", "unique": "", "unique_hash": "",
						"contexts": "", "flags": "", "platform": p.get_named_attribute_value_safe("platform")}
				elif nm == "CMenuButton" and not screen.is_empty():
					button = {"hash": "", "input": "", "icon": "", "contexts": ""}
				elif nm == "Item" and parent == "DisplayValues":
					option_name = ""
					option_items = []
				elif nm == "MenuDisplayOptions":
					in_display_options = true
				elif nm == "Item" and parent == "MenuDisplayOptions":
					pass
				if not empty:
					stack.append(nm)
			XMLParser.NODE_TEXT:
				text += p.get_node_data()
			XMLParser.NODE_ELEMENT_END:
				var nm := p.get_node_name()
				if not stack.is_empty():
					stack.pop_back()
				var parent: String = stack[-1] if not stack.is_empty() else ""
				var t := text.strip_edges()
				text = ""
				if in_display_options and nm == "cTextId":
					option_items.append(t)
				elif nm == "MenuDisplayOptions":
					in_display_options = false
				elif nm == "MenuOption" and parent == "Item" and stack.size() >= 2 and stack[-2] == "DisplayValues":
					option_name = t
				elif nm == "Item" and parent == "DisplayValues":
					if not option_name.is_empty():
						options[option_name] = option_items
				elif not button.is_empty():
					match nm:
						"hButtonHash": button["hash"] = t
						"ButtonInput": button["input"] = t
						"RawButtonIcon": button["icon"] = t
						"Contexts": button["contexts"] = t
						"CMenuButton":
							(screen["buttons"] as Array).append(button)
							button = {}
				elif not item.is_empty():
					match nm:
						"cTextId": item["text"] = t
						"MenuAction": item["action"] = t
						"MenuPref": item["pref"] = t
						"MenuOption": item["option"] = t
						"MenuUniqueId": item["unique"] = t
						"MenuUniqueIdHash": item["unique_hash"] = t
						"Contexts": item["contexts"] = t
						"Flags": item["flags"] = t   # e.g. InitiallyDisabled (the scan rows)
						"Item":
							(screen["items"] as Array).append(item)
							item = {}
				elif not screen.is_empty():
					match nm:
						"MenuScreen": screen["name"] = t
						"cGfxFilename": screen["gfx"] = t
						"Flags":
							if parent == "Item":
								screen["flags"] = t
						"Item":
							if parent == "MenuScreens":
								screens[screen["name"]] = screen
								screen = {}
	return not screens.is_empty()

## Contexts string as pausemenu.xml writes it ("*ALL*,x64", "*NONE*,StreamingBuild,*ALL*,x64",
## "*ANY*,InSP"): each mode keyword applies to the names after it; a plain list means *ANY*.
static func contexts_match(ctx: String, active: Dictionary) -> bool:
	if ctx.strip_edges().is_empty():
		return true
	var mode := "*ANY*"
	var groups: Dictionary = {}
	for raw in ctx.split(","):
		var n := raw.strip_edges()
		if n.is_empty():
			continue
		if n.begins_with("*") and n.ends_with("*"):
			mode = n
			if not groups.has(mode):
				groups[mode] = []
			continue
		if not groups.has(mode):
			groups[mode] = []
		(groups[mode] as Array).append(n)
	for m in groups.keys():
		var names: Array = groups[m]
		if names.is_empty():
			continue
		match m:
			"*ALL*":
				for n in names:
					if not active.has(n):
						return false
			"*NONE*":
				for n in names:
					if active.has(n):
						return false
			_:
				var any := false
				for n in names:
					if active.has(n):
						any = true
				if not any:
					return false
	return true

## A screen's rows that this build shows (platform and contexts), in order.
func visible_items(screen_name: String, active: Dictionary, platform := "pc") -> Array:
	var out: Array = []
	var s: Dictionary = screens.get(screen_name, {})
	for it in s.get("items", []):
		var pf: String = it["platform"]
		if not pf.is_empty() and not _platform_ok(pf, platform):
			continue
		if not contexts_match(it["contexts"], active):
			continue
		out.append(it)
	return out

static func _platform_ok(pf: String, platform: String) -> bool:
	var p := pf.to_lower()
	if p.begins_with("!"):
		return not _platform_ok(p.substr(1), platform)
	if p == "pc_only":
		return platform == "pc"
	for part in p.split("|"):
		if part == platform or (platform == "pc" and part in ["pc", "x64", "win64"]):
			return true
	return false
