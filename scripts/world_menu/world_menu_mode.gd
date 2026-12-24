class_name WorldMenuMode
extends RefCounted
## The optional World menu's On / Off (the pause row QuestPrefs.PREF_WORLD_MENU; user-approved 2026-10-26, off by
## default; FORMATS "Optional modes (not 1:1)" > "World menu"). A class of its own with no dependencies, so QuestPrefs
## (and everything that loads it) does not pull in the menu's scene code (scripts/world_menu/world_menu.gd).

static var enabled := false
static var _read := false
## the WorldMenu node (untyped: see above), released when the mode goes Off
static var instance: Object = null

## The mode from the pause row the first time it is asked.
static func is_enabled() -> bool:
	if not _read:
		_read = true
		enabled = QuestPrefs.get_prefs().get_value(QuestPrefs.PREF_WORLD_MENU) == 1
	return enabled

static func set_enabled(on: bool) -> void:
	_read = true
	if on == enabled:
		return
	enabled = on
	print("[world_menu] mode %s" % ("on" if on else "off"))
	if not on and instance != null and is_instance_valid(instance):
		instance.call("release_all")
