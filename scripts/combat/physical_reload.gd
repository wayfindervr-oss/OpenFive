class_name PhysicalReload
extends RefCounted
## Physical reloading (an OPTIONAL MODE, not in GTA V; user-approved 2026-11-05 and ON BY DEFAULT at the user's word:
## FORMATS "Optional modes (not 1:1)" > "Physical reloading"). The VR hands do what the game's reload clip does
## (PhysicalReloadRig: the hands, the models, the sounds). This file is the gun's state and the ammo bookkeeping, kept
## GTA V's: ammo_in_clip stays the game's count of rounds in the gun (the HUD's clip number), the rounds in the magazine
## or tube plus the chambered one, and every round loaded comes out of the weapon's reserve (the CAmmoInfo pool).
## Kinds (kind_of):
##   mag    a separate magazine model on WAPClip (pistols, SMGs, rifles, the assault shotgun's drum, the heavy sniper,
##          the machine guns' box): the release drops it, a fresh one holds ClipSize less a chambered round (a reload
##          still ends at ClipSize), the slide / charging handle chambers. The machine guns ("cover": the reload clip
##          swings the feed cover, the `Breach` bone): a new box needs the cover opened and closed (the belt laid)
##          before the gun fires
##   pump   a tube (pump shotguns: no magazine model, the fire clip runs the fore-end): one shell at a time into the
##          loading port; the fore-end (pumped by the free hand) ejects the fired case and chambers the next shell
##   bolt   a magazine and a bolt (the sniper rifle: its fire clip lifts and draws the bolt): the bolt is worked by the
##          hand after each shot (up, back, forward, down)
##   revolver  a cylinder on a crane (the revolver round: WEAPON_REVOLVER's gun_crane, UseRevolverBehaviour): the crane
##          swings out, the cylinder is emptied (spent cases and any live rounds fall out: the live ones are lost),
##          a speed-loader (the clip component's own model, w_pi_revolver_mag1: the game's reload clip brings it in on
##          WAPClip) fills it, the crane swings shut
## Ammo rules:
##   * a dropped magazine's rounds are lost unless the free hand picks it up again (then load it, or let go: back to
##     the reserve); a magazine or shell let go of in the hand goes back to the pouch (back to the reserve);
##   * cycling the action with a live round chambered ejects that round (round 2: it is lost, as from a real gun);
##   * rounds over ClipSize (a picked-up full magazine plus a chambered round) go back to the reserve.
## Mode: `--no-physical-reload` (the pause row Off) turns it off; captures for the fidelity critics force it off
## (Game.capture_name set) unless `--physical-reload` asks for it. VR only: the desktop proxy keeps the R reload.

const GROUPS := ["GROUP_PISTOL", "GROUP_SMG", "GROUP_RIFLE", "GROUP_SHOTGUN", "GROUP_SNIPER", "GROUP_MG"]
const MAG_BONES := ["WAPClip", "WAP_Clip"]
## a cock bone the fire clip turns this far: a bolt handle lifted (bolt action)
const BOLT_TURN_DEG := 30.0
## the feed cover the reload clip swings this far (the machine guns' `Breach`)
const COVER_TURN_DEG := 45.0
const COVER_BONE := "Breach"
## the revolver's crane (the cylinder's swing-out arm; WEAPON_REVOLVER's reload clip turns it 116 deg)
const CRANE_BONE := "gun_crane"

static var enabled := true
## the per-weapon state of guns put away (weapon name -> {mag_in, chambered, spent, n ...}): drawn again as it was left
static var _saved: Dictionary = {}

## The mode from the launch arguments: on unless `--no-physical-reload`; off in captures (fidelity critics) unless
## `--physical-reload`.
static func init_from_args(args: PackedStringArray, capture_name := "") -> void:
	var on := not "--no-physical-reload" in args
	if capture_name != "" and not "--physical-reload" in args:
		on = false
	set_enabled(on)

## The pause row's live hook (QuestPrefs.apply_live): the rig notices the change on its next frame.
static func set_enabled(on: bool) -> void:
	Engine.set_meta(&"qc_physical_reload", on)   # (the perf log's physical_reload column reads it: no class dependency)
	if on == enabled:
		return
	enabled = on
	print("[weapons] physical reloading %s" % ("on" if on else "off"))

## The weapon takes the physical reload (kind_of is not "").
static func applies(info: Dictionary) -> bool:
	return kind_of(info) != ""

## "mag", "pump", "bolt" or "" (the game's reload: revolvers, the minigun, launchers, anything else).
static func kind_of(info: Dictionary) -> String:
	if str(info.get("group", "")) not in GROUPS or WeaponData.clip_size(info) <= 0:
		return ""
	var bones: Dictionary = info.get("bones", {})
	var parts: Dictionary = info.get("parts", {})
	if "UseRevolverBehaviour" in info.get("flags", []) or bones.has(CRANE_BONE) or bones.has("Gun_Drum"):
		# a revolver: its crane swings in the reload clip, and a speed-loader model to load it
		if not magazine_component(info).is_empty() and _turns(parts.get("reload", {}), [CRANE_BONE], COVER_TURN_DEG):
			return "revolver"
		return ""
	if not magazine_component(info).is_empty():
		return "bolt" if _turns(parts.get("fire", {}), ["Gun_Cock1", "Gun_Cock2"], BOLT_TURN_DEG) else "mag"
	if str(info.get("group", "")) == "GROUP_SHOTGUN" and _moves(parts.get("fire", {}), "Gun_Cock1") \
			and (info.get("bones", {}) as Dictionary).has("Gun_Shell"):
		return "pump"
	return ""

## The machine guns' feed cover: the reload clip swings `Breach`.
static func has_cover(info: Dictionary) -> bool:
	return _turns((info.get("parts", {}) as Dictionary).get("reload", {}), [COVER_BONE], COVER_TURN_DEG)

static func _turns(clip: Dictionary, bones: Array, deg: float) -> bool:
	for b in bones:
		var tr: Dictionary = (clip.get("bones", {}) as Dictionary).get(b, {})
		var a: Array = tr.get("rot", [])
		if a.size() < 8:
			continue
		var q0 := Quaternion(a[0], a[1], a[2], a[3]).normalized()
		for i in range(4, a.size() - 3, 4):
			if Quaternion(a[i], a[i + 1], a[i + 2], a[i + 3]).normalized().angle_to(q0) > deg_to_rad(deg):
				return true
	return false

static func _moves(clip: Dictionary, bone: String) -> bool:
	var a: Array = ((clip.get("bones", {}) as Dictionary).get(bone, {}) as Dictionary).get("pos", [])
	for i in range(3, a.size() - 2, 3):
		if Vector3(a[i], a[i + 1], a[i + 2]).distance_to(Vector3(a[0], a[1], a[2])) > 0.02:
			return true
	return false

## The default clip component with a model (its weapons.json record + "name"), or {}.
static func magazine_component(info: Dictionary) -> Dictionary:
	for c in info.get("components", []):
		if not bool(c.get("default", false)) or str(c.get("attach_bone", "")) not in MAG_BONES:
			continue
		var ci := WeaponData.component(str(c["name"]))
		if str(ci.get("_type", "")) == "CWeaponComponentClipInfo" and ci.has("glb"):
			var out := ci.duplicate()
			out["name"] = str(c["name"])
			return out
	return {}

# ---------------------------------------------------------------------------------------------------------------
# the gun's state

## The gun: anything with ammo_in_clip, ammo_reserve, clip_size(), reserve_max() (HeldWeapon).
var gun: Object
var weapon := ""
var kind := "mag"
var cover := false          ## a feed cover (the machine guns)
var mag_in := true          ## (a pump's tube is always in)
var chambered := true
var spent := false          ## a fired case in the chamber (pump / bolt: out on the next cycle)
var bolt_open := false      ## the bolt is not closed down (bolt action: no shot)
var belt_ready := true      ## the belt is laid (a new box needs the feed cover opened and closed)
var cover_open := false     ## the feed cover is up (no shot)
var crane_open := false     ## the revolver's cylinder is swung out (no shot)
var spent_count := 0        ## the revolver's fired cases still in the cylinder

static func create(g: Object, weapon_name: String, kind_ := "mag", cover_ := false) -> PhysicalReload:
	var p := PhysicalReload.new()
	p.gun = g
	p.weapon = weapon_name
	p.kind = kind_
	p.cover = cover_
	var n := int(g.get("ammo_in_clip"))
	var s: Dictionary = _saved.get(weapon_name, {})
	if int(s.get("n", -1)) != n:
		s = {}   # (the count changed while the gun was away: a refill, a cheat; drawn loaded as the game would)
	p.mag_in = bool(s.get("mag_in", true)) or kind_ == "pump"
	p.chambered = bool(s.get("chambered", n > 0))
	p.spent = bool(s.get("spent", false))
	p.belt_ready = bool(s.get("belt_ready", true))
	p.spent_count = int(s.get("spent_count", 0))
	if kind_ == "revolver":
		p.mag_in = n > 0 or p.spent_count > 0
		p.chambered = n > 0
		return p
	if not p.mag_in and n > 1:
		p.mag_in = true
	if n <= 0:
		p.chambered = false
	elif not p.mag_in:
		p.chambered = true   # (n == 1: the chambered round alone)
	if p.chambered:
		p.spent = false
	return p

## Remembers the state for the next draw (the weapon put away; a bolt left open is closed by putting it away).
func save() -> void:
	_saved[weapon] = {"mag_in": mag_in, "chambered": chambered, "spent": spent, "belt_ready": belt_ready, "n": _n(),
		"spent_count": spent_count}

static func forget_all() -> void:
	_saved.clear()

func _n() -> int:
	return int(gun.get("ammo_in_clip"))

func _set_n(v: int) -> void:
	gun.set("ammo_in_clip", v)

func _reserve() -> int:
	return int(gun.get("ammo_reserve"))

func _set_reserve(v: int) -> void:
	gun.set("ammo_reserve", v)

func _clip() -> int:
	return int(gun.call("clip_size"))

## The 11-07 evening playtest: the last round fired with the magazine out (dropped, the round in the chamber fired) locks
## the slide back too, as an emptied magazine's follower does (INFERRED: GTA V has no magazine-out shot). Then a new
## magazine and the slide release (the reload button with a loaded magazine in a locked gun) or a rack chambers a round.
## QC_OLD_SLIDE_LOCK=1: locked only by an emptied magazine in the gun (before).
static func slide_lock_any() -> bool:
	return OS.get_environment("QC_OLD_SLIDE_LOCK") != "1"

## Rounds in the inserted magazine or the tube (0 with none).
func mag_rounds() -> int:
	return maxi(0, _n() - (1 if chambered else 0)) if mag_in else 0

func can_fire() -> bool:
	if kind == "revolver":
		return _n() > 0 and not crane_open
	return chambered and _n() > 0 and belt_ready and not bolt_open and not cover_open

## The action does not cycle itself: the hand works it after every shot (pump, bolt), which also ejects the case.
func manual_action() -> bool:
	return kind == "pump" or kind == "bolt" or kind == "revolver"   # (a revolver keeps its cases in the cylinder)

## After a shot (HeldWeapon.fire, ammo_in_clip already one less): a self-loading gun brings the next round up; a pump
## or a bolt keeps the fired case in until the hand cycles it. True when the slide locks back (a magazine in and
## empty: its follower holds it).
func after_shot() -> bool:
	if kind == "revolver":
		spent_count += 1
		chambered = _n() > 0
		return false
	if manual_action():
		chambered = false
		spent = true
		return false
	chambered = mag_in and _n() > 0
	if kind == "mag" and slide_lock_any():
		return _n() <= 0   # nothing left to feed, a magazine in or not: the slide stays back
	return mag_in and _n() <= 0

## The magazine release: the magazine leaves the gun with its rounds (returned; -1: no magazine in, or a tube).
func release() -> int:
	if not mag_in or kind == "pump" or kind == "revolver":
		return -1
	var r := mag_rounds()
	mag_in = false
	_set_n(1 if chambered else 0)
	return r

## A fresh magazine from the pouch: its rounds taken out of the reserve now (0: nothing left to load).
func take_fresh() -> int:
	if kind == "revolver" and not cylinder_empty():
		return 0   # (the cylinder is emptied first)
	var n := mini(_reserve(), _clip() - (1 if chambered and kind != "revolver" else 0))
	if n <= 0:
		return 0
	_set_reserve(_reserve() - n)
	return n

## One shell from the pouch for the tube (1, else 0: the tube full or no reserve).
func take_shell() -> int:
	if kind != "pump" or _reserve() <= 0 or _n() >= _clip():
		return 0
	_set_reserve(_reserve() - 1)
	return 1

## A shell pushed into the loading port (false: the tube is full).
func load_shell() -> bool:
	if kind != "pump" or _n() >= _clip():
		return false
	_set_n(_n() + 1)
	return true

## A magazine or a shell in the hand let go of: its rounds back to the reserve (capped at the most it holds).
func to_pouch(rounds: int) -> void:
	if rounds > 0:
		_set_reserve(_reserve() + rounds)

## A magazine pushed into the magwell (false: one is already in). Rounds over ClipSize (a picked-up magazine and a
## chambered round) go back to the reserve. A machine gun's new box needs its belt laid (the cover opened and closed).
func insert(rounds: int) -> bool:
	if kind == "revolver":
		if not crane_open or not cylinder_empty():
			return false
		mag_in = true
		var over_r := maxi(0, rounds - _clip())
		_set_n(rounds - over_r)
		to_pouch(over_r)
		chambered = _n() > 0
		return true
	if mag_in or kind == "pump":
		return false
	mag_in = true
	var total := _n() + maxi(0, rounds)
	var over := maxi(0, total - _clip())
	_set_n(total - over)
	to_pouch(over)
	if cover:
		belt_ready = false
	return true

## The revolver's cylinder holds nothing (no round, no case): a speed-loader can go in.
func cylinder_empty() -> bool:
	return _n() <= 0 and spent_count <= 0

## The revolver's cylinder emptied (the crane out, the muzzle up): {"spent": cases, "live": rounds} fell out; the
## live rounds are lost (as round 2's thrown-out round). {} when the crane is shut or the cylinder empty.
func dump() -> Dictionary:
	if kind != "revolver" or not crane_open or cylinder_empty():
		return {}
	var out := {"spent": spent_count, "live": _n()}
	spent_count = 0
	_set_n(0)
	mag_in = false
	chambered = false
	return out

## The feed cover opened and closed again: the belt of the box in is laid.
func cover_cycled() -> void:
	if mag_in:
		belt_ready = true

## The action worked once (the slide / charging handle back and home, the pump's fore-end back and forward, the bolt
## up-back-forward-down): what was in the chamber comes out, the next round goes up. Returns {"ejected": "spent" (a
## fired case), "live" (a round: lost) or "", "chambered": a round went up, "lock": the slide stays back (an empty
## magazine in: its follower catches it)}.
func cycle() -> Dictionary:
	var out := {"ejected": "", "chambered": false, "lock": false}
	if spent:
		out["ejected"] = "spent"
		spent = false
	elif chambered:
		out["ejected"] = "live"
		chambered = false
		_set_n(_n() - 1)
	if mag_in and _n() > 0 and belt_ready:
		chambered = true
		out["chambered"] = true
	elif mag_in and kind == "mag":
		out["lock"] = true
	return out

## (round 1's name for the slide / charging handle cycle)
func rack() -> Dictionary:
	return cycle()

# ---------------------------------------------------------------------------------------------------------------
# the slide / charging handle in the hand

## One grab of the slide or charging handle by the free hand. pull: metres the hand moved back along the action from
## where it took hold. A slide locked back is already at its rear: pulling it LOCKED_ARM_M further and letting go
## (or riding it forward) sends it home. Otherwise it has to go back to ARM_K of its travel first.
class SlideGrab:
	const ARM_K := 0.85
	const RETURN_K := 0.25
	const LOCKED_ARM_M := 0.008
	var travel := 0.05
	var from_locked := false
	var armed := false
	var k := 0.0           ## the action's position (0 home .. 1 fully back), what the bones show
	var done := false

	func _init(travel_m: float, locked: bool) -> void:
		travel = maxf(0.01, travel_m)
		from_locked = locked
		k = 1.0 if locked else 0.0

	## The hand's pull this frame; returns "back" the frame the action reaches its rear (the cock sound), "forward"
	## when it goes home after that (ridden forward), else "".
	func update(pull: float) -> String:
		if done:
			return ""
		if from_locked:
			k = 1.0
			if not armed and pull >= LOCKED_ARM_M:
				armed = true
				return "back"
			return ""
		k = clampf(pull / travel, 0.0, 1.0)
		if not armed and k >= ARM_K:
			armed = true
			return "back"
		if armed and k <= RETURN_K:
			done = true
			k = 0.0
			return "forward"
		return ""

	## Let go: "forward" if the action was taken back (it springs home), else "" (it slides back to where it was).
	func release() -> String:
		if done:
			return ""
		done = true
		k = 0.0 if (armed or not from_locked) else 1.0
		return "forward" if armed else ""

# ---------------------------------------------------------------------------------------------------------------
# the game's own reload sounds, by role

## The reload sounds a weapon's reload clip plays, picked by role from the clip's own data (no names exist: the
## sounds are hashes). Roles (sound hashes, "" for none): clip_out, clip_in, cock_back, cock_fwd, shell_in, bolt_open,
## bolt_close, cover_open, cover_close, belt.
##   rec     weapon_audio.json reloads[weapon]: {"duration", "events": [[phase, hash]], "empty": [[phase, hash]]}
##   parts   weapons.json parts (the w_ clips' moving-bone tracks: "reload" with WAPClip / Gun_Cock1 / Breach ...)
##   sounds  weapon_sounds.json (the sound graph: a handling rustle is an EnvelopeSound over a LoopingSound)
## Handling sounds (the rustles, and any sound the clip plays twice: the hand on the weapon at both ends) are left
## out, except for the bolt (the sniper rifle's clip plays one bolt sound at its opening and its closing).
##   clip_out     the sound nearest the moment the magazine leaves the well (WAPClip > 1 cm from its seat)
##   clip_in      the last sound after that while the magazine is still more than 2 cm from its seat, else the next one
##   cock_*       the sounds only the empty reload plays (pistols: the slide's lock, then its release); else those
##                nearest the moments Gun_Cock1 passes half its travel back and forward (the charging handles, a
##                pump's fore-end), else the last remaining one (magazine guns)
##   bolt_*       a bolt clip (Gun_Cock1 turned): the sounds nearest the moments it passes half its turn up and down
##   cover_*      the machine guns' feed cover (Breach turned): the sounds nearest half its swing open and shut;
##                belt: the one sound left between them (the belt laid)
##   shell_in     a tube (no magazine track, Gun_Shell moving): the first sound left (the shell pushed in)
##   crane_*      a revolver (gun_crane turned): the sounds nearest half its swing out and back; with it, clip_out is
##                the cylinder emptied (WAPClip leaving: the rounds out) and clip_in the speed-loader in
static func sound_roles(rec: Dictionary, parts: Dictionary, sounds: Dictionary) -> Dictionary:
	var out := {"clip_out": "", "clip_in": "", "cock_back": "", "cock_fwd": "", "shell_in": "", "bolt_open": "",
		"bolt_close": "", "cover_open": "", "cover_close": "", "belt": "", "crane_open": "", "crane_close": ""}
	var dur := float(rec.get("duration", 0.0))
	var evs: Array = rec.get("events", [])
	var count := {}
	for ev in evs:
		count[str(ev[1])] = int(count.get(str(ev[1]), 0)) + 1
	var mech: Array = []   # [t s, hash]: the mechanism's sounds, each once
	var any: Array = []    # [t s, hash]: every non-rustle sound (repeats kept)
	for ev in evs:
		var h := str(ev[1])
		if is_handling(sounds, h):
			continue
		any.append([float(ev[0]) * dur, h])
		if int(count[h]) == 1:
			mech.append([float(ev[0]) * dur, h])
	if any.is_empty():
		return out
	var rl: Dictionary = parts.get("reload", {})
	var fps := maxf(1.0, float(rl.get("fps", 30.0)))
	var used: Array = []   # hashes taken
	var mag := _track(rl, MAG_BONES)
	if not mag.is_empty() and not mech.is_empty():
		var leave := -1.0
		for i in mag.size():
			if mag[i].distance_to(mag[0]) > 0.01:
				leave = i / fps
				break
		var io := _nearest(mech, leave) if leave >= 0.0 else 0
		out["clip_out"] = mech[io][1]
		var ii := -1
		for i in range(io + 1, mech.size()):
			var f := mini(roundi(float(mech[i][0]) * fps), mag.size() - 1)
			if mag[f].distance_to(mag[0]) > 0.02:
				ii = i
		if ii < 0 and io + 1 < mech.size():
			ii = io + 1
		if ii >= 0:
			out["clip_in"] = mech[ii][1]
		used.append(out["clip_out"])
		used.append(out["clip_in"])
	# the bolt: one sound may open and close it
	var bt := _turn_times(rl, "Gun_Cock1", fps)
	if bt.x >= 0.0 and _turns(parts.get("fire", {}), ["Gun_Cock1"], BOLT_TURN_DEG):
		var cand := _without(any, used)
		if not cand.is_empty():
			out["bolt_open"] = cand[_nearest(cand, bt.x)][1]
			out["bolt_close"] = cand[_nearest(cand, bt.y)][1]
			used.append(out["bolt_open"])
			used.append(out["bolt_close"])
	# the revolver's crane: the sounds nearest half its swing out and back (the cylinder's latch and its closing)
	var rt := _turn_times(rl, CRANE_BONE, fps)
	if rt.x >= 0.0:
		var cand := _without(mech, used)
		if not cand.is_empty():
			out["crane_open"] = cand[_nearest(cand, rt.x)][1]
			used.append(out["crane_open"])
			cand = _without(mech, used)
			if not cand.is_empty():
				out["crane_close"] = cand[_nearest(cand, rt.y)][1]
				used.append(out["crane_close"])
		return out
	var normal := {}
	for ev in evs:
		normal[str(ev[1])] = true
	var only_empty: Array = []
	for ev in rec.get("empty", []):
		var h := str(ev[1])
		if not normal.has(h) and not is_handling(sounds, h) and not only_empty.has(h):
			only_empty.append(h)
	if not only_empty.is_empty():
		out["cock_back"] = only_empty[0]
		out["cock_fwd"] = only_empty[-1] if only_empty.size() > 1 else ""
		return out
	# the feed cover
	var ct := _turn_times(rl, COVER_BONE, fps)
	if ct.x >= 0.0:
		var cand := _without(mech, used)
		if not cand.is_empty():
			out["cover_open"] = cand[_nearest(cand, ct.x)][1]
			used.append(out["cover_open"])
			cand = _without(mech, used)
			if not cand.is_empty():
				out["cover_close"] = cand[_nearest(cand, ct.y)][1]
				used.append(out["cover_close"])
	var rest := _without(mech, used)
	if rest.is_empty():
		return out
	var ck := _track(rl, ["Gun_Cock1"])
	var done := false
	if not ck.is_empty():
		var mx := 0.0
		for v in ck:
			mx = maxf(mx, v.distance_to(ck[0]))
		if mx > 0.01:
			var rise := -1.0
			var drop := -1.0
			for i in ck.size():
				if ck[i].distance_to(ck[0]) > mx * 0.5:
					if rise < 0.0:
						rise = i / fps
					drop = i / fps
			var b: String = rest[_nearest(rest, rise)][1]
			var f: String = rest[_nearest(rest, drop)][1]
			out["cock_back"] = b
			out["cock_fwd"] = f if f != b else ""
			used.append(b)
			used.append(f)
			done = true
	if not done and mag.size() > 0 and out["bolt_open"] == "":
		out["cock_back"] = rest[-1][1]
		used.append(out["cock_back"])
	rest = _without(mech, used)
	if not rest.is_empty():
		if mag.is_empty() and _track(rl, ["Gun_Shell"]).size() > 0:
			out["shell_in"] = rest[0][1]
		elif out["cover_open"] != "":
			out["belt"] = rest[0][1]
	return out

## When a bone's turn first passes half its largest turn and when it last does (s), (-1, -1) when it turns < 20 deg.
static func _turn_times(clip: Dictionary, bone: String, fps: float) -> Vector2:
	var a: Array = ((clip.get("bones", {}) as Dictionary).get(bone, {}) as Dictionary).get("rot", [])
	if a.size() < 8:
		return Vector2(-1, -1)
	var q0 := Quaternion(a[0], a[1], a[2], a[3]).normalized()
	var ang: Array = []
	var mx := 0.0
	for i in range(0, a.size() - 3, 4):
		var d := Quaternion(a[i], a[i + 1], a[i + 2], a[i + 3]).normalized().angle_to(q0)
		ang.append(d)
		mx = maxf(mx, d)
	if mx < deg_to_rad(20.0):
		return Vector2(-1, -1)
	var rise := -1.0
	var drop := -1.0
	for i in ang.size():
		if float(ang[i]) > mx * 0.5:
			if rise < 0.0:
				rise = i / fps
			drop = i / fps
	return Vector2(rise, drop)

static func _without(list: Array, hashes: Array) -> Array:
	var out: Array = []
	for e in list:
		if not hashes.has(e[1]):
			out.append(e)
	return out

## A handling rustle (an EnvelopeSound whose first child is a LoopingSound: the cloth / grip loops of the reloads).
static func is_handling(sounds: Dictionary, h: String) -> bool:
	var s: Variant = sounds.get(h)
	if not (s is Dictionary) or str((s as Dictionary).get("type", "")) != "EnvelopeSound":
		return false
	var ch: Array = (s as Dictionary).get("children", [])
	if ch.is_empty():
		return false
	var c: Variant = ch[0]
	var key: String = c if c is String else "%08x" % int(c)
	var cs: Variant = sounds.get(key)
	return cs is Dictionary and str((cs as Dictionary).get("type", "")) == "LoopingSound"

static func _track(clip: Dictionary, names: Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	var bones: Dictionary = clip.get("bones", {})
	for n in names:
		var tr: Dictionary = bones.get(n, {})
		if tr.has("pos"):
			var a: Array = tr["pos"]
			for i in range(0, a.size() - 2, 3):
				out.append(Vector3(a[i], a[i + 1], a[i + 2]))
			return out
	return out

static func _nearest(list: Array, t: float) -> int:
	var best := 0
	for i in list.size():
		if absf(float(list[i][0]) - t) < absf(float(list[best][0]) - t):
			best = i
	return best

# ---------------------------------------------------------------------------------------------------------------
# the bolt in the hand (bolt action)

## The bolt's four strokes in the weapon's own fire clip (it cycles the bolt after the shot): [t_start (the handle
## starts up), t_open (up), t_back (drawn back), t_fwd (home again), t_closed (down)] in s, or [] without a bolt.
## Gun_Cock1 is the handle (turned), Gun_Cock2 the bolt (drawn back).
static func bolt_times(fire: Dictionary) -> Array:
	var bones: Dictionary = fire.get("bones", {})
	var ra: Array = (bones.get("Gun_Cock1", {}) as Dictionary).get("rot", [])
	var pa: Array = (bones.get("Gun_Cock2", {}) as Dictionary).get("pos", [])
	if ra.size() < 8 or pa.size() < 6:
		return []
	var fps := maxf(1.0, float(fire.get("fps", 30.0)))
	var q0 := Quaternion(ra[0], ra[1], ra[2], ra[3]).normalized()
	var ang: Array = []
	for i in range(0, ra.size() - 3, 4):
		ang.append(Quaternion(ra[i], ra[i + 1], ra[i + 2], ra[i + 3]).normalized().angle_to(q0))
	var p0 := Vector3(pa[0], pa[1], pa[2])
	var dist: Array = []
	for i in range(0, pa.size() - 2, 3):
		dist.append(Vector3(pa[i], pa[i + 1], pa[i + 2]).distance_to(p0))
	var am: float = ang.max()
	var dm: float = dist.max()
	if am < deg_to_rad(BOLT_TURN_DEG) or dm < 0.01:
		return []
	var n := mini(ang.size(), dist.size())
	var f_open := -1
	for i in n:
		if float(ang[i]) >= am * 0.95:
			f_open = i
			break
	if f_open < 0:
		return []
	var f_start := 0
	for i in range(f_open, -1, -1):
		if float(ang[i]) <= am * 0.05:
			f_start = i
			break
	var f_back := f_open
	for i in range(f_open, n):
		if float(dist[i]) >= dm * 0.95:
			f_back = i
			break
	var f_fwd := f_back
	for i in range(f_back, n):
		if float(dist[i]) <= dm * 0.05:
			f_fwd = i
			break
	var f_closed := f_fwd
	for i in range(f_fwd, n):
		if float(ang[i]) <= am * 0.05:
			f_closed = i
			break
	return [f_start / fps, f_open / fps, f_back / fps, f_fwd / fps, f_closed / fps]

## One bolt cycle worked by the hand: up (the hand lifts the handle LIFT_M), back (draws it the bolt's travel), forward
## (pushes it home), down (presses it LIFT_M down). progress 0..4 maps onto the fire clip's own strokes (clip_time);
## let go part-way the bolt stays where it is (rebase on the next grab). Events: "open", "back" (the case out),
## "forward" (a round up), "closed".
class BoltGrab:
	const LIFT_M := 0.03
	var times: Array = []
	var travel := 0.08
	var stage := 0
	var progress := 0.0
	var done := false
	var _lift_base := 0.0
	var _pull_base := 0.0

	func _init(times_: Array, travel_m: float) -> void:
		times = times_
		travel = maxf(0.02, travel_m)

	func is_open() -> bool:
		return progress > 0.02 and not done

	## A new hold of the handle where the hand is now (lift / pull measured from anywhere): the bolt does not jump.
	func rebase(lift: float, pull: float) -> void:
		var f := progress - stage
		match stage:
			0:
				_lift_base = lift - f * LIFT_M
			1:
				_pull_base = pull - f * travel
			2:
				_pull_base = pull - (1.0 - f) * travel
			3:
				_lift_base = lift + f * LIFT_M

	func update(lift: float, pull: float) -> String:
		if done:
			return ""
		match stage:
			0:
				progress = clampf((lift - _lift_base) / LIFT_M, 0.0, 1.0)
				if progress >= 1.0:
					stage = 1
					_pull_base = pull
					return "open"
			1:
				progress = 1.0 + clampf((pull - _pull_base) / travel, 0.0, 1.0)
				if progress >= 1.9:
					stage = 2
					return "back"
			2:
				progress = 2.0 + clampf(1.0 - (pull - _pull_base) / travel, 0.0, 1.0)
				if progress >= 2.9:
					stage = 3
					_lift_base = lift
					return "forward"
			3:
				progress = 3.0 + clampf((_lift_base - lift) / LIFT_M, 0.0, 1.0)
				if progress >= 3.95:
					progress = 4.0
					done = true
					return "closed"
		return ""

	## The fire clip's time for the bolt's progress (the bones posed from it).
	func clip_time() -> float:
		if times.size() < 5:
			return 0.0
		var i := clampi(int(floor(progress)), 0, 3)
		return lerpf(float(times[i]), float(times[i + 1]), clampf(progress - i, 0.0, 1.0))
