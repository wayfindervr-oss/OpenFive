class_name ClipDicts
extends RefCounted
## The game's clip dictionaries as exported for mission scripts
## (converter/export_mission.py -> gamedata/anims/<dict>/<clip>.tres and
## gamedata/anims/index.json). Every clip of a dictionary is exported, with
## its root motion (the mover track) as metadata, so synchronized scenes and
## TASK_PLAY_ANIM_ADVANCED can place the entity the way the game does: at the
## scene origin times the clip's mover transform at the scene phase.
##
## Clip timing is the game's: length = (end - start) / rate of the clip's
## animation range, keys at the animation's own frames.

const ANIMS_DIR := "res://gamedata/anims"

static var _index: Dictionary = {}
static var _loaded := false
static var _anims := {}  # "dict/clip" -> Animation
static var _libs := {}   # dict -> AnimationLibrary

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	var t := FileAccess.get_file_as_string(ANIMS_DIR.path_join("index.json"))
	if t.is_empty():
		return
	var doc = JSON.parse_string(t)
	if doc is Dictionary:
		_index = doc.get("dictionaries", {})
		# memory round 4 (11-01): each dictionary's entry kept as its binary encoding (var_to_bytes: the same values
		# back, decoded when a script first names the dictionary): the parsed index was 17.6 MB in 261k allocations
		# (16k dictionaries, 230k clips), of which a session reads a few hundred. QC_CLIP_INDEX_PACK=0: as before.
		if OS.get_environment("QC_CLIP_INDEX_PACK") != "0":
			for k in _index:
				_index[k] = var_to_bytes(_index[k])

static var _decoded := {}   ## dict -> its entry, decoded (memory round 4)

## A dictionary's index entry ({} when not indexed).
static func _entry(d: String) -> Dictionary:
	var v: Variant = _index.get(d)
	if v is PackedByteArray:
		if OS.get_thread_caller_id() != OS.get_main_thread_id():
			return bytes_to_var(v)   # (a worker: decoded for this call, the cache is the main thread's)
		var e: Variant = _decoded.get(d)
		if e == null:
			if _decoded.size() >= 1024:
				_decoded.clear()
			e = bytes_to_var(v)
			_decoded[d] = e
		return e
	return v if v is Dictionary else {}

## A clip file of the index as a resource path (under ANIMS_DIR; an absolute res:// / user:// one as it is: tests).
static func file_path(f: String) -> String:
	return f if f.contains("://") else ANIMS_DIR.path_join(f)

## Forgets the cached index (tests, re-exports).
static func reset() -> void:
	_loaded = false
	_index = {}
	_decoded.clear()
	_probed.clear()
	_anims.clear()
	_libs.clear()
	_streams.clear()
	_ready.clear()
	_owners.clear()

static func has_dict(dict_name: String) -> bool:
	_ensure()
	return _index.has(dict_name.to_lower())

static var _probed := {}  # "dict/clip" -> info of a clip found by its path (not in the index)

static func clip_info(dict_name: String, clip: String) -> Dictionary:
	_ensure()
	var info: Dictionary = _entry(dict_name.to_lower()).get("clips", {}).get(clip.to_lower(), {})
	if not info.is_empty():
		return info
	# not indexed: the clip's own file (the headset's free-roam packs carry the driver seats' clips without the
	# story pack's index.json: playtest 2026-10-22, no sitting clip and no hands on the wheel)
	var key := "%s/%s" % [dict_name.to_lower(), clip.to_lower()]
	if _probed.has(key):
		return _probed[key]
	var f := key + ".tres"
	if not ResourceLoader.exists(ANIMS_DIR.path_join(f)):
		return {}   # (not cached: a pack mounted later may bring it)
	_probed[key] = {"file": f}
	return _probed[key]

static func has_clip(dict_name: String, clip: String) -> bool:
	return not clip_info(dict_name, clip).is_empty()

## Seconds, or 0 when the clip is not exported.
static func clip_length(dict_name: String, clip: String) -> float:
	var info := clip_info(dict_name, clip)
	if info.has("file") and not info.has("length"):
		var a := animation(dict_name, clip)
		return a.length if a != null else 0.0
	return float(info.get("length", 0.0))

static func animation(dict_name: String, clip: String) -> Animation:
	var key := "%s/%s" % [dict_name.to_lower(), clip.to_lower()]
	if _anims.has(key):
		return _anims[key]
	var info := clip_info(dict_name, clip)
	var a: Animation = null
	if not info.is_empty():
		a = load_now(file_path(info["file"]))
		_anims[key] = a
	return a

## A clip's resource now, never waiting on the loader queue (free roam load 10-28 (2): the driver's seat clips were
## requested on the loader threads at start and still queued 15 minutes later; sit_in's load() of the same path
## waited for that request: a 78,869 ms frame, "driver.enter.sit"). A finished threaded request is taken; one still
## queued or loading is left alone and the file read again here, outside the cache (CACHE_MODE_IGNORE does not join
## the in-flight request: a clip is a few ms); otherwise an ordinary load().
static func load_now(path: String) -> Animation:
	if ClipFeed.state(path) != ClipFeed.NONE:
		return ClipFeed.now(path) as Animation   # (queued, in flight or in through ClipFeed: loader jam 10-30)
	var st := LoaderWatch.poll(path)
	if st == ResourceLoader.THREAD_LOAD_LOADED:
		return LoaderWatch.got(path) as Animation
	if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		var t0 := Time.get_ticks_usec()
		var a := ResourceLoader.load(path, "Animation", ResourceLoader.CACHE_MODE_IGNORE) as Animation
		print("[clips] %s read past its queued threaded load in %.0f ms" % [path.trim_prefix(ANIMS_DIR + "/"), (Time.get_ticks_usec() - t0) / 1000.0])
		return a
	return LoaderWatch.sync_load(path, "Animation") as Animation

# -- streamed dictionaries (memory round 10-31) ------------------------------------------------------------------
## The 10-29 headset session froze 48.7 s in one frame by a clothes store: the shop keeper's script requested
## random@shop_clothes@low, HAS_ANIM_DICT_LOADED said yes the next frame, and its TASK_PLAY_ANIM loaded the 11 clips
## (3.9 MB of text) one after another on the main thread (1.8-9.5 s each behind the headset's pack reads). Now a
## script's request streams every clip of the dictionary through ClipFeed (threaded requests, a few at a time, ahead
## of the warm-ups); ready() is false until every one is in, as the game's HAS_ANIM_DICT_LOADED, and the players of
## script clips (ScriptPed.pose_clip, VrBody.pose_scripted, EntityBones) wait for ready() instead of loading.
## Population dictionaries (gamedata/population, AmbientPed's libraries) stream the same way.

static var _streams := {}   ## dict -> {path: clip name, or the Resource once in for a population clip} still coming in
static var _ready := {}     ## dict -> true: every clip in (_anims for ours, AmbientPed's library for a population one)
static var _owners := {}    ## dict -> {owner id: true}: the script hosts that requested it (release())

## The clip files of a dictionary: {path: clip} from our index, else the population's (clip ""), else empty.
static func dict_files(dict_name: String) -> Dictionary:
	_ensure()
	var d := dict_name.to_lower()
	var out := {}
	var clips: Dictionary = _entry(d).get("clips", {})
	for c in clips:
		var f := str((clips[c] as Dictionary).get("file", ""))
		if f != "":
			out[file_path(f)] = str(c)
	if out.is_empty() and has_pop_dict(d):
		var pc: Dictionary = PopData.population_doc().get("clips", {}).get(d, {})
		for c in pc:
			out[AmbientPed.clip_path(str((pc[c] as Dictionary).get("file", "")))] = ""
	return out

## A population clip dictionary (gamedata/population: the ambient peds' clips).
static func has_pop_dict(dict_name: String) -> bool:
	return PopData.population_doc().get("clips", {}).has(dict_name.to_lower())

## Starts streaming a dictionary's clips (REQUEST_ANIM_DICT). `owner`: the requester (release()).
static func request(dict_name: String, owner := 0) -> void:
	var d := dict_name.to_lower()
	_owners.get_or_add(d, {})[owner] = true
	if _ready.has(d) or _streams.has(d):
		return
	var pop := not has_dict(d)
	if pop and AmbientPed._libs.has(d):
		_ready[d] = true
		return
	var files := dict_files(d)
	var want := {}
	for path: String in files:
		if not pop and _anims.has("%s/%s" % [d, files[path]]):
			continue
		want[path] = files[path]
	if want.is_empty():
		_ready[d] = true   # (every clip already here, or a dictionary with no exported clip: the caller's gap)
		return
	_streams[d] = want
	ClipFeed.want(want.keys(), "Animation", false, true)

## Every clip of the dictionary is in (HAS_ANIM_DICT_LOADED); requests it when nobody has. Takes the files that came
## in (no read here) and, for a population dictionary, builds AmbientPed's library from them once all are in.
static func ready(dict_name: String) -> bool:
	var d := dict_name.to_lower()
	if _ready.has(d):
		return true
	if not _streams.has(d):
		if not has_dict(d) and not has_pop_dict(d):
			return false
		request(d)
		if _ready.has(d):
			return true
	var want: Dictionary = _streams[d]
	var pop := not has_dict(d)
	var waiting := false
	for path: String in want.keys():
		if want[path] is Resource:
			continue   # (a population clip in, held)
		var st := ClipFeed.state(path)
		if st == ClipFeed.QUEUED or st == ClipFeed.LOADING:
			waiting = true
			continue
		var a: Resource = null
		if st == ClipFeed.DONE:
			a = ClipFeed.take(path)
		elif ResourceLoader.has_cached(path):
			a = ResourceLoader.load(path)   # (in the cache: no read)
		else:
			ClipFeed.want([path], "Animation", false, true)   # (taken or dropped elsewhere: again)
			waiting = true
			continue
		if a == null:
			want.erase(path)   # (failed: a missing clip, as before)
		elif pop:
			want[path] = a
		else:
			_anims["%s/%s" % [d, want[path]]] = a as Animation
			want.erase(path)
	if waiting:
		return false
	if pop and not AmbientPed._libs.has(d):
		# every population clip in and held here: AmbientPed's library load()s them from the cache
		AmbientPed.commit_library(d, AmbientPed.build_library(d))
	_streams.erase(d)
	_ready[d] = true
	return true

## REMOVE_ANIM_DICT (and a script host going away): the owner lets the dictionary go; with no owner left its clips
## leave our caches (a player still playing one keeps its own reference until it stops) and those still coming in
## are dropped. Dictionaries no script requested (the player's own seat / jump clips) are never released here;
## population libraries stay (AmbientPed's peds share them).
static func release(dict_name: String, owner := 0) -> void:
	var d := dict_name.to_lower()
	var o: Dictionary = _owners.get(d, {})
	if not o.has(owner):
		return
	o.erase(owner)
	if not o.is_empty():
		return
	_owners.erase(d)
	if _streams.has(d):
		ClipFeed.drop((_streams[d] as Dictionary).keys())
		_streams.erase(d)
	if not has_dict(d):
		return
	_ready.erase(d)
	_libs.erase(d)
	var pre := d + "/"
	for k: String in _anims.keys():
		if k.begins_with(pre):
			_anims.erase(k)

## Every dictionary `owner` requested is let go (a script host freed).
static func release_all(owner: int) -> void:
	for d: String in _owners.keys():
		release(d, owner)

## Dictionaries requested and not released (memory prints, tests).
static func requested_count() -> int:
	return _owners.size()

## A clip when it is in, else null with its file requested (never a read on this thread): players that pose a clip
## every frame (EntityBones) take it once it has come in.
static func animation_streamed(dict_name: String, clip: String) -> Animation:
	var key := "%s/%s" % [dict_name.to_lower(), clip.to_lower()]
	if _anims.has(key):
		return _anims[key]
	var info := clip_info(dict_name, clip)
	if info.is_empty():
		return null
	return _streamed_file(key, file_path(info["file"]))

## The facial clip as facial(), streamed: null while its file is coming in (`pending[0]` true then).
static func facial_streamed(dict_name: String, clip: String, model: String, pending: Array) -> Animation:
	pending[0] = false
	var info := clip_info(dict_name, clip + "_facial")
	var b: Dictionary = info.get("baked", {}).get(model, {})
	if not b.has("file"):
		return null
	var key := "%s/%s_facial@%s" % [dict_name.to_lower(), clip.to_lower(), model]
	if _anims.has(key):
		return _anims[key]
	var a := _streamed_file(key, file_path(b["file"]))
	pending[0] = a == null and ClipFeed.pending(file_path(b["file"]))
	return a

static func _streamed_file(key: String, path: String) -> Animation:
	match ClipFeed.state(path):
		ClipFeed.DONE:
			_anims[key] = ClipFeed.take(path) as Animation
			return _anims[key]
		ClipFeed.QUEUED, ClipFeed.LOADING:
			return null
	if ResourceLoader.has_cached(path):
		_anims[key] = ResourceLoader.load(path) as Animation
		return _anims[key]
	ClipFeed.want([path], "Animation", false, true)
	return null

## The facial clip paired with a body clip ("<clip>_facial"), baked through one ped
## model's expressions (converter gta5/missionfacial.py); null when there is none for
## that model (no facial clip, or the model has no expressions: ExpressionDictionaryName NULL).
static func facial(dict_name: String, clip: String, model: String) -> Animation:
	var info := clip_info(dict_name, clip + "_facial")
	var b: Dictionary = info.get("baked", {}).get(model, {})
	if not b.has("file"):
		return null
	var key := "%s/%s_facial@%s" % [dict_name.to_lower(), clip.to_lower(), model]
	if not _anims.has(key):
		_anims[key] = load_now(file_path(b["file"]))
	return _anims[key]

## Name of a clip inside library(): AnimationLibrary names exclude "/", ":", ",", "[".
static func lib_name(clip: String) -> String:
	return clip.to_lower().replace("/", "_").replace(":", "_").replace(",", "_").replace("[", "_")

## Every exported clip of a dictionary, loaded on first use.
static func library(dict_name: String) -> AnimationLibrary:
	var d := dict_name.to_lower()
	if _libs.has(d):
		return _libs[d]
	_ensure()
	var lib := AnimationLibrary.new()
	for c in _entry(d).get("clips", {}):
		var a := animation(d, c)
		if a != null:
			lib.add_animation(lib_name(c), a)
	_libs[d] = lib
	return lib

## The clip's mover (root motion) at time t (seconds), in Godot axes, relative to
## the scene origin; identity when the clip has no mover track.
static func mover(dict_name: String, clip: String, t: float) -> Transform3D:
	var a := animation(dict_name, clip)
	if a == null or not a.has_meta("mover_t"):
		return Transform3D.IDENTITY
	var ts: PackedFloat32Array = a.get_meta("mover_t")
	var ps: PackedVector3Array = a.get_meta("mover_pos")
	var rs: PackedFloat32Array = a.get_meta("mover_rot")
	if ts.is_empty():
		return Transform3D.IDENTITY
	var i := ts.bsearch(t, true) - 1
	var j := i + 1
	if i < 0:
		return _mover_at(ps, rs, 0)
	if j >= ts.size():
		return _mover_at(ps, rs, ts.size() - 1)
	var f := (t - ts[i]) / maxf(ts[j] - ts[i], 1e-6)
	var a0 := _mover_at(ps, rs, i)
	var a1 := _mover_at(ps, rs, j)
	return Transform3D(Basis(a0.basis.get_rotation_quaternion().slerp(a1.basis.get_rotation_quaternion(), f)),
		a0.origin.lerp(a1.origin, f))

static func _mover_at(ps: PackedVector3Array, rs: PackedFloat32Array, i: int) -> Transform3D:
	var p := ps[mini(i, ps.size() - 1)] if not ps.is_empty() else Vector3.ZERO
	var q := Quaternion.IDENTITY
	if rs.size() >= 4:
		var k := mini(i, rs.size() / 4 - 1) * 4
		q = Quaternion(rs[k], rs[k + 1], rs[k + 2], rs[k + 3]).normalized()
	return Transform3D(Basis(q), p)
