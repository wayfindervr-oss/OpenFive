extends RefCounted
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
## The shops round's natives (10-27): the scripts' immediate-mode drawing (ScriptDraw: the game's own shop menus) and
## the vehicle mod natives backed by the game's mod kits (VehicleMods). Installed by ScriptHost after the shared
## tables and before the pins (natives_pins aliases DRAW_SPRITE / END_TEXT_COMMAND_DISPLAY_TEXT onto these names).

static func install(vm, host) -> void:
	ScriptDraw.install(vm, host)
	var vmods := load("res://scripts/shops/natives_vehicle_mods.gd")
	if vmods != null:
		vmods.install(vm, host)
	preload("res://scripts/shops/natives_clothes.gd").install(vm, host)  # missions round 23: the clothes shops
	# (entity) -> the room key: joaat of the MLO room's name the entity stands in (0 outside any room). shop_controller
	# stores the player's in g102538.f_416 each frame and every shop script compares it with GET_HASH_KEY of its
	# room (V_38_BarberRM, V_51_ShopFloorRm, V_7_GunShopRm...) before its menu can open.
	vm.register("GET_ROOM_KEY_FROM_ENTITY", func(v, _t, a: Array) -> Variant:
		var h := int(v.as_int(a[0]))
		var n: Node3D = host.entity(h) if host.has_method("entity") else null
		if n == null:
			return 0
		var st: Dictionary = host.entity_state(h)
		var forced: Array = st.get("room", [])   # FORCE_ROOM_FOR_ENTITY (interior, room key)
		if forced.size() == 2 and int(forced[1]) != 0:
			return int(forced[1])
		var key := room_key_at(NativesWorld.gpos(n), int(st.get("room_key", 0)))
		st["room_key"] = key
		return key)
	# (cam, anim, dict, x, y, z, rx, ry, rz, flags, rot order) -> BOOL: a script camera plays a camera clip from the
	# game timer (the barber's, the tattooist's intro shots). The view stays the headset's (VR); the clip's clock is
	# kept for GET_CAM_ANIM_CURRENT_PHASE, which the shop scripts' intros wait on (hairdo_shop_sp 0xAB7C3: >= 0.7525)
	vm.register("PLAY_CAM_ANIM", func(v, t, a: Array) -> Variant:
		var cam := int(v.as_int(a[0]))
		var dict := String(v.read_string(t, a[2])).to_lower()
		var anim := String(v.read_string(t, a[1])).to_lower()
		var length: float = host.anim_length(dict, anim) if host.has_method("anim_length") else 0.0
		var st: Dictionary = host.cams.get(cam, {}) if "cams" in host else {}
		if "cams" in host and host.cams.has(cam):
			st["cam_anim"] = {"dict": dict, "anim": anim, "start": int(host.vm.time_ms),
				"length": length if length > 0.0 else DEFAULT_CAM_ANIM_SECONDS}
		return 1 if not st.is_empty() else 0)
	vm.register("GET_CAM_ANIM_CURRENT_PHASE", func(v, _t, a: Array) -> Variant:
		return v.f32(cam_anim_phase(host, int(v.as_int(a[0])))))
	vm.register("IS_CAM_PLAYING_ANIM", func(v, t, a: Array) -> Variant:
		var ca: Dictionary = host.cams.get(int(v.as_int(a[0])), {}).get("cam_anim", {}) if "cams" in host else {}
		if ca.is_empty() or String(v.read_string(t, a[1])).to_lower() != ca["anim"] \
				or String(v.read_string(t, a[2])).to_lower() != ca["dict"]:
			return 0
		return 1 if cam_anim_phase(host, int(v.as_int(a[0]))) < 1.0 else 0)
	# (x, y, z, radius, model, &position, &rotation, rot order) -> BOOL: the closest object of a model (a script's, else
	# the map's: MapObjects), its position and rotation (the map index keeps a heading: pitch / roll 0, INFERRED). The
	# tattoo parlours place their intro scene on the stool (v_ret_ta_stool) this way.
	vm.register("GET_COORDS_AND_ROTATION_OF_CLOSEST_OBJECT_OF_TYPE", func(v, t, a: Array) -> Variant:
		var at := Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var found := closest_object(host, at, v.as_float(a[3]), int(v.as_int(a[4])))
		if found.is_empty():
			return 0
		for i in 3:
			v.store_ptr(t, int(a[5]) + 8 * i, v.f32(float(found[i])))
		var rot := [0.0, 0.0, float(found[3])]
		for i in 3:
			v.store_ptr(t, int(a[6]) + 8 * i, v.f32(rot[i]))
		return 1)
	# (interior, &position, &name hash): the interior instance's position (GTA) and joaat of its MLO name. The clothes
	# shops compare the hash with GET_HASH_KEY of their interior's name (v_clotheslo...) before the counter's browse.
	vm.register("GET_INTERIOR_LOCATION_AND_NAMEHASH", func(v, t, a: Array) -> Variant:
		var li := interior_location(host, int(v.as_int(a[0])))
		var p: Vector3 = li[0]
		for i in 3:
			v.store_ptr(t, int(a[1]) + 8 * i, v.f32(p[i]))
		v.store_ptr(t, a[2], YscVm.wrap32(YscVm.joaat(String(li[1]))) if String(li[1]) != "" else 0)
		return null)
	# free roam: the shops a story save past their missions has open (does nothing in story mode)
	if host is ScriptHost and not host.has_meta("free_roam_shops"):
		host.set_meta("free_roam_shops", FreeRoamShops.attach(host))

## The closest object of a model within `radius` of a GTA point: [x, y, z, heading] (GTA), a script object first,
## else the map's placement (MapObjects); [] when none.
static func closest_object(host, at: Vector3, radius: float, model: int) -> Array:
	if host.has_method("closest_entity"):
		var h: int = host.closest_entity("object", at, radius, model)
		var n: Node3D = host.entity(h) if h != 0 else null
		if n != null:
			var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
			return [g[0], g[1], g[2], fposmod(rad_to_deg(NativesWorld.gyaw(n)), 360.0)]
	return MapObjects.nearest(model, at, radius)

## An interior handle's [position (GTA), MLO name]: the host keys its interior handles by name and position
## ("name|x|y|z", ScriptHost.interior_handle); [Vector3.ZERO, ""] for an unknown handle.
static func interior_location(host, h: int) -> Array:
	if h == 0 or not "_interiors" in host:
		return [Vector3.ZERO, ""]
	for k in host._interiors:
		if int(host._interiors[k]) == h:
			var pz: PackedStringArray = String(k).split("|")
			if pz.size() == 4:
				return [Vector3(float(pz[1]), float(pz[2]), float(pz[3])), pz[0]]
	return [Vector3.ZERO, ""]

## a camera clip whose length is not known (no exported clip dictionary: headless checkouts), INFERRED
const DEFAULT_CAM_ANIM_SECONDS := 6.0

## A camera's clip phase (0..1) on the game timer since PLAY_CAM_ANIM; 0 for a camera playing none.
static func cam_anim_phase(host, cam: int) -> float:
	if not "cams" in host:
		return 0.0
	var ca: Dictionary = host.cams.get(cam, {}).get("cam_anim", {})
	if ca.is_empty():
		return 0.0
	return clampf(float(int(host.vm.time_ms) - int(ca["start"])) / 1000.0 / float(ca["length"]), 0.0, 1.0)

## The room at a point (Godot axes): the smallest non-limbo room of the interiors index (the pack's streamed
## interiors) whose box holds the point, with 0.3 m slack; its key is joaat(room name). The boxes are the rooms' own
## (the MLO's room bounds, interior-local GTA axes: "box"), tested in the instance's frame ("xf": its basis rows and
## origin, Godot axes), so a rotated shop's rooms do not take in the street beside it as their world boxes do.
## The game tracks an entity's room through the portals it crosses; the boxes overlap (a tattoo parlour's back room
## box takes in the chair the intro seats the player in, which is the main room's), so the room the entity was in
## (`current`) is kept while its box still holds the point (INFERRED stand-in for the portal tracking), else the
## smallest box that does.
static func room_key_at(p: Vector3, current := 0) -> int:
	var best := 0
	var best_vol := INF
	for e in preload("res://scripts/script_vm/interior_index.gd").room_candidates(p):   # (VM perf round: the point's cell)
		var ab: Array = e.get("aabb", [])
		if ab.size() != 2 or not _inside(ab, p, 1.0):
			continue
		var xf: Array = e.get("xf", [])
		var lp := Vector3.ZERO
		if xf.size() == 12:
			var d := p - Vector3(xf[9], xf[10], xf[11])
			var g := Vector3(Vector3(xf[0], xf[1], xf[2]).dot(d), Vector3(xf[3], xf[4], xf[5]).dot(d),
				Vector3(xf[6], xf[7], xf[8]).dot(d))
			lp = Vector3(g.x, -g.z, g.y)   # Godot local -> GTA local
		for r in e.get("rooms", []):
			if bool(r.get("limbo", false)):
				continue
			var rb: Array = r.get("box", []) if xf.size() == 12 else r.get("aabb", [])
			if rb.size() != 2 or not _inside(rb, lp if xf.size() == 12 else p, 0.3):
				continue
			var key := YscVm.wrap32(YscVm.joaat(String(r.get("name", ""))))
			if current != 0 and key == current:
				return key   # still in the room it was in
			var vol := absf((rb[1][0] - rb[0][0]) * (rb[1][1] - rb[0][1]) * (rb[1][2] - rb[0][2]))
			if vol < best_vol:
				best_vol = vol
				best = key
	return best

static func _inside(ab: Array, p: Vector3, slack: float) -> bool:
	return p.x >= float(ab[0][0]) - slack and p.x <= float(ab[1][0]) + slack \
		and p.y >= float(ab[0][1]) - slack and p.y <= float(ab[1][1]) + slack \
		and p.z >= float(ab[0][2]) - slack and p.z <= float(ab[1][2]) + slack
