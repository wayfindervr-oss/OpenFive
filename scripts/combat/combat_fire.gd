class_name CombatFire
extends Node3D
## Fires left by an explosion (combat round 5: the molotov "doesn't burst into fire on impact", 10-18 playtest).
## From the game's data: the explosion tag's explosionfx.dat FIRES columns (weapons.json explosions[tag].vfx.fires,
## converter/weapons.py): EXP_TAG_MOLOTOV starts 3-4 fires (FIRE_NUM min/max), each at a random spot within
## `range` x endRadius of the centre, burning for `burn_time` x BURN_S at `burn_strength` (the fire effect's
## "strength" evolution, rising to it over `peak_time` x RISE_S and dying out over the last FADE_K of its life;
## `fuel` falls with fuel_burn_rate). Each fire is the game's map fire effect (core fire_map: its flames on the
## ground, looped) on the ground under the spot.
##   peds      within PED_RADIUS of a fire: set alight (core fire_ped_body on the ped for PED_BURN_S), FIRE_DPS
##             health per second while burning, the death rules of the other damage (CombatDeath), a flee
##             reaction (PedReactions.explosion at the fire)
##   player    within PED_RADIUS: PLAYER_DPS per second (PlayerHealth)
##   vehicles  within VEH_RADIUS: VEH_DPS per second on the engine and the petrol tank (VehicleDamage: a car
##             parked in the fire smokes, burns and goes up as in the game)
## INFERRED (no data read for them; the game's CFire code is not public): BURN_S, RISE_S, FADE_K, the radii and the
## damage rates, the spot placement (uniform in the disc). Cost: one looped effect per fire (at most MAX_FIRES), the
## damage test at TICK_S over the peds list.

const EFFECTS := ["fire_map", "fire_ped_body"]
const BURN_S := 20.0        ## s per unit of burn_time (molotov 0.5-1.0: 10-20 s)
const RISE_S := 1.0         ## s per unit of peak_time to reach the full strength
const FADE_K := 0.25        ## last share of the life over which the fire dies out
const PED_RADIUS := 1.0
const VEH_RADIUS := 2.0
const FIRE_DPS := 25.0
const PLAYER_DPS := 15.0
const VEH_DPS := 60.0
const PED_BURN_S := 8.0
const TICK_S := 0.25
const MAX_FIRES := 16

var fires: Array = []   ## {pos, life, age, strength, peak, fuel, burn_rate, fx}
var _burning: Dictionary = {}   ## ped instance id -> [ped weakref, seconds left, fx handle]
var _tick := 0.0
var _rng := RandomNumberGenerator.new()

static func of(n: Node) -> CombatFire:
	var tree := n.get_tree()
	var f := tree.root.get_node_or_null("CombatFire") as CombatFire
	if f == null:
		f = CombatFire.new()
		f.name = "CombatFire"
		tree.root.add_child(f)
	return f

func _init() -> void:
	_rng.randomize()

## The fires of an explosion record (WeaponData.explosion(tag)) at `pos`; returns how many started.
func start_from(e: Dictionary, pos: Vector3, exclude: Array = []) -> int:
	var fd: Dictionary = (e.get("vfx", {}) as Dictionary).get("fires", {})
	if fd.is_empty():
		return 0
	var num: Array = fd.get("number", [0, 0])
	var n := _rng.randi_range(int(num[0]), int(maxf(float(num[0]), float(num[1]))))
	var rng_r: Array = fd.get("range", [0.5, 0.5])
	var r := float(e.get("endRadius", 2.0))
	var space := get_world_3d().direct_space_state
	var started := 0
	for i in n:
		if fires.size() >= MAX_FIRES:
			_stop(fires.pop_front())
		var d := sqrt(_rng.randf()) * _rng.randf_range(float(rng_r[0]), float(rng_r[1])) * r
		var a := _rng.randf() * TAU
		var p := pos + Vector3(cos(a) * d, 0.0, sin(a) * d)
		var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 1.5, p + Vector3.DOWN * 3.0)
		q.exclude = exclude
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			continue
		var bt: Array = fd.get("burn_time", [0.5, 1.0])
		var bs: Array = fd.get("burn_strength", [1.0, 1.0])
		var pk: Array = fd.get("peak_time", [1.0, 1.0])
		var f := {"pos": hit["position"], "life": _rng.randf_range(float(bt[0]), float(bt[1])) * BURN_S, "age": 0.0,
			"strength": _rng.randf_range(float(bs[0]), float(bs[1])), "peak": _rng.randf_range(float(pk[0]), float(pk[1])) * RISE_S,
			"fuel": float(fd.get("fuel_level", 1.0)), "burn_rate": float(fd.get("fuel_burn_rate", 0.0)), "fx": 0}
		var mgr := PtfxManager.of(self)
		f["fx"] = mgr.start("core", "fire_map", Transform3D(CombatHits._basis_y(hit["normal"]), hit["position"]), 1.0, true)
		_evolve(f)
		fires.append(f)
		started += 1
	return started

func _evolve(f: Dictionary) -> void:
	var h := int(f["fx"])
	if h == 0:
		return
	var age := float(f["age"])
	var life := float(f["life"])
	var k := clampf(age / maxf(float(f["peak"]), 0.05), 0.0, 1.0)
	var fade := clampf((life - age) / maxf(life * FADE_K, 0.05), 0.0, 1.0)
	var mgr := PtfxManager.of(self)
	mgr.set_evolution(h, "strength", float(f["strength"]) * k * fade)
	mgr.set_evolution(h, "fuel", clampf(float(f["fuel"]), 0.0, 1.0))

func _stop(f: Dictionary) -> void:
	if int(f["fx"]) != 0:
		PtfxManager.of(self).stop(int(f["fx"]))

func _process(delta: float) -> void:
	if fires.is_empty() and _burning.is_empty():
		return
	var keep: Array = []
	for f in fires:
		f["age"] = float(f["age"]) + delta
		f["fuel"] = maxf(0.0, float(f["fuel"]) - float(f["burn_rate"]) * delta / maxf(float(f["life"]), 1.0))
		if float(f["age"]) >= float(f["life"]):
			_stop(f)
			continue
		keep.append(f)
	fires = keep
	_tick -= delta
	if _tick > 0.0:
		return
	var dt := TICK_S - _tick
	_tick = TICK_S
	for f in fires:
		_evolve(f)
	_damage(dt)

func _damage(dt: float) -> void:
	var tree := get_tree()
	# peds standing in a fire catch fire; burning peds keep burning for PED_BURN_S
	for p in CombatHits._peds(tree):
		if not is_instance_valid(p) or not (p as Node3D).visible or (p as Node).get_meta("qc_dead", false):
			continue
		var ped := p as Node3D
		if _in_fire(ped.global_position, PED_RADIUS) and not _burning.has(ped.get_instance_id()):
			var off := Transform3D(Basis(), Vector3(0.0, 0.9, 0.0))   # (the ped's centre over its feet)
			var h := PtfxManager.of(self).start("core", "fire_ped_body", ped.global_transform * off, 1.0, true, ped, off)
			_burning[ped.get_instance_id()] = [weakref(ped), PED_BURN_S, h]
			if PedReactions.exists():
				PedReactions.of(self).explosion(ped.global_position)
	for id in _burning.keys():
		var b: Array = _burning[id]
		var ped := b[0].get_ref() as Node3D
		b[1] = float(b[1]) - dt
		if ped == null or not ped.is_inside_tree() or ped.get_meta("qc_dead", false) or float(b[1]) <= 0.0:
			if int(b[2]) != 0:
				PtfxManager.of(self).stop(int(b[2]))
			_burning.erase(id)
			continue
		var hp := float(ped.get_meta("qc_health", CombatHits.PED_HEALTH)) - FIRE_DPS * dt
		ped.set_meta("qc_health", hp)
		if hp < CombatHits.PED_DEAD_BELOW:
			CombatDeath.kill(ped, Vector3.UP, "", "", false)
			Wanted.report("CRIME_KILL_COP" if Wanted.is_cop(ped) else "CRIME_KILL_PED", ped.global_position, ped)
	if fires.is_empty():
		return
	# the player
	for w in tree.get_nodes_in_group("qc_player_weapons"):
		var pw := w as PlayerWeapons
		if pw != null and pw.health != null and pw.player != null and _in_fire(pw.player.global_position, PED_RADIUS):
			pw.health.damage(PLAYER_DPS * dt)
	# vehicles over a fire
	var seen := {}
	var space := get_world_3d().direct_space_state
	var sq := PhysicsShapeQueryParameters3D.new()
	var sph := SphereShape3D.new()
	sph.radius = VEH_RADIUS
	sq.shape = sph
	for f in fires:
		sq.transform = Transform3D(Basis(), f["pos"])
		for res in space.intersect_shape(sq, 8):
			var n: Node = res["collider"] as Node
			while n != null and not (n is GtaVehicle):
				n = n.get_parent()
			if n == null or seen.has(n):
				continue
			seen[n] = true
			var vd := VehicleDamage.of(n as GtaVehicle)
			vd.damage_engine(VEH_DPS * dt)
			vd.damage_petrol_tank(VEH_DPS * dt)

func _in_fire(p: Vector3, r: float) -> bool:
	for f in fires:
		var c: Vector3 = f["pos"]
		if Vector2(p.x - c.x, p.z - c.z).length() < r and absf(p.y - c.y) < 2.0:
			return true
	return false
