class_name ShellEject
extends Node3D
## Spent cases (combat round 2, reworked in round 4 after the 10-18 headset playtest): the case emitters of the
## weapon's ShellFx / ShellFxFP (core list: eject_auto_fp, eject_pistol_fp, eject_smg_fp, eject_shotgun_fp ...),
## whose particles draw a model (ptfx_model_*_casing*: converter/weapon_shells.py -> gamedata/weapons/shells.json +
## models/). The sprite parts of the same effect (the port's smoke) play through PtfxManager; the cases are simulated
## here from the effect's own data (the particle system draws sprites only):
##   start     the creation domain's point (effect space = Gun_VFX_Eject's frame: +X out of the port, +Y along the
##             barrel, +Z up), velocity = (target domain point - start) x speedScalar (min..max), plus
##             inheritVelocity % of the weapon's own velocity
##   clock     the effect's playback rate x the emitter's playbackRateScalar (eject_pistol_fp 1.2 x 0.75, eject_smg_fp
##             1.2 x 0.4, eject_auto_fp 0.5): the first-person cases fly in slow motion, as the game's
##   motion    Acceleration xyz (world: -7..-9 m/s^2 down), Dampening xyz (per second: INFERRED unit, as the sprite
##             path reads it)
##   follow    MatrixWeight: the case moves with the weapon by the rule's weight over its life (eject_auto_fp 0.89
##             all its life, eject_pistol_fp 1 -> 0.2 at 32 % -> 0 at 40 %): the first-person cases stay by the gun
##             while it moves (the round-2 cases were left behind in the world: a turning player saw them stream
##             ahead of the gun, the 10-18 playtest)
##   spin      Rotation initial angles (deg) and angle speeds (deg/s) about the case's own axes (round 2 spun them
##             about the world's axes)
##   size      the model scaled uniformly so its longest side (the rule's drawable bound) is the Size behaviour's
##             width x sizeScalar (INFERRED, ptxd_Model's scale: the _hi casings are modelled along their z where
##             the bound says x, so a per-axis fit (round 2) squashed every first-person case into a 2.6 cm brass
##             disc 8 mm thick, the playtest's "pancakes"; the data's widths give a 2.6 cm pistol case, 2.5-4 cm
##             rifle cases, 4.2 cm shotgun shells, 7 cm sniper cases)
##   material  the casing shader's specular (weapon_shells.py casing_extras: brass 1.0 / falloff 200, the shotgun
##             shells' plastic 0.2 / 20) through WeaponMaterials; round 2 drew the exporter's flat roughness 0.75
##   end       particleLife; Colour's alpha fades the last 30 % (a dither: the cases stay in the opaque pass)
##   ground    a bounce off the ground under the port (Collision bounciness, bounceDirVar scatters it, restSpeed),
##             the spin damped per bounce; at rest the case lies on its side on the ground (INFERRED for the
##             rules without Collision: eject_auto_fp has none, its cases would fall through the road)
## One MultiMesh per casing model (1 draw call each); a fixed pool of MAX_CASES (the oldest reused: no allocation
## per shot).

const SHELLS := "res://gamedata/weapons/shells.json"
const MAX_CASES := 24
const BOUNCE := 0.35
const REST_SPEED := 0.4
const FADE_FROM := 0.7   ## Colour's alpha key (the cases' rgbaMin / Max: 1 to 70 % of life, 0 at 100 %)

static var _doc: Dictionary = {}
static var _meshes: Dictionary = {}   ## drawable name -> Mesh (its materials set to fade)
static var _lengths: Dictionary = {}  ## drawable name -> [the mesh's longest side (m), its axis, the case radius]
static var _defs: Dictionary = {}     ## effect -> Dictionary (the case emitter's resolved numbers) or {}

var _mm: Dictionary = {}              ## drawable -> MultiMeshInstance3D
var _pool: Array[Dictionary] = []     ## MAX_CASES slots, reused
var _next := 0
var _rng := RandomNumberGenerator.new()
var _q: PhysicsRayQueryParameters3D
var _counts: Dictionary = {}

static func exists() -> bool:
	return FileAccess.file_exists(SHELLS)

static func of(n: Node) -> ShellEject:
	var tree := n.get_tree()
	var e := tree.root.get_node_or_null("ShellEject") as ShellEject
	if e == null:
		e = ShellEject.new()
		e.name = "ShellEject"
		tree.root.add_child(e)
	return e

func _init() -> void:
	_rng.randomize()
	for i in MAX_CASES:
		_pool.append({"on": false, "model": "", "p": Vector3.ZERO, "v": Vector3.ZERO, "r": Basis(), "w": Vector3.ZERO,
			"age": 0.0, "life": 1.0, "rate": 1.0, "s": 1.0, "floor": -INF, "acc": Vector3.ZERO, "damp": Vector3.ZERO,
			"bounce": BOUNCE, "dirvar": 0.0, "rest": REST_SPEED, "resting": false, "info": {}, "hits": 0,
			"att": null, "prev": Transform3D(), "mw": null, "mwk": 0.0, "rad": 0.005, "axis": 1})
	_q = PhysicsRayQueryParameters3D.new()

static func _shells() -> Dictionary:
	if _doc.is_empty() and exists():
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(SHELLS))
		if d is Dictionary:
			_doc = d
	return _doc

## The case emitter of an effect: {} when it has none (or no exported model).
static func case_def(effect: String) -> Dictionary:
	if _defs.has(effect):
		return _defs[effect]
	var out := {}
	var lst := PtfxLibrary.find_list(effect, "core")
	var def := PtfxLibrary.effect(lst, effect) if lst != "" else null
	if def != null:
		for ev in def.events:
			var e := ev as PtfxLibrary.EventDef
			if e.particle == null or e.particle.draw_kind != "model":
				continue
			var model := _model_of(e.particle.name, lst, effect)
			if model == "":
				continue
			out = _resolve(e, model)
			out["rate"] = float(out["rate"]) * (def.playback.x + def.playback.y) * 0.5 * (e.playback.x + e.playback.y) * 0.5
			break
	_defs[effect] = out
	return out

static func _model_of(particle: String, lst: String, effect: String) -> String:
	var path := "res://gamedata/ptfx/%s/%s.json" % [lst, effect]
	var gp := ProjectSettings.globalize_path(path)
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(gp if FileAccess.file_exists(gp) else path))
	if not (d is Dictionary):
		return ""
	var pr: Dictionary = (d as Dictionary).get("particles", {}).get(particle, {})
	for dr in pr.get("drawables", []):
		var n := str(dr.get("name", "")).get_slice("/", 0).to_lower()
		if (_shells().get("drawables", {}) as Dictionary).has(n):
			return n
	return ""

static func _k(c: PtfxCurve) -> Vector4:
	return c.at(0.0) if c != null and not c.is_empty() else Vector4.ZERO

static func _resolve(e: PtfxLibrary.EventDef, model: String) -> Dictionary:
	var em := e.emitter
	var p := e.particle
	var props := em.props
	var life := _k(props.get("particleLife"))
	var speed := _k(props.get("speedScalar"))
	var rate := _k(props.get("playbackRateScalar"))
	var size_s := _k(props.get("sizeScalar"))
	var inherit := _k(props.get("inheritVelocity"))
	var start := _k(em.creation.position) if em.creation != null and em.creation.position != null else Vector4.ZERO
	var tgt := _k(em.target.position) if em.target != null and em.target.position != null else Vector4(0, 0, 1, 0)
	var tgt_r := _k(em.target.size_outer) if em.target != null and em.target.size_outer != null else Vector4.ZERO
	var acc: Dictionary = p.b.get("Acceleration", {})
	var damp: Dictionary = p.b.get("Dampening", {})
	var rot: Dictionary = p.b.get("Rotation", {})
	var size: Dictionary = p.b.get("Size", {})
	var col: Dictionary = p.b.get("Collision", {})
	var mw: Dictionary = p.b.get("MatrixWeight", {})
	return {"model": model,
		"life": Vector2(life.x, maxf(life.y, life.x)), "speed": Vector2(speed.x, maxf(speed.y, speed.x)),
		"rate": rate.x if rate.x > 0.0 else 1.0, "size_scalar": size_s.x / 100.0 if size_s.x > 0.0 else 1.0,
		"inherit": Vector2(inherit.x, inherit.y) / 100.0,
		"start": Vector3(start.x, start.y, start.z), "target": Vector3(tgt.x, tgt.y, tgt.z),
		"target_r": Vector3(tgt_r.x, tgt_r.y, tgt_r.z) * 0.5,
		"target_point_relative": em.target != null and em.target.point_relative,
		"acc": [_v3(acc.get("xyzMin")), _v3(acc.get("xyzMax"))],
		"damp": [_v3(damp.get("xyzMin")), _v3(damp.get("xyzMax"))],
		"angle0": [_v3(rot.get("initialAngleMin")), _v3(rot.get("initialAngleMax"))],
		"spin": [_v3(rot.get("angleMin")), _v3(rot.get("angleMax"))],
		"whd": [_v3(size.get("whdMin")), _v3(size.get("whdMax"))],
		"bounce": _k(col.get("bounciness")) / 100.0 if not col.is_empty() else Vector4(BOUNCE, BOUNCE, 0, 0),
		"dirvar": _k(col.get("bounceDirVar")) if not col.is_empty() else Vector4.ZERO,
		"rest": float((col.get("params", {}) as Dictionary).get("restSpeed", REST_SPEED)) if not col.is_empty() else REST_SPEED,
		"mw": mw.get("mtxWeight") as PtfxCurve if mw.get("mtxWeight") is PtfxCurve else null}

static func _v3(c: Variant) -> Vector3:
	var v := _k(c as PtfxCurve) if c is PtfxCurve else Vector4.ZERO
	return Vector3(v.x, v.y, v.z)

## GTA (x, y, z) -> Godot (x, z, -y)
static func _g(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, -v.y)

static func _mesh(model: String) -> Mesh:
	if _meshes.has(model):
		return _meshes[model]
	var m: Mesh = null
	var rec: Dictionary = (_shells().get("drawables", {}) as Dictionary).get(model, {})
	if rec.has("glb"):
		var n := HeldWeapon.load_glb(str(rec["glb"]))
		if n != null:
			for mi in n.find_children("*", "MeshInstance3D", true, false):
				m = ((mi as MeshInstance3D).mesh as Mesh).duplicate() as Mesh
				break
			n.free()
	if m != null:
		# the materials (WeaponMaterials: the casing shader's specular) with the dither fade on
		for si in m.get_surface_count():
			var mat := m.surface_get_material(si)
			if mat is ShaderMaterial:
				var own := (mat as ShaderMaterial).duplicate() as ShaderMaterial
				own.set_shader_parameter("mm_fade", true)
				m.surface_set_material(si, own)
		var ext := m.get_aabb().size
		var ax := 0 if ext.x >= ext.y and ext.x >= ext.z else (1 if ext.y >= ext.z else 2)
		var long := ext[ax]
		var across := (ext.x + ext.y + ext.z - long) * 0.25   # half the mean of the other two sides
		_lengths[model] = [long, ax, across]
	_meshes[model] = m
	return m

## Ejects one case of `effect` from the eject port. fx_at: the effect's frame as PtfxManager.start takes it
## (WeaponData.fx_xform on Gun_VFX_Eject); gun_vel: the weapon's velocity (m/s); attach: the weapon's model (the
## MatrixWeight frame). `info`: the weapon's (its WeaponSettings ShellCasing slot picks the casing sound per bounce:
## WeaponAudio).
func eject(effect: String, fx_at: Transform3D, gun_vel := Vector3.ZERO, info: Dictionary = {}, attach: Node3D = null) -> bool:
	var d := case_def(effect)
	if d.is_empty():
		return false
	var model := str(d["model"])
	var mesh := _mesh(model)
	if mesh == null:
		return false
	# the effect's GTA frame in Godot: +X = at.x, +Y = -at.z, +Z = at.y (PtfxInstance.to_gta_xform)
	var bx := fx_at.basis.x
	var by := -fx_at.basis.z
	var bz := fx_at.basis.y
	var st: Vector3 = d["start"]
	var p0: Vector3 = fx_at.origin + bx * st.x + by * st.y + bz * st.z
	var t: Vector3 = d["target"]
	var r: Vector3 = d["target_r"]
	t += Vector3(_rng.randf_range(-r.x, r.x), _rng.randf_range(-r.y, r.y), _rng.randf_range(-r.z, r.z))
	if not bool(d["target_point_relative"]):
		t -= st
	var dir := bx * t.x + by * t.y + bz * t.z
	var sp: Vector2 = d["speed"]
	var ih: Vector2 = d["inherit"]
	var v := dir * _rng.randf_range(sp.x, sp.y) + gun_vel * _rng.randf_range(ih.x, ih.y)
	var a0: Array = d["angle0"]
	var ang := Vector3(_rng.randf_range(a0[0].x, a0[1].x), _rng.randf_range(a0[0].y, a0[1].y), _rng.randf_range(a0[0].z, a0[1].z))
	var spn: Array = d["spin"]
	var w := Vector3(_rng.randf_range(spn[0].x, spn[1].x), _rng.randf_range(spn[0].y, spn[1].y), _rng.randf_range(spn[0].z, spn[1].z))
	var whd: Array = d["whd"]
	var width := lerpf((whd[0] as Vector3).x, (whd[1] as Vector3).x, _rng.randf()) * float(d["size_scalar"])
	var lr: Array = _lengths.get(model, [0.3, 1, 0.06])
	var s := width / maxf(float(lr[0]), 1e-4) if width > 0.0 else 1.0
	var ac: Array = d["acc"]
	var dm: Array = d["damp"]
	var b: Vector4 = d["bounce"]
	var lf: Vector2 = d["life"]
	var floor_y := -INF
	_q.from = p0
	_q.to = p0 + Vector3.DOWN * 3.0
	var hit := get_world_3d().direct_space_state.intersect_ray(_q)
	if not hit.is_empty():
		floor_y = (hit["position"] as Vector3).y
	# the case model's frame: the effect's (GTA axes -> Godot), turned by the initial angles
	var c: Dictionary = _pool[_next]
	_next = (_next + 1) % MAX_CASES
	c["on"] = true
	c["model"] = model
	c["p"] = p0
	c["v"] = v
	c["r"] = fx_at.basis.orthonormalized() * Basis.from_euler(_g(ang) * PI / 180.0)
	c["w"] = _g(w) * PI / 180.0
	c["age"] = 0.0
	c["life"] = _rng.randf_range(lf.x, lf.y)
	c["rate"] = float(d["rate"])
	c["s"] = s
	c["floor"] = floor_y
	c["acc"] = _g((ac[0] as Vector3).lerp(ac[1], _rng.randf()))
	c["damp"] = _g((dm[0] as Vector3).lerp(dm[1], _rng.randf())).abs()
	c["bounce"] = _rng.randf_range(b.x, maxf(b.x, b.y))
	c["dirvar"] = _rng.randf_range((d["dirvar"] as Vector4).x, maxf((d["dirvar"] as Vector4).x, (d["dirvar"] as Vector4).y))
	c["rest"] = float(d["rest"])
	c["resting"] = false
	c["info"] = info
	c["hits"] = 0
	c["att"] = attach if attach != null and d["mw"] != null else null
	c["prev"] = attach.global_transform if attach != null else Transform3D()
	c["mw"] = d["mw"]
	c["mwk"] = _rng.randf()
	c["rad"] = float(lr[2]) * s
	c["axis"] = int(lr[1])
	return true

func _ensure_mm(model: String) -> MultiMeshInstance3D:
	if _mm.has(model):
		return _mm[model]
	var mmi := MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _mesh(model)
	mm.instance_count = MAX_CASES
	mm.visible_instance_count = 0
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.extra_cull_margin = 1000.0
	add_child(mmi)
	_mm[model] = mmi
	return mmi

## The rest pose: the case on its side (its long axis level, its spin about that axis kept), its radius above the
## ground.
static func _lay(r: Basis, axis: int) -> Basis:
	var l := r[axis].normalized()
	l.y = 0.0
	if l.length_squared() < 1e-6:
		l = Vector3.RIGHT
	l = l.normalized()
	var other := (axis + 1) % 3
	var o := r[other]
	o -= l * o.dot(l)
	if o.length_squared() < 1e-6:
		o = Vector3.UP
	o = o.normalized()
	var out := Basis()
	out[axis] = l * r[axis].length()
	out[other] = o * r[other].length()
	out[(axis + 2) % 3] = l.cross(o) * r[(axis + 2) % 3].length()
	return out

func _process(delta: float) -> void:
	for c in _pool:
		if not bool(c["on"]):
			continue
		var dt := delta * float(c["rate"])
		c["age"] = float(c["age"]) + dt
		if float(c["age"]) >= float(c["life"]):
			c["on"] = false
			c["att"] = null
			continue
		var att: Variant = c["att"]
		if att != null and is_instance_valid(att) and (att as Node3D).is_inside_tree():
			# MatrixWeight: the case carried along with the weapon by the rule's weight at this point of its life
			var now: Transform3D = (att as Node3D).global_transform
			var cur: PtfxCurve = c["mw"]
			var mv := cur.at(float(c["age"]) / maxf(float(c["life"]), 1e-3))
			var wgt := clampf(lerpf(mv.x, mv.y, float(c["mwk"])), 0.0, 1.0)
			if wgt > 0.0 and not bool(c["resting"]):
				var dlt := now * (c["prev"] as Transform3D).affine_inverse()
				c["p"] = (c["p"] as Vector3).lerp(dlt * (c["p"] as Vector3), wgt)
				c["v"] = (c["v"] as Vector3).lerp(dlt.basis * (c["v"] as Vector3), wgt)
				c["r"] = Basis(Quaternion.IDENTITY.slerp(dlt.basis.get_rotation_quaternion(), wgt)) * (c["r"] as Basis)
			c["prev"] = now
		elif att != null:
			c["att"] = null
		if not bool(c["resting"]):
			var v: Vector3 = c["v"]
			v += (c["acc"] as Vector3) * dt
			v -= v * (c["damp"] as Vector3) * clampf(dt, 0.0, 1.0)
			var p: Vector3 = (c["p"] as Vector3) + v * dt
			var fl := float(c["floor"]) + float(c["rad"])
			if p.y < fl:
				p.y = fl
				if absf(v.y) > 0.4 and not (c["info"] as Dictionary).is_empty():
					WeaponAudio.play_shell(self, c["info"], p, int(c["hits"]), absf(v.y))
				c["hits"] = int(c["hits"]) + 1
				# bounce: the normal part reflected x bounciness, the direction scattered by bounceDirVar
				var dv := float(c["dirvar"])
				v = Vector3(v.x, -v.y, v.z) * float(c["bounce"])
				if dv > 0.0:
					v += Vector3(_rng.randf_range(-dv, dv), 0.0, _rng.randf_range(-dv, dv)) * v.length()
				c["w"] = (c["w"] as Vector3) * 0.5
				if v.length() < float(c["rest"]):
					c["resting"] = true
					v = Vector3.ZERO
					c["r"] = _lay(c["r"], int(c["axis"]))
			c["v"] = v
			c["p"] = p
			var w: Vector3 = c["w"]
			if w.length_squared() > 1e-6 and not bool(c["resting"]):
				# about the case's own axes
				c["r"] = ((c["r"] as Basis) * Basis.from_euler(w * dt)).orthonormalized()
	for m in _mm:
		_counts[m] = 0
	for c in _pool:
		if not bool(c["on"]):
			continue
		var mmi := _ensure_mm(str(c["model"]))
		var n := int(_counts.get(c["model"], 0))
		var k := float(c["age"]) / maxf(float(c["life"]), 1e-3)
		var fade := 1.0 if k < FADE_FROM else clampf((1.0 - k) / (1.0 - FADE_FROM), 0.0, 1.0)
		mmi.multimesh.set_instance_transform(n, Transform3D((c["r"] as Basis) * Basis.from_scale(Vector3.ONE * float(c["s"])), c["p"]))
		mmi.multimesh.set_instance_custom_data(n, Color(fade, 0.0, 0.0, 0.0))
		_counts[c["model"]] = n + 1
	for m in _mm:
		(_mm[m] as MultiMeshInstance3D).multimesh.visible_instance_count = int(_counts.get(m, 0))

## Cases in flight or at rest (tests, captures).
func live_count() -> int:
	var n := 0
	for c in _pool:
		if bool(c["on"]):
			n += 1
	return n
