class_name CutsceneRuntime
extends RefCounted
## The mocap cutscene the scripts drive through the CUTSCENE natives (natives_cutscene.gd):
## request -> loaded -> START_CUTSCENE -> playing on the scene clock -> finished / skipped ->
## entity hand-off. One cutscene at a time, like the game.
##
## Playback (CutsceneData): every animated object of the .cut gets an actor: the script's own
## entity when the script registered one under the object's handle (REGISTER_ENTITY_FOR_CUTSCENE),
## else one the cutscene creates (ScriptPed / prop / vehicle from the exports). Each frame every
## actor stands at scene frame x its clip's mover and plays its section clip (body and baked face)
## at the section-local time; the events of the .cut fire on the same clock: camera cuts (the view,
## CutsceneView), lights (SET_LIGHT / CLEAR_LIGHT), subtitles (to the UI as "text" / "subtitle"
## calls), component variations, the audio (the cutscene's own AWC streams), screen fades.
##
## Hand-off: at the end, entities the script registered or asked for keep their last cutscene
## pose (CAN_SET_EXIT_STATE_FOR_REGISTERED_ENTITY turns true at the object's last CLEAR_ANIM);
## the cutscene's other actors are removed. The player, when animated by the cutscene, is played by
## a stand-in ped of the player's model and outfit (the VR body is hidden), and the rig is placed
## where that actor ends.

enum State { IDLE, REQUESTED, PLAYING, FINISHED }

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const PROPS_DIR := "res://gamedata/props"
const CUT_PROPS_DIR := "res://gamedata/cutscenes/_props"  ## gta5/cutprops.py
const LIGHT_ENERGY := 0.028 * PI / 4.0 * 0.6  ## as ScriptHost.PROP_LIGHT_ENERGY (quest_lights' scale)
const ANIM_LIB := "cutscene"
const SKIP_CUTSCENE := 18  ## INPUT_SKIP_CUTSCENE (script_controls.gd)

var host  # ScriptHost
var data: CutsceneData
var cut_name := ""
var state := State.IDLE
var request_frame := 0
var start_flags := 0
var owner_thread := 0           ## the thread the cutscene belongs to (requester, or SET_SCRIPT_CAN_START_CUTSCENE)
var t := 0.0                   ## the cutscene clock (s)
var skipped := false
var can_skip := true
var cut_this_frame := false
var registered := {}           ## handle name (lower) -> {"entity", "type", "model", "flags"}
var components := {}           ## handle name (lower) -> {component: [drawable, texture]}
var actors := {}               ## object id -> {"node", "handle", "created", "kind", "player"}
var origin := Transform3D.IDENTITY  ## the scene frame at the current time (the concat part's, see origin_at)
var _origin_shift := Transform3D.IDENTITY

## The scene frame at cutscene time tt. A concatenated cutscene (concatDataList: armenian_1_int has 16
## parts) gives every part its own origin, heading, pitch and roll from its fStartTime on; the clips of a
## part are relative to it (checked against the game's own cutscene cameras: 11 armenian_1_int moments
## to 1 cm, bar/reference/cut_times.csv). Others: the file's vOffset / fRotation.
func origin_at(tt: float) -> Transform3D:
	var part = null
	for c in data.scene.get("concat", []):
		if c is Dictionary and float(c.get("fStartTime", 0.0)) <= tt + 1e-4 and bool(c.get("bValidForPlayBack", true)):
			part = c
	var off: Array = part.get("vOffset", [0, 0, 0]) if part != null else data.scene.get("offset", [0, 0, 0])
	var yaw := float(part.get("fRotation", 0.0)) if part != null else float(data.scene.get("rotation", 0.0))
	var pitch := float(part.get("fPitch", 0.0)) if part != null else 0.0
	var roll := float(part.get("fRoll", 0.0)) if part != null else 0.0
	var b := Basis(Vector3.UP, deg_to_rad(yaw))
	if pitch != 0.0 or roll != 0.0:  # GTA rotation order 2 (yaw, pitch, roll), as ScriptHost.scene_origin
		b = b * Basis(Vector3.RIGHT, deg_to_rad(pitch)) * Basis(Vector3.BACK, -deg_to_rad(roll))
	return _origin_shift * Transform3D(b, NativesWorld.to_godot(float(off[0]), float(off[1]), float(off[2])))

## SET_CUTSCENE_ORIGIN: the cutscene plays at another place (every part moves with the first).
func override_origin(xf: Transform3D) -> void:
	if data == null:
		return
	_origin_shift = Transform3D.IDENTITY
	_origin_shift = xf * origin_at(0.0).affine_inverse()
	origin = origin_at(t)
var view: CutsceneView
var lighting: CutsceneLighting  ## ped / vehicle lighting on the environment's terms (cutscene_lighting.gd)
var lights := {}               ## object id -> Light3D
var gaps := {}                 ## what the playback could not show -> count
var event_counts := {}         ## event name -> fired
var subtitles_shown: Array = []
var native_log: Array = []     ## [frame, native, args, result, cutscene ms, state]: evidence for the native names
var _log_last := {}
var _events: Array = []
var _event_i := 0
var _cuts := PackedFloat32Array()
var _exit_times := {}          ## object id -> time its animation ends (last CLEAR_ANIM)
var _camera_exit := 0.0
var _audio: Array = []         ## [AudioStreamPlayer, voice]
var _section := -1
var _hidden_player_body := false
var _player_actor := -1

func _init(h) -> void:
	host = h

# -- script side ---------------------------------------------------------------------------------
func request(nm: String, _flags := 0) -> void:
	if state == State.PLAYING:
		return
	# the same cutscene asked for again while it loads is the request it already is (prologue1 stage 15 requests
	# pro_mcs_7_concat every frame until HAS_CUTSCENE_LOADED: a fresh request each frame never loaded)
	if state == State.REQUESTED and nm.to_lower() == cut_name:
		return
	cut_name = nm.to_lower()
	state = State.REQUESTED
	request_frame = host.vm.frame
	skipped = false
	_ended = false
	_exit_given.clear()
	if data != null:
		data.wait_all()
	registered.clear()
	components.clear()
	data = CutsceneData.open(cut_name)
	if data == null:
		host.gap("cutscene", cut_name)
	elif not OLD_PREFETCH:
		data.prefetch(data.section_at(data.clip_start))

## 12-24: the first section is read on a worker from the request on (the scripts ask seconds before the start); before,
## START_CUTSCENE read and built it in its frame. loaded() answers as before. QC_OLD_CUT_PREFETCH=1: the old way.
static var OLD_PREFETCH := OS.get_environment("QC_OLD_CUT_PREFETCH") == "1"

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and data != null:
		data.wait_all()   # (requested, never started: its worker may still be reading)

func remove() -> void:
	if state == State.PLAYING:
		stop(true)
	state = State.IDLE
	cut_name = ""
	if data != null:
		data.wait_all()
	data = null

## Loaded from the frame after the request once the export exists (or, without one, under the
## diagnostics switch assume_kinds["cutscene"] / assume_assets).
func loaded(nm := "") -> bool:
	if state == State.IDLE or (nm != "" and nm.to_lower() != cut_name) or host.vm.frame <= request_frame:
		return false
	if data != null:
		return true
	return host.assume_assets or host.assume_kinds.has("cutscene")

## Round 31: the frame a cutscene ends by its clock (its end or a skip, in advance) it is still active for the scripts
## that poll it then: its exit states are set in that frame, "IS_CUTSCENE_ACTIVE and CAN_SET_EXIT_STATE_FOR_CAMERA"
## (chinese2's chi_2_mcs_5, no camera blend-out: the camera's exit is the end). QC_OLD_CUT_EXIT_ACTIVE=1: not active.
var _finished_frame := -1
static var _old_exit_active := OS.get_environment("QC_OLD_CUT_EXIT_ACTIVE") == "1"

func active() -> bool:
	if state == State.FINISHED and not _old_exit_active and _finished_frame == host.vm.frame:
		return true
	return state == State.REQUESTED or state == State.PLAYING

func playing() -> bool:
	return state == State.PLAYING

func time_ms() -> int:
	return int(t * 1000.0) if state != State.IDLE else 0

func duration_ms() -> int:
	return int((data.duration if data != null else 0.0) * 1000.0)

func register_entity(h: int, handle_name: String, type: int, model: int, flags: int) -> void:
	registered[handle_name.to_lower()] = {"entity": h, "type": type, "model": model & 0xFFFFFFFF, "flags": flags}

func set_component(handle_name: String, c: int, d: int, tx: int) -> void:
	components.get_or_add(handle_name.to_lower(), {})[c] = [d, tx]

## The object a script handle names (cHandle, any case), optionally of a model (0: any).
func object_for(handle_name: String, model := 0) -> Dictionary:
	if data == null:
		return {}
	var hn := handle_name.to_lower()
	for o in data.objects.values():
		if String(o.get("handle", "")).to_lower() == hn and (model == 0 or GfxText.joaat(String(o.get("model", ""))) == model & 0xFFFFFFFF):
			return o
	return {}

## The entity playing a handle (the script's own or one the cutscene created), 0 when none yet.
func entity_for(handle_name: String, model := 0) -> int:
	# asked without a model, a handle the script registered with one names that model's object (armenian_1_int has a
	# cs_ and an ig_ "LAMAR"; armenian1 registers ig_lamardavis and asks GET_ENTITY_INDEX_OF_REGISTERED_ENTITY("Lamar",
	# 0): the cs_ actor it got before was removed at the end, and stage 2 found no Lamar)
	var o := object_for(handle_name, _reg_model(handle_name, model))
	if o.is_empty():
		var r: Dictionary = registered.get(handle_name.to_lower(), {})
		# the scene's object under that handle created with the model the script registered (missions round 23:
		# lester1 registers "Life_invader_Engineer" as ig_lifeinvad_01, les_1a_mcs_1's object is cs_lifeinvad_01; the
		# actor _spawn_actors made as ig_ was never found by GET_ENTITY_INDEX_OF_REGISTERED_ENTITY(name, ig_), stage 2
		# sub 4 waited for him forever)
		if int(r.get("entity", 0)) == 0 and model != 0:
			var any := object_for(handle_name, 0)
			if not any.is_empty():
				var a0: Dictionary = actors.get(int(any["id"]), {})
				var ah := int(a0.get("handle", 0))
				if ah != 0:   # (created with the registered model when it is exported, else the scene's own)
					return ah
		return int(r.get("entity", 0))
	var a: Dictionary = actors.get(int(o["id"]), {})
	return int(a.get("handle", 0))

## The model a handle's queries mean: the given one, else the model the script registered the handle with when the
## scene has an object of it.
func _reg_model(handle_name: String, model: int) -> int:
	if model != 0:
		return model
	var rm := int(registered.get(handle_name.to_lower(), {}).get("model", 0))
	return rm if rm != 0 and not object_for(handle_name, rm).is_empty() else 0

func entity_exists(handle_name: String, model := 0) -> bool:
	return entity_for(handle_name, model) != 0

## True once the object's animation has ended (its last CLEAR_ANIM), or the cutscene has.
## The exit states are one-shot, as in the game: true on the frame an object (or the camera) reaches its
## exit point (or the cutscene ends / is skipped), for every poll in that frame, then false again.
## prologue1 builds its blend-out scene when the camera's exit state comes; a lasting true rebuilt it at
## phase 0 every frame (found by the mission builder).
## Each name (and the camera) answers true on its FIRST poll at or after its exit point, whenever that poll comes
## (armenian2 polls the camera in the exit frame and its "Franklin" only from the next frame), and also after
## REMOVE_CUTSCENE dropped the finished cutscene (_ended), until the next REQUEST_CUTSCENE.
var _ended := false
var _exit_given := {}  ## "handle|model" or "@camera" -> the VM frame it was answered true

func _once(key: String, reached: bool) -> bool:
	if not reached:
		return false
	var f: int = host.vm.frame
	if not _exit_given.has(key):
		_exit_given[key] = f
	return int(_exit_given[key]) == f

func can_exit(handle_name: String, model := 0) -> bool:
	return _once("%s|%d" % [handle_name.to_lower(), model & 0xFFFFFFFF], _exit_reached(handle_name, model))

func _exit_reached(handle_name: String, model := 0) -> bool:
	if state == State.FINISHED or skipped or _ended:
		return true
	if state != State.PLAYING:
		return false
	var o := object_for(handle_name, _reg_model(handle_name, model))
	if o.is_empty():
		return t >= data.duration
	return t >= float(_exit_times.get(int(o["id"]), data.duration))

## A map entity the cutscene hides (its archetype within the object's radius of its position, GTA
## world coordinates). The world hides it when it can (QuestWorld.hide_map_entity: the pack keeps the
## entities cutscenes hide as separate nodes, gta5/cuthide.py); otherwise it is a playback gap.
var hidden_map := {}  ## object id -> true while hidden

func _hide_map_object(oid: int, on: bool) -> void:
	var o: Dictionary = data.objects.get(oid, {})
	var w = host.world
	if o.is_empty():
		return
	if w == null or not w.has_method("hide_map_entity"):
		if on:
			gaps["hide map object"] = gaps.get("hide map object", 0) + 1
		hidden_map[oid] = on
		return
	var p: Array = o.get("position", [0, 0, 0])
	w.hide_map_entity(int(o.get("model_hash", 0)), Vector3(float(p[0]), float(p[1]), float(p[2])), float(o.get("radius", 0.0)) + 0.25, on)
	if on:
		hidden_map[oid] = true
	else:
		hidden_map.erase(oid)

## The particle player (scripts/fx/cutscene_ptfx.gd, CutscenePtfx) when the FX module is present; loaded by path so
## this runtime does not depend on it.
const PTFX_SCRIPT := "res://scripts/fx/cutscene_ptfx.gd"
static var _ptfx_script = false

static func _ptfx():
	if typeof(_ptfx_script) == TYPE_BOOL:
		_ptfx_script = load(PTFX_SCRIPT) if ResourceLoader.exists(PTFX_SCRIPT) else null
	return _ptfx_script

## Whether the object's animation is set at cutscene time `at` (its last SET_ANIM / CLEAR_ANIM before it).
func anim_active(id: int, at: float) -> bool:
	var on := false
	for ev in data.scene.get("anim_events", {}).get(str(id), []):
		if float(ev[0]) <= at + 1e-4:
			on = bool(ev[1])
	return on

func camera_can_exit() -> bool:
	var reached := state == State.FINISHED or skipped or _ended or (state == State.PLAYING and t >= _camera_exit)
	return _once("@camera", reached)

## Logs a call when its result differs from the last call with the same arguments (the first call,
## then every change), so a whole cutscene's polling fits: the evidence for the candidate names.
func log_native(nm: String, args: Array, res: Variant) -> void:
	var key := nm + str(args)
	if _log_last.has(key) and _log_last[key] == res:
		return
	_log_last[key] = res
	if native_log.size() < 20000:
		native_log.push_back([host.vm.frame, nm, args, res, time_ms(), state])

# -- playback -------------------------------------------------------------------------------------
func start(flags := 0, at = null) -> void:
	if state != State.REQUESTED:
		return
	start_flags = flags
	state = State.PLAYING
	t = 0.0
	_event_i = 0
	_section = -1
	if data == null:
		return  # assumed loaded (diagnostics): the clock runs, nothing is shown
	var off: Array = data.scene.get("offset", [0, 0, 0])
	var pos := NativesWorld.to_godot(float(off[0]), float(off[1]), float(off[2]))
	if at is Vector3:
		pos = at
	_origin_shift = Transform3D.IDENTITY
	if at is Vector3:  # START_CUTSCENE_AT_COORDS: the first part's origin moves there, every part with it
		var p0 := origin_at(0.0)
		_origin_shift = Transform3D(Basis.IDENTITY, pos - p0.origin)
	origin = origin_at(0.0)
	_events = data.scene.get("events", [])
	_cuts = data.camera_cuts()
	_exit_times.clear()
	for id in data.scene.get("anim_events", {}):
		var last := data.duration
		for ev in data.scene["anim_events"][id]:
			if not bool(ev[1]):
				last = float(ev[0])
		_exit_times[int(id)] = last
	_camera_exit = data.duration
	for ev in _events:
		if int(ev[1]) == 51:  # the camera's blend-out (armenian_1_int: 2 s before the end = iBlendOutCutsceneDuration)
			_camera_exit = minf(_camera_exit, float(ev[0]))
	_player_actor = -1
	lighting = CutsceneLighting.new()
	lighting.begin(host, _parent())  # before the actors: their peds take the GTA ambient
	_spawn_actors()
	view = CutsceneView.new()
	crowd_cull = CutsceneView.auto_mode() == CutsceneView.Mode.STILL
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--cut-crowd="):
			crowd_cull = a == "--cut-crowd=shot"
	view.begin(host.player, _parent())
	_fire_events(-1.0, 0.0)
	_pose(0.0)

func _parent() -> Node:
	return host.get_parent() if host.is_inside_tree() else null

## Advances the clock by delta (ScriptHost._process, before the scripts tick).
func advance(delta: float) -> void:
	cut_this_frame = false
	if state != State.PLAYING:
		return
	if data == null:
		t += delta
		if t >= 1.0:
			_finish()
		return
	if can_skip and host.control_state(SKIP_CUTSCENE, 1):
		skip()
		_finished_frame = host.vm.frame
		return
	var t0 := t
	t = minf(t + delta, data.duration)
	origin = origin_at(t)
	_fire_events(t0, t)
	_pose(delta)
	if t >= data.duration:
		_finish()
		_finished_frame = host.vm.frame

## Jumps the clock to `to` (captures): the events up to it are replayed for their state (lights,
## variations, fades), not for their sounds or subtitles; then everything is posed there.
func seek(to: float) -> void:
	if state != State.PLAYING or data == null:
		return
	for oid in lights.keys():
		_light_off(oid)
	_event_i = 0
	t = clampf(to, 0.0, data.duration)
	origin = origin_at(t)
	while _event_i < _events.size() and float(_events[_event_i][0]) <= t:
		var ev: Array = _events[_event_i]
		_event_i += 1
		if not int(ev[1]) in [24, 25, 28, 29, 30, 43]:  # sounds, subtitles, cuts and particle bursts are transient
			_event(ev)
	cut_this_frame = false
	_pose(0.0)

## Poses everything again at the current time (no clock advance).
func repose() -> void:
	if state == State.PLAYING and data != null:
		_pose(0.0)

func skip() -> void:
	if state == State.PLAYING and can_skip:
		skipped = true
		t = data.duration if data != null else t
		_finish()

func stop(_immediately := false) -> void:
	if state == State.PLAYING:
		_finish()

func _fire_events(t0: float, t1: float) -> void:
	while _event_i < _events.size() and float(_events[_event_i][0]) <= t1:
		var ev: Array = _events[_event_i]
		_event_i += 1
		_event(ev)

func _event(ev: Array) -> void:
	var id := int(ev[1])
	var nm: String = ev[2]
	var oid := int(ev[3])
	var args = ev[4]
	event_counts[nm] = event_counts.get(nm, 0) + 1
	match id:
		43:  # CAMERA_CUT
			cut_this_frame = true
			if lighting != null:
				lighting.on_cut(args)
		30:  # SHOW_SUBTITLE
			_subtitle(float(ev[0]), args)
		74:  # SET_LIGHT
			_light_on(oid)
		75:  # CLEAR_LIGHT
			_light_off(oid)
		34:  # SET_VARIATION
			if args is Dictionary and args.has("iComponent"):
				_apply_variation(int(args["iObjectId"]), int(args["iComponent"]), int(args["iDrawable"]), int(args["iTexture"]))
		28:  # PLAY_AUDIO
			_play_audio(oid)
		29:  # STOP_AUDIO
			_stop_audio()
		20, 21:  # FADE_OUT / FADE_IN
			var v := float(args.get("fValue", 0.0)) if args is Dictionary else 0.0
			host.fade_to(1.0 if id == 20 else 0.0, int(v * 1000.0))
		14, 15:  # HIDE_OBJECTS / SHOW_OBJECTS
			_hide_map_object(oid, id == 14)
		24:  # PLAY_PARTICLE_EFFECT (scripts/fx/cutscene_ptfx.gd, the FX builder's)
			var fx = _ptfx()
			if fx != null:
				fx.play(self, oid, args)
			else:
				gaps["particle effect"] = gaps.get("particle effect", 0) + 1
		25:  # STOP_PARTICLE_EFFECT
			var fx = _ptfx()
			if fx != null:
				fx.stop(self, oid)
		52:
			gaps["decal"] = gaps.get("decal", 0) + 1

func _pose(delta: float) -> void:
	var ct := t + data.clip_start
	var n := data.section_at(ct)
	var sec := data.section(n)
	if sec.is_empty():
		return
	var lt := ct - data.section_start(n)
	if n != _section:
		_section = n
		for id in actors:
			actors[id]["lib_section"] = -1
	if lt > float(sec.get("length", 0.0)) * 0.3:
		data.prefetch(n + 1)
	var clips: Dictionary = sec["clips"]
	# the cutscene's own actors exist while their animation is set (SET_ANIM .. CLEAR_ANIM: armenian_1_int's
	# Michael leaves at 106.7 s and must not stand in the Franklin and Lamar shots); script entities stay
	for id in actors:
		var a: Dictionary = actors[id]
		var an = a.get("node")
		if (bool(a.get("created", false)) or bool(a.get("player", false))) and an is Node3D and is_instance_valid(an):
			(an as Node3D).visible = anim_active(id, t)
	var cam_id := -1
	for id in clips:
		if data.objects.get(id, {}).get("kind", "") == "camera":
			cam_id = id
		elif actors.has(id):
			_pose_actor(id, clips[id], lt, n)
	if cam_id >= 0:
		var cam := origin * CutsceneData.camera(clips[cam_id], lt)
		var fov := CutsceneData.camera_fov(clips[cam_id], lt)
		if crowd_cull:
			_cull_crowd(cam, fov)
		if view != null:
			view.update(cam, fov, cut_this_frame, delta)
		if lighting != null and host.is_inside_tree():
			lighting.update(host.get_viewport().get_camera_3d())

## Crowd culling (Quest budget, VR-forced): the cutscene's own extras (created peds without a face
## clip, i.e. not the named actors) are drawn only while inside the shot camera's view (its frustum
## widened by CROWD_MARGIN, within CROWD_RANGE m). The game draws only the shot; in VR the viewer can
## look beyond it, and the bystanders outside the shot are what the Quest cannot afford (armenian_1_int's
## beach: 40 extras, ~290k primitives at the high LOD). Named actors, props and vehicles always draw.
## Switch: crowd_cull (default on in XR, --cut-crowd=all|shot).
const CROWD_MARGIN := 1.25  ## frustum half-angles x this
const CROWD_RANGE := 80.0
var crowd_cull := false
var crowd_culled := 0       ## extras hidden this frame

func _is_extra(id: int) -> bool:
	var a: Dictionary = actors.get(id, {})
	var o: Dictionary = data.objects.get(id, {})
	return bool(a.get("created", false)) and not bool(a.get("keep", false)) and o.get("kind", "") == "ped" \
		and not bool(o.get("face", false))

func _cull_crowd(cam: Transform3D, fov: float) -> void:
	crowd_culled = 0
	var half_v := deg_to_rad(clampf(fov, 1.0, 170.0) * 0.5) * CROWD_MARGIN
	var half_h := atan(tan(minf(half_v, 1.5)) * 16.0 / 9.0)
	var inv := cam.affine_inverse()
	for id in actors:
		if not _is_extra(id):
			continue
		var n = actors[id].get("node")
		if not (n is Node3D) or not is_instance_valid(n) or not (n as Node3D).visible:
			continue
		var p := inv * ((n as Node3D).global_position + Vector3(0.0, 1.0, 0.0) if (n as Node3D).is_inside_tree() else (n as Node3D).position)
		var d := -p.z
		var seen := d > -1.0 and p.length() < CROWD_RANGE
		if seen and d > 0.5:
			seen = absf(atan2(p.x, d)) <= half_h + atan2(1.0, d) and absf(atan2(p.y, d)) <= half_v + atan2(1.0, d)
		if not seen:
			(n as Node3D).visible = false
			crowd_culled += 1

func _pose_actor(id: int, clip: Dictionary, lt: float, n: int) -> void:
	var a: Dictionary = actors[id]
	# untyped first: a freed actor assigned to a typed variable crashes a release build
	var nv: Variant = a.get("node")
	if nv == null or not is_instance_valid(nv):
		return
	var node: Node3D = nv
	var w := origin * CutsceneData.mover(clip, lt)
	if node is ScriptPed:
		var p := node as ScriptPed
		w = w * Transform3D(Basis.IDENTITY, Vector3(0.0, -p.root_height, 0.0))
		_set_xform(node, w)
		var anim: Animation = clip.get("anim")
		if p.built and anim != null:
			if int(a.get("lib_section", -1)) != n:
				a["lib_section"] = n
				if p.anim_player.has_animation_library(ANIM_LIB):
					p.anim_player.remove_animation_library(ANIM_LIB)
				var lib := AnimationLibrary.new()
				lib.add_animation("a", anim)
				p.anim_player.add_animation_library(ANIM_LIB, lib)
				p.anim_player.play(ANIM_LIB + "/a")
				p.current_clip = ANIM_LIB + "/a"
				if p.facial_player != null:
					p.facial_player.stop()
			p.anim_player.seek(minf(lt, anim.length), true)
	else:
		_set_xform(node, w)
		CutsceneBones.apply(node, clip.get("bones", {}), lt)

static func _set_xform(n: Node3D, w: Transform3D) -> void:
	if n.is_inside_tree():
		n.global_transform = w
	else:
		n.transform = w

# -- actors ---------------------------------------------------------------------------------------
func _spawn_actors() -> void:
	actors.clear()
	var animated := {}
	for id in data.scene.get("anim_events", {}):
		animated[int(id)] = true
	for o in data.objects.values():
		var kind: String = o.get("kind", "")
		var id := int(o["id"])
		if not kind in ["ped", "prop", "weapon", "vehicle"] or not animated.has(id):
			continue
		var reg: Dictionary = registered.get(String(o.get("handle", "")).to_lower(), {})
		# a registration with a model belongs to the object of that model when the scene has one under the same handle
		# (armenian_1_int: two "LAMAR" peds, cs_ and ig_); otherwise it is this object's, with the script's model
		# (armenian2 registers "Lamar" as ig_lamardavis, its scene has only cs_lamardavis: the mission needs that ped
		# to exist afterwards - mission builder's finding)
		if not reg.is_empty() and int(reg.get("model", 0)) != 0 and int(reg["model"]) != GfxText.joaat(String(o.get("model", ""))) \
				and not object_for(String(o.get("handle", "")), int(reg["model"])).is_empty():
			reg = {}
		var h := int(reg.get("entity", 0))
		if reg.is_empty() and kind == "ped" and _player_actor < 0 and String(o.get("model", "")) == host.player_model.to_lower():
			h = host.player_handle()  # the player's own character, not registered: the player plays it (hidden, handed back)
		var node: Node3D = host.entity(h) if h != 0 else null
		if node != null and h == host.player_handle():
			_player_actor = id
			actors[id] = {"node": _player_stand_in(o), "handle": h, "created": false, "kind": kind, "player": true}
			continue
		if node != null:
			if node is GtaVehicle:
				CutsceneBones.hold_vehicle(node as GtaVehicle, true)
			elif node is RigidBody3D:
				(node as RigidBody3D).freeze = true
			# a script ped the cutscene takes over loses the tasks it had (the cutscene's animation replaces them, as in the
			# game: missions round 17, launcher_Tonya's looping base-anim sequence on Tonya outlived tonya_mcs_1 and she never
			# followed Franklin as the group member tonya1 makes her)
			if kind == "ped" and host.is_ped(h):
				host.cancel_sequence(h)
				host.clear_tasks(h)
				host.entity_state(h).erase("anim")
			actors[id] = {"node": node, "handle": h, "created": false, "kind": kind}
			continue
		var oc: Dictionary = o
		var reg_model: String = host.model_name(int(reg.get("model", 0))) if not reg.is_empty() and int(reg.get("model", 0)) != 0 else ""
		if reg_model != "" and reg_model != String(o.get("model", "")):
			oc = o.duplicate()
			oc["model"] = reg_model  # created with the model the script registered
		node = _create(oc)
		var hh := 0
		if node != null:
			hh = host.register_entity(node, "ped" if kind == "ped" else ("vehicle" if kind == "vehicle" else "object"),
				YscVm.wrap32(GfxText.joaat(String(oc.get("model", "")))))
		actors[id] = {"node": node, "handle": hh, "created": true, "kind": kind, "keep": not reg.is_empty()}

func _create(o: Dictionary) -> Node3D:
	var kind: String = o["kind"]
	var model: String = o.get("model", "")
	var n: Node3D
	if kind == "ped":
		if ScriptPed.exists(model):
			var p := ScriptPed.new()
			p.setup(model)
			var comps: Dictionary = components.get(String(o.get("handle", "")).to_lower(), {})
			for c in comps:
				p.set_component(int(c), comps[c][0], comps[c][1])
			n = p
		else:
			gaps["ped model " + model] = 1
			n = Node3D.new()
	elif kind == "vehicle" and GtaVehicleModel.exists(model) and not host.is_inside_tree():
		n = Node3D.new()  # headless: a logical vehicle
	elif kind == "vehicle" and GtaVehicleModel.exists(model):
		var v := GtaVehicle.new()
		_parent().add_child(v)
		# no reflection probe per cutscene vehicle (vehicles get one only as the player's car on the Quest;
		# nine at once exceed the probe atlas and crash the renderer): QC_VEH_PROBE=0 while it loads
		var probe_env := OS.get_environment("QC_VEH_PROBE")
		OS.set_environment("QC_VEH_PROBE", "0")
		var ok := v.spawn(model)
		OS.set_environment("QC_VEH_PROBE", probe_env)
		if not ok:
			v.queue_free()
			n = Node3D.new()
		else:
			CutsceneBones.hold_vehicle(v, true)
			return v
	else:
		n = Node3D.new()
		# rigged copy (bones as "#<tag>" nodes) when the cutscene moves the prop's own bones
		var glb := CUT_PROPS_DIR.path_join(model + ".glb")
		if not FileAccess.file_exists(glb):
			glb = PROPS_DIR.path_join(model + ".glb")
		if FileAccess.file_exists(glb) and host.is_inside_tree():
			var doc := GLTFDocument.new()
			var st := GLTFState.new()
			var gp := ProjectSettings.globalize_path(glb)  # exports (the story pack) read the res:// path
			if doc.append_from_file(glb if OS.has_feature("template") or not FileAccess.file_exists(gp) else gp, st) == OK:
				n.add_child(doc.generate_scene(st))
		elif not FileAccess.file_exists(glb):
			gaps["%s model %s" % [kind, model]] = 1
	n.name = "Cut_%s_%d" % [model, int(o["id"])]
	if host.is_inside_tree():
		_parent().add_child(n)
	return n

## The player's cutscene actor: a ped of the player's model wearing the player's outfit; the VR
## body is hidden while it plays.
func _player_stand_in(o: Dictionary) -> Node3D:
	var model: String = host.player_model
	if not ScriptPed.exists(model):
		model = o.get("model", "")
	var n: Node3D
	if ScriptPed.exists(model):
		var p := ScriptPed.new()
		p.setup(model)
		var comps: Dictionary = host.entity_state(host.player_handle()).get("components", {})
		for c in comps:
			p.set_component(int(c), comps[c][0], comps[c][1], comps[c][2] if comps[c].size() > 2 else 0)
		n = p
	else:
		gaps["player model " + model] = 1
		n = Node3D.new()
	n.name = "Cut_player"
	if host.is_inside_tree():
		_parent().add_child(n)
	var body = host.player_body() if host.player != null else null
	if body != null:
		body.visible = false
		_hidden_player_body = true
	return n

func _apply_variation(oid: int, c: int, d: int, tx: int) -> void:
	var a: Dictionary = actors.get(oid, {})
	var n = a.get("node")
	if n is ScriptPed and bool(a.get("created", false)) or n is ScriptPed and bool(a.get("player", false)):
		(n as ScriptPed).set_component(c, d, tx)

# -- lights, subtitles, audio ------------------------------------------------------------------------
func _light_on(oid: int) -> void:
	if lights.has(oid) or not host.is_inside_tree():
		lights[oid] = lights.get(oid)
		return
	var o: Dictionary = data.objects.get(oid, {})
	if o.is_empty():
		return
	var l: Light3D
	var p: Array = o.get("vPosition", [0, 0, 0])
	var d: Array = o.get("vDirection", [0, 0, -1])
	var fall := maxf(float(o.get("fFallOff", 1.0)), 0.1)
	if int(o.get("iLightType", 1)) == 2:
		var s := SpotLight3D.new()
		s.spot_range = fall
		s.spot_angle = clampf(float(o.get("fConeAngle", 45.0)) * 0.5, 1.0, 89.0)
		s.spot_attenuation = float(o.get("fExponentialFallOff", 1.0))
		l = s
	else:
		var om := OmniLight3D.new()
		om.omni_range = fall
		om.omni_attenuation = float(o.get("fExponentialFallOff", 1.0))
		l = om
	var c: Array = o.get("vColour", [1, 1, 1])
	l.light_color = Color(float(c[0]), float(c[1]), float(c[2]))
	l.light_energy = float(o.get("fIntensity", 1.0)) * LIGHT_ENERGY
	l.shadow_enabled = false  # Quest budget: the sun is the one shadowed light
	l.name = "CutLight_%d" % oid
	var pos := NativesWorld.to_godot(float(p[0]), float(p[1]), float(p[2]))
	var dir := NativesWorld.to_godot(float(d[0]), float(d[1]), float(d[2]))
	if dir.length() < 0.01:
		dir = Vector3.DOWN
	var up := Vector3.UP if absf(dir.normalized().y) < 0.99 else Vector3.FORWARD
	_parent().add_child(l)
	l.global_transform = origin * Transform3D(Basis.looking_at(dir, up), pos)
	lights[oid] = l

func _light_off(oid: int) -> void:
	var l = lights.get(oid)
	if l != null and is_instance_valid(l):
		(l as Node).queue_free()
	lights.erase(oid)

func _subtitle(at: float, args) -> void:
	var label := int(args.get("cName", 0)) if args is Dictionary else 0
	for s in data.scene.get("subtitles", []):
		if int(s["label_hash"]) == label and absf(float(s["t"]) - at) < 0.01:
			var d := {"kind": "subtitle", "label": "0x%08X" % label, "parts": [], "text": s["text"], "table": s["table"],
				"duration_ms": int(float(s["duration"]) * 1000.0), "source": "cutscene"}
			subtitles_shown.push_back([at, s["text"]])
			host.ui_call("text", d)
			return

func _play_audio(oid: int) -> void:
	_stop_audio()
	if not host.is_inside_tree():
		return
	for au in data.scene.get("audio", []):
		if int(au.get("object", -1)) != oid:
			continue
		var pairs := {}
		for pr in au.get("stereo_pairs", []):
			pairs[int(pr[0])] = "CutsceneL"
			pairs[int(pr[1])] = "CutsceneR"
		for s in au.get("streams", []):
			var player := AudioStreamPlayer.new()
			var bus: String = pairs.get(int(s["id"]), "Master")
			if bus != "Master":
				_ensure_bus(bus, -1.0 if bus == "CutsceneL" else 1.0)
			player.bus = bus
			player.volume_db = GtaAudioBank.headroom_db(s["file"])
			_parent().add_child(player)
			var v := GtaAudioBank.source_voice(s["file"], player)
			if v == null:
				player.queue_free()
				gaps["audio " + String(s["file"])] = 1
				continue
			v.play(float(au.get("offset", 0.0)) + t, 0.0)
			_audio.push_back([player, v])

static func _ensure_bus(nm: String, pan: float) -> void:
	if AudioServer.get_bus_index(nm) >= 0:
		return
	AudioServer.add_bus()
	var i := AudioServer.bus_count - 1
	AudioServer.set_bus_name(i, nm)
	AudioServer.set_bus_send(i, "Master")
	var p := AudioEffectPanner.new()
	p.pan = pan
	AudioServer.add_bus_effect(i, p)

func _stop_audio() -> void:
	for e in _audio:
		if is_instance_valid(e[1]):
			e[1].stop()
		if is_instance_valid(e[0]):
			(e[0] as Node).queue_free()
	_audio.clear()

# -- end --------------------------------------------------------------------------------------------
func _finish() -> void:
	if state != State.PLAYING:
		return
	state = State.FINISHED
	_ended = true
	_stop_audio()
	if lighting != null:
		lighting.end()
		lighting = null
	if _ptfx() != null:
		_ptfx().finish(self)
	for oid in lights.keys():
		_light_off(oid)
	for oid in hidden_map.keys():
		_hide_map_object(oid, false)
	hidden_map.clear()
	if view != null:
		view.end()
	for id in actors:
		var a: Dictionary = actors[id]
		var n = a.get("node")
		if bool(a.get("player", false)):
			_hand_back_player(n)
			continue
		if n == null or not is_instance_valid(n):
			continue
		if bool(a.get("created", false)) and not bool(a.get("keep", false)):
			if int(a.get("handle", 0)) != 0:
				host.delete_entity(int(a["handle"]))
			else:
				(n as Node).queue_free()
			continue
		if n is GtaVehicle:
			CutsceneBones.hold_vehicle(n as GtaVehicle, false)
		elif n is RigidBody3D:
			(n as RigidBody3D).freeze = false
		if n is ScriptPed:
			(n as ScriptPed).current_clip = ""
	if host.cutscene is Dictionary:
		host.cutscene["playing"] = false

## The player stands where its cutscene actor ended (feet, heading), and gets its body back.
func _hand_back_player(stand_in) -> void:
	var p = host.player
	if stand_in != null and is_instance_valid(stand_in) and p != null:
		# the cutscene took the player out of the vehicle it sat in (prologue1's pro_mcs_6: Michael leaves the
		# getaway car and ends on foot at the farm, where stage 15 checks him)
		if host.ped_vehicle(host.player_handle()) != 0:
			host.player_leave_vehicle()
		var w := NativesWorld.gxform(stand_in as Node3D)
		var yaw := w.basis.get_euler().y
		if view != null and view.head != null and p.is_inside_tree():
			view._place(Transform3D(Basis(Vector3.UP, yaw), w.origin + Vector3(0.0, view.head.global_position.y - p.global_position.y, 0.0)))
			p.global_position.y = w.origin.y
		else:
			p.position = w.origin
			p.rotation = Vector3(0.0, yaw, 0.0)
		(stand_in as Node).queue_free()
	if _hidden_player_body:
		var body = host.player_body()
		if body != null:
			body.visible = true
		_hidden_player_body = false

func status() -> String:
	return "cutscene %s %s t %.2f/%.2f section %d actors %d lights %d" % [cut_name, State.keys()[state], t,
		data.duration if data != null else 0.0, _section, actors.size(), lights.size()]
