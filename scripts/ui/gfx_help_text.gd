class_name GfxHelpText
extends Node2D
## Help text as the game draws it: hud.gfx's HUD_HELP_TEXT component (the dark box top left with the
## white help line), placed by frontend.xml: <component name="HUD_HELP_TEXT" alignX="L" alignY="T"
## posX="0.0" posY="0.0" sizeX="0.203" sizeY="0.389">, inside the safe zone. 1280 x 720 screen units.
## The component's own SET_HELP_TEXT_RAW([text, fade type, ticket]) lays it out, times it
## (calculateOnScreenDuration) and fades it; CLEAR_HELP_TEXT fades it out.
##
##   var help := GfxHelpText.new(); add_child(help)
##   help.show_text("Press ~INPUT_CONTEXT~ to answer.")   # text as GTA stores it
##   help.clear()

const SCREEN := Vector2(1280, 720)
## HUD_HELP_TEXT's place in frontend.xml's component list (HUD 0, WANTED_STARS 1 ... STREET_NAME 9, HELP_TEXT 10)
const COMPONENT_ID := 10

var player: GfxPlayer
var comp: GfxSprite
var text := ""
var _ok := false
var _pending: Variant = null
var _ticket := 0

func _ready() -> void:
	player = GfxPlayer.new()
	player.clip_to_stage = false
	add_child(player)
	player.probe_tag = "help"
	if not player.load_movie("hud"):
		return
	var root := player.root_clip()
	comp = root.attach_movie("HUD_HELP_TEXT", "help", root.next_highest_depth(), null)
	if comp == null:
		return
	var vm := player.vm
	var o := comp.as_object()
	var hud := vm.new_object()
	hud.set_member(vm, "isWideScreen", true)
	hud.set_member(vm, "NEEDS_BIGGER_HELP_AND_SUBTITLES", false)
	o.set_member(vm, "_HUD", hud)
	vm.call_method_on(o, "INITIALISE", [o])
	# the game's HUD code calls READY(component id) once the component is in place: it takes its
	# background clips and colours them HUD_COLOUR_INGAME_BG (without it the box stays white)
	vm.call_method_on(o, "READY", [COMPONENT_ID])
	player.run_queue()
	var safe := GfxGameServices.safe_margin
	comp.matrix = Transform2D(0.0, Vector2(safe * SCREEN.x, safe * SCREEN.y))
	_ok = true
	if _pending != null:
		var t: String = _pending
		_pending = null
		show_text(t)

## Shows a help message (GTA text with tokens). The same text again keeps it up without re-fading.
func show_text(t: String) -> void:
	if not _ok:
		_pending = t
		return
	if t == text:
		return
	text = t
	_ticket += 1
	var arr := player.vm.new_array([GfxText.to_scaleform(GfxText.strip_buttons(t)), -1, _ticket])
	player.vm.call_method_on(comp.as_object(), "SET_HELP_TEXT_RAW", [arr])
	player.run_queue()
	player.dirty = true

func clear(now := false) -> void:
	_pending = null
	text = ""
	if not _ok:
		return
	player.vm.call_method_on(comp.as_object(), "CLEAR_HELP_TEXT_NOW" if now else "CLEAR_HELP_TEXT", [])
	player.run_queue()
	player.dirty = true
