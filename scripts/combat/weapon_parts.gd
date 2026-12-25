class_name WeaponParts
extends RefCounted
## A firearm's moving parts (combat round 6), driven by the game's own weapon clips (converter/gta5/weapon_parts.py:
## the weapon model is a rigid skin on its skeleton, its "parts" record holds the w_ clips' moving-bone tracks):
##   fire          w_fire on every shot (the pistol slide's blowback and return, the rifles' bolt / charging handle,
##                 the pump shotgun's fore-end racked, the sniper's bolt, the combat pistol's hammer, the trigger)
##   dryfire       w_dryfire on an empty pull
##   reload        w_reload_aim (the magazine out of the well and the new one in on WAPClip, the shotgun's shells
##                 on Gun_Shell, the machine guns' feed cover), stretched over the weapon's reload time
##   reload_empty  w_reload_aim_empty after the last round: it starts with the slide locked back and releases it
##   idle          w_idle's first frame as the resting pose (where the weapon has one)
## Lock-back: the shot that empties the clip holds the bones reload_empty moves at that clip's first frame (the
## slide back) from the moment the fire clip reaches its furthest travel, until the reload releases them.
## Trigger: between shots the trigger bone follows the controller's trigger, from its rest to the fire clip's most
## pulled frame (INFERRED: the game's trigger moves only in its clips; a VR hand's finger is on the real trigger).
## Magazine: hidden while the reload carries WAPClip further than MAG_HIDE_DIST from the well (the clip's dropped
## magazine falls out of view, its new one comes up from the clip's left hand; INFERRED: our left hand is the
## player's own, so the clip's hand-held stretch is not drawn).
## Attachments hung on a moving bone (the magazine on WAPClip, a light on the pump) follow it (attach()).

const MAG_HIDE_DIST := 0.25
const MAG_BONES := ["WAPClip", "WAP_Clip"]
const TRIGGER_BONES := ["Gun_Trigger_Pr", "Gun_Trigger"]
const COVER_BONE := "Breach"         ## the machine guns' feed cover (PhysicalReload.COVER_BONE)
const COVER_TURN_DEG := 45.0
const CRANE_BONE := "gun_crane"      ## the revolver's crane (PhysicalReload.CRANE_BONE)

var skel: Skeleton3D
var clips: Dictionary = {}          ## key -> {"dur", "fps", "frames", "bones": {bone idx -> [PackedVector3Array?, Array[Quaternion]?]}}
var playing := ""
var t := 0.0
var rate := 1.0
var locked := false                 ## slide / bolt held back (empty)
var _lock_pending := false
var _lock_at := 0.0                 ## fire-clip time of the furthest travel of the lock bones
var _lock_pose: Dictionary = {}     ## bone idx -> [pos or null, rot or null]
var _rest: Dictionary = {}          ## bone idx -> [pos, rot] (the skeleton's rest)
var _moving: Array = []             ## bone idx of every bone any clip moves
var _trigger := -1
var _trigger_pulled := Quaternion.IDENTITY
var _attached: Array = []           ## [node, bone idx, node transform at the bone's rest]
var trigger_input := 0.0
var last_pose_change := 0.0         ## largest bone travel (m) of the last update: the check scripts read it
## Physical reloading (PhysicalReloadRig; an optional mode): the magazine taken out of the gun (the attached magazine
## hidden), and the action held by the hand: rack 0 (home) .. 1 (fully back) over the rack bones, -1 = not held.
## Rack bones: every bone the fire clip (and the empty reload's lock-back) moves by position, apart from the magazine
## and the trigger, between its rest and its furthest frame (the pistols' slide Gun_Cock1; the SMGs' and rifles'
## charging handle Gun_Cock1 with the bolt, e.g. the SMG's Gun_Cock2). A Gun_Cock1 no clip moves (the carbine's
## charging handle; its bolt is Gun_Breach) rides with the first of them by the same offset (INFERRED travel).
## The handle bone (where the hand takes hold): Gun_Cock1, else the first rack bone.
var mag_out := false
var rack := -1.0
var rack_bones: Dictionary = {}     ## bone idx -> [rest pos, furthest pos] (parent space)
var handle_bone := -1
var handle_travel := 0.0
## Round 2: bones the fire / dryfire clips leave alone (a pump's fore-end, a bolt: the hand works them, so the shot
## does not cycle them by itself), and a clip posed at a time the hand gives (the bolt: drive_clip at drive_t over
## drive_bones; -1 = not driven). The machine guns' feed cover (cover_bone: `Breach`, swung by the reload clip):
## cover_k 0 (shut) .. 1 (open, the reload clip's widest swing).
var suppress: Dictionary = {}       ## bone idx -> true
var drive_clip := ""
var drive_t := -1.0
var drive_bones: Array = []
var cover_bone := -1
var cover_k := 0.0
var _cover_open := Quaternion.IDENTITY
## The revolver round: the crane that swings the cylinder out (gun_crane, its reload clip's widest swing): crane_k
## 0 (shut) .. 1 (out).
var crane_bone := -1
var crane_k := 0.0
var _crane_open := Quaternion.IDENTITY

static func create(model: Node3D, info: Dictionary) -> WeaponParts:
	var parts: Dictionary = info.get("parts", {})
	if model == null or parts.is_empty():
		return null
	var found := model.find_children("*", "Skeleton3D", true, false)
	if found.is_empty():
		return null   # an older weapons pack: the model is not skinned (converter/weapons.py export)
	var sk := found[0] as Skeleton3D
	var p := WeaponParts.new()
	p.skel = sk
	p._load(parts)
	return p

func _load(parts: Dictionary) -> void:
	for key in parts:
		var c: Dictionary = parts[key]
		var rec := {"dur": float(c.get("duration", 0.0)), "fps": maxf(1.0, float(c.get("fps", 30.0))), "frames": 0, "bones": {}}
		for bn in c.get("bones", {}):
			var bi := skel.find_bone(str(bn))
			if bi < 0:
				continue
			var tr: Dictionary = c["bones"][bn]
			var pos: Variant = null
			var rot: Variant = null
			if tr.has("pos"):
				var a: Array = tr["pos"]
				var v := PackedVector3Array()
				for i in range(0, a.size() - 2, 3):
					v.append(Vector3(a[i], a[i + 1], a[i + 2]))
				pos = v
				rec["frames"] = maxi(int(rec["frames"]), v.size())
			if tr.has("rot"):
				var a: Array = tr["rot"]
				var q: Array[Quaternion] = []
				for i in range(0, a.size() - 3, 4):
					q.append(Quaternion(a[i], a[i + 1], a[i + 2], a[i + 3]).normalized())
				rot = q
				rec["frames"] = maxi(int(rec["frames"]), q.size())
			rec["bones"][bi] = [pos, rot]
			if not _moving.has(bi):
				_moving.append(bi)
				_rest[bi] = [skel.get_bone_rest(bi).origin, skel.get_bone_rest(bi).basis.get_rotation_quaternion()]
		clips[key] = rec
	for n in TRIGGER_BONES:
		var bi := skel.find_bone(n)
		if bi >= 0:
			_trigger = bi
			if not _rest.has(bi):
				_rest[bi] = [skel.get_bone_rest(bi).origin, skel.get_bone_rest(bi).basis.get_rotation_quaternion()]
			_trigger_pulled = _most_pulled(bi)
			break
	# the lock-back pose: reload_empty's first frame on the bones it holds away from their rest (not the magazine)
	if clips.has("reload_empty"):
		var re: Dictionary = clips["reload_empty"]
		for bi in re["bones"]:
			if skel.get_bone_name(bi) in MAG_BONES:
				continue
			var s := _sample(re, bi, 0.0)
			var r: Array = _rest[bi]
			var off := (s[0] != null and (s[0] as Vector3).distance_to(r[0]) > 0.005) or \
				(s[1] != null and (s[1] as Quaternion).angle_to(r[1]) > deg_to_rad(5.0))
			if off:
				_lock_pose[bi] = s
		if clips.has("fire") and not _lock_pose.is_empty():
			# when the fire clip's travel of the lock bones is furthest
			var fc: Dictionary = clips["fire"]
			var best := -1.0
			for f in int(fc["frames"]):
				var tt := f / float(fc["fps"])
				var d := 0.0
				for bi in _lock_pose:
					if (fc["bones"] as Dictionary).has(bi):
						var s := _sample(fc, bi, tt)
						if s[0] != null:
							d += (s[0] as Vector3).distance_to(_rest[bi][0])
						if s[1] != null:
							d += (s[1] as Quaternion).angle_to(_rest[bi][1]) * 0.05
				if d > best:
					best = d
					_lock_at = tt
	_find_rack()
	_find_cover()
	if clips.has("idle"):
		_apply_clip(clips["idle"], 0.0)

func _find_rack() -> void:
	for key in ["fire", "reload_empty"]:
		if not clips.has(key):
			continue
		var c: Dictionary = clips[key]
		for bi in c["bones"]:
			var bn := skel.get_bone_name(bi)
			if bn in MAG_BONES or bn in TRIGGER_BONES or c["bones"][bi][0] == null:
				continue
			var rest: Vector3 = _rest[bi][0]
			var far: Vector3 = rack_bones[bi][1] if rack_bones.has(bi) else rest
			for v in (c["bones"][bi][0] as PackedVector3Array):
				if v.distance_to(rest) > far.distance_to(rest):
					far = v
			if far.distance_to(rest) > 0.005:
				rack_bones[bi] = [rest, far]
	if rack_bones.is_empty():
		return
	var ci := skel.find_bone("Gun_Cock1")
	var first: int = rack_bones.keys()[0]
	if ci >= 0 and not rack_bones.has(ci):
		var r := skel.get_bone_rest(ci).origin
		rack_bones[ci] = [r, r + (rack_bones[first][1] - rack_bones[first][0])]
		_rest[ci] = [r, skel.get_bone_rest(ci).basis.get_rotation_quaternion()]
		if not _moving.has(ci):
			_moving.append(ci)
	handle_bone = ci if ci >= 0 else first
	handle_travel = (rack_bones[handle_bone][1] as Vector3).distance_to(rack_bones[handle_bone][0])

func _find_cover() -> void:
	var c := _widest_swing(COVER_BONE)
	if not c.is_empty():
		cover_bone = c[0]
		_cover_open = c[1]
	var k := _widest_swing(CRANE_BONE)
	if not k.is_empty():
		crane_bone = k[0]
		_crane_open = k[1]

## [bone idx, its reload clip's rotation furthest from rest] when the reload clip swings it > COVER_TURN_DEG, else [].
func _widest_swing(bone_name: String) -> Array:
	var bi := skel.find_bone(bone_name)
	if bi < 0 or not clips.has("reload") or not (clips["reload"]["bones"] as Dictionary).has(bi):
		return []
	var tr: Array = clips["reload"]["bones"][bi]
	if tr[1] == null:
		return []
	var r: Quaternion = _rest[bi][1]
	var best := r
	for q in (tr[1] as Array):
		if (q as Quaternion).angle_to(r) > best.angle_to(r):
			best = q
	if best.angle_to(r) > deg_to_rad(COVER_TURN_DEG):
		return [bi, best]
	return []

## Bones by name -> indices (the physical reload's suppress / drive lists).
func bone_indices(names: Array) -> Array:
	var out: Array = []
	for n in names:
		var bi := skel.find_bone(str(n))
		if bi >= 0:
			out.append(bi)
	return out

## A bone's world position now (Vector3.INF without it).
func bone_world(bone_name: String) -> Vector3:
	var bi := skel.find_bone(bone_name)
	if bi < 0:
		return Vector3.INF
	return skel.global_transform * skel.get_bone_global_pose(bi).origin

## The handle's world position now, and the world direction the action goes back along (unit).
func handle_world() -> Vector3:
	if handle_bone < 0:
		return Vector3.ZERO
	return skel.global_transform * skel.get_bone_global_pose(handle_bone).origin

func rack_dir_world() -> Vector3:
	if handle_bone < 0:
		return Vector3.ZERO
	var p := skel.get_bone_parent(handle_bone)
	var pb := skel.get_bone_global_pose(p).basis if p >= 0 else Basis()
	var d: Vector3 = rack_bones[handle_bone][1] - rack_bones[handle_bone][0]
	return (skel.global_transform.basis * pb * d).normalized()

## The slide / bolt held back (or let go) by the physical reload.
func set_locked(on: bool) -> void:
	locked = on and not _lock_pose.is_empty()
	_lock_pending = false

## The fire clip's frame furthest from the trigger's rest (its pull), else 25 deg about the bone's own X (INFERRED).
func _most_pulled(bi: int) -> Quaternion:
	var r: Quaternion = _rest[bi][1]
	for key in ["fire", "dryfire"]:
		if not clips.has(key) or not (clips[key]["bones"] as Dictionary).has(bi):
			continue
		var tr: Array = clips[key]["bones"][bi]
		if tr[1] == null:
			continue
		var best := r
		for q in (tr[1] as Array):
			if (q as Quaternion).angle_to(r) > best.angle_to(r):
				best = q
		return best
	return r

## Hangs `node` (a child of the model, placed at the bone's rest) on a moving bone by name: it follows the bone.
func attach(node: Node3D, bone_name: String) -> void:
	var bi := skel.find_bone(bone_name)
	if bi < 0 or node == null:
		return
	for e in _attached:
		if e[0] == node:
			return
	_attached.append([node, bi, node.transform])

func detach(node: Node3D) -> void:
	for i in range(_attached.size() - 1, -1, -1):
		if _attached[i][0] == node:
			_attached.remove_at(i)

## A shot; `emptied`: it fired the clip's last round (the slide locks back).
func fire(emptied: bool) -> void:
	if clips.has("fire"):
		_play("fire", 1.0)
	if emptied and not _lock_pose.is_empty():
		_lock_pending = true
		if not clips.has("fire"):
			locked = true

func dryfire() -> void:
	if clips.has("dryfire") and playing == "":
		_play("dryfire", 1.0)

## The reload over `seconds` (HeldWeapon's reload time): from empty when the slide is locked.
func reload(seconds: float, empty: bool) -> void:
	var key := "reload_empty" if (empty or locked) and clips.has("reload_empty") else "reload"
	if not clips.has(key):
		locked = false
		_lock_pending = false
		return
	var dur := float(clips[key]["dur"])
	_play(key, dur / seconds if seconds > 0.05 else 1.0)
	_lock_pending = false

## Back to rest at once (the weapon put away, a reload cut short).
func reset() -> void:
	playing = ""
	locked = false
	_lock_pending = false
	_hold_ok = false   # (the rest pose alone: the next update poses it whole)
	_pose_rest()

func _play(key: String, r: float) -> void:
	playing = key
	t = 0.0
	rate = r

## Main-thread round 5 (11-11): a weapon at rest (no clip playing, nothing held by the physical reload) was posed again
## every frame: every moving bone back to its rest, the idle frame, the lock, the trigger, the attached parts, with two
## reads of every moving bone's global pose around it. Skeleton3D takes a pose write as a change whatever the value, so
## the weapon's skin was sent again every frame too, in the hand or put away in a car. The pose is a function of
## (locked, trigger_input, mag_out, the attached parts) while nothing plays and nothing is held: with those as they were
## at the last update, and the attached nodes still where that update left them, the update is left out
## (last_pose_change 0, as it would have been). QC_OLD_WEAPON_PARTS_HOLD=1: posed every frame, as before.
static var OLD_PARTS_HOLD := OS.get_environment("QC_OLD_WEAPON_PARTS_HOLD") == "1"
static var holds := 0     ## (tests, measurement) updates left out
var _hold_ok := false
var _hold_locked := false
var _hold_trigger := 0.0
var _hold_mag_out := false
var _hold_nodes: Array = []   ## per attached part: [node, the transform written, the visibility written or null]

func _at_rest() -> bool:
	return playing == "" and rack < 0.0 and drive_t < 0.0 and cover_k <= 0.0 and crane_k <= 0.0

func _held_same() -> bool:
	if not _hold_ok or not _at_rest() or locked != _hold_locked or trigger_input != _hold_trigger or mag_out != _hold_mag_out 			or _hold_nodes.size() != _attached.size():
		return false
	for i in _hold_nodes.size():
		var h: Array = _hold_nodes[i]
		if not is_instance_valid(h[0]):
			return false
		var n := h[0] as Node3D
		if _attached[i] != h[3] or n.transform != h[1] or (h[2] != null and n.visible != h[2]):
			return false
	return true

func process(delta: float) -> void:
	if skel == null:
		return
	if not OLD_PARTS_HOLD and _held_same():
		last_pose_change = 0.0
		holds += 1
		return
	_hold_ok = false
	var before := _probe()
	_pose_rest()
	if clips.has("idle"):
		_apply_clip(clips["idle"], 0.0)
	if playing != "":
		var c: Dictionary = clips[playing]
		t += delta * rate
		if playing == "fire" and _lock_pending and t >= _lock_at:
			_lock_pending = false
			locked = true
		if t >= float(c["dur"]):
			if playing.begins_with("reload"):
				locked = false
			playing = ""
		else:
			_apply_clip(c, t, suppress if playing == "fire" or playing == "dryfire" else {})
	if locked:
		for bi in _lock_pose:
			_put(bi, _lock_pose[bi])
	if rack >= 0.0:
		for bi in rack_bones:
			skel.set_bone_pose_position(bi, (rack_bones[bi][0] as Vector3).lerp(rack_bones[bi][1], clampf(rack, 0.0, 1.0)))
	if drive_t >= 0.0 and clips.has(drive_clip):
		for bi in drive_bones:
			if (clips[drive_clip]["bones"] as Dictionary).has(bi):
				_put(bi, _sample(clips[drive_clip], bi, drive_t))
	if cover_bone >= 0 and cover_k > 0.0:
		skel.set_bone_pose_rotation(cover_bone, (_rest[cover_bone][1] as Quaternion).slerp(_cover_open, clampf(cover_k, 0.0, 1.0)))
	if crane_bone >= 0 and crane_k > 0.0:
		skel.set_bone_pose_rotation(crane_bone, (_rest[crane_bone][1] as Quaternion).slerp(_crane_open, clampf(crane_k, 0.0, 1.0)))
	# the trigger under the finger between the clips
	if _trigger >= 0 and not (playing != "" and (clips[playing]["bones"] as Dictionary).has(_trigger)):
		var r: Quaternion = _rest[_trigger][1]
		skel.set_bone_pose_rotation(_trigger, r.slerp(_trigger_pulled, clampf(trigger_input, 0.0, 1.0)))
	# the magazine out of view on the reload's long stretch
	for e in _attached:
		var bi: int = e[1]
		if not is_instance_valid(e[0]):
			continue   # (before `as`: it reads the freed object in a release build)
		var node := e[0] as Node3D
		var g := skel.get_bone_global_pose(bi) * skel.get_bone_global_rest(bi).affine_inverse()
		node.transform = g * (e[2] as Transform3D)
		if skel.get_bone_name(bi) in MAG_BONES:
			node.visible = not mag_out and skel.get_bone_pose_position(bi).distance_to(_rest[bi][0] if _rest.has(bi) else skel.get_bone_rest(bi).origin) < MAG_HIDE_DIST
	var after := _probe()
	last_pose_change = 0.0
	for i in after.size():
		last_pose_change = maxf(last_pose_change, (after[i] as Vector3).distance_to(before[i]))
	if not OLD_PARTS_HOLD and _at_rest():
		# (the state this pose was made from: _held_same)
		_hold_locked = locked
		_hold_trigger = trigger_input
		_hold_mag_out = mag_out
		_hold_nodes = []
		_hold_ok = true
		for e in _attached:
			if not is_instance_valid(e[0]):
				_hold_ok = false
				break
			var hn := e[0] as Node3D
			_hold_nodes.append([hn, hn.transform, hn.visible if skel.get_bone_name(int(e[1])) in MAG_BONES else null, e])

func _probe() -> Array:
	var out := []
	for bi in _moving:
		out.append(skel.get_bone_global_pose(bi).origin)
	return out

func _pose_rest() -> void:
	for bi in _rest:
		skel.set_bone_pose_position(bi, _rest[bi][0])
		skel.set_bone_pose_rotation(bi, _rest[bi][1])

func _apply_clip(c: Dictionary, tt: float, skip: Dictionary = {}) -> void:
	for bi in c["bones"]:
		if not skip.has(bi):
			_put(bi, _sample(c, bi, tt))

func _put(bi: int, s: Array) -> void:
	if s[0] != null:
		skel.set_bone_pose_position(bi, s[0])
	if s[1] != null:
		skel.set_bone_pose_rotation(bi, s[1])

## [pos or null, rot or null] of a clip's bone at time tt (linear between the clip's frames).
func _sample(c: Dictionary, bi: int, tt: float) -> Array:
	var tr: Array = c["bones"][bi]
	var f := clampf(tt * float(c["fps"]), 0.0, float(maxi(0, int(c["frames"]) - 1)))
	var i0 := int(floor(f))
	var k := f - i0
	var out := [null, null]
	if tr[0] != null:
		var v: PackedVector3Array = tr[0]
		var a := mini(i0, v.size() - 1)
		var b := mini(i0 + 1, v.size() - 1)
		out[0] = v[a].lerp(v[b], k)
	if tr[1] != null:
		var q: Array = tr[1]
		var a := mini(i0, q.size() - 1)
		var b := mini(i0 + 1, q.size() - 1)
		out[1] = (q[a] as Quaternion).slerp(q[b], k)
	return out

## The current offset (m) of a bone from its rest: the check scripts read the slide's travel.
func travel(bone_name: String) -> float:
	var bi := skel.find_bone(bone_name)
	if bi < 0:
		return 0.0
	return skel.get_bone_pose_position(bi).distance_to(skel.get_bone_rest(bi).origin)

func angle(bone_name: String) -> float:
	var bi := skel.find_bone(bone_name)
	if bi < 0:
		return 0.0
	return rad_to_deg(skel.get_bone_pose_rotation(bi).angle_to(skel.get_bone_rest(bi).basis.get_rotation_quaternion()))
