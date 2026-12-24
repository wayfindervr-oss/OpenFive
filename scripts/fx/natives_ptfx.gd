class_name NativesPtfx
extends RefCounted
## The GRAPHICS particle-effect natives on the particle runtime (PtfxManager). Installed after the
## other natives (ScriptHost.install_natives, scripts/fx/proposals/natives_ptfx.patch), so these
## bindings replace the stubs of natives_world.gd / natives_mission.gd.
##
## Signatures follow nativedb (argument order; Vector3 = three slots; rotations in degrees).
## Asset streaming: an fxlist is "loaded" when it was exported (gamedata/ptfx/<fxlist>/);
## USE_PARTICLE_FX_ASSET names the dictionary of the next START_* call only, as in the game; without
## it the effect is looked up in core (then any exported dictionary).
## INFERRED: the rotation order of the START_* rotations (Rz * Rx * Ry, the game's default entity
## order); the axis-flip booleans (mirror the effect's local axes) are applied as scale signs.
## Gaps: bone attachment (ON_PED_BONE / ON_ENTITY_BONE attach to the entity's root), far-clip
## distance, evolutions (drive the evolved props), networked variants act locally.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

static func install(vm, host) -> void:
	var asset := func(v, t, a: Array) -> Variant:
		return v.read_string(t, a[0])
	vm.register("REQUEST_PTFX_ASSET", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("HAS_PTFX_ASSET_LOADED", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("REMOVE_PTFX_ASSET", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("REQUEST_NAMED_PTFX_ASSET", func(v, t, a: Array) -> Variant:
		var n: String = asset.call(v, t, a)
		if not PtfxLibrary.has_list(n):
			host.gap("ptfx asset", n)
		return null)
	vm.register("HAS_NAMED_PTFX_ASSET_LOADED", func(v, t, a: Array) -> Variant:
		var n: String = asset.call(v, t, a)
		return 1 if PtfxLibrary.has_list(n) or host.assume_assets else 0)
	vm.register("REMOVE_NAMED_PTFX_ASSET", func(_v, _t, _a: Array) -> Variant: return null)
	var use := func(v, t, a: Array) -> Variant:
		_mgr(host).current_asset = String(asset.call(v, t, a)).to_lower()
		return null
	vm.register("USE_PARTICLE_FX_ASSET", use)
	vm.register("_SET_PTFX_ASSET_NEXT_CALL", use)

	# START_PARTICLE_FX_NON_LOOPED_AT_COORD(name, x, y, z, rx, ry, rz, scale, axisX, axisY, axisZ) -> bool
	var nl_coord := func(v, t, a: Array) -> Variant:
		return 1 if _start(host, v.read_string(t, a[0]), _xf(v, a, 1, 4, 8), v.as_float(a[7]), false) != 0 else 0
	vm.register("START_PARTICLE_FX_NON_LOOPED_AT_COORD", nl_coord)
	vm.register("START_NETWORKED_PARTICLE_FX_NON_LOOPED_AT_COORD", nl_coord)
	# _ON_ENTITY(name, entity, ox, oy, oz, rx, ry, rz, scale, axisX, axisY, axisZ)
	var nl_ent := func(v, t, a: Array) -> Variant:
		return 1 if _start_on(host, v.read_string(t, a[0]), v.as_int(a[1]), _xf(v, a, 2, 5, 9), v.as_float(a[8]), false) != 0 else 0
	vm.register("START_PARTICLE_FX_NON_LOOPED_ON_ENTITY", nl_ent)
	vm.register("START_NETWORKED_PARTICLE_FX_NON_LOOPED_ON_ENTITY", nl_ent)
	# _ON_PED_BONE(name, ped, ox, oy, oz, rx, ry, rz, bone, scale, axisX, axisY, axisZ)
	var nl_bone := func(v, t, a: Array) -> Variant:
		return 1 if _start_on(host, v.read_string(t, a[0]), v.as_int(a[1]), _xf(v, a, 2, 5, 10), v.as_float(a[9]), false) != 0 else 0
	vm.register("START_PARTICLE_FX_NON_LOOPED_ON_PED_BONE", nl_bone)
	vm.register("START_PARTICLE_FX_NON_LOOPED_ON_ENTITY_BONE", nl_bone)
	vm.register("START_NETWORKED_PARTICLE_FX_NON_LOOPED_ON_PED_BONE", nl_bone)
	# START_PARTICLE_FX_LOOPED_AT_COORD(name, x, y, z, rx, ry, rz, scale, axisX, axisY, axisZ, p11) -> handle
	var l_coord := func(v, t, a: Array) -> Variant:
		return _start(host, v.read_string(t, a[0]), _xf(v, a, 1, 4, 8), v.as_float(a[7]), true)
	vm.register("START_PARTICLE_FX_LOOPED_AT_COORD", l_coord)
	vm.register("START_NETWORKED_PARTICLE_FX_LOOPED_AT_COORD", l_coord)
	var l_ent := func(v, t, a: Array) -> Variant:
		return _start_on(host, v.read_string(t, a[0]), v.as_int(a[1]), _xf(v, a, 2, 5, 9), v.as_float(a[8]), true)
	vm.register("START_PARTICLE_FX_LOOPED_ON_ENTITY", l_ent)
	vm.register("START_NETWORKED_PARTICLE_FX_LOOPED_ON_ENTITY", l_ent)
	# _ON_PED_BONE / _ON_ENTITY_BONE(name, entity, ox, oy, oz, rx, ry, rz, bone, scale, axisX, axisY, axisZ)
	var l_bone := func(v, t, a: Array) -> Variant:
		return _start_on(host, v.read_string(t, a[0]), v.as_int(a[1]), _xf(v, a, 2, 5, 10), v.as_float(a[9]), true)
	vm.register("START_PARTICLE_FX_LOOPED_ON_PED_BONE", l_bone)
	vm.register("START_PARTICLE_FX_LOOPED_ON_ENTITY_BONE", l_bone)
	vm.register("START_NETWORKED_PARTICLE_FX_LOOPED_ON_ENTITY_BONE", l_bone)

	vm.register("STOP_PARTICLE_FX_LOOPED", func(v, _t, a: Array) -> Variant:
		_mgr(host).stop(v.as_int(a[0]))
		return null)
	vm.register("REMOVE_PARTICLE_FX", func(v, _t, a: Array) -> Variant:
		_mgr(host).remove(v.as_int(a[0]))
		return null)
	vm.register("DOES_PARTICLE_FX_LOOPED_EXIST", func(v, _t, a: Array) -> Variant:
		return 1 if _mgr(host).exists(v.as_int(a[0])) else 0)
	vm.register("REMOVE_PARTICLE_FX_FROM_ENTITY", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(v.as_int(a[0]))
		if n != null:
			_mgr(host).remove_from(n)
		return null)
	vm.register("REMOVE_PARTICLE_FX_IN_RANGE", func(v, _t, a: Array) -> Variant:
		_mgr(host).remove_in_range(NativesWorld.to_godot(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])), v.as_float(a[3]))
		return null)
	vm.register("SET_PARTICLE_FX_LOOPED_OFFSETS", func(v, _t, a: Array) -> Variant:
		_mgr(host).set_fx_offset(v.as_int(a[0]), _xf(v, a, 1, 4, -1))
		return null)
	vm.register("SET_PARTICLE_FX_LOOPED_EVOLUTION", func(v, t, a: Array) -> Variant:
		_mgr(host).set_evolution(v.as_int(a[0]), v.read_string(t, a[1]), v.as_float(a[2]))
		return null)
	vm.register("SET_PARTICLE_FX_LOOPED_COLOUR", func(v, _t, a: Array) -> Variant:
		_mgr(host).set_colour(v.as_int(a[0]), Color(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])))
		return null)
	vm.register("SET_PARTICLE_FX_LOOPED_ALPHA", func(v, _t, a: Array) -> Variant:
		_mgr(host).set_alpha(v.as_int(a[0]), v.as_float(a[1]))
		return null)
	vm.register("SET_PARTICLE_FX_LOOPED_SCALE", func(v, _t, a: Array) -> Variant:
		_mgr(host).set_fx_scale(v.as_int(a[0]), v.as_float(a[1]))
		return null)
	vm.register("SET_PARTICLE_FX_LOOPED_FAR_CLIP_DIST", func(_v, _t, _a: Array) -> Variant: return null)
	vm.register("SET_PARTICLE_FX_NON_LOOPED_COLOUR", func(v, _t, a: Array) -> Variant:
		var m := _mgr(host)
		m.next_colour = Color(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]), m.next_colour.a)
		return null)
	vm.register("SET_PARTICLE_FX_NON_LOOPED_ALPHA", func(v, _t, a: Array) -> Variant:
		_mgr(host).next_colour.a = v.as_float(a[0])
		return null)

static func _mgr(host) -> PtfxManager:
	return PtfxManager.of(host)

## Godot transform from the native's GTA position (3 slots at `p`), rotation in degrees (3 slots at
## `r`) and the three axis-flip booleans at `ax` (-1: none).
static func _xf(v, a: Array, p: int, r: int, ax: int) -> Transform3D:
	var rx := deg_to_rad(v.as_float(a[r]))
	var ry := deg_to_rad(v.as_float(a[r + 1]))
	var rz := deg_to_rad(v.as_float(a[r + 2]))
	var b := Basis(Vector3(0, 0, 1), rz) * Basis(Vector3(1, 0, 0), rx) * Basis(Vector3(0, 1, 0), ry)
	if ax >= 0 and ax + 2 < a.size():
		b = b * Basis.from_scale(Vector3(-1.0 if v.as_int(a[ax]) != 0 else 1.0, -1.0 if v.as_int(a[ax + 1]) != 0 else 1.0,
			-1.0 if v.as_int(a[ax + 2]) != 0 else 1.0))
	var g := Transform3D(b, Vector3(v.as_float(a[p]), v.as_float(a[p + 1]), v.as_float(a[p + 2])))
	return PtfxInstance.to_godot_xform(g)

static func _start(host, effect: String, at: Transform3D, scale: float, looped: bool) -> int:
	var m := _mgr(host)
	var h := m.start(m.current_asset, effect, at, scale, looped)
	m.current_asset = ""
	if h == 0:
		host.gap("ptfx", effect)
	return h

static func _start_on(host, effect: String, entity: int, offset: Transform3D, scale: float, looped: bool) -> int:
	var n: Node3D = host.entity(entity)
	var m := _mgr(host)
	if n == null:
		m.current_asset = ""
		return 0
	# logical entities outside the tree (headless runs): their local transform stands in for the global one
	var at := (n.global_transform if n.is_inside_tree() else n.transform) * offset
	var h := m.start(m.current_asset, effect, at, scale, looped, n, offset)
	m.current_asset = ""
	if h == 0:
		host.gap("ptfx", effect)
	return h
