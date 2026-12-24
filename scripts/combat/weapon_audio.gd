class_name WeaponAudio
extends RefCounted
## The game's weapon and world SFX (converter gta5/audio_weapons.py -> gamedata/weapons weapon_audio.json +
## weapon_sounds.json, waves in gamedata/weapons/audio), played through the audio builder's sound graph
## (GtaSoundVoice) in its one-shot mode (envelopes end the voices, If takes its false branch, header pans).
##
## A shot (WeaponSettings, FORMATS "Audio round 13"):
## * the fire sound: FireSound (SuppressedFireSound with a suppressor) on every shot; an Automatic weapon's
##   AutoSound (RetriggeredOverlappedSound, 77 ms self-timed: not the weapon's rate) gives the tail when a
##   burst ends (its stop child), and the shots themselves where FireSound is the silent wrapper (the
##   peds' settings of the automatic rifles). INFERRED: the auto loop's start / retrigger are not stacked
##   on the player's FireSound (it holds the same layers plus the onset boom);
## * ReportSound at ReportVolumeDelta dB, ReportPredelayDelta ms later (the pistols' crack; -100 dB on the
##   automatic rifles: their report is the auto tail);
## * the reflections: EchoSound outdoors, InteriorShotSound inside a streamed interior (the room tracker's
##   answer at the listener); one per single shot, at the first shot and at the end of a burst;
## * the player's own gun plays flat (2D, the waves' stereo pairs panned by their header pans), as the game's
##   first-person mix; anybody else's at the muzzle, rolled off over WEAPON_UNIT_M (INFERRED).
## Reloads: the weapon clip's audio tags (phase -> ReloadSounds entry), timed by the reload's length.
## World: bullet impacts by the hit surface's material (BulletImpact / AutomaticBulletImpact /
## ShotgunBulletImpact), casings by the material under them (the ShellCasing slot of the weapon, one
## Sequential step per bounce), whizz-bys (BULLET_BYS_SOUNDSET) for shots passing the listener, the empty
## trigger (<class>_DRY_FIRE_MASTER), explosions, melee, frontend, sirens, vehicle collision tables.

const DIR := "res://gamedata/weapons"
const PACK_CANDIDATES := ["user://questcity_weapons.pck", "/sdcard/Android/data/com.questcity.game/files/questcity_weapons.pck"]
const Graph := preload("res://scripts/audio/sound_graph.gd")
const Voice := preload("res://scripts/audio/sound_voice.gd")
const Surfaces := preload("res://scripts/audio/surfaces.gd")
## INFERRED distance law for shots (the game's rolloff curves are code): full level within 10 m, then
## 1 / distance; heard to 300 m. The report / echo layers carry volume_curve_scale 200 (x 2 further).
const WEAPON_UNIT_M := 10.0
const WEAPON_MAX_M := 300.0
const IMPACT_UNIT_M := 3.0
const WHIZZ_NEAR_M := 3.0          ## a passing bullet within this of the listener's head whizzes (INFERRED)
const BURST_GAP_K := 1.6           ## a burst ends after 1.6 x TimeBetweenShots without a shot (INFERRED)
const DRY_BY_GROUP := {"GROUP_PISTOL": "pistol", "GROUP_SMG": "smg", "GROUP_RIFLE": "rifle", "GROUP_MG": "rifle",
	"GROUP_SNIPER": "rifle", "GROUP_SHOTGUN": "rifle", "GROUP_HEAVY": "rpg"}   ## INFERRED class per group
const WHIZZ_SLOT := 3              ## BULLET_BYS_SOUNDSET's enveloped whizz (no predelay; INFERRED role)

static var _items: Dictionary = {}
static var _reloads: Dictionary = {}
static var _explosions: Dictionary = {}   ## EXP_TAG_* -> {explosion, debris} (dat151 explosions_<tag>)
static var _frontend: Dictionary = {}     ## soundset -> {script name: sound}
static var _melee: Dictionary = {}        ## MELEE_COMBAT_* -> its 18 sound slots
static var _sirens: Dictionary = {}       ## vehicle model -> {slow, fast, warning, horn, ...: sound}
static var _materials: Dictionary = {}    ## materials.dat name (lower case) -> {bullet, bullet_auto, bullet_shotgun, break, shells}
static var _vehicles: Dictionary = {}     ## model -> doors, boot, collisions
static var _bullet_bys: Array = []
static var _dry: Dictionary = {}
static var _named: Dictionary = {}
static var _sounds: Dictionary = {}
static var _loaded := false
static var _rng := RandomNumberGenerator.new()
static var _bursts: Dictionary = {}       ## shooter instance id -> {t, n, stop, echo, at, flat}
static var _streamer: WeakRef = weakref(null)
static var _last_shotgun_ms := -1000

## The tables' JSON parsed on a worker thread (PlayerWeapons / the vehicle SFX call this early); _ensure
## waits for it when a sound is wanted before it is done.
static var _task := -1

static func load_async() -> void:
	if _loaded or _task >= 0:
		return
	_mount()
	_task = LoaderWatch.add_task(_parse_tables)

## True once the tables are in (never blocks; starts the load when nobody has).
static func is_ready() -> bool:
	if _loaded:
		return true
	if _task < 0:
		load_async()
	return _task >= 0 and WorkerThreadPool.is_task_completed(_task)

## Combat round 5 (the 10-18 perf log: `weapons` took 10-13 s in single frames on the headset). Nothing on the weapon
## path waits for a worker any more: _ensure() blocked on the tables' parse task and GtaAudioBank.stream() on a
## wave's read task, both queued behind the world's streaming loads in the worker pool. Now a sound whose tables or
## waves are not in yet is prefetched and played when they are (WAIT_MS at most, then dropped).
const WAIT_MS := 400
static var _ready_keys: Dictionary = {}   ## sound key -> true once every wave under it is read
static var _waiting: Array = []           ## [msec, key, Callable]
static var _warm_queue: Array = []        ## [info, weapon] for warm() once the tables are in

## The tables are parsed (starts the parse when nobody has); never waits.
static func _tables_ready() -> bool:
	if _loaded:
		return true
	if not FrameProbe.installed:
		_ensure()   # (tests and tools: no frames to wait over, as before)
		return true
	if not is_ready():
		return false
	_ensure()   # (the task is complete: no wait)
	return true

## Every wave under sound `h` is read (prefetched on a worker otherwise); cached once true.
static func _sound_ready(h: String) -> bool:
	if h.is_empty() or _ready_keys.has(h) or not FrameProbe.installed:
		return true
	var bank := preload("res://scripts/audio/gta_audio_bank.gd")
	var ok := true
	var roots: Array = [h]
	var seen := {}
	while not roots.is_empty():
		var k: Variant = roots.pop_back()
		var key: String = k if k is String else "%08x" % int(k)
		if key.is_empty() or seen.has(key):
			continue
		seen[key] = true
		var sd: Dictionary = _sounds.get(key, {}) if _sounds.get(key) is Dictionary else {}
		var f := str(sd.get("file", ""))
		if not f.is_empty() and not bank.is_ready(f):
			bank.prefetch(f, true)
			ok = false
		roots.append_array(sd.get("children", []))
	if ok:
		_ready_keys[h] = true
	return ok

static func _defer(h: String, c: Callable) -> void:
	if _waiting.size() < 32:
		_waiting.append([Time.get_ticks_msec(), h, c])

## Main thread, once per frame (PlayerWeapons): the deferred sounds whose waves are in, the pending warms.
static func tick() -> void:
	if not _warm_queue.is_empty() and _tables_ready():
		var q := _warm_queue
		_warm_queue = []
		for w in q:
			warm(w[0], w[1])
	if _waiting.is_empty():
		return
	var now := Time.get_ticks_msec()
	var keep: Array = []
	var due: Array = []
	for e in _waiting:
		if now - int(e[0]) > WAIT_MS:
			continue
		if _sound_ready(str(e[1])):
			due.append(e[2])
		else:
			keep.append(e)
	_waiting = keep
	for c in due:
		(c as Callable).call()

static func _ensure() -> void:
	if _loaded:
		return
	if _task >= 0:
		FrameProbe.wait_task(_task, "weapon_audio")
		_task = -1
		_loaded = true
		return
	_mount()
	_parse_tables()
	_loaded = true

static func _mount() -> void:
	_rng.randomize()
	if not FileAccess.file_exists(DIR.path_join("weapon_audio.json")):
		# the weapons pack (PlayerWeapons.PACK_CANDIDATES; not referenced: that class needs the Game autoload,
		# absent in the audio tools) -- the vehicles' collision sounds can be asked for before any weapon
		for p in PACK_CANDIDATES:
			if FileAccess.file_exists(p):
				print("[weapon_audio] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
				break
	WeaponDeltas.mount()   # (here, on the calling thread: _parse_tables may run on a worker)

static func _parse_tables() -> void:
	for pair in [["weapon_audio.json", "items"], ["weapon_sounds.json", ""]]:
		var p: String = DIR.path_join(pair[0])
		if not FileAccess.file_exists(p):
			continue
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Dictionary:
			if pair[1] == "items":
				_items = d.get("items", {})
				_reloads = d.get("reloads", {})
				_explosions = d.get("explosions", {})
				_frontend = d.get("frontend", {})
				_melee = d.get("melee", {})
				_sirens = d.get("sirens", {})
				_materials = d.get("materials", {})
				_vehicles = d.get("vehicles", {})
				_bullet_bys = d.get("bullet_bys", [])
				_dry = d.get("dry_fire", {})
				_named = d.get("named", {})
			else:
				_sounds = d
	# the weapon deltas (WeaponDeltas: the revolver round's DLC weapons): their items, reloads and sounds added
	for p in WeaponDeltas.files("weapon_audio_delta_"):
		var dd := WeaponDeltas.read(p)
		WeaponDeltas.merge_new(_items, dd.get("items", {}))
		WeaponDeltas.merge_new(_reloads, dd.get("reloads", {}))
	for p in WeaponDeltas.files("weapon_sounds_delta_"):
		WeaponDeltas.merge_new(_sounds, WeaponDeltas.read(p))

static func _root(parent: Node) -> Node:
	var cs := parent.get_tree().current_scene
	return cs if cs != null else parent

## One sound of the table in the graph's one-shot mode: `at` a position / a node to follow, or null (2D).
static func play(parent: Node, h: String, at: Variant, gain_db := 0.0, unit := WEAPON_UNIT_M, max_m := WEAPON_MAX_M) -> Array:
	if not _tables_ready():
		return []
	if h.is_empty() or parent == null or not parent.is_inside_tree():
		return []
	if not _sound_ready(h):
		# its waves are still being read: played when they are in (within WAIT_MS), never waited for here
		var wp: WeakRef = weakref(parent)
		var wa: WeakRef = weakref(at) if at is Node else null
		# (a node t only through its WeakRef: a lambda capturing a freed node logs "Lambda capture ... was freed")
		var at_v: Variant = null if at is Node else at
		_defer(h, func() -> void:
			var p: Node = wp.get_ref()
			var a: Variant = at_v
			if wa != null:
				a = wa.get_ref()
				if a == null:
					return
			if p != null and p.is_inside_tree():
				play(p, h, a, gain_db, unit, max_m))
		return []
	Graph.one_shot = true
	Voice.max_dist = max_m
	var out := Voice.play(_sounds, h, _root(parent) if not (at is Node3D) else parent, at, false, gain_db, unit, _rng)
	Voice.max_dist = Voice.MAX_DIST
	Graph.one_shot = false
	return out

## Loads the tables and prefetches (worker threads, GtaAudioBank.prefetch) every wave a weapon's shots,
## reloads, echoes and casings can play, so the first shot does not load them on the main thread (it cost
## 69 ms on the desktop before: the tables' JSON and the waves). HeldWeapon.setup calls it on equip.
static func warm(info: Dictionary, weapon := "") -> void:
	if not _tables_ready():
		_warm_queue.append([info, weapon])   # warmed once the tables are in (WeaponAudio.tick)
		return
	var rec: Dictionary = _items.get(str(info.get("audio", "")), {})
	var roots: Array = []
	for k in ["fire", "fire_suppressed", "report", "echo", "echo_suppressed", "interior_shot"]:
		roots.append(str(rec.get(k, "")))
	var auto: Dictionary = rec.get("auto_parts", {})
	for k in ["start", "retrigger", "stop"]:
		roots.append(str(auto.get(k, "")))
	for ev in (_reloads.get(weapon, {}) as Dictionary).get("events", []) + (_reloads.get(weapon, {}) as Dictionary).get("empty", []):
		roots.append(str(ev[1]))
	roots.append(str(_dry.get(str(DRY_BY_GROUP.get(str(info.get("group", "")), "gun")), "")))
	warm_sounds(roots)

## Prefetches every wave under the given sounds (the vehicle SFX: a car's collision set on entry).
static func warm_sounds(roots: Array) -> void:
	_ensure()
	var seen := {}
	while not roots.is_empty():
		var h: Variant = roots.pop_back()
		var key: String = h if h is String else "%08x" % int(h)
		if key.is_empty() or seen.has(key):
			continue
		seen[key] = true
		var s: Dictionary = _sounds.get(key, {}) if _sounds.get(key) is Dictionary else {}
		if not str(s.get("file", "")).is_empty():
			preload("res://scripts/audio/gta_audio_bank.gd").prefetch(str(s["file"]), true)
		roots.append_array(s.get("children", []))

## The sound table (the vehicle SFX play the collision sounds from it).
static func sounds() -> Dictionary:
	_ensure()
	return _sounds

## One sound of a weapon's WeaponSettings (its audio item's record: "rattle_land" the weapon dropped and landing ...),
## "" before the tables are in or for none.
static func item_sound(info: Dictionary, key: String) -> String:
	if not _tables_ready():
		return ""
	return str(_rec(info, false).get(key, ""))

## A weapon's reload sound events ({"duration", "events", "empty"}; {} before the tables are in or for none): the
## physical reload picks its sounds from them (PhysicalReload.sound_roles).
static func reload_record(weapon: String) -> Dictionary:
	if not _tables_ready():
		return {}
	return _reloads.get(weapon, {})

static func vehicle(model: String) -> Dictionary:
	_ensure()
	return _vehicles.get(model.to_lower(), {})

static func named(n: String) -> String:
	_ensure()
	return str(_named.get(n, ""))

## A material's record by its materials.dat name (DEFAULT when unknown).
static func material(name: String) -> Dictionary:
	_ensure()
	return _materials.get(name.to_lower(), _materials.get("default", {}))

static func _listener(parent: Node) -> Node3D:
	var vp := parent.get_viewport() if parent != null and parent.is_inside_tree() else null
	return vp.get_camera_3d() if vp != null else null

## Inside a streamed interior room (the streamer's portal tracker) at the listener.
static func _interior(parent: Node) -> bool:
	var st: Object = _streamer.get_ref()
	if st == null and parent.is_inside_tree():
		st = parent.get_tree().root.find_child("Streamer", true, false)
		_streamer = weakref(st)
	var cam := _listener(parent)
	if st == null or cam == null or not st.has_method("interior_tracked"):
		return false
	return not (st.call("interior_tracked", cam.global_position) as Dictionary).is_empty()

static func _rec(info: Dictionary, npc: bool) -> Dictionary:
	var rec: Dictionary = _items.get(str(info.get("audio", "")), {})
	if npc and rec.has("npc"):
		return rec["npc"]
	return rec

## A shot. `player`: the listener's own gun (flat, the burst logic); anyone else's plays at `at`.
## `suppressed`: a suppressor is on (the WeaponSettings' SuppressedFireSound / SuppressedEcho).
static func play_fire(parent: Node, info: Dictionary, at: Vector3, suppressed := false, player := false) -> void:
	if not _tables_ready():
		return
	if parent == null or not parent.is_inside_tree():
		return
	var rec := _rec(info, not player)
	if rec.is_empty():
		return
	var flat: Variant = null if player else at
	var auto: Dictionary = rec.get("auto_parts", {})
	var automatic: bool = "Automatic" in info.get("flags", []) and not auto.is_empty() and not suppressed
	var id := parent.get_instance_id()
	var now := Time.get_ticks_msec() / 1000.0
	var b: Dictionary = _bursts.get(id, {})
	var gap := float(info.get("time_between_shots", 0.1)) * BURST_GAP_K
	var first := b.is_empty() or now - float(b["t"]) > gap
	var fire := str(rec.get("fire_suppressed", "")) if suppressed else ""
	if fire.is_empty():
		fire = str(rec.get("fire", ""))
	# every shot plays the FireSound; a weapon whose FireSound is the silent wrapper (the peds' automatic
	# settings: volume -100 dB) fires its AutoSound's retrigger child instead (INFERRED, see the header)
	if automatic and _silent(fire) and not str(auto.get("retrigger", "")).is_empty():
		play(parent, _via(str(rec.get("auto", "")), str(auto["retrigger"])), flat)
	else:
		play(parent, fire, flat)
	var rd := float(rec.get("report_volume_delta", 0.0))
	if rd > -60.0 and not suppressed:
		var hs := play(parent, str(rec.get("report", "")), at, rd, WEAPON_UNIT_M * 2.0)
		_delay(hs, float(rec.get("report_predelay_delta", 0)) / 1000.0)
	var echo := ""
	if not automatic or first:
		echo = _echo(parent, rec, suppressed)
		play(parent, echo, flat, 0.0, WEAPON_UNIT_M * 2.0)
	if automatic:
		_bursts[id] = {"t": now, "n": int(b.get("n", 0)) + 1 if not first else 1, "stop": _via(str(rec.get("auto", "")), str(auto.get("stop", ""))),
			"echo": _echo(parent, rec, suppressed), "at": at, "flat": player, "gap": gap}
	elif not b.is_empty():
		_bursts.erase(id)

static func _silent(h: String) -> bool:
	var s: Dictionary = _sounds.get(h, {}) if not h.is_empty() else {}
	return s.is_empty() or float((s.get("header", {}) as Dictionary).get("volume", 0)) <= -9000.0

## A child of a container played on its own but under the container's header (volume, pitch, category,
## filters): the auto sound's retrigger / stop children, a casing sequence's steps. A wrapper copy of the
## container holding only that child, made once into the table.
static func _via(container: String, child: String) -> String:
	if container.is_empty() or child.is_empty() or not _sounds.has(container):
		return child
	var key := container + "_" + child
	if not _sounds.has(key):
		var c: Dictionary = (_sounds[container] as Dictionary).duplicate()
		c["type"] = "WrapperSound"
		c["children"] = [child]
		_sounds[key] = c
	return key

static func _echo(parent: Node, rec: Dictionary, suppressed: bool) -> String:
	if _interior(parent) and not str(rec.get("interior_shot", "")).is_empty():
		return str(rec["interior_shot"])
	var e := str(rec.get("echo_suppressed", "")) if suppressed else ""
	return e if not e.is_empty() else str(rec.get("echo", ""))

## The end of an automatic burst (the trigger let go, or the gap ran out): the auto sound's stop child
## (the tail) and the reflections. Callers: HeldWeapon each frame (cheap when no burst is open).
static func burst_tick(parent: Node, at: Vector3) -> void:
	if _bursts.is_empty():
		return
	var id := parent.get_instance_id()
	var b: Dictionary = _bursts.get(id, {})
	if b.is_empty():
		return
	var now := Time.get_ticks_msec() / 1000.0
	if now - float(b["t"]) <= float(b["gap"]):
		return
	_bursts.erase(id)
	var flat: Variant = null if bool(b["flat"]) else at
	play(parent, str(b["stop"]), flat)
	if int(b["n"]) > 1:
		play(parent, str(b["echo"]), flat, 0.0, WEAPON_UNIT_M * 2.0)

## Moves voices that have not started yet later by `extra` s (the report's predelay delta).
static func _delay(players: Array, extra: float) -> void:
	if extra <= 0.0:
		return
	for p in players:
		if is_instance_valid(p) and p.call("is_playing"):
			p.call("stop")
			(p as Node).set_meta("pending", true)
			var wp: WeakRef = weakref(p)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
			(p as Node).get_tree().create_timer(extra).timeout.connect(func() -> void:
				var q = wp.get_ref()
				if q != null and (q as Node).has_meta("pending"):
					(q as Node).remove_meta("pending")
					q.call("play"))

## The reload's sounds: the weapon clip's audio events at their phases over `seconds` (the reload's length),
## following `node`. `empty`: the slide-locked clip (the clip ran dry).
static func play_reload(node: Node3D, weapon: String, seconds: float, empty := false) -> void:
	if not _tables_ready():
		return
	var r: Dictionary = _reloads.get(weapon, {})
	if r.is_empty() or node == null or not node.is_inside_tree():
		return
	var evs: Array = r.get("empty", []) if empty and not (r.get("empty", []) as Array).is_empty() else r.get("events", [])
	var tree := node.get_tree()
	for ev in evs:
		var t := float(ev[0]) * seconds
		var h := str(ev[1])
		if t <= 0.01:
			play(node, h, null)
		else:
			var wn: WeakRef = weakref(node)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
			tree.create_timer(t).timeout.connect(func() -> void:
				# (a weapon put away mid-reload stops its sounds; a node without the flag always plays them)
				var q = wn.get_ref()
				if q != null and (q as Node).is_inside_tree() and q.get("reloading") != false:
					play(q, h, null))

## The empty trigger: the weapon class's dry fire (flat: the player's gun).
static func play_dry(parent: Node, info: Dictionary) -> void:
	if not _tables_ready():
		return
	var k := str(DRY_BY_GROUP.get(str(info.get("group", "")), "gun"))
	play(parent, str(_dry.get(k, _dry.get("gun", ""))), null)

## A bullet's impact at `pos` on the surface `material` (materials.dat name; "" = the surface grid's
## material there, walls read the ground cell beside them -- the grid holds the upward faces only).
static func play_impact(parent: Node, info: Dictionary, pos: Vector3, material_name := "") -> void:
	if not _tables_ready():
		return
	if material_name.is_empty():
		var row := Surfaces.row_near(Vector3(pos.x, -pos.z, pos.y))
		material_name = str(Surfaces.material(row).get("name", "default")) if row >= 0 else "concrete"
	var m := material(material_name)
	var slot := "bullet"
	if str(info.get("group", "")) == "GROUP_SHOTGUN":
		# one impact sound per shot: the pellets of a batch land together (the shotgun slot is the batch's)
		var now := Time.get_ticks_msec()
		if now - _last_shotgun_ms < 40:
			return
		_last_shotgun_ms = now
		slot = "bullet_shotgun"
	elif "Automatic" in info.get("flags", []):
		slot = "bullet_auto"
	var h := str(m.get(slot, ""))
	if h.is_empty():
		h = str(m.get("bullet", ""))
	play(parent, h, pos, 0.0, IMPACT_UNIT_M, 120.0)

## A casing hitting the ground: the material's casing sound for the weapon's ShellCasing slot, the n-th step
## of its SequentialSound (one per bounce), level with the impact speed (INFERRED: full at 3 m/s).
static func play_shell(parent: Node, info: Dictionary, pos: Vector3, bounce: int, speed: float) -> void:
	if not _tables_ready():
		return
	var rec := _rec(info, false)
	var row := Surfaces.row_near(Vector3(pos.x, -pos.z, pos.y))
	var m := material(str(Surfaces.material(row).get("name", "default")) if row >= 0 else "concrete")
	var shells: Array = m.get("shells", [])
	var slot := clampi(int(rec.get("shell_casing", 0)), 0, maxi(shells.size() - 1, 0))
	if shells.is_empty() or str(shells[slot]).is_empty():
		return
	var h := str(shells[slot])
	var s: Dictionary = _sounds.get(h, {})
	if str(s.get("type", "")) == "SequentialSound":
		var kids: Array = s.get("children", [])
		if bounce >= kids.size():
			return
		# the step plays under the sequence's own header (volume / pitch / category)
		var k: Variant = kids[bounce]
		h = _via(h, k if k is String else "%08x" % int(k))
	play(parent, h, pos, linear_to_db(clampf(speed / 3.0, 0.15, 1.0)), IMPACT_UNIT_M * 0.5, 40.0)

## A bullet passing the listener: a whizz at the path's closest point when it passes within WHIZZ_NEAR_M.
static func play_whizz(parent: Node, from: Vector3, to: Vector3) -> void:
	if not _tables_ready():
		return
	var cam := _listener(parent)
	if cam == null or _bullet_bys.is_empty():
		return
	var head := cam.global_position
	var c := Geometry3D.get_closest_point_to_segment(head, from, to)
	var d := c.distance_to(head)
	if d > WHIZZ_NEAR_M or c.distance_to(to) < 0.3:
		return
	var h := str(_bullet_bys[mini(WHIZZ_SLOT, _bullet_bys.size() - 1)])
	play(parent, h, c, linear_to_db(clampf(1.0 - d / WHIZZ_NEAR_M, 0.2, 1.0)), 2.0, 30.0)

## Someone else's missed shot at the player: the whizz past the listener and the impact behind (one ray).
static func npc_miss(parent: Node, info: Dictionary, muzzle: Vector3, aim: Vector3, spread_m := 1.2) -> void:
	if parent == null or not parent.is_inside_tree() or parent.get_viewport().world_3d == null:
		return
	var off := Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-0.6, 0.8), _rng.randf_range(-1, 1)) * spread_m
	var dir := (aim + off - muzzle).normalized()
	var end := muzzle + dir * maxf(muzzle.distance_to(aim) + 40.0, 60.0)
	var q := PhysicsRayQueryParameters3D.create(muzzle + dir * 0.5, end)
	var hit := parent.get_viewport().world_3d.direct_space_state.intersect_ray(q)
	var stop: Vector3 = hit["position"] if not hit.is_empty() else end
	play_whizz(parent, muzzle, stop)
	if not hit.is_empty():
		var veh: Node = hit["collider"] as Node
		while veh != null and not (veh is GtaVehicle):
			veh = veh.get_parent()
		play_impact(parent, info, stop, "car_metal" if veh != null else "")

## An explosion's sound and its debris (the tag's dat151 explosion settings) at a world position.
static func play_explosion(parent: Node, tag: String, at: Vector3) -> void:
	if not _tables_ready():
		return
	var rec: Dictionary = _explosions.get(tag, {})
	if parent == null or not parent.is_inside_tree():
		return
	for k in ["explosion", "debris"]:
		play(parent, str(rec.get(k, "")), at, 0.0, WEAPON_UNIT_M * 2.0, 500.0)

## A frontend sound by its soundset and script name (the HUD movies' PLAY_SOUND), not positioned.
static func play_frontend(parent: Node, sound_name: String, sound_set: String) -> void:
	if not _tables_ready():
		return
	var h := str((_frontend.get(sound_set, {}) as Dictionary).get(sound_name, ""))
	if h.is_empty() or parent == null or not parent.is_inside_tree():
		return
	if not _sound_ready(h):
		var wp: WeakRef = weakref(parent)
		_defer(h, func() -> void:
			var p: Node = wp.get_ref()
			if p != null and p.is_inside_tree():
				GtaSoundVoice.play(_sounds, h, p, null, false, 0.0, 4.0, null, "SFX"))
		return
	GtaSoundVoice.play(_sounds, h, parent, null, false, 0.0, 4.0, null, "SFX")

## A melee sound (an action result's Sound, dat151 MELEE_COMBAT_*) from one of its slots, at a position.
static func play_melee(parent: Node, name: String, slot: int, at: Vector3) -> void:
	if not _tables_ready():
		return
	var slots: Array = _melee.get(name, [])
	if slot >= slots.size() or str(slots[slot]).is_empty() or parent == null or not parent.is_inside_tree():
		return
	var h := str(slots[slot])
	if not _sound_ready(h):
		var wp: WeakRef = weakref(parent)
		_defer(h, func() -> void:
			var p: Node = wp.get_ref()
			if p != null and p.is_inside_tree():
				GtaSoundVoice.play(_sounds, h, _root(p), at))
		return
	GtaSoundVoice.play(_sounds, h, _root(parent), at)

## An emergency vehicle's siren loop (its car audio settings' SirenSounds sound set, by script name: slow, fast,
## warning, horn, ...) following `node`; the looping voices are returned for GtaSoundVoice.stop.
static func play_siren(node: Node3D, model: String, sound_name: String) -> Array:
	_ensure()
	var h := str((_sirens.get(model, {}) as Dictionary).get(sound_name, ""))
	if h.is_empty() or node == null or not node.is_inside_tree():
		return []
	return GtaSoundVoice.play(_sounds, h, node, node, true, 0.0, 12.0)
