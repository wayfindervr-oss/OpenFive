class_name SavingHud
extends Node2D
## The game's saving indicator: hud_saving.gfx (HUD_SAVING: the spinning save icon with "Saving" beside it, bottom
## right), placed as frontend.xml places the component: <component name="HUD_SAVING" alignX="R" alignY="B" posX="0.0"
## posY="0.0" sizeX="0.3125" sizeY="0.042">, inside the safe zone, on the 1280 x 720 screen. The component's own
## SET_SAVING_TEXT_STANDALONE(icon style, text) lays the text out and fades it in (FADE_DURATION); HIDE_SAVING takes it
## off. Icon styles: HUD_SAVING's SAVEGAME_ICON_STYLE_* (0 none, 1 working, 2 success, 3 failed, 4 cloud working).
##
##   var s := SavingHud.new(); screen.add_child(s)
##   s.show_saving()       # while a save writes (autosave, the save menu)
##   s.hide_saving()

const SCREEN := Vector2(1280, 720)
## frontend.xml HUD_SAVING sizeX / sizeY (the movie's 400 x 31 stage)
const SIZE := Vector2(0.3125, 0.042)
const ICON_WORKING := 1
## "Saving" (the game's text, known by hash; INFERRED which of the build's three "Saving" strings the code passes)
const TXT_SAVING := "d88ef537"

var player: GfxPlayer
var showing := false
var text := ""
var _ok := false

func _ready() -> void:
	player = GfxPlayer.new()
	player.clip_to_stage = false
	add_child(player)
	if not player.load_movie("hud_saving"):
		return
	var st := player.stage_size()
	var safe := GfxGameServices.safe_margin
	var size := SIZE * SCREEN
	player.scale = size / st
	player.position = SCREEN * (1.0 - safe) - size
	_ok = true
	if showing:
		_show()

static func saving_text() -> String:
	var t := GfxText._table("global")
	return str(t.get_text(TXT_SAVING, "")) if t.has(TXT_SAVING) else ""

func show_saving() -> void:
	showing = true
	if _ok:
		_show()

func _show() -> void:
	text = saving_text()
	player.call_method("SET_SAVING_TEXT_STANDALONE", [float(ICON_WORKING), GfxText.to_scaleform(text)])
	player.dirty = true

func hide_saving() -> void:
	showing = false
	if _ok:
		player.call_method("HIDE_SAVING", [])
		player.dirty = true
