extends ResourceFormatLoader
## Quality preset (scripts/world/quest_world.gd): loads the world's texture
## arrays (gamedata/quest/t pages, imported as CompressedTexture2DArray
## `.ctexarray`) without their top mip level(s), so a 1024 page comes in at
## 512: a quarter of the memory, upload and read (the skipped level is seeked
## over, never read). The remaining levels are the game's own texture data as
## imported, unchanged. Registered in front of Godot's loader; anything it does
## not handle (other textures, other formats, pages under `min_size`) returns
## null and falls through to Godot's own loader.
##
## File layout (Godot's CompressedTextureLayered, version 1): "GSTL", version,
## layer count, layered type, data format, mipmap limit, 3 reserved (u32 each);
## per layer: data format (u32, 0 = raw image), width, height (u16), mipmap
## count, Image.Format (u32), then the image data with its mip chain.

## pages whose longer side is at least this drop levels until they are below
## it (512: 512 -> 256, 1024 -> 512, 2048 -> 1024)
var min_size := 1024
var dropped := 0
var bytes_saved := 0
var _mutex := Mutex.new()

## the world pages' imported names: <group>_<kind><size>k<n>.png-<hash>.<fmt>.ctexarray
static var _page_re := RegEx.create_from_string("_[a-z](\\d+)k\\d+\\.png-[0-9a-f]+\\.[a-z0-9]+\\.ctexarray$")

func _get_recognized_extensions() -> PackedStringArray:
	return PackedStringArray(["ctexarray"])

func _handles_type(type: StringName) -> bool:
	return type == &"CompressedTexture2DArray" or type == &"Texture2DArray"

func _get_resource_type(path: String) -> String:
	return "Texture2DArray" if path.get_extension() == "ctexarray" else ""

func _recognize_path(path: String, _type: StringName) -> bool:
	var m := _page_re.search(path)
	return m != null and int(m.get_string(1)) >= min_size

## bytes per 4x4 block of Godot's block-compressed formats (S3TC, RGTC, BPTC,
## ETC, ETC2, ASTC 4x4); 0 = not handled
static func _block_bytes(fmt: int) -> int:
	match fmt:
		Image.FORMAT_DXT1, Image.FORMAT_RGTC_R, Image.FORMAT_ETC, Image.FORMAT_ETC2_R11, Image.FORMAT_ETC2_R11S, \
		Image.FORMAT_ETC2_RGB8, Image.FORMAT_ETC2_RGB8A1:
			return 8
		Image.FORMAT_DXT3, Image.FORMAT_DXT5, Image.FORMAT_RGTC_RG, Image.FORMAT_BPTC_RGBA, Image.FORMAT_BPTC_RGBF, \
		Image.FORMAT_BPTC_RGBFU, Image.FORMAT_ETC2_RG11, Image.FORMAT_ETC2_RG11S, Image.FORMAT_ETC2_RGBA8, \
		Image.FORMAT_ETC2_RA_AS_RG, Image.FORMAT_DXT5_RA_AS_RG, Image.FORMAT_ASTC_4x4:
			return 16
	return 0

## size of one mip level (blocks of 4x4, at least one block)
static func _level_bytes(w: int, h: int, bb: int) -> int:
	return maxi(1, (w + 3) / 4) * maxi(1, (h + 3) / 4) * bb

func _load(path: String, _original_path: String, _use_sub_threads: bool, _cache_mode: int) -> Variant:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_buffer(4).get_string_from_ascii() != "GSTL":
		return null
	var version := f.get_32()
	var layers := f.get_32()
	var ltype := f.get_32()
	f.get_32()   # data format flags
	f.get_32()   # mipmap limit
	f.get_32()
	f.get_32()
	f.get_32()
	if version != 1 or ltype != RenderingServer.TEXTURE_LAYERED_2D_ARRAY or layers == 0:
		return null
	var images: Array[Image] = []
	var saved := 0
	for i in layers:
		var df := f.get_32()
		var w := f.get_16()
		var h := f.get_16()
		var mips := f.get_32()
		var fmt := f.get_32()
		var bb := _block_bytes(fmt)
		if df != 0 or bb == 0 or mips == 0:
			return null
		# levels to skip: until the longer side is below min_size (keep >= 1 level)
		var skip := 0
		var sw := w
		var sh := h
		while maxi(sw, sh) >= min_size and skip < mips:
			skip += 1
			sw = maxi(1, sw >> 1)
			sh = maxi(1, sh >> 1)
		var head := 0
		var lw := w
		var lh := h
		for k in skip:
			head += _level_bytes(lw, lh, bb)
			lw = maxi(1, lw >> 1)
			lh = maxi(1, lh >> 1)
		var rest := 0
		for k in range(skip, mips + 1):
			rest += _level_bytes(lw, lh, bb)
			lw = maxi(1, lw >> 1)
			lh = maxi(1, lh >> 1)
		f.seek(f.get_position() + head)
		var data := f.get_buffer(rest)
		if data.size() != rest:
			return null
		var img := Image.create_from_data(sw, sh, mips - skip > 0, fmt, data)
		if img == null or img.is_empty():
			return null
		images.append(img)
		saved += head
	var tex := Texture2DArray.new()
	if tex.create_from_images(images) != OK:
		return null
	_mutex.lock()
	dropped += 1
	bytes_saved += saved
	_mutex.unlock()
	return tex
