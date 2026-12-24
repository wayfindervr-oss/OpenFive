class_name ScriptDrawStage
extends Node2D
## The 1280 x 720 stage ScriptDrawLayer shows: one script frame's commands (ScriptDraw) in the order the scripts gave
## them (SET_SCRIPT_GFX_DRAW_ORDER first), in the game's normalised screen coordinates.

const STAGE := Vector2(1280, 720)
## text size: the em in stage pixels per SET_TEXT_SCALE unit. INFERRED from the Ammu-Nation round's fit (14 px rows
## at the shop menus' usual scale 0.35 on this stage: 40 px per unit)
const EM_PX_PER_SCALE := 40.0
## SET_TEXT_FONT ids -> the font library's names (the natives' public docs: 0 Chalet London, 1 House Script,
## 2 monospace, 4 Chalet Comprime Cologne, 7 Pricedown)
const FONTS := {0: "$Font2", 1: "$Font5", 2: "$FixedWidthNumbers", 4: "$Font2_cond", 7: "$gtaCash"}

var host: Node
var cmds: Array = []

func _font(id: int) -> GfxFont:
	return font_of(id)

static var _font_cache := {}

## the font library's font for a SET_TEXT_FONT id (null without the exported fonts)
static func font_of(id: int) -> GfxFont:
	if not _font_cache.has(id):
		_font_cache[id] = GfxLibrary.font(FONTS.get(id, "$Font2"))
	return _font_cache[id]

static func aligned(x: float, y: float, al: Vector2) -> Vector2:
	if al.x == -1.0:
		x += ScriptDraw.ALIGN_SAFE
	elif al.x == 1.0:
		x -= ScriptDraw.ALIGN_SAFE
	if al.y == -1.0:
		y += ScriptDraw.ALIGN_SAFE
	elif al.y == 1.0:
		y -= ScriptDraw.ALIGN_SAFE
	return Vector2(x, y)

func _draw() -> void:
	var order: Array = []
	for i in cmds.size():
		order.append([int((cmds[i] as Dictionary).get("o", 0)), i])
	order.sort()
	for oi in order:
		var c: Dictionary = cmds[oi[1]]
		match str(c.get("k", "")):
			"rect":
				var p := aligned(float(c["x"]), float(c["y"]), c.get("al", Vector2.ZERO)) * STAGE
				var sz := Vector2(float(c["w"]), float(c["h"])) * STAGE
				draw_rect(Rect2(p - sz * 0.5, sz), c["c"])
			"sprite":
				var tex := GfxLibrary.texture(str(c["dict"]), str(c["tex"]))
				if tex == null:
					continue
				var p := aligned(float(c["x"]), float(c["y"]), c.get("al", Vector2.ZERO)) * STAGE
				var sz := Vector2(float(c["w"]), float(c["h"])) * STAGE
				draw_set_transform(p, deg_to_rad(float(c.get("rot", 0.0))), Vector2.ONE)
				draw_texture_rect(tex, Rect2(-sz * 0.5, sz), false, c["c"])
				draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
			"text":
				_text(c)

func text_of(c: Dictionary) -> String:
	return compose_text(host, c)

## A text command's text (label + components) from the game's text tables, the host's loaded blocks included.
static func compose_text(h: Object, c: Dictionary) -> String:
	var tables := PackedStringArray(["global"])
	if h != null and h.get("conversation") != null:
		var tb: Dictionary = h.conversation.text_blocks
		for slot in tb:
			tables.push_back(String(tb[slot]))
	var s := GfxText.compose(str(c.get("label", "")), c.get("parts", []), tables)
	s = GfxText.strip_buttons(s)
	# colour / format tokens (~s~, ~h~, ~r~ ...) are not drawn; ~n~ breaks the line
	var out := ""
	var i := 0
	while i < s.length():
		if s[i] == "~":
			var j := s.find("~", i + 1)
			if j > i and j - i <= 4:
				if s.substr(i + 1, j - i - 1) == "n":
					out += "\n"
				i = j + 1
				continue
		out += s[i]
		i += 1
	return out

func _text(c: Dictionary) -> void:
	var f := _font(int(c.get("font", 0)))
	if f == null:
		return
	var s := text_of(c)
	if s.is_empty():
		return
	var k := font_k(f, float(c.get("scale", 1.0)))
	var p := aligned(float(c["x"]), float(c["y"]), c.get("al", Vector2.ZERO)) * STAGE
	var wrap: Array = c.get("wrap", [0.0, 1.0])
	var just := int(c.get("just", 1))
	var col: Color = c.get("c", Color(1, 1, 1, 1))
	var line_h := line_height(f, k)
	var y := p.y + (f.ascent * k if f.ascent > 0.0 else k * f.em)
	for line in wrap_lines(f, s, k, avail_px(p.x, wrap, just)):
		var w := text_width_px(f, line, k)
		var x := p.x
		if just == 0:
			x = p.x - w * 0.5
		elif just == 2:
			x = float(wrap[1]) * STAGE.x - w
		_glyphs(f, line, Vector2(x, y), k, col)
		y += line_h

# -- text metrics (the drawing and the scripts' measuring natives share them) ----------------------------------------

## stage pixels per font unit at a SET_TEXT_SCALE
static func font_k(f: GfxFont, scale: float) -> float:
	return scale * EM_PX_PER_SCALE / f.em

static func line_height(f: GfxFont, k: float) -> float:
	return (f.ascent + f.descent + f.leading) * k if f.ascent > 0.0 else k * f.em * 1.2

static func text_width_px(f: GfxFont, line: String, k: float) -> float:
	var w := 0.0
	for ch in line:
		w += f.advance(ch.unicode_at(0)) * k
	return w

## The width a line may take (stage px) under SET_TEXT_WRAP (start, end): left-justified text from its x to the end,
## centred and right-justified text the whole wrap span.
static func avail_px(x_px: float, wrap: Array, just: int) -> float:
	var a := float(wrap[0]) * STAGE.x
	var b := float(wrap[1]) * STAGE.x
	if just == 1:
		a = maxf(a, x_px)
	return maxf(b - a, 1.0)

## The text broken into lines: ~n~ breaks, then words wrapped at `avail` stage pixels (a word longer than the line
## stands on its own).
static func wrap_lines(f: GfxFont, s: String, k: float, avail: float) -> PackedStringArray:
	var out := PackedStringArray()
	for para in s.split("\n"):
		var cur := ""
		for word in para.split(" "):
			var cand := word if cur == "" else cur + " " + word
			if cur != "" and text_width_px(f, cand, k) > avail:
				out.push_back(cur)
				cur = word
			else:
				cur = cand
		out.push_back(cur)
	return out

func _glyphs(f: GfxFont, s: String, at: Vector2, k: float, col: Color) -> void:
	var pts := PackedVector2Array()
	var x := at.x
	for ch in s:
		var code := ch.unicode_at(0)
		if f.glyphs.has(code):
			for v in (f.glyphs[code][1] as PackedVector2Array):
				pts.append(Vector2(x + v.x * k, at.y + v.y * k))
		x += f.advance(code) * k
	if pts.size() < 3:
		return
	var cols := PackedColorArray()
	cols.resize(pts.size())
	cols.fill(col)
	var idx := PackedInt32Array()
	idx.resize(pts.size())
	for i in pts.size():
		idx[i] = i
	RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), idx, pts, cols)
