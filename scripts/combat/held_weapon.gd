class_name HeldWeapon
extends Node3D
## One weapon in the player's hand (combat round 1): the game's model (gamedata/weapons, converter/weapons.py),
## held so its Gun_GripR bone sits on this node's origin with the barrel along -Z and the top along +Y.
## The owner sets this node's global transform every frame (VR: the controller's grip pose; desktop: the
## camera). fire() applies the game's data: TimeBetweenShots, ClipSize, BulletsInBatch / BatchSpread,
## AccuracySpread, Damage with its fall-off, WeaponRange; the muzzle flash ptfx (Fx FlashFxFP) and light
## (FlashFxLight*), the fire sound (weapons.meta Audio -> WeaponSettings FireSound, gta5/audio_weapons.py).
## Hits: CombatHits.

signal fired_shot(hit: Dictionary)
## the clip or the reserve changed (a shot, a finished reload): the ammo display follows
signal ammo_changed

const WEAPONS_DIR := "res://gamedata/weapons"
const GltfImported := preload("res://scripts/core/gltf_imported.gd")
## Recoil (INFERRED, not from data: the kick's size): the model pitches up by RECOIL_KICK_DEG x the weapon's
## RecoilShakeAmplitude and settles back at RECOIL_RETURN per second.
const RECOIL_KICK_DEG := 6.0
const RECOIL_RETURN := 10.0

var weapon_name := ""
var info: Dictionary = {}
var model: Node3D
var ammo_in_clip := 0
## Reserve ammo lives in a pool keyed by the weapon's CAmmoInfo (the game shares AMMO_PISTOL between pistols...):
## the owner passes its pool before setup(); a fresh pool starts full (placeholder: the story's own ammo comes
## from pickups / Ammu-Nation). AmmoMax is the TOTAL, the loaded clip included: the bar wheel at 250 rounds
## reads 238 / 12 (pistol), 220 / 30 (rifle), 242 / 8 (shotgun), the left number being the rounds outside the clip;
## so the pool (outside the clips) holds at most AmmoMax - this weapon's clip.
var pool: Dictionary = {}
var ammo_key := ""
var ammo_reserve: int:
	get:
		return int(pool.get(ammo_key, 0))
	set(v):
		pool[ammo_key] = clampi(v, 0, reserve_max() if int(info.get("ammo_max", 0)) > 0 else v)

## The most rounds outside the clip: AmmoMax less the clip (the total includes the loaded clip).
func reserve_max() -> int:
	if WeaponData.is_thrown(info):
		return int(info.get("ammo_max", 0))   # no clip: the count is the total (the wheel's sticky bombs: 25)
	return maxi(0, int(info.get("ammo_max", 0)) - clip_size())
var components: Array = []  ## component names attached (the defaults and the player's)
## Components' effects (weaponcomponents.meta), recomputed on every change (_apply_components):
##   CWeaponComponentClipInfo        ClipSize (the extended clips)
##   CWeaponComponentSuppressorInfo  the suppressed fire sound (WeaponSettings SuppressedFireSound), its FlashFx
##                                   at its MuzzleBone, no muzzle light (INFERRED), "Silenced" (peds do not hear)
##   CWeaponComponentFlashLightInfo  a spot light at FlashLightBone: MainLightColor / Intensity / Range /
##                                   OuterAngle (energy x FLASHLIGHT_ENERGY_K: FITTED; no shadow: Quest budget)
##   CWeaponComponentScopeInfo       WeaponScope (the lens view)
##   AccuracyModifier / DamageModifier  divide AccuracySpread / multiply Damage (INFERRED: the modifier as a
##                                   factor on accuracy, i.e. 1.1 = a 10 % tighter spread)
##   Hud*                            the wheel's stats panel attachment bars (summed)
var mods: Dictionary = {}
var _attached: Dictionary = {}   ## weapon attach bone (WAP*) -> [component name, node]
var _flashlight: SpotLight3D
var flashlight_on := true
const FLASHLIGHT_ENERGY_K := 0.5
var scope: WeaponScope
var reloading := false
var _cooldown := 0.0
var _reload_left := 0.0
var _kick := 0.0
const FLASH_LIGHT_K := 0.2
var _recoil_error := 0.0     ## accumulated accuracy error (0 .. RecoilAccuracyMax)
var _flash: OmniLight3D
var _flash_left := 0.0
var _muzzle := Vector3.ZERO  ## model-space muzzle (Gun_Muzzle)
var _grip := Vector3.ZERO    ## model-space right grip (Gun_GripR)
## The model's turn about its grip (WeaponGrip.grip_turn: a thrown model's Gun_GripR frame onto the shared one)
var grip_turn := Basis()
var _rng := RandomNumberGenerator.new()
## The moving parts (combat round 6: slide, bolt, pump, hammer, trigger, magazine from the game's weapon clips);
## null for a weapon without them or an older (unskinned) weapons pack.
var parts: WeaponParts
## The controller's trigger (0..1), set by the owner every frame: the trigger bone follows it between shots.
var trigger_input := 0.0
## Physical reloading (an optional mode, PhysicalReloadRig sets it on the player's gun): the magazine and the chamber.
## While set, an empty gun does not reload by itself and start_reload() does nothing; a shot needs a chambered round.
var physical: PhysicalReload = null

func setup(name_: String) -> bool:
	weapon_name = name_
	info = WeaponData.get_info(name_)
	if info.is_empty() or not info.has("glb"):
		push_warning("HeldWeapon: %s not exported (converter/weapons.py export)" % name_)
		return false
	var t0 := Time.get_ticks_usec()
	WeaponAudio.warm(info, name_)   # its waves prefetched: the first shot loads nothing on the main thread
	t0 = prof("setup.audio_warm", t0)
	VehicleHits.warm()   # the bullet-hole / glass decal atlases decoded on a worker
	warm_fx(info)
	t0 = prof("setup.fx_warm", t0)
	model = load_glb(info["glb"])
	if model == null:
		return false
	t0 = prof("setup.model", t0)
	model.name = "Model"
	var g := WeaponData.bone(info, "Gun_GripR")
	var m := WeaponData.bone(info, "Gun_Muzzle")
	_grip = g.get("pos", Vector3.ZERO)
	_muzzle = m.get("pos", Vector3(0.2, 0.0, 0.0))
	# model +X (the barrel) -> -Z, model +Y (up) -> +Y; the grip on the origin
	grip_turn = WeaponGrip.grip_turn(info)   # a thrown model's own grip frame (WeaponGrip.grip_turn)
	model.basis = Basis(Vector3.UP, PI * 0.5) * grip_turn
	model.position = -(model.basis * _grip)
	add_child(model)
	t0 = prof("setup.add", t0)
	parts = WeaponParts.create(model, info)
	_attach_default_components()
	t0 = prof("setup.components", t0)
	for mi in model.find_children("*", "GeometryInstance3D", true, false):
		(mi as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	_flash = OmniLight3D.new()
	_flash.visible = false
	_flash.shadow_enabled = false
	add_child(_flash)
	_flash.position = muzzle_local()
	_apply_components()
	ammo_in_clip = clip_size()
	ammo_key = str(info.get("ammo", ""))
	if ammo_key.is_empty():
		ammo_key = name_
	if not pool.has(ammo_key):
		pool[ammo_key] = int(info.get("ammo_max", 0))   # the type's total: PlayerWeapons.select loads the clip from it
	_rng.randomize()
	prof("setup.rest", t0)
	return true

## QC_WEAPON_PROFILE=1: prints each named step's main-thread ms over PROFILE_MIN_MS (combat round 5's measurements);
## returns the time now for the next step.
static var _profile := OS.get_environment("QC_WEAPON_PROFILE") == "1"
const PROFILE_MIN_MS := 0.5
static func prof(step: String, t0: int) -> int:
	var now := Time.get_ticks_usec()
	# stability round 7: always into the frame probe too (the perf log's top2 column names the step of a long
	# `weapons` frame on the headset)
	FrameProbe.add("weapons." + step, now - t0)
	if _profile and (now - t0) / 1000.0 >= PROFILE_MIN_MS:
		print("[wprof] %s %.2f ms" % [step, (now - t0) / 1000.0])
		return Time.get_ticks_usec()   # (the print's own time not in the next step)
	return now

## The effects a weapon's use can start (its flash, case, tracer, smoke; a thrown weapon's trail / fuse and its
## explosion; the bullet impacts of its effect group on every material; the blood entry) compiled with their
## textures on a worker (PtfxLibrary.warm): the first shot no longer parses them on the main thread (combat round 5).
static var _warmed: Dictionary = {}
static func warm_fx(info_: Dictionary) -> void:
	var key := str(info_.get("name", ""))
	if key == "" or _warmed.has(key):
		return
	_warmed[key] = true
	var names: Array = ["blood_entry", "bul_concrete", "bul_carmetal"]
	var fx: Dictionary = info_.get("fx", {})
	for k in ["FlashFx", "FlashFxFP", "ShellFx", "ShellFxFP", "TracerFx", "MuzzleSmokeFx"]:
		names.append(str(fx.get(k, "")))
	var t: Dictionary = info_.get("thrown", {})
	for k in ["trail_fx", "fuse_fx", "fuse_fx_fp", "primed_fx"]:
		names.append(str(t.get(k, "")))
	var ex := WeaponData.explosion(str(t.get("explosion", "")))
	var vfx: Dictionary = ex.get("vfx", {})
	names.append_array(vfx.get("fx", []))
	names.append_array(vfx.get("air", []))
	if not ex.is_empty():
		names.append_array(CombatFire.EFFECTS)
	if VehicleHits.exists():
		var c := VehicleHits.column(info_)
		var infos: Dictionary = VehicleHits.doc().get("infos", {})
		var seen := {}
		for row in (VehicleHits.doc().get("materials", {}) as Dictionary).values():
			if c >= 0 and c < (row as Array).size() and int(row[c]) != 0 and not seen.has(int(row[c])):
				seen[int(row[c])] = true
				for v in infos.get(str(int(row[c])), []):
					names.append(str((v as Dictionary).get("fx", "")))
	PtfxLibrary.warm("", names)
	# the spent cases' models (shells.json drawables) parsed on the model worker
	if ShellEject.exists():
		var rels: Array = []
		for d in (ShellEject._shells().get("drawables", {}) as Dictionary).values():
			if (d as Dictionary).has("glb"):
				rels.append(str(d["glb"]))
		preload_models(rels)

## A model from gamedata/weapons (relative path) as a node tree, or null. Parsed once per model (the glTF and its
## embedded textures: 100s of ms on the headset's main thread, the weapon-switch and ped-spawn hitches of the 10-14
## playtest) and kept as a template; every caller gets a duplicate sharing its meshes, materials and textures (a
## gang or a police unit with pistols now holds one copy of the pistol's textures, not one per ped).
## preload_models() parses on a worker thread ahead of use.
static func load_glb(rel: String) -> Node3D:
	if _no_cache:
		return _parse_glb(rel)   # (measurement: the old per-call parse)
	_commit_preloaded()
	if _failed.has(rel) and not _models.has(rel):
		return null
	if not _models.has(rel):
		var t0 := Time.get_ticks_usec()
		main_parses += 1
		var n := _parse_glb(rel)
		if n == null:
			return null
		_store(rel, n)
		print("[weapons] model %s parsed on the main thread in %.0f ms (%s)" % [rel, (Time.get_ticks_usec() - t0) / 1000.0, _asked_by()])
	_models_used[rel] = Time.get_ticks_msec()
	return _clone(rel)

static var main_parses := 0   ## reads of a model in the frame that needed it (tests; each prints its caller)

## Who asked for the model being parsed: the calls above load_glb, nearest first (12-24: the log did not say).
static func _asked_by() -> String:
	var out := PackedStringArray()
	for f: Dictionary in get_stack().slice(2, 6):
		out.append("%s:%d %s" % [str(f["source"]).get_file(), int(f["line"]), f["function"]])
	return " < ".join(out) if not out.is_empty() else "caller unknown"

## Play-session hitches (11-10 night): a model's copy was Node.duplicate() of its template: duplicate reads every
## node's property list, and a GeometryInstance3D's list asks the renderer for its instance uniforms, a call that
## waits for the render thread's frame in flight (32 such calls at a weapon's first load in a desktop drive; every
## weapon drawn, every casing and every armed ped's gun made them again). As the peds' models (AmbientPed.clone_of):
## the template is packed once into a PackedScene and instantiated, the same nodes with the same stored properties.
## The preload worker packs the models it parses when the renderer has its own thread (the question then waits on
## the worker, not the main thread). QC_OLD_WEAPON_DUP=1: duplicate(), as before.
static var OLD_WEAPON_DUP := OS.get_environment("QC_OLD_WEAPON_DUP") == "1"
static var _packs: Dictionary = {}        ## rel -> PackedScene of the template
static var packed_clones := 0             ## (tests) copies made from a pack

static func _pack(tpl: Node3D) -> PackedScene:
	for n in tpl.find_children("*", "", true, false):
		if n.owner != tpl:
			n.owner = tpl
	var ps := PackedScene.new()
	return ps if ps.pack(tpl) == OK else null

static func _clone(rel: String) -> Node3D:
	var tpl: Node3D = _models[rel]
	if OLD_WEAPON_DUP:
		return tpl.duplicate()
	var ps: PackedScene = _packs.get(rel)
	if ps == null:
		ps = _pack(tpl)
		if ps == null:
			return tpl.duplicate()
		_packs[rel] = ps
	var inst := ps.instantiate() as Node3D
	if inst == null:
		return tpl.duplicate()
	packed_clones += 1
	return inst

## Most model templates kept (least recently used dropped first; models in use keep their own resources).
const MODEL_CACHE_MAX := 16
static var _models: Dictionary = {}       ## rel -> Node3D template (outside the tree)
static var _models_used: Dictionary = {}  ## rel -> msec
static var _pre_queue: Array = []         ## rels for the worker
static var _pre_out: Array = []           ## worker -> main: [rel, Node3D or null]
static var _pre_now := ""                 ## the rel the worker parses now
static var _pre_mutex := Mutex.new()
static var _pre_task := -1
static var _no_cache := OS.get_environment("QC_WEAPON_CACHE") == "0"

static func _store(rel: String, n: Node3D, ps: PackedScene = null) -> void:
	if _models.has(rel):
		n.free()
		return
	_models[rel] = n
	if ps != null:
		_packs[rel] = ps
	_models_used[rel] = Time.get_ticks_msec()
	_trim_to(MODEL_CACHE_MAX, 0)

## Drops least recently used templates while more than `keep` are cached, only those unused for `idle_ms`.
static func _trim_to(keep: int, idle_ms: int) -> int:
	var n := 0
	var now := Time.get_ticks_msec()
	while _models.size() > keep:
		var oldest := ""
		for k in _models_used:
			if oldest == "" or int(_models_used[k]) < int(_models_used[oldest]):
				oldest = k
		if oldest == "" or now - int(_models_used[oldest]) < idle_ms:
			break
		(_models[oldest] as Node).free()
		_models.erase(oldest)
		_packs.erase(oldest)
		_models_used.erase(oldest)
		n += 1
	return n

## Stability round 19: MemBudget's pressure trims the template cache (the desktop census: 16 cached weapon models held
## 94 textures / 120 MB, uncompressed glTF images; the 10-24 session cycled through 37 weapons). Pressure 1 keeps 6,
## pressure 2 keeps 3, of the models unused for a minute (the held weapon's own copy keeps its resources either way).
const PRESSURE_KEEP := [MODEL_CACHE_MAX, 6, 3]
static func trim_cache(pressure: int) -> int:
	return _trim_to(int(PRESSURE_KEEP[clampi(pressure, 0, 2)]), 60000)

## Queues models (relative glb paths) for the worker; already cached or queued ones are skipped. `first`: ahead of the
## queue (a ped waits for its gun behind the weapon wheel's models otherwise).
static func preload_models(rels: Array, first := false) -> void:
	_commit_preloaded()
	_pre_mutex.lock()
	for r in rels:
		if _models.has(r) or r == _pre_now or _pre_out.any(func(it: Array) -> bool: return it[0] == r):
			continue   # (12-24: also the one being parsed: a caller asking again had it parsed twice)
		if first:
			_pre_queue.erase(r)
			_pre_queue.push_front(r)
		elif not _pre_queue.has(r):
			_pre_queue.append(r)
	var start := _pre_task < 0 and not _pre_queue.is_empty()
	_pre_mutex.unlock()
	if start:
		# (low priority, stability round 12: a long high-priority task holds a worker the physics step's island solve waits for)
		_pre_task = LoaderWatch.add_task(_pre_worker, false, "weapon models")

## A weapon's model and its default components' models.
static func models_of(weapon: String) -> Array:
	var info_ := WeaponData.get_info(weapon)
	var out: Array = []
	if info_.has("glb"):
		out.append(str(info_["glb"]))
	for c in info_.get("components", []):
		if bool(c.get("default", false)):
			var ci := WeaponData.component(str(c["name"]))
			if ci.has("glb"):
				out.append(str(ci["glb"]))
	return out

static func _pre_worker() -> void:
	while true:
		_pre_mutex.lock()
		if _pre_queue.is_empty():
			_pre_mutex.unlock()
			return
		var rel: String = _pre_queue.pop_front()
		_pre_now = rel
		_pre_mutex.unlock()
		var n := _parse_glb(rel)
		# (play-session hitches 11-10 night: packed here when the renderer has its own thread; with one thread the pack's
		# renderer questions would wait for the main thread, which may be waiting for this task)
		var ps: PackedScene = _pack(n) if n != null and not OLD_WEAPON_DUP and RenderThread.separate else null
		_pre_mutex.lock()
		_pre_out.append([rel, n, ps])
		_pre_now = ""
		_pre_mutex.unlock()

## Main thread: the worker's finished models into the cache (called from load_glb / preload_models / tick).
static func _commit_preloaded() -> void:
	if _pre_task < 0:
		return
	_pre_mutex.lock()
	var items := _pre_out
	_pre_out = []
	_pre_mutex.unlock()
	for it in items:
		if it[1] != null:
			_store(str(it[0]), it[1], it[2] if it.size() > 2 else null)
		else:
			_failed[str(it[0])] = true
	if WorkerThreadPool.is_task_completed(_pre_task):
		FrameProbe.wait_task(_pre_task, "held_weapon")
		_pre_task = -1
		_commit_preloaded_rest()
		# (12-23) a model queued between the worker's last look at the queue and its end: a new worker. Before, the ended
		# task was never cleared while the queue held something, so no model was ever read again
		_pre_mutex.lock()
		var more := not _pre_queue.is_empty()
		_pre_mutex.unlock()
		if more:
			_pre_task = LoaderWatch.add_task(_pre_worker, false, "weapon models")

static func _commit_preloaded_rest() -> void:
	_pre_mutex.lock()
	var items := _pre_out
	_pre_out = []
	_pre_mutex.unlock()
	for it in items:
		if it[1] != null:
			_store(str(it[0]), it[1], it[2] if it.size() > 2 else null)
		else:
			_failed[str(it[0])] = true

## Models the worker could not read (an old pack): load_glb gives null for them without parsing again.
static var _failed: Dictionary = {}

## True when every model of `rels` is parsed (or known missing): load_glb returns at once, no parse on the main
## thread (combat round 5: PlayerWeapons waits for this before drawing a weapon instead of parsing it in the frame).
static func models_ready(rels: Array) -> bool:
	_commit_preloaded()
	for r in rels:
		if not _models.has(r) and not _failed.has(r):
			return false
	if not OLD_GUN_ARM:
		# (12-24) a model just confirmed counts as used now: it was the oldest, and the next one dropped, before its use
		for r in rels:
			if _models.has(r):
				_models_used[r] = Time.get_ticks_msec()
	return true

## (12-24) A ped's gun is never parsed in the frame that arms it (135 ms on the headset: an officer made after the cache
## had dropped the pistol): true while its model is still read on the worker (asked for here, ahead of the queue): the
## caller attaches it when this turns false, or after GUN_LATE_MS, parsed then as before. False outside the game (a test
## without frames). QC_OLD_GUN_ARM=1: as before.
const GUN_LATE_MS := 5000
static var OLD_GUN_ARM := OS.get_environment("QC_OLD_GUN_ARM") == "1"

static func gun_wait(rel: String) -> bool:
	if OLD_GUN_ARM or _no_cache or not FrameProbe.installed or models_ready([rel]):
		return false
	preload_models([rel], true)
	return true

## Main thread, once per frame (PlayerWeapons): commits finished preloads.
static func tick() -> void:
	_commit_preloaded()

## Shutdown: the worker finishes its current model, the rest of the queue is dropped.
static func stop_preload() -> void:
	_pre_mutex.lock()
	_pre_queue.clear()
	_pre_mutex.unlock()
	if _pre_task >= 0:
		FrameProbe.wait_task(_pre_task, "held_weapon")
		_pre_task = -1
		_commit_preloaded_rest()

static func _parse_glb(rel: String) -> Node3D:
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	var path := WEAPONS_DIR.path_join(rel)
	var gp := ProjectSettings.globalize_path(path)
	if doc.append_from_file(path if OS.has_feature("template") or not FileAccess.file_exists(gp) else gp, st) != OK:
		push_warning("HeldWeapon: cannot read %s" % path)
		return null
	GltfImported.use_imported(st, path)   # memory round 5: the imported (VRAM-compressed, mipmapped) textures
	var root := doc.generate_scene(st) as Node3D
	if root != null:
		WeaponMaterials.apply(root, st)   # the game's spec map and parameters (glTF extras "qc_spec")
	return root

## The weapon's default components (AttachPoints Default=true: the clip, the sniper's scope ...): each
## component model's own attach bone (AAP*) placed on the weapon's (WAP*) bone. Orientation: the weapon's frame
## (the component AAP bones sit at their model's origin with no rotation in the files checked).
func _attach_default_components() -> void:
	for c in info.get("components", []):
		if not bool(c.get("default", false)):
			continue
		attach_component(str(c["name"]), str(c.get("attach_bone", "")))

func attach_component(cname: String, wap: String) -> Node3D:
	var ci := WeaponData.component(cname)
	if not ci.has("glb"):
		return null
	var wb := WeaponData.bone(info, wap)
	if wb.is_empty():
		return null
	var n := load_glb(ci["glb"])
	if n == null:
		return null
	var ab := WeaponData.bone(ci, str(ci.get("AttachBone", "")))
	n.name = cname
	n.position = wb["pos"] - (ab.get("pos", Vector3.ZERO) as Vector3)
	model.add_child(n)
	components.append(cname)
	_attached[wap] = [cname, n]
	if parts != null:
		parts.attach(n, wap)   # the magazine follows WAPClip through the reload
	if tint != 0:
		set_tint(tint)
	if str(ci.get("_type", "")) == "CWeaponComponentScopeInfo":
		scope = WeaponScope.new()
		scope.setup(self, n, ci)
		add_child(scope)
	return n

## Puts a component of this weapon on (its AttachPoints entry): whatever sits on the same attach bone comes off
## first (one clip, one muzzle device ...). False when the weapon does not take it or it has no model.
func equip_component(cname: String) -> bool:
	for c in info.get("components", []):
		if str(c["name"]) != cname:
			continue
		var wap := str(c.get("attach_bone", ""))
		if _attached.has(wap):
			if str(_attached[wap][0]) == cname:
				return true
			_detach(wap)
		var ok := attach_component(cname, wap) != null
		_apply_components()
		return ok
	return false

## Takes a component off; the attach bone's default (the standard clip) goes back on.
func remove_component(cname: String) -> void:
	for wap in _attached.keys():
		if str(_attached[wap][0]) == cname:
			_detach(wap)
			for c in info.get("components", []):
				if str(c.get("attach_bone", "")) == wap and bool(c.get("default", false)):
					attach_component(str(c["name"]), wap)
	_apply_components()

func _detach(wap: String) -> void:
	var e: Array = _attached[wap]
	components.erase(e[0])
	if parts != null:
		parts.detach(e[1])
	if is_instance_valid(e[1]):
		(e[1] as Node).queue_free()
	if scope != null and WeaponData.component(str(e[0])).get("_type", "") == "CWeaponComponentScopeInfo":
		scope.queue_free()
		scope = null
	_attached.erase(wap)

func _apply_components() -> void:
	mods = {"clip": -1, "damage": 1.0, "accuracy": 1.0, "suppressed": false, "flash_fx": "", "muzzle": null,
		"hud": {"HudDamage": 0.0, "HudSpeed": 0.0, "HudCapacity": 0.0, "HudAccuracy": 0.0, "HudRange": 0.0}}
	var light_at: Variant = null
	var light_ci: Dictionary = {}
	for wap in _attached:
		var cname := str(_attached[wap][0])
		var node: Node3D = _attached[wap][1]
		var ci := WeaponData.component(cname)
		match str(ci.get("_type", "")):
			"CWeaponComponentClipInfo":
				mods["clip"] = int(ci.get("ClipSize", -1))
			"CWeaponComponentSuppressorInfo":
				mods["suppressed"] = true
				mods["flash_fx"] = str(ci.get("FlashFx", ""))
				var mb := WeaponData.bone(ci, str(ci.get("MuzzleBone", "")))
				if not mb.is_empty():
					mods["muzzle"] = node.position + (mb["pos"] as Vector3)
				else:
					# no MuzzleBone in the model (the pistol's SUPP_02): the far end of its box along the barrel
					# (+X; INFERRED)
					var bb: Array = ci.get("bb", [[0, 0, 0], [0.1, 0, 0]])
					mods["muzzle"] = node.position + Vector3(float(bb[1][0]), 0.0, 0.0)
			"CWeaponComponentFlashLightInfo":
				var fb := WeaponData.bone(ci, str(ci.get("FlashLightBone", "")))
				light_at = node.position + (fb.get("pos", Vector3.ZERO) as Vector3)
				light_ci = ci
		var am: Variant = ci.get("AccuracyModifier")
		if am is Dictionary:
			mods["accuracy"] *= float(am.get("AccuracyModifier", 1.0))
		var dm: Variant = ci.get("DamageModifier")
		if dm is Dictionary:
			mods["damage"] *= float(dm.get("DamageModifier", 1.0))
		if not _is_default(cname):
			for k in mods["hud"]:
				mods["hud"][k] += float(ci.get(k, 0.0))
	if light_at != null:
		if _flashlight == null:
			_flashlight = SpotLight3D.new()
			_flashlight.shadow_enabled = false
			model.add_child(_flashlight)
		var c := int(light_ci.get("MainLightColor", 0xFFFFFFFF))
		_flashlight.light_color = Color8((c >> 16) & 255, (c >> 8) & 255, c & 255)
		_flashlight.light_energy = float(light_ci.get("MainLightIntensity", 1.0)) * FLASHLIGHT_ENERGY_K
		_flashlight.spot_range = float(light_ci.get("MainLightRange", 20.0))
		_flashlight.spot_angle = clampf(float(light_ci.get("MainLightOuterAngle", 20.0)), 1.0, 89.0)
		_flashlight.position = light_at
		_flashlight.basis = Basis(Vector3.UP, -PI * 0.5)   # the light's -Z along the model's barrel (+X)
		_flashlight.visible = flashlight_on
	elif _flashlight != null:
		_flashlight.queue_free()
		_flashlight = null
	if ammo_in_clip > clip_size() and clip_size() > 0:
		ammo_reserve = ammo_reserve + ammo_in_clip - clip_size()
		ammo_in_clip = clip_size()
	if _flash != null:
		_flash.position = muzzle_local()

func _is_default(cname: String) -> bool:
	for c in info.get("components", []):
		if str(c["name"]) == cname:
			return bool(c.get("default", false))
	return false

## The weapon's tint: the palette row its palette shaders read (WeaponMaterials pal_row), on the weapon and its
## components (a clip or a scope takes the weapon's tint).
var tint := 0
func set_tint(row: int) -> void:
	tint = row
	if model == null:
		return
	for mi in model.find_children("*", "MeshInstance3D", true, false):
		var mesh := (mi as MeshInstance3D).mesh
		if mesh != null and mesh.get_surface_count() > 0 and mesh.surface_get_material(0) is ShaderMaterial:
			(mi as MeshInstance3D).set_instance_shader_parameter(&"pal_row", float(row))

func set_flashlight(on: bool) -> void:
	flashlight_on = on
	if _flashlight != null:
		_flashlight.visible = on

func has_flashlight() -> bool:
	return _flashlight != null

## The clip size with the attached clip component (an extended clip), else the weapon's.
func clip_size() -> int:
	var c := int(mods.get("clip", -1))
	return c if c > 0 and c < 100000 else WeaponData.clip_size(info)

## The weapon's data with the components applied (what a shot uses).
func effective_info() -> Dictionary:
	if mods.is_empty() or (float(mods["damage"]) == 1.0 and float(mods["accuracy"]) == 1.0 and not bool(mods["suppressed"])):
		return info
	var e := info.duplicate()
	e["damage"] = float(info.get("damage", 0.0)) * float(mods["damage"])
	e["accuracy_spread"] = float(info.get("accuracy_spread", 0.0)) / maxf(0.01, float(mods["accuracy"]))
	if bool(mods["suppressed"]):
		e["flags"] = (info.get("flags", []) as Array) + ["Silenced"]
	return e

## Muzzle point in this node's frame (a suppressor's own muzzle when one is on).
func muzzle_local() -> Vector3:
	if not model:
		return Vector3(0, 0, -0.2)
	var m: Variant = mods.get("muzzle")
	return model.basis * ((m as Vector3) - _grip) if m is Vector3 else model.basis * (_muzzle - _grip)

func muzzle_global() -> Transform3D:
	return global_transform * Transform3D(Basis(), muzzle_local())

func is_automatic() -> bool:
	return "Automatic" in info.get("flags", [])

func is_two_handed() -> bool:
	return "TwoHanded" in info.get("flags", [])

## Model-space left grip (Gun_GripL) in this node's frame; null without one.
func support_point() -> Variant:
	var b := WeaponData.bone(info, "Gun_GripL")
	if b.is_empty() or model == null:
		return null
	return model.basis * (b["pos"] - _grip)

func can_fire() -> bool:
	return _cooldown <= 0.0 and not reloading and (ammo_in_clip > 0 or clip_size() == 0) \
		and (physical == null or physical.can_fire())

## The attached magazine's node (the default clip or an extended one on WAPClip), or null.
func magazine_node() -> Node3D:
	for wap in PhysicalReload.MAG_BONES:
		if _attached.has(wap) and is_instance_valid(_attached[wap][1]):
			return _attached[wap][1]
	return null

## The attached magazine's component name ("" for none).
func magazine_name() -> String:
	for wap in PhysicalReload.MAG_BONES:
		if _attached.has(wap):
			return str(_attached[wap][0])
	return ""

## The magazine shown in the gun or taken out of it (physical reloading).
func set_magazine_out(out: bool) -> void:
	if parts != null:
		parts.mag_out = out
	var m := magazine_node()
	if m != null:
		m.visible = not out

## Fires one trigger pull's worth of bullets from the muzzle along -Z (BulletsInBatch). Returns false when
## the weapon cannot fire (cooling down, reloading, empty: an empty clip starts the reload).
func fire(exclude: Array = []) -> bool:
	if physical != null and not can_fire():
		# physical reloading: no round in the chamber is the empty trigger's click (once per pull: the cooldown);
		# the hands reload (PhysicalReloadRig)
		if _cooldown <= 0.0 and not reloading and not physical.can_fire():
			WeaponAudio.play_dry(self, info)
			if parts != null:
				parts.dryfire()
			_cooldown = 0.35
		return false
	if not can_fire():
		if ammo_in_clip <= 0 and not reloading and clip_size() > 0:
			start_reload()
			if not reloading and _cooldown <= 0.0:
				# nothing left to load: the empty trigger's click (once per pull: the cooldown)
				WeaponAudio.play_dry(self, info)
				if parts != null:
					parts.dryfire()
				_cooldown = 0.35
		return false
	var t_fire := Time.get_ticks_usec()
	_cooldown = float(info.get("time_between_shots", 0.3))
	if clip_size() > 0:
		ammo_in_clip -= 1
	var lock := clip_size() > 0 and ammo_in_clip <= 0
	if physical != null:
		lock = physical.after_shot()   # (the last round: locked back, a magazine in or not; QC_OLD_SLIDE_LOCK=1: only with one in)
	if parts != null:
		parts.fire(lock)
	var mx := muzzle_global()
	var fwd := -global_basis.z.normalized()
	var ei := effective_info()
	prof("fire.prep", t_fire)
	var spread := deg_to_rad(float(ei.get("accuracy_spread", 0.0)) * (1.0 + _recoil_error))
	if scope != null and scope.sighted():
		# through the scope the shot goes where the reticle is (combat round 6, 10-19 playtest: "bullets don't go
		# where the crosshair aims"): the sniper rifles' AccuracySpread is 5 deg (a 9 m cone at 100 m, doubled by
		# RecoilErrorTime 0); the game's scoped player shots land on the reticle (INFERRED: no spread when scoped).
		# The ray starts at the scope's line, the picture's centre, along the barrel (the scope camera's axis).
		# Combat round 8: the other optics (WeaponScope.Kind) start it on the reticle's line too (a reflex sight: the
		# sighting eye's line along the bore); their spread stays the weapon's
		if scope.kind == WeaponScope.Kind.LENS:
			spread = 0.0
		mx = Transform3D(mx.basis, scope.aim_origin())
	var n := maxi(1, int(info.get("bullets_in_batch", 1)))
	# (missions round 31: the jerry can, FireType VOLUMETRIC_PARTICLE, pours rather than shoots: no rays; its petrol is
	# laid by the script host while the player fires it, natives_fire / PetrolTrail; its FlashFx weap_petrol_can below)
	if str(info.get("fire_type", "")) == "VOLUMETRIC_PARTICLE":
		n = 0
	for i in n:
		# BatchSpread read as radians (0.04 on the pump shotgun: a ~2.3 deg pellet cone; INFERRED unit)
		var cone := spread if n == 1 else float(info.get("batch_spread", 0.0)) + spread
		var dir := _cone(fwd, cone)
		var tp := Time.get_ticks_usec()
		var hit := CombatHits.shoot(self, mx.origin, dir, ei, exclude)
		tp = prof("fire.shoot", tp)
		fired_shot.emit(hit)
		tp = prof("fire.signal", tp)
		_tracer(mx.origin, dir)
		prof("fire.tracer", tp)
	_effects(mx)
	# recoil: accuracy error builds over RecoilErrorTime of continuous fire up to RecoilAccuracyMax
	var per := float(info.get("time_between_shots", 0.3)) / maxf(0.05, float(info.get("recoil_error_time", 1.0)))
	_recoil_error = minf(_recoil_error + per * float(info.get("recoil_accuracy_max", 1.0)), float(info.get("recoil_accuracy_max", 1.0)))
	_kick += deg_to_rad(RECOIL_KICK_DEG * float(info.get("recoil_shake_amplitude", 1.0)))
	var tc := Time.get_ticks_usec()
	ammo_changed.emit()
	prof("fire.ammo_hud", tc)
	if ammo_in_clip <= 0 and clip_size() > 0 and physical == null:
		start_reload()
	return true

## A direction within `angle` (radians, the cone's half angle) of `d`.
func _cone(d: Vector3, angle: float) -> Vector3:
	if angle <= 0.0:
		return d
	var side := d.cross(Vector3.UP if absf(d.y) < 0.95 else Vector3.RIGHT).normalized()
	var up := side.cross(d).normalized()
	var r := angle * sqrt(_rng.randf())
	var a := _rng.randf() * TAU
	return (d + side * tan(r) * cos(a) + up * tan(r) * sin(a)).normalized()

## Reload: ReloadTimeSP when the data gives one, else the first-person reload_aim clip's length at
## AnimReloadRate (converter/weapons.py ReloadClips), else RELOAD_FALLBACK by group (FITTED).
const RELOAD_FALLBACK := {"GROUP_PISTOL": 1.4, "GROUP_SMG": 2.0, "GROUP_RIFLE": 2.3, "GROUP_SHOTGUN": 2.6, "GROUP_MG": 3.5, "GROUP_SNIPER": 2.8}
func start_reload() -> void:
	var clip := clip_size()
	if reloading or clip <= 0 or ammo_in_clip >= clip or ammo_reserve <= 0 or physical != null:
		return   # (physical reloading: the hands reload)
	reloading = true
	var t := float(info.get("reload_time_sp", -1.0))
	if t > 0.0:
		_reload_left = t
	elif WeaponData.reload_seconds(info) > 0.0:
		_reload_left = WeaponData.reload_seconds(info)
	else:
		_reload_left = float(RELOAD_FALLBACK.get(info.get("group", ""), 2.0)) / maxf(0.1, float(info.get("anim_reload_rate", 1.0)))
	if parts != null:
		parts.reload(_reload_left, ammo_in_clip <= 0)
	# the weapon clip's audio events over the reload (the slide-locked clip when the clip ran dry)
	WeaponAudio.play_reload(self, weapon_name, _reload_left, ammo_in_clip <= 0)

static var model_holds := 0   ## (tests, measurement) frames the model's transform was left as it is

func _process(delta: float) -> void:
	_cooldown = maxf(0.0, _cooldown - delta)
	WeaponAudio.burst_tick(self, global_position)
	_recoil_error = maxf(0.0, _recoil_error - float(info.get("recoil_recovery_rate", 1.0)) * delta)
	if reloading:
		_reload_left -= delta
		if _reload_left <= 0.0:
			var clip := clip_size()
			var take := mini(clip - ammo_in_clip, ammo_reserve)
			ammo_in_clip += take
			ammo_reserve -= take
			reloading = false
			ammo_changed.emit()
	if delta > 0.0:
		_vel = (global_position - _last_pos) / delta
	_last_pos = global_position
	_kick = move_toward(_kick, 0.0, RECOIL_RETURN * _kick * delta + 0.001)
	if model:
		var base := Basis(Vector3.UP, PI * 0.5) * grip_turn
		if WeaponParts.OLD_PARTS_HOLD:
			model.rotation.x = 0.0
			model.basis = Basis(Vector3.RIGHT, _kick) * base
			model.position = -(model.basis * _grip)
		else:
			# main-thread round 5 (11-11): the model's place in the hand written when it moves (the recoil's kick, another
			# grip). Node3D takes a write as a change whatever the value and tells the model's whole subtree: three
			# writes a frame for a weapon at rest, in the hand or put away. The same transform: the basis written whole
			# (the rotation.x write before it was overwritten by it), the position from that basis.
			var mb := Basis(Vector3.RIGHT, _kick) * base
			var mt := Transform3D(mb, -(mb * _grip))
			if model.transform != mt:
				model.transform = mt
			else:
				model_holds += 1
	if parts != null:
		parts.trigger_input = trigger_input
		parts.process(delta)
	if _flash_left > 0.0:
		_flash_left -= delta
		if _flash_left <= 0.0:
			_flash.visible = false

## A weapon effect (flash, case, tracer) through the particle manager as a weapon effect (PtfxInstance.weapon_fx:
## emitted in the shot's own frame, CameraShrink as a size scale); `attach`: the effect's frame follows that node
## (the game plays the flash on Gun_Muzzle: it moves with the weapon). Returns the handle (0: not started).
static func start_fx(from: Node, fx_name: String, at: Transform3D, scale := 1.0, attach: Node3D = null) -> int:
	var pm := PtfxManager.of(from)
	var off := attach.global_transform.affine_inverse() * at if attach != null else Transform3D.IDENTITY
	var h := pm.start("core", fx_name, at, scale, false, attach, off)
	var inst: PtfxInstance = pm.instances.get(h)
	if inst != null:
		inst.weapon_fx()
	return h

## A tracer (weapons.meta TracerFx, bullet_tracer) on a share of the shots (FlashFx TracerChance SP: 0.15 rifles,
## 0.2 pistols), the effect's +Y along the bullet (its streak runs along its +Y: the emitter's target domain).
func _tracer(from: Vector3, dir: Vector3) -> void:
	var tfx := str((info.get("fx", {}) as Dictionary).get("TracerFx", ""))
	var ch := float((info.get("flash", {}) as Dictionary).get("tracer_chance_sp", 0.0))
	if tfx == "" or ch <= 0.0 or _rng.randf() >= ch or bool(mods.get("suppressed", false)):
		return
	var up := Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT
	start_fx(self, tfx, Transform3D(Basis.looking_at(dir, up), from))

## The spent case (weapons.meta ShellFxFP, else ShellFx, on Gun_VFX_Eject): the effect's sprite parts (the port's
## smoke) through PtfxManager, its case model through ShellEject. Revolvers / pump actions eject on their own
## animation in the game (INFERRED: here every shot of a weapon with a ShellFx).
var _last_pos := Vector3.ZERO
var _vel := Vector3.ZERO
func _eject() -> void:
	var fx: Dictionary = info.get("fx", {})
	var e := str(fx.get("ShellFxFP", ""))
	if e == "":
		e = str(fx.get("ShellFx", ""))
	if e == "" or model == null:
		return
	var at := WeaponData.fx_xform(model.global_transform, info, "Gun_VFX_Eject")
	start_fx(self, e, at)
	if ShellEject.exists():
		ShellEject.of(self).eject(e, at, _vel, info, model)

func _effects(mx: Transform3D) -> void:
	var fx: Dictionary = info.get("fx", {})
	var fl: Dictionary = info.get("flash", {})
	var name_: String = fx.get("FlashFxFP", "") if fx.get("FlashFxFP", "") != "" else fx.get("FlashFx", "")
	var suppressed := bool(mods.get("suppressed", false))
	if suppressed:
		name_ = str(mods.get("flash_fx", ""))
	if name_ != "":
		# on Gun_Muzzle's own frame (WeaponData.fx_xform: its +X along the barrel). Before: the effect's GTA +Z
		# ran along the barrel and its +Y down, so the flare (shot along the effect's +X) stood across the barrel:
		# the vertical yellow streak of the 10-14 flash pairs, and the petals faced the wrong way
		var mp: Variant = mods.get("muzzle")
		var at := WeaponData.fx_xform(model.global_transform, info, "Gun_Muzzle", mp if mp is Vector3 else null)
		var tf := Time.get_ticks_usec()
		start_fx(self, name_, at, float(fl.get("scale", 1.0)), model)
		prof("fire.flash", tf)
	var te := Time.get_ticks_usec()
	if physical == null or not physical.manual_action():
		_eject()   # (a pump or a bolt worked by the hand ejects its case on the cycle: PhysicalReloadRig)
	prof("fire.eject", te)
	if bool(fl.get("light", false)) and not suppressed:
		var mn: Array = fl.get("rgb_min", [255, 100, 50])
		var mxc: Array = fl.get("rgb_max", mn)
		var k := _rng.randf()
		_flash.light_color = Color(lerpf(mn[0], mxc[0], k) / 255.0, lerpf(mn[1], mxc[1], k) / 255.0, lerpf(mn[2], mxc[2], k) / 255.0)
		var it: Array = fl.get("intensity", [1.0, 2.0])
		var rg: Array = fl.get("range", [2.0, 2.5])
		# FITTED x FLASH_LIGHT_K: at the data's intensity as Godot energy the light 0.3 m from the gun turned the
		# whole first-person rifle orange in our flash frames; the game's rifle stays black (bar combat2_flash_*)
		_flash.light_energy = lerpf(it[0], it[1], k) * FLASH_LIGHT_K
		_flash.omni_range = lerpf(rg[0], rg[1], k)
		_flash.visible = true
		_flash_left = 0.05
	var ta := Time.get_ticks_usec()
	WeaponAudio.play_fire(self, info, mx.origin, suppressed, true)
	ta = prof("fire.audio", ta)
	if not suppressed:
		Wanted.report("CRIME_FIREARM_DISCHARGE", mx.origin)
	prof("fire.wanted", ta)
