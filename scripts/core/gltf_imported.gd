extends RefCounted
## (no class_name: the callers preload it as GltfImported)
## Memory round 5 (11-01): a glb read at run time (GLTFDocument.append_from_file: the weapons, the script props, the
## pickups) decodes its embedded PNGs into ImageTextures: RGBA8 in GPU memory with no mip chain (Godot's runtime
## glTF path, gltf_document.cpp "EMBED_AS_UNCOMPRESSED"). The editor's import of the same glb extracted each image
## next to it (<dir>/<glb name>_<image name>.png, the glTF importer's extract naming) and imports those as
## VRAM-compressed textures with mipmaps (ETC2 / ASTC on the Quest, S3TC / BPTC on the desktop; the packs carry them:
## converter/fix_texture_imports.py). use_imported() puts those textures in place of the decoded ones: in the
## state's image list (what WeaponMaterials reads) and in every generated material's texture slots. Images without an
## extracted file, with a lossless import (packs built before the fix), of another size, or lookup tables (the tint palettes `*_dpal`, sampled with filter_nearest) keep
## the decoded texture. Call after append_from_file and before generate_scene. Safe on a worker thread.
## QC_GLTF_IMPORTED=0 keeps the decoded textures (A/B).

const KEEP_SUFFIXES := ["_dpal", "dpal"]
static var enabled := OS.get_environment("QC_GLTF_IMPORTED") != "0"
## textures swapped since start (perf log / tests)
static var swapped := 0

static func use_imported(st: GLTFState, glb_path: String) -> int:
	if not enabled or st == null:
		return 0
	var images: Array = st.get_images()
	if images.is_empty():
		return 0
	var dir := glb_path.get_base_dir()
	var prefix := glb_path.get_file().get_basename()
	var swap := {}
	var out: Array[Texture2D] = []
	for t in images:
		var nt := t as Texture2D
		if nt != null and not _keep(nt.resource_name):
			var p := dir.path_join("%s_%s.png" % [prefix, nt.resource_name])
			if _vram_import(p) and ResourceLoader.exists(p, "Texture2D"):
				var it := ResourceLoader.load(p, "Texture2D") as Texture2D
				if it != null and it.get_width() == nt.get_width() and it.get_height() == nt.get_height():
					swap[nt] = it
					nt = it
		out.append(nt)
	if swap.is_empty():
		return 0
	st.set_images(out)
	for m in st.get_materials():
		var bm := m as BaseMaterial3D
		if bm == null:
			continue
		for k in BaseMaterial3D.TEXTURE_MAX:
			var tx := bm.get_texture(k)
			if tx != null and swap.has(tx):
				bm.set_texture(k, swap[tx])
	swapped += swap.size()
	return swap.size()

## The extracted image's import is VRAM-compressed (compress/mode=2: fix_texture_imports' settings). A lossless
## import (mode 0, Godot's default for these, with mipmaps) would hold more than the decoded texture: not taken.
static func _vram_import(png: String) -> bool:
	var imp := png + ".import"
	return FileAccess.file_exists(imp) and FileAccess.get_file_as_string(imp).contains("compress/mode=2")

static func _keep(image_name: String) -> bool:
	for s in KEEP_SUFFIXES:
		if image_name.ends_with(s):
			return true
	return false
