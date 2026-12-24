class_name KnockList
extends RefCounted
## The map shaders' list of merged placements hidden from the merged map (gta_knock.gdshaderinc: gta_knock_tex +
## gta_knock_box), shared by its owners: BreakableProps' knocked-over props (up to BreakableProps.KNOCK_MAX) and
## DoorSystem's displaced doors (up to DoorSystem.KNOCK_MAX). Each owner sets its own pivots; the texture holds them
## one after the other (the shader stops at the first empty texel), the box is the sphere round all of them.

const MAX := 48   ## gta_knock.gdshaderinc GTA_KNOCK_MAX

static var _sets: Dictionary = {}    ## owner -> PackedVector3Array (world pivots)
static var _img: Image
static var _tex: ImageTexture

## The list's texture (made once; BreakableProps registers it as gta_knock_tex).
static func texture() -> ImageTexture:
	if _tex == null:
		_img = Image.create(MAX, 1, false, Image.FORMAT_RGBAF)
		_tex = ImageTexture.create_from_image(_img)
	return _tex

## An owner's pivots (world positions of the hidden placements); [] clears them.
static func set_points(owner: StringName, pts: PackedVector3Array) -> void:
	if pts.is_empty():
		if not _sets.has(owner):
			return
		_sets.erase(owner)
	else:
		_sets[owner] = pts
	_rebuild()

static func points(owner: StringName) -> PackedVector3Array:
	return _sets.get(owner, PackedVector3Array())

static func count() -> int:
	var n := 0
	for k in _sets:
		n += (_sets[k] as PackedVector3Array).size()
	return mini(n, MAX)

static func clear() -> void:
	_sets.clear()
	_rebuild()

static func _rebuild() -> void:
	texture()
	var all := PackedVector3Array()
	for k in _sets:
		all.append_array(_sets[k])
	var box := AABB()
	for i in MAX:
		if i < all.size():
			var p: Vector3 = all[i]
			_img.set_pixel(i, 0, Color(p.x, p.y, p.z, 1.0))
			box = AABB(p, Vector3.ZERO) if i == 0 else box.expand(p)
		else:
			_img.set_pixel(i, 0, Color(0, 0, 0, 0))
	_tex.update(_img)
	var r := box.size.length() * 0.5 + 0.5 if not all.is_empty() else 0.0
	var ctr := box.get_center()
	# Hand pickup round (11-17): the texture is set as the global once. Setting a sampler global again (even the same
	# texture) makes the renderer rebuild the uniform sets of every material that reads a global texture (the map's):
	# 67-75 ms of render on the desktop proxy in the frame a prop was knocked or taken in hand. Its contents change in
	# place (update above). QC_OLD_KNOCK_TEX=1: set every time, as before.
	if OS.get_environment("QC_OLD_KNOCK_TEX") == "1" or BreakableProps.GtaEnv._globals_added.get("gta_knock_tex") != _tex:
		BreakableProps._set_global(&"gta_knock_tex", RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, _tex)
	BreakableProps._set_global(&"gta_knock_box", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(ctr.x, ctr.y, ctr.z, r))
