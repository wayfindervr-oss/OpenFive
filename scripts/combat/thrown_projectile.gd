class_name ThrownProjectile
extends RigidBody3D
## A thrown weapon in flight (combat c): the weapon's model as a rigid body with the CAmmoThrownInfo's rules
## (converter/weapons.py "thrown"):
##   GravityFactor x gravity, Damping as the linear damping (per second: INFERRED unit)
##   Fuse (AmmoFlags) / LifeTime > 0        explodes LifeTime after the pin was pulled (the grenade: 4 s; it can
##                                          go off in the hand); LifeTimeAfterImpact > 0 shortens it after the
##                                          first impact (the smoke grenade: 5 s)
##   LifeTime < 0, ProcessImpacts           explodes on its first impact (the molotov)
##   Sticky (ProjectileFlags)               sticks where it lands and waits for detonate() (sticky bombs: the
##                                          player's detonate input); its light (LightColour / LightIntensity /
##                                          LightRange) blinks once stuck (LightOnlyActiveWhenStuck)
##   FixedAfterExplosion (AmmoFlags)        stays after the explosion, the effect looped for
##                                          LifeTimeAfterExplosion (the smoke grenade: 25 s of smoke)
##   TrailFx / FuseFx                       attached effects while in flight (the molotov's flame, the trails)
## The explosion itself: CombatExplosion (the Explosion Default tag). Collision: the model's box. Mass and
## bounciness are not in the data (FITTED: MASS, BOUNCE).

const MASS := 0.4
const BOUNCE := 0.3
const STICKY_BLINK_HZ := 1.0   ## FITTED: the blink of a stuck sticky bomb's light (the data's LightFrequency 0.012 unused)

var weapon_name := ""
var info: Dictionary = {}
var t: Dictionary = {}           ## the "thrown" record
var fuse_left := INF            ## s until it explodes (INF: no fuse)
var stuck := false
var exploded := false
var thrower_rids: Array = []
var _fx: Array = []             ## attached effect handles (trail, fuse)
var _light: OmniLight3D
var _blink := 0.0
var _impacted := false
var _after := 0.0               ## FixedAfterExplosion: seconds left of the looped effect
var _after_fx: Array = []

## `fuse_used`: seconds the fuse already ran in the hand (cooking).
func setup(name_: String, fuse_used := 0.0) -> bool:
	weapon_name = name_
	info = WeaponData.get_info(name_)
	t = info.get("thrown", {})
	if t.is_empty() or not info.has("glb"):
		return false
	var m := HeldWeapon.load_glb(info["glb"])
	if m == null:
		return false
	add_child(m)
	var bb: Array = info.get("bb", [[-0.04, -0.04, -0.06], [0.04, 0.04, 0.06]])
	# the box is exported in GTA axes (x, y, z -> Godot x, z, -y), as WeaponScope reads it
	var lo := Vector3(bb[0][0], bb[0][2], -bb[1][1])
	var hi := Vector3(bb[1][0], bb[1][2], -bb[0][1])
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = (hi - lo).max(Vector3.ONE * 0.02)
	cs.shape = box
	cs.position = (lo + hi) * 0.5
	add_child(cs)
	mass = MASS
	gravity_scale = float(t.get("gravity_factor", 1.0))
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = float(t.get("damping", 0.0))
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 1
	var pm := PhysicsMaterial.new()
	pm.bounce = BOUNCE
	pm.friction = 0.8
	physics_material_override = pm
	body_entered.connect(_on_impact)
	var lt := float(t.get("life_time", -1.0))
	if lt > 0.0:
		fuse_left = maxf(0.0, lt - fuse_used)
	return true

func _ready() -> void:
	# (missions round 28: the scripts' projectile queries see it: ScriptProjectiles)
	preload("res://scripts/script_vm/script_projectiles.gd").track(self)
	var mgr := PtfxManager.of(self)
	for fx in [str(t.get("trail_fx", "")), str(t.get("fuse_fx", ""))]:
		if fx != "":
			var h := mgr.start("core", fx, global_transform, 1.0, true, self, _fx_offset())
			if h != 0:
				_fx.append(h)
	var l: Dictionary = t.get("light", {})
	if float(l.get("LightIntensity", 0.0)) > 0.0:
		_light = OmniLight3D.new()
		var c: Array = l.get("LightColour", [1, 1, 1])
		_light.light_color = Color(c[0], c[1], c[2])
		_light.light_energy = float(l.get("LightIntensity", 1.0))
		_light.omni_range = maxf(0.1, float(l.get("LightRange", 1.0)))
		_light.shadow_enabled = false
		_light.position = _fx_offset().origin
		_light.visible = not bool(l.get("LightOnlyActiveWhenStuck", false))
		add_child(_light)

## The light / effect bone (LightBone, e.g. the molotov's gun_vfx_projtrail) in the body's frame.
func _fx_offset() -> Transform3D:
	var bn := str((t.get("light", {}) as Dictionary).get("LightBone", ""))
	var b := WeaponData.bone(info, bn) if bn != "" else {}
	if b.is_empty():
		b = WeaponData.bone(info, "gun_vfx_projtrail")
	return Transform3D(Basis(), b.get("pos", Vector3.ZERO))

## Combat round 5 (the 10-18 playtest: the molotov did not break on impact). body_entered only fires for colliders
## that are nodes; the streamed world's collision is made on the physics server (bodies without a node), so a
## molotov landing on the street never reported its impact. Impacts now come from the body state's contacts
## (any collider, node or not) and, for a fast throw, a ray along the step's travel; both are acted on in the
## physics process (the space is locked inside the contact callback).
var _hit_pending := false
var _hit_body: Object = null
var _last_pos := Vector3.INF

func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if exploded or stuck or _hit_pending:
		return
	for i in state.get_contact_count():
		var rid := state.get_contact_collider(i)
		if rid in thrower_rids:
			continue
		_hit_pending = true
		_hit_body = state.get_contact_collider_object(i)
		return

func _sweep() -> void:
	var p := global_position
	if _last_pos != Vector3.INF and not _hit_pending and _last_pos.distance_squared_to(p) > 1e-6:
		var q := PhysicsRayQueryParameters3D.create(_last_pos, p)
		q.exclude = thrower_rids + [get_rid()]
		var hit := get_world_3d().direct_space_state.intersect_ray(q)
		if not hit.is_empty():
			_hit_pending = true
			_hit_body = hit.get("collider")
			global_position = hit["position"] + (hit["normal"] as Vector3) * 0.05
	_last_pos = p

func _on_impact(body: Variant) -> void:
	if exploded or stuck or (body is CollisionObject3D and (body as CollisionObject3D).get_rid() in thrower_rids):
		return
	var flags: Array = t.get("projectile_flags", [])
	if "Sticky" in flags:
		_stick(body)
		return
	if not _impacted:
		_impacted = true
		var after := float(t.get("life_time_after_impact", 0.0))
		if after > 0.0:
			fuse_left = minf(fuse_left, after)
	if float(t.get("life_time", -1.0)) < 0.0 and "ProcessImpacts" in flags:
		explode()

func _stick(body: Variant) -> void:
	stuck = true
	add_to_group("qc_sticky_bombs")
	# (inside the physics step's contact callback: state changes are deferred)
	set_deferred("freeze", true)
	set_deferred("linear_velocity", Vector3.ZERO)
	set_deferred("angular_velocity", Vector3.ZERO)
	if body is Node3D and not (body is StaticBody3D):
		_ride.call_deferred(body)
	if _light != null:
		_light.visible = true

## Riding on a moving body (a car): re-parented under it, keeping the world pose.
func _ride(body: Node3D) -> void:
	if not is_instance_valid(body) or exploded:
		return
	var xf := global_transform
	get_parent().remove_child(self)
	body.add_child(self)
	global_transform = xf

func detonate() -> void:
	explode()

func _physics_process(delta: float) -> void:
	if not exploded and not stuck:
		_sweep()
		if _hit_pending:
			_hit_pending = false
			var b: Object = _hit_body
			_hit_body = null
			_on_impact(b if is_instance_valid(b) else null)
	if exploded:
		if _after > 0.0:
			_after -= delta
			if _after <= 0.0:
				for h in _after_fx:
					PtfxManager.of(self).stop(h)
				queue_free()
		return
	if fuse_left < INF:
		fuse_left -= delta
		if fuse_left <= 0.0:
			explode()
			return
	if stuck and _light != null:
		_blink += delta * STICKY_BLINK_HZ
		_light.visible = fmod(_blink, 1.0) < 0.5

func explode() -> void:
	if exploded:
		return
	exploded = true
	var mgr := PtfxManager.of(self)
	for h in _fx:
		mgr.stop(h)
	_fx.clear()
	if _light != null:
		_light.visible = false
	var tag := str(t.get("explosion", ""))
	var fixed := "FixedAfterExplosion" in (t.get("ammo_flags", []) as Array)
	var after := float(t.get("life_time_after_explosion", 0.0))
	var ex: Array = [get_rid()]
	_after_fx = CombatExplosion.explode(self, tag, global_position, fixed and after > 0.0, ex)
	if fixed and after > 0.0:
		set_deferred("freeze", true)
		_after = after
	else:
		queue_free()

## Every stuck or flying sticky bomb of the scene goes off (the game's detonate input).
static func detonate_all(tree: SceneTree) -> int:
	ScriptControls.detonate_pulse = Engine.get_process_frames()   # (the game's INPUT_DETONATE for the scripts, missions round 32)
	var n := 0
	for b in tree.get_nodes_in_group("qc_sticky_bombs"):
		if b is ThrownProjectile and not (b as ThrownProjectile).exploded:
			(b as ThrownProjectile).detonate()
			n += 1
	return n
