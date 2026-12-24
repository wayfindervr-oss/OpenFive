class_name StoryComposite
extends Node3D
## A rayfire composite's animated models (the stilt house's des_stilthouse_root ... root9: CCompositeEntityType
## Animations), drawn by StoryLayers while the scripts animate the composite (NativesRayfire ANIMATING / PAUSED):
## each model a rigged glb from the story pack (converter/story_layers.py export_composite_models: one node per bone,
## named as the bone, the geometry under the bone that moves it), placed at the composite's placement and posed from
## its exported clip (gamedata/anims/<dict>/<clip>.tres, "Skeleton3D:<bone>" tracks in local bone axes) at the
## object's phase. A model shows between its punch-in and punch-out phases. Built on first use (a few hundred ms of
## glb parsing, at the pull's first throttle: the house is primed a moment before).

const SHADER := preload("res://scripts/world/shaders/story_composite.gdshader")
const ARRAY_LAYER := 256   ## px: every albedo layer of a model's texture array

var cname := ""
var models: Array = []   ## [{root: Node3D, anim: Animation, bones: [[track, Node3D, is_rotation]], in, out}]

## The composite `name` from story_layers.json's entry `c` at `at` (GTA x, y, z, heading degrees); null when none of
## its models can be read.
static func make(name: String, c: Dictionary, at) -> StoryComposite:
	var n := StoryComposite.new()
	n.name = "Composite_" + name
	n.cname = name
	var p := Vector3.ZERO
	var heading := 0.0
	if at is Vector3:
		p = at
		heading = _heading_at(name, p)
	elif at is Array and (at as Array).size() >= 3:
		p = Vector3(at[0], at[1], at[2])
		heading = float(at[3]) if (at as Array).size() > 3 else 0.0
	n.position = Vector3(p.x, p.z, -p.y)
	n.rotation = Vector3(0.0, deg_to_rad(heading), 0.0)
	# every model's albedo textures in one array (layer 0 white), its materials set once the array is built
	var white := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	white.fill(Color.WHITE)
	var layers := {"images": [white], "of": {}, "mats": []}
	for an in c.get("anims", []):
		var glb := String(an.get("glb", ""))
		if glb == "" or not FileAccess.file_exists(glb):
			continue
		var scene := _load_glb(glb)
		if scene == null:
			continue
		var root := _skinned(scene, layers)
		scene.free()
		var skel: Skeleton3D = root.get_child(0)
		# (the story pack's own copy: its tracks name the model's bones; gamedata/anims' named colliding tags as a ped's)
		var anim_path := String(an.get("tres", "res://gamedata/anims/%s/%s.tres" % [String(an.get("dict", name)), String(an.get("clip", ""))]))
		var anim: Animation = load(anim_path) if ResourceLoader.exists(anim_path) else null
		var bones: Array = []
		if anim != null:
			for t in anim.get_track_count():
				var tt := anim.track_get_type(t)
				if tt != Animation.TYPE_POSITION_3D and tt != Animation.TYPE_ROTATION_3D:
					continue
				var bi := skel.find_bone(anim.track_get_path(t).get_concatenated_subnames())
				if bi >= 0:
					bones.append([t, bi, tt == Animation.TYPE_ROTATION_3D])
		n.add_child(root)
		n.models.append({"root": root, "skel": skel, "anim": anim, "bones": bones, "in": float(an.get("punch_in", 0.0)),
			"out": float(an.get("punch_out", 1.0))})
	if n.models.is_empty():
		n.free()
		return null
	var tex := _array(layers["images"])
	for sm in layers["mats"]:
		(sm as ShaderMaterial).set_shader_parameter("albedo_array", tex)
	print("[story_composite] %s: %d models, %d posed bones" % [name, n.models.size(),
		n.models.reduce(func(s, m): return s + (m["bones"] as Array).size(), 0)])
	return n

## The placement's heading (degrees) from map_objects.json's rayfire list (gta5.mapobjects --rayfire): the one at `p`.
static func _heading_at(name: String, p: Vector3) -> float:
	var t := FileAccess.get_file_as_string("res://gamedata/map_objects.json")
	var d = JSON.parse_string(t) if t != "" else null
	if not d is Dictionary:
		return 0.0
	for e in (d.get("rayfire", {}) as Dictionary).values():
		if String(e.get("name", "")) != name:
			continue
		for a in e.get("at", []):
			if (a as Array).size() >= 4 and Vector3(a[0], a[1], a[2]).distance_to(p) < 1.0:
				return float(a[3])
	return 0.0

static func _load_glb(path: String) -> Node3D:
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty() or doc.append_from_buffer(bytes, path.get_base_dir(), st) != OK:
		push_warning("[story_composite] cannot read %s" % path)
		return null
	return doc.generate_scene(st) as Node3D

## The glb's bone nodes as one Skeleton3D and its pieces as one skinned mesh, a surface per material: each vertex
## bound with weight 1 to the bone its piece hangs under, in that bone's frame (identity binds). The bone-node scene
## drew one mesh per moving part (~1,840 draws for the stilt house's 8 models); this draws one per material.
static func _skinned(scene: Node, layers: Dictionary) -> Node3D:
	var out := Node3D.new()
	out.name = String(scene.name) if String(scene.name) != "" else "Model"
	var skel := Skeleton3D.new()
	skel.name = "Skeleton3D"
	out.add_child(skel)
	var idx := {}   # bone node -> bone index
	var groups := {}   # "opaque" / "cut" -> {v, n, uv, uv2, bones, weights, i}
	var stack: Array = [[scene, -1]]
	while not stack.is_empty():
		var e: Array = stack.pop_back()
		var node: Node = e[0]
		var parent_bone: int = e[1]
		var me := parent_bone
		if node != scene and node is Node3D and not node is MeshInstance3D:
			me = skel.get_bone_count()
			skel.add_bone(String(node.name))
			skel.set_bone_parent(me, parent_bone)
			skel.set_bone_rest(me, (node as Node3D).transform)
			skel.set_bone_pose((me), (node as Node3D).transform)
			idx[node] = me
		elif node is MeshInstance3D and parent_bone >= 0:
			_add_piece(groups, node as MeshInstance3D, parent_bone, layers)
		for ch in node.get_children():
			stack.append([ch, me])
	var mesh := ArrayMesh.new()
	for k in groups:
		var g: Dictionary = groups[k]
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = g["v"]
		arr[Mesh.ARRAY_NORMAL] = g["n"]
		arr[Mesh.ARRAY_TEX_UV] = g["uv"]
		arr[Mesh.ARRAY_TEX_UV2] = g["uv2"]
		arr[Mesh.ARRAY_BONES] = g["bones"]
		arr[Mesh.ARRAY_WEIGHTS] = g["weights"]
		arr[Mesh.ARRAY_INDEX] = g["i"]
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		var sm := ShaderMaterial.new()
		sm.shader = SHADER
		layers["mats"].append(sm)
		sm.set_shader_parameter("alpha_scissor", 0.5 if k == "cut" else 0.0)
		mesh.surface_set_material(mesh.get_surface_count() - 1, sm)
	var skin := Skin.new()
	for b in skel.get_bone_count():
		skin.add_named_bind(skel.get_bone_name(b), Transform3D.IDENTITY)
	var mi := MeshInstance3D.new()
	mi.name = "Pieces"
	mi.mesh = mesh
	mi.skin = skin
	skel.add_child(mi)
	mi.skeleton = NodePath("..")
	return out

## The composite's albedo textures as one array (ARRAY_LAYER px each, RGBA8 with mipmaps: budget-forced for a ~19 s
## collapse; the stilt house's distinct textures fit in a few MB).
static func _array(images: Array) -> Texture2DArray:
	var imgs: Array[Image] = []
	for img in images:
		var im := (img as Image).duplicate() as Image
		if im.is_compressed():
			im.decompress()
		im.convert(Image.FORMAT_RGBA8)
		im.resize(ARRAY_LAYER, ARRAY_LAYER, Image.INTERPOLATE_BILINEAR)
		im.generate_mipmaps()
		imgs.append(im)
	var tex := Texture2DArray.new()
	tex.create_from_images(imgs)
	return tex

## A material's albedo texture's array layer, added on first use (the same image from two models' glbs once);
## 0 (white) without one.
static func _layer_of(layers: Dictionary, mat: Material) -> int:
	if not mat is BaseMaterial3D or (mat as BaseMaterial3D).albedo_texture == null:
		return 0
	var t: Texture2D = (mat as BaseMaterial3D).albedo_texture
	var img := t.get_image()
	if img == null:
		return 0
	var k := hash(img.get_data())
	if not layers["of"].has(k):
		layers["of"][k] = (layers["images"] as Array).size()
		layers["images"].append(img)
	return int(layers["of"][k])

static func _add_piece(groups: Dictionary, m: MeshInstance3D, bone: int, layers: Dictionary) -> void:
	var mesh := m.mesh
	if mesh == null:
		return
	var xf := m.transform
	for s in mesh.get_surface_count():
		var a := mesh.surface_get_arrays(s)
		var mat: Material = m.get_active_material(s)
		var cut := mat is BaseMaterial3D and (mat as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
		var key := "cut" if cut else "opaque"
		var layer := float(_layer_of(layers, mat))
		if not groups.has(key):
			groups[key] = {"v": PackedVector3Array(), "n": PackedVector3Array(), "uv": PackedVector2Array(),
				"uv2": PackedVector2Array(), "bones": PackedInt32Array(), "weights": PackedFloat32Array(), "i": PackedInt32Array()}
		var g: Dictionary = groups[key]
		var base: int = (g["v"] as PackedVector3Array).size()
		var vs: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var ns = a[Mesh.ARRAY_NORMAL]
		var uvs = a[Mesh.ARRAY_TEX_UV]
		for j in vs.size():
			g["v"].append(xf * vs[j])
			g["n"].append((xf.basis * (ns[j] as Vector3)).normalized() if ns != null and j < (ns as PackedVector3Array).size() else Vector3.UP)
			g["uv"].append(uvs[j] if uvs != null and j < (uvs as PackedVector2Array).size() else Vector2.ZERO)
			g["uv2"].append(Vector2(layer, 0.0))
			g["bones"].append_array(PackedInt32Array([bone, 0, 0, 0]))
			g["weights"].append_array(PackedFloat32Array([1.0, 0.0, 0.0, 0.0]))
		var ii = a[Mesh.ARRAY_INDEX]
		if ii == null:
			for j in vs.size():
				g["i"].append(base + j)
		else:
			for j in (ii as PackedInt32Array):
				g["i"].append(base + j)

## Poses every model at the composite's phase (0..1 over its clip).
func set_phase(phase: float) -> void:
	for m in models:
		var root: Node3D = m["root"]
		root.visible = phase >= float(m["in"]) and phase <= float(m["out"])
		var anim: Animation = m["anim"]
		if anim == null or not root.visible:
			continue
		var skel: Skeleton3D = m["skel"]
		var t := clampf(phase, 0.0, 1.0) * anim.length
		for b in m["bones"]:
			if b[2]:
				skel.set_bone_pose_rotation(int(b[1]), anim.rotation_track_interpolate(int(b[0]), t))
			else:
				skel.set_bone_pose_position(int(b[1]), anim.position_track_interpolate(int(b[0]), t))
