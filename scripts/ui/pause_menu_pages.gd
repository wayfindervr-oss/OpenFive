class_name PauseMenuPages
extends RefCounted
## The game's own data behind two pause menu pages, read at run time from the player's files
## (exported by converter/gta5/gfx_export.export_ui_data to gamedata/ui):
##  * common/data/ui/spstatssetupui.xml: the story-mode STATS tab, categories (Category label
##    SP_STATS1..8) and their stats (name, type, visibility, ReplaceLabel, details);
##  * common/data/ui/controls.xml: the Gamepad settings page's controller diagram, per input
##    scheme (INPUT_TYPE_ON_FOOT ...) the label groups and, per control type, the order the 18
##    groups go to the picture's callouts (SET_CONTROL_LABELS).

static var _cache: PauseMenuPages

## [{label, stats: [{name, type, visible, details, label, character, replace: [[min, max, label, raw]]}]}]
var stat_categories: Array = []
## scheme -> {groups: {id: [[label, context]]}, types: {type: [group ids]}}
var control_schemes: Dictionary = {}
## how long each control screen stays up (controls.xml <controls display_duration>)
var display_duration_ms := 3000

static func get_data() -> PauseMenuPages:
	if _cache == null:
		_cache = PauseMenuPages.new()
		_cache._load_stats(GfxLibrary.root + "/spstatssetupui.xml")
		_cache._load_controls(GfxLibrary.root + "/controls.xml")
	return _cache

func _load_stats(path: String) -> void:
	var p := XMLParser.new()
	if not FileAccess.file_exists(path) or p.open(path) != OK:
		return
	var cat: Dictionary = {}
	var stat: Dictionary = {}
	while p.read() == OK:
		match p.get_node_type():
			XMLParser.NODE_ELEMENT:
				match p.get_node_name():
					"Category":
						cat = {"label": p.get_named_attribute_value_safe("label"), "stats": []}
						stat_categories.append(cat)
					"stat":
						stat = {"name": p.get_named_attribute_value_safe("name"),
							"type": p.get_named_attribute_value_safe("type"),
							"visible": p.get_named_attribute_value_safe("visible"),
							"details": p.get_named_attribute_value_safe("details"),
							"label": p.get_named_attribute_value_safe("label"),
							"character": p.get_named_attribute_value_safe("characterStat") != "false",
							"replace": []}
						if not cat.is_empty():
							(cat["stats"] as Array).append(stat)
					"ReplaceLabel":
						if not stat.is_empty():
							(stat["replace"] as Array).append([p.get_named_attribute_value_safe("minValue").to_int(),
								p.get_named_attribute_value_safe("maxValue").to_int(),
								p.get_named_attribute_value_safe("label"),
								p.get_named_attribute_value_safe("rawNumber") == "true"])

func _load_controls(path: String) -> void:
	var p := XMLParser.new()
	if not FileAccess.file_exists(path) or p.open(path) != OK:
		return
	var scheme: Dictionary = {}
	var group: Array = []
	var ctrl: Array = []
	var in_label := false
	var label_ctx := ""
	while p.read() == OK:
		match p.get_node_type():
			XMLParser.NODE_ELEMENT:
				match p.get_node_name():
					"controls":
						display_duration_ms = p.get_named_attribute_value_safe("display_duration").to_int()
					"context":
						scheme = {"groups": {}, "types": {}}
						control_schemes[p.get_named_attribute_value_safe("scheme")] = scheme
					"labelgroup":
						group = []
						if not scheme.is_empty():
							scheme["groups"][p.get_named_attribute_value_safe("id").to_int()] = group
					"label":
						in_label = true
						label_ctx = p.get_named_attribute_value_safe("context")
					"control":
						ctrl = []
						if not scheme.is_empty():
							scheme["types"][p.get_named_attribute_value_safe("type").to_int()] = ctrl
					"input":
						ctrl.append(p.get_named_attribute_value_safe("labelgroup_id").to_int())
			XMLParser.NODE_TEXT:
				if in_label:
					var t := p.get_node_data().strip_edges()
					if not t.is_empty():
						group.append([t, label_ctx])
			XMLParser.NODE_ELEMENT_END:
				if p.get_node_name() == "label":
					in_label = false

## The 18 callout labels (text keys) of a scheme / control type, in SET_CONTROL_LABELS order, for
## control screen `screen`: the page cycles its screens every display_duration ms, each input's
## label group showing its screen-th label (wrapping) among the labels whose context applies
## (ui_pause_settings_03 shows screen 0, ui_pause_settings_04 screen 1: "AIM WEAPON / LOCK-ON",
## "INTERACTION MENU", "PHONE UP", "SNIPER / CAMERA ZOOM" ...).
func control_labels(scheme_name: String, control_type: int, screen := 0, contexts: Dictionary = {}) -> Array:
	var sc: Dictionary = control_schemes.get(scheme_name, {})
	var order: Array = sc.get("types", {}).get(control_type, sc.get("types", {}).get(0, []))
	var out: Array = []
	for gid in order:
		var g: Array = sc["groups"].get(gid, [])
		var ok: Array = []
		for l in g:
			if str(l[1]).is_empty() or contexts.get(str(l[1]), false):
				ok.append(l[0])
		out.append(ok[screen % ok.size()] if not ok.is_empty() else "")
	return out

## How many control screens the scheme cycles through (its longest label group).
func control_screens(scheme_name: String, contexts: Dictionary = {}) -> int:
	var n := 1
	var sc: Dictionary = control_schemes.get(scheme_name, {})
	for g in sc.get("groups", {}).values():
		var k := 0
		for l in g:
			if str(l[1]).is_empty() or contexts.get(str(l[1]), false):
				k += 1
		n = maxi(n, k)
	return n
