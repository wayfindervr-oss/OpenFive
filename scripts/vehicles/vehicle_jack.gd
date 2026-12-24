extends Node
## The jacked driver: GTA V's carjack seen from the victim's side. The player gets in at
## an occupied traffic car (VehicleDriver -> TrafficPopulation.player_took): the driver
## ped leaves the seat with the seat's own jack clip, the game's <seat dict>@enter_exit
## jack_base_victim (veh@std@ds@enter_exit: pulled from the seat, stumbles back onto the
## road beside the driver door, 4.27 s), placed by the clip's mover (root motion,
## gamedata/anims metadata mover_t / mover_pos / mover_rot) from where the ped sat, and
## then walks away from the car (the population's AmbientPed.AWAY, back to wandering).
## A seat with no exported jack clip (bikes, quads): the ped is put out standing beside
## the driver door and walks away.
## VR forced difference (FORMATS "Vehicles: jack"): the perpetrator's half (jack_base_perp,
## the player opening the door and pulling) runs behind the entry fade, so the victim's
## clip starts at JACK_SKIP, already clear of the seat the player's head now occupies.
##
## The node lives under the PedPopulation (freed with it); the ped stays in its peds list
## in the DRIVER state while the clip plays (no despawn, no think; its animation advanced
## by the population at the LOD rate) and is placed here every frame.

const ANIMS := "res://gamedata/anims"
const JACK_CLIP := "jack_base_victim"
const JACK_SKIP := 0.8      ## s into the clip when the player's view comes back (FITTED: ~0.6 m out of the seat)
const AWAY_WALK_S := 5.0    ## AmbientPed.AWAY's own duration (PedPopulation._think)
## where the victim's clip starts: JACK_SKIP behind the entry fade; 0 when the player's own jack_base_perp plays in
## view (VehicleDriver's animated entry sets it for the jack it starts)
static var start_at := JACK_SKIP

var ped: AmbientPed
var pop: Node               ## PedPopulation
var anim: Animation
var anchor := Transform3D() ## world frame the clip's mover is relative to
var car_pos := Vector3.ZERO
var done := false

static var _anims := {}     ## dict -> Animation (null: not exported)

## The jack clip dictionary for the vehicle's driver seat: the layout's sitting dict
## (gamedata/ai/seat_clips.json, veh@std@ds@base ...) with @base -> @enter_exit, the
## standard car's when the layout's own is not exported (vans, low cars: ASSUMED close).
static func jack_dict(car: GtaVehicle) -> String:
	if car == null or car.is_bike or car.model == null:
		return ""
	var sit := "veh@std@ds@base"
	var path := "res://gamedata/ai/seat_clips.json"
	if _seats.is_empty() and FileAccess.file_exists(path):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		_seats = d if d is Dictionary else {"": null}
	var lay: String = str(_seats.get("models", {}).get(car.model_name, ""))
	for s in _seats.get("layouts", {}).get(lay, []):
		if int(s.get("seat", -9)) == 0:
			sit = str(s.get("dict", sit))
	var own := sit.replace("@base", "@enter_exit")
	if _dicts.has(own):
		return _dicts[own]
	var found := ""
	for dn in [own, "veh@std@ds@enter_exit"]:
		if ResourceLoader.exists(ANIMS.path_join(dn).path_join(JACK_CLIP + ".tres")):
			found = dn
			break
	_dicts[own] = found
	return found

static var _seats: Dictionary = {}   ## seat_clips.json, parsed once (each jack parsed it on the main thread)
static var _dicts: Dictionary = {}   ## layout's enter_exit dict -> the exported jack dict ("" none)

## The jack clips of the standard car seat loaded ahead (the population's start, under the loading screen): the first
## carjack then loads nothing on the main thread.
## Stability round 14: requested on the loader's threads (the text clip's parse was main-thread time in the area's
## traffic preload frame).
static var _requested: Dictionary = {}   ## dict -> path requested threaded
static func warm() -> void:
	var dn := "veh@std@ds@enter_exit"
	var path := ANIMS.path_join(dn).path_join(JACK_CLIP + ".tres")
	if _anims.has(dn) or _requested.has(dn) or not ResourceLoader.exists(path):
		return
	ClipFeed.want([path], "Animation", true)   # (loader jam 10-30: through ClipFeed, read past it if still loading)
	_requested[dn] = path

static func _clip(dict_name: String) -> Animation:
	if dict_name.is_empty():
		return null
	if not _anims.has(dict_name):
		if _requested.has(dict_name):
			# (never waits on the loader queue: ClipFeed.now reads a clip still loading past its request; a wait on the
			# queued request was the 10-28 headset's 79 s car-entry freeze, driver.enter.sit)
			_anims[dict_name] = ClipFeed.now(str(_requested[dict_name])) as Animation
			_requested.erase(dict_name)
		else:
			_anims[dict_name] = load(ANIMS.path_join(dict_name).path_join(JACK_CLIP + ".tres")) as Animation
	return _anims[dict_name]

## The clip's mover at t (Godot axes, relative to the clip's origin; ClipDicts.mover's sampling).
static func mover(a: Animation, t: float) -> Transform3D:
	if a == null or not a.has_meta("mover_t"):
		return Transform3D.IDENTITY
	var ts: PackedFloat32Array = a.get_meta("mover_t")
	var ps: PackedVector3Array = a.get_meta("mover_pos")
	var rs: PackedFloat32Array = a.get_meta("mover_rot")
	if ts.is_empty() or ps.is_empty():
		return Transform3D.IDENTITY
	var i := clampi(ts.bsearch(t, true) - 1, 0, ts.size() - 1)
	var j := mini(i + 1, ts.size() - 1)
	var f := clampf((t - ts[i]) / maxf(ts[j] - ts[i], 1e-6), 0.0, 1.0)
	var q0 := _rot(rs, i)
	var q1 := _rot(rs, j)
	return Transform3D(Basis(q0.slerp(q1, f)), ps[mini(i, ps.size() - 1)].lerp(ps[mini(j, ps.size() - 1)], f))

static func _rot(rs: PackedFloat32Array, i: int) -> Quaternion:
	if rs.size() < 4:
		return Quaternion.IDENTITY
	var k := mini(i, rs.size() / 4 - 1) * 4
	return Quaternion(rs[k], rs[k + 1], rs[k + 2], rs[k + 3]).normalized()

## Takes the driver `p` out of `car`'s seat. Returns the running jack (null: `p` could not be taken).
static func start(p_pop: Node, p: AmbientPed, car: GtaVehicle) -> Node:
	if p_pop == null or p == null or not is_instance_valid(p) or car == null:
		return null
	var j: Node = load("res://scripts/vehicles/vehicle_jack.gd").new()
	j.name = "Jack_%s" % p.name
	j.pop = p_pop
	j.ped = p
	j.car_pos = car.global_position
	var seated := p.global_transform
	if p.get_parent() != p_pop:
		p.reparent(p_pop)   # off the seat: the car drives on without it
	p.global_transform = seated
	p.state = AmbientPed.DRIVER   # held by us until the clip ends (no despawn, no think)
	j.anim = _clip(jack_dict(car))
	if j.anim != null and p.player != null:
		var lib := AnimationLibrary.new()
		lib.add_animation("victim", j.anim)
		if p.player.has_animation_library("jack"):
			p.player.remove_animation_library("jack")
		p.player.add_animation_library("jack", lib)
		# the clip's first mover is the seated pose: the anchor maps it onto where the ped sat
		j.anchor = Transform3D(Basis(seated.basis.get_rotation_quaternion()), seated.origin) * mover(j.anim, 0.0).affine_inverse()
		p.clip = "jack/victim"
		p.player.play("jack/victim", 0.0)
		p.player.seek(start_at, true)
		p.anim_accum = 0.0
		j._place()
	else:
		# no jack clip for this seat: put out standing beside the driver door
		var out := car.driver_door_point()
		var yaw := atan2(-car.global_basis.z.x, -car.global_basis.z.z)
		p.global_transform = Transform3D(Basis(Vector3.UP, yaw + PI * 0.5), out)
		j._ground()
		j.anim = null
	p_pop.add_child(j)
	if j.anim == null:
		j._finish()
	print("[jack] %s out of %s (%s)" % [p.model, car.model_name, "jack_base_victim" if j.anim != null else "no clip: put out at the door"])
	return j

func _process(_dt: float) -> void:
	if done:
		return
	if ped == null or not is_instance_valid(ped) or not ped.visible or ped.state != AmbientPed.DRIVER:
		# released, pooled or taken over by something else (a gunshot reaction ...)
		queue_free()
		return
	_place()
	if ped.player.current_animation != "jack/victim" or ped.player.current_animation_position >= anim.length - 0.05:
		_finish()

## The ped where the clip's mover has it now.
func _place() -> void:
	var t := ped.player.current_animation_position if ped.player.current_animation == "jack/victim" else anim.length
	ped.global_transform = anchor * mover(anim, t)

## The road under the ped (the clip ends on the ground beside the door, the car's
## ground may not be the road's).
func _ground() -> void:
	if not ped.is_inside_tree():
		return
	var p := ped.global_position
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 1.5, p + Vector3.DOWN * 3.0)
	q.collision_mask = 1
	var hit := ped.get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty() and not (hit["collider"] is GtaVehicle):
		ped.global_position.y = float(hit["position"].y)

## The clip is over: the ped walks away from the car (AmbientPed.AWAY), then wanders.
func _finish() -> void:
	done = true
	if ped == null or not is_instance_valid(ped):
		queue_free()
		return
	_ground()
	var away := ped.global_position - car_pos
	away.y = 0.0
	if away.length_squared() < 0.01:
		away = ped.global_basis.z
	ped.away_dir = away.normalized()
	# the walk network nearest the ped (AWAY snaps its height along the current edge)
	ped.node_cur = -1
	ped.node_next = -1
	ped.node_prev = -1
	var data: Variant = pop.get("data") if pop != null else null
	if data != null and data.has_method("walk_near"):
		var near: Variant = data.walk_near(ped.global_position, 12.0)
		var bi := -1
		for i in near:
			if bi < 0 or data.walk_pos[i].distance_to(ped.global_position) < data.walk_pos[bi].distance_to(ped.global_position):
				bi = i
		if bi >= 0 and absf(float(data.walk_pos[bi].y) - ped.global_position.y) < 1.0:
			ped.node_cur = bi
			ped.node_next = bi
	ped.state = AmbientPed.AWAY
	ped.state_t = 0.0
	ped.play("loco", "", "walk", 0.3)
	queue_free()
