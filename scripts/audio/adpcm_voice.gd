class_name GtaAdpcmVoice
extends Node
## Plays a .qadp file (the game's own AWC IMA ADPCM frames, copied unchanged by
## converter/gta5/audio_export.py) through an AudioStreamGenerator, decoding on
## a WorkerThreadPool task a little ahead of playback (scripts/audio/awc_adpcm.gd,
## bit-exact with the converter). No re-encode anywhere.
##
## QADP v1: 32-byte header (magic, u16 version, u16 channels, u32 rate, u32 samples,
## u32 frames per channel, i32 headroom mB, 8 pad), then each channel's 2048-byte
## frames back to back.
##
## Usage: var v := GtaAdpcmVoice.new(); add_child(v); v.player = <AudioStreamPlayer or
## AudioStreamPlayer3D, not playing>; v.open(path); v.play(offset_s, preroll_s)

signal finished

const Adpcm := preload("res://scripts/audio/awc_adpcm.gd")
const StreamKeeper := preload("res://scripts/audio/stream_keeper.gd")
const CHUNK_FRAMES := 8          # 8 x 4088 samples = 0.68 s per decode task at 48 kHz
const AHEAD_CHUNKS := 2
## memory round 3 (10-31): a voice reading from its file decodes further ahead (its reads share the disk with the
## world's streaming): 4 chunks = 2.7 s
const AHEAD_CHUNKS_FILE := 4
const BUFFER_S := 0.5

var player: Node = null
## Loop seamlessly: the decoder wraps to the first frame and the samples run on (until round 12 a
## looping caller replayed the voice on `finished`, which waits for the generator to drain: a gap
## and a click at every loop seam, a 4-6 Hz chop on short ambience loops)
var looping := false
var channels := 1
var rate := 48000
var samples := 0
var frames := 0
var headroom := 0

var _data := PackedByteArray()
var _path := ""   ## (open_file: the frames read from here by the decode tasks)
var _pb: AudioStreamGeneratorPlayback
## Stability round 14: the decode tasks share only this with the voice (never the voice itself), so a voice freed
## while they run hands their ids to TaskReaper instead of waiting for them in its predelete (the 10-21 headset
## session: a 9,323 ms frame, "wait.adpcm_voice" in the flush, as a re-tuned radio's voices were freed with their
## decodes queued behind the world's streaming loads).
class Shared:
	extends RefCounted
	var lock := Mutex.new()
	var tasks := 0
var _shared := Shared.new()
var _lock: Mutex = _shared.lock
var _queue: Array = []            # decoded PackedVector2Array chunks, in order
var _next_frame := 0              # next frame index to decode
var _task_ids: Array[int] = []    # WorkerThreadPool ids of the decodes not yet waited for
var _pending_silence := 0         # pre-roll frames still to push
var _skip := 0                    # samples to drop from the first chunk (seek inside a frame)
var _left := 0                    # samples still to play
var _done := false

static func read_header(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() < 32 or bytes.slice(0, 4).get_string_from_ascii() != "QADP":
		return {}
	return {"channels": bytes.decode_u16(6), "rate": bytes.decode_u32(8), "samples": bytes.decode_u32(12),
		"frames": bytes.decode_u32(16), "headroom": bytes.decode_s32(20)}

func open(path: String) -> bool:
	return open_bytes(FileAccess.get_file_as_bytes(path))

## Memory round 3 (10-31): a big wave played from its file (GtaAudioBank.BIG_SOURCE_BYTES: the hour-long talk / mix
## files): `header` is its first 32 bytes; each decode task reads its chunk of frames from `path` (the same frames).
func open_file(path: String, header: PackedByteArray) -> bool:
	_path = path
	_data = PackedByteArray()
	return _open_header(header)

func open_bytes(b: PackedByteArray) -> bool:
	_path = ""
	_data = b
	return _open_header(_data)

func _open_header(b: PackedByteArray) -> bool:
	var h := read_header(b)
	if h.is_empty():
		return false
	channels = h["channels"]
	rate = h["rate"]
	samples = h["samples"]
	frames = h["frames"]
	headroom = h["headroom"]
	return true

func length_s() -> float:
	return float(samples) / float(rate)

## Starts after `preroll_s` of silence (sample-exact) at `offset_s` into the wave.
func play(offset_s: float = 0.0, preroll_s: float = 0.0) -> void:
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = rate
	gen.buffer_length = BUFFER_S
	# stability round 20: the replaced generator (a twin loop's seek, a replay) and the last one when the player goes
	# are kept alive past their playback's fade-out (StreamKeeper: the audio thread's spin on a freed generator)
	StreamKeeper.hold(player.get("stream"))
	StreamKeeper.guard(player)
	player.set("stream", gen)
	_pb = null
	# no tree (headless harness) or no playback: nothing plays, callers keep the exact length
	if player.is_inside_tree():
		player.call("play")
		if player.call("has_stream_playback"):
			_pb = player.call("get_stream_playback")
	if _pb == null:
		_done = true
		return
	var off := clampi(int(offset_s * rate), 0, samples)
	_next_frame = off / Adpcm.FRAME_SAMPLES
	_skip = off - _next_frame * Adpcm.FRAME_SAMPLES
	_left = samples - off
	_pending_silence = int(preroll_s * rate)
	_queue.clear()
	_done = false
	_schedule()
	_feed()

func stop() -> void:
	_done = true
	if player != null:
		player.call("stop")

func _schedule() -> void:
	_lock.lock()
	var want := (AHEAD_CHUNKS_FILE if not _path.is_empty() else AHEAD_CHUNKS) - _queue.size() - _shared.tasks
	_lock.unlock()
	while want > 0 and (_next_frame < frames or looping):
		if _next_frame >= frames:
			_next_frame = 0
		var first := _next_frame
		var n := mini(CHUNK_FRAMES, frames - first)
		_next_frame += n
		_lock.lock()
		_shared.tasks += 1
		var slot := {"ready": false, "data": PackedVector2Array()}
		_queue.append(slot)
		_lock.unlock()
		# high priority: a decode is a few ms and the generator plays dry without it; at normal priority it queued
		# behind the world's streaming loads on the pool's few low-priority threads
		_task_ids.append(WorkerThreadPool.add_task(_decode.bind(_data, channels, frames, first, n, slot, _shared, _path), true, "adpcm decode"))
		want -= 1
	_collect_tasks()

## Collects the finished decode tasks (every WorkerThreadPool task must be waited for once). A decode still running
## when the voice is freed (fast travel frees the ambient players, a re-tune the radio's) carries on safely: it holds
## only its bound arguments and the Shared record, not this object (it once read the freed voice's members on its
## worker: heap corruption, the pack v10 tours' "Cannot call method 'lock' on a null value"), and its id goes to
## TaskReaper rather than being waited for here.
func _collect_tasks() -> void:
	var keep: Array[int] = []
	for id in _task_ids:
		if WorkerThreadPool.is_task_completed(id):
			FrameProbe.wait_task(id, "adpcm_voice")
		else:
			keep.append(id)
	_task_ids = keep

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_collect_tasks()
		if not _task_ids.is_empty():
			TaskReaper.adopt(_task_ids)
			_task_ids = []

static func _decode(data: PackedByteArray, n_channels: int, n_frames: int, first: int, n: int, slot: Dictionary, shared: Shared, path: String = "") -> void:
	var ch: Array = []
	var fa: FileAccess = FileAccess.open(path, FileAccess.READ) if not path.is_empty() else null
	for c in n_channels:
		var base := 32 + c * n_frames * Adpcm.FRAME
		var src: PackedByteArray
		if fa != null:
			fa.seek(base + first * Adpcm.FRAME)
			src = fa.get_buffer(n * Adpcm.FRAME)
			if src.size() < n * Adpcm.FRAME:
				src.resize(n * Adpcm.FRAME)   # (a short read decodes as silence, never past the buffer)
		else:
			src = data.slice(base + first * Adpcm.FRAME, base + (first + n) * Adpcm.FRAME)
		ch.append(Adpcm.decode_frames(src, 0, n))
	var a: PackedInt32Array = ch[0]
	var b: PackedInt32Array = ch[mini(1, n_channels - 1)]
	var out := PackedVector2Array()
	out.resize(a.size())
	for i in a.size():
		out[i] = Vector2(a[i] / 32768.0, b[i] / 32768.0)
	shared.lock.lock()
	slot["data"] = out
	slot["ready"] = true
	shared.tasks -= 1
	shared.lock.unlock()

func _process(_d: float) -> void:
	if _pb != null and not _done:
		_feed()
		_schedule()

func _feed() -> void:
	if _pb == null:
		return
	var room := _pb.get_frames_available()
	if _pending_silence > 0 and room > 0:
		var z := mini(room, _pending_silence)
		var s := PackedVector2Array()
		s.resize(z)
		_pb.push_buffer(s)
		_pending_silence -= z
		room -= z
	while room > 0 and _left > 0:
		_lock.lock()
		var slot: Dictionary = _queue[0] if not _queue.is_empty() else {}
		var ready: bool = slot.get("ready", false)
		_lock.unlock()
		if not ready:
			return  # decoder behind: the generator plays what it has (should not happen)
		var data: PackedVector2Array = slot["data"]
		var start := _skip
		var n := mini(mini(room, data.size() - start), _left)
		_pb.push_buffer(data.slice(start, start + n))
		room -= n
		_left -= n
		_skip = start + n
		if _left <= 0 and looping:
			# the wave's last sample: the rest of this chunk is frame padding; the next chunk is frame 0
			_left = samples
			_skip = data.size()
		if _skip >= data.size():
			_skip = 0
			_lock.lock()
			_queue.pop_front()
			_lock.unlock()
	if _left <= 0 and not looping and not _done and _pb.get_frames_available() >= int(BUFFER_S * rate) - 64:
		_done = true
		finished.emit()
