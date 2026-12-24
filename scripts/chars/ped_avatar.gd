class_name PedAvatar
extends Node3D
## A protagonist built from converter/export_chars.py output (gamedata/chars/):
## the skinned default-outfit meshes on the ped skeleton, GTA ped materials, and
## the on-foot locomotion clips blended by speed in an AnimationTree.
##
##   var ped := PedAvatar.new()
##   add_child(ped)
##   ped.load_ped("player_zero")          # Michael (player_one Franklin, player_two Trevor)
##   ped.setup_locomotion()               # idle / walk / run / sprint from move_p_m_zero
##   ped.set_move_speed(1.7)              # m/s: blend position, clips matched by root-motion speed
##
## The node's origin is between the feet on the ground (the GTA ped root sits
## root_height above it). The ped faces -Z like every Godot node (GTA peds face
## +Y, which the export maps to -Z).

const CHARS_DIR := "res://gamedata/chars"
const LOCO_CLIPS: Array[String] = ["idle", "walk", "run", "sprint"]
const FIRST_PERSON_HIDDEN: Array[String] = ["head", "hair", "teef", "berd"]

var ped_name := ""
var manifest: Dictionary = {}
var model: Node3D            ## glTF scene root, lifted by root_height
var skeleton: Skeleton3D
var anim_player: AnimationPlayer
var anim_tree: AnimationTree
var clip_speeds: Dictionary = {}   ## clip -> root-motion speed (m/s)
var component_meshes: Dictionary = {}  ## slot ("head", "uppr", ...) -> MeshInstance3D
var root_height := 1.0
var helper_bones: PedHelperBones  ## roll bones (scripts/chars/ped_helper_bones.gd)
var facial_player: AnimationPlayer  ## the facial idle (FACIAL_* bones only), its own mixer
var look_at: PedLookAt  ## head / neck / eye look-at (scripts/chars/ped_look_at.gd)
## set before load_ped: the first-person body's material variant (PedMaterials
## FP_EYE_GLOBAL: neck and shoulders near the eyes are not drawn)
var fp_clip := false

## Loads gamedata/chars/<ped>/. Returns false (with an error) when not exported.
func load_ped(ped: String) -> bool:
	ped_name = ped
	var dir := CHARS_DIR.path_join(ped)
	var mf := FileAccess.open(dir.path_join("ped.json"), FileAccess.READ)
	if mf == null:
		push_error("PedAvatar: %s not exported (run converter/export_chars.py)" % dir)
		return false
	manifest = JSON.parse_string(mf.get_as_text())
	root_height = float(manifest.get("root_height", 1.0))
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	# from a mounted pack (questcity_chars.pck: the headset) the glb is read by its res:// path: a packed file has no file
	# system path
	var glb := dir.path_join("%s.glb" % ped)
	var gp := ProjectSettings.globalize_path(glb)
	var err := doc.append_from_file(glb if OS.has_feature("template") or not FileAccess.file_exists(gp) else gp, state)
	if err != OK:
		push_error("PedAvatar: cannot read %s.glb (%d)" % [ped, err])
		return false
	model = doc.generate_scene(state) as Node3D
	model.name = "Model"
	model.position.y = root_height
	add_child(model)
	var skels := model.find_children("*", "Skeleton3D", true, false)
	if skels.is_empty():
		push_error("PedAvatar: no skeleton in %s.glb" % ped)
		return false
	skeleton = skels[0]
	skeleton.name = "Skeleton3D"
	look_at = PedLookAt.new()
	look_at.name = "LookAt"
	look_at.setup(manifest)
	skeleton.add_child(look_at)
	helper_bones = PedHelperBones.new()
	helper_bones.name = "HelperBones"
	helper_bones.active = OS.get_environment("QC_NO_HELPER_BONES") != "1"
	skeleton.add_child(helper_bones)
	_apply_materials(dir.path_join("tex"))
	return true

func _apply_materials(tex_dir: String) -> void:
	var mats: Dictionary = manifest.get("materials", {})
	var built: Dictionary = {}
	for node in model.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		mi.layers |= PedLight.PED_LAYER  # lit by the ped fill light (scripts/chars/ped_light.gd)
		var slot := mi.name.get_slice("_", 0)
		component_meshes[slot] = mi
		for s in mi.mesh.get_surface_count():
			var src := mi.mesh.surface_get_material(s)
			var key := src.resource_name if src else ""
			if not mats.has(key):
				continue
			if not built.has(key):
				built[key] = PedMaterials.build(mats[key], tex_dir, fp_clip)
			if bool(mats[key].get("hidden", false)):  # see charexport.HIDDEN_HAIR_ORDERS
				mi.set_surface_override_material(s, PedMaterials.hidden())
				continue
			mi.set_surface_override_material(s, built[key])

## Round 11: the simulated cloth panels' swing (model space: x out to each panel's own side, y up, z back
## against the travel; PedMaterials' vertex stage, weighted by the panels' hem weight squared). A cheap stand-in
## for the game's verlet cloth: callers set it from the ped's speed (CLOTH_SWING_PER_MS x speed).
const CLOTH_SWING_PER_MS := Vector3(0.006, 0.004, 0.022)
const CLOTH_SWING_MAX := 0.16
func set_cloth_swing(v: Vector3) -> void:
	if v.length() > CLOTH_SWING_MAX:
		v = v.normalized() * CLOTH_SWING_MAX
	for mi in component_meshes.values():
		var m := mi as MeshInstance3D
		for s in m.mesh.get_surface_count():
			var mat := m.get_surface_override_material(s) as ShaderMaterial
			if mat:
				mat.set_shader_parameter("cloth_swing", v)

## Idle gaze (round-5 fit on the 3 head shots, one global value, FORMATS.md):
## 15 deg below the ped's forward, head + neck taking 30 % of it, the eyes
## (and, through the facial rig, the lids) the rest. Round 12: 25 deg, head 20 %
## (head 5 deg as before, eyes 20 deg): the rig's lids follow the eyes down (6 deg
## per 15), which covers the top of the iris as the references' do; at 15 / 0.3 the
## lids sat above the iris (the critics' "wide-eyed stare").
const IDLE_GAZE_DOWN := 25.0
const IDLE_GAZE_HEAD := 0.2

## Starts the idle gaze (down_deg below the ped's forward; 0 = off).
func idle_gaze(down_deg: float = IDLE_GAZE_DOWN, head_share: float = IDLE_GAZE_HEAD) -> void:
	if look_at == null:
		return
	look_at.head_share = head_share
	var fwd := -global_basis.z
	look_along(fwd.rotated(global_basis.x, -deg_to_rad(down_deg)) if down_deg != 0.0 else Vector3.ZERO)

## Looks along a world direction (Vector3.ZERO: off), e.g. the idle gaze: the
## ped's forward pitched down.
func look_along(dir: Vector3) -> void:
	if look_at:
		look_at.target_point = null
		look_at.target_dir = dir

## Looks at a world point (null: off).
func look_at_point(p: Variant) -> void:
	if look_at:
		look_at.target_point = p

## Plays the ped's facial idle (anims/facial/<ped>.tres: its facial clip run
## through its component expressions by converter/gta5/facial.py) on its own
## AnimationPlayer: it only has FACIAL_* tracks, so the body animation and the
## face combine. Returns false when not exported.
func play_facial(at_time := -1.0) -> bool:
	var idx_f := FileAccess.open(CHARS_DIR.path_join("anims/index.json"), FileAccess.READ)
	if idx_f == null:
		return false
	var idx: Dictionary = JSON.parse_string(idx_f.get_as_text())
	var info: Dictionary = idx.get("facial", {}).get(ped_name, {})
	if info.is_empty():
		return false
	var anim := load(CHARS_DIR.path_join(info["file"])) as Animation
	if anim == null:
		return false
	if facial_player == null:
		facial_player = AnimationPlayer.new()
		facial_player.name = "Facial"
		model.add_child(facial_player)
		facial_player.root_node = facial_player.get_path_to(skeleton.get_parent())
		var lib := AnimationLibrary.new()
		lib.add_animation("facial_idle", anim)
		facial_player.add_animation_library("", lib)
	facial_player.play("facial_idle")
	if at_time >= 0.0:
		facial_player.seek(fmod(at_time, anim.length), true)
	return true

## Hides the head, hair, teeth and beard in the player's own view while they
## still cast shadows (first-person body; mirrors are a later step).
func set_first_person(enabled: bool) -> void:
	for slot in FIRST_PERSON_HIDDEN:
		if component_meshes.has(slot):
			var mi: MeshInstance3D = component_meshes[slot]
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY if enabled \
				else GeometryInstance3D.SHADOW_CASTING_SETTING_ON

## Loads the clips of one dictionary (anims/index.json): "own" = the ped's
## movement clip set (move_p_m_zero ...), "generic" = move_m@generic.
func load_clips(which := "own") -> AnimationLibrary:
	var idx_f := FileAccess.open(CHARS_DIR.path_join("anims/index.json"), FileAccess.READ)
	if idx_f == null:
		push_error("PedAvatar: no anims/index.json")
		return null
	var idx: Dictionary = JSON.parse_string(idx_f.get_as_text())
	var dict_name: String = idx["peds"].get(ped_name, {}).get(which, "move_m@generic")
	var info: Dictionary = idx["dictionaries"].get(dict_name, {})
	var lib := AnimationLibrary.new()
	for clip_name in info.get("clips", {}):
		var c: Dictionary = info["clips"][clip_name]
		var anim := load(CHARS_DIR.path_join(c["file"])) as Animation
		if anim == null:
			continue
		lib.add_animation(clip_name, anim)
		clip_speeds[clip_name] = float(c.get("mover_speed", 0.0))
	return lib

func _ensure_player() -> void:
	if anim_player:
		return
	anim_player = AnimationPlayer.new()
	anim_player.name = "AnimationPlayer"
	model.add_child(anim_player)
	anim_player.root_node = anim_player.get_path_to(skeleton.get_parent())

## Plays one clip (bind pose when clip is empty).
func play(clip: String, which := "own") -> void:
	_ensure_player()
	if not anim_player.has_animation_library(""):
		anim_player.add_animation_library("", load_clips(which))
	if clip.is_empty():
		anim_player.stop()
		skeleton.reset_bone_poses()
	else:
		anim_player.play(clip)

## Idle / walk / run / sprint on a 1D blend space whose points are the clips'
## own root-motion speeds, so the feet do not slide at those speeds.
func setup_locomotion(which := "own") -> void:
	_ensure_player()
	if not anim_player.has_animation_library(""):
		anim_player.add_animation_library("", load_clips(which))
	var bs := AnimationNodeBlendSpace1D.new()
	bs.min_space = 0.0
	bs.max_space = 8.0
	bs.sync = true
	for clip in LOCO_CLIPS:
		if not anim_player.has_animation(clip):
			continue
		var n := AnimationNodeAnimation.new()
		n.animation = clip
		bs.add_blend_point(n, 0.0 if clip == "idle" else float(clip_speeds.get(clip, 0.0)), -1, StringName(clip))
	anim_tree = AnimationTree.new()
	anim_tree.name = "AnimationTree"
	model.add_child(anim_tree)
	anim_tree.anim_player = anim_tree.get_path_to(anim_player)
	anim_tree.root_node = anim_tree.get_path_to(skeleton.get_parent())
	anim_tree.tree_root = bs
	anim_tree.active = true

## Horizontal speed in m/s.
func set_move_speed(v: float) -> void:
	if anim_tree:
		anim_tree.set("parameters/blend_position", clampf(v, 0.0, 8.0))

## World transform of a bone (the node's own transform when the bone is missing).
func bone_global(name_: String) -> Transform3D:
	var i := skeleton.find_bone(name_)
	return skeleton.global_transform * skeleton.get_bone_global_pose(i) if i >= 0 else global_transform
