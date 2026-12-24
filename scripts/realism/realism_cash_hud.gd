class_name RealismCashHud
extends Node2D
## The game's money HUD for the Realism: Fuel mode's purchases: hud.gfx's HUD_CASH (the total, top right) and
## HUD_CASH_CHANGED (the "-$n" line under it), placed as frontend.xml places HUD_CASH / HUD_CASH_CHANGE
## (alignX R, alignY T, sizeX 0.2, sizeY 0.0428, listId 1: the change listed under the total), inside the safe
## zone. The components' own code shows, holds and fades them (SHOW -> STAY_ON_SCREEN -> HIDE).
## SET_PLAYER_CASH(params): params[0] the amount text, params[1] skip the fade-in; SET_PLAYER_CASH_CHANGE:
## params[0] the amount text, params[1] true = "+$" (green), false = "-$" (red).
## INFERRED: thousands separators in the amount (as the pause header's cash).

const SCREEN := Vector2(1280, 720)
const SIZE := Vector2(0.2, 0.0428)
const CASH_ID := 3          ## HUD_CASH's place in frontend.xml's component list
const CHANGE_ID := 11       ## HUD_CASH_CHANGE's

var player: GfxPlayer
var cash: GfxSprite
var change: GfxSprite
var _ok := false
var shown_cash := -1
var shown_change := 0

func _ready() -> void:
	player = GfxPlayer.new()
	player.clip_to_stage = false
	add_child(player)
	player.probe_tag = "cash"
	if not player.load_movie("hud"):
		return
	var root := player.root_clip()
	cash = _attach(root, "HUD_CASH", "cash", CASH_ID)
	change = _attach(root, "HUD_CASH_CHANGED", "cash_change", CHANGE_ID)
	if cash == null or change == null:
		return
	var safe := GfxGameServices.safe_margin
	var x := (1.0 - safe - SIZE.x) * SCREEN.x
	cash.matrix = Transform2D(0.0, Vector2(x, safe * SCREEN.y))
	change.matrix = Transform2D(0.0, Vector2(x, safe * SCREEN.y + SIZE.y * SCREEN.y))
	_ok = true

func _attach(root: GfxSprite, linkage: String, nm: String, id: int) -> GfxSprite:
	var c := root.attach_movie(linkage, nm, root.next_highest_depth(), null)
	if c == null:
		return null
	var vm := player.vm
	var o := c.as_object()
	var hud := vm.new_object()
	hud.set_member(vm, "isWideScreen", true)
	o.set_member(vm, "_HUD", hud)
	vm.call_method_on(o, "INITIALISE", [o])
	vm.call_method_on(o, "READY", [id])
	player.run_queue()
	return c

func ready_ok() -> bool:
	return _ok

## Shows the total and the change (negative: spent).
func show_change(total: int, delta: int) -> void:
	shown_cash = total
	shown_change = delta
	if not _ok:
		return
	var vm := player.vm
	vm.call_method_on(cash.as_object(), "SET_PLAYER_CASH", [vm.new_array([thousands(total), false])])
	if delta != 0:
		vm.call_method_on(change.as_object(), "SET_PLAYER_CASH_CHANGE", [vm.new_array([thousands(absi(delta)), delta > 0])])
	player.run_queue()
	player.dirty = true

static func thousands(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return ("-" if n < 0 else "") + s + out
