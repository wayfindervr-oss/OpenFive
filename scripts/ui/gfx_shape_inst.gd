class_name GfxShapeInst
extends GfxDisplayObject
## Instance of a static character: a shape (DefineShape 1-4), a morph shape
## (drawn at its start or end state by ratio), static text (DefineText) or
## a bitmap (an external image / a texture loaded by MovieClipLoader).

var draws: Array = []          # GfxDraw
var rect := Rect2()
var kind := "shape"
var draws_end: Array = []      # morph end state
## static text: [[GfxFont, size px, Color, Vector2 pos, code], ...] in local space
var glyphs: Array = []

func setup_shape(p_player: Variant, p_def: GfxMovieDef, c: Dictionary) -> void:
	player = p_player
	def = p_def
	kind = c.get("t", "shape")
	draws = c.get("draws", [])
	rect = c.get("rect", Rect2())
	if kind == "morph":
		draws_end = []
		for dd in c.get("d2", []):
			draws_end.append(GfxDraw.from_dict(dd))

func setup_bitmap(p_player: Variant, tex: Texture2D, w: float, h: float) -> void:
	player = p_player
	kind = "img"
	var d := GfxDraw.new()
	d.kind = GfxDraw.Kind.BITMAP
	d.texture = tex
	d.resolved = true
	d.snap = true
	d.verts = PackedVector2Array([Vector2(0, 0), Vector2(w, 0), Vector2(w, h), Vector2(0, 0), Vector2(w, h), Vector2(0, h)])
	d.uvs = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 0), Vector2(1, 1), Vector2(0, 1)])
	draws = [d]
	rect = Rect2(0, 0, w, h)

func setup_static_text(p_player: Variant, p_def: GfxMovieDef, c: Dictionary) -> void:
	player = p_player
	def = p_def
	kind = "text"
	rect = c.get("rect", Rect2())
	var m: Array = c.get("m", [1, 0, 0, 1, 0, 0])
	var tm := Transform2D(Vector2(m[0], m[1]), Vector2(m[2], m[3]), Vector2(m[4], m[5]))
	var font: GfxFont = null
	var codes: Dictionary = {}
	var size := 12.0
	var col := Color.BLACK
	var x := 0.0
	var y := 0.0
	for r in c.get("r", []):
		var rec: Dictionary = r
		if rec.get("f") != null:
			font = def.font_for(int(rec["f"]))
			codes = def.glyph_codes(int(rec["f"]))
		if rec.get("c") != null:
			var cc: Array = rec["c"]
			col = Color8(int(cc[0]), int(cc[1]), int(cc[2]), int(cc[3]))
		if rec.get("x") != null:
			x = float(rec["x"])
		if rec.get("y") != null:
			y = float(rec["y"])
		if rec.get("h") != null:
			size = float(rec["h"])
		for g in rec.get("g", []):
			var code: int = codes.get(int(g[0]), int(g[0]))
			glyphs.append([font, size, col, tm * Vector2(x, y), code, tm])
			x += float(g[1])

func local_bounds() -> Rect2:
	return rect
