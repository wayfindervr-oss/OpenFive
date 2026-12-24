class_name AmbientPed
extends Node3D
## One ambient ped: a generic ped outfit (gamedata/population/peds/<model>/<k>,
## the same export format as the protagonists, PedMaterials for the shaders)
## with its movement clip set (idle / walk / run), scenario base clips and the
## shove reactions on one AnimationPlayer in MANUAL mode: the population
## manager advances it (so its CPU cost is measured and throttled by LOD).
##
## Behaviour (driven by PedPopulation.update):
##   WANDER    along the walk network (navmesh footpaths), corner-cutting
##   WAIT      at a crossing until its traffic light lets peds cross
##   CROSS     over the road on a crossing
##   SCENARIO  playing a scenario's base clip at its point (sit, lean, smoke, phone...)
##   SHOVED    the shove reaction after the player bumped into it, then walks
##             away from the player (AWAY) faster for a few seconds
##   DRIVER    seated in a traffic car (veh@std@ds@base sit)
##
## The node's origin is between the feet; the ped faces -Z.

enum { WANDER, WAIT, CROSS, SCENARIO, SHOVED, AWAY, DRIVER }

const ROOT := "res://gamedata/population"
const PROP_RANGE := 20.0

static var _templates := {}     ## outfit dir -> {scene: Node3D, root_height: float}
static var _libs := {}          ## dictionary name -> AnimationLibrary (clips by short name)
static var _speeds := {}        ## "<dict>/<clip>" -> mover speed

var model := ""
var outfit_dir := ""
var female := false
var movement_dict := ""
var skeleton: Skeleton3D
var player: AnimationPlayer
var body: AnimatableBody3D
var root_height := 1.0
var state := WANDER
var clip := ""
var walk_speed := 1.6
var lod := 0                     ## 0 full, 1 throttled, 2 far
var anim_accum := 0.0
var think_dt := 0.0
var meshes: Array[MeshInstance3D] = []
var helper_bones: PedHelperBones
var mesh_lods: Array = []        ## per drawable LOD (0 high, 1 med, 2 low): its meshes

# navigation (owned by PedPopulation)
var node_cur := -1
var node_next := -1
var node_prev := -1
var lateral := 0.0
var wait_t := 0.0
var state_t := 0.0
var scenario_index := -1
## the scenario point this ped was put at (PedPopulation: ped respawn under gunfire, 11-10); INF: none, or it left
## the point in its own time
var sc_home := Vector3.INF
var away_dir := Vector3.ZERO
var shove_motion := Vector3.ZERO
var cross_key := Vector2i(-1, -1)
var gone := false               ## to be released at the next despawn pass
## stability round 7: the walk nodes this wanderer passed last (PedPopulation._next_node avoids going round them
## again) and how often it came back to one anyway (a small closed loop of the walk network)
var recent := PackedInt32Array()
var loops := 0

## Builds the ped from a cached template (the glTF is parsed once per outfit).
func setup(p_model: String, p_outfit_dir: String, p_female: bool, p_movement: String) -> bool:
	if not setup_model(p_model, p_outfit_dir, p_female, p_movement):
		return false
	setup_anim()
	return true

## Play-session hitches (11-10 night): setup in its two parts, so PedPopulation can build a ped over frames with the
## model's copy made on a worker (`p_inst`: stage_clone's; null: copied here, as setup does). setup_model: the model
## under the ped, its skeleton, helper bones and LOD meshes; setup_anim: the animation player and the movement clips.
## setup() is the two in a row: the same calls in the same order as before.
func setup_model(p_model: String, p_outfit_dir: String, p_female: bool, p_movement: String, p_inst: Node3D = null) -> bool:
	model = p_model
	outfit_dir = p_outfit_dir
	female = p_female
	movement_dict = p_movement
	var t := _template(outfit_dir, model)
	if t.is_empty():
		if p_inst != null:
			p_inst.free()
		return false
	root_height = float(t["root_height"])
	var td := Time.get_ticks_usec()
	var inst: Node3D = p_inst if p_inst != null else clone_of(t["scene"] as Node3D)
	var ta := Time.get_ticks_usec()
	FrameProbe.add("ped.dup", ta - td)
	inst.name = "Model"
	inst.position.y = root_height
	add_child(inst)
	FrameProbe.add("ped.add", Time.get_ticks_usec() - ta)
	var sk := inst.find_children("*", "Skeleton3D", true, false)
	if sk.is_empty():
		return false
	skeleton = sk[0]
	face_root_rest(skeleton)
	helper_bones = PedHelperBones.new()
	helper_bones.name = "HelperBones"
	skeleton.add_child(helper_bones)
	PedHelperBones.on_pose_change_only(skeleton)
	for mi in inst.find_children("*", "MeshInstance3D", true, false):
		meshes.append(mi)
		mi.set_meta("skel_path", (mi as MeshInstance3D).skeleton)
		var ml := int(mi.get_meta("lod", 0))
		while mesh_lods.size() <= ml:
			mesh_lods.append([])
		mesh_lods[ml].append(mi)
	lod = -1
	set_lod(0)
	return true

func setup_anim() -> void:
	var inst: Node = skeleton.get_parent()
	while inst != null and inst.get_parent() != self:
		inst = inst.get_parent()
	var tan := Time.get_ticks_usec()
	player = AnimationPlayer.new()
	player.name = "Anim"
	inst.add_child(player)
	player.root_node = player.get_path_to(skeleton.get_parent())
	player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	_add_lib("loco", _loco_library())
	FrameProbe.add("ped.anim", Time.get_ticks_usec() - tan)

## (a worker thread) A copy of an outfit's template for setup_model, from a pack of its own (`ps`; null: packed
## here): [the pack, the copy]. The worker's pack is never the main thread's (_packs): a PackedScene must not be
## instantiated on two threads at once, and the main thread copies templates whenever a script asks for a ped. The
## caller runs one of these per template at a time and keeps the template alive meanwhile.
static func stage_clone(tpl: Node3D, ps: PackedScene) -> Array:
	if ps == null:
		ps = make_pack(tpl)
	var inst: Node3D = (ps.instantiate() as Node3D) if ps != null else null
	return [ps, inst]

static func make_pack(tpl: Node3D) -> PackedScene:
	for n in tpl.find_children("*", "", true, false):
		if n.owner != tpl:
			n.owner = tpl
	var ps := PackedScene.new()
	return ps if ps.pack(tpl) == OK else null

static var _packs_w := {}   ## template node's instance id -> the workers' PackedScene (main thread only)

## (main thread) An outfit's template scene, or null when it is not committed.
static func template_scene(dir: String) -> Node3D:
	var t: Dictionary = _templates.get(dir, {})
	return t.get("scene") as Node3D if not t.is_empty() else null

## Combat round 10-27 (the 10-26 playtest: "anytime someone is pulling out a gun to shoot me they do a twirl"):
## Godot's animation mixer blends every bone's rotation as a turn away from the bone's rest. The ped skeleton's
## SKEL_ROOT rests at its bind turn (180 deg about Y: the bind pose faces +Z), while every clip keys the root within
## about +-60 deg of no turn, so each clip's root is ~180 deg from the rest: the shortest turn from the rest flips
## side as a clip's root yaw crosses it, and a cross-fade between two clips on opposite sides (the walk's stride sway
## into the pistol aim's -54 deg stance; even walk into idle at some frames) swung the whole body through a full turn
## in the blend (scripts/tests/probe_gun_draw.gd: the pelvis 178 -> 163 -> 3 -> 94 -> 125 deg in 0.2 s). The root's
## rest is set to no turn (its position kept), which puts every clip's root near it and makes each blend the short
## way. A clip always keys SKEL_ROOT, so no pose changes; what read the bind pose's facing reads bind_global_rest.
static func face_root_rest(sk: Skeleton3D) -> void:
	var r := sk.find_bone("SKEL_ROOT")
	if r < 0 or sk.has_meta("qc_root_bind"):
		return
	var rest := sk.get_bone_rest(r)
	sk.set_meta("qc_root_bind", rest)
	sk.set_bone_rest(r, Transform3D(Basis(), rest.origin))
	sk.reset_bone_pose(r)

## A bone's global rest as the bind pose has it (face_root_rest moved SKEL_ROOT's rest; skeletons it did not touch
## answer get_bone_global_rest).
static func bind_global_rest(sk: Skeleton3D, bone: int) -> Transform3D:
	var g := sk.get_bone_global_rest(bone)
	if not sk.has_meta("qc_root_bind"):
		return g
	var r := sk.find_bone("SKEL_ROOT")
	var b := bone
	while b >= 0 and b != r:
		b = sk.get_bone_parent(b)
	if b != r:
		return g   # (not under the root)
	var above := sk.get_bone_global_rest(sk.get_bone_parent(r)) if sk.get_bone_parent(r) >= 0 else Transform3D()
	var bind: Transform3D = sk.get_meta("qc_root_bind")
	# the subtree's global rest with the root's rest swapped back to its bind
	return above * bind * sk.get_bone_rest(r).affine_inverse() * above.affine_inverse() * g

static func _template(dir: String, model_name: String) -> Dictionary:
	if _templates.has(dir):
		return _templates[dir]
	var t := build_template(dir, model_name)
	if not t.is_empty():
		apply_materials(t)
	_templates[dir] = t
	return t

## Perf round 72 on High (12): a ped (or hand prop) is made from its template packed once into a PackedScene and
## instantiated, not by Node.duplicate(): duplicate reads each node's property list, and a GeometryInstance3D's list asks
## the RenderingServer for its instance uniforms (instance_geometry_get_shader_parameter_list), with the render thread a
## wait for the frame in flight each time a ped was built (ped.dup up to 2.1 ms on the desktop). The pack reads the
## lists once per template; the instance is the same nodes with the same stored properties (test_perf72_high12).
## QC_PED_PACKED=0: duplicate() as before.
static var packed_clone := OS.get_environment("QC_PED_PACKED") != "0"
static var _packs := {}   ## template node's instance id -> PackedScene

static func clone_of(tpl: Node3D) -> Node3D:
	if not packed_clone:
		return tpl.duplicate() as Node3D
	var id := tpl.get_instance_id()
	var ps: PackedScene = _packs.get(id)
	if ps == null:
		# (pack keeps the nodes the root owns: every one, as duplicate() copies every child)
		for n in tpl.find_children("*", "", true, false):
			if n.owner != tpl:
				n.owner = tpl
		ps = PackedScene.new()
		if ps.pack(tpl) != OK:
			return tpl.duplicate() as Node3D
		_packs[id] = ps
	return ps.instantiate() as Node3D

static func has_template(dir: String) -> bool:
	return _templates.has(dir)

## Stability round 17: drops an outfit's template (the scene kept outside the tree) and its textures from
## PedMaterials' cache (PedPopulation.trim_pool, once no ped of the outfit is left). Peds still built from it keep
## their own references to the meshes / materials; a later spawn of the outfit preloads it again (_want_more).
## The 10-22 headset drive: 34 -> 62 templates and 499 -> 793 textures over 27 min, never released.
static var evicted := 0

static func evict_template(dir: String) -> bool:
	if not _templates.has(dir):
		return false
	var t: Dictionary = _templates[dir]
	_templates.erase(dir)
	if t.get("scene") is Node:
		_packs.erase((t["scene"] as Node).get_instance_id())
		_packs_w.erase((t["scene"] as Node).get_instance_id())
		(t["scene"] as Node).free()
	var tex_dir := ROOT.path_join(dir).path_join("tex") + "/"
	for path in PedMaterials._textures.keys():
		if String(path).begins_with(tex_dir):
			PedMaterials._textures.erase(path)
	evicted += 1
	return true

## Main thread: stores a template / library built by a worker (PedPopulation's
## preloader); the static caches are only written here and in the lazy paths.
## `t` from build_template + warm_textures on a worker: its decoded images go
## into PedMaterials' texture cache, then the materials are made here.
static func commit_template(dir: String, t: Dictionary) -> void:
	if _templates.has(dir):
		if not t.is_empty():
			(t["scene"] as Node).free()
		return
	if not t.is_empty():
		var ti := Time.get_ticks_usec()
		var imgs: Dictionary = t.get("images", {})
		for path in imgs:
			if not PedMaterials._textures.has(path):
				PedMaterials._textures[path] = ImageTexture.create_from_image(imgs[path])
		var ta := Time.get_ticks_usec()
		FrameProbe.add("tpl.images", ta - ti)
		apply_materials(t)
		FrameProbe.add("tpl.materials", Time.get_ticks_usec() - ta)
		t.erase("images")
		t.erase("resources")
	_templates[dir] = t

static func commit_library(dict_name: String, built: Array) -> void:
	if _libs.has(dict_name):
		return
	_libs[dict_name] = built[0]
	_speeds.merge(built[1])

## The outfit's scene, LODs merged, without materials (glTF parse; touches no
## static state, so a worker thread can build it): {scene, root_height, man, base}.
static func build_template(dir: String, model_name: String) -> Dictionary:
	var base := ROOT.path_join(dir)
	var man_txt := FileAccess.get_file_as_string(base.path_join("ped.json"))
	if man_txt.is_empty():
		push_error("AmbientPed: no %s/ped.json" % base)
		return {}
	var man: Dictionary = JSON.parse_string(man_txt)
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(ProjectSettings.globalize_path(base.path_join("%s.glb" % model_name)), st) != OK:
		push_error("AmbientPed: cannot read %s" % base)
		return {}
	var scene := doc.generate_scene(st) as Node3D
	var sks := scene.find_children("*", "Skeleton3D", true, false)
	if sks.is_empty():
		scene.free()
		return {}
	var skel := sks[0] as Skeleton3D
	skel.name = "Skeleton3D"
	for mi in scene.find_children("*", "MeshInstance3D", true, false):
		mi.set_meta("lod", 0)
	# the game's med / low LOD meshes of the same components, bound to the same skeleton
	var li := 1
	for lod in ["med", "low"]:
		var info: Dictionary = man.get("lod_files", {}).get(lod, {})
		if not info.is_empty():
			var d2 := GLTFDocument.new()
			var s2 := GLTFState.new()
			# the one-draw atlas version of the LOD when exported (popexport.ped_atlas_gltf)
			var glb: String = info["glb"]
			if info.has("atlas") and OS.get_environment("QC_PED_NO_ATLAS") != "1":
				glb = info["atlas"]["glb"]
			if d2.append_from_file(ProjectSettings.globalize_path(base.path_join(glb)), s2) == OK:
				var sc2 := d2.generate_scene(s2) as Node3D
				for mi in sc2.find_children("*", "MeshInstance3D", true, false):
					var m2 := mi as MeshInstance3D
					m2.owner = null
					m2.get_parent().remove_child(m2)
					m2.name = "%s_%s" % [lod, m2.name]
					m2.set_meta("lod", li)
					skel.add_child(m2)
					m2.owner = scene
					m2.skeleton = m2.get_path_to(skel)
				sc2.free()
		li += 1
	# perf round 7: the high LOD's components merged by shader variant (PedMerge; QC_PED_MERGE=0: before)
	if PedMerge.enabled:
		PedMerge.merge_high(scene, skel, man.get("materials", {}))
	return {"scene": scene, "root_height": float(man.get("root_height", 1.0)), "man": man, "base": base}

## Worker side: loads the textures the materials will use (imported ones into
## the resource cache, held in t["resources"]; PNGs decoded with mipmaps into
## t["images"] when the textures are not imported).
static func warm_textures(t: Dictionary) -> void:
	if t.is_empty():
		return
	var runtime := OS.get_environment("QC_PED_RUNTIME_TEX") == "1"
	var res := []
	var imgs := {}
	var tex_dir: String = (t["base"] as String).path_join("tex")
	for key in (t["man"] as Dictionary).get("materials", {}):
		var desc: Dictionary = t["man"]["materials"][key]
		for k in ["diffuse", "normal", "spec"]:
			if not desc.has(k):
				continue
			var path := tex_dir.path_join(desc[k])
			if imgs.has(path):
				continue
			if not runtime and ResourceLoader.exists(path):
				res.append(load(path))
			else:
				var img := Image.load_from_file(ProjectSettings.globalize_path(path))
				if img != null and not img.is_empty():
					img.generate_mipmaps()
					imgs[path] = img
	t["resources"] = res
	t["images"] = imgs

## Main thread: the template's materials (PedMaterials caches shaders / textures).
static func apply_materials(t: Dictionary) -> void:
	var scene: Node3D = t["scene"]
	var man: Dictionary = t["man"]
	var base: String = t["base"]
	var mats: Dictionary = man.get("materials", {})
	var built := {}
	for mi in scene.find_children("*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		# perf round 8: on PED_LAYER only (not layer 1 too), so the vehicles' reflection probe, which leaves
		# PED_LAYER out as the game's reflection map holds no peds, does not draw them (every light, camera and
		# decal that reached them before includes PED_LAYER)
		m.layers = PedLight.PED_LAYER
		# perf round 7: a merged high-LOD surface (PedMerge): its slots' materials in one
		if m.mesh.has_meta(PedMerge.META_SLOTS):
			var slots: Array = m.mesh.get_meta(PedMerge.META_SLOTS)
			for s in mini(m.mesh.get_surface_count(), slots.size()):
				var keys: Array = slots[s]
				var tb := Time.get_ticks_usec()
				if keys.size() == 1:
					if not built.has(keys[0]):
						built[keys[0]] = PedMaterials.build(mats[keys[0]], base.path_join("tex"))
					m.set_surface_override_material(s, built[keys[0]])
				else:
					var descs: Array = []
					for k in keys:
						descs.append(mats[k])
					m.set_surface_override_material(s, PedMaterials.build_merged(descs, base.path_join("tex")))
				FrameProbe.add("tpl.build", Time.get_ticks_usec() - tb)
			continue
		for s in m.mesh.get_surface_count():
			var src := m.mesh.surface_get_material(s)
			var key := src.resource_name if src else ""
			if not mats.has(key):
				continue
			if bool(mats[key].get("hidden", false)):
				m.set_surface_override_material(s, PedMaterials.hidden())
				continue
			if not built.has(key):
				var tb := Time.get_ticks_usec()
				built[key] = PedMaterials.build(mats[key], base.path_join("tex"))
				FrameProbe.add("tpl.build", Time.get_ticks_usec() - tb)
			m.set_surface_override_material(s, built[key])

## A library of one exported dictionary's clips (by file short name).
static func library(dict_name: String) -> AnimationLibrary:
	if _libs.has(dict_name):
		return _libs[dict_name]
	commit_library(dict_name, build_library(dict_name))
	return _libs[dict_name]

## [AnimationLibrary, {"<dict>/<clip>": mover speed}] (no static state touched).
## A population clip file: under ROOT, or a "res://" path (the seat clips of gamedata/anims: PopData._add_seat_clips)
static func clip_path(f: String) -> String:
	return f if f.begins_with("res://") else ROOT.path_join(f)

static func build_library(dict_name: String) -> Array:
	var lib := AnimationLibrary.new()
	var speeds := {}
	var clips: Dictionary = PopData.population_doc().get("clips", {}).get(dict_name, {})
	for cn in clips:
		var info: Dictionary = clips[cn]
		var a := load(clip_path(str(info["file"]))) as Animation
		if a == null:
			continue
		var short: String = str(info["file"]).get_file().get_basename()
		lib.add_animation(short, a)
		speeds["%s/%s" % [dict_name, short]] = float(info.get("mover_speed", 0.0))
	return [lib, speeds]

## idle / walk / run from the ped's movement clip set, missing ones from the
## generic set of its gender (as the clip set's fallback chain does).
func _loco_library() -> AnimationLibrary:
	var key := "loco:" + movement_dict
	if _libs.has(key):
		walk_speed = float(_speeds.get(key + "/walk", 1.6))
		return _libs[key]
	var own := library(movement_dict)
	var gen := library("move_f@generic" if female else "move_m@generic")
	var lib := AnimationLibrary.new()
	for c in ["idle", "walk", "run"]:
		var src := own if own.has_animation(c) else gen
		var dname := movement_dict if own.has_animation(c) else ("move_f@generic" if female else "move_m@generic")
		if src.has_animation(c):
			lib.add_animation(c, src.get_animation(c))
			_speeds[key + "/" + c] = float(_speeds.get("%s/%s" % [dname, c], 0.0))
	_libs[key] = lib
	walk_speed = float(_speeds.get(key + "/walk", 1.6))
	if walk_speed < 0.5:
		walk_speed = 1.6
	return lib

func _add_lib(lib_name: String, lib: AnimationLibrary) -> void:
	if not player.has_animation_library(lib_name):
		player.add_animation_library(lib_name, lib)

func speed_of(clip_key: String) -> float:
	return float(_speeds.get(clip_key, 0.0))

## Plays "<library>/<clip>" (loops are in the clips), blending over `blend` s.
func play(lib_name: String, dict_name: String, clip_name: String, blend := 0.25, from_start := false) -> void:
	if lib_name != "loco":
		_add_lib(lib_name, library(dict_name))
	var key := "%s/%s" % [lib_name, clip_name]
	if not player.has_animation(key):
		return
	if clip == key and not from_start:
		return
	clip = key
	_adv_anim = &""   # (a new play: the static-clip skip settles again)
	player.play(key, blend)
	if from_start:
		player.seek(0.0, true)

func clip_length() -> float:
	return player.current_animation_length if player.current_animation != "" else 0.0

## Advances the animation by dt (called by the manager at the LOD's rate).
##
## Main-thread round 4 (11-10): a traffic car's driver sits in one pose (veh@std@ds@base "sit" and the like: every
## track holds a single value), yet each advance wrote every bone again and with it re-sent the whole skeleton to the
## renderer (one command a bind). While a DRIVER plays a clip whose tracks are all constant, and a second of advances
## has passed since the clip (or anything played through this ped's player) changed, so any cross-fade is over, the
## advance is skipped: the pose it would write is the pose the bones hold. A static clip has no time to keep either.
## QC_OLD_PED_STATIC_ADVANCE=1: always advanced.
static var OLD_STATIC_ADVANCE := OS.get_environment("QC_OLD_PED_STATIC_ADVANCE") == "1"
const STATIC_SETTLE_S := 1.0
static var _static_clips: Dictionary = {}   ## Animation instance id -> bool
static var static_skips := 0
var _adv_anim: StringName = &""
var _adv_static := false
var _adv_settle := 0.0

## Every track of the clip holds one value (a pose): bone tracks with one key or equal keys, no other track with keys.
static func clip_is_static(a: Animation) -> bool:
	if a == null:
		return false
	var id := a.get_instance_id()
	var got = _static_clips.get(id)
	if got != null:
		return got
	var st := true
	for t in a.get_track_count():
		var n := a.track_get_key_count(t)
		if n == 0:
			continue
		var ty := a.track_get_type(t)
		if ty != Animation.TYPE_POSITION_3D and ty != Animation.TYPE_ROTATION_3D and ty != Animation.TYPE_SCALE_3D:
			st = false
			break
		var v0 = a.track_get_key_value(t, 0)
		for k in range(1, n):
			if a.track_get_key_value(t, k) != v0:
				st = false
				break
		if not st:
			break
	_static_clips[id] = st
	return st

func advance(dt: float) -> void:
	if not player:
		return
	if state == DRIVER and not OLD_STATIC_ADVANCE:
		var cur: StringName = player.current_animation
		if cur != _adv_anim:
			_adv_anim = cur
			_adv_static = cur != &"" and player.has_animation(cur) and clip_is_static(player.get_animation(cur))
			_adv_settle = STATIC_SETTLE_S
		elif _adv_static and _adv_settle <= 0.0:
			static_skips += 1
			return
		_adv_settle -= dt
	player.advance(dt)

## Drawable LOD (visualsettings ped.lod.distance.*): 0 high, 1 med, 2 low; only
## the high LOD casts shadows. A LOD missing from the export falls back to the
## next finer one.
func set_lod(l: int) -> void:
	if l == lod:
		return
	lod = l
	# the roll-bone modifier runs every frame and makes the skeleton recompute
	# every global pose: only on the high LOD (the twist is not visible beyond)
	if helper_bones:
		helper_bones.active = l == 0
	var shown := mini(l, mesh_lods.size() - 1)
	while shown > 0 and (mesh_lods[shown] as Array).is_empty():
		shown -= 1
	for k in mesh_lods.size():
		for m in mesh_lods[k]:
			var mi := m as MeshInstance3D
			mi.visible = k == shown
			# a hidden LOD's meshes leave the skeleton: every skinned mesh bound to a
			# skeleton gets its skin matrices recomputed on each pose change,
			# visible or not (3 LODs x 5-8 components per ped)
			var want: NodePath = mi.get_meta("skel_path", NodePath()) if k == shown else NodePath()
			if mi.skeleton != want:
				mi.skeleton = want
			(m as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if l == 0 \
				else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

static var _props := {}         ## glb path -> template Node3D
var prop: Node3D

## A scenario's hand prop (props/<model>.glb, the prop set's model) on the
## PH_R_Hand bone, as the game attaches scenario props; null path removes it.
## Perf round 2: a hand prop's glTF parsed on a worker (a scene chunk, never in the tree there); true once
## attach_prop will not parse it on the main thread.
static var _prop_tasks := {}   ## glb -> task id
static var _prop_out := {}     ## glb -> Node3D (worker result)
static var _prop_mutex := Mutex.new()

static func prop_ready(glb: String) -> bool:
	if _props.has(glb):
		return true
	if not _prop_tasks.has(glb):
		_prop_tasks[glb] = LoaderWatch.add_task(func() -> void:
			var doc := GLTFDocument.new()
			var st := GLTFState.new()
			var sc: Node3D = doc.generate_scene(st) if doc.append_from_file(ProjectSettings.globalize_path(ROOT.path_join(glb)), st) == OK else null
			_prop_mutex.lock()
			_prop_out[glb] = sc
			_prop_mutex.unlock(), false, "ped prop")
		return false
	if not WorkerThreadPool.is_task_completed(_prop_tasks[glb]):
		return false
	FrameProbe.wait_task(_prop_tasks[glb], "ambient_ped")
	_prop_tasks.erase(glb)
	_prop_mutex.lock()
	_props[glb] = _prop_out.get(glb)
	_prop_out.erase(glb)
	_prop_mutex.unlock()
	return true

func attach_prop(glb: String) -> void:
	detach_prop()
	if glb.is_empty() or skeleton == null:
		return
	if not _props.has(glb):
		var doc := GLTFDocument.new()
		var st := GLTFState.new()
		_props[glb] = doc.generate_scene(st) if doc.append_from_file(ProjectSettings.globalize_path(ROOT.path_join(glb)), st) == OK else null
	var tpl: Node3D = _props[glb]
	if tpl == null or skeleton.find_bone("PH_R_Hand") < 0:
		return
	var ba := BoneAttachment3D.new()
	ba.bone_name = "PH_R_Hand"
	skeleton.add_child(ba)
	var inst := clone_of(tpl)
	ba.add_child(inst)
	# hand props (cigarette, phone, cup) are a few centimetres: not drawn past
	# PROP_RANGE m and never in the shadow pass (a draw call each otherwise)
	for mi in inst.find_children("*", "MeshInstance3D", true, false):
		(mi as MeshInstance3D).visibility_range_end = PROP_RANGE
		(mi as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	prop = ba

func detach_prop() -> void:
	if prop:
		prop.queue_free()
		prop = null

## Stands the ped on the collision floor below it (the 10-20 21:05 video, 10:16-10:32: attackers off the walk network
## were held at the walk nodes' height, sunk into the road to their chests). The ray runs from GROUND_UP above the
## higher of the ped and `hint_y` (the player's floor for a fighter: a ped already sunk is found again) to GROUND_DOWN
## below the lower; other peds, vehicles and the player are passed through (only static world collision counts, a
## body made on the physics server alone included). False when there is no floor under it (beyond the streamed
## collision): the ped keeps its height.
var ground_at := Vector3.INF   ## where the last floor ray stood the ped (PedPopulation._snap_height off the network)
const GROUND_UP := 1.6
const GROUND_DOWN := 3.0
func snap_to_ground(hint_y := NAN) -> bool:
	if not is_inside_tree():
		return false
	var p := global_position
	var top := p.y if is_nan(hint_y) else maxf(p.y, hint_y)
	var bottom := p.y if is_nan(hint_y) else minf(p.y, hint_y)
	var q := PhysicsRayQueryParameters3D.create(Vector3(p.x, top + GROUND_UP, p.z), Vector3(p.x, bottom - GROUND_DOWN, p.z))
	var ex: Array[RID] = []
	if body != null:
		ex.append(body.get_rid())
	var space := get_world_3d().direct_space_state
	for i in 4:
		q.exclude = ex
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			return false
		var c: Object = hit.get("collider")
		if c == null or c is StaticBody3D:
			global_position.y = (hit["position"] as Vector3).y
			return true
		ex.append(hit["rid"])
	return false

## A capsule the player's body collides with (near peds only).
func set_collider(on: bool) -> void:
	if on and body == null:
		body = AnimatableBody3D.new()
		body.sync_to_physics = false
		var cs := CollisionShape3D.new()
		var cap := CapsuleShape3D.new()
		cap.radius = 0.28
		cap.height = 1.7
		cs.shape = cap
		cs.position.y = 0.85
		body.add_child(cs)
		add_child(body)
	elif not on and body != null:
		body.queue_free()
		body = null
