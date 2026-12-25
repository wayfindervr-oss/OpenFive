class_name ScriptPed
extends Node3D
## A ped a mission script creates (CREATE_PED), streamed by model name from
## gamedata/peds/<model>/ (converter/export_mission.py, gta5/pedexport.py):
## the model's skeleton and one glTF part per component drawable, assembled
## on one Skeleton3D for the current outfit (SET_PED_COMPONENT_VARIATION),
## with GTA ped materials (PedMaterials) and the drawable's texture variation.
##
## The node's origin is between the feet; the GTA ped root (the entity's
## coordinates, a sync scene's mover) is root_height above it. The ped faces
## -Z (GTA +Y) like every exported ped.
##
## Visuals are built when the node enters the tree (or by build()), so a
## headless script run keeps logical peds that still answer the variation
## queries from the model's own data.
##
## Animation: pose_clip(dict, clip, t) poses the skeleton at t seconds of an
## exported clip (ClipDicts), on an AnimationPlayer in manual mode, so the
## caller (ScriptHost: TASK_PLAY_ANIM, synchronized scenes) owns the timing.
##
## Locomotion: locomote(speed, dt) plays the movement clip set's idle / walk /
## run / sprint clips (move_m@generic, move_f@generic for female peds;
## gamedata/anims) blended by ground speed, with the clips' own mover speeds as
## the blend points (walk 1.74, run 4.74, sprint 7.06 m/s for the male set), so
## a ped moved along a route (TASK_FOLLOW_WAYPOINT_RECORDING) strides at the
## pace it moves instead of sliding. pose_clip() / stop_clip() take over again.
##
## LODs: each drawable has its high, medium and low LOD (parts/<d>@med.glb ...);
## the ped draws the LOD for its distance to the active camera with the game's
## switch distances (ped.json lod_distances: visualsettings.dat, high to 25 m,
## medium to 50 m, low beyond), checked 4 times a second (auto_lod), or the one
## set_lod() picks. A LOD a drawable lacks falls back to the next higher one.

const PEDS_DIR := "res://gamedata/peds"

static var _manifests := {}  # model -> Dictionary ({} when not exported)
static var _parts := {}      # glb path -> Node3D template (null when unreadable)

var model_name := ""
var manifest: Dictionary = {}
var outfit := {}             # component index -> [drawable, texture, palette]
var root_height := 1.0
var visual: Node3D           # glTF root, lifted by root_height
var skeleton: Skeleton3D
var anim_player: AnimationPlayer
var part_meshes := {}        # component index -> Array[MeshInstance3D]
var built := false
var current_clip := ""       # "dict/clip" posed last
var facial_player: AnimationPlayer  # the body clip's baked facial clip (FACIAL_* / FB_* bones only)
var lod := "high"            # the LOD drawn ("high" / "med" / "low")
var auto_lod := true         # pick the LOD by distance to the active camera
var _lod_wait := 0.0
const LOD_CHECK := 0.25      # seconds between distance checks
const LODS := ["high", "med", "low"]
const LOCO_CLIPS := ["idle", "walk", "run", "sprint"]
static var _loco_speeds := {}  # movement dict -> {clip: m/s} (from the clips' mover)
var loco_tree: AnimationTree   # idle / walk / run / sprint blended by speed (locomote)
var loco_dict := ""

## The exported manifest of a ped model ({} when the model is not exported).
static func model_manifest(model: String) -> Dictionary:
	var m := model.to_lower()
	if _manifests.has(m):
		return _manifests[m]
	var t := FileAccess.get_file_as_string(PEDS_DIR.path_join(m).path_join("ped.json"))
	var doc = JSON.parse_string(t) if not t.is_empty() else null
	_manifests[m] = doc if doc is Dictionary else {}
	return _manifests[m]

static func exists(model: String) -> bool:
	return not model_manifest(model).is_empty()

# -- streaming and release (memory round 10-31) -------------------------------------------------------------------
## The 10-29 session's script peds (the clothes store's s_f_y_shop_low, a_m_y_stbla_02) loaded their 12-21 textures
## on the main thread when CREATE_PED built them ("texture loaded on the main thread (not preloaded)", 340 ms in one
## frame). HAS_MODEL_LOADED for a ped model now waits for its default outfit's textures, streamed through ClipFeed
## (prefetch), as the game's REQUEST_MODEL streams the model before CREATE_PED may use it. And nothing let a script
## ped model go: its textures (PedMaterials' cache) and its glTF part templates stayed for the session. A model with
## no ScriptPed left is released after a while (trim(), MemBudget).

static var _live := {}        ## model -> ScriptPeds of it built and not freed
static var _idle_since := {}  ## model -> msec its last ScriptPed was freed (trim)
static var released := 0      ## models let go (memory prints)

## The textures the outfit draws (component -> [drawable, texture]; every slot's 0 / 0 when empty) at `lod_name`:
## the files PedMaterials.build loads for it (slot_meshes' material descriptions, without the glTF).
static func outfit_textures(model: String, comps := {}, lod_name := "high", only_c := -1) -> PackedStringArray:
	var out := PackedStringArray()
	var man := model_manifest(model)
	var tex_dir := PEDS_DIR.path_join(model.to_lower()).path_join("tex")
	for cs in man.get("components", {}):
		if only_c >= 0 and int(cs) != only_c:
			continue
		var o: Array = comps.get(int(cs), [0, 0])
		var ds: Array = man["components"][cs].get("drawables", [])
		var d: int = o[0]
		if d < 0 or d >= ds.size() or not (ds[d] as Dictionary).has("glb"):
			continue
		var dd: Dictionary = ds[d]
		var li := LODS.find(lod_name)
		while li > 0:
			var le: Dictionary = dd.get("lods", {}).get(LODS[li], {})
			if le.has("glb") or bool(le.get("empty", false)):
				dd = {"materials": le.get("materials", {}), "diffuse_slot": le.get("diffuse_slot", []),
					"textures": dd.get("textures", [])}
				break
			li -= 1
		var texs: Array = dd.get("textures", [])
		var t: int = o[1]
		var tex_file = texs[t] if t >= 0 and t < texs.size() else null
		var mats: Dictionary = dd.get("materials", {})
		for key in mats:
			var desc: Dictionary = mats[key]
			if bool(desc.get("hidden", false)):
				continue
			for k in ["diffuse", "normal", "spec"]:
				if not desc.has(k):
					continue
				var f: String = tex_file if k == "diffuse" and tex_file != null and key in dd.get("diffuse_slot", []) else str(desc[k])
				var p := tex_dir.path_join(f)
				if not out.has(p):
					out.append(p)
	return out

## Streams the textures `paths` into PedMaterials' cache: true once every one is in (a missing file counts as in).
static var _tex_absent := {}   ## texture paths with no imported resource (asked every frame by a polling script: once)

static func prefetch_textures(paths: PackedStringArray) -> bool:
	var all_in := true
	for p in paths:
		if PedMaterials._textures.has(p) or _tex_absent.has(p):
			continue
		match ClipFeed.state(p):
			ClipFeed.DONE:
				var tex := ClipFeed.take(p) as Texture2D
				if tex != null:
					PedMaterials._textures[p] = tex
				else:
					# a failed load (missions round 25: ig_drfriedlander's PNGs, exported and not imported yet) is absent,
					# as a missing file is: requested again each poll it failed again, and HAS_MODEL_LOADED never turned
					# true (drf1 waited at stage 1 forever). PedMaterials decodes the PNG itself, as before the memory round
					_tex_absent[p] = true
				continue
			ClipFeed.QUEUED, ClipFeed.LOADING:
				all_in = false
				continue
		if not ResourceLoader.exists(p):
			_tex_absent[p] = true
			continue   # (not imported: PedMaterials decodes the PNG, as before)
		ClipFeed.want([p], "Texture2D", false, true)
		all_in = false
	return all_in

## HAS_MODEL_LOADED for a ped model: its default outfit's textures are in (requests them while not).
static func prefetch(model: String) -> bool:
	if not exists(model):
		return true
	var m := model.to_lower()
	if not _default_tex.has(m):
		_default_tex[m] = outfit_textures(m)
	var tex_in := prefetch_textures(_default_tex[m])
	if not OLD_LOCO_LIB:
		# (12-23) the clips its first steps need, on the loader threads; the model does not wait for them
		var md := movement_dict_of(model_manifest(m), m)
		for c in LOCO_CLIPS:
			ClipDicts.animation_streamed(md, c)
	return prefetch_parts(model) and tex_in

static var _default_tex := {}   ## model -> its default outfit's textures (HAS_MODEL_LOADED is polled every frame)
static var _part_tasks := {}   ## model -> [task id, {glb path: Node3D}] parsing its default outfit's parts on a worker

## The default outfit's glTF parts (every LOD), parsed on a worker into the part templates (the 10-29 shop keeper's
## CREATE_PED parsed them on the main thread: 70 ms on the desktop). True once they are in.
static func prefetch_parts(model: String) -> bool:
	var m := model.to_lower()
	var files := PackedStringArray()
	var base := PEDS_DIR.path_join(m)
	for cs in model_manifest(m).get("components", {}):
		var ds: Array = model_manifest(m)["components"][cs].get("drawables", [])
		if ds.is_empty() or not (ds[0] as Dictionary).has("glb"):
			continue
		files.append(base.path_join(str(ds[0]["glb"])))
		for l in (ds[0] as Dictionary).get("lods", {}).values():
			if (l as Dictionary).has("glb"):
				files.append(base.path_join(str(l["glb"])))
	return prefetch_files(m, files)

## The glTF parts `files` of model `m`: true once every one is a template; the missing ones are parsed on a worker (one
## task a model at a time).
static func prefetch_files(m: String, files: PackedStringArray) -> bool:
	if _part_tasks.has(m):
		var e: Array = _part_tasks[m]
		if not WorkerThreadPool.is_task_completed(int(e[0])):
			return false
		FrameProbe.wait_task(int(e[0]), "script_ped_parts")
		_part_tasks.erase(m)
		var got: Dictionary = e[1]
		for p in got:
			if not _parts.has(p):
				_parts[p] = got[p]
			elif got[p] is Node:
				(got[p] as Node).free()
	var missing := PackedStringArray()
	for path in files:
		if not _parts.has(path) and not missing.has(path):
			missing.append(path)
	if missing.is_empty():
		return true
	var out := {}
	var id := LoaderWatch.add_task(func() -> void:
		for path: String in missing:
			out[path] = _parse_part(path), false, "script ped parts " + m)
	_part_tasks[m] = [id, out]
	return false

## (12-24) An LOD switch and SET_PED_COMPONENT_VARIATION's drawables other than 0 parsed their glTF parts on the main
## thread, and the medium / low LODs' textures were read there too (likely the 769 ms of one freeway
## drive, as a robbery's peds 198 m away came). Now the part that is drawn stays until the new one is in. QC_OLD_SCRIPT_PED_LOD=1: as before.
static var OLD_LOD_READ := OS.get_environment("QC_OLD_SCRIPT_PED_LOD") == "1"

## The glTF files of an outfit's slots at a LOD (`only_c` >= 0: one slot), as slot_meshes picks them.
static func outfit_parts(model: String, comps: Dictionary, lod_name: String, only_c := -1) -> PackedStringArray:
	var out := PackedStringArray()
	var man := model_manifest(model)
	for c: int in comps:
		if only_c >= 0 and c != only_c:
			continue
		var ds: Array = man.get("components", {}).get(str(c), {}).get("drawables", [])
		var d := int(comps[c][0])
		if d < 0 or d >= ds.size() or not (ds[d] as Dictionary).has("glb"):
			continue
		var f := str(ds[d]["glb"])
		var li := LODS.find(lod_name)
		while li > 0:
			var le: Dictionary = (ds[d] as Dictionary).get("lods", {}).get(LODS[li], {})
			if bool(le.get("empty", false)):
				f = ""
				break
			if le.has("glb"):
				f = str(le["glb"])
				break
			li -= 1
		if f != "":
			out.append(PEDS_DIR.path_join(model).path_join(f))
	return out

## The outfit can be drawn at a LOD without a read on this thread (asks for what is missing).
func _lod_ready(lod_name: String) -> bool:
	var tex_in := prefetch_textures(outfit_textures(model_name, outfit, lod_name))
	return prefetch_files(model_name, outfit_parts(model_name, outfit, lod_name)) and tex_in

## The slot can: its textures are asked for here, its parts by _build_pending (an outfit's slots in one task).
func _slot_ready(c: int) -> bool:
	if not prefetch_textures(outfit_textures(model_name, outfit, lod, c)):
		return false
	if not OLD_LOD_READ:
		for p in outfit_parts(model_name, outfit, lod, c):
			if not _parts.has(p):
				return false
	return true

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and built and model_name != "":
		var n := int(_live.get(model_name, 1)) - 1
		if n > 0:
			_live[model_name] = n
		else:
			_live.erase(model_name)
			_idle_since[model_name] = Time.get_ticks_msec()

## Models with no ScriptPed for `idle_ms` let go of their cached textures and part templates (meshes and materials
## still drawn keep their own references); the player characters' models stay (the VR body wears their outfits).
## Returns the models released.
static func trim(idle_ms: int) -> int:
	var now := Time.get_ticks_msec()
	var n := 0
	for m: String in _idle_since.keys():
		if _live.has(m):
			_idle_since.erase(m)
			continue
		if now - int(_idle_since[m]) < idle_ms:
			continue
		_idle_since.erase(m)
		if m.begins_with("player_") or _part_tasks.has(m):
			continue
		var base := PEDS_DIR.path_join(m) + "/"
		for p: String in PedMaterials._textures.keys():
			if p.begins_with(base):
				PedMaterials._textures.erase(p)
		for p: String in _parts.keys():
			if p.begins_with(base):
				var s: Variant = _parts[p]
				_parts.erase(p)
				if s is Node:
					(s as Node).free()
		n += 1
	released += n
	return n

## Every exported ped model (directory names under gamedata/peds).
static func exported_models() -> PackedStringArray:
	var out := PackedStringArray()
	var d := DirAccess.open(PEDS_DIR)
	if d == null:
		return out
	for s in d.get_directories():
		if FileAccess.file_exists(PEDS_DIR.path_join(s).path_join("ped.json")):
			out.push_back(s)
	return out

## Loads the model's data and its default outfit. False when not exported.
func setup(model: String) -> bool:
	model_name = model.to_lower()
	manifest = model_manifest(model_name)
	if manifest.is_empty():
		return false
	name = "ScriptPed_" + model_name
	root_height = float(manifest.get("root_height", 1.0))
	set_default_components()
	return true

func _ready() -> void:
	if not manifest.is_empty() and not built:
		build()

func _process(delta: float) -> void:
	if built and not _pending_slots.is_empty():
		_build_pending()
	if not auto_lod or not built:
		return
	_lod_wait -= delta
	if _lod_wait > 0.0:
		return
	_lod_wait = LOD_CHECK
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam != null:
		var want := lod_for_distance(manifest, cam.global_position.distance_to(global_position))
		if want != lod and (OLD_LOD_READ or _lod_ready(want)):
			if not _lod_turn():
				_lod_wait = 0.0
				return   # (next frame again)
			var t0 := Time.get_ticks_usec()
			set_lod(want)
			FrameProbe.add("ped.script.lod", Time.get_ticks_usec() - t0)

## (12-24) One script ped a frame rebuilds its outfit at another LOD (several at once: 77-171 ms on the headset), in a
## frame with no other heavy build (FrameProbe.claim_heavy) for up to LOD_TURN_FRAMES. A new ped is built at the LOD its
## distance asks for (_first_lod): it was built at the high one and again a moment later. QC_OLD_PED_LOD_SPREAD=1: as before.
static var OLD_LOD_SPREAD := OS.get_environment("QC_OLD_PED_LOD_SPREAD") == "1"
const LOD_TURN_FRAMES := 30
static var _lod_frame := -1   ## the last frame one was rebuilt in
var _lod_held := 0            ## frames this one has waited for other builds

func _lod_turn() -> bool:
	if OLD_LOD_SPREAD:
		return true
	var f := Engine.get_process_frames()
	if f == _lod_frame:
		return false
	_lod_held += 1
	if not FrameProbe.claim_heavy() and _lod_held <= LOD_TURN_FRAMES:
		return false
	_lod_frame = f
	_lod_held = 0
	return true

## The LOD the outfit is first built at: the distance's, where its files are in; else the one set (high). A ped not
## placed yet (the cutscenes' actors enter the tree at the origin) keeps the one set.
func _first_lod() -> String:
	if OLD_LOD_SPREAD or not auto_lod or not is_inside_tree() or global_position == Vector3.ZERO:
		return lod
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return lod
	var want := lod_for_distance(manifest, cam.global_position.distance_to(global_position))
	return want if want == lod or _lod_ready(want) else lod

## The LOD the game draws a ped at `dist` metres (ped.json lod_distances; no superlod: low beyond).
static func lod_for_distance(man: Dictionary, dist: float) -> String:
	var ld: Dictionary = man.get("lod_distances", {})
	if dist <= float(ld.get("high", 25.0)):
		return "high"
	if dist <= float(ld.get("med", 50.0)):
		return "med"
	return "low"

## Draws the outfit at a LOD ("high" / "med" / "low"); rebuilds the slots when it changes.
func set_lod(l: String) -> void:
	if l == lod or not (l in LODS):
		return
	lod = l
	if built:
		for c in outfit:
			_build_slot(c)

# -- variations --------------------------------------------------------------------
func component(c: int) -> Dictionary:
	return manifest.get("components", {}).get(str(c), {})

## GET_NUMBER_OF_PED_DRAWABLE_VARIATIONS: the YMT's drawable count for the slot.
func drawable_count(c: int) -> int:
	return (component(c).get("drawables", []) as Array).size()

## GET_NUMBER_OF_PED_TEXTURE_VARIATIONS.
func texture_count(c: int, d: int) -> int:
	var ds: Array = component(c).get("drawables", [])
	return (ds[d]["textures"] as Array).size() if d >= 0 and d < ds.size() else 0

## SET_PED_DEFAULT_COMPONENT_VARIATION: drawable 0 / texture 0 of every slot.
func set_default_components() -> void:
	outfit.clear()
	for c in manifest.get("components", {}):
		outfit[int(c)] = [0, 0, 0]
	if built:
		for c in outfit:
			_build_slot(c)

## SET_PED_COMPONENT_VARIATION. Returns false when that drawable was not exported
## (the slot keeps its previous part; ScriptHost records the gap).
func set_component(c: int, d: int, t: int, palette := 0) -> bool:
	var ds: Array = component(c).get("drawables", [])
	if d < 0 or d >= ds.size():
		return false
	# a drawable that is not exported keeps the slot's current part: storing it would leave the slot
	# empty at its next rebuild (an LOD switch drew Michael as a head and hands; cutscene builder's find).
	# The script's own view of the outfit is the host's entity state, not this.
	if not bool(ds[d].get("exported", false)):
		return false
	outfit[c] = [d, t, palette]
	if built:
		# the slot keeps its part until the new one's textures and glTF part are in (never read on this thread)
		if _slot_ready(c):
			_pending_slots.erase(c)
			_build_slot(c)
		else:
			_pending_slots[c] = true
	return true

var _pending_slots := {}   ## component -> true: rebuilt once its textures are in (set_component)

func _build_pending() -> void:
	if not OLD_LOD_READ:
		var files := PackedStringArray()
		for c: int in _pending_slots:
			files.append_array(outfit_parts(model_name, outfit, lod, c))
		prefetch_files(model_name, files)
	for c: int in _pending_slots.keys():
		if _slot_ready(c):
			_pending_slots.erase(c)
			_build_slot(c)

func is_component_exported(c: int, d: int) -> bool:
	var ds: Array = component(c).get("drawables", [])
	return d >= 0 and d < ds.size() and bool(ds[d].get("exported", false))

# -- visuals -----------------------------------------------------------------------
static var sync_parses := 0   ## glTF parts parsed by their first user, in its frame (the rest: prefetch_files)
static func _part_template(path: String) -> Node3D:
	if _parts.has(path):
		return _parts[path]
	var t0 := Time.get_ticks_usec()
	_parts[path] = _parse_part(path)
	sync_parses += 1
	FrameProbe.add("ped.script.parse", Time.get_ticks_usec() - t0)
	return _parts[path]

## One glTF part as a scene (no static state touched: any thread).
static func _parse_part(path: String) -> Node3D:
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	var scene: Node3D = null
	# from a mounted pack: res:// as is (a packed file has no file system path)
	var gp := ProjectSettings.globalize_path(path)
	if doc.append_from_file(path if OS.has_feature("template") or not FileAccess.file_exists(gp) else gp, st) == OK:
		scene = doc.generate_scene(st) as Node3D
	return scene

## Builds the skeleton and the current outfit's meshes.
func build() -> bool:
	if built or manifest.is_empty():
		return built
	var base := PEDS_DIR.path_join(model_name)
	# any exported part carries the full ped skeleton: take the first as the base
	var first := ""
	for c in manifest.get("components", {}):
		for dd in manifest["components"][c]["drawables"]:
			if dd.has("glb"):
				first = dd["glb"]
				break
		if first != "":
			break
	if first == "":
		return false
	var tpl := _part_template(base.path_join(first))
	if tpl == null:
		return false
	visual = tpl.duplicate() as Node3D
	visual.name = "Model"
	visual.position.y = root_height
	add_child(visual)
	var sks := visual.find_children("*", "Skeleton3D", true, false)
	if sks.is_empty():
		return false
	skeleton = sks[0]
	skeleton.name = "Skeleton3D"
	for mi in visual.find_children("*", "MeshInstance3D", true, false):
		mi.get_parent().remove_child(mi)  # meshes come per slot below
		mi.free()
	var hb := PedHelperBones.new()
	hb.name = "HelperBones"
	skeleton.add_child(hb)
	anim_player = AnimationPlayer.new()
	anim_player.name = "Anim"
	visual.add_child(anim_player)
	anim_player.root_node = anim_player.get_path_to(skeleton.get_parent())
	anim_player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	built = true
	_live[model_name] = int(_live.get(model_name, 0)) + 1
	_idle_since.erase(model_name)
	lod = _first_lod()
	for c in outfit:
		_build_slot(c)
	return true

static var slot_builds := 0   ## (tests) component slots built
func _build_slot(c: int) -> void:
	slot_builds += 1
	for mi in part_meshes.get(c, []):
		if is_instance_valid(mi):
			mi.queue_free()
	var o: Array = outfit.get(c, [0, 0, 0])
	part_meshes[c] = slot_meshes(model_name, c, o[0], o[1], skeleton, lod)

## Meshes of one component drawable / texture of a model, skinned to `skel` (any
## skeleton of the same ped model: the parts' bone order is the YFT's, the same as
## gamedata/chars' PedAvatar, so the VR body takes script outfits this way too).
## Empty when the slot is empty or the drawable was not exported. `lod_name`: "high" (the
## default), "med" or "low"; a LOD the drawable lacks falls back to the next higher one, a stub LOD
## draws nothing.
static func slot_meshes(model: String, c: int, d: int, t: int, skel: Skeleton3D, lod_name := "high", fp_clip := false) -> Array:
	var out := []
	var man := model_manifest(model)
	var ds: Array = man.get("components", {}).get(str(c), {}).get("drawables", [])
	if d < 0 or d >= ds.size():
		return out
	var dd: Dictionary = ds[d]
	if not dd.has("glb"):
		return out  # empty slot (a stub drawable) or not exported
	var li := LODS.find(lod_name)
	while li > 0:
		var le: Dictionary = dd.get("lods", {}).get(LODS[li], {})
		if bool(le.get("empty", false)):
			return out
		if le.has("glb"):
			dd = dd.duplicate()
			dd["glb"] = le["glb"]
			dd["materials"] = le.get("materials", {})
			dd["diffuse_slot"] = le.get("diffuse_slot", [])
			break
		li -= 1
	var base := PEDS_DIR.path_join(model)
	var tpl := _part_template(base.path_join(dd["glb"]))
	if tpl == null:
		return out
	var texs: Array = dd.get("textures", [])
	var tex_file = texs[t] if t >= 0 and t < texs.size() else null
	var mats: Dictionary = dd.get("materials", {})
	var built_mats := {}
	for src in tpl.find_children("*", "MeshInstance3D", true, false):
		var t0 := Time.get_ticks_usec()
		var mi := (src as MeshInstance3D).duplicate() as MeshInstance3D
		mi.name = "%s_%d" % [dd["name"], out.size()]
		skel.add_child(mi)
		mi.skeleton = mi.get_path_to(skel)
		mi.layers |= PedLight.PED_LAYER
		var t1 := Time.get_ticks_usec()
		FrameProbe.add("ped.script.copy", t1 - t0)   # (12-24: which half of an outfit's rebuild costs is not known)
		for s in mi.mesh.get_surface_count():
			var sm := mi.mesh.surface_get_material(s)
			var key := sm.resource_name if sm else ""
			if not mats.has(key):
				continue
			var desc: Dictionary = mats[key]
			if bool(desc.get("hidden", false)):
				mi.set_surface_override_material(s, PedMaterials.hidden())
				continue
			if not built_mats.has(key):
				if tex_file != null and key in dd.get("diffuse_slot", []):
					desc = desc.duplicate()
					desc["diffuse"] = tex_file
				built_mats[key] = PedMaterials.build(desc, base.path_join("tex"), fp_clip)
			mi.set_surface_override_material(s, built_mats[key])
		FrameProbe.add("ped.script.mat", Time.get_ticks_usec() - t1)
		out.push_back(mi)
	return out

# -- animation ---------------------------------------------------------------------
## Poses the skeleton at t seconds of an exported clip. False when the clip is
## not exported or the ped has no visuals.
func pose_clip(dict_name: String, clip: String, t: float, face_t := -1.0) -> bool:
	if face_t < 0.0:
		face_t = t
	if not built:
		return false
	var lib_key := ClipDicts.lib_name(dict_name)
	if not anim_player.has_animation_library(lib_key):
		# never read on this thread: a dictionary still streaming in (or not requested yet) plays once it is in
		# (memory round 10-31: the clothes store's 48.7 s frame)
		if not ClipDicts.ready(dict_name):
			return false
		anim_player.add_animation_library(lib_key, ClipDicts.library(dict_name))
	var key := "%s/%s" % [lib_key, ClipDicts.lib_name(clip)]
	if not anim_player.has_animation(key):
		return false
	_loco_off()
	if current_clip != key:
		current_clip = key
		anim_player.play(key)
		_start_facial(dict_name, clip)
	elif _facial_pending:
		_start_facial(dict_name, clip)
	anim_player.seek(t, true)
	if facial_player != null and facial_player.is_playing():
		facial_player.seek(minf(face_t, facial_player.current_animation_length), true)
	return true

## The body clip's "<clip>_facial" (baked for this model) on its own player: it only has
## FACIAL_* / FB_* tracks, so body and face combine; it runs on the body clip's clock.
var _facial_pending := false   ## the facial clip of the current body clip is still streaming in

func _start_facial(dict_name: String, clip: String) -> void:
	var pending := [false]
	var a := ClipDicts.facial_streamed(dict_name, clip, model_name, pending)
	_facial_pending = pending[0]
	if a == null:
		if facial_player != null:
			facial_player.stop()
		return
	if facial_player == null:
		facial_player = AnimationPlayer.new()
		facial_player.name = "Facial"
		visual.add_child(facial_player)
		facial_player.root_node = facial_player.get_path_to(skeleton.get_parent())
		facial_player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
		facial_player.add_animation_library("", AnimationLibrary.new())
	var lib := facial_player.get_animation_library("")
	var key := ClipDicts.lib_name("%s__%s" % [dict_name, clip])
	if not lib.has_animation(key):
		lib.add_animation(key, a)
	facial_player.play(key)

## The movement clip set's dictionary for this ped: female peds the female generic set.
func movement_dict() -> String:
	return movement_dict_of(manifest, model_name)

static func movement_dict_of(man: Dictionary, model: String) -> String:
	var ms := str(man.get("meta", {}).get("MovementClipSet", "")).to_lower()
	var female := ms.contains("move_f@") or model.begins_with("a_f_") or model.begins_with("s_f_") \
		or model.begins_with("u_f_") or model.begins_with("g_f_") or model.begins_with("csb_f")
	return "move_f@generic" if female else "move_m@generic"

## (12-23) The walk set of a movement dictionary: its LOCO_CLIPS only. Before, a script ped's first step read the whole
## dictionary (62 / 66 clips) in the frame: 200-250 ms on the headset, twice on a freeway drive (re_muggings' two peds).
## QC_OLD_LOCO_LIB=1: as before.
const LOCO_LIB := "qc_loco"
static var OLD_LOCO_LIB := OS.get_environment("QC_OLD_LOCO_LIB") == "1"
static var _loco_libs := {}   ## movement dict -> AnimationLibrary
static func loco_library(dict_name: String) -> AnimationLibrary:
	if not _loco_libs.has(dict_name):
		var lib := AnimationLibrary.new()
		for c in LOCO_CLIPS:
			var a := ClipDicts.animation(dict_name, c)
			if a != null:
				lib.add_animation(c, a)
		_loco_libs[dict_name] = lib
	return _loco_libs[dict_name]

## Ground speed (m/s) of each locomotion clip of a movement dictionary: the clip's mover distance over
## its length; {} when the dictionary is not exported.
static func locomotion_speeds(dict_name: String) -> Dictionary:
	if _loco_speeds.has(dict_name):
		return _loco_speeds[dict_name]
	var out := {}
	for c in LOCO_CLIPS:
		var info := ClipDicts.clip_info(dict_name, c)
		if info.is_empty() or float(info.get("length", 0.0)) <= 0.0:
			continue
		var a: Array = info.get("mover_start", [0, 0, 0])
		var b: Array = info.get("mover_end", [0, 0, 0])
		out[c] = Vector2(float(b[0]) - float(a[0]), float(b[1]) - float(a[1])).length() / float(info["length"])
	_loco_speeds[dict_name] = out
	return out

## Plays the locomotion blend for a ground speed (m/s), advancing it by dt. False without visuals
## or exported locomotion clips.
func locomote(speed: float, dt: float) -> bool:
	if not built:
		return false
	if loco_tree == null and not _build_loco():
		return false
	if not loco_tree.active:
		anim_player.stop()
		current_clip = ""
		if facial_player != null:
			facial_player.stop()
		_start_idle_facial()
		loco_tree.active = true
	loco_tree.set("parameters/blend_position", speed)
	loco_tree.advance(dt)
	if facial_player != null and facial_player.is_playing():
		facial_player.advance(dt)
	return true

## Characters round 12: while locomoting, the model's facial idle when it has one (the protagonists:
## gamedata/chars/anims/facial/<model>.tres, their facial clip through their expressions, blinks included),
## so they do not hold the bind pose's open stare. Other models keep the bind face.
static var _idle_facials := {}  # model -> Animation (null: none)
func _start_idle_facial() -> void:
	if not _idle_facials.has(model_name):
		var p := "res://gamedata/chars/anims/facial/%s.tres" % model_name
		_idle_facials[model_name] = load(p) as Animation if ResourceLoader.exists(p) else null
	var a: Animation = _idle_facials[model_name]
	if a == null:
		return
	if facial_player == null:
		facial_player = AnimationPlayer.new()
		facial_player.name = "Facial"
		visual.add_child(facial_player)
		facial_player.root_node = facial_player.get_path_to(skeleton.get_parent())
		facial_player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
		facial_player.add_animation_library("", AnimationLibrary.new())
	var lib := facial_player.get_animation_library("")
	if not lib.has_animation("facial_idle"):
		lib.add_animation("facial_idle", a)
	facial_player.play("facial_idle")
	# each ped at its own point of the loop, so a group does not blink in step
	facial_player.seek(fmod(float(get_instance_id() % 997) * 0.37, a.length), true)

func _build_loco() -> bool:
	loco_dict = movement_dict()
	var sp := locomotion_speeds(loco_dict)
	if not sp.has("walk"):
		return false
	var t0 := Time.get_ticks_usec()
	var lib_key := ClipDicts.lib_name(loco_dict) if OLD_LOCO_LIB else LOCO_LIB
	if not anim_player.has_animation_library(lib_key):
		anim_player.add_animation_library(lib_key, ClipDicts.library(loco_dict) if OLD_LOCO_LIB else loco_library(loco_dict))
	FrameProbe.add("ped.loco.lib", Time.get_ticks_usec() - t0)
	var bs := AnimationNodeBlendSpace1D.new()
	bs.sync = true
	bs.min_space = 0.0
	bs.max_space = maxf(float(sp.get("sprint", sp.get("run", sp["walk"]))), 1.0)
	for c in LOCO_CLIPS:
		if not sp.has(c) or not anim_player.has_animation("%s/%s" % [lib_key, c]):
			continue
		var n := AnimationNodeAnimation.new()
		n.animation = "%s/%s" % [lib_key, c]
		bs.add_blend_point(n, 0.0 if c == "idle" else float(sp[c]), -1, StringName(c))
	loco_tree = AnimationTree.new()
	loco_tree.name = "Locomotion"
	visual.add_child(loco_tree)
	loco_tree.anim_player = loco_tree.get_path_to(anim_player)
	loco_tree.tree_root = bs
	loco_tree.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	loco_tree.active = false
	return true

func _loco_off() -> void:
	if loco_tree != null and loco_tree.active:
		loco_tree.active = false

## Back to the bind pose.
func stop_clip() -> void:
	_loco_off()
	if built and anim_player != null:
		anim_player.stop()
		if facial_player != null:
			facial_player.stop()
		current_clip = ""
		skeleton.reset_bone_poses()
