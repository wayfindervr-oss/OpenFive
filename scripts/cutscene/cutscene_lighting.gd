class_name CutsceneLighting
extends RefCounted
## How a cutscene's peds and vehicles are lit, by day and at night, on the environment's shared terms.
##
## * Ambient: the cutscene's peds are built with the GTA ambient (PedMaterials.use_gta_ambient: the
##   timecycle's natural ambient hemisphere, globals ped_amb_down / ped_amb_up) instead of Godot's sky
##   ambient, like the character captures the ped look was fitted on. The hemisphere is written each
##   frame by a PedLight (scripts/chars/ped_light.gd) the cutscene owns while it plays, and by the
##   vehicles' VehicleMaterials.update_ambient; both scale it by QuestEnvironment.natural_amb_scale (the
##   environment's night cut of the natural sky ambient, 1 when absent), so cutscene peds and vehicles
##   darken at night exactly as the world's facades and the gameplay cars do.
## * Fill light: the PedLight is GTA's daytime ped fill (timecycle ped_light, camera-relative, off at
##   night by the visualsettings fades).
## * Per-shot character light: a camera cut may carry its own (cutfCameraCutCharacterLightParams:
##   bUseTimeCycleValues false and fIntensity > 0; 55 of 1,231 cuts in the first 75 cutscenes, e.g.
##   family_4_mcs_3_concat): for that shot the fill comes from the cut (colour, intensity on the
##   ped_light_mult scale, direction in camera space like ped.light.direction) instead of the timecycle.
## Nothing here without a Quest world (no environment: headless runs, stage captures).

var env: Node                 ## QuestEnvironment or null
var ped_light: PedLight
var cut_light: DirectionalLight3D
var _owned := false
var _prev_flag := false
var _shot: Dictionary = {}    ## the current cut's CharacterLight override ({} = the timecycle's)

static func find_env(host) -> Node:
	var w = host.world if host != null else null
	if w != null and w.get("env") != null:
		return w.get("env")
	var tree := Engine.get_main_loop() as SceneTree
	var qw: Node = tree.root.find_child("QuestWorld", true, false) if tree != null else null
	return qw.get("env") if qw != null else null

func begin(host, parent: Node) -> void:
	env = find_env(host)
	if env == null or parent == null or not parent.is_inside_tree():
		return
	_prev_flag = PedMaterials.use_gta_ambient
	PedMaterials.use_gta_ambient = true
	for n in parent.get_tree().root.find_children("*", "PedLight", true, false):
		ped_light = n
		break
	if ped_light == null:
		ped_light = PedLight.new()
		ped_light.name = "CutscenePedLight"
		ped_light.env = env
		parent.add_child(ped_light)
		_owned = true
	cut_light = DirectionalLight3D.new()
	cut_light.name = "CutsceneCharacterLight"
	cut_light.shadow_enabled = false
	cut_light.light_cull_mask = PedLight.PED_LAYER
	cut_light.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	cut_light.light_energy = 0.0
	parent.add_child(cut_light)

## A camera cut's args (scene.json event args of CAMERA_CUT).
func on_cut(args) -> void:
	_shot = {}
	if not (args is Dictionary):
		return
	var cl = args.get("CharacterLight")
	if cl is Dictionary and not bool(cl.get("bUseTimeCycleValues", true)) and float(cl.get("fIntensity", 0.0)) > 0.0:
		_shot = cl

## Every frame (after the camera is placed).
func update(cam: Camera3D) -> void:
	if ped_light == null or not is_instance_valid(ped_light):
		return
	if _shot.is_empty() or cam == null:
		ped_light.k = PedLight.K_FIT
		cut_light.light_energy = 0.0
		return
	ped_light.k = 0.0  # the cut's own character light replaces the timecycle fill for this shot
	var c: Array = _shot.get("vColour", [1, 1, 1])
	var d: Array = _shot.get("vDirection", [0, 1, 0])
	var hdr := float(env.get("HDR_SCALE")) * float(env.get("pre_exposure"))
	var lpi = env.get("LIGHT_PI")
	cut_light.light_color = Color(float(c[0]), float(c[1]), float(c[2]))
	cut_light.light_energy = float(_shot.get("fIntensity", 0.0)) * hdr * (float(lpi) if lpi != null else PI) * PedLight.K_FIT
	var cb := cam.global_basis
	var w := (cb.x * float(d[0]) + (-cb.z) * float(d[1]) + cb.y * float(d[2])).normalized()
	if w.length_squared() > 0.5:
		cut_light.global_basis = Basis.looking_at(w, Vector3.UP if absf(w.y) < 0.99 else Vector3.BACK)

func end() -> void:
	if env == null:
		return
	PedMaterials.use_gta_ambient = _prev_flag
	if ped_light != null and is_instance_valid(ped_light):
		ped_light.k = PedLight.K_FIT
		if _owned:
			ped_light.queue_free()
	if cut_light != null and is_instance_valid(cut_light):
		cut_light.queue_free()
	ped_light = null
	cut_light = null
