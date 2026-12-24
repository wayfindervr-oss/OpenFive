class_name GtaSpeechPlayer
extends Node
## Scripted speech for ScriptConversation (scripts/script_vm/script_conversation.gd):
## host.speech_player.play_line(info) -> seconds, stop_line().
##
## Data: gamedata/audio/speech.json + speech/<awc>.qspb (converter/gta5/audio_speech.py):
## the ss_* AWCs, one bank per AWC, the game's ADPCM frames unchanged. A line's
## waves are the takes "<filename>_01", "_02", ... of AWC info.awc (the text block
## without "AUD"); stream id = joaat(name) & 0x1FFFFFFF. When a line has several
## takes one is picked at random (inferred: the scripted-speech metadata that would
## choose a take is not in any public format; calibrate with the capture).
##
## Output ("submix"):
##  * info.headset: the "Headset" bus (band-limited radio headset, inferred EQ);
##  * info.phone and the speaker is not the player: the "Phone" bus (telephone band,
##    inferred EQ), heard in the head (2D);
##  * otherwise positional, at the speaking ped's head (AudioStreamPlayer3D on host.entity(ped)),
##    2D when the ped has no node.
## The returned length is the take's exact sample count / rate.

const Bank := preload("res://scripts/audio/gta_audio_bank.gd")
const Voice := preload("res://scripts/audio/adpcm_voice.gd")
const HEAD_HEIGHT := 1.65
const BANK_CACHE := 4

var host = null
var bus_world := AudioBuses.bus("Dialogue")
var rng := RandomNumberGenerator.new()

var _index: Dictionary = {}
var _banks: Dictionary = {}   # awc -> {bytes, table: {id: [offset, frames, samples, rate, headroom]}}
var _order: Array = []
var _current: Node = null     # the player node of the line playing

func _init(h = null) -> void:
	host = h

func _ready() -> void:
	_ensure_buses()
	rng.randomize()
	_load_index()

## Loaded on demand as well: on the headset the audio pack may be mounted after this
## node is ready, and a first call must not leave the index empty for the session.
func _load_index() -> void:
	if not _index.is_empty():
		return
	var d: Variant = Bank.load_json("speech.json")
	_index = d if d is Dictionary else {}

## Why the last play_line found no audio ("" after a hit): for the host's gap log.
var last_miss := ""

static func _ensure_buses() -> void:
	if AudioServer.get_bus_index("Phone") < 0:
		var i := AudioServer.bus_count
		AudioServer.add_bus(i)
		AudioServer.set_bus_name(i, "Phone")
		AudioServer.set_bus_send(i, AudioBuses.bus("Dialogue"))
		var hp := AudioEffectHighPassFilter.new()
		hp.cutoff_hz = 300.0
		var lp := AudioEffectLowPassFilter.new()
		lp.cutoff_hz = 3400.0
		AudioServer.add_bus_effect(i, hp)
		AudioServer.add_bus_effect(i, lp)
	if AudioServer.get_bus_index("Headset") < 0:
		var j := AudioServer.bus_count
		AudioServer.add_bus(j)
		AudioServer.set_bus_name(j, "Headset")
		AudioServer.set_bus_send(j, AudioBuses.bus("Dialogue"))
		var hp2 := AudioEffectHighPassFilter.new()
		hp2.cutoff_hz = 400.0
		var lp2 := AudioEffectLowPassFilter.new()
		lp2.cutoff_hz = 4500.0
		var dist := AudioEffectDistortion.new()
		dist.mode = AudioEffectDistortion.MODE_CLIP
		dist.drive = 0.15
		AudioServer.add_bus_effect(j, hp2)
		AudioServer.add_bus_effect(j, lp2)
		AudioServer.add_bus_effect(j, dist)

func _bank(awc: String) -> Dictionary:
	if _banks.has(awc):
		return _banks[awc]
	var e: Dictionary = _index.get(awc, {})
	if e.is_empty():
		return {}
	var path := Bank.ROOT + "/" + String(e["file"])
	if not FileAccess.file_exists(path):
		return {}
	var b := FileAccess.get_file_as_bytes(path)
	if b.size() < 12 or b.slice(0, 4).get_string_from_ascii() != "QSPB":
		return {}
	var n := b.decode_u32(8)
	var table := {}
	for i in n:
		var o := 12 + i * 24
		table[b.decode_u32(o)] = [b.decode_u32(o + 4), b.decode_u32(o + 8), b.decode_u32(o + 12),
			b.decode_u32(o + 16), b.decode_s32(o + 20)]
	var bank := {"bytes": b, "table": table}
	_banks[awc] = bank
	_order.append(awc)
	while _order.size() > BANK_CACHE:
		_banks.erase(_order.pop_front())
	return bank

var _ids: Dictionary = {}  # stream id hex -> awc stem (speech_ids.json, loaded on first miss)

## The AWC holding a line: the block-named one, else wherever its first take is
## (a fifth of the voiced lines sit in an AWC named differently from their block).
func awc_for(awc: String, filename: String) -> String:
	var id := Bank.joaat(filename + "_01") & 0x1FFFFFFF
	var bank := _bank(awc.to_lower())
	if not bank.is_empty() and bank["table"].has(id):
		return awc.to_lower()
	if _ids.is_empty():
		var d: Variant = Bank.load_json("speech_ids.json")
		_ids = d if d is Dictionary else {"": ""}
	return String(_ids.get("%08x" % id, ""))

## The takes of a line: [[stream id, row], ...] for "<filename>_01", "_02", ...
func takes(awc: String, filename: String) -> Array:
	var bank := _bank(awc_for(awc, filename))
	if bank.is_empty():
		return []
	var out: Array = []
	for n in range(1, 100):
		var id := Bank.joaat("%s_%02d" % [filename, n]) & 0x1FFFFFFF
		var row: Variant = bank["table"].get(id)
		if row == null:
			break
		out.append([id, row])
	return out

## A QADP image (adpcm_voice.gd) of one take, frames copied out of the bank.
static func _qadp(bank_bytes: PackedByteArray, row: Array) -> PackedByteArray:
	var off: int = row[0]
	var frames: int = row[1]
	var h := PackedByteArray()
	h.resize(32)
	h.encode_u32(0, 0x50444151)  # "QADP"
	h.encode_u16(4, 1)
	h.encode_u16(6, 1)
	h.encode_u32(8, row[3])
	h.encode_u32(12, row[2])
	h.encode_u32(16, frames)
	h.encode_s32(20, row[4])
	return h + bank_bytes.slice(off, off + frames * 2048)

func play_line(info: Dictionary) -> float:
	stop_line()
	_load_index()
	last_miss = ""
	if _index.is_empty():
		last_miss = "no speech data (gamedata/audio/speech.json; audio pack not mounted?)"
		push_warning("speech: " + last_miss)
		return -1.0
	var t := takes(String(info.get("awc", "")), String(info.get("filename", "")))
	if t.is_empty():
		last_miss = "no take %s_01 in %s or any ss_* bank" % [info.get("filename", ""), info.get("awc", "")]
		return -1.0
	var pick: Array = t[rng.randi() % t.size()]
	var row: Array = pick[1]
	var bank: Dictionary = _bank(awc_for(String(info["awc"]), String(info["filename"])))
	var secs := float(row[2]) / float(row[3])
	var ped := int(info.get("ped", 0))
	var is_player: bool = host != null and ped != 0 and ped == int(host.player_handle())
	var p: Node
	if bool(info.get("headset", false)):
		p = _player_2d("Headset")
	elif bool(info.get("phone", false)) and not is_player:
		p = _player_2d("Phone")
	else:
		var node: Node3D = host.entity(ped) if host != null and ped != 0 else null
		if node != null and not is_player:
			var p3 := AudioBuses.setup_3d(AudioStreamPlayer3D.new())
			p3.bus = bus_world
			node.add_child(p3)
			p3.position = Vector3(0, HEAD_HEIGHT, 0)
			p = p3
		else:
			p = _player_2d(bus_world)
	# the game mixes scripted speech through its category chain (speech_scripted -> speech -> ... -> base),
	# as every other sound (the capture of 2026-10-13 showed the chains apply absolute)
	p.set("volume_db", float(row[4]) * Bank.HEADROOM_DB_PER_MB + Bank.category_db("%08x" % Bank.joaat("speech_scripted")))
	var v: Node = Voice.new()
	p.add_child(v)
	v.player = p
	if not v.open_bytes(_qadp(bank["bytes"], row)):
		p.queue_free()
		return -1.0
	var wp: WeakRef = weakref(p)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
	v.finished.connect(func() -> void:
		var q = wp.get_ref()
		if q != null:
			q.queue_free())
	v.play(0.0, 0.0)
	if v.get("_pb") == null:
		# headless / no audio device / speaker outside the tree: the line is timed, not heard
		p.queue_free()
		return secs
	_current = p
	return secs

func stop_line() -> void:
	if _current != null and is_instance_valid(_current):
		_current.queue_free()
	_current = null

func _player_2d(bus_name: String) -> Node:
	var p := AudioStreamPlayer.new()
	p.bus = bus_name
	add_child(p)
	return p
