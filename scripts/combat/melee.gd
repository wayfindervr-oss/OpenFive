class_name Melee
extends Node
## Melee (combat f): fists and the melee weapons with the game's action data (converter/melee_data.py ->
## gamedata/weapons/melee.json: results.meta, damages.meta, the weapons' MeleeClipSetHash).
##   VR (forced: the game picks strikes from the pad and plays them on the player's body; here the player's own
##   hands strike): a hand -- the held melee weapon's far end, or the fist when unarmed (both hands) -- moving at
##   STRIKE_MS or faster through a ped's capsule lands a strike; one per hand per COOLDOWN_S
##   desktop: left mouse strikes straight ahead (DESKTOP_REACH_M)
##   the strike is the game's result for the weapon's melee clip set: AR_forward_short[_knife|_bat|_small_wpn],
##   AR_running[...] while the player runs (RUN_MS); its DamageAndReaction gives the damage
##   (OnHitDamageAmountMin..Max: fists DAR_heavy_cardinal 20, knife / bat / small weapons 75)
##   the struck ped plays the matching hit reaction result (AR_hitby_<strike>, else AR_hitby_forward_short:
##   hit_heavy_punch_a) then reacts as to damage (PedReactions); the impact sound is the result's Sound
##   (dat151 MELEE_COMBAT_*, slot MELEE_IMPACT_SLOT: INFERRED); crimes: HIT / STAB (knife) / KILL, PED or COP
## STRIKE_MS, RUN_MS, COOLDOWN_S, the reach and the sound slot are INFERRED (FORMATS "Melee").

const STRIKE_MS := 2.2
const RUN_MS := 4.0
const COOLDOWN_S := 0.35
const DESKTOP_REACH_M := 1.6
const MELEE_IMPACT_SLOT := 2
const SUFFIX := {"melee@unarmed@streamed_core": "", "melee@knife@streamed_core": "_knife",
	"melee@large_wpn@streamed_core": "_bat", "melee@small_wpn@streamed_core": "_small_wpn"}

var weapons: PlayerWeapons
var stats := {"strikes": 0, "hits": 0}
var _prev: Dictionary = {}       ## hand -> previous strike point
var _cool: Dictionary = {}       ## hand -> cooldown left
var _player_prev := Vector3.INF
var _player_v := 0.0

static func exists() -> bool:
	return CombatClips.exists()

static func is_melee(weapon: String) -> bool:
	return weapon == WeaponData.UNARMED or str(WeaponData.get_info(weapon).get("group", "")) == "GROUP_MELEE"

## The game's strike result for a weapon (running or standing), with its damage.
static func strike_result(weapon: String, running: bool) -> Dictionary:
	var d := CombatClips.doc()
	var cs := str((d.get("weapon_clip_sets", {}) as Dictionary).get(weapon, "melee@unarmed@streamed_core"))
	var suf := str(SUFFIX.get(cs, ""))
	var results: Dictionary = d.get("results", {})
	var name := ("AR_running" if running else "AR_forward_short") + suf
	if not results.has(name):
		name = "AR_forward_short" + suf
	var r: Dictionary = results.get(name, {})
	var dmg: Dictionary = (d.get("damages", {}) as Dictionary).get(str(r.get("DamageAndReaction", "")), {})
	return {"name": name, "result": r, "damage": lerpf(float(dmg.get("min", 0.0)), float(dmg.get("max", 0.0)), randf()),
		"attrs": dmg.get("attrs", [])}

static func hit_reaction(strike: String) -> Dictionary:
	var results: Dictionary = CombatClips.doc().get("results", {})
	var n := "AR_hitby_" + strike.trim_prefix("AR_")
	return results.get(n, results.get("AR_hitby_forward_short", {}))

func _process(delta: float) -> void:
	if weapons == null or weapons.player == null:
		return
	var pp := weapons.player.global_position
	if _player_prev != Vector3.INF and delta > 0.0:
		_player_v = lerpf(_player_v, Vector3(pp.x - _player_prev.x, 0, pp.z - _player_prev.z).length() / delta, clampf(delta * 8.0, 0.0, 1.0))
	_player_prev = pp
	var w := weapons.held.weapon_name if weapons.held != null else WeaponData.UNARMED
	if not is_melee(w) or weapons._seated():
		_prev.clear()
		return
	for k in _cool.keys():
		_cool[k] = float(_cool[k]) - delta
	if not Game.is_xr:
		return
	var rh = weapons.player.get("right_hand")
	var lh = weapons.player.get("left_hand")
	# (a hand holding a prop strikes with the prop: HandPickup; its last point is forgotten, no strike on letting go)
	var busy_r := bool(Engine.get_meta(&"qc_hand_busy_right", false))
	var busy_l := bool(Engine.get_meta(&"qc_hand_busy_left", false))
	if busy_r:
		_prev.erase("r")
	if busy_l:
		_prev.erase("l")
	if rh is XRController3D and not busy_r:
		_hand("r", _strike_point(rh as XRController3D, true), delta, w, rh)
	if lh is XRController3D and w == WeaponData.UNARMED and not busy_l:
		_hand("l", (lh as XRController3D).global_position, delta, w, lh)

## The striking point: the held weapon's far end along its barrel axis (its box), else the fist.
func _strike_point(c: XRController3D, right: bool) -> Vector3:
	var h := weapons.held
	if right and h != null and h.model != null:
		# the box's far end along its longest axis (exported in GTA axes x, y, z -> Godot x, z, -y): the melee
		# models run along their z (the blade / the club's head up from the handle), the guns along x
		var bb: Array = h.info.get("bb", [[0, 0, 0], [0.3, 0, 0]])
		var lo := Vector3(float(bb[0][0]), float(bb[0][2]), -float(bb[1][1]))
		var hi := Vector3(float(bb[1][0]), float(bb[1][2]), -float(bb[0][1]))
		var ext := hi - lo
		var far := Vector3(hi.x, 0.0, 0.0)
		if ext.y >= ext.x and ext.y >= ext.z:
			far = Vector3(0.0, hi.y, 0.0)
		elif ext.z > ext.x:
			far = Vector3(0.0, 0.0, lo.z)
		return h.model.global_transform * far
	return c.global_position

func _hand(key: String, p: Vector3, delta: float, w: String, ctrl: Variant) -> void:
	var prev: Variant = _prev.get(key)
	_prev[key] = p
	if not (prev is Vector3) or delta <= 0.0 or float(_cool.get(key, 0.0)) > 0.0:
		return
	var seg := p - (prev as Vector3)
	if seg.length() / delta < STRIKE_MS:
		return
	var ped := _ped_on(prev as Vector3, p)
	if ped != null:
		_cool[key] = COOLDOWN_S
		strike(w, ped, p, seg.normalized())
		if ctrl is XRController3D:
			(ctrl as XRController3D).trigger_haptic_pulse("haptic", 0.0, 0.8, 0.08, 0.0)

## The nearest ped whose capsule the segment a..b enters.
func _ped_on(a: Vector3, b: Vector3) -> Node3D:
	var d := b - a
	var seg_len := d.length()
	if seg_len < 1e-4:
		return null
	d /= seg_len
	var best: Node3D = null
	var bt := INF
	for p in CombatHits._peds(get_tree()):
		if not is_instance_valid(p) or not (p as Node3D).visible or (p as Node).get_meta("qc_dead", false):
			continue
		var t := CombatHits._ray_capsule(a, d, (p as Node3D).global_position, CombatHits.PED_RADIUS, CombatHits.PED_HEIGHT)
		if t >= 0.0 and t <= seg_len + 0.05 and t < bt:
			bt = t
			best = p
	return best

## A desktop strike: straight ahead from the camera.
func strike_ahead() -> bool:
	var cam := get_viewport().get_camera_3d()
	if cam == null or float(_cool.get("d", 0.0)) > 0.0:
		return false
	var a := cam.global_position
	var b := a - cam.global_basis.z * DESKTOP_REACH_M + Vector3.DOWN * 0.3
	var ped := _ped_on(a, b)
	stats["strikes"] += 1
	if ped == null:
		return false
	_cool["d"] = COOLDOWN_S
	strike(weapons.held.weapon_name if weapons.held != null else WeaponData.UNARMED, ped, b, -cam.global_basis.z)
	return true

## Lands the weapon's strike on `ped` at `at` (moving along `dir`).
func strike(w: String, ped: Node3D, at: Vector3, dir: Vector3) -> void:
	var s := strike_result(w, _player_v > RUN_MS)
	stats["hits"] += 1
	var h := float(ped.get_meta("qc_health", CombatHits.PED_HEALTH)) - float(s["damage"])
	ped.set_meta("qc_health", h)
	var killed := h < CombatHits.PED_DEAD_BELOW
	var cop := Wanted.is_cop(ped)
	_sound(str((s["result"] as Dictionary).get("Sound", "")), at)
	CheatAmmo.melee(weapons.player, at)   # the explosive-melee cheat
	# round 2: the blood for the struck part and the weapon's effect group (bloodfx.dat: PUNCH_KICK, MELEE_*)
	var pc: PedCombat = PedCombat.of(self) if PedCombat.exists() else null
	var part := ""
	if pc != null:
		var group := str((WeaponData.get_info(w).get("fx", {}) as Dictionary).get("EffectGroup", ""))
		part = PedCombat.body_part(ped, at, dir.normalized())
		pc.blood(part, group if group != "" else "WEAPON_EFFECT_GROUP_PUNCH_KICK", at, dir, false)
	# animals round 10-27: an animal struck dies with its own clip or responds to the damage (AmbientAnimals); no crime
	if AmbientAnimals.of_ped(ped):
		if killed:
			CombatDeath.kill(ped, dir, part)
		elif AmbientAnimals.instance != null:
			AmbientAnimals.instance.damaged(ped as AmbientPed, weapons.player.global_position)
		return
	if killed:
		if pc == null or not pc.die_writhing(ped):
			CombatDeath.kill(ped, dir, part)
		Wanted.report("CRIME_KILL_COP" if cop else "CRIME_KILL_PED", at, ped)
		if PedReactions.exists():
			PedReactions.of(self).ped_hit(ped, weapons.player.global_position, true)
		return
	var stab := str((CombatClips.doc().get("weapon_clip_sets", {}) as Dictionary).get(w, "")) == "melee@knife@streamed_core"
	Wanted.report(("CRIME_STAB_" if stab else "CRIME_HIT_") + ("COP" if cop else "PED"), at, ped)
	var r := hit_reaction(str(s["name"]))
	if pc != null and (pc.is_fighting(ped) or pc.is_writhing(ped)):
		pc.stagger(ped as AmbientPed, str(r.get("ClipSet", "")), str(r.get("Anim", "")))
	elif ped is AmbientPed and PedReactions.exists():
		PedReactions.of(self).stagger(ped as AmbientPed, str(r.get("ClipSet", "")), str(r.get("Anim", "")), weapons.player.global_position)

func _sound(name: String, at: Vector3) -> void:
	if name.is_empty():
		return
	WeaponAudio.play_melee(self, name, MELEE_IMPACT_SLOT, at)
