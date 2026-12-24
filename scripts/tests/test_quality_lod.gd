extends SceneTree
## Quality-preset streaming pieces on synthetic data (no game data):
## streamer.lod_by_position (distances to the entities' 64 m grid squares
## instead of the drawn bounds, scaled HD variant distances) and
## texture_mip_drop.gd (a texture-array file read without its top level).
## Run: Godot --headless --path . --script res://scripts/tests/test_quality_lod.gd

const Streamer := preload("res://scripts/world/streamer.gd")
const MipDrop := preload("res://scripts/world/texture_mip_drop.gd")

func _init() -> void:
	var ok := _test_lod_boxes()
	ok = _test_mip_drop() and ok
	print("[test_quality_lod] ", "PASS" if ok else "FAIL")
	quit(0 if ok else 1)

func _test_lod_boxes() -> bool:
	var ok := true
	# one level-1 cell with one sub-chunk at GTA grid (2, 3): entity positions in
	# x [128, 192], GTA y [192, 256] (Godot z [-256, -192]); drawn bounds 1 km wide
	var wide := [[-400.0, 0.0, -700.0], [600.0, 20.0, 300.0]]
	var m := {
		"version": 3, "grids": {"0": 64.0}, "hd_variants": [0.0, 20.0, 60.0], "spawn": [0, 0, 0],
		"units": {"c0": {"tris": 1, "gpu_bytes": 1, "shadow": false, "aabb": wide},
			"s0c": {"tris": 1, "gpu_bytes": 1, "shadow": false, "aabb": wide},
			"s0d0": {"tris": 1, "gpu_bytes": 1, "shadow": false, "aabb": wide},
			"s0d2": {"tris": 1, "gpu_bytes": 1, "shadow": false, "aabb": wide}},
		"cells": [{"id": 0, "level": 1, "parent": -1, "open": true, "aabb": wide, "self": "c0", "children": [], "subs": [0], "timed": []}],
		"subs": [{"id": 0, "cell": 0, "aabb": wide, "grid": [2, 3], "core": "s0c", "variants": ["s0d0", "s0d0", "s0d2"],
			"timed": [], "sets": [], "collision": null}],
	}
	var s = Streamer.new()
	var d: Dictionary = Streamer.build_index(m, 0)
	s.man = d
	s.s_aabb = d["s_aabb"]; s.s_grid = d["s_grid"]; s.c_aabb = d["c_aabb"]; s.c_level = d["c_level"]
	s.c_sub_off = d["c_sub_off"]; s.c_sub = d["c_sub"]
	s.variants = d["hd_variants"]
	s._build_lod_boxes()
	var cam := Vector3(160.0, 10.0, -100.0)   # inside the drawn bounds, 92 m from the grid square
	ok = ok and is_equal_approx(Streamer._dist(cam, s.s_lbox, 0), 0.0)   # off: the drawn bounds
	ok = ok and s._variant_for(0, Streamer._dist(cam, s.s_lbox, 0)) == 0
	s.lod_by_position = true
	ok = ok and is_equal_approx(Streamer._dist(cam, s.s_lbox, 0), 92.0)
	ok = ok and is_equal_approx(Streamer._dist(cam, s.c_lbox, 0), 92.0)
	ok = ok and s._variant_for(0, Streamer._dist(cam, s.s_lbox, 0)) == 2
	# scaled variant distances: 20 m x 0.5 = 10 m
	s.hd_scale = 0.5
	ok = ok and s._variant_for(0, 12.0) == 1 and s._variant_for(0, 8.0) == 0
	s.free()
	if not ok:
		print("[test_quality_lod] lod boxes FAIL")
	return ok

func _test_mip_drop() -> bool:
	var ok := true
	# a 2-layer 64x64 DXT1 array with mipmaps, written in Godot's .ctexarray layout
	var layers: Array[Image] = []
	for i in 2:
		var img := Image.create(64, 64, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.2 + 0.5 * i, 0.4, 0.6))
		img.generate_mipmaps()
		img.compress(Image.COMPRESS_S3TC)
		layers.append(img)
	if layers[0].get_format() != Image.FORMAT_DXT1:
		print("[test_quality_lod] no S3TC compressor here, mip drop skipped")
		return true
	var dir := OS.get_user_data_dir().path_join("test_quality_lod")
	DirAccess.make_dir_recursive_absolute(dir)
	var path := dir.path_join("g1_2_o64k0.png-0123abcd.s3tc.ctexarray")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer("GSTL".to_ascii_buffer())
	for v in [1, 2, 0, 0, 0, 0, 0, 0]:
		f.store_32(v)
	for img in layers:
		f.store_32(0)
		f.store_16(img.get_width())
		f.store_16(img.get_height())
		f.store_32(img.get_mipmap_count())
		f.store_32(img.get_format())
		f.store_buffer(img.get_data())
	f.close()
	var md = MipDrop.new()
	md.min_size = 64
	ok = ok and md._recognize_path(path, &"CompressedTexture2DArray")
	ok = ok and not md._recognize_path(path.replace("o64k0", "o32k0"), &"CompressedTexture2DArray")
	var tex: Texture2DArray = md._load(path, "", false, 0)
	ok = ok and tex != null and tex.get_width() == 32 and tex.get_layers() == 2 and tex.has_mipmaps()
	# the kept levels are the file's own data from level 1 on (read back only
	# with a renderer: the headless one keeps no texture data)
	var got: Image = tex.get_layer_data(1) if tex != null else null
	if got != null:
		ok = ok and got.get_data() == layers[1].get_data().slice(layers[1].get_mipmap_offset(1))
	ok = ok and md.dropped == 1 and md.bytes_saved == 2 * 16 * 16 * 8
	DirAccess.remove_absolute(path)
	if not ok:
		print("[test_quality_lod] mip drop FAIL")
	return ok
