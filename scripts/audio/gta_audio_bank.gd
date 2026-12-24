class_name GtaAudioBank
extends RefCounted
## Loads the game's decoded audio from the pack (converter/gta5/audio_export.py):
## res://gamedata/audio/<bank>/<awc>[__<wave>].ogg|wav plus waves.json
## (file -> rate, channels, samples, headroom). Ogg is streamed from the pack,
## WAV is loaded whole. Missing files (still encrypted at convert time) give null.

const ROOT := "res://gamedata/audio"
## Playback gain from a wave's headroom (mB). The sign/scale is the reading
## documented in FORMATS.md "Audio: loudness" and is calibrated against the
## reference capture (tools/audio/README.md).
const HEADROOM_DB_PER_MB := -0.01

static var _waves: Dictionary = {}   # file -> {rate, channels, samples, headroom}
static var _streams: Dictionary = {} # file -> AudioStream
static var _loaded := false

static func available() -> bool:
	return FileAccess.file_exists(ROOT + "/waves.json")

static func load_json(name: String) -> Variant:
	var path := ROOT + "/" + name
	if not FileAccess.file_exists(path):
		return null
	return JSON.parse_string(FileAccess.get_file_as_string(path))

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	var t: Variant = load_json("waves.json")
	if t is Dictionary:
		for k in t:
			var e: Dictionary = t[k]
			_waves[e["file"]] = e

static func info(file: String) -> Dictionary:
	_ensure()
	if not _weapons_loaded and file.begins_with(WEAPONS_PREFIX):
		_ensure_weapons()
	return _waves.get(file, {})

## The weapons pack's waves (gamedata/weapons/audio/waves.json; the weapon / world SFX graphs name them
## "../weapons/audio/<file>"). Until round 13 their headroom and length were never read: every weapon
## wave played without its headroom gain, and a looped one (the speed wind) had no loop end.
const WEAPONS_PREFIX := "../weapons/audio/"
static var _weapons_loaded := false

static func _ensure_weapons() -> void:
	var path := "res://gamedata/weapons/audio/waves.json"
	if not FileAccess.file_exists(path):
		return   # the weapons pack is not mounted yet: tried again on the next lookup
	_weapons_loaded = true
	# + the weapon deltas' own indexes (audio/waves_delta_<name>.json: the revolver round's DLC weapon waves, packed
	# beside the main pack's; WeaponDeltas)
	var paths: Array = [path]
	for f in DirAccess.get_files_at("res://gamedata/weapons/audio"):
		if f.begins_with("waves_delta_") and f.ends_with(".json"):
			paths.append("res://gamedata/weapons/audio".path_join(f))
	for pth in paths:
		var t: Variant = JSON.parse_string(FileAccess.get_file_as_string(pth))
		if t is Dictionary:
			for k in t:
				var e: Dictionary = (t[k] as Dictionary).duplicate()
				e["file"] = WEAPONS_PREFIX + str(e["file"])
				if not _waves.has(e["file"]):
					_waves[e["file"]] = e

## Stability round 7 (memory): every wave ever played stayed in the cache (the desktop soak: 22 -> 614 files in
## 29 km of driving, the ambient zones' and the traffic's sounds along the way). The cache is now a byte-capped LRU:
## what nothing asked for in IDLE_MS goes, and over cap_bytes the least recently used go (never one asked for in
## the last KEEP_MS: a prefetch waiting for its play). Players keep their own reference; a sound played again after
## its eviction is read again (Bank.stream on the caller's thread), so the cap keeps the sounds in use: the common
## ones stay. trim() runs from MemBudget every CHECK_S; under memory pressure the cap and idle time shrink.
const IDLE_MS := 300000
const KEEP_MS := 10000
const CAP_BYTES := 96 * 1048576
static var _used: Dictionary = {}   # file -> msec last asked for
static var _sizes: Dictionary = {}  # file -> bytes (its file's size: the WAV's samples, the Ogg's packets)
static var trimmed := 0

static func cached_bytes() -> int:
	_lock.lock()
	var n := 0
	for f in _sizes:
		n += int(_sizes[f])
	_lock.unlock()
	return n

## Memory round 3 (10-31): the n largest cached files, "name MB" (the logs: what the audio column holds).
static func largest(n: int = 3) -> String:
	_lock.lock()
	var rows: Array = []
	for f in _sizes:
		rows.append([int(_sizes[f]), str(f)])
	_lock.unlock()
	rows.sort_custom(func(a, b): return a[0] > b[0])
	var out := PackedStringArray()
	for r in rows.slice(0, n):
		out.append("%s %.1f" % [str(r[1]).get_file(), r[0] / 1048576.0])
	return ", ".join(out)

static func trim(idle_ms: int = IDLE_MS, cap_bytes: int = CAP_BYTES) -> int:
	trim_pending()
	return trim_lru(idle_ms, cap_bytes)

## Frontload round: trim() in two halves. The pending pass (main thread: it waits for finished prefetch tasks, which
## stream() may wait for too) and the LRU pass (any thread: under the lock; the evicted streams are freed where their
## last reference drops, a worker for MemBudget: the headset's mem_budget frames of 9-16 ms every 2 s).
static func trim_pending() -> void:
	# finished prefetches nobody collected with stream() yet (is_ready() callers): their tasks are released here
	_lock.lock()
	var pend := _pending.duplicate()
	_lock.unlock()
	_lock.lock()
	var orph := _orphans.duplicate()
	_lock.unlock()
	for t in orph:
		if WorkerThreadPool.is_task_completed(int(t)):
			_lock.lock()
			_orphans.erase(t)
			_lock.unlock()
			WorkerThreadPool.wait_for_task_completion(int(t))
	for f in pend:
		if WorkerThreadPool.is_task_completed(int(pend[f])):
			_lock.lock()
			var mine: bool = int(_pending.get(f, -1)) == int(pend[f])
			if mine:
				_pending.erase(f)
			_lock.unlock()
			if mine:
				FrameProbe.wait_task(int(pend[f]), "gta_audio_bank")

static func trim_lru(idle_ms: int = IDLE_MS, cap_bytes: int = CAP_BYTES) -> int:
	var now := Time.get_ticks_msec()
	var n := 0
	var gone: Array = []   # the evicted streams: released after the lock (their frees outside it)
	_lock.lock()
	var live: Array = []   # [last use, file]
	var total := 0
	var held := 0
	for f in _streams.keys() + _bytes.keys():
		if _pending.has(f):
			continue
		# memory round 10-31: a stream a player still holds (the radio song playing, a looping emitter) frees nothing
		# when it leaves the cache, and the next ask for it read and decoded a second copy while the first played (the
		# 10-29 session under pressure 2: 929 trims, the radio's warm-ups re-reading the songs being played). It stays,
		# as recently used, until its players let it go.
		if _held_elsewhere(f):
			_used[f] = now
			live.append([now, f])
			total += int(_sizes.get(f, 0))
			held_kept += 1
			held += 1
			continue
		var age := now - int(_used.get(f, 0))
		# memory round 2 (10-31): a file read again soon after it was evicted is kept for the full idle time (below)
		if age > (maxi(idle_ms, IDLE_MS) if hot_on and _hot.has(f) else idle_ms):
			gone.append([_streams.get(f), _bytes.get(f)])
			_forget(f)
			n += 1
		else:
			live.append([int(_used.get(f, 0)), f])
			total += int(_sizes.get(f, 0))
	if total > cap_bytes:
		live.sort_custom(func(a, b): return a[0] < b[0])
		for it in live:
			if total <= cap_bytes or now - int(it[0]) < KEEP_MS:
				break
			total -= int(_sizes.get(it[1], 0))
			gone.append([_streams.get(it[1]), _bytes.get(it[1])])
			_forget(it[1])
			n += 1
	held_now = held
	# (the evictions and hot marks older than their windows go: both stay small)
	for f in _evicted.keys():
		if now - int(_evicted[f]) > REFETCH_MS:
			_evicted.erase(f)
	for f in _hot.keys():
		if now - int(_hot[f]) > HOT_MS:
			_hot.erase(f)
	_lock.unlock()
	gone.clear()
	trimmed += n
	return n

## Memory round 2 (10-31): the 10-30 session sat at pressure 2 for 19 min with 60-80 audio trims a minute and its total
## flat: the 15 s idle evicted the ambient emitters' and the radio's next waves between two plays, and the next play
## read and decoded them again (nothing freed for long, a read and a decode each time). A file asked for again within
## REFETCH_MS of its eviction is "hot" for HOT_MS: the idle pass keeps it for the pressure-0 idle time (IDLE_MS). The
## byte cap still evicts it (least recently used first), so the cache's bound is unchanged. `refetched` counts the
## re-reads after an eviction (the churn), `held_now` the streams players held at the last pass.
const REFETCH_MS := 120000
const HOT_MS := 600000
static var _evicted: Dictionary = {}   # file -> msec evicted (under _lock)
static var _hot: Dictionary = {}       # file -> msec of its last re-read after an eviction (under _lock)
static var refetched := 0
static var held_now := 0
## QC_AUDIO_HOT=0: no hot files (before)
static var hot_on := OS.get_environment("QC_AUDIO_HOT") != "0"

static var held_kept := 0   ## (a running sum: every trim pass adds the streams players held then; held_now is the count)

## (under _lock) The cached stream of `f` has a reference besides the cache's (a player, a station, a voice). The count
## seen here: the dictionary's, this local's and the cast's are 3 (measured, Godot 4.7).
static func _held_elsewhere(f: String) -> bool:
	var s: Variant = _streams.get(f)
	return (s as RefCounted).get_reference_count() > 3 if s is RefCounted else false

## (under _lock)
static func _forget(f: String) -> void:
	_big.erase(f)
	_evicted[f] = Time.get_ticks_msec()
	_streams.erase(f)
	_bytes.erase(f)
	_used.erase(f)
	_sizes.erase(f)

## Cached decoded streams and source bytes (perf log column audio_cache).
static func cache_size() -> int:
	_lock.lock()
	var n := _streams.size() + _bytes.size()
	_lock.unlock()
	return n

static func headroom_db(file: String) -> float:
	return float(info(file).get("headroom", 0)) * HEADROOM_DB_PER_MB

static var _lock := Mutex.new()
static var _pending: Dictionary = {}  # file -> WorkerThreadPool task id
static var _started: Dictionary = {}  # file -> true: its prefetch task is reading it now
static var _inline: Dictionary = {}   # file -> true: stream() is reading it on its own thread (prefetch taken over)
static var _orphans: Array = []       # task ids of taken-over prefetches (released in trim_pending once done)
static var taken_over := 0            # prefetches stream() took over (perf log: the loader queue was behind)

static var _bytes: Dictionary = {}  # .qadp file -> PackedByteArray (source ADPCM)

static func is_source(file: String) -> bool:
	return file.ends_with(".qadp")

## The raw .qadp bytes (prefetched on a worker thread like streams).
static func source_bytes(file: String) -> PackedByteArray:
	stream(file)  # waits for a pending prefetch
	_lock.lock()
	var b: PackedByteArray = _bytes.get(file, PackedByteArray())
	_lock.unlock()
	if b.is_empty() and FileAccess.file_exists(ROOT + "/" + file):
		_load(file)   # (memory round 3: a big source's header only)
		_lock.lock()
		b = _bytes.get(file, PackedByteArray())
		_lock.unlock()
	return b

## A player + decoder voice for a .qadp wave (null if missing). `player` is an
## AudioStreamPlayer / AudioStreamPlayer3D already in the tree; the voice becomes its child.
static func source_voice(file: String, player: Node) -> Node:
	var b := source_bytes(file)
	var big := b.size() == QADP_HEADER and is_big_source(file)
	_lock.lock()
	_bytes.erase(file)  # the voice keeps its own reference; do not hold played waves
	_big.erase(file)
	_streams.erase(file)
	_sizes.erase(file)
	_lock.unlock()
	if b.is_empty():
		return null
	var v := preload("res://scripts/audio/adpcm_voice.gd").new()
	player.add_child(v)
	v.player = player
	if not (v.open_file(ROOT + "/" + file, b) if big else v.open_bytes(b)):
		v.queue_free()
		return null
	return v

## Memory round 3 (10-31): a .qadp over BIG_SOURCE_BYTES (the talk stations' and DJ mixes' hour-long files: 84-125 MB,
## 13 of them) is not read whole. Its prefetch reads the 32-byte header only, and its voice reads each chunk of frames
## from the file on its decode task (GtaAdpcmVoice.open_file): the same frames decoded, so the same samples. Read
## whole, the car radio's warm-ups of the stations next to the one tuned (_warm_around: the files due within 15 s)
## put two such files in memory at a tune (the 10-31 session: the audio cache 5 -> 170 MB as radio_12_reggae came on,
## Godot static +183 MB), an emitter playing a talk station another. QC_ADPCM_FILE=0: read whole, as before.
const BIG_SOURCE_BYTES := 16 * 1048576
const QADP_HEADER := 32
static var big_from_file := OS.get_environment("QC_ADPCM_FILE") != "0"
static var _big: Dictionary = {}   # file -> true: a big source whose header only is held (under _lock)

static func is_big_source(file: String) -> bool:
	_lock.lock()
	var b := _big.has(file)
	_lock.unlock()
	return b

static func _load(file: String) -> AudioStream:
	var path := ROOT + "/" + file
	if not FileAccess.file_exists(path):
		return null
	_lock.lock()
	if _evicted.has(file):
		_evicted.erase(file)
		_hot[file] = Time.get_ticks_msec()
		refetched += 1
	_lock.unlock()
	var fa := FileAccess.open(path, FileAccess.READ)
	if fa != null:
		_lock.lock()
		_sizes[file] = fa.get_length()
		_lock.unlock()
		fa.close()
	if is_source(file):
		var b := PackedByteArray()
		var big := false
		if big_from_file:
			var hf := FileAccess.open(path, FileAccess.READ)
			if hf != null and hf.get_length() > BIG_SOURCE_BYTES:
				b = hf.get_buffer(QADP_HEADER)   # (the voice reads its frames from the file)
				big = b.size() == QADP_HEADER
		if not big:
			b = FileAccess.get_file_as_bytes(path)
		_lock.lock()
		_bytes[file] = b
		if big:
			_big[file] = true
			_sizes[file] = b.size()
		else:
			_big.erase(file)
		_lock.unlock()
		return null
	if file.ends_with(".ogg"):
		return AudioStreamOggVorbis.load_from_file(path)
	if file.ends_with(".wav"):
		return AudioStreamWAV.load_from_file(path)
	return null

## Loads a stream on a worker thread ahead of use (songs take tens of ms to
## parse; doing it on the main thread would drop VR frames).
## `high`: ahead of the pool's normal tasks (combat round 5: the weapons' waves queued behind the world's streaming
## loads on the headset, and the first shot waited for them).
static func prefetch(file: String, high := false) -> void:
	if file.is_empty():
		return
	_lock.lock()
	_used[file] = Time.get_ticks_msec()
	var known := _streams.has(file) or _pending.has(file)
	if not known:
		_pending[file] = LoaderWatch.add_task(func() -> void:
			_lock.lock()
			# loader jam 11-01: stream() took this file over while the task sat in the queue (read on its own thread)
			var skip: bool = _streams.has(file) or _inline.has(file) or not _pending.has(file)
			if not skip:
				_started[file] = true
			_lock.unlock()
			if skip:
				return
			var s := _load(file)
			_lock.lock()
			_streams[file] = s
			_started.erase(file)
			_lock.unlock(), high, "audio bank")
	_lock.unlock()

## True when stream(file) / source_bytes(file) will neither wait for a worker nor read the file on this
## thread (perf round 2: callers prefetch() and try again instead of blocking).
static func is_ready(file: String) -> bool:
	if file.is_empty():
		return true
	_lock.lock()
	var task: int = _pending.get(file, -1)
	var have := _streams.has(file) or _bytes.has(file)
	_lock.unlock()
	if task >= 0:
		return WorkerThreadPool.is_task_completed(task)
	return have

static func stream(file: String) -> AudioStream:
	if file.is_empty():
		return null
	_lock.lock()
	_used[file] = Time.get_ticks_msec()
	var task: int = _pending.get(file, -1)
	# loader jam 11-01 (the 190 s car entry: the door sound's prefetch queued behind a jammed loader FIFO and
	# stream() waited for it): a prefetch no thread has started is taken over and read here (one file's read, as an
	# uncached stream() always did); only one already being read is waited for (bounded by that one read).
	var take_over := task >= 0 and not _started.has(file) and not WorkerThreadPool.is_task_completed(task)
	if take_over:
		_pending.erase(file)
		_orphans.append(task)
		_inline[file] = true
		taken_over += 1
	_lock.unlock()
	if take_over:
		var ti := Time.get_ticks_usec()
		var s0 := _load(file)
		_lock.lock()
		_streams[file] = s0
		_inline.erase(file)
		_lock.unlock()
		FrameProbe.add("audio.bank_inline", Time.get_ticks_usec() - ti)
		return null if is_source(file) else s0
	if task >= 0:
		FrameProbe.wait_task(task, "gta_audio_bank")
		_lock.lock()
		_pending.erase(file)
		_lock.unlock()
	if is_source(file):
		return null
	_lock.lock()
	if _streams.has(file):
		var cached: AudioStream = _streams[file]
		_lock.unlock()
		return cached
	_lock.unlock()
	var s := _load(file)
	_lock.lock()
	_streams[file] = s
	_lock.unlock()
	return s

## Mono float samples of a WAV (for the granular engine, which reads grains directly).
static func pcm(file: String) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var s := stream(file) as AudioStreamWAV
	if s == null or s.format != AudioStreamWAV.FORMAT_16_BITS:
		return out
	var data := s.data
	var step := 2 * (2 if s.stereo else 1)
	var n := data.size() / step
	out.resize(n)
	for i in n:
		out[i] = float(data.decode_s16(i * step)) / 32768.0
	# the float copy is what the engine reads: do not also keep the 16-bit stream in the cache
	_lock.lock()
	_streams.erase(file)
	_sizes.erase(file)
	_lock.unlock()
	return out

static var _cats: Dictionary = {}       # category hex -> [volume mB, parent hex]
static var _cat_db: Dictionary = {}     # category hex -> dB (the absolute chain)

## The game's mix level of a dat22 category (categories.json): the volumes of the category and
## its parents up to "base" (absolute: the real-game capture of 2026-10-13 put the phone radio
## at -17.13 dB under the raw samples, its chain radio_front_end being -17.0 dB, with a flat
## spectrum and a -21.9 dB residual: the game applies the whole chain). 0 for an unknown category.
static func category_db(cat: Variant) -> float:
	var key: String = cat if cat is String else "%08x" % int(cat)
	if key.is_empty() or key == "00000000":
		return 0.0
	if _cat_db.has(key):
		return _cat_db[key]
	if _cats.is_empty():
		var d: Variant = load_json("categories.json")
		_cats = d if d is Dictionary else {"": [0, ""]}
	var db := _chain_mb(key) / 100.0 if _cats.has(key) else 0.0
	_cat_db[key] = db
	return db

## FITTED (capture 2026-10-13, the three car-radio rows, engine idling: with -3 dB they came out
## -2.0 / -0.9 / -1.2 LUFS under the game, mean -1.4): the in-car radio sits 1.6 dB under the
## frontend chain (the game's vehicle radio routing is code).
const IN_CAR_RADIO_DB := -1.6

## Level of the radio: its frontend category chain, in a vehicle 3 dB further down.
static func radio_db(in_car: bool) -> float:
	return category_db("%08x" % joaat("radio_front_end")) + (IN_CAR_RADIO_DB if in_car else 0.0)

static func _chain_mb(key: String) -> float:
	var mb := 0.0
	var k := key
	for i in 32:
		if not _cats.has(k):
			break
		var e: Array = _cats[k]
		mb += float(e[0])
		k = str(e[1])
	return mb

static func joaat(text: String) -> int:
	var h := 0
	for b in text.to_lower().to_utf8_buffer():
		h = (h + b) & 0xFFFFFFFF
		h = (h + ((h << 10) & 0xFFFFFFFF)) & 0xFFFFFFFF
		h ^= h >> 6
	h = (h + ((h << 3) & 0xFFFFFFFF)) & 0xFFFFFFFF
	h ^= h >> 11
	h = (h + ((h << 15) & 0xFFFFFFFF)) & 0xFFFFFFFF
	return h
