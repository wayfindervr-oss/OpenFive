extends RefCounted
## Shared loading for the headset copies of the map's detail layers
## (converter/build_quest_layers.py -> res://gamedata/quest/layers, packed
## into the world pack by quest_bake.gd): meshes.bin records ("QLM1") and
## textures. The normal / high / very_high presets read only these; quality ultra
## keeps the desktop side paths (gamedata/models, gamedata/textures).
## `QC_LAYERS_ROOT=<res path>` reads another build (previews).

const ROOT := "res://gamedata/quest/layers"
const F_COLOR := 1
const F_UV2 := 2
const F_CUSTOM1 := 4

static func root() -> String:
	return OS.get_environment("QC_LAYERS_ROOT") if OS.has_environment("QC_LAYERS_ROOT") else ROOT

## True on the presets that draw the headset layers (everything but ultra).
## `QC_LAYERS_HEADSET=0`: the presets as before round 10 (cables one draw
## per placement, no grass / plants below ultra), for before / after probes.
static func headset() -> bool:
	return str(Engine.get_meta("quality", "ultra")) != "ultra" and OS.get_environment("QC_LAYERS_HEADSET") != "0"

static func is_high() -> bool:
	return str(Engine.get_meta("quality", "ultra")) == "ultra"

## A preset value: table {"normal": v, "high": v, "very_high": v}, else def.
static func preset(table: Dictionary, def: Variant) -> Variant:
	var q := str(Engine.get_meta("quality", "ultra"))
	return table.get(q, table.get(Quality.base(q), def))

## perf round 72 on High (4), track B (a visible option, off by default): `--grass-scale=<k>` (0.25..1) scales the
## headset grass batches' and fur lawns' distance caps and the plant scatter's radius by k, the grass triangle budget
## by k^2 (the area). 1 = the preset's own values.
static var _grass_k := -1.0
static func grass_scale() -> float:
	if _grass_k < 0.0:
		_grass_k = LaunchGuard.num(OS.get_cmdline_user_args() + LaunchGuard.file_args(), "--grass-scale=", 1.0, 0.25, 1.0)
	return _grass_k

## meshes.bin -> {name: byte offset of its record} (headers only: the grass
## file holds ~2,000 records, read one by one as they come into range).
static func index_meshes(path: String) -> Dictionary:
	var out := {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_buffer(4).get_string_from_ascii() != "QLM1":
		return out
	var n := f.get_32()
	for i in n:
		var at := f.get_position()
		var ln := f.get_32()
		var name := f.get_buffer(ln).get_string_from_utf8()
		f.seek(f.get_position() + (4 - ln % 4) % 4)
		var nv := f.get_32()
		var ni := f.get_32()
		var fl := f.get_32()
		var per := 12 + 12 + 8 + (16 if fl & F_COLOR else 0) + (8 if fl & F_UV2 else 0) + (4 if fl & F_CUSTOM1 else 0)
		f.seek(f.get_position() + nv * per + ni * 4)
		out[name] = at
	return out

## One record -> mesh arrays (Mesh.ARRAY_MAX; CUSTOM1 as RGBA8 bytes), or [].
static func read_mesh(path: String, offset: int) -> Array:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return []
	f.seek(offset)
	var ln := f.get_32()
	f.seek(f.get_position() + ln + (4 - ln % 4) % 4)
	var nv := f.get_32()
	var ni := f.get_32()
	var fl := f.get_32()
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = f.get_buffer(nv * 12).to_vector3_array()
	a[Mesh.ARRAY_NORMAL] = f.get_buffer(nv * 12).to_vector3_array()
	a[Mesh.ARRAY_TEX_UV] = f.get_buffer(nv * 8).to_vector2_array()
	if fl & F_COLOR:
		a[Mesh.ARRAY_COLOR] = f.get_buffer(nv * 16).to_color_array()
	if fl & F_UV2:
		a[Mesh.ARRAY_TEX_UV2] = f.get_buffer(nv * 8).to_vector2_array()
	if fl & F_CUSTOM1:
		a[Mesh.ARRAY_CUSTOM1] = f.get_buffer(nv * 4)
	a[Mesh.ARRAY_INDEX] = f.get_buffer(ni * 4).to_int32_array()
	return a

## Every record of a small file -> {name: arrays}.
static func load_meshes(path: String) -> Dictionary:
	var out := {}
	var offs := index_meshes(path)
	for name in offs:
		out[name] = read_mesh(path, offs[name])
	return out

## A layer texture (.png with VRAM-compressed import settings): the imported
## resource when there is one (the pack, the main checkout), else the PNG
## itself (worktrees whose gamedata is not imported).
static func texture(path: String) -> Texture2D:
	if _imported(path):
		return load(path) as Texture2D
	if not FileAccess.file_exists(path):
		return null
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return null
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)

## True when path has an import whose imported file is there (the pack, the
## main checkout); a worktree with gamedata .gdignore'd has only the settings.
static func _imported(path: String) -> bool:
	if not FileAccess.file_exists(path + ".import"):
		return false
	var cf := ConfigFile.new()
	if cf.load(path + ".import") != OK or not cf.has_section("remap"):
		return false
	for k in cf.get_section_keys("remap"):
		if k.begins_with("path") and FileAccess.file_exists(String(cf.get_value("remap", k))):
			return true
	return false

## A texture-array strip (layers stacked vertically, square), imported or not.
static func texture_array(path: String) -> Texture2DArray:
	if _imported(path):
		return load(path) as Texture2DArray
	if not FileAccess.file_exists(path):
		return null
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return null
	var w := img.get_width()
	var imgs: Array[Image] = []
	for l in img.get_height() / w:
		var li := img.get_region(Rect2i(0, l * w, w, w))
		li.generate_mipmaps()
		imgs.append(li)
	var t := Texture2DArray.new()
	t.create_from_images(imgs)
	return t
