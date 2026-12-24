class_name GfxGraphics
extends RefCounted
## The AS2 MovieClip drawing API (clear, lineStyle, beginFill,
## beginBitmapFill, beginGradientFill, moveTo, lineTo, curveTo, endFill)
## recorded into GfxDraw lists (tessellated with GfxTess).

var draws: Array = []
var _fill: Variant = null       # null or Dictionary
var _fill_segs := PackedFloat64Array()
var _line_w := -1.0
var _line_col := Color.BLACK
var _line_pts := PackedVector2Array()
var _pen := Vector2.ZERO
var _start := Vector2.ZERO
var _bounds := Rect2()
var _has_bounds := false

func clear() -> void:
	draws.clear()
	_fill = null
	_fill_segs = PackedFloat64Array()
	_line_w = -1.0
	_line_pts = PackedVector2Array()
	_has_bounds = false
	_bounds = Rect2()

func bounds() -> Rect2:
	return _bounds

func _grow(p: Vector2) -> void:
	if not _has_bounds:
		_bounds = Rect2(p, Vector2.ZERO)
		_has_bounds = true
	else:
		_bounds = _bounds.expand(p)

func line_style(w: float, col: Color) -> void:
	_flush_line()
	_line_w = w
	_line_col = col

func no_line() -> void:
	_flush_line()
	_line_w = -1.0

func begin_fill(f: Dictionary) -> void:
	end_fill()
	_fill = f
	_start = _pen

func move_to(p: Vector2) -> void:
	_close_fill_contour()
	_flush_line()
	_pen = p
	_start = p
	_grow(p)

func line_to(p: Vector2) -> void:
	if _fill != null:
		_fill_segs.append_array(PackedFloat64Array([_pen.x, _pen.y, p.x, p.y]))
	if _line_w >= 0.0:
		if _line_pts.is_empty():
			_line_pts.append(_pen)
		_line_pts.append(p)
	_pen = p
	_grow(p)

func curve_to(c: Vector2, p: Vector2) -> void:
	for q in GfxTess.flatten_quad(_pen, c, p):
		line_to(q)
	_grow(c)

func _close_fill_contour() -> void:
	if _fill != null and _pen != _start:
		_fill_segs.append_array(PackedFloat64Array([_pen.x, _pen.y, _start.x, _start.y]))

func end_fill() -> void:
	if _fill == null:
		return
	_close_fill_contour()
	var tris := GfxTess.triangulate(_fill_segs, true)
	if not tris.is_empty():
		var d := GfxDraw.new()
		d.verts = tris
		var f: Dictionary = _fill
		match f.get("k", "s"):
			"s":
				d.color = f["c"]
			"b":
				d.kind = GfxDraw.Kind.BITMAP
				d.texture = f.get("tex")
				d.resolved = true
				d.repeat = f.get("rp", true)
				d.smooth = f.get("sm", false)
				var inv: Transform2D = (f.get("m", Transform2D.IDENTITY) as Transform2D).affine_inverse()
				var sz: Vector2 = f.get("size", Vector2.ONE)
				d.uvs.resize(tris.size())
				for i in tris.size():
					d.uvs[i] = (inv * tris[i]) / sz
			"g":
				d.kind = GfxDraw.Kind.GRADIENT
				d.texture = f.get("tex")
				d.resolved = true
				var inv2: Transform2D = (f.get("m", Transform2D.IDENTITY) as Transform2D).affine_inverse()
				d.uvs.resize(tris.size())
				for i in tris.size():
					d.uvs[i] = inv2 * tris[i] / 1638.4 + Vector2(0.5, 0.5)
		draws.append(d)
	_fill = null
	_fill_segs = PackedFloat64Array()

func _flush_line() -> void:
	if _line_w >= 0.0 and _line_pts.size() > 1:
		var closed := _line_pts[0] == _line_pts[_line_pts.size() - 1]
		var tris := GfxTess.stroke(_line_pts, _line_w, closed)
		if not tris.is_empty():
			var d := GfxDraw.new()
			d.verts = tris
			d.color = _line_col
			draws.append(d)
	_line_pts = PackedVector2Array()

func finish() -> void:
	end_fill()
	_flush_line()

static func gradient_texture(kind: String, colors: Array, ratios: Array) -> Texture2D:
	var n := 256
	var radial := kind == "radial"
	var ramp: Array = []
	for i in n:
		var t := i * 255.0 / (n - 1)
		var c: Color = colors[0]
		if t >= ratios[ratios.size() - 1]:
			c = colors[colors.size() - 1]
		else:
			for k in range(ratios.size() - 1):
				if t >= ratios[k] and t <= ratios[k + 1]:
					var f: float = 0.0 if ratios[k + 1] == ratios[k] else (t - ratios[k]) / (ratios[k + 1] - ratios[k])
					c = (colors[k] as Color).lerp(colors[k + 1], f)
					break
		ramp.append(c)
	var img: Image
	if radial:
		var N := 64
		img = Image.create(N, N, false, Image.FORMAT_RGBA8)
		for y in N:
			for x in N:
				var g := Vector2((x + 0.5) / N * 2.0 - 1.0, (y + 0.5) / N * 2.0 - 1.0).length()
				img.set_pixel(x, y, ramp[clampi(int(g * 255.0), 0, 255)])
	else:
		img = Image.create(n, 1, false, Image.FORMAT_RGBA8)
		for x in n:
			img.set_pixel(x, 0, ramp[x])
	return ImageTexture.create_from_image(img)
