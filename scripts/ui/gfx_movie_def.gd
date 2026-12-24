class_name GfxMovieDef
extends RefCounted
## A loaded Scaleform movie definition (see converter/gta5/gfx_export.py for
## the JSON): characters, the root timeline, exports/imports, AS blocks.

var name := ""
var width := 0.0
var height := 0.0
var fps := 30.0
var frame_count := 1
var bg := Color(0, 0, 0, 0)
var chars: Dictionary = {}          # int -> Dictionary (raw), with "draws"/"labels" prepared
var root: Dictionary = {}
var exports: Dictionary = {}        # name -> id
var exports_lc: Dictionary = {}     # lower-case name -> id (linkage ids are case-insensitive)
var id_export: Dictionary = {}      # id -> name
var imports: Array = []             # [url, id, name]
var import_by_id: Dictionary = {}   # id -> [url, name]
var init_blocks: Array = []         # [sprite id, block index]
var blocks: Array = []              # op lists
var txd := ""
var grids: Dictionary = {}
var textures: Dictionary = {}
var fonts: Dictionary = {}          # local font id -> GfxFont

func load_from(d: Dictionary) -> void:
	name = d.get("name", "")
	width = float(d.get("w", 0.0))
	height = float(d.get("h", 0.0))
	fps = float(d.get("fps", 30.0))
	frame_count = int(d.get("frames", 1))
	var b: Array = d.get("bg", [0, 0, 0, 0])
	bg = Color8(int(b[0]), int(b[1]), int(b[2]), int(b[3]))
	txd = d.get("txd", name)
	textures = d.get("textures", {})
	for k in (d.get("exports", {}) as Dictionary).keys():
		var id := int(d["exports"][k])
		exports[k] = id
		exports_lc[(k as String).to_lower()] = id
		if not id_export.has(id):
			id_export[id] = k
	imports = d.get("imports", [])
	for imp in imports:
		import_by_id[int(imp[1])] = [imp[0], imp[2]]
	for bl in d.get("blocks", []):
		blocks.append(bl["ops"])
	init_blocks = d.get("init", [])
	var g: Dictionary = d.get("grids", {})
	for k in g.keys():
		var r: Array = g[k]
		grids[int(k)] = Rect2(r[0], r[1], r[2] - r[0], r[3] - r[1])
	var cs: Dictionary = d.get("chars", {})
	for k in cs.keys():
		var c: Dictionary = cs[k]
		var id := int(k)
		match c.get("t", ""):
			"shape", "morph":
				var draws: Array = []
				for dd in c.get("d", []):
					draws.append(GfxDraw.from_dict(dd))
				c["draws"] = draws
				c["rect"] = _rect(c["b"])
			"sprite":
				_prep_sprite(c)
			"edit", "text":
				c["rect"] = _rect(c["b"])
			"font":
				var f := GfxFont.new()
				f.load_from(c)
				fonts[id] = f
		chars[id] = c
	root = d.get("root", {"n": 1, "f": []})
	_prep_sprite(root)

static func _rect(b: Array) -> Rect2:
	return Rect2(b[0], b[1], b[2] - b[0], b[3] - b[1])

static func _prep_sprite(c: Dictionary) -> void:
	var labels := {}
	var frames: Array = c.get("f", [])
	for i in frames.size():
		var f: Dictionary = frames[i]
		if f.has("l"):
			labels[f["l"]] = i
		# matrices / cxforms parsed once
		for cmd in f.get("c", []):
			var cd: Dictionary = cmd
			if cd.has("m") and cd["m"] is Array:
				var m: Array = cd["m"]
				cd["mx"] = Transform2D(Vector2(m[0], m[1]), Vector2(m[2], m[3]), Vector2(m[4], m[5]))
			if cd.has("cx") and cd["cx"] is Array:
				cd["cxf"] = GfxCxform.from_array(cd["cx"])
	c["labels"] = labels
	c["frames"] = frames
	if not c.has("n"):
		c["n"] = max(frames.size(), 1)

## Character id exported under a linkage name (case-insensitive, as Flash), or -1.
func export_id(linkage: String) -> int:
	if exports.has(linkage):
		return int(exports[linkage])
	return int(exports_lc.get(linkage.to_lower(), -1))

func char_kind(id: int) -> String:
	var c: Variant = chars.get(id)
	if c == null:
		return "import" if import_by_id.has(id) else ""
	return c.get("t", "")

## Font for a character id used by a text field: a local font, an import
## from the font library ("$Font2" from gfxfontlib.swf), or by face name.
func font_for(id: int) -> GfxFont:
	if fonts.has(id):
		var lf: GfxFont = fonts[id]
		if not lf.glyphs.is_empty():
			# the library is authoritative for exported names (GFx font substitution)
			var ex: String = id_export.get(id, "")
			var lib := GfxLibrary.font(ex) if not ex.is_empty() else null
			return lib if lib != null else lf
		var byname := GfxLibrary.font(lf.name)
		if byname != null:
			return byname
	if import_by_id.has(id):
		var f := GfxLibrary.font(import_by_id[id][1])
		if f != null:
			return f
	return GfxLibrary.default_font()

## Glyph index -> character code for static text records using font `id`
## (the authoring font: local, or the gfxfontlib font the movie imported).
func glyph_codes(id: int) -> Dictionary:
	if fonts.has(id):
		return (fonts[id] as GfxFont).codes_by_index
	if import_by_id.has(id):
		var f := GfxLibrary.authoring_font(import_by_id[id][1])
		if f != null:
			return f.codes_by_index
	return {}

func block(i: int) -> Array:
	return blocks[i] if i >= 0 and i < blocks.size() else []
