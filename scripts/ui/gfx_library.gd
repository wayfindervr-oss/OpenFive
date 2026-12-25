class_name GfxLibrary
extends RefCounted
## Loads what converter/gta5/gfx_export.py wrote under gamedata/ui/: movie
## definitions, the font library and textures (PNG decoded at run time).
## Everything is cached for the process.

static var root := "res://gamedata/ui"
static var _movies: Dictionary = {}
static var _fonts: Dictionary = {}      # export name -> GfxFont
static var _font_libs_loaded := false
static var _textures: Dictionary = {}
static var _tex_index: Dictionary = {}  # txd -> {tex: [w, h]}
## The font library the game mounts for English on PC.
static var font_libs: PackedStringArray = ["font_lib_efigs_pc", "font_lib_efigs", "gfxfontlib"]

## Whether the UI data is there (gamedata/ui in the project, or the headset's questcity_ui.pck mounted). Until it is,
## nothing missing is cached: on the headset the start picker reads its labels, fonts and HUD colours before
## QuestWorld mounts the UI pack, and the misses it cached (empty text tables, no fonts, white HUD colours) stayed for
## the whole session (the 10-20 17:45 playtest: white radar bars, the radio wheel's station names and other text gone).
static var _present := false

static func data_present() -> bool:
	if not _present:
		_present = FileAccess.file_exists(root + "/fontmap.json") or FileAccess.file_exists(root + "/hudcolours.json")
	return _present

## Caches a miss only once the UI data is present (a miss before the pack is mounted is asked again).
static func _miss(cache: Dictionary, key: Variant, value: Variant) -> Variant:
	if data_present():
		cache[key] = value
	return value

static func movie(name: String) -> GfxMovieDef:
	var key := name.to_lower().trim_suffix(".gfx").trim_suffix(".swf")
	if _movies.has(key):
		return _movies[key]
	if _movie_task >= 0:
		var pre := _take_movie(key)
		if pre != null:
			_movies[key] = pre
			return pre
	var path := "%s/movies/%s.json" % [root, key]
	if not FileAccess.file_exists(path):
		return _miss(_movies, key, null)
	movie_parses += 1
	_movies[key] = _parse_movie(path)
	return _movies[key]

## One movie's JSON as its definition, null when unreadable (no static state touched: any thread).
static func _parse_movie(path: String) -> GfxMovieDef:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (d is Dictionary):
		push_error("gfx: bad movie json " + path)
		return null
	var def := GfxMovieDef.new()
	def.load_from(d)
	return def

## (12-24) Movies parsed on a worker ahead of their first use (the pause menu's, during the load: its first opening read
## six on the main thread, about a third of that frame). A movie asked for before the worker has it is parsed by its
## caller as before, never waited for. QC_OLD_MOVIE_PRELOAD=1: none.
static var OLD_MOVIE_PRELOAD := OS.get_environment("QC_OLD_MOVIE_PRELOAD") == "1"
static var movie_parses := 0              ## (tests) movies parsed by their caller
static var _movie_task := -1
static var _movie_out: Dictionary = {}    ## key -> GfxMovieDef, written by the worker
static var _movie_skip: Dictionary = {}   ## keys their caller parses meanwhile: the worker leaves them
static var _movie_stop := false
static var _movie_mutex := Mutex.new()

static func preload_movies(names: Array) -> void:
	if OLD_MOVIE_PRELOAD or _movie_task >= 0 or not data_present():
		return
	var keys := PackedStringArray()
	for n: String in names:
		if not _movies.has(n) and has_movie(n):
			keys.append(n)
	if keys.is_empty():
		return
	_movie_stop = false
	_movie_task = WorkerThreadPool.add_task(_parse_movies.bind(keys, root), false, "gfx movies")

static func _parse_movies(keys: PackedStringArray, from: String) -> void:
	for key in keys:
		_movie_mutex.lock()
		var skip := _movie_skip.has(key)
		_movie_mutex.unlock()
		if _movie_stop:
			return
		if skip:
			continue
		var def := _parse_movie("%s/movies/%s.json" % [from, key])
		_movie_mutex.lock()
		if not _movie_skip.has(key):
			_movie_out[key] = def
		_movie_mutex.unlock()

static func _take_movie(key: String) -> GfxMovieDef:
	_movie_mutex.lock()
	var def: GfxMovieDef = _movie_out.get(key)
	_movie_out.erase(key)
	_movie_skip[key] = true
	_movie_mutex.unlock()
	return def

## The worker's end (shutdown, clear): it finishes the movie it is at, the parsed ones go into the cache.
static func end_movie_preload() -> void:
	if _movie_task < 0:
		return
	_movie_stop = true
	WorkerThreadPool.wait_for_task_completion(_movie_task)
	_movie_task = -1
	for key: String in _movie_out:
		if not _movies.has(key) and _movie_out[key] != null:
			_movies[key] = _movie_out[key]
	_movie_out.clear()
	_movie_skip.clear()

static func has_movie(name: String) -> bool:
	var key := name.to_lower().trim_suffix(".gfx").trim_suffix(".swf")
	return FileAccess.file_exists("%s/movies/%s.json" % [root, key])

static func _load_fonts() -> void:
	if _font_libs_loaded:
		return
	if not data_present():
		return   # (asked again once the UI pack is mounted)
	_font_libs_loaded = true
	# later libraries only fill gaps: the first one wins for each export name
	for lib in font_libs:
		var path := "%s/fonts/%s.json" % [root, lib]
		if not FileAccess.file_exists(path):
			continue
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if not (d is Dictionary):
			continue
		var fonts: Dictionary = d.get("fonts", {})
		for nm in fonts.keys():
			if _fonts.has(nm):
				continue
			var f := GfxFont.new()
			f.load_from(fonts[nm])
			f.export_name = nm
			_fonts[nm] = f

static var _fontmap: Dictionary = {}
static var _by_face: Dictionary = {}
static var fontmap_language := "efigs"

static func _norm(face: String) -> String:
	var out := ""
	for c in face.to_lower():
		if (c >= "a" and c <= "z") or (c >= "0" and c <= "9"):
			out += c
	return out

## Font by "$" name through the game's fontmap.xml (e.g. $Font2_cond_NOT_GAMERNAME ->
## ChaletComprime-CologneSixty), else by export name in the font libraries, else by face name.
static func font(name: String) -> GfxFont:
	_load_fonts()
	if not data_present():
		return null
	if _fontmap.is_empty():
		var p := root + "/fontmap.json"
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p)) if FileAccess.file_exists(p) else null
		_fontmap = (d as Dictionary).get(fontmap_language, {}) if d is Dictionary else {}
		_fontmap["__loaded"] = true
		for f in _fonts.values():
			var k := _norm((f as GfxFont).name)
			if not _by_face.has(k):
				_by_face[k] = f
	if _fontmap.has(name):
		var face: String = _fontmap[name][0]
		var f2: Variant = _by_face.get(_norm(face))
		if f2 != null:
			return f2
	if _fonts.has(name):
		return _fonts[name]
	return _by_face.get(_norm(name))

static func default_font() -> GfxFont:
	var f := font("$Font2")
	if f == null:
		_load_fonts()
		for v in _fonts.values():
			return v
	return f

static var _authoring: Dictionary = {}

## Fonts of gfxfontlib.gfx (the authoring placeholders movies import), for
## glyph-index -> code mapping of static text.
static func authoring_font(name: String) -> GfxFont:
	if _authoring.is_empty() and data_present():
		var path := "%s/fonts/gfxfontlib.json" % root
		if FileAccess.file_exists(path):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if d is Dictionary:
				for nm in (d["fonts"] as Dictionary).keys():
					var f := GfxFont.new()
					f.load_from(d["fonts"][nm])
					_authoring[nm] = f
			_authoring["__loaded"] = true
	return _authoring.get(name)

static func register_font(name: String, f: GfxFont) -> void:
	_load_fonts()
	if not _fonts.has(name):
		_fonts[name] = f

static func tex_index(txd: String) -> Dictionary:
	var k := txd.to_lower()
	if _tex_index.has(k):
		return _tex_index[k]
	var path := "%s/tex/%s/_index.json" % [root, k]
	var d: Variant = {}
	if FileAccess.file_exists(path):
		d = JSON.parse_string(FileAccess.get_file_as_string(path))
	elif not data_present():
		return {}
	_tex_index[k] = d if d is Dictionary else {}
	return _tex_index[k]

## Registers a runtime texture under <txd>/<name> (the game's render targets: the pause menu's
## character headshot is a live render of the player ped, GfxPedHeadshot).
static func set_texture(txd: String, name: String, tex: Texture2D) -> void:
	_textures[(txd + "/" + name).to_lower()] = tex

## Weapon wheel round (11-30): a texture decoded ahead of its first draw on a worker (the PNG decode and the mip chain:
## the wheel's 1024 x 1024 weapon atlases were read on the main thread inside the first render that showed them). The
## draw that needs it before the worker is done waits for it (tex_wait_us); the texture made is the same image.
## QC_OLD_TEX_PRELOAD=1: no preloading (every texture read where it is first drawn, as before).
static var OLD_TEX_PRELOAD := OS.get_environment("QC_OLD_TEX_PRELOAD") == "1"
static var _tex_tasks: Dictionary = {}    ## key -> worker task id
static var _tex_decoded: Dictionary = {}  ## key -> Image (or null: not readable), written by the workers
static var _tex_mutex := Mutex.new()
static var tex_preloaded := 0             ## (checks) textures made from a worker's decode

static func preload_texture(txd: String, name: String) -> void:
	if OLD_TEX_PRELOAD:
		return
	var key := (txd + "/" + name).to_lower()
	if _textures.has(key) or _tex_tasks.has(key):
		return
	var path := "%s/tex/%s.png" % [root, key]
	if not FileAccess.file_exists(path):
		return
	_tex_tasks[key] = WorkerThreadPool.add_task(_decode_png.bind(key, path), false, "gfx texture " + key)

static func _decode_png(key: String, path: String) -> void:
	var img := Image.new()
	var ok := img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK
	if ok:
		img.generate_mipmaps()
	_tex_mutex.lock()
	_tex_decoded[key] = img if ok else null
	_tex_mutex.unlock()

## Whether a preload of <txd>/<name> is done (or none was asked).
static func texture_ready(txd: String, name: String) -> bool:
	var key := (txd + "/" + name).to_lower()
	return not _tex_tasks.has(key) or WorkerThreadPool.is_task_completed(int(_tex_tasks[key]))

static var tex_wait_us := 0             ## (checks) main-thread time spent waiting for a worker's decode

static func _take_preloaded(key: String) -> void:
	# (no FrameProbe here: GfxLibrary stays free of the game's classes for the --script tools)
	var t0 := Time.get_ticks_usec()
	WorkerThreadPool.wait_for_task_completion(int(_tex_tasks[key]))
	tex_wait_us += Time.get_ticks_usec() - t0
	_tex_tasks.erase(key)
	_tex_mutex.lock()
	var img: Image = _tex_decoded.get(key)
	_tex_decoded.erase(key)
	_tex_mutex.unlock()
	_textures[key] = ImageTexture.create_from_image(img) if img != null else null
	tex_preloaded += 1

## Texture <txd>/<name> (YTD texture exported as PNG), or null.
static func texture(txd: String, name: String) -> Texture2D:
	var key := (txd + "/" + name).to_lower()
	if _textures.has(key):
		return _textures[key]
	if _tex_tasks.has(key):
		_take_preloaded(key)
		return _textures[key]
	var path := "%s/tex/%s.png" % [root, key]
	var tex: Texture2D = null
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			img.generate_mipmaps()
			tex = ImageTexture.create_from_image(img)
	elif not data_present():
		return null
	_textures[key] = tex
	return tex

## Gradient ramps baked by the converter (tex/grad/...).
static func file_texture(rel: String) -> Texture2D:
	var key := "file:" + rel
	if _textures.has(key):
		return _textures[key]
	var path := "%s/tex/%s" % [root, rel]
	var tex: Texture2D = null
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			tex = ImageTexture.create_from_image(img)
	elif not data_present():
		return null
	_textures[key] = tex
	return tex

static func clear() -> void:
	end_movie_preload()
	_present = false
	_authoring.clear()
	_fontmap.clear()
	_by_face.clear()
	_movies.clear()
	_fonts.clear()
	_font_libs_loaded = false
	_textures.clear()
	_tex_index.clear()
	for k in _tex_tasks:
		WorkerThreadPool.wait_for_task_completion(int(_tex_tasks[k]))
	_tex_tasks.clear()
	_tex_decoded.clear()
