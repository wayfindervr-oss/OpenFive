extends Node3D
## Interiors (MLO) prototype: loads an interior when the camera comes near it.
## Data: converter/interiors.py -> gamedata/env/interiors/index.json (per
## converted interior: placement, centre and load radius, entities with
## their .glb and world transform, the props' own lights, rooms) plus glb/
## and tex/ (diffuse textures as PNG). Read at runtime with GLTFDocument and
## Image (raw files, no import step). Each glTF material's GTA extras (shader,
## render bucket, textures, emissiveMultiplier) pick the self-contained
## quest_interior shader (opaque / cut-out, or alpha blend for decals).
## Unloaded past radius x 1.2.
##
## Budget (prototype): the high LOD only; at most MAX_LIGHTS of the props'
## lights as real shadowless lights (nearest the interior's centre first),
## the rest are left to the emissive surfaces and artificial interior ambient.

const INDEX := "res://gamedata/env/interiors/index.json"
const TEX := "res://gamedata/env/interiors/tex/%s.png"
## memory in play (11-11): an entry's lights may be packed (the streamer's interiors.json: InteriorLightsPack)
const LightsPack := preload("res://scripts/world/interior_lights_pack.gd")
const SHADER := preload("res://scripts/world/shaders/quest_interior.gdshader")
const MAX_LIGHTS := 16
const DIFFUSE_PARAMS := ["DiffuseSampler", "DiffuseTexSampler", "DiffuseSampler2"]

var env: Node
var entries: Array = []
var _loaded := {}      # name -> Node3D
var _meshes := {}      # glb path -> Array[ArrayMesh]
var _tex := {}
var _blend_shader: Shader
var _t := 0.0
var last_stats := {}
## step 2 round 10: the props' own lights (CLightAttr intensity -> energy x this; QC_TUNE key LAMP_K)
## step 2 round 21: 1 -> 40 with quest_environment INTERIOR_AMB_SCALE 16 -> 12 (critic env r20, Franklin's hall: the ceiling lamp
## lit nothing under the even ambient fill; at x1 the props' lights, falloff 1-3 m, added under 5 % to the walls)
var LAMP_K := 40.0
## the real lights' distance decay (Godot spot / omni attenuation: 1 / d^this under the range window; QC_TUNE key LAMP_ATTEN)
var LAMP_ATTEN := 2.0

func _ready() -> void:
	var tune = JSON.parse_string(OS.get_environment("QC_TUNE")) if not OS.get_environment("QC_TUNE").is_empty() else null
	if tune is Dictionary and tune.has("LAMP_K"):
		LAMP_K = float(tune["LAMP_K"])
	if tune is Dictionary and tune.has("REACH_REF"):
		REACH_REF = float(tune["REACH_REF"])
	if tune is Dictionary and tune.has("LAMP_ATTEN"):
		LAMP_ATTEN = float(tune["LAMP_ATTEN"])
	# QC_INTERIOR_PROTO=0: no prototype interiors (the pack's streamed
	# interiors.json draws them; diagnostics of duplicated surfaces)
	if not FileAccess.file_exists(INDEX) or OS.get_environment("QC_INTERIOR_PROTO") == "0":
		return
	var d = JSON.parse_string(FileAccess.get_file_as_string(INDEX))
	if d is Dictionary:
		entries = d.get("interiors", [])
	_blend_shader = Shader.new()
	_blend_shader.code = SHADER.code.replace("blend_mix, depth_draw_opaque", "blend_mix, depth_draw_never").replace(
		"\tAO = COLOR.r;", "\tALPHA = t.a * COLOR.a;\n\tAO = COLOR.r;")
	print("[interior] %d interiors in the index" % entries.size())

## Release 0.1 (12-23): the pass below also lights the pack's streamed interiors (env.inside, the room's exposure, the
## lamps), but it stopped at an empty prototype index. A fresh conversion makes no gamedata/env/interiors (a developer
## prototype), so no interior of the release was ever lit as one: the prologue's bank, the shops and homes stood in
## the street's light.
func _has_interiors() -> bool:
	return not entries.is_empty() or (get_parent() != null and get_parent().get("streamer") != null)

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("interiors", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	_t += delta
	if _t < 0.5 or not _has_interiors():
		return
	_t = 0.0
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var tp := Time.get_ticks_usec()
	_update_lamps()
	var hr := _clock_hour()
	if hr != _light_hour:
		_light_hour = hr
		_relight()
	tp = Population._probe("interiors.lamps", tp)
	var p := cam.global_position
	var now_inside := false
	for e in entries:
		var cc: Array = e["centre"]
		if _loaded.has(e["name"]) and p.distance_to(Vector3(cc[0], cc[1], cc[2])) < float(e.get("radius", 60.0)) - 25.0:
			now_inside = true   # within the rooms' extent (radius = half the rooms' box + 25 m)
	# interiors built into the pack (streamer interiors.json, streamed: true):
	# their entities are stream units, so the streamer stays visible
	var st = get_parent().get("streamer")
	var in_streamed := false
	# (the room by its portals, streamer.interior_tracked: a room box can reach far past
	# its walls, e.g. the diagonal road tunnels cs2_roadsb_tunnel_01-03)
	if not now_inside and st and st.has_method("interior_tracked"):
		var te: Dictionary = st.interior_tracked(p)
		in_streamed = not te.is_empty()
		if in_streamed:
			_pick_for_room(te)
	tp = Population._probe("interiors.tracked", tp)
	if env and "inside" in env and env.inside != (now_inside or in_streamed):
		env.inside = now_inside or in_streamed
		# the exterior map is hidden while inside a glb interior: the game
		# draws it only through the room's portals, and the pack's exterior
		# shell carries its own (lit, ceiling-less) copy of the walls
		if st:
			st.visible = not now_inside
		if env.weather:
			env.weather.frame_changed.emit()
	for e in entries:
		var c: Array = e["centre"]
		var d := p.distance_to(Vector3(c[0], c[1], c[2]))
		var r := float(e.get("radius", 60.0))
		if e.get("streamed", false) or _streamed(str(e["name"])):
			continue   # its entities are in the stream units (the pack's interiors.json)
		if d < r and not _loaded.has(e["name"]):
			load_interior(e)
		elif d > r * 1.2 and _loaded.has(e["name"]):
			_loaded[e["name"]].queue_free()
			_loaded.erase(e["name"])
			print("[interior] unloaded ", e["name"])
	tp = Population._probe("interiors.load", tp)
	_streamed_lights(st, p)
	tp = Population._probe("interiors.lights", tp)
	_light_masks(now_inside or in_streamed)
	Population._probe("interiors.masks", tp)

## perf round 3: by day (DAY_FROM_H .. DAY_TO_H) an interior's own lights, while the camera is outside it, light
## only its rooms (the streamer's ROOM_LAYER units), the peds and the vehicles; inside, and at night (when they
## light its porch and the walls by its windows), everything as before. The Mobile renderer evaluates up to 8
## omni + 8 spot lights per pixel on every mesh they reach, and the merged exterior units near a house reached
## them all: Forum Drive by day, 16 interior lights, 6.0 -> 3.5 ms GPU on the desktop proxy with the same image
## (FORMATS "Perf round 3"). QC_INTERIOR_LIGHTS_ALL=1: always everything.
const OUTSIDE_MASK := (1 << 16) | (1 << 18) | (1 << 19) | (1 << 15)   # streamer.ROOM_LAYER, vehicles, peds, the player's lit vehicle (VehicleHeadlight.OWN_VEHICLE_LAYER)
const DAY_FROM_H := 7.0
const DAY_TO_H := 19.0
var _masks_inside := -1   # 1: every layer, 0: OUTSIDE_MASK

func _light_masks(inside: bool, force := false) -> void:
	var h: float = env.weather.hour() if env and "weather" in env and env.weather else 12.0
	var day := h >= DAY_FROM_H and h < DAY_TO_H
	var all_on := inside or not day or OS.get_environment("QC_INTERIOR_LIGHTS_ALL") == "1"
	var state := int(all_on)
	if all_on and not inside and not day and night_portals_on():
		state = 2
	if not force and state == _masks_inside:
		return
	_masks_inside = state
	for root in _loaded.values():
		for c in (root as Node).get_children():
			if c is Light3D:
				(c as Light3D).light_cull_mask = _mask_of(c as Light3D)

## Interiors round 2: a light of a baked interior (its light is in the units' CUSTOM3) lights no map layer (1,
## streamer.ROOM_LAYER): peds and vehicles only, as quest_lights' baked map lights.
const BAKED_MASK_OFF := 1 | (1 << 16)
func _mask_of(l: Light3D) -> int:
	var m := OUTSIDE_MASK if _masks_inside == 0 else 0xFFFFF
	if _masks_inside == 2 and not l.get_meta("portal_reach", true):
		m = OUTSIDE_MASK
	return m & ~BAKED_MASK_OFF if l.get_meta("baked", false) else m

## Worst seconds (11-13), on by default: at night, with the camera outside an interior, a light
## of it whose lit volume (its range, and a spot's cone) reaches none of the interior's exterior portals lights only
## its rooms, the peds and the vehicles, as every interior light does by day; the lights that reach a portal light
## every layer as before. Measured (headset sW, 22:00, two drives): passing the kt1_04 road tunnel beside the freeway
## (its 16 real lights streamed within 95 m: eight 50 m spots pointing down from its ceiling, eight 4 m spots) the App
## GPU time went 18 -> 42-51 ms for ~3 s with no pipeline compiled, 18-26 fps for 4-6 s; by day (the outside mask)
## nothing. Godot pairs a spot with every mesh its range box touches (tan(angle) x range to the sides): the freeway's
## merged units ran eight spot loops on every vertex although the 45-degree cones point into the tunnel's floor.
## A light that cannot reach a portal lit the exterior only through the interior's walls (no shadows on these lights).
## Desktop pixel check (night_cost_probe `int_portals`, 22:00, four poses beside the tunnel, --no-population): 0 px at
## three, within the pose's own frame-to-frame noise at the fourth. QC_OLD_INTERIOR_NIGHT_PORTALS=1: as before (every
## layer at night); QC_INTERIOR_NIGHT_PORTALS=0 / 1 (the probe's switch) wins over both.
## (11-13, headset sX ABBA at 22:00: OFF by default again. It removed the tunnel's GPU burst, but the night drives got
## worse overall: 84.9-85.1 % of frames on the 45 cadence and p10 34-35 with it, 90.1-90.3 % and p10 36-37 without;
## the frames lost to App >= 19.5 ms rose 295-375 -> 459-463. Cause not found. QC_INTERIOR_NIGHT_PORTALS=1: on.)
static func night_portals_on() -> bool:
	return OS.get_environment("QC_INTERIOR_NIGHT_PORTALS") == "1"

## Whether a light (pack dict: pos, falloff, type 2 = spot with dir and cone_outer) can reach one of the entry's
## exterior portals (portal_list entries with room 0 on one side; corners in the interior's GTA axes, xf the
## interior's transform). Conservative: the portal's bounding sphere against the light's sphere and, for a spot, its
## cone widened by the portal's angular radius. An entry without portals: true (as before).
static func light_reaches_exterior_portal(l: Dictionary, e: Dictionary, margin := 1.0) -> bool:
	var pl: Array = e.get("portal_list", [])
	var x: Array = e.get("xf", [])
	if pl.is_empty() or x.size() < 12:
		return true
	var t := Transform3D(Basis(Vector3(x[0], x[1], x[2]), Vector3(x[3], x[4], x[5]), Vector3(x[6], x[7], x[8])), Vector3(x[9], x[10], x[11]))
	var lp := Vector3(l["pos"][0], l["pos"][1], l["pos"][2])
	var r := float(l.get("falloff", 0.0)) + margin
	var spot := int(l.get("type", 0)) == 2
	var dir := Vector3(l["dir"][0], l["dir"][1], l["dir"][2]) if l.has("dir") else Vector3.ZERO
	spot = spot and dir.length() > 0.1
	var ang := deg_to_rad(clampf(float(l.get("cone_outer", 89.0)), 1.0, 89.0))
	for pt in pl:
		if int(pt["from"]) != 0 and int(pt["to"]) != 0:
			continue
		var cs: Array = pt["corners"]
		var ctr := Vector3.ZERO
		var pts: Array[Vector3] = []
		for c in cs:
			var w := t * Vector3(float(c[0]), float(c[2]), -float(c[1]))
			pts.append(w)
			ctr += w
		ctr /= maxf(1.0, float(pts.size()))
		var rad := 0.0
		for w in pts:
			rad = maxf(rad, ctr.distance_to(w))
		rad += margin
		var dc := lp.distance_to(ctr)
		if dc > r + rad:
			continue
		if not spot or dc <= rad:
			return true
		var a := (ctr - lp).angle_to(dir.normalized())
		if a <= ang + asin(clampf(rad / dc, 0.0, 1.0)):
			return true
	return false

## Whether the streamed interior entry's lights are baked into its units (quest_lights baked_interiors.json).
func _entry_baked(e: Dictionary) -> bool:
	var ml = get_parent().get("lights") if get_parent() else null
	return ml != null and ml.has_method("interior_baked") and ml.interior_baked(str(e.get("id", "")))

## The lights of the loaded baked interiors, on at this hour (QuestEnvironment's interior light meter adds them as
## the bake draws them: quest_lights.interior_bake_k x the bake's light model).
func baked_light_dicts() -> Array:
	var out: Array = []
	for key in _loaded:
		var root: Node3D = _loaded[key]
		if root.get_meta("baked", false):
			out.append_array(root.get_meta("baked_lights", []))
	return out

## Streamed interiors (the pack's interiors.json): the meshes come with the
## stream units; their props' own lights are made here, as for the prototype
## (the nearest MAX_LIGHTS to the centre). Created within the entry's radius,
## freed beyond x1.2.
func _streamed_lights(st, p: Vector3) -> void:
	if st == null or not st.has_method("interiors"):
		return
	var changed := false
	# story-state interiors (10-30): the story layers' interiors shown now come with the island's (all_interiors);
	# one whose layer went off loses its lights here
	if not OLD_SCAN and st.has_method("all_interiors") and "extra_interiors" in st:
		_streamed_lights_kept(st, p)
		return
	var list: Array = st.all_interiors() if st.has_method("all_interiors") else st.interiors()
	var ids := {}
	for e in list:
		ids["s:" + str(e.get("id", e.get("name", "")))] = true
	for key in _loaded.keys():
		if String(key).begins_with("s:") and not ids.has(key):
			_loaded[key].queue_free()
			_loaded.erase(key)
			_extra.erase(key)
			changed = true
	for e in list:
		var key := "s:" + str(e.get("id", e.get("name", "")))
		var c: Array = e.get("centre", [0, 0, 0])
		var d := p.distance_to(Vector3(c[0], c[1], c[2]))
		var r := float(e.get("radius", 60.0))
		if d < r and not _loaded.has(key):
			var tmk := Time.get_ticks_usec()
			var root := Node3D.new()
			root.name = "StreamedLights_%d" % _loaded.size()
			add_child(root)
			_loaded[key] = root
			var n := _streamed_root_lights(key, root, e)
			changed = true
			print("[interior] streamed %s: %d real + %d volume lights of %d (hour %d)" % [key, n, (_extra[key] as Array).size(),
				LightsPack.count(e), _light_hour])
			FrameProbe.add("interiors.make", Time.get_ticks_usec() - tmk)
		elif d > r * 1.2 and _loaded.has(key):
			_loaded[key].queue_free()
			_loaded.erase(key)
			_extra.erase(key)
			changed = true
	if changed:
		var tpx := Time.get_ticks_usec()
		_push_extra()
		FrameProbe.add("interiors.extra", Time.get_ticks_usec() - tpx)

## Main-thread round 7 (11-16): the 0.5 s pass above read every interior of the island (449, plus the story layers' shown
## ones) twice, building its "s:<id>" key twice (a string concatenation each), a dictionary of all the keys, and a
## Vector3 of its centre, to find the few within their radius. The keys, centres and radii are kept for the streamer's
## two lists (its interiors() array and its extra_interiors array, the same objects until either is replaced or grows)
## and the pass is the same distance test on the kept values, in the same order, with the same creations and frees in
## the same order. QC_OLD_INTERIOR_LIGHT_SCAN=1: as before.
static var OLD_SCAN := OS.get_environment("QC_OLD_INTERIOR_LIGHT_SCAN") == "1"
var _scan_base: Array = []
var _scan_extra: Array = []
var _scan_n := -1
var _scan_extra_n := -1
var _scan_keys := PackedStringArray()
var _scan_centres := PackedVector3Array()
var _scan_radii := PackedFloat64Array()
var _scan_entries: Array = []
var _scan_ids := {}
var scan_rebuilds := 0   ## (tests, measurement) times the kept lists were made

func _scan_keep(st) -> void:
	var base: Array = st.interiors()
	var extra: Array = st.extra_interiors
	if is_same(base, _scan_base) and is_same(extra, _scan_extra) and base.size() == _scan_n and extra.size() == _scan_extra_n:
		return
	_scan_base = base
	_scan_extra = extra
	_scan_n = base.size()
	_scan_extra_n = extra.size()
	scan_rebuilds += 1
	# (all_interiors' order: the pack's, then the story layers')
	_scan_entries = base + extra if not extra.is_empty() else base.duplicate()
	var n := _scan_entries.size()
	_scan_keys.resize(n)
	_scan_centres.resize(n)
	_scan_radii.resize(n)
	_scan_ids = {}
	for i in n:
		var e: Dictionary = _scan_entries[i]
		var key := "s:" + str(e.get("id", e.get("name", "")))
		_scan_keys[i] = key
		_scan_ids[key] = true
		var c: Array = e.get("centre", [0, 0, 0])
		_scan_centres[i] = Vector3(c[0], c[1], c[2])
		_scan_radii[i] = float(e.get("radius", 60.0))

func _streamed_lights_kept(st, p: Vector3) -> void:
	_scan_keep(st)
	var changed := false
	for key in _loaded.keys():
		if String(key).begins_with("s:") and not _scan_ids.has(key):
			_loaded[key].queue_free()
			_loaded.erase(key)
			_extra.erase(key)
			changed = true
	for i in _scan_keys.size():
		var key := _scan_keys[i]
		var d := p.distance_to(_scan_centres[i])
		var r := _scan_radii[i]
		if d < r and not _loaded.has(key):
			var tmk := Time.get_ticks_usec()
			var e: Dictionary = _scan_entries[i]
			var root := Node3D.new()
			root.name = "StreamedLights_%d" % _loaded.size()
			add_child(root)
			_loaded[key] = root
			var n := _streamed_root_lights(key, root, e)
			changed = true
			var tpr := Time.get_ticks_usec()
			_log("[interior] streamed %s: %d real + %d volume lights of %d (hour %d)" % [key, n, (_extra[key] as Array).size(),
				LightsPack.count(e), _light_hour])
			FrameProbe.add("interiors.mk.print", Time.get_ticks_usec() - tpr)
			FrameProbe.add("interiors.make", Time.get_ticks_usec() - tmk)
		elif d > r * 1.2 and _loaded.has(key):
			_loaded[key].queue_free()
			_loaded.erase(key)
			_extra.erase(key)
			changed = true
	if changed:
		var tpx := Time.get_ticks_usec()
		_push_extra()
		FrameProbe.add("interiors.extra", Time.get_ticks_usec() - tpx)

## Main-thread round 7 (11-16): the "[interior] streamed" line printed by a WorkerThreadPool task, as the traffic cars'
## summary lines are (GtaVehicle.log_async): the print was 10.7 of the 11.8 ms of a light root's frame on the desktop
## (a debug build flushes stdout and the log file at every print). The same line; it may come out a few ms later than
## the lines around it. QC_OLD_INTERIOR_PRINT=1: printed in the frame, as before.
static var OLD_PRINT := OS.get_environment("QC_OLD_INTERIOR_PRINT") == "1"
var _log_tasks: Array[int] = []

func _log(line: String) -> void:
	if OLD_PRINT:
		print(line)
		return
	# (finished print tasks waited for: every WorkerThreadPool task must be, to free it)
	for i in range(_log_tasks.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_log_tasks[i]):
			WorkerThreadPool.wait_for_task_completion(_log_tasks[i])
			_log_tasks.remove_at(i)
	_log_tasks.append(WorkerThreadPool.add_task(func() -> void: print(line), false, "interior line"))

func _exit_tree() -> void:
	for id in _log_tasks:
		WorkerThreadPool.wait_for_task_completion(id)
	_log_tasks.clear()

func _push_extra() -> void:
	var ml = get_parent().get("lights")
	if ml and "extra_lights" in ml:
		var all: Array = []
		for k in _extra:
			all.append_array(_extra[k])
		ml.extra_lights = all

## A streamed interior's lights under `root`: the real ones (_add_lights) and the rest as light volumes
## (quest_lights: not bound by the Mobile renderer's 8 + 8 lights per mesh). Returns the real count.
func _streamed_root_lights(key: String, root: Node3D, e: Dictionary) -> int:
	var baked := _entry_baked(e)
	root.set_meta("baked", baked)
	var n := _add_lights(root, e)
	var rest: Array = []
	if baked:
		# interiors round 2: the map has these lights in its units already (no volumes; the real ones: peds / vehicles)
		root.set_meta("baked_lights", LightsPack.lights(e).filter(func(l): return float(l.get("falloff", 0.0)) >= 0.05 and float(l.get("intensity", 0.0)) > 0.0))
		_extra[key] = rest
		return n
	for l in (root.get_meta("rest", []) as Array):
		var ld: Dictionary = (l as Dictionary).duplicate()
		ld["energy"] = float(l["intensity"]) * 0.028 * PI / 40.0 * LAMP_K
		rest.append(ld)
	_extra[key] = rest
	return n

var _extra := {}

## World-pack round: an interior light's own CLightAttr hour flags (interiors.json / index.json "hours", bit h = on at
## hour h, as quest_lights._lit). Perf round 6 found them ignored: 25 of v_franklins' 71 lights are daylight fills
## (07:00-19:59) that were on at night. Only the lights on at this hour are candidates for the MAX_LIGHTS real lights
## (nearest the centre first, as before) and the volumes; the pick is redone when the clock's hour changes.
## QC_INTERIOR_LIGHT_HOURS=0: every light, as before.
var _light_hour := -1

static func light_on(l: Dictionary, hour: int) -> bool:
	if not l.has("hours") or OS.get_environment("QC_INTERIOR_LIGHT_HOURS") == "0":
		return true
	return ((int(l["hours"]) >> (posmod(hour, 24))) & 1) == 1

## Interior round 1 (10-25): an interior whose every room's timecycle modifier takes away all daylight
## (natural_ambient_multiplier 0: the dt1_05 car park's "carpark", the road tunnels' "tunnel_white") keeps its
## lights on at every hour. The game's dt1_05 car park at 12:00 is lit exactly as at 21:00 (floor 92 / 98, the
## same tubes lit) although 120 of its 142 lights carry the night hour flags (0xF0003F: 20:00-05:59). INFERRED:
## the flags hold where daylight could stand in for the lamp. QC_INTERIOR_SEALED_HOURS=1: the flags everywhere.
var _sealed_cache := {}
func _sealed(e: Dictionary) -> bool:
	if OS.get_environment("QC_INTERIOR_SEALED_HOURS") == "1":
		return false
	var key := str(e.get("id", e.get("name", "")))
	if _sealed_cache.has(key):
		return _sealed_cache[key]
	var tc = env.get("timecycle") if env else null
	var mods: Dictionary = tc.doc.get("tc_modifiers", {}) if tc else {}
	var n := 0
	var dark := 0
	for r in e.get("rooms", []):
		if r.get("limbo", false):
			continue
		var m := str(r.get("timecycle", "")).to_lower()
		if not mods.has(m):
			continue
		n += 1
		var v = (mods[m] as Dictionary).get("natural_ambient_multiplier")
		if v is Array and float(v[0]) <= 0.0:
			dark += 1
	var s := n > 0 and dark == n
	_sealed_cache[key] = s
	return s

func _clock_hour() -> int:
	var h: float = env.weather.hour() if env and "weather" in env and env.weather else 12.0
	return int(floor(h)) % 24

## The hour changed: every loaded interior's lights are picked again.
func _relight() -> void:
	var any_streamed := false
	for key in _loaded:
		any_streamed = _relight_root(key) or any_streamed
	if any_streamed:
		_push_extra()

## One interior's lights made again; true when it is a streamed one (its volumes changed: _push_extra).
func _relight_root(key: String) -> bool:
	var root: Node3D = _loaded[key]
	if not root.has_meta("entry"):
		return false
	for c in root.get_children():
		if c is Light3D:
			root.remove_child(c)
			c.queue_free()
	var e: Dictionary = root.get_meta("entry")
	if String(key).begins_with("s:"):
		_streamed_root_lights(key, root, e)
		return true
	_add_lights(root, e)
	return false

## Lamp energies follow the environment's exposure (street at first, the
## room's once the camera is inside).
func _update_lamps() -> void:
	var pe: float = env.pre_exposure if env and "pre_exposure" in env else 1.0
	for root in _loaded.values():
		for c in root.get_children():
			if c is Light3D and c.has_meta("base_energy"):
				c.light_energy = float(c.get_meta("base_energy")) * pe

## The index entry whose rooms contain `p` (Godot coordinates): within the
## rooms' extent (radius - 25 m) of its centre, nearest first; {} when none.
## The same rule as script_host._interior_entry (GET_INTERIOR_AT_COORDS).
func entry_at(p: Vector3) -> Dictionary:
	var best := {}
	var best_d := INF
	for e in entries:
		var c: Array = e.get("centre", [0, 0, 0])
		var d := p.distance_to(Vector3(c[0], c[1], c[2]))
		if d < float(e.get("radius", 60.0)) - 25.0 and d < best_d:
			best = e
			best_d = d
	return best

## True when the streamed pack carries this MLO itself (round 6e: once the
## all-interiors pack is in, the prototype's copy of v_franklins would draw
## a second, duplicate interior). QC_INTERIOR_PROTO=1 forces the prototype.
var _streamed_names := {}
var _streamed_root := ""
func _streamed(name: String) -> bool:
	if OS.get_environment("QC_INTERIOR_PROTO") == "1":
		return false
	var st = get_parent().get("streamer")
	if st == null or not st.has_method("interiors"):
		return false
	var linked_now := str(st.get("linked")) if st.get("linked") != null else ""
	if _streamed_root != str(st.get("root")) + linked_now:
		_streamed_root = str(st.get("root")) + linked_now
		_streamed_names.clear()
		if st.has_method("pack_interior_names"):
			_streamed_names = st.pack_interior_names()   # (the story layers' interiors too, 10-30)
		else:
			for se in st.interiors():
				_streamed_names[str(se.get("name", "")).to_lower()] = true
	return _streamed_names.has(name.to_lower())

func is_loaded(name: String) -> bool:
	return _loaded.has(name)

func load_interior(e: Dictionary) -> Node3D:
	var t0 := Time.get_ticks_msec()
	var root := Node3D.new()
	root.name = "Interior_" + str(e["name"])
	add_child(root)
	_loaded[e["name"]] = root
	var n := 0
	var tris := 0
	for inst in e.get("entities", []):
		var xf: Array = inst["xf"]
		var t := Transform3D(Basis(Vector3(xf[0], xf[1], xf[2]), Vector3(xf[3], xf[4], xf[5]), Vector3(xf[6], xf[7], xf[8])),
			Vector3(xf[9], xf[10], xf[11]))
		for m in _glb_meshes(str(inst["glb"])):
			var mi := MeshInstance3D.new()
			mi.mesh = m
			mi.transform = t
			mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
			mi.layers = 1 | (1 << 16)   # perf round 3: streamer.ROOM_LAYER (_light_masks)
			root.add_child(mi)
			n += 1
			for s in m.get_surface_count():
				tris += m.surface_get_array_index_len(s) / 3
	var nl := _add_lights(root, e)
	var nls: int = LightsPack.count(e)
	last_stats = {"meshes": n, "triangles": tris, "lights": nl, "lights_in_data": nls, "ms": Time.get_ticks_msec() - t0}
	print("[interior] loaded %s: %d meshes, %d triangles, %d of %d lights in %d ms" % [e["name"], n, tris, nl, nls, last_stats["ms"]])
	return root

static func light_centre_of(e: Dictionary) -> Vector3:
	var c: Array = e.get("light_centre", e.get("centre", [0, 0, 0]))
	return Vector3(c[0], c[1], c[2])

## Release 0.1 (12-23): in a large interior the MAX_LIGHTS real lights are the nearest to the middle of the room the
## camera is in, not to the interior's: v_cashdepot (99 lights, 38 m long; the prologue starts in its reception, 18 m
## from the middle) lit none of the reception's lamps for real, and the light meter (QuestEnvironment, real lights only)
## read the room as dark and raised the exposure 8 times. Only where the room's middle is over ROOM_PICK_M from the
## interior's (small houses keep their pick) and the room is at most ROOM_PICK_MAX long (not the road tunnels, whose
## one room's middle says nothing). QC_OLD_INTERIOR_PICK=1: as before.
const ROOM_PICK_M := 8.0
const ROOM_PICK_MAX := 40.0
static var OLD_PICK := OS.get_environment("QC_OLD_INTERIOR_PICK") == "1"

## Where the real lights are picked around with the camera in room `room` of `e`.
static func pick_centre(e: Dictionary, room: int) -> Vector3:
	var lc := light_centre_of(e)
	var rooms: Array = e.get("rooms", [])
	if room < 0 or room >= rooms.size() or not (rooms[room] as Dictionary).has("aabb"):
		return lc
	var b: Array = rooms[room]["aabb"]
	var lo := Vector3(b[0][0], b[0][1], b[0][2])
	var hi := Vector3(b[1][0], b[1][1], b[1][2])
	var rc := (lo + hi) * 0.5
	if (hi - lo)[(hi - lo).max_axis_index()] > ROOM_PICK_MAX or rc.distance_to(lc) <= ROOM_PICK_M:
		return lc
	return rc

func _pick_for_room(e: Dictionary) -> void:
	if OLD_PICK or LightsPack.count(e) <= MAX_LIGHTS:
		return
	var key := "s:" + str(e.get("id", e.get("name", "")))
	if not _loaded.has(key):
		return
	var root: Node3D = _loaded[key]
	var at := pick_centre(e, int(e.get("room", -1)))
	if at.is_equal_approx(root.get_meta("pick_at", light_centre_of(e))):
		return
	root.set_meta("pick_at", at)
	_relight_root(key)
	_push_extra()

## The props' own lights of an interior entry (prototype index or the pack's
## interiors.json, same fields): the nearest MAX_LIGHTS to the centre become
## real shadowless lights under `root`. Returns how many.
func _add_lights(root: Node3D, e: Dictionary) -> int:
	# (12-23: "light_centre", the centre of the room boxes as the game stores them: the rooms were put in their places,
	# and picking from the new centre dropped lamps the picture had, e.g. the one by v_franklins' front door)
	var centre: Vector3 = root.get_meta("pick_at", light_centre_of(e))
	root.set_meta("entry", e)
	if _light_hour < 0:
		_light_hour = _clock_hour()
	var sealed := _sealed(e)
	var tk := Time.get_ticks_usec()
	var ls: Array = LightsPack.lights(e).filter(func(l): return sealed or light_on(l, _light_hour))
	ls.sort_custom(func(a, b): return centre.distance_to(Vector3(a["pos"][0], a["pos"][1], a["pos"][2])) < centre.distance_to(Vector3(b["pos"][0], b["pos"][1], b["pos"][2])))
	tk = Population._probe("interiors.mk.pick", tk)   # (main-thread round 7: a light root's parts)
	var nl := 0
	var pe: float = env.pre_exposure if env and "pre_exposure" in env else 1.0
	root.set_meta("rest", ls.slice(MAX_LIGHTS))
	for l in ls:
		if nl >= MAX_LIGHTS:
			break
		# perf round 6: a light of no range lights nothing (the corona-only lights, CLightAttr falloff 0.03 m); the
		# Mobile renderer still paired it with every mesh around. Its slot stays used (the same lights are real)
		if float(l["falloff"]) < 0.05 or float(l["intensity"]) <= 0.0:
			nl += 1
			continue
		var lt: Light3D = SpotLight3D.new() if int(l["type"]) == 2 else OmniLight3D.new()
		var be := float(l["intensity"]) * 0.028 * PI / 40.0 * LAMP_K * reach_k(l)
		lt.set_meta("base_energy", be)
		lt.light_color = Color(l["colour"][0], l["colour"][1], l["colour"][2])
		lt.light_energy = be * pe
		lt.shadow_enabled = false
		if root.get_meta("baked", false):
			lt.set_meta("baked", true)
		lt.set_meta("portal_reach", light_reaches_exterior_portal(l, e))
		lt.light_cull_mask = _mask_of(lt)
		if lt is SpotLight3D:
			(lt as SpotLight3D).spot_range = float(l["falloff"])
			(lt as SpotLight3D).spot_angle = clampf(float(l["cone_outer"]), 1.0, 89.0)
			(lt as SpotLight3D).spot_attenuation = LAMP_ATTEN
		else:
			(lt as OmniLight3D).omni_range = float(l["falloff"])
			(lt as OmniLight3D).omni_attenuation = LAMP_ATTEN
		root.add_child(lt)
		var lp := Vector3(l["pos"][0], l["pos"][1], l["pos"][2])
		lt.global_position = lp
		var dir := Vector3(l["dir"][0], l["dir"][1], l["dir"][2])
		if dir.length() > 0.1:
			lt.look_at(lp + dir, Vector3.UP if absf(dir.normalized().y) < 0.99 else Vector3.FORWARD)
		nl += 1
	Population._probe("interiors.mk.nodes", tk)
	return nl

## The real interior lights now in the tree that light the map (QuestEnvironment's interior light meter; a baked
## interior's are left out: baked_light_dicts).
func real_lights() -> Array:
	var out: Array = []
	for root in _loaded.values():
		for c in (root as Node).get_children():
			if c is Light3D and (c as Light3D).light_energy > 0.0 and not c.get_meta("baked", false):
				out.append(c)
	return out

## Interior round 1 (10-25): the energy of a long-reach light. A real light falls off as 1 / d^LAMP_ATTEN (inverse
## square); the game's (CodeWalker's public LightPS: saturate((1 - x) / (1 + k x^2)), x = d / range, k = the light's
## falloff exponent) is near flat over the first fifth of the range. LAMP_K was fitted on Franklin's lamps (ranges of
## 1-3 m, where the two agree within ~1 m); the kt1_04 road tunnel's 8 ceiling spots (intensity 0.5, range 50 m,
## k 8) lit its floor 4.9 m below at 1 / 24 of the game's curve: the road read black (66 in the game). The energy is
## raised so the two agree at REACH_REF x the range (x1 under 1 m). QC_TUNE key REACH_REF (0: off).
var REACH_REF := 0.2
func reach_k(l: Dictionary) -> float:
	var r := float(l.get("falloff", 1.0))
	var d := REACH_REF * r
	if REACH_REF <= 0.0 or d <= 1.0:
		return 1.0
	var k := maxf(float(l.get("falloff_exponent", 1.0)), 0.0)
	var gta := clampf((1.0 - REACH_REF) / (1.0 + k * REACH_REF * REACH_REF), 0.0, 1.0)
	return maxf(1.0, pow(d, LAMP_ATTEN) * gta)

## The glb's "high" meshes, materials from the GTA extras.
func _glb_meshes(path: String) -> Array:
	if _meshes.has(path):
		return _meshes[path]
	var out := []
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if not FileAccess.file_exists(path) or doc.append_from_file(ProjectSettings.globalize_path(path), st) != OK:
		push_warning("quest_interiors: cannot read " + path)
		_meshes[path] = out
		return out
	var js: Dictionary = st.json
	var mats: Array = js.get("materials", [])
	var jmeshes: Array = js.get("meshes", [])
	var gmeshes := st.get_meshes()
	for i in gmeshes.size():
		var lod: String = jmeshes[i].get("name", "high")
		if lod != "high" and lod != "high:ns":
			continue
		var im: ImporterMesh = gmeshes[i].mesh
		var prims: Array = jmeshes[i].get("primitives", [])
		var am := ArrayMesh.new()
		var gmats := st.get_materials()
		for s in im.get_surface_count():
			# the importer may merge or reorder primitives: find each surface's
			# glTF material by identity, not by primitive order
			var mi_idx := gmats.find(im.get_surface_material(s))
			if mi_idx < 0 and s < prims.size() and prims[s].has("material"):
				mi_idx = int(prims[s]["material"])
			if mi_idx < 0 or mi_idx >= mats.size():
				continue
			var mat := _material(mats[mi_idx].get("extras", {}))
			if mat == null:
				continue
			am.add_surface_from_arrays(im.get_surface_primitive_type(s), im.get_surface_arrays(s))
			am.surface_set_material(am.get_surface_count() - 1, mat)
		if am.get_surface_count() > 0:
			out.append(am)
	_meshes[path] = out
	return out

var _placeholder := {}

## True when the texture is pure magenta: >= 58 of 64 texels of an 8 x 8
## reduction with red and blue > 0.9 and green < 0.1 (the rule the Quest pack
## uses in classify(); of 41,077 colour textures it catches only gz_v_ducttape,
## where a looser test also caught pink neon and pool-ball textures).
func _is_placeholder(key: String) -> bool:
	if _placeholder.has(key):
		return _placeholder[key]
	var res := false
	var p := TEX % key
	if FileAccess.file_exists(p):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(p)) == OK:
			img.resize(8, 8, Image.INTERPOLATE_BILINEAR)
			var n := 0
			for y in 8:
				for x in 8:
					var c := img.get_pixel(x, y)
					if c.r > 0.9 and c.b > 0.9 and c.g < 0.1:
						n += 1
			res = n >= 58
	_placeholder[key] = res
	return res

func _texture(key: String) -> Texture2D:
	if _tex.has(key):
		return _tex[key]
	var t: Texture2D = null
	var p := TEX % key
	if FileAccess.file_exists(p):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(p)) == OK:
			img.generate_mipmaps()
			t = ImageTexture.create_from_image(img)
	_tex[key] = t
	return t

func _material(ex: Dictionary) -> Material:
	var sh := str(ex.get("shader", ""))
	# normal-only / ambient-only decals change what is below them (their
	# texture is a normal map / an AO mask): never drawn as colour
	if sh.is_empty() or sh.contains("shadow_only") or sh.contains("geomnightonly") or sh.begins_with("water") or sh.contains("mirror") 			or sh == "decal_normal_only" or sh == "decal_amb_only" or sh == "cable":
		return null
	var texs: Dictionary = ex.get("textures", {})
	var params: Dictionary = ex.get("params", {})
	var bucket := int(ex.get("bucket", 0))
	var m := ShaderMaterial.new()
	m.shader = _blend_shader if bucket == 1 or bucket == 2 else SHADER
	if bucket == 1 or bucket == 2:
		m.render_priority = 1
	for p in DIFFUSE_PARAMS:
		if texs.has(p):
			var t := _texture(str(texs[p]))
			# round 6c: a solid-magenta diffuse is the data's own placeholder
			# (v_franklins v_57_ducttape: gz_v_ducttape over the hall skylight
			# and the porch door jambs, which the game shows clear): not drawn
			if t and _is_placeholder(str(texs[p])):
				return null
			if t:
				m.set_shader_parameter("albedo_tex", t)
			break
	m.set_shader_parameter("cutout", bucket == 3)
	if sh.contains("emissive"):
		var em = params.get("emissiveMultiplier", [1.0])
		m.set_shader_parameter("emissive", float(em[0]) if em is Array else float(em))
		m.set_shader_parameter("night_only", sh.contains("night"))
	return m
