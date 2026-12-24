class_name VehicleHits
extends RefCounted
## Bullets against vehicles (combat round 4; the 10-18 headset playtest: "bullets don't damage vehicles", "no glass
## breaks"). From the game's weapon effect tables (converter/weapon_impacts.py -> gamedata/weapons/impacts.json:
## weaponfx.dat, decals.dat, fxdecal.ytd):
##   where      the bullet's ray in the vehicle's frame against its tyres (a sphere of the wheel's radius), its windows
##              (the glass surfaces' boxes per window bone: GtaVehicleModel.glass_boxes) and its body (the hull's
##              physics hit); a tyre within ZONE_SLACK m behind the hull hit takes the bullet, a window within
##              GLASS_SLACK m (the convex hull stands off the raked windscreen)
##   material   tyre RUBBER, window CAR_GLASS (GLASS_BULLETPROOF for FLAG_HAS_BULLETPROOF_GLASS), body CAR_METAL;
##              the weapon's EffectGroup picks the column (WEAPON_EFFECT_GROUP_PISTOL_SMALL -> PISTOL_SMALL), the
##              cell the info (a random variant): its FX_SYS impact effect at FX scale, its decal (decals.dat: the
##              atlas cell, SIZE min..max m, life -1 = for good), the duplicate-reject radius
##   body       a bullet-hole decal (fxdecal_bullet_bangs), a small dent (DENT_*: INFERRED), body health - Damage x
##              fWeaponDamageMult; near the engine (VehicleDamage.engine_point, ENGINE_ZONE m) the engine's health too
##              (x fEngineDamageMult), near the petrol tank (vehicles with a petroltank bone) the tank's
##   tyre       bursts at the first bullet (VehicleDamage.burst_tyre: wheelBurstPtFxName, down on its rim)
##   glass      side windows shatter at the first bullet (GtaVehicleModel.break_glass, glass_broken: the audio's
##              smash); windscreens crack (the glass decal, 0.4-0.6 m) and fall in after WINDSCREEN_HITS (INFERRED);
##              bulletproof glass only cracks (its small decal); bullet resistant glass (FLAG_HAS_BULLET_RESISTANT_
##              GLASS: decals.dat 14501 / 14502) cracks RESISTANT_HITS times first (INFERRED). A bullet through glass
##              (or an open window) goes on into the cabin: the occupants (peds parented to the vehicle) can be hit
##   occupants  the driver flees (GtaVehicle.flee_until_ms: TrafficPopulation drives off fast, through lights); a
##              police unit's car stops and the officers get out (PoliceDispatch)
## Decals: Godot Decal nodes on the vehicle's model, MAX_DECALS in all (the oldest dropped), at most
## MAX_PER_VEHICLE per vehicle (the Mobile renderer's 8 decals per mesh).

const PATH := "res://gamedata/weapons/impacts.json"
const DIR := "res://gamedata/weapons"
const ZONE_SLACK := 0.35
## 11-07 playtest ("I shot the taxi's windscreen, nothing"): the collision hull is convex, so its face from the front
## bumper's top to the roof's front edge spans the cowl, 0.35-0.6 m in front of the lower windscreen along a shot from
## ahead (taxi: the hull at y 0.85 is at z -1.07, the glass at -0.46). Within ZONE_SLACK those shots were body hits
## on the bonnet (the engine smoked, the glass never cracked). A window takes the bullet within GLASS_SLACK of the
## hull hit (tyres keep ZONE_SLACK: a low shot at the bumper is not a tyre hit). QC_OLD_GLASS_SLACK=1: ZONE_SLACK.
const GLASS_SLACK := 1.0
static var old_glass_slack := OS.get_environment("QC_OLD_GLASS_SLACK") == "1"
## Playtest 11-07 evening (the user shot their own car for minutes; it never caught fire):
## * damage (QC_OLD_VEH_SHOT_DAMAGE=1: the engine only within ENGINE_ZONE, the tank only with a petroltank bone): a
##   body bullet takes Damage x fWeaponDamageMult x fEngineDamageMult x the engine's share by nearness (GtaVehicle.
##   engine_share, the collisions' rule: 1 near the engine, 0.2 a car length away) off the engine, and PETROL_SHOT_K x
##   Damage x fWeaponDamageMult off the petrol tank within PETROL_NEAR_M of it (every car with fuel has one:
##   VehicleDamage.has_petrol_tank). VehicleDamage then smokes (400), burns (0), explodes (-4000 or the tank's fire);
## * holes (QC_OLD_BODY_HOLES=1): on the visible body (VehicleSurface), searched SURFACE_REACH past the hull's point;
## * lamps (QC_OLD_LAMP_SHOTS=1): a hit within LAMP_HIT_R of a lamp bone breaks it (its lens collapses, the
##   collisions' break_glass), with the game's light shards (veh_light_clear / _red / _amber by the lamp's colour).
const Surface := preload("res://scripts/combat/vehicle_surface.gd")
const SURFACE_REACH := 0.8
const PETROL_SHOT_K := 1.5          ## INFERRED: the tank's share of a bullet near it
const LAMP_HIT_R := 0.16            ## m, INFERRED: a lamp's lens around its bone
static var old_shot_damage := OS.get_environment("QC_OLD_VEH_SHOT_DAMAGE") == "1"
static var old_body_holes := OS.get_environment("QC_OLD_BODY_HOLES") == "1"
static var old_lamp_shots := OS.get_environment("QC_OLD_LAMP_SHOTS") == "1"

## The engine's and the petrol tank's shares of a body bullet at p_local (vehicle frame): Vector2(engine, tank).
static func shot_shares(v: GtaVehicle, p_local: Vector3) -> Vector2:
	var tank := 0.0
	if VehicleDamage.has_petrol_tank(v) and VehicleDamage.petrol_point_of(v).distance_to(p_local) < GtaVehicle.PETROL_NEAR_M:
		tank = 1.0
	return Vector2(v.engine_share(p_local), tank)

## The intact lamps a hit at p_local (vehicle frame) breaks: every lamp bone within LAMP_HIT_R, nearest first (a tail
## and a brake lamp share one housing: both go), [] for none.
static func lamps_at(v: GtaVehicle, p_local: Vector3) -> Array:
	var near: Array = []
	for b in GtaVehicle.LAMP_BONES:
		if v.model.bone_index(b) < 0 or v.model.is_broken(b):
			continue
		var d := v.model.bone_position(b).distance_to(p_local)
		if d < LAMP_HIT_R:
			near.append([d, b])
	near.sort_custom(func(a, c): return float(a[0]) < float(c[0]))
	return near.map(func(e): return str(e[1]))

## The game's shards for a lamp: clear for the head / reversing lamps, red for the tail / brake lamps, amber for the
## indicators (core veh_light_*; INFERRED pairing by colour).
static func lamp_fx(bone: String) -> String:
	if bone.begins_with("indicator"):
		return "veh_light_amber"
	if bone.begins_with("taillight") or bone.begins_with("brakelight"):
		return "veh_light_red"
	return "veh_light_clear"
const ENGINE_ZONE := 0.9
const PETROL_ZONE := 0.5
const WINDSCREEN_HITS := 6
const RESISTANT_HITS := 10
const DENT_RADIUS := 0.06
const DENT_DEPTH := 0.01
const FLEE_MS := 25000
const MAX_DECALS := 32
const MAX_PER_VEHICLE := 8
const SIDE_WINDOWS := ["window_lf", "window_rf", "window_lr", "window_rr", "window_lm", "window_rm"]

static var _doc: Dictionary = {}
static var _cells: Dictionary = {}       ## "texture/cell" -> ImageTexture
static var _atlas: Dictionary = {}       ## texture -> Image (decoded once)
static var _decals: Array = []           ## [Decal] (oldest first)
static var _rng := RandomNumberGenerator.new()
static var _pre_task := -1
static var _pre_mutex := Mutex.new()

static func exists() -> bool:
	return FileAccess.file_exists(PATH)

static func doc() -> Dictionary:
	if _doc.is_empty() and exists():
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
		if d is Dictionary:
			_doc = d
	return _doc

## Decodes the decal atlases on a worker (a weapon drawn: the first hit then loads nothing on the main thread).
static func warm() -> void:
	if _pre_task >= 0 or not exists():
		return
	var names: Array = (doc().get("textures", {}) as Dictionary).keys()
	var job := func() -> void:
		for n in names:
			VehicleHits._atlas_image(str(n))
	_pre_task = LoaderWatch.add_task(job, false, "decal atlases")

static func _atlas_image(name: String) -> Image:
	_pre_mutex.lock()
	var img: Image = _atlas.get(name)
	_pre_mutex.unlock()
	if img != null:
		return img
	var rel := str((doc().get("textures", {}) as Dictionary).get(name, ""))
	if rel == "":
		return null
	var p := DIR.path_join(rel)
	img = Image.load_from_file(p) if FileAccess.file_exists(p) else null
	if img != null:
		img.convert(Image.FORMAT_RGBA8)
	_pre_mutex.lock()
	if not _atlas.has(name):
		_atlas[name] = img
	img = _atlas[name]
	_pre_mutex.unlock()
	return img

static func _cell(name: String, rows: int, cols: int, cell: int) -> Texture2D:
	var key := "%s/%d" % [name, cell]
	if _cells.has(key):
		return _cells[key]
	var tex: Texture2D = null
	var img := _atlas_image(name)
	if img != null and rows > 0 and cols > 0:
		var cw := img.get_width() / cols
		var ch := img.get_height() / rows
		var sub := img.get_region(Rect2i((cell % cols) * cw, (cell / cols) * ch, cw, ch))
		sub.generate_mipmaps()
		tex = ImageTexture.create_from_image(sub)
	_cells[key] = tex
	return tex

## The weaponfx column of a weapon (its EffectGroup without WEAPON_EFFECT_GROUP_).
static func column(info: Dictionary) -> int:
	var g := str((info.get("fx", {}) as Dictionary).get("EffectGroup", "")).trim_prefix("WEAPON_EFFECT_GROUP_")
	var cols: Array = doc().get("columns", [])
	var i := cols.find(g)
	return i if i >= 0 else cols.find("PISTOL_SMALL")

## The info (one variant) for a material and weapon: {} for none.
static func info_for(material: String, info: Dictionary) -> Dictionary:
	var row: Array = (doc().get("materials", {}) as Dictionary).get(material, [])
	var c := column(info)
	if c < 0 or c >= row.size() or int(row[c]) == 0:
		return {}
	var vs: Array = (doc().get("infos", {}) as Dictionary).get(str(int(row[c])), [])
	return vs[_rng.randi() % vs.size()] if not vs.is_empty() else {}

## Ray vs sphere: the entry distance or -1.
static func _ray_sphere(o: Vector3, d: Vector3, c: Vector3, r: float) -> float:
	var oc := o - c
	var b := oc.dot(d)
	var disc := b * b - (oc.dot(oc) - r * r)
	if disc < 0.0:
		return -1.0
	var t := -b - sqrt(disc)
	return t if t > 0.0 else -1.0

## Ray vs box (slabs): the entry distance or -1.
static func _ray_box(o: Vector3, d: Vector3, box: AABB) -> float:
	var t0 := -INF
	var t1 := INF
	for a in 3:
		if absf(d[a]) < 1e-8:
			if o[a] < box.position[a] or o[a] > box.end[a]:
				return -1.0
			continue
		var ta := (box.position[a] - o[a]) / d[a]
		var tb := (box.end[a] - o[a]) / d[a]
		t0 = maxf(t0, minf(ta, tb))
		t1 = minf(t1, maxf(ta, tb))
	if t1 < t0 or t1 < 0.0:
		return -1.0
	return maxf(t0, 0.0)

## Where a ray (vehicle frame) meets a window's pane, the glass box's own plane (INFERRED: the glass is flat corner to
## corner): a windscreen runs from its foot (the box's bottom at its front; a rear windscreen's at its back, -Z is
## ahead) to its top across its width; another window is the plane through its box's centre across its thinnest
## axis. {"t", "normal" (towards the ray's origin)} or {} when the ray meets the plane outside the box (grown 5 cm).
static func pane_hit(o: Vector3, d: Vector3, box: AABB, bone: String) -> Dictionary:
	var a: Vector3
	var n: Vector3
	if bone.begins_with("windscreen"):
		var rear := bone.contains("_r")
		var foot := Vector3(box.position.x, box.position.y, box.end.z if rear else box.position.z)
		var top := Vector3(box.position.x, box.end.y, box.position.z if rear else box.end.z)
		a = foot
		n = Vector3.RIGHT.cross(top - foot).normalized()
	else:
		var s := box.size
		var ax := 0 if s.x <= s.y and s.x <= s.z else (1 if s.y <= s.z else 2)
		a = box.get_center()
		n = Vector3.ZERO
		n[ax] = 1.0
	if n.dot(d) > 0.0:
		n = -n
	var den := d.dot(n)
	if absf(den) < 1e-6:
		return {}
	var t := (a - o).dot(n) / den
	if t <= 0.0 or not box.grow(0.05).has_point(o + d * t):
		return {}
	return {"t": t, "normal": n}

## How far along the ray a window may take the bullet: GLASS_SLACK behind the hull hit (`dist`), or as far as the
## tyre already found (`t_best`, `tyre`) when that is nearer; QC_OLD_GLASS_SLACK: the tyres' ZONE_SLACK.
static func glass_limit(dist: float, t_best: float, tyre: bool) -> float:
	var lim := dist + (ZONE_SLACK if old_glass_slack else GLASS_SLACK)
	return minf(lim, t_best) if tyre else lim

## A bullet (from `origin` along `dir`) meeting vehicle `v`'s hull at `pos` (`dist` along the ray, surface normal
## `nrm`). Applies the hit; returns {"zone": "body" / "tyre" / "glass", "through": bool (into the cabin: the caller
## checks the occupants), "material"}.
static func hit(shooter: Node3D, v: GtaVehicle, origin: Vector3, dir: Vector3, pos: Vector3, nrm: Vector3,
		dist: float, info: Dictionary) -> Dictionary:
	var out := {"zone": "body", "through": false, "material": "CAR_METAL"}
	if v == null or v.is_queued_for_deletion() or not v.is_inside_tree() or v.model == null or not exists():
		return out
	var inv := v.global_transform.affine_inverse()
	var o_l := inv * origin
	var d_l := (inv.basis * dir).normalized()
	var zone := "body"
	var t_best := dist + ZONE_SLACK
	var wheel := -1
	var glass := ""
	for i in v.wheels.size():
		var c := inv * v.model.wheel_nodes[i].global_position if i < v.model.wheel_nodes.size() else (v.wheels[i]["pos"] as Vector3)
		var t := _ray_sphere(o_l, d_l, c, float(v.wheels[i]["radius"]))
		if t > 0.0 and t < t_best:
			t_best = t
			zone = "tyre"
			wheel = i
	var boxes := v.model.glass_boxes()
	var t_glass := glass_limit(dist, t_best, zone == "tyre")
	for b in boxes:
		var t := _ray_box(o_l, d_l, (boxes[b] as AABB).grow(0.02))
		if t >= 0.0 and t < t_glass:
			t_glass = t
			t_best = t
			zone = "glass"
			glass = b
			wheel = -1
	out["zone"] = zone
	if zone == "glass" and not old_glass_slack:
		# the pane itself, not its box: a raked windscreen's box entry is up to ~0.5 m in front of the glass, where the
		# crack decal (0.12 m deep) reached nothing (11-07 captures: holes counted, none drawn)
		var pane := pane_hit(o_l, d_l, (boxes[glass] as AABB), glass)
		if not pane.is_empty():
			t_best = float(pane["t"])
			nrm = (v.global_basis * (pane["normal"] as Vector3)).normalized()
	# the visible body (VehicleSurface), once ready: where the bullet really meets the car. A window or tyre behind it
	# along the ray is not reached (a shot at the bonnet's rear went on to the windscreen within GLASS_SLACK)
	var surf: Dictionary = {}
	if not old_body_holes and zone != "tyre":
		surf = Surface.ray(v, o_l, d_l, maxf(dist + SURFACE_REACH, t_best + 0.05))
		if not surf.is_empty() and zone == "glass" and float(surf["t"]) < t_best - 0.03:
			zone = "body"
			glass = ""
			out["zone"] = zone
	var hp := pos if zone == "body" else origin + dir * maxf(t_best, 0.0)
	var mgr := PtfxManager.of(shooter)
	var fwm := v.hd.f("fWeaponDamageMult", 1.0)
	var dmg := CombatHits.damage_at(info, dist)
	v.last_shot_ms = Time.get_ticks_msec()
	v.flee_until_ms = v.last_shot_ms + FLEE_MS
	var dmg_node := VehicleDamage.of(v)
	match zone:
		"tyre":
			out["material"] = "RUBBER"
			_impact_fx(mgr, info_for("RUBBER", info), hp, nrm)
			dmg_node.burst_tyre(wheel)
			WeaponAudio.play_impact(shooter, info, hp, "rubber")
		"glass":
			var flags := str((v.model.manifest.get("vehicle", {}) as Dictionary).get("flags", ""))
			var proof := flags.contains("FLAG_HAS_BULLETPROOF_GLASS")
			var resist := flags.contains("FLAG_HAS_BULLET_RESISTANT_GLASS")
			var broken := v.model.is_broken(glass)
			out["material"] = "GLASS_BULLETPROOF" if proof else "CAR_GLASS"
			if broken:
				# an open (shattered) window: the bullet flies on into the cabin
				out["through"] = true
			else:
				var wi := info_for(out["material"], info)
				_impact_fx(mgr, wi, hp, nrm)
				var n := int(v.get_meta("qc_glass_hits_" + glass, 0)) + 1
				v.set_meta("qc_glass_hits_" + glass, n)
				var shatter := false
				if proof:
					shatter = false
				elif resist:
					shatter = n > RESISTANT_HITS
				elif glass in SIDE_WINDOWS:
					shatter = true
				else:
					shatter = n >= WINDSCREEN_HITS
				if shatter:
					if v.model.break_glass(glass):
						v.glass_broken.emit(v.model.bone_position(glass))
						glass_fx(v, glass)
					_remove_decals(v, glass)
					out["through"] = true
				else:
					var did := int(wi.get("decal", 0))
					if resist:
						did = 14501 if n <= RESISTANT_HITS / 2 else 14502
					_decal(v, did, wi, hp, nrm, glass)
					# GPU round 4: with one-sided glass (VehicleMaterials.GLASS_CULL) a cracked car's glass is drawn
					# from both sides again, as before: the crack decal reads through both glass layers (one-sided it
					# showed faint, damage captures 11-06)
					v.model.glass_two_sided()
					out["through"] = not proof and not resist
			if not broken:
				WeaponAudio.play_impact(shooter, info, hp, "car_glass_bulletproof" if proof else ("car_glass_strong" if resist else ("car_glass_weak" if glass in SIDE_WINDOWS else "car_glass_medium")))
		_:
			out["material"] = "CAR_METAL"
			if not old_body_holes:
				# the visible body under the hull's point (VehicleSurface): the hole and the dent go on the panel
				if not surf.is_empty():
					hp = origin + dir * float(surf["t"])
					nrm = (v.global_basis * (surf["normal"] as Vector3)).normalized()
					out["surface"] = true
			var pl := inv * hp
			var lamps: Array = [] if old_lamp_shots else lamps_at(v, pl)
			var lamp := str(lamps[0]) if not lamps.is_empty() else ""
			if lamp != "":
				# a lamp shot out: its lens collapses (the collisions' break), the game's light shards, the glass sound
				out["zone"] = "lamp"
				out["lamp"] = lamp
				for lb in lamps:
					if v.model.break_glass(lb):
						mgr.start("core", lamp_fx(lb), Transform3D(CombatHits._basis_y(nrm), v.model.bone_global(lb).origin), 1.0)
				WeaponAudio.play_impact(shooter, info, hp, "car_glass_weak")
			else:
				var bi := info_for("CAR_METAL", info)
				_impact_fx(mgr, bi, hp, nrm)
				_decal(v, int(bi.get("decal", 0)), bi, hp, nrm, "")
				var nl := (inv.basis * nrm).normalized()
				v.model.add_dent(pl, DENT_RADIUS, -nl, DENT_DEPTH * v.hd.f("fDeformationDamageMult", 0.7))
			var at_engine := pl.distance_to(dmg_node.engine_point()) < ENGINE_ZONE
			if lamp == "":
				WeaponAudio.play_impact(shooter, info, hp, "car_engine" if at_engine else "car_metal")
			if old_shot_damage:
				if at_engine:
					dmg_node.damage_engine(dmg * fwm * v.hd.f("fEngineDamageMult", 1.0))
				if VehicleDamage.has_petrol_tank(v) and pl.distance_to(dmg_node.petrol_point()) < PETROL_ZONE:
					dmg_node.damage_petrol_tank(dmg * fwm)
			else:
				# every body bullet reaches the engine by its nearness (the collisions' engine_share: 1 within 1.2 m of
				# the engine along the car, down to 0.2 a car length away) and the petrol tank within 1 m of it
				var shares := shot_shares(v, pl)
				dmg_node.damage_engine(dmg * fwm * v.hd.f("fEngineDamageMult", 1.0) * shares.x)
				if shares.y > 0.0:
					dmg_node.damage_petrol_tank(dmg * fwm * PETROL_SHOT_K)
	v.body_health = maxf(v.body_health - dmg * fwm, 0.0)
	v.shot.emit(inv * hp)
	out["position"] = hp
	return out

## Glass round 11-03 (item 6): the shards of a window that shattered, the core effects named for the vehicle glass
## (glass_side_window, glass_windscreen: INFERRED pairing by name; the game's breakable glass draws its falling pieces
## itself) at the window bone, within EFFECT_RANGE_M of the camera.
const EFFECT_RANGE_M := 60.0
static func glass_fx(v: GtaVehicle, bone: String) -> void:
	if v == null or not v.is_inside_tree() or v.model == null:
		return
	var at := v.global_transform * v.model.bone_position(bone)
	var cam := v.get_viewport().get_camera_3d()
	if cam != null and cam.global_position.distance_to(at) > EFFECT_RANGE_M:
		return
	var fx := "glass_windscreen" if bone.begins_with("windscreen") else "glass_side_window"
	PtfxManager.of(v).start("core", fx, Transform3D(v.global_basis, at))

static func _impact_fx(mgr: PtfxManager, wi: Dictionary, pos: Vector3, nrm: Vector3) -> void:
	var fx := str(wi.get("fx", ""))
	if fx == "":
		return
	var cam := mgr.get_viewport().get_camera_3d() if mgr.is_inside_tree() else null
	if cam != null and cam.global_position.distance_to(pos) > float(wi.get("fx_range", 60.0)):
		return
	mgr.start("core", fx, Transform3D(CombatHits._basis_y(nrm), pos), float(wi.get("fx_scale", 1.0)))

## A decal of decals.dat `id` (a random variant) at `pos` on the vehicle, facing out along `nrm`, SIZE from the
## info; `bone`: the window it sits on (dropped when the window shatters).
static func _decal(v: GtaVehicle, id: int, wi: Dictionary, pos: Vector3, nrm: Vector3, bone: String) -> void:
	var vs: Array = (doc().get("decals", {}) as Dictionary).get(str(id), [])
	if vs.is_empty():
		return
	# duplicate reject: a hole this close to an earlier one is not added again
	var rej := float(wi.get("duplicate_reject", 0.0))
	var mine: Array = v.get_meta("qc_decals", [])
	for dn in mine:
		if is_instance_valid(dn) and (dn as Node3D).global_position.distance_to(pos) < rej:
			return
	var dv: Dictionary = vs[_rng.randi() % vs.size()]
	var cell := _rng.randi_range(int(dv.get("id_a", 0)), maxi(int(dv.get("id_a", 0)), int(dv.get("id_b", 0))))
	var rows := int(dv.get("rows", 1))
	var cols := int(dv.get("cols", 1))
	var alb := _cell(str(dv.get("diffuse", "")), rows, cols, cell)
	if alb == null:
		return
	var d := Decal.new()
	d.texture_albedo = alb
	if str(dv.get("normal", "")) != "":
		d.texture_normal = _cell(str(dv["normal"]), rows, cols, cell)
	var s := _rng.randf_range(float(wi.get("size_min", 0.1)), maxf(float(wi.get("size_min", 0.1)), float(wi.get("size_max", 0.1))))
	d.size = Vector3(s, 0.12, s)
	d.normal_fade = 0.3
	d.upper_fade = 0.2
	d.lower_fade = 0.2
	d.cull_mask = 0xFFFFF
	var c := Color(float(wi.get("r", 255)) / 255.0, float(wi.get("g", 255)) / 255.0, float(wi.get("b", 255)) / 255.0, float(wi.get("a", 255)) / 255.0)
	d.modulate = c
	v.model.add_child(d)
	# the decal projects along its -Y: +Y out of the surface, turned at random about it
	var b := CombatHits._basis_y(nrm).rotated(nrm.normalized(), _rng.randf() * TAU)
	d.global_transform = Transform3D(b, pos)
	d.set_meta("qc_bone", bone)
	mine = mine.filter(func(x) -> bool: return is_instance_valid(x))
	mine.append(d)
	while mine.size() > MAX_PER_VEHICLE:
		var old = mine.pop_front()
		if is_instance_valid(old):
			(old as Node).queue_free()
	v.set_meta("qc_decals", mine)
	_decals = _decals.filter(func(x) -> bool: return is_instance_valid(x))
	_decals.append(d)
	while _decals.size() > MAX_DECALS:
		var o2 = _decals.pop_front()
		if is_instance_valid(o2):
			(o2 as Node).queue_free()

static func _remove_decals(v: GtaVehicle, bone: String) -> void:
	var mine: Array = v.get_meta("qc_decals", [])
	for dn in mine:
		if is_instance_valid(dn) and str((dn as Node).get_meta("qc_bone", "")) == bone:
			(dn as Node).queue_free()

## Live decals (tests).
static func decal_count() -> int:
	_decals = _decals.filter(func(x) -> bool: return is_instance_valid(x))
	return _decals.size()
