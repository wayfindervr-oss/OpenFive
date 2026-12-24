class_name CombatClips
extends RefCounted
## The combat clips exported into gamedata/weapons (converter/melee_data.py -> melee.json "clips": the melee hit
## reactions, the officers' pistol clips; converter/ped_combat.py -> ped_combat.json "clips": the peds' strikes,
## the writhe, the injured movement) as AnimationLibraries for AmbientPeds, and playing them.

const PATH := "res://gamedata/weapons/melee.json"
const DIR := "res://gamedata/weapons"

static var _doc: Dictionary = {}
static var _libs: Dictionary = {}

static func doc() -> Dictionary:
	if _doc.is_empty() and FileAccess.file_exists(PATH):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
		if d is Dictionary:
			_doc = d
	return _doc

static func exists() -> bool:
	return FileAccess.file_exists(PATH)

## A clip dictionary's exported clips as a library (clip name -> Animation).
static func library(dict_name: String) -> AnimationLibrary:
	if _libs.has(dict_name):
		return _libs[dict_name]
	# (warming: the files that are in taken, the rest read here, never waiting on the loader queue: ClipFeed.now)
	_warm_wait.erase(dict_name)
	var lib := _build(_clips_of(dict_name))
	_libs[dict_name] = lib
	return lib

## True while `dict_name`'s files are still coming in on the loader threads (warm): library() would read the rest on
## the calling thread.
static func loading(dict_name: String) -> bool:
	return _warm_wait.has(dict_name)

static func _clips_of(dict_name: String) -> Dictionary:
	var clips: Dictionary = (doc().get("clips", {}) as Dictionary).get(dict_name, {}).duplicate()
	clips.merge((PedCombat.doc().get("clips", {}) as Dictionary).get(dict_name, {}))
	clips.merge((physics_doc().get("clips", {}) as Dictionary).get(dict_name, {}))
	return clips

## World physics round (converter/physics_data.py -> physics.json "clips": the car-avoidance dives, the get-ups,
## the balance recoveries the ragdolls track).
const PHYSICS_PATH := "res://gamedata/weapons/physics.json"
static var _physics_doc: Dictionary = {}
static func physics_doc() -> Dictionary:
	if _physics_doc.is_empty() and FileAccess.file_exists(PHYSICS_PATH):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PHYSICS_PATH))
		_physics_doc = d if d is Dictionary else {"clips": {}}
	return _physics_doc

static func _build(clips: Dictionary) -> AnimationLibrary:
	var lib := AnimationLibrary.new()
	for cn in clips:
		var a := ClipFeed.now(DIR.path_join(str(clips[cn]["file"]))) as Animation
		if a != null:
			lib.add_animation(str(cn), a)
	return lib

## Stability round 7: the dictionaries a fight's first moments need, built on a worker ahead of use (PlayerWeapons'
## ready, under the loading screen). The first kill loaded dam_ko@shot's clips on the main thread inside the shot's
## frame (330 ms on the desktop proxy; seconds on the headset with the pool busy streaming the world).
## Stability round 14: the melee dictionaries too (a fighter's strike, the hit reactions). The 10-21 headset session's
## 12,388 ms PedCombat frame was a ped that took up the fight at arm's length: its first strike built
## melee@unarmed@streamed_core (30 clips, each a load() on the main thread, with the pool busy streaming the world).
## INFERRED from the frame (no probed section inside it, a melee fighter beside the player at video 4:13).
const WARM := ["dam_ko@shot", "combat@damage@writhe", "combat@damage@injured_pistol@to_writhe",
	"combat@death@from_writhe", "move_injured_generic", "weapons@pistol@",
	"melee@unarmed@streamed_core", "melee@knife@streamed_core", "melee@small_wpn@streamed_core", "melee@large_wpn@streamed_core",
	# world physics round: the run-overs' dives, stumbles and get-ups (PedImpacts, PedRagdoll)
	"move_avoidance@generic_m", "nm", "get_up@standard"]
## Loader jam 10-30: each dictionary's files are threaded requests fed by ClipFeed (they were one pool job per
## dictionary, load()ing its files: six of them held all six low-priority loader threads for minutes on the headset),
## the library built on the main thread once they are all in (adding loaded clips: no file read).
static var _warm_wait := {}   ## dict -> [paths]

static func warm(dicts: Array = WARM) -> void:
	for d in dicts:
		var dn := str(d)
		if _libs.has(dn) or _warm_wait.has(dn):
			continue
		var clips := _clips_of(dn)   # (the JSON docs parsed here, on the main thread)
		if clips.is_empty():
			continue
		var paths: Array = []
		for cn in clips:
			paths.append(DIR.path_join(str(clips[cn]["file"])))
		_warm_wait[dn] = paths
		ClipFeed.want(paths)

## Main thread, once a frame (PlayerWeapons): a dictionary whose files are all in, into the cache (one a frame).
static func warm_tick() -> void:
	for dn: String in _warm_wait.keys():
		if (_warm_wait[dn] as Array).any(func(p: String) -> bool: return ClipFeed.pending(p)):
			continue
		library(dn)
		return

static func has_clip(dict_name: String, clip: String) -> bool:
	if not _libs.has(dict_name) and FrameProbe.installed:
		return _clips_of(dict_name).has(clip)   # (the export's listing: never a load to answer)
	return library(dict_name).has_animation(clip)

## True once `dict_name`'s library is built (the running game never builds one on the main thread for a clip: it is
## built on a worker and the clip plays once it is in). Tests and tools (no frame probe) build it here.
static func ready(dict_name: String) -> bool:
	if _libs.has(dict_name) or not FrameProbe.installed:
		return true
	if _warm_wait.has(dict_name):
		if (_warm_wait[dict_name] as Array).any(func(p: String) -> bool: return ClipFeed.pending(p)):
			return false
		library(dict_name)   # (all in: no read)
		return true
	warm([dict_name])
	if not _warm_wait.has(dict_name):
		library(dict_name)   # (nothing listed for it: the empty library)
		return true
	return false

## Plays `clip` of `dict_name` on the ped (blend in s; from the start). False when the clip is not exported, or
## (the running game) while its dictionary is still loading on a worker.
static func play(p: AmbientPed, dict_name: String, clip: String, blend := 0.125, restart := false) -> bool:
	var lname := dict_name.replace("@", "_")
	if not p.player.has_animation_library(lname):
		if not ready(dict_name):
			return false
		p.player.add_animation_library(lname, library(dict_name))
	var key := "%s/%s" % [lname, clip]
	if not p.player.has_animation(key):
		return false
	if p.clip == key and p.player.is_playing() and not restart:
		return true
	p.clip = key
	p.player.play(key, blend)
	p.player.seek(0.0, true)
	return true

## Two clips of a dictionary mixed at weight w (0 = a, 1 = b) as one Animation (the officers' aim pitch: the game's
## aim_med_loop with aim_high_loop / aim_low_loop, fire_med with fire_high / fire_low, by the angle to the target).
## Tracks matched by path and type, sampled at both clips' frame rate over a's length; cached per weight step.
static var _mixes: Dictionary = {}
static func mix(dict_name: String, a_name: String, b_name: String, w: float) -> Animation:
	var lib := library(dict_name)
	if not lib.has_animation(a_name) or not lib.has_animation(b_name):
		return null
	var key := "%s/%s/%s/%.3f" % [dict_name, a_name, b_name, w]
	if _mixes.has(key):
		return _mixes[key]
	var a := lib.get_animation(a_name)
	var b := lib.get_animation(b_name)
	var out := Animation.new()
	out.length = a.length
	out.loop_mode = a.loop_mode
	out.step = a.step
	var step := maxf(a.step, 1.0 / 30.0)
	var n := maxi(1, int(round(a.length / step)) + 1)
	for ti in a.get_track_count():
		var path := a.track_get_path(ti)
		var ty := a.track_get_type(ti)
		if ty != Animation.TYPE_POSITION_3D and ty != Animation.TYPE_ROTATION_3D:
			continue
		var tj := b.find_track(path, ty)
		var o := out.add_track(ty)
		out.track_set_path(o, path)
		out.track_set_interpolation_type(o, Animation.INTERPOLATION_LINEAR)
		for k in n:
			var t := minf(k * step, a.length)
			var tb := t * (b.length / maxf(a.length, 1e-4))
			if ty == Animation.TYPE_POSITION_3D:
				var pa := a.position_track_interpolate(ti, t)
				var pb := b.position_track_interpolate(tj, tb) if tj >= 0 else pa
				out.position_track_insert_key(o, t, pa.lerp(pb, w))
			else:
				var qa := a.rotation_track_interpolate(ti, t)
				var qb := b.rotation_track_interpolate(tj, tb) if tj >= 0 else qa
				out.rotation_track_insert_key(o, t, qa.slerp(qb, w))
	_mixes[key] = out
	return out

## The aim pitch (radians, up +) of a clip's weapon at time t on a skeleton: PH_R_Hand's +X (the weapon's barrel:
## WeaponGrip) composed from the clip's animated bones over the skeleton's rest.
static var _pitches: Dictionary = {}
static func aim_pitch(skel: Skeleton3D, dict_name: String, clip: String, t := 0.0) -> float:
	var key := "%s/%s/%.2f" % [dict_name, clip, t]
	if _pitches.has(key):
		return _pitches[key]
	var lib := library(dict_name)
	if not lib.has_animation(clip) or skel == null:
		return 0.0
	var g := bone_at(skel, lib.get_animation(clip), "PH_R_Hand", t)
	var x := g.basis.x.normalized()
	var p := asin(clampf(x.y, -1.0, 1.0))
	_pitches[key] = p
	return p

## Combat round 5 (the 10-18 playtest: "cops still looked weird in their stances when going from running to
## shooting"): an upper / lower body split as the game's strafing peds play it (the weapon's aim on the arms, spine
## and head over the movement clip's legs and hips): the tracks of the bones under UPPER_ROOT from `upper`, the rest
## from `lower`, over the lower clip's length and loop (the aim clips are one-frame holds, sampled at 0). Cached per
## pair. UPPER_ROOT: SKEL_Spine1 (INFERRED: the game's upper-body filter boundary is not read; Spine1 keeps the
## lower clip's hip sway under a steady aim).
const UPPER_ROOT := "SKEL_Spine1"
static var _layers: Dictionary = {}
static func layered(skel: Skeleton3D, upper: Animation, lower: Animation, key: String, root := UPPER_ROOT, steady := true) -> Animation:
	if _layers.has(key):
		return _layers[key]
	var top := skel.find_bone(root)
	var is_upper := func(bone: String) -> bool:
		var b := skel.find_bone(bone)
		while b >= 0:
			if b == top:
				return true
			b = skel.get_bone_parent(b)
		return false
	var out := lower.duplicate(true) as Animation
	# the lower clip's upper-body tracks out, the upper clip's in
	for ti in range(out.get_track_count() - 1, -1, -1):
		if is_upper.call(str(out.track_get_path(ti).get_concatenated_subnames())):
			out.remove_track(ti)
	# a hold (one frame: the aim) is one key over the lower clip's loop; a move (the fire's recoil) keeps its keys and
	# its own length (the lower clip under it for that long)
	var hold := upper.length <= 0.05
	if not hold:
		out.length = upper.length
		out.loop_mode = upper.loop_mode
	var top_name := skel.get_bone_name(top) if top >= 0 else ""
	var under := skel.get_bone_name(skel.get_bone_parent(top)) if top >= 0 and skel.get_bone_parent(top) >= 0 else ""
	for ti in upper.get_track_count():
		var ty := upper.track_get_type(ti)
		if ty != Animation.TYPE_POSITION_3D and ty != Animation.TYPE_ROTATION_3D:
			continue
		var path := upper.track_get_path(ti)
		var bone := str(path.get_concatenated_subnames())
		if not is_upper.call(bone):
			continue
		var o := out.add_track(ty)
		out.track_set_path(o, path)
		if steady and ty == Animation.TYPE_ROTATION_3D and bone == top_name and under != "":
			_steady_top(skel, upper, lower, out, o, top_name, under, hold)
			continue
		var n := 1 if hold else upper.track_get_key_count(ti)
		for k in n:
			var tk := 0.0 if hold else upper.track_get_key_time(ti, k)
			if ty == Animation.TYPE_POSITION_3D:
				out.position_track_insert_key(o, tk, upper.position_track_interpolate(ti, tk))
			else:
				out.rotation_track_insert_key(o, tk, upper.rotation_track_interpolate(ti, tk))
	_layers[key] = out
	return out

## Combat round 10-27: the upper body's top bone (UPPER_ROOT) keyed so that its frame in the skeleton (the ped's mover
## space) is the upper clip's own, whatever the lower clip does under it. The weapon clips' aim is authored over their
## own root and spine (weapons@pistol@ aim_med_loop turns SKEL_ROOT -54 deg about the vertical: the bladed stance);
## copied as local rotations over the stand's root and spine the arms pointed the gun ~55 deg left of the target
## (probe_gun_draw: the officers' barrel 57 deg off). Keyed every STEADY_STEP_S of the lower clip (a hold) or at the
## upper clip's own keys (the fire's recoil), so the gun also stays still while the hips sway.
const STEADY_STEP_S := 0.1
static func _steady_top(skel: Skeleton3D, upper: Animation, lower: Animation, out: Animation, o: int, top: String,
		under: String, hold: bool) -> void:
	var times: PackedFloat32Array = []
	if hold:
		var t := 0.0
		while t < lower.length:
			times.append(t)
			t += STEADY_STEP_S
		times.append(lower.length)
	else:
		var ti := upper.find_track(NodePath("Skeleton3D:" + top), Animation.TYPE_ROTATION_3D)
		for k in upper.track_get_key_count(ti):
			times.append(upper.track_get_key_time(ti, k))
	for t in times:
		var want := bone_at(skel, upper, top, 0.0 if hold else t).basis
		var tl := fmod(t, lower.length) if lower.length > 0.0 and not hold else t
		var base := bone_at(skel, lower, under, tl).basis
		out.rotation_track_insert_key(o, t, (base.inverse() * want).get_rotation_quaternion())

## A clip of `dict_name` on the bones under `root` only (their local rotations as the clip has them: a filter, as
## the game's RightArm_NoSpine_filter) over the ped's `lower` movement clip; from its start when it is not playing.
static func play_layered(o: AmbientPed, dict_name: String, clip: String, lower: String, root: String, blend: float) -> bool:
	if not ready(dict_name):
		return false
	var lib := library(dict_name)
	if not lib.has_animation(clip) or not o.player.has_animation("loco/" + lower):
		return false
	var name := "%s_%s_%s_%s" % [dict_name.replace("@", "_"), clip, root, lower]
	if not o.player.has_animation_library("qc_upper"):
		o.player.add_animation_library("qc_upper", AnimationLibrary.new())
	var sl := o.player.get_animation_library("qc_upper")
	if not sl.has_animation(name):
		sl.add_animation(name, layered(o.skeleton, lib.get_animation(clip), o.player.get_animation("loco/" + lower),
			"%s/%s/%s/%d" % [name, o.movement_dict, o.female, o.skeleton.get_bone_count()], root, false))
	var key := "qc_upper/" + name
	if o.clip == key and o.player.is_playing():
		return true
	# the same clip over another movement (a run into a stand mid-draw) carries on where it was
	var prefix := "qc_upper/%s_%s_%s_" % [dict_name.replace("@", "_"), clip, root]
	var at := o.player.current_animation_position if o.clip.begins_with(prefix) and o.player.is_playing() else 0.0
	o.clip = key
	o.player.play(key, blend)
	o.player.seek(at, true)
	return true

## Combat round 10-27: a weapon clip on the upper body over a movement clip of the ped's own set (`lower`: "idle",
## "walk" ...), mixed towards `pitch` with the set's high / low clips in eighths (PoliceDispatch's officers since
## round 5; now PedCombat's armed peds too: they played the aim clips on the whole body, whose clips key no pelvis or
## legs, so the legs fell to the bind pose). `kind` "aim" (aim_med_loop) or "fire" (fire_med); `dict_name` the
## weapon's set (weapons@pistol@, weapons@rifle@hi@). Returns false when a clip is missing. A fire clip sets the
## ped's "fire_until" meta (ms) to when it ends.
static func play_upper(o: AmbientPed, kind: String, pitch: float, lower: String, blend: float, restart := false,
		dict_name := "weapons@pistol@") -> bool:
	if not ready(dict_name):
		return false
	var med := "aim_med_loop" if kind == "aim" else "fire_med"
	var lib := library(dict_name)
	if not lib.has_animation(med) or not o.player.has_animation("loco/" + lower):
		return false
	var pm := aim_pitch(o.skeleton, dict_name, "aim_med_loop")
	var up := pitch >= pm
	var other := (("aim_high_loop" if up else "aim_low_loop") if kind == "aim" else ("fire_high" if up else "fire_low"))
	var po := aim_pitch(o.skeleton, dict_name, "aim_high_loop" if up else "aim_low_loop")
	var w := clampf((pitch - pm) / (po - pm), 0.0, 1.0) if absf(po - pm) > 1e-3 else 0.0
	w = roundf(w * 8.0) / 8.0
	var anim := lib.get_animation(med)
	if w > 0.0 and lib.has_animation(other):
		var m := mix(dict_name, med, other, w)
		if m != null:
			anim = m
	var name := "%s_%s_%s_%d_%s" % [dict_name.replace("@", "_"), med, other, int(w * 8.0), lower]
	if not o.player.has_animation_library("qc_upper"):
		o.player.add_animation_library("qc_upper", AnimationLibrary.new())
	var sl := o.player.get_animation_library("qc_upper")
	if not sl.has_animation(name):
		sl.add_animation(name, layered(o.skeleton, anim, o.player.get_animation("loco/" + lower),
			"%s/%s/%s/%d" % [name, o.movement_dict, o.female, o.skeleton.get_bone_count()]))
	var key := "qc_upper/" + name
	if o.clip == key and o.player.is_playing() and not restart:
		return true
	o.clip = key
	o.player.play(key, blend)
	if restart:
		o.player.seek(0.0, true)
	if kind == "fire":
		o.set_meta("fire_until", Time.get_ticks_msec() + int(sl.get_animation(name).length * 1000.0))
	return true

## One library holding the mixes (shared by every ped that plays them).
static var _mix_lib: AnimationLibrary
const MIX_LIB := "qc_mix"

## Plays the weapon clip `med` of `dict_name` pitched towards `pitch` (radians, up +): mixed with `high` or `low` by
## where the pitch falls between the clips' own aim pitches (aim_pitch of the aim clips: the fire clips follow the
## aim ones), in eighths. False when a clip is missing.
static func play_pitched(p: AmbientPed, dict_name: String, med: String, high: String, low: String, pitch: float,
		blend := 0.2, restart := false, aim_med := "aim_med_loop", aim_high := "aim_high_loop", aim_low := "aim_low_loop") -> bool:
	if not ready(dict_name):
		return false
	var pm := aim_pitch(p.skeleton, dict_name, aim_med)
	var other := high if pitch >= pm else low
	var po := aim_pitch(p.skeleton, dict_name, aim_high if pitch >= pm else aim_low)
	var w := clampf((pitch - pm) / (po - pm), 0.0, 1.0) if absf(po - pm) > 1e-3 else 0.0
	w = roundf(w * 8.0) / 8.0
	if w <= 0.0 or not has_clip(dict_name, other):
		return play(p, dict_name, med, blend, restart)
	var name := "%s__%s__%s__%d" % [dict_name.replace("@", "_"), med, other, int(w * 8.0)]
	if _mix_lib == null:
		_mix_lib = AnimationLibrary.new()
	if not _mix_lib.has_animation(name):
		var a := mix(dict_name, med, other, w)
		if a == null:
			return play(p, dict_name, med, blend, restart)
		_mix_lib.add_animation(name, a)
	if not p.player.has_animation_library(MIX_LIB):
		p.player.add_animation_library(MIX_LIB, _mix_lib)
	var key := "%s/%s" % [MIX_LIB, name]
	if p.clip == key and p.player.is_playing() and not restart:
		return true
	p.clip = key
	p.player.play(key, blend)
	if restart:
		p.player.seek(0.0, true)
	return true

## A bone's skeleton-space transform at time t of an animation: the animation's bones over the skeleton's rest.
static func bone_at(skel: Skeleton3D, a: Animation, bone: String, t: float) -> Transform3D:
	var local := {}
	for ti in a.get_track_count():
		var bi := skel.find_bone(str(a.track_get_path(ti).get_concatenated_subnames()))
		if bi < 0:
			continue
		var x: Transform3D = local.get(bi, skel.get_bone_rest(bi))
		match a.track_get_type(ti):
			Animation.TYPE_POSITION_3D:
				x.origin = a.position_track_interpolate(ti, t)
			Animation.TYPE_ROTATION_3D:
				x.basis = Basis(a.rotation_track_interpolate(ti, t))
		local[bi] = x
	var b := skel.find_bone(bone)
	var g := Transform3D()
	while b >= 0:
		g = (local[b] if local.has(b) else skel.get_bone_rest(b)) * g
		b = skel.get_bone_parent(b)
	return g
