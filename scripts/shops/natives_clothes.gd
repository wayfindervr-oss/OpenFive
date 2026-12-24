extends RefCounted
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
## Missions round 23: what the clothes shops' script (clothes_shop_sp, the shop library it shares with the barbers and
## tattoo parlours) needs to browse, buy and wear. Installed by natives_shops.install (before the pins: natives_pins
## aliases the unnamed hashes onto these names).

static func install(vm, host) -> void:
	# (ped, x, y, z, angle deg) -> BOOL: the ped's heading points within `angle` of the point (on the ground plane;
	# nativedb's IS_PED_HEADING_TOWARDS_POSITION). The clothes shops' browse locates (clothes_shop_sp 0x172B82: the
	# player within 7 m of a locate's point, inside its angled area and heading towards the point within 135) and the
	# browse prompt's re-check (0x172D5B) ask it; unbound (0) the counter never offered the menu.
	vm.register("IS_PED_HEADING_TOWARDS_POSITION", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(int(v.as_int(a[0])))
		if n == null:
			return 0
		return 1 if heading_towards(n, Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])), v.as_float(a[4])) else 0)

	# (ped, isNetwork, bScriptHostPed, copyHeadBlend) -> Ped: a copy of the ped (its model, place, heading, worn
	# components and props). The clothes shops clone the player when the browse starts (clothes_shop_sp 0x11939B,
	# stored at the shop struct +620+2: hidden 30 m under the browse point, frozen, without collision) and the browse
	# waits for the clone (0x038E2A); unbound (0) the menu never opened.
	vm.register("CLONE_PED", func(v, _t, a: Array) -> Variant:
		return clone_ped(host, int(v.as_int(a[0]))))

	# (ped) -> BOOL: the ped's head blend is built (the game blends the head's textures in the background). An exported
	# ped's head is loaded with it: true while the ped exists. The browse waits on it for the player's clone
	# (clothes_shop_sp 0x119525, ORed with HAVE_ALL_STREAMING_REQUESTS_COMPLETED) and, with a 5 s fallback, the player
	# (0x119379).
	vm.register("HAS_PED_HEAD_BLEND_FINISHED", func(v, _t, a: Array) -> Variant:
		return 1 if host.entity(int(v.as_int(a[0]))) != null else 0)

## A copy of the ped `src`: its model at its place and heading, its components and props (state and look); 0 when
## the source is gone or its model is not loaded.
static func clone_ped(host, src: int) -> int:
	var n: Node3D = host.entity(src)
	if n == null:
		return 0
	var model: int = host.entity_model(src)
	if not host._requested.has(model):
		host._requested[model] = int(host.vm.frame) - 1   # the source's model is resident (it is in the world)
	var at := NativesWorld.gpos(n) + Vector3(0.0, NativesWorld.PED_ROOT_HEIGHT, 0.0)
	var h: int = host.create_ped(model, at, rad_to_deg(NativesWorld.gyaw(n)))
	if h == 0:
		return 0
	var st: Dictionary = host.entity_state(src)
	var comps: Dictionary = st.get("components", {})
	for c in comps:
		var cv: Array = comps[c]
		host.set_ped_component(h, int(c), int(cv[0]), int(cv[1]), int(cv[2]))
	host.entity_state(h)["props"] = Dictionary(st.get("props", {})).duplicate(true)
	return h

## The node's heading points within `angle_deg` of the GTA point (ground plane); true when it stands on the point.
static func heading_towards(n: Node3D, p: Vector3, angle_deg: float) -> bool:
	var g: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
	var d := Vector2(p.x - float(g[0]), p.y - float(g[1]))
	if d.length() < 0.01:
		return true
	var y := NativesWorld.gyaw(n)
	var fwd := Vector2(-sin(y), cos(y))
	return absf(rad_to_deg(fwd.angle_to(d.normalized()))) <= angle_deg
