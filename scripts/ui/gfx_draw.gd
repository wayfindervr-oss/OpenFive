class_name GfxDraw
extends RefCounted
## One prepared fill of a shape: triangle list in the shape's pixel space plus
## either a colour, a bitmap (external image -> YTD texture) or a baked
## gradient ramp.

enum Kind { SOLID, BITMAP, GRADIENT }

var kind := Kind.SOLID
var verts := PackedVector2Array()
var uvs := PackedVector2Array()
var color := Color.WHITE
var img_id := 0
var tex_rel := ""
var smooth := true
var repeat := false
## a loaded image (MovieClipLoader img://): drawn on whole pixels (GfxRenderer._snap_image)
var snap := false
var texture: Texture2D = null
var resolved := false

static func from_dict(d: Dictionary) -> GfxDraw:
	var g := GfxDraw.new()
	var v: Array = d["v"]
	g.verts.resize(v.size() / 2)
	for i in g.verts.size():
		g.verts[i] = Vector2(v[i * 2], v[i * 2 + 1])
	match d["k"]:
		"s":
			var c: Array = d["c"]
			g.color = Color8(int(c[0]), int(c[1]), int(c[2]), int(c[3]))
		"b":
			g.kind = Kind.BITMAP
			g.img_id = int(d["img"])
			g.smooth = d.get("sm", true)
			g.repeat = d.get("rp", false)
		"g":
			g.kind = Kind.GRADIENT
			g.tex_rel = d["tex"]
	if d.has("uv"):
		var u: Array = d["uv"]
		g.uvs.resize(u.size() / 2)
		for i in g.uvs.size():
			g.uvs[i] = Vector2(u[i * 2], u[i * 2 + 1])
	return g
