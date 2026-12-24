class_name ClipFeed
extends RefCounted
## Warm-up loads without holding the loader threads (converter/FORMATS.md "Loader jam and vehicle-entry freeze
## (10-30)"). The 10-28 / 10-29 headset sessions sat 13-15 minutes on the loading screen: PlayerWeapons' warm-ups ran
## as pool jobs that each load()ed a whole clip dictionary (CombatClips: 13 + the hold dictionaries, PedReactions: the
## cower clips), all six low-priority loader threads held by them for 6-8 minutes (a 1-clip dictionary 20 s, the melee
## ones 440-506 s), and a load() inside a pool job waits on pool tasks of its own (Godot 4.7 runs it as a loader task
## and, while waiting, takes other queued tasks onto the same stack: the waits chain). The world's loads and the
## driver-seat clips queued behind them; the loading screen waited for the world, a car's seat clip for the queue.
##
## Here every warm-up file is its own threaded request (one short loader task per file, nothing waits inside one),
## and they are fed to the loader threads a few at a time from a queue on the main thread, in priority order, so the
## world's loads (requested straight to the pool) are never behind a long FIFO of warm-ups: at most LOADING_IN_FLIGHT
## of them while the loading screen is up (the world and the seat clips first), PLAY_IN_FLIGHT after.
## Callers: want() (queued), pump() (LoaderWatch.tick, once a frame), state() / take() as they arrive, now() for a
## file needed this frame (never waits on the queue: a queued one is loaded here, one in flight read past it).

const LOADING_IN_FLIGHT := 2   ## of the headset's 6 low-priority loader threads, behind the loading screen
const PLAY_IN_FLIGHT := 4      ## in play (the streamer keeps the rest)
const TAKE_PER_FRAME := 16     ## finished requests taken per frame (load_threaded_get: no parse, cheap)

enum { NONE, QUEUED, LOADING, DONE }

static var _q: Array = []                 ## [path, type hint] waiting, first = next
static var _queued: Dictionary = {}       ## path -> true (in _q)
static var _inflight: Dictionary = {}     ## path -> true (requested on the loader threads)
static var _done: Dictionary = {}         ## path -> Resource (null: failed), until taken
static var _discard: Dictionary = {}      ## path -> true: in flight but no longer wanted (drop()): freed when in
static var stats := {"requested": 0, "done": 0, "now": 0}

## Queues `paths` (already cached, queued, loading or done ones are left as they are). `urgent`: ahead of the queue
## and requested at once, whatever is in flight (what the player can use first: the seat and entry clips).
## `first`: ahead of the queued warm-ups but still fed a few at a time (a script's clip dictionary: memory round
## 10-31, the scripts wait for it with HAS_ANIM_DICT_LOADED as in the game).
static func want(paths: Array, type_hint := "Animation", urgent := false, first := false) -> void:
	var front: Array = []
	var ahead: Array = []
	for p in paths:
		var path := str(p)
		if path == "":
			continue
		if _inflight.has(path):
			_discard.erase(path)   # (dropped, then wanted again before it came in)
			continue
		if _done.has(path):
			continue
		if _queued.has(path):
			if not urgent and not first:
				continue
			_unqueue(path)
		if urgent:
			front.append([path, type_hint])
		elif first:
			ahead.append([path, type_hint])
			_queued[path] = true
		else:
			_q.append([path, type_hint])
			_queued[path] = true
	if not ahead.is_empty():
		_q = ahead + _q
	for e in front:
		_request(e[0], e[1])

## No longer wanted (a script removed its clip dictionary before it was in): queued ones leave the queue, finished
## ones are let go, ones in flight are let go when they come in.
static func drop(paths: Array) -> void:
	for p in paths:
		var path := str(p)
		if _queued.has(path):
			_unqueue(path)
		_done.erase(path)
		if _inflight.has(path):
			_discard[path] = true

static func state(path: String) -> int:
	if _done.has(path):
		return DONE
	if _inflight.has(path):
		return LOADING
	if _queued.has(path):
		return QUEUED
	return NONE

## True while `path` is queued or loading here.
static func pending(path: String) -> bool:
	return _queued.has(path) or _inflight.has(path)

## A finished file (taken out of the feed; null when not done or it failed).
static func take(path: String) -> Resource:
	if not _done.has(path):
		return null
	var r: Resource = _done[path]
	_done.erase(path)
	return r

## The file now, on the calling (main) thread, never waiting on the loader queue: a finished one taken; one in flight
## read again past it (CACHE_MODE_IGNORE does not join the request); a queued one taken out of the queue and loaded
## here; else an ordinary (cached) load.
static func now(path: String, type_hint := "Animation") -> Resource:
	stats["now"] += 1
	if _done.has(path):
		return take(path)
	_discard.erase(path)
	if _inflight.has(path) and LoaderWatch.poll(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		return ResourceLoader.load(path, type_hint, ResourceLoader.CACHE_MODE_IGNORE)
	if _queued.has(path):
		_unqueue(path)
	return LoaderWatch.sync_load(path, type_hint)

static func _unqueue(path: String) -> void:
	_queued.erase(path)
	for i in _q.size():
		if _q[i][0] == path:
			_q.remove_at(i)
			return

## Main thread, once a frame (LoaderWatch.tick): finished requests taken, the next ones requested.
static func pump() -> void:
	if _inflight.is_empty() and _q.is_empty():
		return
	var n := 0
	for path: String in _inflight.keys():
		if n >= TAKE_PER_FRAME:
			break
		var st := LoaderWatch.poll(path)
		if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			continue
		n += 1
		_inflight.erase(path)
		var r: Resource = LoaderWatch.got(path) if st == ResourceLoader.THREAD_LOAD_LOADED else null
		stats["done"] += 1
		if _discard.has(path):
			_discard.erase(path)
			continue
		_done[path] = r
	var cap := LOADING_IN_FLIGHT if bool(Engine.get_meta(&"qc_world_loading", false)) else PLAY_IN_FLIGHT
	while _inflight.size() < cap and not _q.is_empty():
		var e: Array = _q.pop_front()
		_queued.erase(e[0])
		_request(e[0], e[1])

static func _request(path: String, type_hint: String) -> void:
	if ResourceLoader.has_cached(path):
		_done[path] = ResourceLoader.load(path, type_hint)   # (in the cache: no read)
		return
	if LoaderWatch.request(path, type_hint) == OK:
		_inflight[path] = true
		stats["requested"] += 1
	else:
		_done[path] = null

## Queued + in flight (prints, tests).
static func backlog() -> int:
	return _q.size() + _inflight.size()

## The requests in flight finished (at exit: a threaded load running at quit crashed the headless jack test); the
## queue is left as it is.
static func drain(limit_ms: int) -> void:
	var t0 := Time.get_ticks_msec()
	while not _inflight.is_empty() and Time.get_ticks_msec() - t0 < limit_ms:
		for path: String in _inflight.keys():
			if LoaderWatch.poll(path) != ResourceLoader.THREAD_LOAD_IN_PROGRESS:
				_inflight.erase(path)
				_done[path] = LoaderWatch.got(path)
		OS.delay_msec(1)
