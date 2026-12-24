class_name ScriptConversation
extends RefCounted
## Scripted conversations (AUDIO conversation natives) played by the host, so
## IS_SCRIPTED_CONVERSATION_ONGOING / IS_MOBILE_PHONE_CALL_ONGOING stay true
## until every line has played, as the game's dialogue_handler expects.
##
## Data: everything comes from the scripts and the player's game files. A line
## (ADD_LINE_TO_CONVERSATION) names its speaker (ADD_PED_TO_CONVERSATION:
## ped + voice), its audio filename (the text table entry the script read with
## GET_FILENAME_FOR_AUDIO_CONVERSATION) and its subtitle label in the
## conversation's text block (REQUEST_ADDITIONAL_TEXT, e.g. ARM1AUD).
## Subtitle text is resolved through scripts/ui/gfx_text.gd (the GXT2 tables);
## speech audio through `host.speech_player.play_line(info) -> seconds` (the
## audio side decodes the ss_* speech AWCs; the AWC stem is the block name
## without its "AUD" suffix). Without audio a line lasts an estimate from its
## subtitle length (ESTIMATE_*), recorded as a gap.
##
## UI: every step goes out as host.ui_call("conversation", {call: start | line
## | end, phone, ...}); lines with subtitles also as the usual "text" event of
## kind "subtitle" (label + resolved text) so the subtitle panel shows them.

const ESTIMATE_BASE_MS := 600
const ESTIMATE_MS_PER_CHAR := 55
const ESTIMATE_MIN_MS := 1500
const ESTIMATE_MAX_MS := 9000
const GAP_BETWEEN_LINES_MS := 150

var host
var peds := {}        # speaker index -> {ped, voice}
var lines: Array = [] # line dictionaries, in order
var phone := false
var subtitles := true
var state := "idle"   # idle | preloaded | playing | paused
var line := -1        # index of the line playing, -1 none
var _left_ms := 0     # time left in the current line (or the gap after it)
var _in_gap := false
var text_blocks := {} # additional text slot -> block name (lower case)

func _init(h) -> void:
	host = h

# -- building (CREATE_NEW / ADD_PED / ADD_LINE) -------------------------------------

func create() -> void:
	if state != "idle":
		stop(false)
	peds = {}
	lines = []

func add_ped(index: int, ped: int, voice: String) -> void:
	peds[index] = {"ped": ped, "voice": voice}

func add_line(speaker: int, filename: String, label: String, listener: int, volume: int, flags: Array) -> void:
	lines.push_back({"speaker": speaker, "filename": filename, "label": label, "listener": listener,
		"volume": volume, "flags": flags})

# -- control -------------------------------------------------------------------------

func preload_conversation(is_phone: bool, show_subtitles: bool) -> void:
	phone = is_phone
	subtitles = show_subtitles
	state = "preloaded" if not lines.is_empty() else "idle"
	line = -1

func start(is_phone: bool, show_subtitles: bool) -> void:
	preload_conversation(is_phone, show_subtitles)
	start_preloaded()

func start_preloaded() -> void:
	if state != "preloaded":
		return
	state = "playing"
	host.ui_call("conversation", {"call": "start", "phone": phone, "lines": lines.size(), "block": block()})
	_begin(0)

## Stops the conversation; returns the line it was on (STOP_SCRIPTED_CONVERSATION's result).
func stop(finish_line: bool) -> int:
	var at := line
	if state == "idle":
		return 0
	if finish_line and state == "playing" and line >= 0 and not _in_gap:
		lines = lines.slice(0, line + 1)  # play out the current line, then end
		return at
	_end()
	return maxi(at, 0)

func pause(on: bool) -> void:
	if on and state == "playing":
		state = "paused"
	elif not on and state == "paused":
		state = "playing"

func skip_line() -> void:
	if state == "playing":
		_left_ms = 0
		_in_gap = true

func ongoing() -> bool:
	return state != "idle"

func phone_call_ongoing() -> bool:
	return phone and state != "idle"

func loaded() -> bool:
	return state != "idle"

func current_line() -> int:
	return line if state != "idle" else -1

## Advances the playing line by `ms` (called once per host frame).
func tick(ms: int) -> void:
	if state != "playing":
		return
	_left_ms -= ms
	if _left_ms > 0:
		return
	# the overshoot past a frame boundary is carried, so lines keep their real length
	if not _in_gap:
		_in_gap = true
		_left_ms += GAP_BETWEEN_LINES_MS
		if _left_ms > 0:
			return
	if line + 1 < lines.size():
		var carry := _left_ms
		_begin(line + 1)
		_left_ms += carry
	else:
		_end()

# -- lines ---------------------------------------------------------------------------

## The conversation's text block (the most recent additional text that ends in AUD).
func block() -> String:
	for slot in text_blocks:
		if String(text_blocks[slot]).ends_with("aud"):
			return text_blocks[slot]
	return ""

func _begin(i: int) -> void:
	line = i
	_in_gap = false
	var l: Dictionary = lines[i]
	var sp: Dictionary = peds.get(l.speaker, {})
	var text := text_for(l.label)
	var blk := block()
	var info := {"filename": l.filename, "label": l.label, "voice": sp.get("voice", ""), "ped": sp.get("ped", 0),
		"speaker": l.speaker, "listener": l.listener, "phone": phone, "headset": l.flags.size() > 5 and l.flags[5],
		"block": blk, "awc": blk.trim_suffix("aud")}
	var secs := -1.0
	if host.speech_player != null and host.speech_player.has_method("play_line"):
		secs = float(host.speech_player.play_line(info))
	if secs > 0.0:
		_left_ms = int(secs * 1000.0)
	else:
		_left_ms = clampi(ESTIMATE_BASE_MS + ESTIMATE_MS_PER_CHAR * text.length(), ESTIMATE_MIN_MS, ESTIMATE_MAX_MS)
		host.gap("speech", "%s/%s" % [info.awc, l.filename])
	info["ms"] = _left_ms
	info["text"] = text
	info["index"] = i
	info["call"] = "line"
	host.ui_call("conversation", info)
	if subtitles and l.label != "":
		host.ui_call("text", {"kind": "subtitle", "label": l.label, "parts": [], "text": text, "ms": _left_ms,
			"conversation": true, "args": []})

func _end() -> void:
	if host.speech_player != null and host.speech_player.has_method("stop_line"):
		host.speech_player.stop_line()
	var was_phone := phone
	state = "idle"
	line = -1
	_in_gap = false
	host.ui_call("conversation", {"call": "end", "phone": was_phone})

## A label's text from the game's text tables: the conversation block first, then global.
func text_for(label: String) -> String:
	if label == "":
		return ""
	var tables := PackedStringArray()
	for slot in text_blocks:
		tables.push_back(String(text_blocks[slot]))
	tables.push_back("global")
	var gt = load("res://scripts/ui/gfx_text.gd") if ResourceLoader.exists("res://scripts/ui/gfx_text.gd") else null
	if gt == null:
		return ""
	return gt.raw(label, tables)
