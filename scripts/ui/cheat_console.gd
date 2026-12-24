class_name CheatConsole
extends CanvasLayer
## The PC version's cheat console (desktop only): the tilde key (~ / `) opens a one-line text entry at the top of the
## screen; Enter sends the text to the scripts (CheatInput.enter_text: HAS_PC_CHEAT_WITH_HASH_BEEN_ACTIVATED, the
## joaat of the upper-case string) and closes it, Esc or the tilde key closes it. While it is open the keyboard types
## (FrontendState.text_entry: the player stands still). The console is the game's code, not a Scaleform movie: its
## look (a dark bar across the top, the text in white) is INFERRED from the PC game (FORMATS "Cheats round").
## VR: the headset has no keyboard; the phone's dialler is the VR way to enter a cheat by name (its numbers), and the
## pad sequences work on the controllers (ScriptControls.pad_from_xr).

const MAX_LEN := 32
const BAR_H := 34.0
const BAR_COLOUR := Color(0, 0, 0, 0.7)

var host  # ScriptHost
var open := false
var text := ""
var _bar: ColorRect
var _label: Label
var _blink := 0.0

func _ready() -> void:
	layer = 20
	_bar = ColorRect.new()
	_bar.color = BAR_COLOUR
	_bar.anchor_right = 1.0
	_bar.offset_bottom = BAR_H
	_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_bar)
	_label = Label.new()
	_label.position = Vector2(12, 4)
	_label.add_theme_color_override("font_color", Color(1, 1, 1))
	_label.add_theme_font_size_override("font_size", 20)
	_bar.add_child(_label)
	_bar.visible = false

static func is_toggle(k: InputEventKey) -> bool:
	return k.keycode == KEY_QUOTELEFT or k.keycode == KEY_ASCIITILDE or k.physical_keycode == KEY_QUOTELEFT

func _input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or (event.echo and not open):
		return
	var k := event as InputEventKey
	if is_toggle(k) and not k.echo:
		set_open(not open)
		get_viewport().set_input_as_handled()
		return
	if not open:
		return
	match k.keycode:
		KEY_ENTER, KEY_KP_ENTER:
			submit()
		KEY_ESCAPE:
			set_open(false)
		KEY_BACKSPACE:
			text = text.left(text.length() - 1)
		_:
			var c := char(k.unicode) if k.unicode > 0 else ""
			var letter := c.length() == 1 and ((c >= "a" and c <= "z") or (c >= "A" and c <= "Z") or (c >= "0" and c <= "9"))
			if letter and text.length() < MAX_LEN:
				text += c.to_upper()
	get_viewport().set_input_as_handled()
	_refresh()

func set_open(on: bool) -> void:
	open = on
	text = ""
	FrontendState.text_entry = on
	_bar.visible = on
	_refresh()

## Enter: the text to the scripts (the game takes any text; cheat_controller answers the ones it knows).
func submit() -> void:
	if text != "" and host != null and host.get("cheat_input") != null:
		host.cheat_input.enter_text(text)
	set_open(false)

func _process(delta: float) -> void:
	if not open:
		return
	_blink += delta
	_refresh()

func _refresh() -> void:
	if _label != null:
		_label.text = text + ("_" if fmod(_blink, 1.0) < 0.5 else "")

func _exit_tree() -> void:
	if open:
		FrontendState.text_entry = false
