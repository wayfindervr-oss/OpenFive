extends SceneTree
## Combat round 8: a look through each optic kind on the desktop (GPU, not --headless): a target board 25 m down the
## shot line (a white post at the shot's point), the eye at the sight off its axis. Saves PNGs to QC_SHOT_DIR (default
## user://optics). The reticle should sit on the post.
##   Godot --path . --position -30000,-30000 --resolution 960x720 --script res://scripts/combat/tools/optics_shot.gd

const CASES := [
	["WEAPON_ASSAULTRIFLE", "COMPONENT_AT_SCOPE_MACRO"],
	["WEAPON_MG", "COMPONENT_AT_SCOPE_SMALL_02"],
	["WEAPON_CARBINERIFLE", "COMPONENT_AT_SCOPE_MEDIUM"],
	["WEAPON_SNIPERRIFLE", "COMPONENT_AT_SCOPE_LARGE"],
]

var _cam: Camera3D
var _out := ""

func _init() -> void:
	OS.set_environment("QC_SCOPE_DESKTOP", "1")
	_out = OS.get_environment("QC_SHOT_DIR") if OS.get_environment("QC_SHOT_DIR") != "" else ProjectSettings.globalize_path("user://optics")
	DirAccess.make_dir_recursive_absolute(_out)
	_run.call_deferred()

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _run() -> void:
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.45, 0.6, 0.8)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.6, 0.6, 0.6)
	root.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation = Vector3(-0.8, 0.4, 0.0)
	root.add_child(sun)
	_cam = Camera3D.new()
	_cam.fov = 60.0
	root.add_child(_cam)
	_cam.current = true
	for c in CASES:
		await _case(str(c[0]), str(c[1]))
	quit(0)

func _box(at: Vector3, size: Vector3, col: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var b := BoxMesh.new()
	b.size = size
	mi.mesh = b
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	mi.material_override = m
	root.add_child(mi)
	mi.global_position = at
	return mi

func _case(wname: String, cname: String) -> void:
	var h := HeldWeapon.new()
	root.add_child(h)
	if not h.setup(wname):
		return
	h.equip_component(cname)
	var s := h.scope
	# QC_SHOT_EMISSIVE=<x>: the reticle's emissive as a re-exported pack gives it (qc_emissive; headset round 11-02)
	if OS.get_environment("QC_SHOT_EMISSIVE") != "" and s.reflex_quad() != null:
		(s.reflex_quad().material_override as ShaderMaterial).set_shader_parameter("emissive", float(OS.get_environment("QC_SHOT_EMISSIVE")))
	if s.kind == WeaponScope.Kind.LENS:
		s.fov = 20.0   # zoomed in (2.5x, as the MG scope)
	h.global_transform = Transform3D(Basis.from_euler(Vector3(0.03, 0.4, 0.0)), Vector3(0.0, 1.5, 0.0))
	var fwd := -h.global_basis.z.normalized()
	var up := h.global_basis.y.normalized()
	var side := fwd.cross(up).normalized()
	var at: Vector3 = s.reflex_quad().global_position if s.kind == WeaponScope.Kind.REFLEX else s._lens.global_position
	# QC_SHOT_EYE_OFF=<m>: the eye that far right of the sight's axis (headset round 11-02: the reflex eye box)
	var off := float(OS.get_environment("QC_SHOT_EYE_OFF")) if OS.get_environment("QC_SHOT_EYE_OFF") != "" else 0.006
	var eye := at - fwd * (0.14 if s.kind == WeaponScope.Kind.REFLEX else 0.07) + side * off + up * 0.004
	# the camera is the eye (the eye test's half-IPD offsets still land within its limits)
	_cam.global_transform = Transform3D(Basis.looking_at(fwd, up), eye)
	await _frames(2)
	var o := s.aim_origin_from(eye) if s.kind == WeaponScope.Kind.REFLEX else s.aim_origin()
	var p := o + fwd * 25.0
	var board := _box(p + fwd * 0.3, Vector3(3, 3, 0.2), Color(0.2, 0.3, 0.2))
	board.look_at(p + fwd * 10.0, up)
	for k in 5:
		_box(p + fwd * 0.15 + side * (k - 2) * 0.5, Vector3(0.03, 3.0, 0.05), Color(0.8, 0.8, 0.2))   # a stripe every 0.5 m
	var post := _box(p, Vector3(0.1, 0.1, 0.1), Color.WHITE)
	await _frames(8)
	await RenderingServer.frame_post_draw
	var img := root.get_texture().get_image()
	img.save_png(_out.path_join("%s_%s.png" % [wname.to_lower(), cname.to_lower()]))
	print("[optics_shot] %s %s kind %s sighted %s -> %s" % [wname, cname, WeaponScope.Kind.keys()[s.kind], s.sighted(), _out])
	board.queue_free()
	post.queue_free()
	h.queue_free()
	await _frames(2)
