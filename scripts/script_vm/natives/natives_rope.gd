extends RefCounted
## Ropes (missions round 20): ADD_ROPE, DELETE_ROPE, DOES_ROPE_EXIST, ATTACH_ENTITIES_TO_ROPE, ATTACH_ROPE_TO_ENTITY,
## DETACH_ROPE_FROM_ENTITY, PIN / UNPIN_ROPE_VERTEX, the vertex queries, the length and winding natives and the rope
## textures. 45 ADD_ROPE sites in 15 scripts (story: family3's winch, family_scene_m, assassin_multi, finale_heist2b,
## docks_prep1, ...); family3's stilt-house pull hooks the winch cable from the bison2's tow bar to the deck.
##
## The game's ropes are verlet cloth chains (nativedb: "Rope does NOT interact with anything you attach it to"). Here a
## rope is a chain of SEGMENT_M segments (VERTS_MIN..VERTS_MAX vertices) integrated with verlet steps under gravity and
## a few distance passes, its two ends held on their entities (or pins). When the ends are farther apart than the
## rope's length the rope is taut: each end on a dynamic body (a RigidBody3D the physics moves) is pulled toward the
## other by a spring (TAUT_K x mass x stretch, damped), so a truck dragging a cable feels its load. INFERRED (VR-forced
## on the Quest's budget: no cloth solver, one draw call per rope): the segment length, the iterations, the spring.
##
## Drawn as a square tube (RADIUS_THICK for rope types <= 4, RADIUS_WIRE for the metal wires 5+, nativedb's ADD_ROPE
## note) in one ImmediateMesh per rope. The game's rope textures (ROPE_LOAD_TEXTURES) are not exported yet: the tube's
## colour is a flat stand-in (a fidelity item).
##
## Signatures follow nativedb (ADD_ROPE: x, y, z, rotX, rotY, rotZ, length, ropeType, maxLength, minLength,
## windingSpeed, p11, p12, rigid, p14, breakWhenShot, unkPtr -> rope; ATTACH_ENTITIES_TO_ROPE: rope, ent1, ent2,
## ent1 x, y, z, ent2 x, y, z, length, p10, p11, p12, p13). In this build only ATTACH_ENTITIES_TO_ROPE,
## PIN_ROPE_VERTEX and GET_ROPE_VERTEX_COORD are named; the others are bound by hash (natives_pins INFERRED, the
## evidence there and in ysc_pins).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

const SEGMENT_M := 1.0     ## m per segment, INFERRED
const VERTS_MIN := 4
const VERTS_MAX := 32
const ITERATIONS := 4      ## distance passes a frame, INFERRED
const GRAVITY := 9.81
const DAMP := 0.98         ## verlet velocity kept a step, INFERRED
const TAUT_K := 40.0       ## s^-2: the taut rope's spring on a dynamic end (x mass x stretch), INFERRED
const TAUT_DAMP := 6.0     ## s^-1: its damping along the rope, INFERRED
const RADIUS_THICK := 0.03 ## m, rope types <= 4
const RADIUS_WIRE := 0.012 ## m, types 5+

static var ropes := {}     ## rope id -> state (Dictionary)
static var _next := 1
static var textures_loaded := false
static var _mat: StandardMaterial3D

static func reset() -> void:
	for id in ropes.keys():
		_free_mesh(ropes[id])
	ropes.clear()
	_next = 1
	textures_loaded = false

static func install(vm, host) -> void:
	reset()
	# (x, y, z, rx, ry, rz, length, type, maxLength, minLength, windingSpeed, p11, p12, rigid, p14, breakWhenShot,
	# unkPtr) -> rope: unattached it hangs from its position along its rotation's forward axis
	vm.register("ADD_ROPE", func(v, _t, a: Array) -> Variant:
		var pos := NativesWorld.to_godot(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var length := maxf(v.as_float(a[6]), 0.1)
		return add_rope(host, pos, Vector3(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5])), length,
			v.as_int(a[7]), v.as_float(a[8]), v.as_float(a[9]), v.as_float(a[10]), v.as_int(a[13]) != 0))
	# (&rope)
	vm.register("DELETE_ROPE", func(v, t, a: Array) -> Variant:
		delete_rope(v.as_int(v.load_ptr(t, a[0])))
		v.store_ptr(t, a[0], 0)
		return null)
	vm.register("DELETE_CHILD_ROPE", func(_v, _t, _a: Array) -> Variant: return null)
	# (&rope) -> BOOL
	vm.register("DOES_ROPE_EXIST", func(v, t, a: Array) -> Variant:
		return 1 if ropes.has(v.as_int(v.load_ptr(t, a[0]))) else 0)
	vm.register("DOES_SCRIPT_OWN_ROPE", func(v, _t, a: Array) -> Variant:
		return 1 if ropes.has(v.as_int(a[0])) else 0)
	# (rope, ent1, ent2, x1, y1, z1, x2, y2, z2, length, p10, p11, p12, p13): end A on ent1 at its world point, end B on
	# ent2 at its world point; the rope's length is the attachment's
	vm.register("ATTACH_ENTITIES_TO_ROPE", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		if r.is_empty():
			return null
		_attach_end(host, r, 0, v.as_int(a[1]), NativesWorld.to_godot(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5])))
		_attach_end(host, r, 1, v.as_int(a[2]), NativesWorld.to_godot(v.as_float(a[6]), v.as_float(a[7]), v.as_float(a[8])))
		var length: float = v.as_float(a[9])
		if length > 0.0:
			r.length = length
			r.max_length = maxf(float(r.max_length), length)
		_relayout(r)
		return null)
	# (rope, entity, x, y, z, p5): the rope's free end (B, else A) on the entity at that world point
	vm.register("ATTACH_ROPE_TO_ENTITY", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		if r.is_empty():
			return null
		var end := 1 if int(r.ends[1].get("entity", 0)) == 0 else 0
		_attach_end(host, r, end, v.as_int(a[1]), NativesWorld.to_godot(v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4])))
		return null)
	# (rope, entity): the end on that entity hangs free where it was
	vm.register("DETACH_ROPE_FROM_ENTITY", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		for end in r.get("ends", []):
			if int(end.get("entity", 0)) == v.as_int(a[1]):
				end.erase("entity")
				end.erase("local")
				r["detached"] = true
		return null)
	# (rope, vertex, x, y, z)
	vm.register("PIN_ROPE_VERTEX", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		if not r.is_empty():
			r.pins[v.as_int(a[1])] = NativesWorld.to_godot(v.as_float(a[2]), v.as_float(a[3]), v.as_float(a[4]))
		return null)
	vm.register("UNPIN_ROPE_VERTEX", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		if not r.is_empty():
			r.pins.erase(v.as_int(a[1]))
		return null)
	vm.register("GET_ROPE_VERTEX_COUNT", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		return 0 if r.is_empty() else (r.verts as PackedVector3Array).size())
	# (rope, vertex) -> vec3
	vm.register("GET_ROPE_VERTEX_COORD", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		if r.is_empty():
			return [0.0, 0.0, 0.0]
		var vs: PackedVector3Array = r.verts
		return _vec(v, vs[clampi(v.as_int(a[1]), 0, vs.size() - 1)]))
	vm.register("GET_ROPE_LAST_VERTEX_COORD", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		if r.is_empty():
			return [0.0, 0.0, 0.0]
		var vs: PackedVector3Array = r.verts
		return _vec(v, vs[vs.size() - 1]))
	vm.register("ROPE_GET_DISTANCE_BETWEEN_ENDS", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		if r.is_empty():
			return v.f32(0.0)
		var vs: PackedVector3Array = r.verts
		return v.f32(vs[0].distance_to(vs[vs.size() - 1])))
	vm.register("IS_ROPE_ATTACHED_AT_BOTH_ENDS", func(v, t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(v.load_ptr(t, a[0])), {})
		return 1 if not r.is_empty() and int(r.ends[0].get("entity", 0)) != 0 and int(r.ends[1].get("entity", 0)) != 0 else 0)
	# (rope, length)
	vm.register("ROPE_FORCE_LENGTH", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		if not r.is_empty():
			r.length = maxf(v.as_float(a[1]), 0.1)
		return null)
	vm.register("ROPE_RESET_LENGTH", func(v, _t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		if not r.is_empty():
			r.length = maxf(v.as_float(a[1]), 0.1)
			_relayout(r)
		return null)
	for pair in [["START_ROPE_WINDING", -1], ["STOP_ROPE_WINDING", 0], ["START_ROPE_UNWINDING_FRONT", 1],
			["STOP_ROPE_UNWINDING_FRONT", 0]]:
		var dir: int = pair[1]
		vm.register(pair[0], func(v, _t, a: Array) -> Variant:
			var r: Dictionary = ropes.get(v.as_int(a[0]), {})
			if not r.is_empty():
				r.winding = dir
			return null)
	vm.register("ROPE_LOAD_TEXTURES", func(_v, _t, _a: Array) -> Variant:
		textures_loaded = true
		return null)
	vm.register("ROPE_ARE_TEXTURES_LOADED", func(_v, _t, _a: Array) -> Variant: return 1 if textures_loaded else 0)
	vm.register("ROPE_UNLOAD_TEXTURES", func(_v, _t, _a: Array) -> Variant:
		textures_loaded = false
		return null)
	# (rope, preset name): the rope's data preset (rope type data; recorded)
	vm.register("LOAD_ROPE_DATA", func(v, t, a: Array) -> Variant:
		var r: Dictionary = ropes.get(v.as_int(a[0]), {})
		if not r.is_empty():
			r.preset = v.read_string(t, a[1])
		return null)
	for nm in ["ROPE_DRAW_SHADOW_ENABLED", "ROPE_DRAW_ENABLED", "ROPE_CONVERT_TO_SIMPLE", "ROPE_SET_UPDATE_PINVERTS",
			"ROPE_SET_UPDATE_ORDER", "ROPE_SET_SMOOTH_REELIN", "ROPE_SET_REFFRAMEVELOCITY_COLLIDERORDER",
			"ROPE_ATTACH_VIRTUAL_BOUND_GEOM", "ROPE_CHANGE_SCRIPT_OWNER"]:
		vm.register(nm, func(_v, _t, _a: Array) -> Variant: return null)
	# (entity): wakes the entity's physics (a body the host holds asleep is let go)
	vm.register("ACTIVATE_PHYSICS", func(v, _t, a: Array) -> Variant:
		var n = host.entity(v.as_int(a[0]))
		if n is RigidBody3D and not (n as RigidBody3D).freeze:
			(n as RigidBody3D).sleeping = false
		return null)

static func add_rope(host, pos: Vector3, rot: Vector3, length: float, type: int, max_length: float, min_length: float,
		wind_speed: float, rigid: bool) -> int:
	var id := _next
	_next += 1
	# unattached, the rope runs from its position along the rotation's forward (GTA +y turned by the yaw rz, pitch rx)
	var yaw := deg_to_rad(rot.z)
	var pitch := deg_to_rad(rot.x)
	var dir := Vector3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
	var r := {"id": id, "length": length, "type": type, "max_length": max_length if max_length > 0.0 else length,
		"min_length": maxf(min_length, 0.0), "wind_speed": absf(wind_speed), "rigid": rigid, "winding": 0,
		"ends": [{"point": pos}, {"point": pos + dir * length}], "pins": {}, "preset": ""}
	ropes[id] = r
	_relayout(r)
	_make_mesh(host, r)
	return id

static func delete_rope(id: int) -> void:
	if ropes.has(id):
		_free_mesh(ropes[id])
		ropes.erase(id)

static func _attach_end(host, r: Dictionary, end: int, h: int, world: Vector3) -> void:
	var n: Node3D = host.entity(h)
	var e: Dictionary = r.ends[end]
	if n == null:
		e.erase("entity")
		e["point"] = world
		return
	e["entity"] = h
	e["local"] = NativesWorld.gxform(n).affine_inverse() * world
	e["point"] = world

## The world position of an end: on its entity, else where it was left.
static func end_point(host, r: Dictionary, end: int) -> Vector3:
	var e: Dictionary = r.ends[end]
	var h := int(e.get("entity", 0))
	if h != 0:
		var n: Node3D = host.entity(h)
		if n == null:
			e.erase("entity")
			e.erase("local")
		else:
			e["point"] = NativesWorld.gxform(n) * (e["local"] as Vector3)
	return e["point"]

## Vertices laid out on the straight line between the ends (a new rope, a new length).
static func _relayout(r: Dictionary) -> void:
	var n := clampi(int(ceil(float(r.length) / SEGMENT_M)) + 1, VERTS_MIN, VERTS_MAX)
	var a: Vector3 = r.ends[0].point
	var b: Vector3 = r.ends[1].point
	var vs := PackedVector3Array()
	vs.resize(n)
	for i in n:
		vs[i] = a.lerp(b, float(i) / float(n - 1))
	r.verts = vs
	r.prev = vs.duplicate()

## Each frame (ScriptHost._process, after attachments): winding, the verlet chain, the taut pull, the tube.
static func tick(host, delta: float) -> void:
	if ropes.is_empty() or delta <= 0.0:
		return
	for id in ropes:
		var r: Dictionary = ropes[id]
		if int(r.winding) != 0:
			r.length = clampf(float(r.length) + float(r.winding) * maxf(float(r.wind_speed), 0.5) * delta,
				maxf(float(r.min_length), 0.1), maxf(float(r.max_length), float(r.length)))
		var a := end_point(host, r, 0)
		var b := end_point(host, r, 1)
		_step(r, a, b, delta)
		_pull(host, r, a, b, delta)
		_draw(r)

static func _step(r: Dictionary, a: Vector3, b: Vector3, delta: float) -> void:
	var vs: PackedVector3Array = r.verts
	var pv: PackedVector3Array = r.prev
	var n := vs.size()
	var g := Vector3(0.0, -GRAVITY * delta * delta, 0.0)
	for i in range(1, n - 1):
		var cur := vs[i]
		vs[i] = cur + (cur - pv[i]) * DAMP + g
		pv[i] = cur
	var free_b := int(r.ends[1].get("entity", 0)) == 0 and r.has("detached")
	vs[0] = a
	pv[0] = a
	if not free_b:
		vs[n - 1] = b
		pv[n - 1] = b
	else:  # a free end falls with the chain
		var cur := vs[n - 1]
		vs[n - 1] = cur + (cur - pv[n - 1]) * DAMP + g
		pv[n - 1] = cur
	var seg := float(r.length) / float(n - 1)
	var pins: Dictionary = r.pins
	for _it in ITERATIONS:
		for i in n - 1:
			var d := vs[i + 1] - vs[i]
			var l := d.length()
			if l < 1e-5:
				continue
			# a taut rope (ends farther apart than its length) keeps the ends; the inner vertices take the slack
			var corr := d * ((l - seg) / l) * 0.5
			var fix_i := i == 0 or pins.has(i)
			var fix_j := (i + 1 == n - 1 and not free_b) or pins.has(i + 1)
			if fix_i and fix_j:
				continue
			if fix_i:
				vs[i + 1] -= corr * 2.0
			elif fix_j:
				vs[i] += corr * 2.0
			else:
				vs[i] += corr
				vs[i + 1] -= corr
		for k in pins:
			if int(k) >= 0 and int(k) < n:
				vs[int(k)] = pins[k]
	r.verts = vs
	r.prev = pv
	if free_b:
		r.ends[1]["point"] = vs[n - 1]

## A taut rope pulls each dynamic end toward the other.
static func _pull(host, r: Dictionary, a: Vector3, b: Vector3, delta: float) -> void:
	var d := b - a
	var l := d.length()
	var stretch := l - float(r.length)
	r["taut"] = stretch > 0.0
	r["stretch"] = stretch
	if stretch <= 0.0 or l < 1e-4:
		return
	var u := d / l
	for end in 2:
		var h := int(r.ends[end].get("entity", 0))
		if h == 0:
			continue
		var n = host.entity(h)
		if not (n is RigidBody3D) or (n as RigidBody3D).freeze:
			continue
		var rb := n as RigidBody3D
		var toward := u if end == 0 else -u  # end A is pulled toward B, B toward A
		# the spring on the stretch, plus damping while the end still moves away from the other one
		var away := maxf(-rb.linear_velocity.dot(toward), 0.0)
		var f := toward * rb.mass * (TAUT_K * stretch + TAUT_DAMP * away)
		var at: Vector3 = (r.ends[end].point as Vector3) - NativesWorld.gpos(rb)
		rb.apply_force(f, at)
		rb.sleeping = false

static func _vec(v, p: Vector3) -> Array:
	var g: Array = NativesWorld.to_gta(p)
	return [v.f32(g[0]), v.f32(g[1]), v.f32(g[2])]

# -- drawing: one ImmediateMesh square tube per rope --

static func _make_mesh(host, r: Dictionary) -> void:
	var parent: Node = host.get_parent() if host.get_parent() != null else host
	if not parent.is_inside_tree():
		return
	if _mat == null:
		_mat = StandardMaterial3D.new()
		_mat.albedo_color = Color(0.22, 0.2, 0.17)  # stand-in for the game's rope texture (fidelity item)
		_mat.roughness = 0.9
	var mi := MeshInstance3D.new()
	mi.name = "Rope%d" % int(r.id)
	mi.mesh = ImmediateMesh.new()
	mi.material_override = _mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.top_level = true
	parent.add_child(mi)
	r["mesh"] = mi

static func _free_mesh(r: Dictionary) -> void:
	var mi = r.get("mesh")
	if mi != null and is_instance_valid(mi):
		(mi as Node).queue_free()
	r.erase("mesh")

static func _draw(r: Dictionary) -> void:
	var mi = r.get("mesh")
	if mi == null or not is_instance_valid(mi):
		return
	var im: ImmediateMesh = (mi as MeshInstance3D).mesh
	im.clear_surfaces()
	var vs: PackedVector3Array = r.verts
	if vs.size() < 2:
		return
	var rad := RADIUS_THICK if int(r.type) <= 4 else RADIUS_WIRE
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in vs.size() - 1:
		var p0 := vs[i]
		var p1 := vs[i + 1]
		var t := (p1 - p0)
		if t.length_squared() < 1e-8:
			continue
		t = t.normalized()
		var s := t.cross(Vector3.UP if absf(t.y) < 0.95 else Vector3.RIGHT).normalized() * rad
		var u := t.cross(s).normalized() * rad
		var ring := [s, u, -s, -u]
		for k in 4:
			var o0: Vector3 = ring[k]
			var o1: Vector3 = ring[(k + 1) % 4]
			var nrm := (o0 + o1).normalized()
			im.surface_set_normal(nrm)
			im.surface_add_vertex(p0 + o0)
			im.surface_add_vertex(p1 + o0)
			im.surface_add_vertex(p1 + o1)
			im.surface_add_vertex(p0 + o0)
			im.surface_add_vertex(p1 + o1)
			im.surface_add_vertex(p0 + o1)
	im.surface_end()
