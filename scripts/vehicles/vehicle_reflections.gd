class_name VehicleReflections
extends ReflectionProbe
## The street the vehicles' paint, glass and chrome reflect. GTA V renders one
## reflection map around the camera; this is the same idea with one Godot
## ReflectionProbe that follows the active camera. It leaves vehicles out (their
## meshes are on GtaVehicle.VEHICLE_LAYER), and every vehicle inside its box
## uses it.
##
## Quest budget: one probe in the scene, re-rendered (6 faces at the reflection
## atlas size) at most every MIN_INTERVAL seconds, and only after the camera
## has moved MOVE_M metres, plus a few times while the streamer fills the area
## after the probe is created or teleported. An UPDATE_ONCE probe does not
## render again by itself, so it is switched to UPDATE_ALWAYS for two frames.
##
## Perf round 8 (FORMATS "Perf round 8"): two frames of UPDATE_ALWAYS rendered the
## six faces twice, all in one frame (12 scene renders at 512 px with every ped
## and the whole street). Now a refresh is one frame of UPDATE_ALWAYS (the probe
## enters Godot's render list) and back to UPDATE_ONCE before it renders, so
## Godot renders it one face per frame (PROGRESSIVE; QC_PROBE_PROGRESSIVE=0:
## before); peds are left out as in the game's reflection map (the vehicles'
## map holds the static world: QC_PROBE_PEDS=1 keeps them); and a refresh only
## runs while a vehicle is within NEAR_VEH m of the probe and in view (none there,
## nothing reads it). On the headset (feature "mobile") the reflection atlas is
## 256 px per face (project.godot reflection_size.mobile; 512 before): the game's
## map is a low-resolution one. RenderingServer.scenario_set_reflection_atlas_size
## is not exposed to scripts in Godot 4.7, so it cannot follow the preset.

const VEHICLE_LAYER := 1 << 18
const PED_LAYER := 1 << 19
## the player's lit vehicle (VehicleHeadlight.OWN_VEHICLE_LAYER, visibility + headlights round 11-06): a vehicle here
const OWN_VEHICLE_LAYER := 1 << 15
## perf round 8: a refresh renders one face per frame (see above)
static var progressive := OS.get_environment("QC_PROBE_PROGRESSIVE") != "0"
## perf round 8: refresh only while a vehicle (GtaVehicle.GROUP) is this close to the probe (its box is 80 m
## wide: half of it plus a car's run of a second at 50 km/h)
static var NEAR_VEH := float(OS.get_environment("QC_PROBE_NEAR_VEH")) if OS.has_environment("QC_PROBE_NEAR_VEH") else 55.0
## a vehicle nearer than this counts as in view whatever the camera's direction (a long one's centre may be out of
## the frustum while its body is in it; the player's own)
const VIEW_ANY_M := 8.0
## refreshes started (perf log column veh_probe: per window)
static var refreshes := 0
static var skipped := 0
const MOVE_M := 3.0
const MIN_INTERVAL := 0.5
## pause menu Reflection Quality (`--reflections=`; scripts/core/quality.gd): 2 = as above (Normal and up),
## 1 = Low: refreshed at a quarter of the rate (MOVE_M and MIN_INTERVAL x SLOW_K), 0 = Very Low: no probe
## (the paint keeps its own shading, VehicleMaterials.use_probe off); default by preset (very_low 0, low 1: Quality.REFLECTIONS)
const SLOW_K := 4.0
static var _level := -1

static func level() -> int:
	if _level < 0:
		var q := str(Engine.get_meta("quality", "ultra"))
		_level = LaunchGuard.choice(OS.get_cmdline_user_args() + LaunchGuard.file_args(), "--reflections=", [0, 1, 2],
			int(Quality.REFLECTIONS.get(q, 2)))
	return _level
## seconds after creation / a refresh request at which it re-renders again
## (the streamed street arrives over a few seconds)
const SETTLE_AT := [0.3, 1.5, 4.0, 8.0]
## FITTED (vehicles round 4: the five wheel shots and the tailgater side,
## car-masked error and wheel-disc luminance percentiles against the references)
const INTENSITY := 0.3

static var _instance: VehicleReflections
## Stability round 15: no renders behind a loading screen (QuestWorld sets it while the world is not in), except the
## pipeline warm-up's own (warm_ok, once its shaders have been drawn in the main view). On a cold shader cache (a new
## APK) a probe render while the world's shaders were still compiling hung the desktop session at the second loading
## frame in 2 of 4 runs (0 of 4 with `--reflections=0`); the headset's first loading frames had a 12.6 s render
## (10-21 log 37.5 s, "pipelines +107"). INFERRED: the probe pass waits on a compile the main pass would not.
## warm_ok stays on once set (the warm-up's third frame): every later loading screen renders the probe as before.
static var hold := false
static var warm_ok := false
## when set (captures: the vehicle in the frame), the probe sits at this node
## (+ ANCHOR_UP) instead of the camera: the reflections are taken from where
## the paint is, as the game's reflection map is centred on the vehicle's
## surroundings
static var anchor: Node3D = null
const ANCHOR_UP := 1.2
## height of the probe above the anchor (captures: QC_PROBE_AT_HEAD sets 0 to test)
static var anchor_up := ANCHOR_UP
## Following the camera, the probe sits CAMERA_UP above it (0: at the eye).
## QC_PROBE_UP overrides it: a headset test switch (vehicles round 23: the
## stripes / carbon-fibre pattern seen on the headset only; one candidate was the
## probe capturing the player's own VR body at the eye, not confirmed).
const CAMERA_UP := 0.0

var _at := Vector3.INF
var _since := 0.0
var _t := 0.0
var _next := 0
var _frames := 0
var _stale := false   ## the last refresh was skipped (no vehicle near): look again every MIN_INTERVAL

## The scene's probe (created on first use, under the tree root).
static func ensure(tree: SceneTree) -> VehicleReflections:
	# a probe created earlier this frame isn't in the tree yet (deferred add): reuse it, or a
	# burst of spawns (a train's carriages) makes one probe each and overflows the probe atlas
	if _instance != null and is_instance_valid(_instance):
		return _instance
	_instance = VehicleReflections.new()
	tree.root.add_child.call_deferred(_instance)
	return _instance

## Re-render now and settle again (captures and teleports call it).
static func refresh() -> void:
	if _instance != null and is_instance_valid(_instance):
		_instance._t = 0.0
		_instance._next = 0
		_instance._render()

func _init() -> void:
	name = "VehicleReflections"
	top_level = true
	update_mode = ReflectionProbe.UPDATE_ONCE
	box_projection = OS.get_environment("QC_VEH_PROBE_BOX") == "1"
	size = Vector3(80, 40, 80)
	cull_mask = 0xFFFFF & ~VEHICLE_LAYER & ~OWN_VEHICLE_LAYER
	if OS.get_environment("QC_PROBE_PEDS") != "1":
		cull_mask &= ~PED_LAYER
	# perf round 8: only the vehicles take the probe's reflections (reflection_mask was every layer: each map
	# surface within its box sampled the probe per pixel, and the street read differently with traffic about;
	# QC_PROBE_WORLD=1: before)
	if OS.get_environment("QC_PROBE_WORLD") != "1":
		reflection_mask = VEHICLE_LAYER | OWN_VEHICLE_LAYER
	max_distance = 400.0
	ambient_mode = ReflectionProbe.AMBIENT_DISABLED
	intensity = float(OS.get_environment("QC_VEH_PROBE_INT")) if OS.has_environment("QC_VEH_PROBE_INT") else INTENSITY
	visible = not hold or warm_ok

## a vehicle near the probe (one reads it)
func _vehicle_near() -> bool:
	if not is_inside_tree():
		return true
	var p := global_position
	var cam := get_viewport().get_camera_3d()
	for v in get_tree().get_nodes_in_group(GtaVehicle.GROUP):
		var n := v as Node3D
		if n == null or not n.is_visible_in_tree():
			continue
		var d2 := n.global_position.distance_squared_to(p)
		if d2 > NEAR_VEH * NEAR_VEH:
			continue
		# in view (its centre in the camera's frustum), or close enough that part of it may be (the player's own)
		if d2 < VIEW_ANY_M * VIEW_ANY_M or cam == null or XrView.in_frustum(cam, n.global_position):
			return true
	return false

func _render() -> void:
	if hold and not warm_ok:
		_stale = true   # (looked at again every MIN_INTERVAL: the first render comes once the world is in)
		return
	_follow()
	_at = global_position
	_since = 0.0
	_stale = not _vehicle_near()
	if _stale:
		skipped += 1
		return
	refreshes += 1
	update_mode = ReflectionProbe.UPDATE_ALWAYS
	_frames = 1 if progressive else 2

func _follow() -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if anchor != null and is_instance_valid(anchor):
		global_position = anchor.global_position + Vector3.UP * anchor_up
	elif cam:
		var up := float(OS.get_environment("QC_PROBE_UP")) if OS.has_environment("QC_PROBE_UP") else CAMERA_UP
		global_position = cam.global_position + Vector3.UP * up

func _process(dt: float) -> void:
	# (an UPDATE_ONCE probe renders by itself when it enters the scene: hidden, it does not)
	var show := not hold or warm_ok
	if visible != show:
		visible = show
	_since += dt
	_t += dt
	if _frames > 0:
		_frames -= 1
		if _frames == 0:
			update_mode = ReflectionProbe.UPDATE_ONCE
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	if _next < SETTLE_AT.size() and _t >= float(SETTLE_AT[_next]):
		_next += 1
		_render()
	elif _since >= MIN_INTERVAL * (SLOW_K if level() == 1 else 1.0) and (_stale or cam.global_position.distance_to(_at) > MOVE_M * (SLOW_K if level() == 1 else 1.0)):
		_render()
