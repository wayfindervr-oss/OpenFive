extends RefCounted
## Boats round 11-04 (headset 11-04, the user: "the player needs to be able to climb into boats just like the real
## game"): getting aboard a boat from the water, from a pier, and off it into the water, with the game's own clips.
##
## The data (vehiclelayouts.meta, read by converter gta5.seatclips; the clip dictionaries in gamedata/anims):
## * Each boat layout's entry points carry EntryPointFlags that name the water entry: HasGetInFromWater
##   (LAYOUT_BOAT_JETSKI, LAYOUT_BOAT_DINGHY: the entry clip set's get_in_from_water, swum to and climbed in straight
##   onto the seat) or HasClimbUpFromWater + UseSeatClipSetAnims (the speedboats, Tropic, Suntrap, Squalo, Predator,
##   Marquis: climb_up_water onto the deck, then the seat clip set's get_in from standing to the helm). The clip names
##   are the game's; which one a boat has is read from its dictionaries (the entry clip set and its clip_sets.ymt
##   fallbacks, VehicleDriver.dict_chain), so the flags and the clips agree.
## * Every clip of one boat shares the boat's frame (climb_up_water's end is get_in's start to the cm: speed
##   (-0.02, 0.97, 0.95) from both sides, tropic (-0.10, 1.02, 1.62), squalo (0.00, 1.60, 0.72); the passenger's
##   get_in end is shuffle_seat's start, its end the driver's seated root), so a sequence is anchored as the land entry
##   is (VehicleDriver.ee_anchor): its last clip's end, the driver's seated root, on the driver's seat bone. The first
##   clip's start is the in-water entry point.
## * From a pier / dock: the dinghy's pier_get_in (its start 1.2 m over the deck), the speedboats' climb_up (+ get_in),
##   the jet ski's get_in.
## * Off into the water: get_out_into_water (jet ski, dinghy), else the dictionary's jump_out.
##
## Boats round 2 (11-05):
## * Every entry point (seat_clips.json "entry_points", converter gta5.seatclips.layout_entry_points): the right side's
##   own clip sets (@ps / fps: veh@boat@jetski@front@ps, veh@boat@speed@fps@enter_exit, veh@boat@dinghy@fps@enter_exit,
##   veh@boat@predator@ps@enter_exit, veh@common@in_water@ps) and the stern climbs (veh@boat@speed@rear@enter_exit
##   of the Jetmax's SIDE_REAR points). An entry point whose first seat is a passenger's (the Dinghy's FRONT_RIGHT:
##   seat 1, then 0 through it) climbs into that seat and shuffles across (its set's shuffle_seat, whose start is the
##   passenger get_in's end), as the game's indirect access does; a climb onto the deck (HasClimbUpFromWater) goes on
##   with the driver seat's own get_in (UseSeatClipSetAnims: both sides' climbs end on the same deck spot, where the
##   seat set's get_in starts). Entry points that do not reach the driver's seat (the jet ski's rear ones) are not
##   used: the player takes the driver's seat. The swimmer starts the nearest one in reach.
## * Standing on deck (BoatDeck: the bound composite's own walkable triangles): out of a boat whose exit set has
##   get_out_to_stand (dinghy) or a get_out that ends over the deck (the speedboats': standing behind the helm), the
##   game's get_out; aboard again from the deck with the seat set's get_in (get_in_stand_on for the dinghy) from where
##   it starts (HasOnVehicleEntry / UseStandOnGetIn).
## QC_OLD_BOAT_BOARD=1: none of this (the 11-02 fade entry from the water, the fade exit). QC_OLD_BOAT_SIDES=1: only
## the driver's entry point, as round 1 (the far side fades). QC_OLD_BOAT_DECK=1: no deck exit (jump_out, as round 1).

const WATER_ENTRY_RADIUS := 2.0   ## m (level) from the in-water entry point a swimmer starts the climb (INFERRED)
const PIER_RISE_MIN := 0.6        ## m the ground at the standing spot is over the deck for pier_get_in (INFERRED)
const ALIGN_S := 0.6              ## s the swimmer is drawn onto the entry point before the clip (veh@common@in_water@ds water_align_0 is 0.67 s)
const DECK_ENTRY_RADIUS := 1.6    ## m (level) from a deck get_in's start the player on deck gets in (INFERRED: ENTER_RADIUS + 0.2)
const CLIP_GAP_MAX := 0.08        ## m between one clip's end and the next one's start for a sequence to be played

static func off() -> bool:
	return OS.get_environment("QC_OLD_BOAT_BOARD") == "1"

static func sides_off() -> bool:
	return OS.get_environment("QC_OLD_BOAT_SIDES") == "1"

static func deck_off() -> bool:
	return OS.get_environment("QC_OLD_BOAT_DECK") == "1"

static func _seat_bone(v: GtaVehicle) -> String:
	return "seat_dside_f" if v.model.bone_index("seat_dside_f") >= 0 else ("seat_f" if v.model.bone_index("seat_f") >= 0 else "")

static func _layout(v: GtaVehicle) -> String:
	VehicleDriver._load_seat_clips()
	return str((VehicleDriver._seat_clips.get("models", {}) as Dictionary).get(v.model_name, ""))

static func _entry_dict(v: GtaVehicle) -> String:
	var e: Dictionary = (VehicleDriver._seat_clips.get("entry", {}) as Dictionary).get(_layout(v), {})
	return str(e.get("entry", ""))

## The driver's exit dictionary (the driver entry point's ExitClipSetMap: the Tropic's veh@boat@tropic@fds@enter_exit,
## where its entry set is the stern's tropic@rear), else the entry one.
static func _exit_dict(v: GtaVehicle) -> String:
	var e: Dictionary = (VehicleDriver._seat_clips.get("entry", {}) as Dictionary).get(_layout(v), {})
	return str(e.get("exit", e.get("entry", "")))

## The layout's seat `i` dictionary (unresolved: its own, then its fallbacks via dict_chain).
static func _seat_dict_i(v: GtaVehicle, i: int) -> String:
	for s in (VehicleDriver._seat_clips.get("layouts", {}) as Dictionary).get(_layout(v), []):
		if int(s.get("seat", -9)) == i:
			return str(s.get("dict", ""))
	return ""

static func _seat_dict_raw(v: GtaVehicle) -> String:
	VehicleDriver._load_seat_clips()
	return _seat_dict_i(v, 0)

## The layout's entry points: seat_clips.json "entry_points" (boats round 2), else the driver's one alone ("entry", as
## round 1). Each {"name", "side", "seats": [seat indexes], "flags": [...], "entry", "exit", "common"}.
static func entry_points(v: GtaVehicle) -> Array:
	VehicleDriver._load_seat_clips()
	var lay := _layout(v)
	var eps: Array = (VehicleDriver._seat_clips.get("entry_points", {}) as Dictionary).get(lay, [])
	if eps.is_empty() or sides_off():
		var e: Dictionary = (VehicleDriver._seat_clips.get("entry", {}) as Dictionary).get(lay, {})
		if e.is_empty():
			return []
		return [{"name": "driver", "side": str(e.get("side", "")), "seats": [0], "flags": [], "entry": str(e.get("entry", "")),
			"exit": str(e.get("exit", e.get("entry", ""))), "common": str(e.get("common", ""))}]
	return eps

## An entry point's seats as ints (JSON numbers are floats: [0.0].has(0) is false).
static func _seats_of(ep: Dictionary) -> Array:
	var out: Array = []
	for s in ep.get("seats", [0]):
		out.append(int(s))
	return out

## The first dictionary of `dict`'s chain that holds `clip` ("" none).
static func find_clip(dict: String, clip: String) -> String:
	if dict == "":
		return ""
	for d in VehicleDriver.dict_chain(dict):
		if VehicleDriver.ee_has(str(d), clip):
			return str(d)
	return ""

static func _anim(pair: Array) -> Animation:
	return VehicleDriver.ee_clip_of(str(pair[0]), str(pair[1]))

static var _plans := {}

## The water entries of `v`, one per entry point that has one and reaches the driver's seat: [{"seq": [[dict, clip],
## ...], "anchor": Transform3D (clips' frame -> model frame), "point": Vector3 (model frame: where the swimmer starts),
## "yaw": the clip's start heading (model frame), "kind": "get_in_from_water" / "climb_up_water", "ep": the entry
## point's name, "side"}]; [] when it has none.
static func water_plans(v: GtaVehicle) -> Array:
	if v == null or v.model == null or v.kind != "boat" or off():
		return []
	var key := "W%d:%s" % [int(sides_off()), v.model_name]
	if _plans.has(key):
		return _plans[key]
	var out: Array = []
	var seat := _seat_bone(v)
	for ep in entry_points(v):
		var seats: Array = _seats_of(ep)
		var flags: Array = ep.get("flags", [])
		if seats.is_empty():
			continue
		# (a point whose seats do not include the driver's still reaches it through its first seat's shuffle: the
		# Dinghy's FRONT_RIGHT lists seat 1 alone, as the cars' passenger door; the jet ski's rear points have no
		# shuffle_seat: the pillion only, left out below)
		var from_water := flags.is_empty() or flags.has("HasGetInFromWater") or flags.has("HasClimbUpFromWater")
		if not from_water:
			continue
		var ed := str(ep.get("entry", ""))
		var seq: Array = []
		var d := find_clip(ed, "get_in_from_water") if flags.is_empty() or flags.has("HasGetInFromWater") else ""
		if d != "":
			seq = [[d, "get_in_from_water"]]
			if int(seats[0]) != 0:
				# into the passenger's seat, then across (the set's shuffle_seat starts where its get_in ends)
				var sh := find_clip(ed, "shuffle_seat")
				if sh == "":
					continue
				seq.append([sh, "shuffle_seat"])
		else:
			d = find_clip(ed, "climb_up_water")
			if d == "" or not seats.has(0):
				continue
			seq = [[d, "climb_up_water"]]
			# (UseSeatClipSetAnims: the driver seat's get_in from the deck spot both sides' climbs end on)
			var sd := find_clip(_seat_dict_raw(v), "get_in")
			if sd == "":
				sd = find_clip(ed, "get_in")
			if sd == "":
				continue
			seq.append([sd, "get_in"])
		if seat == "" or not _joined(seq):
			continue
		var plan := _anchored(v, seq, seat)
		if plan.is_empty():
			continue
		plan["kind"] = str(seq[0][1])
		plan["ep"] = str(ep.get("name", ""))
		plan["side"] = str(ep.get("side", ""))
		out.append(plan)
	_plans[key] = out
	return out

## The driver side's water entry (round 1's; tests, captures): the first of water_plans.
static func water_plan(v: GtaVehicle) -> Dictionary:
	var ps := water_plans(v)
	return ps[0] if not ps.is_empty() else {}

## The water entry whose entry point is nearest the swimmer's eye and in reach ({} none).
static func water_plan_near(v: GtaVehicle, eye: Vector3) -> Dictionary:
	var best := {}
	var bd := INF
	for p in water_plans(v):
		if not in_reach(v, p, eye):
			continue
		var q := point_world(v, p)
		var d := Vector2(eye.x, eye.z).distance_to(Vector2(q.x, q.z))
		if d < bd:
			bd = d
			best = p
	return best

## Each clip of `seq` starts where the one before ends (the boat's frame; CLIP_GAP_MAX).
static func _joined(seq: Array) -> bool:
	for i in range(1, seq.size()):
		var a := _anim(seq[i - 1])
		var b := _anim(seq[i])
		if a == null or b == null:
			return false
		if VehicleDriver._mv(a, a.length).origin.distance_to(VehicleDriver._mv(b, 0.0).origin) > CLIP_GAP_MAX:
			return false
	return true

## The pier / dock entries (standing on ground at the boat's side): [{"seq", "anchor", "point" (the standing spot),
## "yaw", "kind", "ep"}]. The dinghy's pier_get_in where the ground stands PIER_RISE_MIN over its get_in's start
## (`high`); the climb_up + get_in pair (speedboats: the land plan's climb_up ended standing on the deck, not in the
## seat), from each entry point that has it; [] none (VehicleDriver's own).
static func pier_plans(v: GtaVehicle, high: bool) -> Array:
	if v == null or v.model == null or v.kind != "boat" or off():
		return []
	var key := "P%d%d:%s" % [int(high), int(sides_off()), v.model_name]
	if _plans.has(key):
		return _plans[key]
	var out: Array = []
	var seat := _seat_bone(v)
	var seen := {}
	for ep in entry_points(v):
		var seats: Array = _seats_of(ep)
		if seats.is_empty() or not seats.has(0):
			continue
		var ed := str(ep.get("entry", ""))
		var seq: Array = []
		if high and find_clip(ed, "pier_get_in") != "":
			seq = [[find_clip(ed, "pier_get_in"), "pier_get_in"]]
			if int(seats[0]) != 0:
				var sh := find_clip(ed, "shuffle_seat")
				if sh == "":
					continue
				seq.append([sh, "shuffle_seat"])
		elif not high and find_clip(ed, "get_in") == "" and find_clip(ed, "climb_up") != "":
			var sd := find_clip(_seat_dict_raw(v), "get_in")
			if sd != "":
				seq = [[find_clip(ed, "climb_up"), "climb_up"], [sd, "get_in"]]
		if seq.is_empty() or seat == "" or not _joined(seq) or seen.has(str(seq)):
			continue
		seen[str(seq)] = true
		var plan := _anchored(v, seq, seat)
		if plan.is_empty():
			continue
		plan["kind"] = str(seq[0][1])
		plan["ep"] = str(ep.get("name", ""))
		out.append(plan)
	_plans[key] = out
	return out

## Round 1's single pier plan (the first of pier_plans).
static func pier_plan(v: GtaVehicle, high: bool) -> Dictionary:
	var ps := pier_plans(v, high)
	return ps[0] if not ps.is_empty() else {}

## Off into the water: {"seq": [[dict, clip]], "anchor", "point" (where the clip ends, model frame)}; {} none.
## (The driver's exit set: round 1 read its entry set, so the Tropic left with tropic@rear's fallback, the passenger's
## fps jump_out.)
static func water_exit_plan(v: GtaVehicle) -> Dictionary:
	if v == null or v.model == null or v.kind != "boat" or off():
		return {}
	var key := "x%d:%s" % [int(sides_off()), v.model_name]
	if _plans.has(key):
		return _plans[key]
	var plan := {}
	var xd := _entry_dict(v) if sides_off() else _exit_dict(v)
	var clip := "get_out_into_water"
	var d := find_clip(xd, clip)
	if d == "":
		clip = "jump_out"
		d = find_clip(xd, clip)
	plan = _seated_start(v, d, clip)
	_plans[key] = plan
	return plan

## Onto the deck (boats round 2): the driver's exit set's get_out_to_stand (dinghy), else its get_out (the
## speedboats': up from the helm, standing behind it facing aft); VehicleDriver checks the end is over the deck.
## {} when the set has neither.
static func deck_exit_plan(v: GtaVehicle) -> Dictionary:
	if v == null or v.model == null or v.kind != "boat" or off() or deck_off():
		return {}
	var key := "s:" + v.model_name
	if _plans.has(key):
		return _plans[key]
	var xd := _exit_dict(v)
	var plan := {}
	for clip in ["get_out_to_stand", "get_out"]:
		var d := find_clip(xd, clip)
		if d != "":
			plan = _seated_start(v, d, clip)
			if not plan.is_empty():
				break
	_plans[key] = plan
	return plan

## Aboard from standing on the deck (boats round 2): the driver seat's get_in (the speedboats' from behind the helm;
## UseSeatClipSetAnims), the dinghy's get_in_stand_on from its entry set; {"seq", "anchor", "point" (the standing spot,
## model frame), "yaw", "kind"}; {} none.
static func deck_entry_plan(v: GtaVehicle) -> Dictionary:
	if v == null or v.model == null or v.kind != "boat" or off() or deck_off():
		return {}
	var key := "d:" + v.model_name
	if _plans.has(key):
		return _plans[key]
	var plan := {}
	var seat := _seat_bone(v)
	var seq: Array = []
	var d := find_clip(_entry_dict(v), "get_in_stand_on")
	if d != "":
		seq = [[d, "get_in_stand_on"]]
	else:
		# (only a seat set that is not its entry set's: the jet ski's get_in starts beside it, on the water)
		var sd := _seat_dict_raw(v)
		var g := find_clip(sd, "get_in")
		if g != "" and g != find_clip(_entry_dict(v), "get_in"):
			seq = [[g, "get_in"]]
	if seat != "" and not seq.is_empty():
		plan = _anchored(v, seq, seat)
		if not plan.is_empty():
			plan["kind"] = str(seq[0][1])
	_plans[key] = plan
	return plan

## A one-clip plan that starts seated (its start on the driver seat bone); "point": where it ends (model frame).
static func _seated_start(v: GtaVehicle, d: String, clip: String) -> Dictionary:
	var seat := _seat_bone(v)
	if seat == "" or d == "":
		return {}
	var a := _anim([d, clip])
	if a == null:
		return {}
	var anchor := Transform3D(Basis(), v.model.bone_position(seat)) * VehicleDriver._mv(a, 0.0).affine_inverse()
	var end := anchor * VehicleDriver._mv(a, a.length)
	return {"seq": [[d, clip]], "anchor": anchor, "point": end.origin, "yaw": end.basis.get_euler().y, "kind": clip}

static func _anchored(v: GtaVehicle, seq: Array, seat: String) -> Dictionary:
	var last := _anim(seq[seq.size() - 1])
	var first := _anim(seq[0])
	if last == null or first == null:
		return {}
	var anchor := Transform3D(Basis(), v.model.bone_position(seat)) * VehicleDriver._mv(last, last.length).affine_inverse()
	var start := anchor * VehicleDriver._mv(first, 0.0)
	return {"seq": seq, "anchor": anchor, "point": start.origin, "yaw": start.basis.get_euler().y}

## The swimmer at `eye` (world) can start `plan`'s climb: within WATER_ENTRY_RADIUS (level) of its entry point and
## not more than 1.5 m under it / 2.5 m over it (the point is the clip's root in the water, ~0.6 m under the surface).
static func in_reach(v: GtaVehicle, plan: Dictionary, eye: Vector3) -> bool:
	if plan.is_empty():
		return false
	var p: Vector3 = v.model.global_transform * (plan["point"] as Vector3)
	return Vector2(eye.x, eye.z).distance_to(Vector2(p.x, p.z)) <= WATER_ENTRY_RADIUS and eye.y - p.y < 2.5 and p.y - eye.y < 1.5

## The world entry point (for tests and the reach check).
static func point_world(v: GtaVehicle, plan: Dictionary) -> Vector3:
	return v.model.global_transform * (plan["point"] as Vector3)

## The seated body's SKEL_Head while `pair`'s clip plays at t, in the model frame: the ped root at anchor x mover
## (VrBody.pose_vehicle_clip), lifted down by the avatar's root height, the clip's own pose of the head (ClipPose).
## `rel` is the skeleton's transform in the body node's frame; `lift` the avatar's root height (scaled).
static func head_at(anchor: Transform3D, a: Animation, cp: RefCounted, head_bone: int, t: float, rel: Transform3D, lift: float) -> Transform3D:
	var r := anchor * VehicleDriver._mv(a, t)
	var body := Transform3D(r.basis, r.origin - r.basis.y * lift)
	return body * rel * (cp.call("global", head_bone, t) as Transform3D)
