extends ResourceFormatLoader
## Row 17 (converter/PACK_REBUILD_QUEUE.md): the pack's normal pages
## (gamedata/quest/t/n<tile>_<o|a><size>k<n>.png, build_quest_pack NORMAL_SHIFT)
## are drawn by the high and medium presets only. The map materials reference
## them, so on the presets that do not draw them (normal / high, Shader Quality
## Normal / High) quest_world installs this loader in front of Godot's: every
## normal page then loads as a flat 4 x 4 array of its own (no file read, 64
## bytes uploaded) and the shaders' GTA_NORMAL_MAPS is off. Anything else falls through
## (null) to the other loaders.

## the normal pages' imported names: n<x>_<y>_<o|a><size>k<n>.png-<hash>.<fmt>.ctexarray
static var _re := RegEx.create_from_string("/n-?\\d+_-?\\d+_[oa]\\d+k\\d+\\.png-[0-9a-f]+\\.[a-z0-9]+\\.ctexarray$")
var stubbed := 0
var _flat_img: Image
var _mutex := Mutex.new()

static func is_normal_page(path: String) -> bool:
	return _re.search(path) != null

func _get_recognized_extensions() -> PackedStringArray:
	return PackedStringArray(["ctexarray"])

func _handles_type(type: StringName) -> bool:
	return type == &"CompressedTexture2DArray" or type == &"Texture2DArray"

func _get_resource_type(path: String) -> String:
	return "Texture2DArray" if path.get_extension() == "ctexarray" else ""

func _recognize_path(path: String, _type: StringName) -> bool:
	return is_normal_page(path)

func _load(path: String, _original_path: String, _use_sub_threads: bool, _cache_mode: int) -> Variant:
	if not is_normal_page(path):
		return null
	# one small array per page, never one shared resource: the loader threads
	# set each returned resource's path (and the cache maps the path to it), so a
	# single object handed out for many paths had its path String rewritten by
	# several loader threads at once (heap corruption: the pack v10 fast-preset
	# crash on the 6th fast travel, "CowData was modified during destruction").
	# A 4 x 4 RGBA8 layer is 64 bytes of VRAM per normal page.
	_mutex.lock()
	if _flat_img == null:
		_flat_img = Image.create(4, 4, false, Image.FORMAT_RGBA8)
		_flat_img.fill(Color8(128, 128, 255, 255))
	stubbed += 1
	var img := _flat_img.duplicate() as Image
	_mutex.unlock()
	var t := Texture2DArray.new()
	t.create_from_images([img])
	return t
