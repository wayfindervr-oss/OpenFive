class_name DoorSystem
extends Node3D
## The map's doors (doors round 10-27; FORMATS.md "Doors round 10-27"): every door placement of the map and the
## interiors (converter/doors.py -> gamedata/quest/layers/doors) gets collision and moves as in the game.
##
## * Hinged doors swing about their model's vertical axis through its origin when the player, a ped or a vehicle
##   pushes them (the pusher's circle keeps the panel out of it), coast, and swing back shut on a spring; the game's
##   tuning (doortuning.meta: rotation limit and direction, latch, DontCloseWhenTouched, DelayDoorClosingForPlayer,
##   TorqueAngularVelocityLimit) shapes that. The spring and damping are INFERRED.
## * Sliding doors, garage doors and barrier arms open by themselves (the tuning's AutoOpen volume / rate / flags) for
##   who the flags allow, and close again.
## * The game's door system (ScriptHost.doors: ADD_DOOR_TO_SYSTEM, DOOR_SYSTEM_SET_DOOR_STATE / _SET_OPEN_RATIO,
##   SET_STATE_OF_CLOSEST_DOOR_OF_TYPE, as the story's shop / building scripts call them): a locked door is held at
##   its open ratio (a wall when shut), an unlocked one is free.
## * Budget: only the LIVE_MAX doors nearest the camera within LIVE_R are bodies (AnimatableBody3D, the door's own
##   bound); a door at rest is drawn by the merged map, a displaced one by its own mesh while the merged copy is
##   hidden through the map shaders' knock list (KnockList, its KNOCK_MAX share).
##
## Lead hook (scripts/main.gd): add one DoorSystem to the world; it finds the camera, the player (class Player), the
## ScriptHost (a node named "ScriptHost") and the Population by itself, or they can be set. `QC_DOORS=0` turns it off,
## `QC_DOORS_ROOT=<path>` reads another build.

const ROOT := "res://gamedata/quest/layers/doors"
const TILE_MAGIC := "QDR1"
const ROW := 14
const LOAD_R := 128.0
const LIVE_R := 40.0
const LIVE_MAX := 24
const GROUP := &"qc_door_system"
static var OLD_DOOR_ORDER := OS.get_environment("QC_OLD_DOOR_ORDER") == "1"
## (12-23) A door that starts to move before its own mesh is read waited for the read: 1,515 ms in one frame of a city
## drive (the read queues behind the streamer's loads). Now its merged copy stays until the read is in.
## QC_OLD_DOOR_WAIT=1: waits, as before.
static var OLD_DOOR_WAIT := OS.get_environment("QC_OLD_DOOR_WAIT") == "1"
const GLASS_KEEP_R := 120.0    ## a door with broken glass stays live (draws itself) this close (INFERRED: the game restores
                               ## broken map glass when its section streams out; ours when the door's tile unloads)
const GLASS_FX := "glass_smash"  ## core ptfx at a pane's break (gamedata/ptfx/core/glass_smash: INFERRED pick of the
                                 ## game's glass effects glass_smash / glass_shards for a map pane)
const KNOCK_MAX := 16          ## this node's share of KnockList (the shaders' list)
const CHECK_S := 0.25
const SHOW_EPS := 0.005        ## rad / open ratio past which the door draws itself (the merged copy hidden)
const STD_LIMIT_DEG := 90.0    ## INFERRED: RotationLimitAngle 0 (the data's "no limit" tuning says 89)
const BARRIER_DEG := 85.0      ## INFERRED: a barrier arm's raised angle
const GARAGE_DEG := 90.0       ## a garage door ends level under the roof
const SPRING_K := 2.5          ## INFERRED: the hinged doors' return spring (1/s^2) and damping (1/s)
const SPRING_C := 2.0
const DELAY_CLOSE_S := 1.0     ## INFERRED: DelayDoorClosingForPlayer's hold after the player's last touch
const LATCH_RAD := 0.05        ## a latching door shuts within this angle (INFERRED)
const PLAYER_R := 0.42         ## the player's capsule (0.3 m) + a margin: the door moves before the body touches
const PED_R := 0.38
const PED_REACH := 25.0
const CAR_REACH := 40.0
const AUTO_R := 1.5            ## INFERRED: the auto-open reach (m) past the panel's half length, x AutoOpenRadiusModifier
const F_HIDEABLE := 1
const F_INTERIOR := 2
const STANDARD := "standard"
const SLIDE_H := "slide_h"
const SLIDE_V := "slide_v"
const GARAGE := "garage"
const BARRIER := "barrier"
## the game's door states (DOOR_SYSTEM_SET_DOOR_STATE, the natives' public docs): 0 unlocked, 1 locked,
## 2 force-locked until out of the area, 3 force-unlocked this frame, 4 force-locked this frame, 5 force-open this frame,
## 6 force-closed this frame
const LOCKED_STATES := [1, 2, 4, 6]

var camera: Camera3D
var player: Node3D
var host: Node                 ## ScriptHost (its `doors`)
var population: Node           ## Population (its `peds.peds`)
var root := OS.get_environment("QC_DOORS_ROOT") if OS.has_environment("QC_DOORS_ROOT") else ROOT
var enabled := OS.get_environment("QC_DOORS") != "0"
var stats := {"tiles": 0, "doors": 0, "live": 0, "knocked": 0, "pushes": 0, "registered": 0, "matched": 0,
	"step_us_max": 0}

var _index: Dictionary = {}
var _names: PackedStringArray = PackedStringArray()
var _arch: Dictionary = {}           ## archetype index -> doc (+ "_d": the prepared door)
var _offsets: Dictionary = {}
var _tiles: Dictionary = {}          ## Vector2i -> PackedFloat32Array rows
var _tile_tasks: Dictionary = {}
var _tile_out: Dictionary = {}
var _mutex := Mutex.new()
var _doors: Dictionary = {}          ## "tx,tz,i" -> Door
var _live: Array = []                ## Door with a body
var _reg_map: Dictionary = {}        ## door system key -> Door key
var _by_hash: Dictionary = {}        ## model hash (u32) -> [Door key]: the door system's lookup
var _tiles_gen := 0                  ## bumped when the loaded doors change: unmatched entries are tried again
var _miss: Dictionary = {}           ## door system key -> _tiles_gen it last failed at
var _check_t := 0.0
var _time := 0.0
var _mats: Dictionary = {}
var _meshes: Dictionary = {}
var _pending_tex: Array = []         ## [doc, material] whose texture is still loading

class Door:
	var key := ""
	var arch := -1
	var xf := Transform3D()
	var inv := Transform3D()
	var flags := 0
	var q := 0.0                  ## open amount: radians (hinged), 0..1 (the others)
	var vel := 0.0
	var locked := false
	var lock_q := 0.0
	var force_open := false
	var reg := ""                 ## the door system entry holding it
	var body: AnimatableBody3D
	var visual: Node3D
	var knocked := false
	var touched_t := -100.0
	var touched_ever := false
	var dist := 0.0
	var target := 0.0
	## glass round 11-03: the door's broken glass panes (fragment group index -> true) and the panes' health left
	var broken := {}
	var glass_hp := {}

func _ready() -> void:
	process_physics_priority = 13   # after the vehicles, PedImpacts and BreakableProps
	add_to_group(GROUP)
	if not enabled or not FileAccess.file_exists(root + "/index.json"):
		set_physics_process(false)
		set_process(false)
		return
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(root + "/index.json"))
	if not d is Dictionary:
		set_physics_process(false)
		set_process(false)
		return
	_index = d
	_names = PackedStringArray(_index.get("archetypes", []))
	_offsets = LayerAssets.index_meshes(root + "/meshes.bin")
	KnockList.texture()

const LayerAssets := preload("res://scripts/world/layer_assets.gd")
const SH_OBJ := preload("res://scripts/world/shaders/quest_procobj_merged.gdshader")

func _cam() -> Vector3:
	var c := camera if camera != null else get_viewport().get_camera_3d()
	return c.global_position if c != null else Vector3.ZERO

# -- finding the rest of the game ------------------------------------------------------------------------------------

func _find_refs() -> void:
	var tree := get_tree()
	if tree == null:
		return
	if player == null or not is_instance_valid(player):
		var ps := tree.root.find_children("*", "Player", true, false)
		player = ps[0] if not ps.is_empty() else null
	if host == null or not is_instance_valid(host):
		host = tree.root.find_child("ScriptHost", true, false)
	if population == null or not is_instance_valid(population):
		population = tree.root.find_child("Population", true, false)

# -- streaming -------------------------------------------------------------------------------------------------------

func _process(dt: float) -> void:
	var t0 := Time.get_ticks_usec()
	_check_t -= dt
	if _check_t <= 0.0:
		_check_t = CHECK_S
		_find_refs()
		var cam := _cam()
		_stream(cam)
		_apply_system()
		_pick_live(cam)
	_prebuild_one()
	for i in range(_pending_tex.size() - 1, -1, -1):
		var e: Array = _pending_tex[i]
		var t := _tex(e[0])
		if t != null:
			(e[1] as ShaderMaterial).set_shader_parameter("diffuse_tex", t)
			_pending_tex.remove_at(i)
	_poll_tiles()
	FrameProbe.add("doors.stream", Time.get_ticks_usec() - t0)

func _stream(cam: Vector3) -> void:
	var tsz := float(_index.get("tile", 128.0))
	var r := int(ceil(LOAD_R / tsz))
	var c := Vector2i(int(floor(cam.x / tsz)), int(floor(cam.z / tsz)))
	for dx in range(-r, r + 1):
		for dz in range(-r, r + 1):
			var k := Vector2i(c.x + dx, c.y + dz)
			if _tiles.has(k) or _tile_tasks.has(k):
				continue
			var path := "%s/t/%d_%d.bin" % [root, k.x, k.y]
			if not FileAccess.file_exists(path):
				_tiles[k] = PackedFloat32Array()
				continue
			var key: Vector2i = k
			_tile_tasks[k] = LoaderWatch.add_task(func() -> void: _load_tile_worker(key, path), false, "doors tile")
	for k in _tiles.keys():
		if absi(k.x - c.x) > r + 1 or absi(k.y - c.y) > r + 1:
			_drop_tile(k)

func _load_tile_worker(k: Vector2i, path: String) -> void:
	var b := FileAccess.get_file_as_bytes(path)
	var out := {"rows": PackedFloat32Array(), "docs": {}}
	if b.size() >= 8 and b.slice(0, 4).get_string_from_ascii() == TILE_MAGIC:
		var n := b.decode_u32(4)
		var rows := b.slice(8, 8 + n * ROW * 4).to_float32_array()
		out["rows"] = rows
		for i in n:
			var a := int(rows[i * ROW])
			_mutex.lock()
			var have := _arch.has(a)
			_mutex.unlock()
			if not have and not (out["docs"] as Dictionary).has(a) and a < _names.size():
				var dp := "%s/a/%s.json" % [root, _names[a]]
				var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(dp)) if FileAccess.file_exists(dp) else null
				if d is Dictionary:
					(out["docs"] as Dictionary)[a] = prepare(d)
	_mutex.lock()
	_tile_out[k] = out
	_mutex.unlock()

func _poll_tiles() -> void:
	for k in _tile_tasks.keys():
		if not WorkerThreadPool.is_task_completed(int(_tile_tasks[k])):
			continue
		FrameProbe.wait_task(int(_tile_tasks[k]), "doors")
		_tile_tasks.erase(k)
		_mutex.lock()
		var out: Dictionary = _tile_out.get(k, {})
		_tile_out.erase(k)
		var docs: Dictionary = out.get("docs", {})
		for a in docs:
			if not _arch.has(a):
				_arch[a] = docs[a]
		_mutex.unlock()
		_tiles[k] = out.get("rows", PackedFloat32Array())
		_make_doors(k)
		stats["tiles"] = _tiles.size()

func _make_doors(k: Vector2i) -> void:
	var rows: PackedFloat32Array = _tiles[k]
	for i in rows.size() / ROW:
		var o := i * ROW
		var a := int(rows[o])
		if not _arch.has(a):
			continue
		var dr := Door.new()
		dr.key = "%d,%d,%d" % [k.x, k.y, i]
		dr.arch = a
		dr.xf = Transform3D(Vector3(rows[o + 1], rows[o + 2], rows[o + 3]), Vector3(rows[o + 4], rows[o + 5], rows[o + 6]),
			Vector3(rows[o + 7], rows[o + 8], rows[o + 9]), Vector3(rows[o + 10], rows[o + 11], rows[o + 12])).orthonormalized()
		dr.inv = dr.xf.affine_inverse()
		dr.flags = int(rows[o + 13])
		_doors[dr.key] = dr
		var h := int((_arch[a] as Dictionary).get("hash", 0)) & 0xFFFFFFFF
		var lst: Array = _by_hash.get(h, [])
		lst.append(dr.key)
		_by_hash[h] = lst
	_tiles_gen += 1
	stats["doors"] = _doors.size()

func _drop_tile(k: Vector2i) -> void:
	var pre := "%d,%d," % [k.x, k.y]
	for key in _doors.keys():
		if str(key).begins_with(pre):
			var dr: Door = _doors[key]
			_unlive(dr)
			var h := int((_arch[dr.arch] as Dictionary).get("hash", 0)) & 0xFFFFFFFF
			(_by_hash.get(h, []) as Array).erase(key)
			_doors.erase(key)
	for rk in _reg_map.keys():
		if str(_reg_map[rk]).begins_with(pre):
			_reg_map.erase(rk)
	_tiles.erase(k)

# -- the door's data -------------------------------------------------------------------------------------------------

## The doc's door part prepared for the runtime (worker or main thread): axes, limits, the trigger, the pivots.
static func prepare(doc: Dictionary) -> Dictionary:
	var dd: Dictionary = doc.get("door", {})
	var p: Dictionary = dd.get("panel", {})
	var t: Dictionary = dd.get("tuning", {})
	var d := {}
	d["kind"] = str(dd.get("type", STANDARD))
	var ax := Vector3.RIGHT if str(p.get("axis", "x")) == "x" else Vector3.BACK
	var nrm := Vector3.BACK if ax == Vector3.RIGHT else Vector3.RIGHT
	var far := float(p.get("far", 1.0))
	d["axis"] = ax
	d["normal"] = nrm
	d["far_sign"] = 1.0 if far >= 0.0 else -1.0
	d["w"] = absf(far)
	d["length"] = maxf(float(p.get("length", absf(far))), 0.05)
	var ys: Array = p.get("y", [0.0, 2.2])
	d["y0"] = float(ys[0])
	d["y1"] = float(ys[1])
	var th: Array = p.get("thick", [-0.05, 0.05])
	d["t_mid"] = (float(th[0]) + float(th[1])) * 0.5
	d["th"] = absf(float(th[1]) - float(th[0])) * 0.5
	var dir0: Vector3 = ax * float(d["far_sign"])
	d["beta0"] = atan2(-dir0.z, dir0.x)
	var lim := deg_to_rad(float(t.get("rot_limit", 0.0)) if float(t.get("rot_limit", 0.0)) > 0.0 else STD_LIMIT_DEG)
	match str(t.get("rot_dir", "StdDoorOpenBothDir")):
		"StdDoorOpenPosDir":
			d["lim"] = Vector2(0.0, lim)
		"StdDoorOpenNegDir":
			d["lim"] = Vector2(-lim, 0.0)
		_:
			d["lim"] = Vector2(-lim, lim)
	d["limit"] = lim
	var flags: Array = t.get("flags", [])
	d["flags"] = flags
	d["latch"] = bool(t.get("latch", false))
	d["dont_close"] = flags.has("DontCloseWhenTouched")
	d["delay_close"] = flags.has("DelayDoorClosingForPlayer")
	d["vel_limit"] = maxf(float(t.get("torque_vel_limit", 5.0)), 0.5)
	d["rate"] = maxf(float(t.get("rate", 0.5)), 0.05)
	d["taper"] = bool(t.get("close_taper", false))
	# who opens an automatic door (the SP flags; the MP ones do not apply in story mode): a sliding door without SP
	# flags opens for anyone (INFERRED), a garage / barrier without them only through the scripts
	var who := {}
	for f in flags:
		match str(f):
			"AutoOpensForSPVehicleWithPedsOnly":
				who["driven"] = true
			"AutoOpensForSPPlayerPedsOnly":
				who["player"] = true
			"AutoOpensForAllVehicles":
				who["vehicles"] = true
			"AutoOpensForLawEnforcement":
				who["police"] = true
	if who.is_empty() and (d["kind"] == SLIDE_H or d["kind"] == SLIDE_V):
		who = {"player": true, "peds": true, "driven": true}
	d["who"] = who
	# the trigger (door frame): the custom box, a default box, or a sphere (INFERRED sizes for the defaults)
	var off: Array = t.get("volume_offset", [0.0, 0.0, 0.0])
	var vo := Vector3(float(off[0]), float(off[1]), float(off[2]))
	var rm := maxf(float(t.get("radius_mod", 1.0)), 0.1)
	# the panel's middle (door frame)
	var ctr: Vector3 = ax * (float(p.get("lo", -1.0)) + float(p.get("hi", 1.0))) * 0.5 \
		+ Vector3(0.0, (float(d["y0"]) + float(d["y1"])) * 0.5, 0.0) + nrm * float(d["t_mid"])
	if bool(t.get("use_box", false)) and bool(t.get("custom_box", false)):
		var bx: Array = t.get("box", [[-1, -1, -1], [1, 1, 1]])
		var mn := Vector3(float(bx[0][0]), float(bx[0][1]), float(bx[0][2]))
		var mx := Vector3(float(bx[1][0]), float(bx[1][1]), float(bx[1][2]))
		d["box"] = AABB(mn + vo, mx - mn)
	elif bool(t.get("use_box", false)):
		var half: Vector3 = ax.abs() * (float(d["length"]) * 0.5 + 0.5) + Vector3.UP * ((float(d["y1"]) - float(d["y0"])) * 0.5 + 1.0) \
			+ nrm * (AUTO_R * rm + float(d["th"]))
		d["box"] = AABB(ctr + vo - half, half * 2.0)
	else:
		d["sphere"] = Vector4(ctr.x + vo.x, ctr.y + vo.y, ctr.z + vo.z, (float(d["length"]) * 0.5 + AUTO_R) * rm)
	# garage: about the top edge, the bottom toward the inside (GTA +y = Godot -z for a door across x: INFERRED side,
	# the auto-open volumes sit on the other side); barrier: the far end up
	var top := Vector3(0.0, float(d["y1"]), 0.0) + nrm * float(d["t_mid"])
	d["pivot"] = top
	var inside: Vector3 = -nrm if nrm == Vector3.BACK else nrm
	d["garage_sign"] = _sign_toward(ax, Vector3.DOWN, inside)
	d["barrier_sign"] = _sign_toward(nrm, dir0, Vector3.UP)
	d["max_q"] = deg_to_rad(GARAGE_DEG) if d["kind"] == GARAGE else (deg_to_rad(BARRIER_DEG) if d["kind"] == BARRIER else 1.0)
	doc["_d"] = d
	return doc

## +1 / -1: the turn about `axis` that moves `v` toward `want`.
static func _sign_toward(axis: Vector3, v: Vector3, want: Vector3) -> float:
	var r := v.rotated(axis, 0.1)
	return 1.0 if (r - v).dot(want) >= 0.0 else -1.0

## The door's pose in its placement frame at open amount q.
static func pose(d: Dictionary, q: float) -> Transform3D:
	match str(d["kind"]):
		SLIDE_H:
			return Transform3D(Basis(), -(d["axis"] as Vector3) * float(d["far_sign"]) * float(d["length"]) * q)
		SLIDE_V:
			return Transform3D(Basis(), Vector3.UP * (float(d["y1"]) - float(d["y0"])) * q)
		GARAGE:
			var pv: Vector3 = d["pivot"]
			var b := Basis(d["axis"], float(d["garage_sign"]) * q * float(d["max_q"]))
			return Transform3D(b, pv - b * pv)
		BARRIER:
			return Transform3D(Basis(d["normal"], float(d["barrier_sign"]) * q * float(d["max_q"])), Vector3.ZERO)
		_:
			return Transform3D(Basis(Vector3.UP, q), Vector3.ZERO)

## The open ratio the door system reports (hinged: q / limit, -1..1; the others 0..1).
static func ratio_of(d: Dictionary, q: float) -> float:
	return q / float(d["limit"]) if str(d["kind"]) == STANDARD else q

static func q_of_ratio(d: Dictionary, r: float) -> float:
	if str(d["kind"]) == STANDARD:
		var lim: Vector2 = d["lim"]
		return clampf(r * float(d["limit"]), lim.x, lim.y)
	return clampf(absf(r), 0.0, 1.0)

# -- the game's door system ------------------------------------------------------------------------------------------

## ScriptHost.doors -> the placed doors: each entry (model, GTA position) takes the nearest loaded placement of that
## model within 2 m (INFERRED tolerance; the scripts give the door's own position), then its state applies.
func _apply_system() -> void:
	var reg: Dictionary = host.get("doors") if host != null and is_instance_valid(host) and host.get("doors") is Dictionary else {}
	stats["registered"] = reg.size()
	var held := {}
	for k in reg:
		var e: Dictionary = reg[k]
		var dk := str(_reg_map.get(k, ""))
		if dk.is_empty() or not _doors.has(dk):
			if int(_miss.get(k, -1)) == _tiles_gen:
				continue   # (no door loaded since it last found none)
			dk = _match(int(e.get("model", 0)), e.get("pos", [0, 0, 0]))
			if dk.is_empty():
				_miss[k] = _tiles_gen
				continue
			_reg_map[k] = dk
		var dr: Door = _doors[dk]
		held[dk] = true
		apply_state(dr, int(e.get("state", 0)), float(e.get("ratio", 0.0)))
		dr.reg = str(k)
		# the scripts read the door back (DOOR_SYSTEM_GET_OPEN_RATIO): the door's own ratio while it is ours
		var dd: Dictionary = (_arch[dr.arch] as Dictionary)["_d"]
		e["open"] = ratio_of(dd, dr.q)
	stats["matched"] = held.size()
	for dk in _doors:
		var dr: Door = _doors[dk]
		if not dr.reg.is_empty() and not held.has(dk):
			dr.reg = ""
			dr.locked = false
			dr.force_open = false

func _match(model: int, pos: Array) -> String:
	var want := Vector3(float(pos[0]), float(pos[2]), -float(pos[1]))
	var best := ""
	var bd := 4.0
	for dk in _by_hash.get(model & 0xFFFFFFFF, []):
		var dr: Door = _doors[dk]
		var d2 := dr.xf.origin.distance_squared_to(want)
		if d2 < bd:
			bd = d2
			best = dk
	return best

## A door system state (DOOR_SYSTEM_SET_DOOR_STATE's) and open ratio on a door.
func apply_state(dr: Door, state: int, ratio: float) -> void:
	var dd: Dictionary = (_arch[dr.arch] as Dictionary)["_d"]
	dr.locked = LOCKED_STATES.has(state)
	dr.force_open = state == 5
	dr.lock_q = 0.0 if state == 6 else q_of_ratio(dd, ratio)
	if dr.force_open:
		dr.lock_q = q_of_ratio(dd, 1.0)
		dr.locked = true

## The placed door of `model` nearest a GTA position within 2 m ("" none): the closest-door natives' lookup.
func door_at(model: int, gta_pos: Vector3) -> String:
	return _match(model, [gta_pos.x, gta_pos.y, gta_pos.z])

# -- the live set ----------------------------------------------------------------------------------------------------

func _pick_live(cam: Vector3) -> void:
	var near: Array = []
	for dk in _doors:
		var dr: Door = _doors[dk]
		dr.dist = dr.xf.origin.distance_to(cam)
		if dr.dist <= LIVE_R or (not dr.broken.is_empty() and dr.dist <= GLASS_KEEP_R):
			near.append(dr)
	# (a door with broken glass first: it draws itself, the merged copy would show the pane whole again)
	near.sort_custom(func(a: Door, b: Door) -> bool: return (not a.broken.is_empty() and b.broken.is_empty()) or 		(a.broken.is_empty() == b.broken.is_empty() and a.dist < b.dist))
	var want := {}
	for i in mini(near.size(), LIVE_MAX):
		want[(near[i] as Door).key] = true
	for dr in _live.duplicate():
		if not want.has((dr as Door).key):
			_unlive(dr)
	for i in mini(near.size(), LIVE_MAX):
		var dr: Door = near[i]
		if dr.body == null:
			_make_live(dr)
	stats["live"] = _live.size()

func _make_live(dr: Door) -> void:
	var doc: Dictionary = _arch[dr.arch]
	var b := AnimatableBody3D.new()
	b.sync_to_physics = false
	b.collision_layer = 1
	b.collision_mask = 0
	b.name = "Door_%s" % str(doc.get("name", ""))
	b.set_meta("door_key", dr.key)
	if _add_shapes(b, doc, dr.broken) == 0:
		b.free()
		return
	# glass round 11-03: the breakable panes tell this node when a bullet / blast reaches them (WorldGlass)
	for c in b.get_children():
		if c is CollisionShape3D and str(c.get_meta(WorldGlass.META, "")) == "pane":
			c.set_meta(WorldGlass.OWNER_META, _glass_hit.bind(dr.key))
	add_child(b)
	dr.body = b
	b.global_transform = dr.xf * pose(doc["_d"], dr.q)
	_live.append(dr)
	_request_assets(doc)

func _unlive(dr: Door) -> void:
	if dr.body != null and is_instance_valid(dr.body):
		dr.body.queue_free()
	dr.body = null
	if dr.visual != null and is_instance_valid(dr.visual):
		dr.visual.queue_free()
	dr.visual = null
	dr.q = 0.0
	dr.vel = 0.0
	if dr.knocked:
		dr.knocked = false
		_update_knock()
	_live.erase(dr)

## The door's bound as collision shapes (its children's), glass tagged for WorldGlass (glass round 11-03): a child of
## GLASS_SHOOT_THROUGH (112) is "through", or "pane" (breakable) when it is a non-root group of a fragment (the
## pane groups: V_ILev_247DrGls, V_ILev_ML_Door1Glass; GlassFlags bit 2 when the layer carries "glass_flags",
## else this rule: INFERRED, it matches every glass-window door of the island); 113 "proof", 114 "opaque". The
## children of `broken` groups are left out (the pane is gone).
static func _add_shapes(body: CollisionObject3D, doc: Dictionary, broken := {}) -> int:
	var n := 0
	var groups: Array = doc.get("groups", [])
	for ch in doc.get("children", []):
		var c: Dictionary = ch
		if not c.has("shape"):
			continue
		var sd: Dictionary = c["shape"]
		var gi := int(c.get("group", 0))
		if broken.has(gi):
			continue
		var cs := CollisionShape3D.new()
		var gk := WorldGlass.kind_of_material(int(sd.get("material", 0)))
		if gk == "through" and is_pane_group(doc, gi):
			gk = "pane"
		if gk != "":
			cs.set_meta(WorldGlass.META, gk)
			cs.set_meta(&"qc_glass_group", gi)
		if str(sd.get("kind", "")) == "hull" and sd.has("points"):
			var pts := PackedVector3Array()
			var p: Array = sd["points"]
			for i in range(0, p.size(), 3):
				pts.append(Vector3(p[i], p[i + 1], p[i + 2]))
			var hs := ConvexPolygonShape3D.new()
			hs.points = pts
			cs.shape = hs
		else:
			cs.shape = PedRagdoll._shape(sd)
			cs.transform = PedRagdoll._shape_xf(sd)
		body.add_child(cs)
		n += 1
	return n

# -- motion ----------------------------------------------------------------------------------------------------------

func _physics_process(dt: float) -> void:
	if dt <= 0.0 or _live.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	_time += dt
	var who := _gather_pushers()
	var changed := false
	for dr in _live:
		var door: Door = dr
		if door.body == null:
			continue
		var doc: Dictionary = _arch[door.arch]
		var d: Dictionary = doc["_d"]
		var q0 := door.q
		if str(d["kind"]) == STANDARD:
			_step_hinged(door, d, who, dt)
		else:
			_step_auto(door, d, who, dt)
		if door.q != q0:
			door.body.global_transform = door.xf * pose(d, door.q)
			if door.visual != null:
				door.visual.global_transform = door.body.global_transform
		var shown := (absf(door.q) > SHOW_EPS or not door.broken.is_empty()) and (door.flags & F_HIDEABLE) != 0
		if shown and door.visual == null and not OLD_DOOR_WAIT and not _assets_in(doc):
			stats["show_late"] = int(stats.get("show_late", 0)) + 1
			continue   # (asked again next step)
		if shown != door.knocked:
			changed = true
			door.knocked = shown
			if shown:
				_show(door, doc)
			elif door.visual != null:
				door.visual.visible = false
	if changed:
		_update_knock()
	var us := Time.get_ticks_usec() - t0
	stats["step_us_max"] = maxi(int(stats["step_us_max"]), us)
	FrameProbe.add("doors.physics", us)

## [pos (world, feet), radius, kind ("player" / "ped" / "car"), extra (car: driven, police)] near the live doors.
func _gather_pushers() -> Array:
	var out: Array = []
	var cam := _cam()
	if population != null and is_instance_valid(population):
		var pp: Variant = population.get("peds")
		var arr: Variant = (pp as Object).get("peds") if pp is Object else null
		if arr is Array:
			for p in arr:
				if is_instance_valid(p) and p is Node3D and (p as Node3D).is_inside_tree() and (p as Node3D).visible:
					var pos: Vector3 = (p as Node3D).global_position
					if pos.distance_to(cam) <= PED_REACH:
						out.append([pos, PED_R, "ped", {}])
	# glass round 11-03 (the 11-03 headset soft-lock at the Route 68 store's doors): the player after the peds, so the
	# player's push wins over a ped (or a body) on the far side, as the game's doors shove peds aside (the last pusher
	# resolved keeps its circle clear); cars after the player still hold a door (a door cannot move a car).
	# QC_OLD_DOOR_ORDER=1: the player first, as before
	if player != null and is_instance_valid(player) and player.is_inside_tree():
		var seated := bool(player.get("seated")) if player.get("seated") != null else false
		if not seated:
			if OLD_DOOR_ORDER:
				out.push_front([player.global_position, PLAYER_R, "player", {}])
			else:
				out.append([player.global_position, PLAYER_R, "player", {}])
	for n in get_tree().get_nodes_in_group(GtaVehicle.GROUP):
		var car := n as GtaVehicle
		if car == null or not car.is_inside_tree() or not car.visible or car.global_position.distance_to(cam) > CAR_REACH:
			continue
		var xf := car.global_transform
		var mn := car.hull_min
		var mx := car.hull_max
		var w := maxf((mx.x - mn.x) * 0.5, 0.4)
		var length := maxf(mx.z - mn.z, 1.0)
		var k := maxi(int(ceil(length / (w * 1.5))), 1)
		var extra := {"driven": car.controller != null, "police": car.is_in_group("qc_police"),
			"player": player != null and is_instance_valid(player) and bool(player.get("seated")) and player.global_position.distance_to(car.global_position) < 4.0}
		for i in k + 1:
			var z := lerpf(mn.z + w, mx.z - w, float(i) / float(k)) if length > 2.0 * w else (mn.z + mx.z) * 0.5
			out.append([xf * Vector3((mn.x + mx.x) * 0.5, mn.y, z), w + 0.1, "car", extra])
	return out

## A hinged door: the spring, the coast, the pushers keep the panel out of their circles, the latch.
func _step_hinged(dr: Door, d: Dictionary, who: Array, dt: float) -> void:
	var lim: Vector2 = d["lim"]
	if dr.locked:
		dr.q = move_toward(dr.q, dr.lock_q, 4.0 * dt)
		dr.vel = 0.0
		return
	var hold := (bool(d["dont_close"]) and dr.touched_ever) or (bool(d["delay_close"]) and _time - dr.touched_t < DELAY_CLOSE_S)
	if hold:
		dr.vel *= maxf(0.0, 1.0 - SPRING_C * dt)
	else:
		dr.vel += (-SPRING_K * dr.q - SPRING_C * dr.vel) * dt
	var vl := float(d["vel_limit"])
	dr.vel = clampf(dr.vel, -vl, vl)
	dr.q += dr.vel * dt
	if dr.q < lim.x or dr.q > lim.y:
		dr.q = clampf(dr.q, lim.x, lim.y)
		dr.vel = -dr.vel * 0.15
	var before := dr.q
	for p in who:
		var lp: Vector3 = dr.inv * (p[0] as Vector3)
		if lp.y > float(d["y1"]) + 0.2 or lp.y + 1.9 < float(d["y0"]):
			continue
		var q2 := resolve_hinged(d, dr.q, Vector2(lp.x, lp.z), float(p[1]))
		if q2 != dr.q:
			dr.q = clampf(q2, lim.x, lim.y)
			if str(p[2]) == "player" or str(p[2]) == "car":
				dr.touched_t = _time
				dr.touched_ever = true
			stats["pushes"] += 1
	if dr.q != before:
		dr.vel = clampf((dr.q - before) / dt, -vl, vl)
	if bool(d["latch"]) and absf(dr.q) < LATCH_RAD and absf(dr.vel) < 0.6 and _time - dr.touched_t > 0.3:
		dr.q = 0.0
		dr.vel = 0.0

## The panel angle that keeps a pusher's circle (door frame x / z, radius r) out of the panel, from angle q (the side
## the panel is on). The panel runs from the hinge out to w along the angle q from its closed direction.
static func resolve_hinged(d: Dictionary, q: float, c: Vector2, r: float) -> float:
	var dist := c.length()
	var w := float(d["w"])
	if dist < 0.05 or dist > w + r:
		return q
	var phi := wrapf(atan2(-c.y, c.x) - float(d["beta0"]), -PI, PI)
	var a := asin(clampf((r + float(d["th"])) / dist, 0.0, 1.0))
	var rel := wrapf(q - phi, -PI, PI)
	if absf(rel) >= a:
		return q
	return q + ((a - rel) if rel >= 0.0 else (-a - rel))

## Sliding / garage / barrier doors: open toward 1 while someone the tuning lets in is in the trigger (or the scripts
## hold it), back to 0 otherwise, at the tuning's AutoOpenRate (open ratio per second: INFERRED unit).
func _step_auto(dr: Door, d: Dictionary, who: Array, dt: float) -> void:
	var target := 0.0
	if dr.locked:
		target = dr.lock_q
	elif _someone_in(dr, d, who):
		target = 1.0
	dr.target = target
	var rate := float(d["rate"])
	if target < dr.q and bool(d["taper"]):
		rate *= clampf(dr.q * 2.0, 0.25, 1.0)   # (AutoOpenCloseRateTaper: slows as it shuts, INFERRED curve)
	dr.q = move_toward(dr.q, target, rate * dt)

func _someone_in(dr: Door, d: Dictionary, who: Array) -> bool:
	var allow: Dictionary = d["who"]
	if allow.is_empty():
		return false
	for p in who:
		var kind := str(p[2])
		var ex: Dictionary = p[3]
		var ok := false
		match kind:
			"player":
				ok = allow.has("player") or allow.has("peds")
			"ped":
				ok = allow.has("peds")
			"car":
				ok = allow.has("vehicles") or (allow.has("driven") and bool(ex.get("driven", false))) \
					or (allow.has("police") and bool(ex.get("police", false))) or (allow.has("player") and bool(ex.get("player", false)))
		if not ok:
			continue
		var lp: Vector3 = dr.inv * (p[0] as Vector3)
		if d.has("box"):
			var bb: AABB = d["box"]
			if bb.grow(float(p[1])).has_point(lp + Vector3(0, 0.9, 0)):
				return true
		elif d.has("sphere"):
			var s: Vector4 = d["sphere"]
			var c := Vector3(s.x, s.y, s.z)
			var flat := Vector2(lp.x - c.x, lp.z - c.z).length()
			if flat <= s.w + float(p[1]) and absf(lp.y - c.y) < (float(d["y1"]) - float(d["y0"])) * 0.5 + 2.0:
				return true
	return false

# -- drawing ---------------------------------------------------------------------------------------------------------

func _update_knock() -> void:
	var pts := PackedVector3Array()
	for dr in _live:
		var door: Door = dr
		if door.knocked and pts.size() < KNOCK_MAX:
			pts.append(door.xf.origin)
	KnockList.set_points(&"doors", pts)
	stats["knocked"] = pts.size()

## One live door's mesh built ahead (hidden) per frame once its arrays and texture are in, so a door's first swing
## does not build it in the physics step.
func _prebuild_one() -> void:
	for dr in _live:
		var door: Door = dr
		if door.visual != null or door.body == null:
			continue
		var doc: Dictionary = _arch[door.arch]
		if not _assets_in(doc):
			continue
		var t0 := Time.get_ticks_usec()
		var v := Node3D.new()
		v.name = "DoorMesh"
		add_child(v)
		_attach_meshes(v, doc, door.broken)
		v.visible = false
		door.visual = v
		v.global_transform = door.body.global_transform
		FrameProbe.add("doors.prebuild", Time.get_ticks_usec() - t0)
		return

func _show(dr: Door, doc: Dictionary) -> void:
	if dr.visual == null:
		var v := Node3D.new()
		v.name = "DoorMesh"
		add_child(v)
		_attach_meshes(v, doc, dr.broken)
		dr.visual = v
	dr.visual.visible = true
	dr.visual.global_transform = dr.body.global_transform if dr.body != null else dr.xf * pose(doc["_d"], dr.q)

func _attach_meshes(parent: Node3D, doc: Dictionary, broken := {}) -> void:
	var meshes: Dictionary = doc.get("meshes", {})
	for g in meshes:
		if broken.has(int(g)):
			continue   # (a broken pane's group: glass round 11-03)
		var rec := str(meshes[g])
		if not _offsets.has(rec):
			continue
		var m: ArrayMesh = _meshes.get(rec)
		if m == null:
			var arr: Array = _take_arrays(doc, rec)
			if arr.is_empty():
				arr = LayerAssets.read_mesh(root + "/meshes.bin", int(_offsets[rec]))
			if arr.is_empty():
				continue
			m = ArrayMesh.new()
			m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [], {},
				Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
			_meshes[rec] = m
		var mi := MeshInstance3D.new()
		mi.mesh = m
		mi.material_override = _material(doc)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		parent.add_child(mi)

## A live door's meshes and textures read on workers as it goes live (it draws itself only once it moves).
func _request_assets(doc: Dictionary) -> void:
	var tp := str(doc.get("tex", ""))
	if not tp.is_empty() and not doc.has("_tex_req"):
		var path := root + "/" + tp
		doc["_tex_req"] = path
		if LayerAssets._imported(path):
			LoaderWatch.request(path, "", false)
		else:
			var layers := int(doc.get("layers", 1))
			var box := {}
			doc["_imgs_box"] = box
			doc["_imgs_task"] = LoaderWatch.add_task(func() -> void: box["imgs"] = BreakableProps._strip_images(path, layers), false, "doors tex")
	if not doc.has("_arr_task") and not doc.has("_arrays"):
		var recs: Array = []
		for g in doc.get("meshes", {}):
			var rec := str(doc["meshes"][g])
			if _offsets.has(rec) and not _meshes.has(rec):
				recs.append([rec, int(_offsets[rec])])
		if not recs.is_empty():
			var abox := {}
			var mp := root + "/meshes.bin"
			doc["_arr_box"] = abox
			doc["_arr_task"] = LoaderWatch.add_task(func() -> void:
				var out := {}
				for r in recs:
					out[r[0]] = LayerAssets.read_mesh(mp, r[1])
				abox["arrays"] = out, false, "doors meshes")

## Whether drawing the door itself would not wait: its mesh / image reads are over (or were never asked for).
func _assets_in(doc: Dictionary) -> bool:
	for k in ["_arr_task", "_imgs_task"]:
		if doc.has(k) and not WorkerThreadPool.is_task_completed(int(doc[k])):
			return false
	return true

func _take_arrays(doc: Dictionary, rec: String) -> Array:
	if doc.has("_arr_task"):
		FrameProbe.wait_task(int(doc["_arr_task"]), "doors")
		doc.erase("_arr_task")
		doc["_arrays"] = (doc["_arr_box"] as Dictionary).get("arrays", {})
		doc.erase("_arr_box")
	return (doc.get("_arrays", {}) as Dictionary).get(rec, [])

func _tex(doc: Dictionary) -> Texture:
	if doc.has("_tex"):
		return doc["_tex"]
	var tp := str(doc.get("_tex_req", ""))
	if tp.is_empty():
		return null
	if doc.has("_imgs_task"):
		FrameProbe.wait_task(int(doc["_imgs_task"]), "doors")
		doc.erase("_imgs_task")
		var imgs: Array = (doc["_imgs_box"] as Dictionary).get("imgs", [])
		doc.erase("_imgs_box")
		if imgs.is_empty():
			return null
		var t := Texture2DArray.new()
		t.create_from_images(imgs)
		doc["_tex"] = t
		return t
	if LoaderWatch.poll(tp) == ResourceLoader.THREAD_LOAD_LOADED:
		doc["_tex"] = LoaderWatch.got(tp)
		return doc["_tex"]
	return null

func _material(doc: Dictionary) -> Material:
	var key := str(doc.get("name", ""))
	if _mats.has(key):
		return _mats[key]
	var mat := ShaderMaterial.new()
	mat.shader = SH_OBJ
	var t := _tex(doc)
	if t != null:
		mat.set_shader_parameter("diffuse_tex", t)
	elif doc.has("_tex_req"):
		_pending_tex.append([doc, mat])
	mat.set_shader_parameter("fade", Vector2(1e5, 1e5 + 10.0))
	_mats[key] = mat
	return mat

# -- glass (glass round 11-03) ---------------------------------------------------------------------------------------

## Whether fragment group `gi` of a door is a glass pane (breakable): the layer's GlassFlags bit 2 (group +0x53,
## "glass_flags") when exported, else a non-root group of a fragment with a GLASS_SHOOT_THROUGH child (INFERRED rule).
static func is_pane_group(doc: Dictionary, gi: int) -> bool:
	var groups: Array = doc.get("groups", [])
	if str(doc.get("kind", "")) != "frag" or gi < 0 or gi >= groups.size():
		return false
	var g: Dictionary = groups[gi]
	if g.has("glass_flags"):
		return (int(g["glass_flags"]) & 2) != 0
	if int(g.get("parent", 255)) == 255:
		return false
	for ch in doc.get("children", []):
		var c: Dictionary = ch
		if int(c.get("group", -1)) == gi and int((c.get("shape", {}) as Dictionary).get("material", 0)) == WorldGlass.MAT_SHOOT_THROUGH:
			return true
	return false

## A pane's health: its group's DamageHealth (V_ILev_247DrGls 1; INFERRED: 1 when the data gives none).
static func pane_health(doc: Dictionary, gi: int) -> float:
	var groups: Array = doc.get("groups", [])
	var h := float((groups[gi] as Dictionary).get("damage_health", 1.0)) if gi >= 0 and gi < groups.size() else 1.0
	return h if h > 0.0 else 1.0

## WorldGlass: a bullet's damage (or a blast: the pane goes at once, glassconfig.xml's explosion crack type kills a
## Pane_Weak pane within 1 m, a pane is ~1 x 2 m) reached a pane of door `key`.
func _glass_hit(cs: CollisionShape3D, damage: float, pos: Vector3, dir: Vector3, explosion: bool, key: String) -> void:
	var dr: Door = _doors.get(key)
	if dr == null or cs == null or not is_instance_valid(cs):
		return
	var gi := int(cs.get_meta(&"qc_glass_group", -1))
	if gi < 0 or dr.broken.has(gi):
		return
	var doc: Dictionary = _arch[dr.arch]
	var hp := float(dr.glass_hp.get(gi, pane_health(doc, gi))) - (INF if explosion else damage)
	dr.glass_hp[gi] = hp
	if hp <= 0.0:
		break_glass(dr, gi, pos, dir)

## Breaks pane group `gi` of a door: its collision goes (bullets, sight and peds pass), its mesh is dropped from the
## door's own drawing (the door draws itself from now on, its merged copy hidden), the game's glass effect and the
## GLASS_SMASH sound play at the pane.
func break_glass(dr: Door, gi: int, pos: Vector3, dir := Vector3.ZERO) -> bool:
	if dr == null or dr.broken.has(gi):
		return false
	var doc: Dictionary = _arch[dr.arch]
	dr.broken[gi] = true
	stats["glass_broken"] = int(stats.get("glass_broken", 0)) + 1
	if dr.body != null and is_instance_valid(dr.body):
		for c in dr.body.get_children():
			if c is CollisionShape3D and int(c.get_meta(&"qc_glass_group", -1)) == gi:
				c.queue_free()
	if dr.visual != null and is_instance_valid(dr.visual):
		dr.visual.queue_free()
		dr.visual = null
	if dr.body != null and (dr.flags & F_HIDEABLE) != 0 and (OLD_DOOR_WAIT or _assets_in(doc)):   # (else the physics step shows it when they are)
		_show(dr, doc)
		if not dr.knocked:
			dr.knocked = true
			_update_knock()
	if is_inside_tree():
		var at := Transform3D(CombatHits._basis_y(-dir if dir != Vector3.ZERO else dr.xf.basis.z), pos)
		PtfxManager.of(self).start("core", GLASS_FX, at)
		WeaponAudio.play(self, WeaponAudio.named("glass_smash"), pos, 0.0, 4.0, 120.0)
	return true

## A blast at `pos` (CombatExplosion): every live door's unbroken pane whose shape lies within `radius` breaks.
func glass_blast(pos: Vector3, radius: float) -> int:
	var n := 0
	for dr in _live.duplicate():
		var door: Door = dr
		if door.body == null or door.xf.origin.distance_to(pos) > radius + 3.0:
			continue
		for c in door.body.get_children():
			if c is CollisionShape3D and str(c.get_meta(WorldGlass.META, "")) == "pane" and not c.is_queued_for_deletion():
				var at := (c as CollisionShape3D).global_position
				if at.distance_to(pos) <= radius:
					var gi := int(c.get_meta(&"qc_glass_group", -1))
					if break_glass(door, gi, at, (at - pos).normalized()):
						n += 1
	return n

# -- queries (tests, captures, the natives) --------------------------------------------------------------------------

func door(key: String) -> Door:
	return _doors.get(key)

func doors_of(name: String) -> Array:
	var out: Array = []
	for dk in _doors:
		var dr: Door = _doors[dk]
		if str((_arch[dr.arch] as Dictionary).get("name", "")) == name:
			out.append(dr)
	return out

func doc_of(dr: Door) -> Dictionary:
	return _arch.get(dr.arch, {})

func live_count() -> int:
	return _live.size()

func open_ratio(dr: Door) -> float:
	return ratio_of((_arch[dr.arch] as Dictionary)["_d"], dr.q)
