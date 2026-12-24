class_name GfxPedHeadshot
extends SubViewport
## The pause menu header's character picture: like the game, a live render of the current
## player ped's head (ui_ctx_pause_legion and every ui_pause_* reference show Trevor in his
## current clothes, frontal, on black: the ped headshot), not the CHAR_* contact picture (the
## phone's artwork). The ped comes from gamedata/chars (PedAvatar) or, when only the script-ped
## export is there, gamedata/peds (ScriptPed, default outfit); the result is registered as the
## texture <txd>/<txd> the header asks for.
##
## Light and framing (round 5): the game's headshot light rig is native code with no data file
## (the install only has the empty render-target dictionaries ped_mugshot_txds/pedmugshot_NN),
## so it is fitted on the references' 63-px picture (ui_pause_settings_03 1416..1479 x 88..151,
## variants rendered by scripts/ui/tools/headshot_probe.gd; picture MAE 39.5 -> 14.5): the face
## frontal to the camera (the head's own facing, not the body's), top of the head ~8 % and chin
## ~75 % down the picture, the picture 1.2x wider than the model (stretch_x; 1.05 at 0.65 m since round 6,
## refitted on the unsharpened references with the hair hidden: MAE 13.3 -> 11.8); lit from above
## (forehead, nose bridge and cheekbones bright, eye sockets and under the chin dark), a dim fill,
## dark matte low-contrast skin on black. The ped holds its facial idle (closed mouth, frown)
## instead of the bind pose (open mouth, teeth showing).
##
## Round 8 (critic: ours sharper, darker, scowling, framed larger): the install's render targets
## are 128 x 128 (update.rpf pedmugshot_01..08) and 64 x 64 (the rest), but the references' picture
## carries the detail of a ~40-px image stretched bilinearly into the 63-px box (the eyes, brows and
## the neck tattoo blur away). Fitted on the four references' mean picture through that pipeline
## (render, box down to N px, bilinear up to 63; framing and N free): N 38..48 (MAE 9.8-10.2, 10.4
## at 128), no horizontal stretch (zx / zy 1.02), 0.63 m, ambient 0.40 (lighter, flatter skin).
## The picture is now rendered at render_px (48, the sharp end of that range) with 8x MSAA, which the header stretches;
## exposure 0.80 (0.85 left the in-menu picture 7 % brighter than the references: R 61.4 against 57.1).
## Expression: Trevor's facial idle (facials@p_m_two@base mood_normal_1) holds a furrowed brow at
## every clip time (0..10 s, picture MAE 11.3-11.7); the bind pose (facial off) has the raised
## brows and open eyes of the references at the same error, and its mouth is closed with the hair
## drawable shown.
##
## Round 9 (critic: neutral face, darker and greener): the picture is a still (the game renders the
## headshot once). The body idle is held at idle_time and the face at Trevor's facial idle
## (mood_normal_1, the clip the player ped plays) at facial_time, so every render is the same: the
## round-8 picture followed the running idle (picture MAE 7.3..10.9 over the 29 shots, the head's
## tilt). Every mood clip of facials@p_m_two@base and @variations was baked (gta5/facial.py) and
## rendered at several times (headshot_probe, facial_file): mood_normal_1 has the lowest picture MAE
## (5.20 at 4.4 s, 5.26 at 0; mood_normal_3 5.26, the bind pose 5.50). Light, framing and idle time
## refit together by random search on the picture MAE through the box-down / bilinear-up pipeline:
## idle at 2.31 s (head forward, 8.60 -> 5.79 alone), key from the picture's left and higher (yaw
## -28.8, pitch -65.7), almost no camera fill, ambient and key a little less red than white (the
## round-8 picture was redder than the game's: R / G / B 59.5 / 44.1 / 38.4 against 57.1 / 44.7 /
## 40.6; now 57.7 / 44.2 / 41.1). Picture MAE 9.84 (mean of the r8 shots) -> 5.20; see FORMATS.md.
##
## Round 10 (critic: the game's Trevor stares, eyes wide and on the lens; ours squinted, looked down
## and was flat): the picture MAE is dominated by low frequencies, so the fit now weights the eyes
## (MAE + 1.5 x eye-band MAE + gradient MAE + 1.5 x eye-band gradient MAE + 0.5 x contrast
## differences). The eyes look at the camera (gaze_camera), lids / lashes / eye bags / forehead are
## held 78 % towards the bind pose (open eyes, raised brows) over the clip's mouth, the picture is
## rendered at 64 px with textures one mip softer. Eye-weighted error 37.8 -> 31.9, picture MAE
## 5.20 -> 4.79 (probe, against settings_07 / tabs_00).
##
##   var hs := GfxPedHeadshot.new()
##   hs.ped_name = "player_two"
##   add_child(hs)                      # renders; then
##   hs.register("CHAR_TREVOR")         # SET_CHAR_IMG("CHAR_TREVOR", ...) shows it

var ped_name := "player_two"
## framing: camera distance (m) to the point eye_drop below SKEL_Head + 0.07, vertical fov
var distance := 0.6396
var fov := 30.0
var eye_drop := 0.0157
## camera elevation above the look point (deg): the references see the top of the scalp
var cam_elev := 0.47
## camera offset to the picture's right (m), along the camera's own x axis
var cam_dx := 0.003
## the camera faces the face (the head bone's facing, its pitch included) instead of the
## horizontal
var face_pitch := true
## horizontal stretch of the picture: the game's headshot shows the face ~1.2x wider than its
## height allows (cheek to cheek / hairline to chin 0.91 against the model's 0.76), as a square
## target rendered with a narrower projection. The viewport is rendered size.y / stretch_x wide
## and the header draws it into its square box.
var stretch_x := 1.0
## light rig: key from above-front (pitch below the horizon, yaw from the camera axis), fill
## from the camera, ambient
var key_pitch := -66.74
var key_yaw := -36.56
var key_energy := 0.863
var fill_energy := 0.1458
var ambient := 0.5137
## light colours (key, ambient), round 10 fit: a little less red than white
var key_color := Color(1.0, 1.0268, 1.0893)
var ambient_color := Color(1.0, 1.1134, 1.078)
var exposure := 0.7102
## ped_hair_spiked as cut-out at this alpha (0: the avatar's soft alpha blend)
var hair_cut := 0.5
## specular of the headshot's ped materials (the references' face is matte: no forehead / nose
## highlight)
var spec_scale := 0.4633
var facial := true
## the facial clip's time (s) the picture holds
var facial_time := 4.112
## a baked facial clip (res:// .tres) held at facial_time instead of the ped's facial idle
var facial_file := ""
## the body idle's time (s) the picture holds
var idle_time := 2.2485
## the eyes look at the camera (the head's look-at rig with the head held: eyes only, and the lids
## follow them through the facial rig), raised by gaze_up degrees
var gaze_camera := true
var gaze_up := 1.56
## FACIAL_* bones whose names contain one of these held towards their rest pose by rest_weight
## after the facial clip: round 10, the lids, lashes, eye bags and forehead (brows) of the bind pose
## (open eyes, raised brows) with the clip's scowling mouth
var rest_groups: Array = ["eyelid", "eyelash", "eyesack", "forehead"]
var rest_weight := 0.7845
## component slots left out of the picture. Round 6 (unsharpened references): the game's picture
## shows the bare scalp from the hairline to the crown with only a small tuft on top; our hair_000_u
## cards cover it (at any alpha cut, hair_cut 0.3..0.9 change nothing), and without them the picture is
## closer (MAE 12.3 -> 11.8, scalp and forehead as on ui_pause_settings_03). The tuft is lost.
## Round 7: the critic reads the hairless head as a different render (the game shows dark hair at
## the temples and a tuft on the crown); hair_000_u as a 0.5 cut-out gives both back at the same
## picture error (MAE 11.88 against 11.82 hidden, headshot_probe variants).
var hide_slots: Array = []
## the picture's render size (square; the header stretches it into its 63-px box)
var render_px := 64
## texture mip bias of the picture's render (positive: softer textures at the same geometry). Round
## 10: the references' eyes and brow edges are crisp while the skin is smooth, which a 64-px render
## with textures one mip softer reproduces (48 px blurred the eyes away).
var mip_bias := 0.9726
var ped: Node3D
var _skel: Skeleton3D
var _cam: Camera3D
var _key: DirectionalLight3D
var _fill: DirectionalLight3D
var _tree: AnimationTree
var _frames := 0

## True when the ped can be rendered from this install's export.
static func available(who: String) -> bool:
	return FileAccess.file_exists("res://gamedata/chars/%s/ped.json" % who) \
		or FileAccess.file_exists("res://gamedata/peds/%s/ped.json" % who)

func _init() -> void:
	size = Vector2i(render_px, render_px)
	own_world_3d = true
	transparent_bg = false
	render_target_update_mode = SubViewport.UPDATE_ALWAYS
	msaa_3d = Viewport.MSAA_8X

func _ready() -> void:
	texture_mipmap_bias = mip_bias
	if stretch_x != 1.0:
		size.x = maxi(int(round(size.y / stretch_x)), 1)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0, 0, 0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(ambient * ambient_color.r, ambient * ambient_color.g, ambient * ambient_color.b)
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_exposure = exposure
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
	_key = DirectionalLight3D.new()
	_key.light_energy = key_energy
	_key.light_color = key_color
	add_child(_key)
	_fill = DirectionalLight3D.new()
	_fill.light_energy = fill_energy
	add_child(_fill)
	if FileAccess.file_exists("res://gamedata/chars/%s/ped.json" % ped_name):
		var P := load("res://scripts/chars/ped_avatar.gd")
		ped = P.new()
		add_child(ped)
		if not ped.load_ped(ped_name):
			return
		ped.setup_locomotion()
		ped.set_move_speed(0.0)
		# the picture is a still (the game renders the headshot once): the body idle is held at its
		# first frame and the face at facial_time, so every render (and every probe) is the same
		var tree: AnimationTree = ped.get("anim_tree")
		if tree != null:
			tree.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
			_tree = tree
		if facial and facial_file != "":
			_play_clip(facial_file, facial_time)
		elif facial and ped.has_method("play_facial"):
			ped.play_facial(facial_time)
			var fp: AnimationPlayer = ped.get("facial_player")
			if fp != null:
				fp.speed_scale = 0.0
		_skel = ped.get("skeleton")
		if not rest_groups.is_empty() and _skel != null:
			var hold := _RestHold.new()
			hold.name = "HeadshotRestHold"
			hold.weight = rest_weight
			for i in _skel.get_bone_count():
				var bn := _skel.get_bone_name(i)
				if bn.begins_with("FACIAL_"):
					for g in rest_groups:
						if bn.contains(str(g)):
							hold.bones.append(i)
							break
			_skel.add_child(hold)
			var la: Node = ped.get("look_at")
			if la != null:
				_skel.move_child(hold, la.get_index())
		if gaze_camera:
			var la2: PedLookAt = ped.get("look_at")
			if la2 != null:
				la2.head_share = 0.0
		if hair_cut > 0.0:
			_cut_hair(ped)
		if spec_scale != 1.0:
			_scale_spec(ped)
		var meshes: Dictionary = ped.get("component_meshes")
		for slot in hide_slots:
			if meshes.has(slot):
				(meshes[slot] as MeshInstance3D).visible = false
	else:
		var sp := ScriptPed.new()
		if not sp.setup(ped_name):
			return
		sp.auto_lod = false
		# the script-ped parts' bind pose faces +Z (the header showed the back of the head)
		sp.rotation.y = PI
		ped = sp
		add_child(sp)
		if not sp.build():
			return
		_skel = sp.skeleton
	_cam = Camera3D.new()
	_cam.fov = fov
	add_child(_cam)
	_cam.current = true

## Holds one frame of a baked facial clip (FACIAL_* tracks, gta5/facial.py) on its own player.
func _play_clip(path: String, at: float) -> void:
	var anim := load(path) as Animation
	var skel: Skeleton3D = ped.get("skeleton")
	if anim == null or skel == null:
		return
	var ap := AnimationPlayer.new()
	ap.name = "HeadshotFacial"
	skel.get_parent().add_child(ap)
	ap.root_node = ap.get_path_to(skel.get_parent())
	var lib := AnimationLibrary.new()
	lib.add_animation("face", anim)
	ap.add_animation_library("", lib)
	ap.speed_scale = 0.0
	ap.play("face")
	ap.seek(clampf(at, 0.0, anim.length), true)

## The headshot's own copies of the ped materials with the specular scaled by spec_scale.
func _scale_spec(p: Node3D) -> void:
	var meshes: Dictionary = p.get("component_meshes")
	for slot in meshes:
		var mi: MeshInstance3D = meshes[slot]
		for s in mi.mesh.get_surface_count():
			var m := mi.get_surface_override_material(s) as ShaderMaterial
			if m == null:
				continue
			var c := m.duplicate() as ShaderMaterial
			c.set_shader_parameter("spec_intensity", float(m.get_shader_parameter("spec_intensity")) * spec_scale)
			mi.set_surface_override_material(s, c)

## Hair as an alpha cut-out at hair_cut (same textures and parameters).
func _cut_hair(p: Node3D) -> void:
	var meshes: Dictionary = p.get("component_meshes")
	if not meshes.has("hair"):
		return
	var mi: MeshInstance3D = meshes["hair"]
	for s in mi.mesh.get_surface_count():
		var m := mi.get_surface_override_material(s) as ShaderMaterial
		if m == null or not m.shader.code.contains("depth_prepass_alpha"):
			continue
		var c := m.duplicate() as ShaderMaterial
		c.shader = PedMaterials.shader_for("cutout", false, true)
		c.set_shader_parameter("alpha_cut", hair_cut)
		c.render_priority = 0
		mi.set_surface_override_material(s, c)

func _process(_d: float) -> void:
	if _tree != null and _frames < 3:
		# the held idle frame: the tree only applies a pose from its second processed frame on
		_tree.advance(idle_time if _frames == 2 else 0.0)
	_frames += 1
	if _cam == null or _skel == null:
		return
	var bi := _skel.find_bone("SKEL_Head")
	if bi < 0:
		return
	var hp: Transform3D = _skel.global_transform * _skel.get_bone_global_pose(bi)
	var head: Vector3 = hp.origin + Vector3(0.0, 0.07 - eye_drop, 0.0)
	# the face's own forward (the idle turns the head): the bone axis closest to the ped's
	# forward (-Z); its pitch kept when face_pitch
	var fwd := Vector3(0, 0, -1)
	var best := -2.0
	for ax in [hp.basis.x, -hp.basis.x, hp.basis.y, -hp.basis.y, hp.basis.z, -hp.basis.z]:
		var a: Vector3 = (ax as Vector3).normalized()
		if a.dot(Vector3(0, 0, -1)) > best:
			best = a.dot(Vector3(0, 0, -1))
			fwd = a
	var pitch := asin(clampf(fwd.y, -1.0, 1.0)) if face_pitch else 0.0
	fwd.y = 0.0
	fwd = fwd.normalized() if fwd.length() > 0.01 else Vector3(0, 0, -1)
	var up := deg_to_rad(cam_elev) + pitch
	_cam.position = head + (fwd * cos(up) + Vector3.UP * sin(up)) * distance
	_cam.look_at(head, Vector3.UP)
	if cam_dx != 0.0:
		_cam.position += _cam.global_basis.x * cam_dx
	# lights in the camera's frame: key above-front, fill from the camera
	var back := _cam.global_basis.z
	_key.global_basis = Basis.looking_at(-back, Vector3.UP).rotated(Vector3.UP, deg_to_rad(key_yaw))
	_key.global_basis = _key.global_basis * Basis(Vector3.RIGHT, deg_to_rad(key_pitch))
	_fill.global_basis = Basis.looking_at(-back, Vector3.UP)
	if gaze_camera and ped is PedAvatar:
		# eyes on the lens, raised by gaze_up (about the camera's right axis)
		var to_cam := (_cam.global_position - head).normalized()
		(ped as PedAvatar).look_along(to_cam.rotated(_cam.global_basis.x, deg_to_rad(gaze_up)))

## Holds the listed bones towards their rest pose by weight (after the animation, before the
## look-at).
class _RestHold extends SkeletonModifier3D:
	var bones: Array[int] = []
	var weight := 1.0

	func _process_modification_with_delta(_delta: float) -> void:
		var skel := get_skeleton()
		if skel == null:
			return
		for b in bones:
			var r := skel.get_bone_rest(b)
			skel.set_bone_pose_rotation(b, skel.get_bone_pose_rotation(b).slerp(r.basis.get_rotation_quaternion(), weight))
			skel.set_bone_pose_position(b, skel.get_bone_pose_position(b).lerp(r.origin, weight))
			skel.set_bone_pose_scale(b, skel.get_bone_pose_scale(b).lerp(r.basis.get_scale(), weight))

## Makes the render the texture <txd>/<txd> (what SET_CHAR_IMG(txd, txd) loads).
func register(txd: String) -> void:
	GfxLibrary.set_texture(txd, txd, get_texture())
