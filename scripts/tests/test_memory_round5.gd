extends SceneTree
## Memory round 5 (11-01): checks of the round's changes (FORMATS "Memory round 5 (11-01)").
##   * GltfImported: a glb read at run time (GLTFDocument) gets the imported textures of its extracted images in place
##     of the decoded RGBA8 ones, in the state's image list and in the generated materials; the tint palette (*_dpal)
##     keeps its decoded texture; QC_GLTF_IMPORTED=0 (enabled = false) swaps nothing. With the game's files
##     (gamedata/weapons/models/w_ar_carbinerifle.glb); a synthetic glb with no extracted files swaps nothing.
##   * HeldWeapon's parse path carries the swap (the model's materials read the imported textures).
##   * QC_EXPECT_VRAM=1 (after fix_texture_imports + the re-import): the swapped textures are block-compressed with mips.
## Run: Godot --headless --path . --script res://scripts/tests/test_memory_round5.gd

const GltfImported := preload("res://scripts/core/gltf_imported.gd")
const RIFLE := "res://gamedata/weapons/models/w_ar_carbinerifle.glb"

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _parse(path: String) -> GLTFState:
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	var gp := ProjectSettings.globalize_path(path)
	if doc.append_from_file(gp if FileAccess.file_exists(gp) else path, st) != OK:
		return null
	return st

func _synthetic_glb(path: String) -> void:
	# one triangle, one material with an embedded 4x4 PNG: no extracted file next to it
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.5, 0.25, 0.75))
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = ImageTexture.create_from_image(img)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_uv(Vector2(0, 0)); st.add_vertex(Vector3(0, 0, 0))
	st.set_uv(Vector2(1, 0)); st.add_vertex(Vector3(1, 0, 0))
	st.set_uv(Vector2(0, 1)); st.add_vertex(Vector3(0, 1, 0))
	st.set_material(mat)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	var root := Node3D.new()
	root.add_child(mi)
	mi.owner = root
	var doc := GLTFDocument.new()
	var gs := GLTFState.new()
	doc.append_from_scene(root, gs)
	doc.write_to_filesystem(gs, path)
	root.free()

func _run() -> void:
	# 1: synthetic glb, nothing extracted: no swap
	var syn := "user://mem5_synthetic.glb"
	_synthetic_glb(syn)
	var s0 := _parse(syn)
	check(s0 != null and s0.get_images().size() == 1, "synthetic glb parsed with its embedded image")
	if s0 != null:
		check(GltfImported.use_imported(s0, syn) == 0 and s0.get_images()[0] is ImageTexture, "no extracted file: the decoded texture kept")
	# 2: the game's rifle
	if not FileAccess.file_exists(RIFLE) and not FileAccess.file_exists(ProjectSettings.globalize_path(RIFLE)):
		print("skip: no gamedata weapons (the install's export)")
	else:
		var st := _parse(RIFLE)
		check(st != null, "rifle glb parsed")
		var before: Array = st.get_images().duplicate()
		var names := PackedStringArray()
		for t in before:
			names.append((t as Texture2D).resource_name)
		print("     rifle images: ", ", ".join(names))
		GltfImported.enabled = false
		check(GltfImported.use_imported(st, RIFLE) == 0, "QC_GLTF_IMPORTED=0: nothing swapped")
		GltfImported.enabled = true
		var n := GltfImported.use_imported(st, RIFLE)
		var after: Array = st.get_images()
		var vram_imports := 0
		for nm in names:
			if not nm.ends_with("dpal") and GltfImported._vram_import(RIFLE.get_base_dir().path_join("w_ar_carbinerifle_%s.png" % nm)):
				vram_imports += 1
		if vram_imports == 0:
			check(n == 0, "lossless imports (before fix_texture_imports): nothing swapped (the decoded textures are smaller)")
			print("     (the rifle's imports are still lossless: the swap checks need the re-import)")
			print("[test_memory_round5] %s (%d failures)" % ["PASS" if fails == 0 else "FAIL", fails])
			quit(1 if fails > 0 else 0)
			return
		var pal_kept := true
		var others_imported := true
		var sizes_same := true
		var rgba8_b := 0
		var vram_b := 0
		var compressed := 0
		for i in after.size():
			var a := after[i] as Texture2D
			var b := before[i] as Texture2D
			sizes_same = sizes_same and a.get_size() == b.get_size()
			if b.resource_name.ends_with("dpal"):
				pal_kept = pal_kept and a == b
			else:
				others_imported = others_imported and a is CompressedTexture2D
				var im := a.get_image()
				rgba8_b += b.get_width() * b.get_height() * 4
				if im != null:
					vram_b += im.get_data_size()
					if im.is_compressed() and im.has_mipmaps():
						compressed += 1
		check(n == after.size() - 1, "every image but the palette swapped (%d of %d)" % [n, after.size()])
		check(pal_kept, "the tint palette (*_dpal) keeps its decoded texture")
		check(others_imported and sizes_same, "the others are the imported textures, same sizes")
		var mats_ok := true
		for m in st.get_materials():
			var bm := m as BaseMaterial3D
			if bm != null and bm.albedo_texture != null:
				mats_ok = mats_ok and (bm.albedo_texture is CompressedTexture2D or bm.albedo_texture.resource_name.ends_with("dpal"))
		check(mats_ok, "the generated materials read the imported textures")
		print("     rifle: decoded RGBA8 %.1f MB (no mips) -> imported %.1f MB; %d of %d block-compressed with mips" % [
			rgba8_b / 1048576.0, vram_b / 1048576.0, compressed, n])
		if OS.get_environment("QC_EXPECT_VRAM") == "1":
			check(compressed == n, "after the re-import: every swapped texture block-compressed with mips")
		# 3: HeldWeapon's parse path
		var root: Node3D = HeldWeapon._parse_glb("models/w_ar_carbinerifle.glb")
		check(root != null, "HeldWeapon parses the rifle")
		if root != null:
			var tex_ok := true
			var seen := 0
			for mi in root.find_children("*", "MeshInstance3D", true, false):
				var mesh := (mi as MeshInstance3D).mesh
				for si in mesh.get_surface_count():
					var sm := mesh.surface_get_material(si)
					if sm is ShaderMaterial:
						var at: Variant = (sm as ShaderMaterial).get_shader_parameter("albedo_tex")
						if at is Texture2D:
							seen += 1
							tex_ok = tex_ok and at is CompressedTexture2D
			check(seen > 0 and tex_ok, "HeldWeapon's materials read the imported textures (%d)" % seen)
			root.free()
	print("[test_memory_round5] %s (%d failures)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)
