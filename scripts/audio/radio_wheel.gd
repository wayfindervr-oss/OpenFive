class_name GtaRadioWheel
extends Node2D
## GTA V's own radio wheel: the HUD_RADIO_STATIONS_WHEEL component of the player's
## hud.gfx (linkage "HUD_RADIO_WHEEL", class com.rockstargames.gtav.hud.hudComponents.
## HUD_RADIO_STATIONS_WHEEL), run in our Scaleform player (scripts/ui/). The station icons
## are hud.gfx's own exports named like the stations (RADIO_01_CLASS_ROCK ..., MO_RADOFF),
## the names come from the game's text (setTextWithTranslation).
##
## The component's methods take one array argument (the hud container forwards a
## method's parameters that way): SET_RADIO_STATIONS([names]), DRAW_RADIO_STATIONS(),
## SELECT_RADIO_STATION([index]) (wheel open, the stick's pick highlighted),
## QUICK_SELECT_RADIO_STATION([index]) (next / previous: the ring hidden, the picked
## icon and name shown), SET_CURRENTLY_PLAYING([..]), HIDE().
## Placement: frontend.xml <component name="HUD_RADIO_STATIONS_WHEEL"> centre, posY
## -0.042, size 0.5625 x 1.0 of the 1280 x 720 screen -> a 720 x 720 area here.

signal changed(index: int)
## the component's VIBRATE_PAD (intensity 0..255, seconds): a controller pulse
signal vibrate(intensity: float, seconds: float)

const SIZE := Vector2(720, 720)
const OFF_Y := -0.042 * 720.0

var player: GfxPlayer
var wheel: Variant = null          ## the component clip (AsObject)
var stations: PackedStringArray = []
var selected := -1
var shown := false
var _hide_t := 0.0

func _ready() -> void:
	player = GfxPlayer.new()
	player.name = "Hud"
	add_child(player)
	player.probe_tag = "radio"
	if not player.load_movie("hud"):
		push_error("radio wheel: hud.gfx not exported")
		player = null
		return
	player.external_handler = _external
	var root: Variant = player.level_object(0)
	wheel = player.vm.call_method_on(root, "attachMovie", ["HUD_RADIO_WHEEL", "radioWheel", 260])
	if wheel == null:
		push_error("radio wheel: HUD_RADIO_WHEEL did not attach")
		return
	# the component's area: 720 x 720 at the stage centre, posY -0.042
	_setp(wheel, "_x", 0.0)
	_setp(wheel, "_y", OFF_Y)
	_call("INITIALISE", [])
	_setp(wheel, "_visible", false)

## GameInterface calls from the component: SET_TEXT_WITH_TRANSLATION(type, label, textField,
## html) fills the field with the game's text for the label (the station names); the rest
## goes to the shared game services.
func _external(name: String, args: Array) -> Variant:
	if name == "SET_TEXT_WITH_TRANSLATION" and args.size() >= 3:
		var txt := GfxText.to_scaleform(GfxText.raw(str(args[1])))
		player.vm.set_member(args[2], "htmlText" if args.size() > 3 and bool(args[3]) else "text", txt)
		return null
	if name == "VIBRATE_PAD" and args.size() >= 3:
		vibrate.emit(float(args[1]), float(args[2]))
		return null
	return player.services.handle(name, args)

func _setp(obj: Variant, prop: String, v: Variant) -> void:
	if player != null and obj != null:
		player.vm.set_member(obj, prop, v)

func _call(method: String, args: Array) -> Variant:
	if player == null or wheel == null:
		return null
	var r: Variant = player.vm.call_method_on(wheel, method, args)
	player.run_queue()
	player.dirty = true
	return r

## The wheel's stations in the game's order (RadioStationSettings wheel_position), with
## "MO_RADOFF" (radio off) first as in the game.
func set_stations(names: PackedStringArray) -> void:
	stations = names
	if player == null:
		return
	_call("SET_RADIO_STATIONS", [player.vm.new_array(Array(names))])
	_call("DRAW_RADIO_STATIONS", [])

## Wheel open with `index` highlighted (the stick's pick while the wheel is held).
func select(index: int) -> void:
	selected = index
	_setp(wheel, "_visible", true)
	_run(true)
	shown = true
	_hide_t = 0.0
	_call("SELECT_RADIO_STATION", [_args([index])])

## Next / previous station: the game's quick-select display (the new station's icon and
## name, the ring hidden), shown for QUICK_SHOW_S.
const QUICK_SHOW_S := 2.0
## quick selects so far (each one is a new display: GtaAudio places the VR panel ahead of the eyes again)
var quick_count := 0
func quick(index: int) -> void:
	quick_count += 1
	selected = index
	if shown:
		# stability round 14 (the 10-21 playtest: "the station name is often hidden behind the icon"): a quick select
		# while the last one still shows drew the new icon 40 px lower, over its name (frames 30 apart: the icon at
		# y 230 over the name at 214). The component is put back to its rest state first, as for a new display.
		_call("HIDE", [])
		_call("DRAW_RADIO_STATIONS", [])
	_setp(wheel, "_visible", true)
	_run(true)
	shown = true
	_hide_t = QUICK_SHOW_S
	_call("QUICK_SELECT_RADIO_STATION", [_args([index])])

func hide_wheel() -> void:
	shown = false
	_hide_t = 0.0
	_call("HIDE", [])
	_setp(wheel, "_visible", false)
	_run(false)

func _args(a: Array) -> Variant:
	return player.vm.new_array(a) if player != null else a

func _process(delta: float) -> void:
	if _hide_t > 0.0:
		_hide_t -= delta
		if _hide_t <= 0.0:
			hide_wheel()
	if not shown and player != null and not player.paused:
		_pause_in -= 1
		if _pause_in <= 0:
			player.paused = true
			set_process(false)   # (12-24: built at the load, most of its life hidden: nothing to do till _run)

## Stability round 14: the hud movie runs (timers, frame handlers, renders) only while the wheel shows, and two frames
## after it hides (its hidden state drawn); it ticked every frame of the session before.
var _pause_in := 0

func _run(on: bool) -> void:
	if player == null:
		return
	set_process(true)
	if on:
		player.paused = false
	_pause_in = 2
## Index on the wheel for a stick direction (x right, y up). drawStations places icon i
## at the screen angle pi / 2 + i x 2 pi / n (y down: radio off at the bottom, the stations
## running clockwise from it), as the game draws the ring.
func index_for_direction(v: Vector2) -> int:
	var n := stations.size()
	if n == 0 or v.length() < 0.5:
		return -1
	var phi := atan2(-v.y, v.x)   # screen angle of the stick (y down)
	return posmod(int(round((phi - PI * 0.5) / (TAU / float(n)))), n)

## Now playing under the station name (SET_CURRENTLY_PLAYING: artist, title, shareable).
func set_playing(artist: String, title: String) -> void:
	_call("SET_CURRENTLY_PLAYING", [_args([artist, title, false])])
