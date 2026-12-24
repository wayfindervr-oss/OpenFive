class_name CheatInput
extends RefCounted
## What the game's code does for cheat entry, for the scripts' cheat natives (cheat_controller polls them every frame;
## FORMATS "Cheats round"):
##
## * HAS_CHEAT_WITH_HASH_BEEN_ACTIVATED(hash, length): a pad button sequence. The pad's presses are kept as a string,
##   one character a button (A B X Y, LB 1, LT 2, RB 3, RT 4, d-pad U D L R); the cheat is entered when the joaat hash
##   of the last `length` characters is `hash`. That encoding is not public documentation: it is the one under which
##   30 of cheat_controller's 33 sequence hashes equal the joaat of the game's published sequences (the other 3, the
##   Dodo / Duke O'Death / Kraken, have no published sequence), so it is fixed by the game's own data.
## * HAS_PC_CHEAT_WITH_HASH_BEEN_ACTIVATED(hash): the PC cheat console's text, joaat of the upper-case string
##   ("BUZZOFF" = 2477105779, the constant cheat_controller passes): true on the frame after Enter.
##
## The pad comes from ScriptControls (host.pad: the buttons held this frame). VR-FORCED: the Quest controllers stand
## in for the pad's buttons (ScriptControls.pad_from_xr; FORMATS "Cheats round").

## pad button -> its character in the sequence string
const CODES := {"A": "A", "B": "B", "X": "X", "Y": "Y", "LB": "1", "LT": "2", "RB": "3", "RT": "4",
	"UP": "U", "DOWN": "D", "LEFT": "L", "RIGHT": "R"}
## the longest sequence is Skyfall's (16 presses)
const KEEP := 24

var history := ""
var _held := {}
var _pressed_now := false   ## a press completed the history this frame
var _pc_now := 0            ## the console's hash during this frame (0: none)
var _pc_queue: Array[int] = []
var entered: Array = []     ## [kind, hash] of the cheats the scripts took, newest last (tests, the log)

## The buttons held this frame (pad button name -> true). Called once a frame before the scripts run.
func update(held: Dictionary) -> void:
	_pressed_now = false
	for b in held:
		if held[b] and not _held.get(b, false) and CODES.has(b):
			press(b)
	_held = held.duplicate()
	_pc_now = _pc_queue.pop_front() if not _pc_queue.is_empty() else 0

## One pad button pressed (also the tests' way in).
func press(button: String) -> void:
	history += String(CODES.get(button, ""))
	if history.length() > KEEP:
		history = history.right(KEEP)
	_pressed_now = true

## The cheat console's text (Enter): the scripts see it on the next frame.
func enter_text(text: String) -> void:
	var t := text.strip_edges().to_upper()
	if t != "":
		_pc_queue.push_back(YscVm.joaat(t) & 0xFFFFFFFF)

func check_sequence(hash: int, length: int) -> bool:
	if not _pressed_now or length <= 0 or history.length() < length:
		return false
	if (YscVm.joaat(history.right(length)) & 0xFFFFFFFF) != (hash & 0xFFFFFFFF):
		return false
	history = ""   # taken: the same presses do not enter it again
	_pressed_now = false
	entered.push_back(["pad", hash & 0xFFFFFFFF])
	return true

func check_text(hash: int) -> bool:
	if _pc_now == 0 or _pc_now != (hash & 0xFFFFFFFF):
		return false
	entered.push_back(["pc", _pc_now])
	_pc_now = 0
	return true

## The sequence string of a list of pad buttons (tests, the docs).
static func encode(buttons: Array) -> String:
	var s := ""
	for b in buttons:
		s += String(CODES[b])
	return s
