class_name CharSwitchMode
extends RefCounted
## The optional Character switching mode's On / Off (the pause row QuestPrefs.PREF_CHAR_SWITCH, Settings > Display;
## user-approved 2026-10-27, off by default; FORMATS "Optional modes (not 1:1)" > "Character switching in free roam").
## Free roam runs the game's boot as a new game (FreeRoamScripts), where only the story's flow would make Franklin and
## Trevor switchable. With the mode on, FreeRoamSwitch gives the game's switch scripts the story state they read
## (the three characters met and available) and the controllers map the game's character wheel; the selector,
## player_controller_b, the switch scenes and the switch itself are the game's scripts. A class of its own with no
## dependencies, so QuestPrefs (and everything that loads it) does not pull in the switch code.

static var enabled := false
static var _read := false

## The mode from the pause row (or `--char-switch`) the first time it is asked.
static func is_enabled() -> bool:
	if not _read:
		_read = true
		enabled = "--char-switch" in OS.get_cmdline_user_args()
		if not enabled:
			# (QuestPrefs loaded by path: ScriptControls reads this class, and must not pull the prefs' engine knobs in)
			var qp: GDScript = load("res://scripts/ui/quest_prefs.gd")
			var prefs: Object = qp.call("get_prefs") if qp != null else null
			enabled = prefs != null and prefs.call("get_value", PREF) == 1
	return enabled

## QuestPrefs.PREF_CHAR_SWITCH
const PREF := "QC_PREF_CHAR_SWITCH"

static func set_enabled(on: bool) -> void:
	_read = true
	if on == enabled:
		return
	enabled = on
	print("[char_switch] mode %s" % ("on" if on else "off"))
