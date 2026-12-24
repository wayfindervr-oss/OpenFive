class_name GfxFont
extends RefCounted
## A Scaleform font from the game's font library: glyph meshes (triangles in
## font units, y down, origin on the baseline), advances and kerning.

var name := ""
var export_name := ""
var bold := false
var italic := false
var em := 1024.0
var ascent := 0.0
var descent := 0.0
var leading := 0.0
var glyphs: Dictionary = {}     # code (int) -> [advance (float), PackedVector2Array tris]
var kerning: Dictionary = {}    # Vector2i(c1, c2) -> advance
var codes_by_index: Dictionary = {}  # glyph index (DefineText records) -> code

func load_from(d: Dictionary) -> void:
	name = d.get("name", "")
	bold = d.get("bold", false)
	italic = d.get("italic", false)
	em = float(d.get("em", 1024.0))
	ascent = float(d.get("asc", 0.0))
	descent = float(d.get("desc", 0.0))
	leading = float(d.get("lead", 0.0))
	var gl: Dictionary = d.get("glyphs", {})
	for k in gl.keys():
		var g: Array = gl[k]
		var flat: Array = g[1]
		var pts := PackedVector2Array()
		pts.resize(flat.size() / 2)
		for i in pts.size():
			pts[i] = Vector2(flat[i * 2], flat[i * 2 + 1])
		glyphs[int(k)] = [float(g[0]), pts]
		if g.size() > 2:
			codes_by_index[int(g[2])] = int(k)
	var kn: Dictionary = d.get("kern", {})
	for k in kn.keys():
		var p: PackedStringArray = (k as String).split(",")
		kerning[Vector2i(p[0].to_int(), p[1].to_int())] = float(kn[k])

func has_glyph(code: int) -> bool:
	return glyphs.has(code)

func advance(code: int) -> float:
	var g: Variant = glyphs.get(code)
	return g[0] if g != null else em * 0.3

func kern(a: int, b: int) -> float:
	return kerning.get(Vector2i(a, b), 0.0)
