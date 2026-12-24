class_name WeaponScope
extends Node3D
## A weapon's scope (CWeaponComponentScopeInfo, e.g. the sniper rifle's default COMPONENT_AT_SCOPE_LARGE) in VR:
## the eyepiece shows the zoomed view of what the scope looks at. The game zooms the whole screen instead (its
## CameraHash camera, e.g. SNIPER_LOW_ZOOM_AIM_CAMERA) under the hud_reticle movie's sniper frame; in VR the
## headset view cannot zoom, so the picture is inside the eyepiece (VR-forced difference).
##
## Combat round 5 (the 10-18 playtest: "scopes are still unusable"):
##   * the picture is drawn at infinity: the lens's shader maps each eye's view ray through the scope camera's
##     projection (as a real scope's exit pupil does), so both eyes see one steady image that does not swim with
##     the eye relief or the 10 cm focus distance of a flat quad (round 4 drew a texture on a quad at the
##     eyepiece: double vision up close). Between scope renders the mapping uses the camera's orientation of the
##     last render, so a half-rate picture stays put in the world instead of juddering with the gun.
##   * the zoom is the camera's own (cameras.ymt, converter/weapons.py "camera": the zoom helper's MinFov..MaxFov,
##     BaseFov), scaled to the lens: the eyepiece shows VIEW_DEG of the view, the camera VIEW_DEG x fov / GAME_FOV
##     wide, so the magnification over the naked eye is the game's over its normal view (GAME_FOV / fov). The
##     right stick (VR) / mouse wheel (desktop check) zooms between them at ZOOM_RATE; the scope starts at MaxFov.
##   * the reticle is the game's: hud_reticle.gfx's reticle clip at the sniper frame (ReticuleHash SNIPER_LARGE ->
##     WEAPON_SNIPER, SNIPER_MAX -> WEAPON_SNIPER_HEAVY: by name, INFERRED), its scope mask (bg_scope) included,
##     drawn once into a texture and laid over the picture at the lens's angular size (the movie's 720 px stage
##     height = VIEW_DEG).
##   * on / off: the nearer eye within EYE_REACH behind the eyepiece and EYE_OFF_AXIS of the scope's line with the
##     view along the barrel (VIEW_CONE_DEG); off again only past the looser *_OUT limits (no flicker at the edge).
##     The scope camera renders once at setup (its pipelines compile when the weapon is drawn, not at the eye).
## Cost: one SIZE x SIZE world render every RENDER_EVERY frames, only while an eye is at the eyepiece; the reticle
## texture once. FITTED / INFERRED: VIEW_DEG, GAME_FOV, ZOOM_RATE, the eye limits (VR-forced fit to the headset).
##
## Combat round 8 (10-25: "I couldn't tell where I was aiming with the red dot sight or the ELCAN"): every optic.
## The other scopes have no CameraHash / ReticuleHash: their reticle is the scope model's own emissive quad
## (weapon_emissivestrong_alpha, a 2-4 mm mirrored 3 x 3 grid inside the sight on the w_at_scope_glass atlas: an
## orange dot with stubs on the macro / medium, a green dot on the small), drawn in the game's first-person aim at the
## weapon's FirstPersonScopeAttachmentFov (20 deg on the rifles and MGs, 25-30 on the SMGs and the grenade launcher).
## In VR that quad sat 10-15 cm from the eye with parallax, not on the shot line. Now (Kind):
##   LENS       the sniper scopes (a CameraHash camera): as above.
##   MAGNIFIED  SMALL / SMALL_02 / MEDIUM: the lens path at the weapon's own power GAME_FOV / FirstPersonScopeAttachmentFov
##              (2.5x on the MG / rifles, 1.67x on the grenade launcher; fixed, no stick zoom), VIEW_DEG_MAG wide, at
##              SIZE_MAG, no black surround (the game draws none for them), the model's reticle magnified with the
##              picture (its angle seen from EYE_RELIEF behind the scope, INFERRED).
##   REFLEX     MACRO / MACRO_02 (and any HOLO sight): 1x (VR-forced: the game zooms the screen to the attachment fov;
##              the headset view cannot zoom); the model's reticle collimated: weapon_reflex.gdshader on a quad across
##              the sight's window draws it at infinity along the shot line (no render, no per-frame work).
## The model's own reticle surface is taken out of the scope's mesh (a per-glb stripped copy) in both.
## Shots: with an eye at the optic the shot starts on that eye's line along the bore (REFLEX) or at the eyepiece
## (MAGNIFIED / LENS), so the reticle's centre is where the round goes at any range; the spread stays the weapon's
## except through the sniper scopes. Kind by name (MACRO / HOLO = reflex): INFERRED.

const SIZE := 384
const SIZE_MAG := 256          ## the magnified scopes' lens render (low resolution: a smaller window)
const VIEW_DEG_MAG := 24.0     ## a magnified scope's picture in the view, deg (VR-forced, FITTED)
const FALLBACK_ATTACH_FOV := 20.0   ## without FirstPersonScopeAttachmentFov (an older weapons pack)
const EYE_RELIEF := 0.08       ## the eye behind the scope's rear end the model's reticle is sized for, m (INFERRED)
const REFLEX_REACH := 0.5      ## a reflex sight's eye limit (no eyepiece), m (FITTED)
enum Kind { LENS, MAGNIFIED, REFLEX }
const RENDER_EVERY := 2
const VIEW_DEG := 30.0        ## the eyepiece's picture in the view, deg (VR-forced, FITTED)
const GAME_FOV := 50.0        ## the game's normal first-person view the zoom is relative to (INFERRED)
const FALLBACK_FOV := Vector2(7.5, 45.0)   ## (min, max) without the camera data (an older weapons pack)
const ZOOM_RATE := 1.2        ## natural-log units of fov per second at full stick (INFERRED)
const EYE_REACH := 0.35
const EYE_OFF_AXIS := 0.06
const EYE_OFF_AXIS_OUT := 0.09
const VIEW_CONE_DEG := 20.0
const VIEW_CONE_OUT_DEG := 30.0
const HALF_IPD := 0.032
const RETICLE_PX := 512
## The black surround of the game's sniper view (hud_reticle's bg_scope fills the screen round the scope's circle):
## a ring out to MASK_OUTER x the picture's radius (about 80 deg across) blacks out the view round the eyepiece while
## an eye is at it (VR-forced: the game blacks the whole screen; the headset's periphery is left beyond it). FITTED.
const MASK_OUTER := 3.0

var weapon: HeldWeapon
var info: Dictionary = {}
var fov_range := FALLBACK_FOV
var fov := FALLBACK_FOV.y
var _vp: SubViewport
var _cam: Camera3D
var _lens: MeshInstance3D
var _mat: ShaderMaterial
var _base := 0.04
var _frame := 0
var active := false
var _warm := 2
## desktop checks (QC_SCOPE_DESKTOP=1): the eye test runs without a headset; `zoom_input` -1..1 from the owner
var zoom_input := 0.0
var kind := Kind.LENS
var view_deg := VIEW_DEG
var mask_outer := MASK_OUTER
## the scope model's own reticle (model_reticle): centre (the scope model's frame), half (m), uv_c, uv_e, tex
var model_ret: Dictionary = {}
var _reflex: MeshInstance3D
var _sight_eye := Vector3.ZERO

static var _reticles: Dictionary = {}   ## reticle hash -> Texture2D (shared)
## missions round 30: the scope an eye is at now (LENS / MAGNIFIED: the ones with a render camera) is in this group.
## The story scripts' screen-space queries (IS_ENTITY_ON_SCREEN, IS_SPHERE_VISIBLE, GET_SCREEN_COORD_FROM_WORLD_COORD,
## GET_GAMEPLAY_CAM_FOV) read its view, as the game's zoomed screen (ScriptHost.screen_view; a group, so the script VM
## needs no compile-time reference to this class)
const SIGHTED_GROUP := "qc_sighted_scope"
static var _stripped: Dictionary = {}   ## glb -> [node path, ArrayMesh without the reticle surface, reticle dict]

## The lens and reflex shaders are files (res://scripts .gdshader files are always baked: converter/FORMATS.md
## "Shader baker"). One lens shader for every scope (combat round 6: each scope built and compiled its own, part of
## the 85 ms `weapons.scope.viewport+shader` on the headset).
const LENS_SHADER := "res://scripts/combat/weapon_scope_lens.gdshader"
const REFLEX_SHADER := "res://scripts/combat/weapon_reflex.gdshader"
static var _lens_shader: Shader
static var _reflex_shader: Shader
static func lens_shader() -> Shader:
	if _lens_shader == null:
		_lens_shader = load(LENS_SHADER) as Shader
	return _lens_shader

static func reflex_shader() -> Shader:
	if _reflex_shader == null:
		_reflex_shader = load(REFLEX_SHADER) as Shader
	return _reflex_shader

## The optic's kind from its data: a scope camera (CameraHash, cameras.ymt) is the sniper's lens; MACRO / HOLO
## sights are reflex sights; the other scopes (SMALL, MEDIUM) magnify (by name: INFERRED).
static func kind_of(ci: Dictionary) -> Kind:
	var cam_d: Dictionary = ci.get("camera", {})
	if cam_d.has("min_fov") and cam_d.has("max_fov"):
		return Kind.LENS
	var n := str(ci.get("Name", "")).to_upper()
	if "MACRO" in n or "HOLO" in n:
		return Kind.REFLEX
	return Kind.MAGNIFIED

## A magnified scope's fov on this weapon: weapons.meta FirstPersonScopeAttachmentFov (the first-person aim with a
## scope component), else FirstPersonScopeFov, else FALLBACK_ATTACH_FOV.
static func attachment_fov(winfo: Dictionary) -> float:
	var fp: Dictionary = winfo.get("first_person", {})
	for k in ["FirstPersonScopeAttachmentFov", "FirstPersonScopeFov"]:
		var v := float(fp.get(k, 0.0))
		if v > 1.0:
			return v
	return FALLBACK_ATTACH_FOV

## The scope model's own reticle: its emissive surface (weapon_emissivestrong_alpha) read once per glb and taken out
## of a copy of the mesh, which replaces this instance's (the model templates share their meshes). Returns {} when
## the model has none (the sniper scopes). centre: the quad's centre in the scope model's frame; half: its half size
## (m); uv_c: the atlas at the centre vertex; uv_e: the far edge minus the centre (u along the model's up, v across:
## the grid is mirrored about its centre); tex: the atlas.
static func model_reticle(scope_model: Node3D, glb: String) -> Dictionary:
	if not _stripped.has(glb):
		_stripped[glb] = _strip_reticle(scope_model)
	var e: Array = _stripped[glb]
	if e.is_empty():
		return {}
	var mi := scope_model.get_node_or_null(e[0] as NodePath) as MeshInstance3D
	if mi == null:
		return {}
	mi.mesh = e[1]
	return e[2]

static func _strip_reticle(scope_model: Node3D) -> Array:
	var nodes: Array = scope_model.find_children("*", "MeshInstance3D", true, false)
	if scope_model is MeshInstance3D:
		nodes.push_front(scope_model)
	for node in nodes:
		var mi := node as MeshInstance3D
		var mesh := mi.mesh as ArrayMesh
		if mesh == null:
			continue
		for si in mesh.get_surface_count():
			var m := mesh.surface_get_material(si)
			if m == null or not "emissive" in m.resource_name.to_lower() or not m is BaseMaterial3D:
				continue
			var arr := mesh.surface_get_arrays(si)
			var pos: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var uvs: Variant = arr[Mesh.ARRAY_TEX_UV]
			if pos.size() < 4 or not uvs is PackedVector2Array or (uvs as PackedVector2Array).size() != pos.size():
				continue
			var uv: PackedVector2Array = uvs
			# the quad in the scope model's frame
			var t := mi.transform
			var p := mi.get_parent()
			while p != null and p != scope_model and mi != scope_model:
				if p is Node3D:
					t = (p as Node3D).transform * t
				p = p.get_parent()
			if mi == scope_model:
				t = Transform3D()
			var bb := AABB(t * pos[0], Vector3.ZERO)
			for v in pos:
				bb = bb.expand(t * v)
			var c := bb.get_center()
			var ci := 0
			for k in pos.size():
				if (t * pos[k]).distance_to(c) < (t * pos[ci]).distance_to(c):
					ci = k
			var uc := uv[ci]
			var eu := 0.0
			var ev := 0.0
			for k in uv.size():
				var d := uv[k] - uc
				if absf(d.x) > absf(eu):
					eu = d.x
				if absf(d.y) > absf(ev):
					ev = d.y
			var ret := {"centre": c, "half": maxf(bb.size.y, bb.size.z) * 0.5, "uv_c": uc, "uv_e": Vector2(eu, ev),
				"tex": (m as BaseMaterial3D).albedo_texture, "emissive": float(m.get_meta(&"qc_emissive", 1.0))}
			# the mesh without it
			var nm := ArrayMesh.new()
			nm.resource_name = mesh.resource_name
			for sj in mesh.get_surface_count():
				if sj == si:
					continue
				nm.add_surface_from_arrays(mesh.surface_get_primitive_type(sj), mesh.surface_get_arrays(sj))
				nm.surface_set_material(nm.get_surface_count() - 1, mesh.surface_get_material(sj))
				nm.surface_set_name(nm.get_surface_count() - 1, mesh.surface_get_name(sj))
			return [scope_model.get_path_to(mi), nm, ret]
	return []

const ViewportPool := preload("res://scripts/core/viewport_pool.gd")

func setup(w: HeldWeapon, scope_model: Node3D, ci: Dictionary) -> void:
	weapon = w
	info = ci
	kind = kind_of(ci)
	var cam_d: Dictionary = ci.get("camera", {})
	if kind == Kind.LENS:
		fov_range = Vector2(float(cam_d["min_fov"]), float(cam_d["max_fov"]))
	else:
		model_ret = model_reticle(scope_model, str(ci.get("glb", "")))
		if kind == Kind.MAGNIFIED:
			var f := attachment_fov(w.info)
			fov_range = Vector2(f, f)
			view_deg = VIEW_DEG_MAG
			mask_outer = 1.0
	fov = fov_range.y
	# the scope model's box (exported in GTA axes x, y, z -> Godot x, z, -y), in the weapon model's frame
	var bb: Array = ci.get("bb", [[-0.1, -0.02, -0.02], [0.1, 0.02, 0.02]])
	var mn := Vector3(bb[0][0], bb[0][2], -bb[1][1])
	var mx := Vector3(bb[1][0], bb[1][2], -bb[0][1])
	var c := (mn + mx) * 0.5
	var r := minf(mx.y - mn.y, mx.z - mn.z) * 0.5
	_rear_x = mn.x
	if kind == Kind.REFLEX:
		_setup_reflex(scope_model, mn, mx)
		return
	var tq := Time.get_ticks_usec()
	_vp = ViewportPool.take()   # (made ahead: perf round 72 on High (12))
	var px := SIZE if kind == Kind.LENS else SIZE_MAG
	_vp.size = Vector2i(px, px)
	_vp.render_target_update_mode = SubViewport.UPDATE_ONCE   # one render now: its pipelines compile at the draw
	_vp.msaa_3d = Viewport.MSAA_DISABLED
	_vp.positional_shadow_atlas_size = 0
	_vp.mesh_lod_threshold = 2.0
	add_child(_vp)
	_cam = Camera3D.new()
	_cam.fov = _cam_fov()
	_cam.near = 0.5
	_cam.far = 2000.0
	_vp.add_child(_cam)
	_lens = MeshInstance3D.new()
	var q := QuadMesh.new()
	_base = r * 1.8
	q.size = Vector2(_base, _base)
	_lens.mesh = q
	_lens.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# the eyepiece: just behind the scope's rear end (the barrel is model +X), facing back (-X)
	_lens.position = scope_model.position + Vector3(mn.x - 0.002, c.y, c.z)
	_lens.basis = Basis(Vector3.UP, -PI * 0.5)
	_mat = ShaderMaterial.new()
	_mat.shader = lens_shader()
	_mat.set_shader_parameter("scene_tex", _vp.get_texture())
	_mat.set_shader_parameter("tan_view", tan(deg_to_rad(view_deg * 0.5)))
	_mat.set_shader_parameter("mask_outer", mask_outer)
	tq = HeldWeapon.prof("scope.viewport+shader", tq)
	if kind == Kind.LENS:
		var rt := reticle(str(ci.get("ReticuleHash", "")))
		tq = HeldWeapon.prof("scope.reticle", tq)
		if rt != null:
			_mat.set_shader_parameter("reticle_tex", rt)
			_mat.set_shader_parameter("has_reticle", 1.0)
	elif not model_ret.is_empty():
		# the model's reticle magnified with the picture: its angle from EYE_RELIEF behind the scope, times the
		# eyepiece's tangent scale (tan_view / tan_scene: the power)
		_mat.set_shader_parameter("reticle_tex", model_ret["tex"])
		_mat.set_shader_parameter("has_reticle", 1.0)
		_mat.set_shader_parameter("ret_mode", 1.0)
		_mat.set_shader_parameter("ret_emissive", float(model_ret.get("emissive", 1.0)))   # (headset round 11-02)
		_mat.set_shader_parameter("ret_uv_c", model_ret["uv_c"])
		_mat.set_shader_parameter("ret_uv_e", model_ret["uv_e"])
		_mat.set_shader_parameter("ret_tan", reticle_tan() * tan(deg_to_rad(view_deg * 0.5)) / tan(deg_to_rad(_cam_fov() * 0.5)))
	_lens.material_override = _mat
	# hidden until an eye is at the eyepiece: idle, the quad drew its dark fill (a black square on the scope, the
	# 10-18 headset playtest); the scope model's own glass shows instead
	_lens.visible = false
	weapon.model.add_child(_lens)

## tan of the model reticle's half size seen from EYE_RELIEF behind the scope's rear end (the game's first-person
## aim looks at it there: INFERRED), unmagnified
var _rear_x := 0.0
func reticle_tan() -> float:
	if model_ret.is_empty():
		return 0.0
	var cx: float = (model_ret["centre"] as Vector3).x
	return float(model_ret["half"]) / maxf(cx - _rear_x + EYE_RELIEF, 0.02)

## REFLEX: a quad across the sight's window at the reticle's plane (its glass's cross-section), drawing the model's
## reticle at infinity along the shot line. The bore and up are fixed in the quad's frame from the weapon at rest
## (HeldWeapon: model.basis = Basis(UP, 90 deg) x grip_turn, the recoil kick on top), so the shader needs no
## per-frame uniforms; under a kick the reticle moves with the sight.
func _setup_reflex(scope_model: Node3D, mn: Vector3, mx: Vector3) -> void:
	_rear_x = mn.x
	set_process(false)
	if model_ret.is_empty():
		return
	var cen: Vector3 = model_ret["centre"]
	var win := Vector2(mx.z - mn.z, mx.y - mn.y) * 0.6
	var g := _glass_section(scope_model)
	if g.x > 0.0:
		win = g
	_reflex = MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = win
	_reflex.mesh = q
	_reflex.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_reflex.position = scope_model.position + scope_model.basis * cen
	_reflex.basis = Basis(Vector3.UP, -PI * 0.5)   # facing back (-X), its x across (model +Z)
	var rest := Basis(Vector3.UP, PI * 0.5) * weapon.grip_turn * _reflex.basis
	var m := ShaderMaterial.new()
	m.shader = reflex_shader()
	m.render_priority = 2   # over the sight's glass (WeaponMaterials' blend: 1)
	m.set_shader_parameter("reticle_tex", model_ret["tex"])
	m.set_shader_parameter("bore_local", rest.inverse() * Vector3.FORWARD)
	m.set_shader_parameter("up_local", rest.inverse() * Vector3.UP)
	m.set_shader_parameter("ret_uv_c", model_ret["uv_c"])
	m.set_shader_parameter("ret_uv_e", model_ret["uv_e"])
	m.set_shader_parameter("ret_tan", reticle_tan())
	# headset round 11-02: the game's HDR on the reticle (its emissiveMultiplier, the weapons export's qc_emissive: 8 on
	# every scope; 1 with an older pack)
	m.set_shader_parameter("emissive", float(model_ret.get("emissive", 1.0)))
	_reflex.material_override = m
	weapon.model.add_child(_reflex)

## The sight glass's cross-section (its blend surface, not the reticle) in the scope model's frame: (across, up).
static func _glass_section(scope_model: Node3D) -> Vector2:
	var nodes: Array = scope_model.find_children("*", "MeshInstance3D", true, false)
	if scope_model is MeshInstance3D:
		nodes.push_front(scope_model)
	for node in nodes:
		var mesh := (node as MeshInstance3D).mesh
		if mesh == null:
			continue
		for si in mesh.get_surface_count():
			var m := mesh.surface_get_material(si)
			if m == null or not "alpha" in m.resource_name.to_lower() or "emissive" in m.resource_name.to_lower():
				continue
			var pos: PackedVector3Array = mesh.surface_get_arrays(si)[Mesh.ARRAY_VERTEX]
			if pos.is_empty():
				continue
			var bb := AABB(pos[0], Vector3.ZERO)
			for v in pos:
				bb = bb.expand(v)
			return Vector2(bb.size.z, bb.size.y)
	return Vector2.ZERO

## The reflex quad (null for the other kinds).
func reflex_quad() -> MeshInstance3D:
	return _reflex

## The reticle's centre direction (world): the shot line through the optic. REFLEX: the bore as the shader takes it
## from the quad's transform; LENS / MAGNIFIED: the eyepiece frame's forward (the scope camera's axis).
func reticle_dir() -> Vector3:
	if kind == Kind.REFLEX and _reflex != null:
		var mat := _reflex.material_override as ShaderMaterial
		return (_reflex.global_basis * (mat.get_shader_parameter("bore_local") as Vector3)).normalized()
	return -weapon.global_basis.z.normalized()

## True while an eye is at the optic (the shot then goes from it: aim_origin). LENS / MAGNIFIED: the eyepiece test
## of _process; REFLEX: tested here, at the shot (no per-frame work).
func sighted() -> bool:
	if kind != Kind.REFLEX:
		return active
	if _reflex == null:
		return false
	var eye := get_viewport().get_camera_3d() if is_inside_tree() else null
	var xr := XRServer.primary_interface != null and XRServer.primary_interface.is_initialized()
	if eye == null or not (xr or OS.get_environment("QC_SCOPE_DESKTOP") == "1"):
		return false
	var f := reticle_dir()
	if (-eye.global_basis.z.normalized()).dot(f) < cos(deg_to_rad(VIEW_CONE_OUT_DEG)):
		return false
	var best := INF
	for side in [-1.0, 1.0]:
		var e: Vector3 = eye.global_position + eye.global_basis.x.normalized() * HALF_IPD * side
		var to_eye := e - _reflex.global_position
		var along := -to_eye.dot(f)
		var off := (to_eye + f * along).length()
		if along > -0.02 and to_eye.length() < REFLEX_REACH and off < EYE_OFF_AXIS_OUT and off < best:
			best = off
			_sight_eye = e
	return best < INF

## Where a sighted shot starts (world). LENS / MAGNIFIED: on the scope's line (the camera's axis) at the eyepiece;
## REFLEX: on the sighting eye's line along the bore, level with the sight (the collimated reticle marks that line).
func aim_origin() -> Vector3:
	if kind == Kind.REFLEX:
		return aim_origin_from(_sight_eye)
	return _lens.global_position if _lens != null else weapon.muzzle_global().origin

## REFLEX: the shot's start for an eye at `eye` (world): that eye's line along the bore, at the sight's plane.
func aim_origin_from(eye: Vector3) -> Vector3:
	if _reflex == null:
		return weapon.muzzle_global().origin
	var f := reticle_dir()
	return eye + f * (_reflex.global_position - eye).dot(f)

## The reticle texture bound again as the eye comes to the eyepiece: on the headset the lens showed no reticle. The
## texture is filled a few frames after the scope is made (the movie's render read back), and a material that took the
## still-empty texture kept its placeholder there (Mobile renderer); a reticle that came out empty is built again.
## (LENS only: the other scopes' reticle is the model's atlas, loaded with it.)
func _refresh_reticle() -> void:
	if kind != Kind.LENS:
		return
	var rt := reticle(str(info.get("ReticuleHash", "")))
	var ok := rt != null and rt.get_width() > 0
	_mat.set_shader_parameter("reticle_tex", rt if ok else null)
	_mat.set_shader_parameter("has_reticle", 1.0 if ok else 0.0)

var _env_src: Environment
var _env: Environment
func _scope_env(eye: Camera3D) -> Environment:
	var src: Environment = eye.environment if eye != null and eye.environment != null else get_viewport().world_3d.environment
	if src == null:
		src = get_viewport().world_3d.fallback_environment
	if src == null:
		return null
	if src != _env_src:
		_env_src = src
		_env = src.duplicate() as Environment
		_env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
		_env.tonemap_exposure = 1.0
		_env.tonemap_white = 1.0
		_env.glow_enabled = false
	return _env

## The scope camera's fov in the lens (deg): VIEW_DEG at the game's normal view, narrower as it zooms.
## missions round 30: the scope's render camera while an eye is at it (its transform and fov: the "screen" the story
## scripts see through a scope), else null
func view_camera() -> Camera3D:
	return _cam if active and _cam != null else null

func _cam_fov() -> float:
	return clampf(view_deg * fov / GAME_FOV, 0.5, 120.0)

## The game's reticle for a ReticuleHash ("SNIPER_LARGE", "SNIPER_MAX"): hud_reticle.gfx's reticle clip stopped at
## its sniper frame, drawn once (RETICLE_PX square, the stage's centre 720 x 720) into a texture; null without the
## movie. Built in a SubViewport that frees itself after its one render.
static func reticle(hash_name: String) -> Texture2D:
	if hash_name == "":
		return null
	if _reticles.has(hash_name):
		return _reticles[hash_name]
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or GfxLibrary.movie("hud_reticle") == null:
		return null   # (not cached: the UI pack may be mounted later)
	var vp := ViewportPool.take()   # (made ahead: perf round 72 on High (12))
	vp.size = Vector2i(RETICLE_PX, RETICLE_PX)
	vp.transparent_bg = true
	vp.disable_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	var p := GfxPlayer.new()
	p.clip_to_stage = false
	vp.add_child(p)
	tree.root.add_child(vp)
	if not p.load_movie("hud_reticle"):
		vp.queue_free()
		_reticles[hash_name] = null
		return null
	p.paused = true
	var content := p.root_clip().attach_movie("CONTENT", "content", 1, null)
	var ret: Variant = content.child_by_name("reticleMC") if content != null else null
	if ret is GfxSprite:
		(ret as GfxSprite).goto_label("WEAPON_SNIPER_HEAVY" if hash_name == "SNIPER_MAX" else "WEAPON_SNIPER", false)
	p.run_queue()
	if content != null:
		content.visible = true
	if ret is GfxSprite:
		(ret as GfxSprite).visible = true
	# the stage's 720 px height onto the texture, centred; drawn once here (the player is paused: no frame loop)
	var k := float(RETICLE_PX) / 720.0
	p.scale = Vector2(k, k)
	p.position = Vector2(RETICLE_PX * 0.5 - 640.0 * k, RETICLE_PX * 0.5 - 360.0 * k)
	p.renderer.pixel_xform = p.get_global_transform_with_canvas()
	p.renderer.render(p)
	var img_tex := ImageTexture.new()
	_reticles[hash_name] = img_tex
	# copy the render into a plain texture once it is drawn (a few frames: the viewport renders on the next draw),
	# then drop the viewport and the movie
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	var state := {"left": 3, "fn": Callable()}
	state["fn"] = func() -> void:
		state["left"] = int(state["left"]) - 1
		if int(state["left"]) > 0:
			return
		RenderingServer.frame_post_draw.disconnect(state["fn"])
		var img := vp.get_texture().get_image()
		var used := img.get_used_rect() if img != null and not img.is_empty() else Rect2i()
		if used.size.x > 0 and used.size.y > 0:
			if img.get_format() != Image.FORMAT_RGBA8:
				img.convert(Image.FORMAT_RGBA8)
			img.generate_mipmaps()
			img_tex.set_image(img)
			print("[scope] reticle %s: %s, drawn %s" % [hash_name, img.get_size(), used])
		else:
			# nothing drawn (the movie not in yet, a render that did not happen): built again at the next look
			push_warning("[scope] reticle %s came out empty: rebuilt when the scope is next used" % hash_name)
			if _reticles.get(hash_name) == img_tex:
				_reticles.erase(hash_name)
		vp.queue_free()
	RenderingServer.frame_post_draw.connect(state["fn"])
	return img_tex

func _process(delta: float) -> void:
	if _lens == null:
		return
	if _warm > 0:
		_warm -= 1
		if _warm == 0:
			_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var eye := get_viewport().get_camera_3d()
	var xr := XRServer.primary_interface != null and XRServer.primary_interface.is_initialized()
	var on := false
	var dist := 0.0
	if eye != null and (xr or OS.get_environment("QC_SCOPE_DESKTOP") == "1"):
		# the nearer eye, behind the eyepiece (the lens faces back along the barrel), near the scope's line, looking
		# along it; looser limits to stay on than to come on
		var back := _lens.global_basis.z.normalized()
		var off_max := EYE_OFF_AXIS_OUT if active else EYE_OFF_AXIS
		var cone := cos(deg_to_rad(VIEW_CONE_OUT_DEG if active else VIEW_CONE_DEG))
		var looks := (-eye.global_basis.z.normalized()).dot(-back) > cone
		for side in [-1.0, 1.0]:
			var e: Vector3 = eye.global_position + eye.global_basis.x.normalized() * HALF_IPD * side
			var to_eye := e - _lens.global_position
			var along := to_eye.dot(back)
			var off := (to_eye - back * along).length()
			if looks and along > -0.02 and to_eye.length() < EYE_REACH and off < off_max:
				on = true
				var dd := maxf(along, 0.03)
				dist = dd if dist == 0.0 else minf(dist, dd)
	if on != active:
		active = on
		if on:
			add_to_group(SIGHTED_GROUP)
		else:
			remove_from_group(SIGHTED_GROUP)
		_lens.visible = on
		_mat.set_shader_parameter("live", 1.0 if on else 0.0)
		if on:
			_refresh_reticle()
		if not on:
			_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
			_lens.scale = Vector3.ONE
	if not on:
		return
	# the lens (the exit pupil's window) wide enough for VIEW_DEG at this eye relief; the shader cuts the circle
	var k := clampf(2.2 * mask_outer * dist * tan(deg_to_rad(view_deg * 0.5)) / maxf(_base, 1e-3), 1.0, 40.0)
	_lens.scale = Vector3(k, k, 1.0)
	# zoom: the camera's MinFov..MaxFov
	var z := zoom_input
	var rh = weapon.get_parent().get("player").get("right_hand") if weapon.get_parent() != null and weapon.get_parent().get("player") != null else null
	if rh is XRController3D:
		z = (rh as XRController3D).get_vector2("primary").y
	if absf(z) > 0.2:
		fov = clampf(fov * exp(-z * ZOOM_RATE * delta), fov_range.x, fov_range.y)
	var fwd := -weapon.global_basis.z.normalized()
	var b := Basis.looking_at(fwd, weapon.global_basis.y)
	_mat.set_shader_parameter("ret_inv", b.inverse())
	_frame += 1
	if _frame % RENDER_EVERY != 0:
		_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		return
	# the scope looks down the barrel from the scope's front
	_cam.global_transform = Transform3D(b, _lens.global_position + fwd * 0.5)
	_cam.fov = _cam_fov()
	# the world's environment untone-mapped (linear, exposure 1): the lens is drawn in the main view, which tone-maps
	# and exposes it with the world around it (tone-mapped twice, the picture was several stops brighter)
	_cam.environment = _scope_env(eye)
	_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	_mat.set_shader_parameter("cam_inv", b.inverse())
	_mat.set_shader_parameter("tan_scene", tan(deg_to_rad(_cam.fov * 0.5)))
