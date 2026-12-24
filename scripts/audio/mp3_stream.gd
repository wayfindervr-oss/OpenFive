class_name GtaMp3Stream
extends Node
## Streams one MP3 file from disk (Self Radio: the player's own music, some files 500 MB /
## 4 hours long) with flat memory: the file is read in chunks of ~CHUNK_S seconds of frames,
## each chunk is decoded on a WorkerThreadPool task by Godot's own MP3 decoder (an
## AudioStreamMP3 holding just that chunk's bytes, pulled with AudioStreamPlayback.mix_audio)
## and pushed into an AudioStreamGenerator. Nothing holds more than a few chunks.
##
## Seamless chunk joins:
##  * a chunk starts OVERLAP_FRAMES frames before its body, so the Layer III bit reservoir
##    and the IMDCT overlap of the body's first frame are those of the real stream; frames
##    of the overlap that the decoder cannot finish (reservoir data before the chunk) give
##    no output, so the body is located from the end: the last N x spf decoded samples;
##  * the decoder's output is pulled with the rate scale that makes Godot's resampler step
##    exactly one source sample per output sample (increment 1 << 16), so the decoded samples
##    come out unchanged, delayed by RESAMPLE_LATENCY (the cubic history:
##    AudioStreamPlaybackResampled::mix reads y1 = internal_buffer[n + 2 - 4 + ...]); the
##    generator runs at the file's rate and Godot resamples that one continuous stream.
##  The headless test checks the streamed samples equal a one-piece decode of the same file.
##
## Track start / end: the LAME encoder delay (+ the 529-sample decoder delay) is dropped at
## the start and the padding at the end, as gapless players do (INFERRED for the game).
##
## Usage: var s := GtaMp3Stream.new(); add_child(s); s.player = <AudioStreamPlayer>;
## s.open(path, Info.info(path)); s.play(offset_ms)

signal finished

const Info := preload("res://scripts/audio/mp3_info.gd")
const StreamKeeper := preload("res://scripts/audio/stream_keeper.gd")

const CHUNK_S := 6.0
const OVERLAP_FRAMES := 10
const AHEAD_CHUNKS := 2
const BUFFER_S := 1.0
const RESAMPLE_LATENCY := 2
const PULL := 8192

## counters for the CPU / memory report (all streams of the session)
static var decode_usec := 0
static var decoded_samples := 0
static var decoded_rate_sum := 0.0   # sum of samples / rate = seconds decoded
static var peak_queued_frames := 0

var player: Node = null
var path := ""
var info: Dictionary = {}
var rate := 44100
var spf := 1152
## chunk body frames (tests set it small to put many joins in a short file)
var chunk_frames := 0

var _pb: AudioStreamGeneratorPlayback
var _cap := 0                   # the generator ring's size in frames
## Stability round 15 (as round 14 did for AdpcmVoice): the decode tasks share only this record with the stream
## (never the stream itself), so a stream freed or restarted while a decode still runs hands the task's id to
## TaskReaper instead of waiting for it (a decode queued behind the world's streaming loads on the pool's
## low-priority threads: seconds). A play() starts a new record; the old decode finishes into the old one.
class Shared:
	extends RefCounted
	var lock := Mutex.new()
	var in_flight := false
var _shared := Shared.new()
var _lock: Mutex = _shared.lock
var _queue: Array = []          # {"ready", "data": PackedVector2Array, "eof"}
var _task_ids: Array[int] = []
## counters' lock (the static counters are summed by every stream's decodes)
static var _stats_lock := Mutex.new()
var _read_from := 0             # next chunk: start of its overlap
var _body_from := 0             # next chunk: start of its body
var _first_chunk := true
var _eof_planned := false
var _skip := 0                  # samples to drop at the head of the next pushed chunk
var _pos := 0                   # read position inside the queue's first chunk
var _done := true
var _ended := false
var played_samples := 0         # samples pushed since play() (position = start + this)
var start_ms := 0

func open(p_path: String, p_info: Dictionary) -> bool:
	path = p_path
	info = p_info
	if info.is_empty() or not FileAccess.file_exists(path):
		return false
	rate = int(info["rate"])
	spf = int(info["spf"])
	if chunk_frames <= 0:
		chunk_frames = maxi(int(CHUNK_S * rate / spf), 8)
	return true

func position_ms() -> int:
	return start_ms + int(played_samples * 1000.0 / rate)

## Starts at `offset_ms` into the track (the frame boundary at or after it).
func play(offset_ms: int = 0) -> void:
	stop()
	_release_tasks()
	var gen := AudioStreamGenerator.new()
	# the file's own rate (Godot resamples the one continuous stream to the mix rate)
	if "mix_rate_mode" in gen:
		gen.set("mix_rate_mode", 2)   # AudioStreamGenerator.MIX_RATE_CUSTOM
	gen.mix_rate = rate
	gen.buffer_length = BUFFER_S
	StreamKeeper.hold(player.get("stream"))   # stability round 20: past the old playback's fade-out (StreamKeeper)
	StreamKeeper.guard(player)
	player.set("stream", gen)
	_pb = null
	_cap = 0
	if player.is_inside_tree():
		player.call("play")
		if player.call("has_stream_playback"):
			_pb = player.call("get_stream_playback")
			_cap = _pb.get_frames_available()   # empty ring: its whole size (a power of two)
	_queue.clear()
	_pos = 0
	played_samples = 0
	_done = false
	_ended = false
	_eof_planned = false
	if offset_ms <= 0:
		_first_chunk = true
		_read_from = int(info["first"])
		_body_from = _read_from
		start_ms = 0
	else:
		_first_chunk = false
		var at := Info.byte_for_ms(info, offset_ms)
		_body_from = at
		_read_from = maxi(int(info["first"]), at - int(float(info.get("avg_len", 418.0)) * (OVERLAP_FRAMES + 2)))
		start_ms = offset_ms
	_skip = 0
	_schedule()

func stop() -> void:
	_done = true
	if player != null and player.is_inside_tree():
		player.call("stop")

func _schedule() -> void:
	_collect(false)
	_lock.lock()
	var n := _queue.size()
	var busy := _shared.in_flight
	_lock.unlock()
	if busy:
		return
	_plan()
	if _eof_planned or n >= AHEAD_CHUNKS:
		return
	_lock.lock()
	_shared.in_flight = true
	var slot := {"ready": false, "data": PackedVector2Array(), "eof": false, "first": _first_chunk}
	_queue.append(slot)
	_lock.unlock()
	# the play's first chunk at high priority (the player hears nothing until it is in); the later ones have the
	# queued chunks' seconds of lead (INFERRED: enough behind the world's loads)
	var job := {"path": path, "end": int(info["end"]), "avg": float(info.get("avg_len", 418.0)), "delay": int(info["delay"]),
		"padding": int(info["padding"]), "chunk_frames": chunk_frames, "spf": spf, "rate": rate}
	_task_ids.append(WorkerThreadPool.add_task(_decode.bind(job, _read_from, _body_from, _first_chunk, slot, _shared),
		n == 0, "mp3 decode"))
	_first_chunk = false

## The next chunk starts where the newest decoded one stopped (its decode found the frames):
## applied for every finished chunk, in order, before it can leave the queue.
func _plan() -> void:
	_lock.lock()
	for s in _queue:
		if not s["ready"]:
			break
		if not s.get("planned", false):
			s["planned"] = true
			_read_from = int(s["next_read"])
			_body_from = int(s["next_body"])
			if bool(s["eof"]):
				_eof_planned = true
	_lock.unlock()

## Collects the finished decode tasks (every pool task is waited for once; never one still running).
func _collect(_all := false) -> void:
	var keep: Array[int] = []
	for id in _task_ids:
		if WorkerThreadPool.is_task_completed(id):
			FrameProbe.wait_task(id, "mp3_stream")
		else:
			keep.append(id)
	_task_ids = keep

## The running decodes go to TaskReaper and the stream starts a new shared record (play(), the predelete).
func _release_tasks() -> void:
	_collect()
	if not _task_ids.is_empty():
		TaskReaper.adopt(_task_ids)
		_task_ids = []
		_shared = Shared.new()
		_lock = _shared.lock

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_release_tasks()

## Worker: read [read_from, body end) and decode it; the body is the last `body` frames. Static: it holds its
## arguments and the shared record only.
static func _decode(job: Dictionary, read_from: int, body_from: int, first: bool, slot: Dictionary, shared: Shared) -> void:
	var t0 := Time.get_ticks_usec()
	var path: String = job["path"]
	var end := int(job["end"])
	var avg := float(job["avg"])
	var chunk_frames := int(job["chunk_frames"])
	var spf := int(job["spf"])
	var rate := int(job["rate"])
	var want := int(avg * (OVERLAP_FRAMES + chunk_frames + 4) * 1.5) + 8192
	var f := FileAccess.open(path, FileAccess.READ)
	var out := PackedVector2Array()
	var eof := true
	var next_read := 0
	var next_body := 0
	if f != null:
		f.seek(read_from)
		var b := f.get_buffer(mini(want, end - read_from))
		f.close()
		var s := Info.sync(b, 0)
		var starts := PackedInt32Array()   # frame offsets in b
		var body_i := -1
		var i := s
		var ref: Dictionary = Info.header(b, s) if s >= 0 else {}
		while i >= 0 and i + 4 <= b.size():
			var h := Info.header(b, i)
			if not Info.same_stream(ref, h):
				var r := Info.sync(b, i + 1)
				if r < 0:
					break
				i = r
				continue
			if i + int(h["len"]) > b.size():
				break   # incomplete frame: the next chunk starts here
			if body_i < 0 and read_from + i >= body_from:
				body_i = starts.size()
			starts.append(i)
			i += int(h["len"])
			if body_i >= 0 and starts.size() - body_i >= chunk_frames:
				break
		var body := starts.size() - body_i if body_i >= 0 else 0
		if body > 0:
			var stop_at := starts[starts.size() - 1] + int(Info.header(b, starts[starts.size() - 1])["len"])
			var from_i := maxi(body_i - OVERLAP_FRAMES, 0)
			var bytes := b.slice(starts[from_i], stop_at)
			eof = read_from + stop_at >= end - 4 or (b.size() < want and starts.size() - body_i < chunk_frames)
			next_body = read_from + stop_at
			next_read = read_from + starts[maxi(starts.size() - OVERLAP_FRAMES, 0)]
			var pcm := decode_frames(bytes, rate)
			var keep := body * spf
			var got := pcm.size()
			var a := maxi(got - keep, 0)
			if first:
				a = 0   # the stream's first frame decodes whole
			out = pcm.slice(a)
			if first:
				var trim := 0
				if int(job["delay"]) > 0:
					trim = int(job["delay"]) + Info.DECODER_DELAY
				out = out.slice(mini(trim, out.size()))
			if eof and int(job["padding"]) > Info.DECODER_DELAY:
				out = out.slice(0, maxi(out.size() - (int(job["padding"]) - Info.DECODER_DELAY), 0))
	var dt := Time.get_ticks_usec() - t0
	_stats_lock.lock()
	decode_usec += dt
	decoded_samples += out.size()
	decoded_rate_sum += float(out.size()) / float(rate)
	_stats_lock.unlock()
	shared.lock.lock()
	slot["data"] = out
	slot["eof"] = eof
	slot["ready"] = true
	slot["next_read"] = next_read
	slot["next_body"] = next_body
	shared.in_flight = false
	shared.lock.unlock()

## A frame of digital silence in the format of the frame header at b[at]: no CRC, no
## padding, zero side info (main_data_begin 0, no bits in any granule) -> decodes to zeros
## on its own.
static func silent_frame(b: PackedByteArray, at: int) -> PackedByteArray:
	var h := PackedByteArray([b[at], b[at + 1] | 1, b[at + 2] & 0xFD, b[at + 3]])
	var hd := Info.header(h, 0)
	var out := PackedByteArray()
	out.resize(int(hd.get("len", 4)))
	out.fill(0)
	for k in 4:
		out[k] = h[k]
	return out

## Godot's decoder over a buffer of whole frames -> exactly the decoded samples (stereo
## frames). Two silent frames go after the last frame: Godot's playback stops as its source
## ends while the resampler still holds the last samples, so the real end must lie before it.
static func decode_frames(bytes: PackedByteArray, src_rate: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	var last := _last_frame(bytes)
	if last < 0:
		return out
	var sil := silent_frame(bytes, last)
	var hd := Info.header(bytes, last)
	var tail := 2 * int(hd["spf"])
	var buf := bytes.duplicate()
	buf.append_array(sil)
	buf.append_array(sil)
	var mp3 := AudioStreamMP3.new()
	mp3.data = buf
	var pb := mp3.instantiate_playback()
	if pb == null:
		return out
	pb.start(0.0)
	# one source sample per output sample (resampler increment exactly 1 << 16)
	var scale := float(AudioServer.get_mix_rate()) / float(src_rate) * (1.0 + 1e-6)
	while pb.is_playing():
		out.append_array(pb.mix_audio(scale, PULL))
	var real := int(round(pb.get_playback_position() * src_rate)) - tail
	return out.slice(RESAMPLE_LATENCY, RESAMPLE_LATENCY + maxi(real, 0))

## Offset of the last whole frame in a buffer of back-to-back frames, -1 when none.
static func _last_frame(b: PackedByteArray) -> int:
	var i := Info.sync(b, 0, 1)
	var last := -1
	while i >= 0 and i + 4 <= b.size():
		var h := Info.header(b, i)
		if h.is_empty() or i + int(h["len"]) > b.size():
			break
		last = i
		i += int(h["len"])
	return last

## The whole file decoded in one piece by the same decoder, with the same start / end trims
## as the stream (tests only: small files).
static func decode_whole(p: String) -> PackedVector2Array:
	var inf := Info.info(p)
	if inf.is_empty():
		return PackedVector2Array()
	var f := FileAccess.open(p, FileAccess.READ)
	f.seek(int(inf["first"]))
	var b := f.get_buffer(int(inf["end"]) - int(inf["first"]))
	f.close()
	var out := decode_frames(b, int(inf["rate"]))
	if int(inf["delay"]) > 0:
		out = out.slice(int(inf["delay"]) + Info.DECODER_DELAY)
	if int(inf["padding"]) > Info.DECODER_DELAY:
		out = out.slice(0, maxi(out.size() - (int(inf["padding"]) - Info.DECODER_DELAY), 0))
	return out

func _process(_d: float) -> void:
	if not _done:
		pump()

## Moves decoded samples into the generator and keeps decodes going. `sink`: tests take the
## samples here instead of a generator (headless, no mixer needed).
var sink: Callable = Callable()

func pump(room_override := -1) -> int:
	var room := room_override
	if room < 0:
		if _pb == null:
			if not sink.is_valid():
				_schedule()
				return 0
			room = PULL
		else:
			room = _pb.get_frames_available()
	var pushed := 0
	while room > 0:
		_lock.lock()
		var slot: Dictionary = _queue[0] if not _queue.is_empty() else {}
		var ready: bool = slot.get("ready", false)
		_lock.unlock()
		if not ready:
			break
		var data: PackedVector2Array = slot["data"]
		var n := mini(room, data.size() - _pos)
		if n > 0:
			var piece := data.slice(_pos, _pos + n)
			if sink.is_valid():
				sink.call(piece)
			elif _pb != null:
				_pb.push_buffer(piece)
			_pos += n
			room -= n
			pushed += n
			played_samples += n
		if _pos >= data.size():
			_plan()
			_pos = 0
			var was_eof := bool(slot["eof"])
			_lock.lock()
			_queue.pop_front()
			_lock.unlock()
			if was_eof:
				_ended = true
				break
		_schedule()
	_schedule()
	var q := 0
	_lock.lock()
	for s in _queue:
		q += (s["data"] as PackedVector2Array).size()
	_lock.unlock()
	peak_queued_frames = maxi(peak_queued_frames, q)
	if _ended and not _done:
		var drained := _pb == null or _pb.get_frames_available() >= _cap - 64
		if drained:
			_done = true
			finished.emit()
	return pushed

## True once the last sample was pushed and played out.
func is_done() -> bool:
	return _done
