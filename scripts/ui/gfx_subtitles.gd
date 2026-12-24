class_name GfxSubtitles
extends Node2D
## Subtitles as the game draws them: hud.gfx's HUD_SUBTITLE_TEXT component (white text with its
## authored glow / drop shadow, word-wrapped, centred, bottom at y 120 of the component), placed by
## frontend.xml: <component name="HUD_SUBTITLE_TEXT" alignX="C" alignY="B" posX="0.0"
## posY=".0051" sizeX="1.0" sizeY="0.167">, inside the safe zone. 1280 x 720 screen units.
##
##   var subs := GfxSubtitles.new(); add_child(subs)
##   subs.show_text("~z~Line one.", 3500)       # text as GTA stores it; ms on screen
##   subs.clear()

const SCREEN := Vector2(1280, 720)
const POS_Y := 0.0051
const SIZE_Y := 0.167

var player: GfxPlayer
var comp: GfxSprite
var _left := 0.0                # seconds the line stays (game time: frame deltas), 0 = until cleared
var _ok := false
var _pending: Variant = null    # [text, ms, cutscene] asked for before _ready
var showing := false            # a line is up (the script screen hides its panel when nothing is)

func _ready() -> void:
	player = GfxPlayer.new()
	player.clip_to_stage = false
	add_child(player)
	player.probe_tag = "subs"
	if not player.load_movie("hud"):
		return
	var root := player.root_clip()
	comp = root.attach_movie("HUD_SUBTITLE_TEXT", "subtitles", root.next_highest_depth(), null)
	if comp == null:
		return
	var vm := player.vm
	var o := comp.as_object()
	# the HUD object the component asks for display facts (widescreen, bigger text option)
	var hud := vm.new_object()
	hud.set_member(vm, "isWideScreen", true)
	hud.set_member(vm, "NEEDS_BIGGER_HELP_AND_SUBTITLES", false)
	o.set_member(vm, "_HUD", hud)
	vm.call_method_on(o, "INITIALISE", [o])
	player.run_queue()
	var safe := GfxGameServices.safe_margin
	# component box: full width, bottom-aligned at posY above the safe bottom; origin at its
	# top left (its CONTENT sits at x 640, the text centred on it and ending at y 120)
	var top := (1.0 - safe - POS_Y - SIZE_Y) * SCREEN.y
	comp.matrix = Transform2D(0.0, Vector2(0.0, top))
	_ok = true
	if _pending != null:
		var pd: Array = _pending
		_pending = null
		show_text(pd[0], pd[1], pd[2])

## Shows one subtitle line (GTA text with tokens) for `ms` milliseconds (0 = until cleared).
func show_text(text: String, ms: int = 0, cutscene := false) -> void:
	if not _ok:
		_pending = [text, ms, cutscene]
		return
	var o := comp.as_object()
	var arr := player.vm.new_array([GfxText.to_scaleform(text.replace("~z~", "")), cutscene])
	player.vm.call_method_on(o, "SET_SUBTITLE_TEXT_RAW", [arr])
	player.run_queue()
	player.dirty = true
	showing = true
	_left = ms / 1000.0 if ms > 0 else 0.0

func clear() -> void:
	_pending = null
	showing = false
	if not _ok:
		return
	player.vm.call_method_on(comp.as_object(), "CLEAR_SUBTITLE_TEXT_NOW", [])
	player.run_queue()
	player.dirty = true
	_left = 0.0

func _process(d: float) -> void:
	if _left > 0.0:
		_left -= d
		if _left <= 0.0:
			clear()
