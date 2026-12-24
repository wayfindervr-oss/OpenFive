class_name GfxTextField
extends GfxDisplayObject
## A dynamic text field (DefineEditText): plain or HTML text in runs of
## formats, laid out with the game's fonts (GfxFont glyph meshes).
## Layout follows Flash's documented TextField model: a 2 px gutter, lines of
## ascent + descent (+ format leading), word wrap on spaces, paragraph
## alignment, autoSize resizing the field around its anchor.

const GUTTER := 2.0

var rect := Rect2()             # field box in local space
var runs: Array = []            # [String text or null, GfxTextFmt, image dict or null]
var default_fmt := GfxTextFmt.new()
var html := false
var multiline := false
var word_wrap := false
var auto_size := "none"
## Scaleform extensions (GFx TextField): verticalAlign and textAutoSize
var vertical_align := "none"
var text_auto_size := "none"
var font_scale := 1.0           # textAutoSize factor of the last layout
var password := false
var max_chars := 0
var selectable := true
var border := false
var background := false
var border_color := Color.BLACK
var background_color := Color.WHITE
var variable := ""
var condense_white := false
var scroll := 1
var _layout_dirty := true
var text_width := 0.0
var text_height := 0.0
var line_count := 0
## render cache (local space)
var glyph_batches: Dictionary = {}   # Color -> PackedVector2Array
var images: Array = []               # [Texture2D, Rect2]
var lines: Array = []
## first line's baseline origin in local space (the renderer snaps it to the pixel grid)
var first_baseline := Vector2.ZERO
## every line's baseline (field units, as glyph_batches) and a counter bumped on each layout (the
## renderer's hinted copies of the batches are cached against it)
var line_baselines := PackedFloat32Array()
var layout_serial := 0

func setup_text(p_player: Variant, p_def: GfxMovieDef, c: Dictionary) -> void:
	player = p_player
	def = p_def
	rect = c.get("rect", Rect2())
	html = c.get("html", false)
	multiline = c.get("ml", false)
	word_wrap = c.get("ww", false)
	auto_size = "left" if c.get("as", false) else "none"
	password = c.get("pw", false)
	selectable = not c.get("ns", false)
	border = c.get("bd", false)
	variable = c.get("var", "")
	if c.get("max") != null:
		max_chars = int(c["max"])
	var f := GfxTextFmt.new()
	var col: Array = c.get("c", [0, 0, 0, 255])
	f.color = Color8(int(col[0]), int(col[1]), int(col[2]), int(col[3]))
	f.size = float(c.get("h", 12.0))
	f.align = GfxTextFmt.align_name(int(c.get("al", 0)))
	f.left_margin = float(c.get("lm", 0.0))
	f.right_margin = float(c.get("rm", 0.0))
	f.indent = float(c.get("ind", 0.0))
	f.leading = float(c.get("ld", 0.0))
	if c.get("font") != null:
		var fid := int(c["font"])
		var nm: String = def.id_export.get(fid, "")
		if nm.is_empty() and def.import_by_id.has(fid):
			nm = def.import_by_id[fid][1]
		var fo := def.font_for(fid)
		f.font = nm if not nm.is_empty() else (fo.export_name if fo != null and not fo.export_name.is_empty() else (fo.name if fo else "$Font2"))
		f._font_obj = fo
		f._font_key = f.font
	elif c.get("fc") != null:
		f.font = c["fc"]
	default_fmt = f
	var t: Variant = c.get("txt")
	if t != null:
		if html:
			set_html_text(t)
		else:
			set_text(t)

func _make_as_object() -> AsObject:
	var o := AsClip.new(player.vm.textfield_proto)
	o.target = self
	o.cls = "TextField"
	return o

func local_bounds() -> Rect2:
	_layout()
	return rect

func bind_variable() -> void:
	pass

## TextField._x / _y are the field box's corner in the parent (the matrix origin plus the box's
## offset, DefineEditText bounds xmin / ymin = -2 for authored fields), as the Flash IDE shows a
## field's position. Measured on the references: every field the movies place by script
## (settings row labels at _x 5, values right-aligned from _width, the header's tab labels and
## heading details, the warning title / body at _x 21) sits 2 units right of where the matrix
## origin alone puts it (ui_pause_settings_10, ui_pause_tabs_05).
## (an autoSized field moves its box with its text: laid out first, as Flash reads _x after setting htmlText /
## autoSize; hud_saving sizes its box from saveTF._x)
func get_x() -> float:
	_layout()
	return matrix.origin.x + rect.position.x * Vector2(matrix.x.x, matrix.x.y).length()

func get_y() -> float:
	_layout()
	return matrix.origin.y + rect.position.y * Vector2(matrix.y.x, matrix.y.y).length()

func set_x(v: float) -> void:
	if is_nan(v):
		return
	super.set_x(v - rect.position.x * Vector2(matrix.x.x, matrix.x.y).length())

func set_y(v: float) -> void:
	if is_nan(v):
		return
	super.set_y(v - rect.position.y * Vector2(matrix.y.x, matrix.y.y).length())

## TextField._width / _height resize the field box (text is not scaled), unlike movie clips.
func set_width(v: float) -> void:
	if is_nan(v):
		return
	_layout()
	var sx := Vector2(matrix.x.x, matrix.x.y).length()
	rect.size.x = maxf(v / maxf(sx, 0.0001), 0.0)
	_changed()

func set_height(v: float) -> void:
	if is_nan(v):
		return
	_layout()
	var sy := Vector2(matrix.y.x, matrix.y.y).length()
	rect.size.y = maxf(v / maxf(sy, 0.0001), 0.0)
	_changed()

# ---------------------------------------------------------------------------
# content

func get_text() -> String:
	var s := ""
	for r in runs:
		if r[0] != null:
			s += r[0]
	return s.replace("\n", "\r")

func set_text(t: String) -> void:
	t = t.replace("\r\n", "\n").replace("\r", "\n")
	if max_chars > 0 and t.length() > max_chars:
		t = t.substr(0, max_chars)
	var fmt := default_fmt.copy()
	runs = [[t, fmt, null]] if not t.is_empty() else []
	_changed()

func append_text(t: String) -> void:
	t = t.replace("\r", "\n")
	var fmt: GfxTextFmt = runs[runs.size() - 1][1] if not runs.is_empty() else default_fmt
	runs.append([t, fmt.copy(), null])
	_changed()

func _changed() -> void:
	_layout_dirty = true
	mark_content()

func set_html_text(h: String) -> void:
	runs = GfxHtml.parse(h, default_fmt, condense_white)
	_changed()

func get_html_text() -> String:
	return GfxHtml.generate(runs, default_fmt)

func set_text_format(f: AsObject, vm: Avm1, begin := -1, end := -1) -> void:
	# applies non-null TextFormat properties to [begin, end) (all text by default)
	if begin < 0 and end < 0:
		for r in runs:
			_apply_as_fmt(r[1], f, vm)
		if runs.is_empty():
			_apply_as_fmt(default_fmt, f, vm)
		_changed()
		return
	var total := 0
	for r in runs:
		total += (r[0] as String).length() if r[0] != null else 1
	if end < 0 or end > total:
		end = total
	if begin < 0:
		begin = 0
	if begin == end and end < total:
		end = begin + 1
	var out: Array = []
	var pos := 0
	for r in runs:
		var ln := (r[0] as String).length() if r[0] != null else 1
		var a := pos
		var b := pos + ln
		pos = b
		if b <= begin or a >= end or r[0] == null:
			if r[0] == null and a >= begin and b <= end:
				_apply_as_fmt(r[1], f, vm)
			out.append(r)
			continue
		var s: String = r[0]
		var cut0 := maxi(begin - a, 0)
		var cut1 := mini(end - a, ln)
		if cut0 > 0:
			out.append([s.substr(0, cut0), (r[1] as GfxTextFmt).copy(), null])
		var mid := (r[1] as GfxTextFmt).copy()
		_apply_as_fmt(mid, f, vm)
		out.append([s.substr(cut0, cut1 - cut0), mid, null])
		if cut1 < ln:
			out.append([s.substr(cut1), (r[1] as GfxTextFmt).copy(), null])
	runs = out
	_changed()

static func _apply_as_fmt(fmt: GfxTextFmt, f: AsObject, vm: Avm1) -> void:
	var g := func(k: String) -> Variant:
		var v: Variant = f.get_member(vm, k)
		return null if Avm1.is_null(v) else v
	var v: Variant = g.call("font")
	if v != null:
		fmt.font = vm.to_str(v)
	v = g.call("size")
	if v != null:
		fmt.size = Avm1.to_number(v)
	v = g.call("color")
	if v != null:
		var c := Avm1.to_uint32(v)
		fmt.color = Color8((c >> 16) & 255, (c >> 8) & 255, c & 255, 255)
	v = g.call("bold")
	if v != null:
		fmt.bold = Avm1.to_bool(v)
	v = g.call("italic")
	if v != null:
		fmt.italic = Avm1.to_bool(v)
	v = g.call("underline")
	if v != null:
		fmt.underline = Avm1.to_bool(v)
	v = g.call("align")
	if v != null:
		fmt.align = vm.to_str(v)
	v = g.call("leftMargin")
	if v != null:
		fmt.left_margin = Avm1.to_number(v)
	v = g.call("rightMargin")
	if v != null:
		fmt.right_margin = Avm1.to_number(v)
	v = g.call("indent")
	if v != null:
		fmt.indent = Avm1.to_number(v)
	v = g.call("leading")
	if v != null:
		fmt.leading = Avm1.to_number(v)
	v = g.call("letterSpacing")
	if v != null:
		fmt.letter_spacing = Avm1.to_number(v)
	v = g.call("kerning")
	if v != null:
		fmt.kerning = Avm1.to_bool(v)
	v = g.call("url")
	if v != null:
		fmt.url = vm.to_str(v)

func fmt_to_as(fmt: GfxTextFmt, vm: Avm1) -> AsObject:
	var o: Variant = vm.construct(vm.textformat_ctor, [])
	var obj: AsObject = o
	obj.props["font"] = fmt.font
	obj.props["size"] = fmt.size
	obj.props["color"] = float((int(fmt.color.r8) << 16) | (int(fmt.color.g8) << 8) | int(fmt.color.b8))
	obj.props["bold"] = fmt.bold
	obj.props["italic"] = fmt.italic
	obj.props["underline"] = fmt.underline
	obj.props["align"] = fmt.align
	obj.props["leftMargin"] = fmt.left_margin
	obj.props["rightMargin"] = fmt.right_margin
	obj.props["indent"] = fmt.indent
	obj.props["leading"] = fmt.leading
	obj.props["letterSpacing"] = fmt.letter_spacing
	obj.props["kerning"] = fmt.kerning
	obj.props["url"] = fmt.url
	return obj

func first_fmt() -> GfxTextFmt:
	return runs[0][1] if not runs.is_empty() else default_fmt

# ---------------------------------------------------------------------------
# layout

func text_metrics() -> Vector2:
	_layout()
	return Vector2(text_width, text_height)

func _layout() -> void:
	if not _layout_dirty:
		return
	_layout_dirty = false
	glyph_batches = {}
	images = []
	lines = []
	line_baselines = PackedFloat32Array()
	layout_serial += 1
	# split into paragraphs of items: [kind, ...]
	var paras: Array = [[]]
	for r in runs:
		var fmt: GfxTextFmt = r[1]
		if r[0] == null:
			(paras[paras.size() - 1] as Array).append(["img", fmt, r[2]])
			continue
		var s: String = r[0]
		if password:
			s = "*".repeat(s.length())
		var parts := s.split("\n")
		for pi in parts.size():
			if pi > 0:
				if multiline:
					paras.append([])
				else:
					(paras[paras.size() - 1] as Array).append(["txt", fmt, " "])
					continue
			if not parts[pi].is_empty():
				(paras[paras.size() - 1] as Array).append(["txt", fmt, parts[pi]])
	# word wrap width: the box less the left gutter only. GFx lets a line run into the right
	# gutter: BRIEF's "... will be shown here" (ui_pause_tabs_01) ends 1 px short of the box's
	# right edge in a 530-unit field and stays on one line; less both gutters would wrap "here".
	var avail := rect.size.x - GUTTER
	var y := GUTTER
	var max_w := 0.0
	var all_lines: Array = []
	for para in paras:
		var pfmt: GfxTextFmt = default_fmt
		if not (para as Array).is_empty():
			pfmt = para[0][1]
		elif not runs.is_empty():
			pfmt = runs[runs.size() - 1][1]
		var para_lines := _break_para(para, pfmt, avail)
		for ln in para_lines:
			all_lines.append(ln)
	# vertical placement
	for i in all_lines.size():
		var ln: Dictionary = all_lines[i]
		ln["y"] = y + ln["asc"]
		y += ln["asc"] + ln["desc"] + (ln["lead"] if i < all_lines.size() - 1 else 0.0)
		max_w = maxf(max_w, ln["w"] + ln["lm"] + ln["rm"] + ln["ind"])
	text_width = max_w
	text_height = y - GUTTER
	line_count = all_lines.size()
	# autoSize
	if auto_size != "none":
		var new_h := text_height + 2.0 * GUTTER
		var new_w := rect.size.x
		if not word_wrap:
			new_w = text_width + 2.0 * GUTTER
			match auto_size:
				"center":
					rect.position.x += (rect.size.x - new_w) * 0.5
				"right":
					rect.position.x += rect.size.x - new_w
		# GFx: with verticalAlign the resize keeps the text's vertical anchor (the pause menu's
		# settings rows: UIText.setSizedText sets verticalAlign "center" then autoSize on the
		# value field, and the references show value and label on one baseline)
		match vertical_align:
			"center":
				rect.position.y += (rect.size.y - new_h) * 0.5
			"bottom":
				rect.position.y += rect.size.y - new_h
		rect.size = Vector2(new_w, new_h)
	# horizontal placement + geometry
	var inner_w := rect.size.x - 2.0 * GUTTER
	var inner_h := rect.size.y - 2.0 * GUTTER
	# textAutoSize: the laid-out text is scaled about the field's inner origin
	var k := 1.0
	# Round 10: a left-aligned line shrunk to the width starts one gutter further in and fits the box
	# less three gutters (the Advanced Graphics warning, html, left: ink 820..1346 on
	# ui_pause_settings_11, k 0.988 for its 388.4-unit line in a 390-unit field; the plain inner width
	# gave 817.6..1346.9). Centred shrunk lines (the instructional Esc / Tab key labels) keep the inner
	# width and stay on the game's pixels.
	var shrink_dx := 0.0
	if text_auto_size == "shrink" or text_auto_size == "fit":
		var fit_w := inner_w
		if text_auto_size == "shrink" and text_width > inner_w and not all_lines.is_empty() \
				and str(all_lines[0]["align"]) == "left":
			fit_w = inner_w - GUTTER
			shrink_dx = GUTTER
		var kw := fit_w / text_width if text_width > 0.0 else 1.0
		# GFx fits the height too, single-line fields included: the Gamepad page's callouts
		# (UIText.setSizedText at size 15 in 19.25-unit boxes) show at ~12.7 on
		# ui_pause_settings_04, i.e. shrunk to the box's inner height
		var kh := inner_h / text_height if text_height > 0.0 else INF
		k = minf(kw, kh)
		if text_auto_size == "shrink":
			k = minf(k, 1.0)
		if k <= 0.0 or is_inf(k):
			k = 1.0
		if k != kw:
			shrink_dx = 0.0
	font_scale = k
	# verticalAlign: offset of the whole text block inside the field
	var vy := 0.0
	# GFx centres the text block without the last line's leading. (Round 4 included it: with the
	# old ceil(y) + 0.72 baseline snap that put the tab labels on the references; round 7 measured
	# the snap on every text line of the unsharpened references, and only this centring with the
	# floor(y + 0.6) baseline puts the vertically centred rows, tabs and callouts and the
	# top-aligned header, title and instructional labels on the game's rows together.)
	var vh := text_height
	match vertical_align:
		"center":
			vy = (inner_h - vh * k) * 0.5
		"bottom":
			vy = inner_h - vh * k
	var org := rect.position + Vector2(GUTTER, GUTTER)
	var first := true
	for ln in all_lines:
		var free: float = inner_w - (ln["w"] + ln["lm"] + ln["rm"] + ln["ind"]) * k
		var x0: float = rect.position.x + GUTTER + shrink_dx + (ln["lm"] + ln["ind"]) * k
		match ln["align"]:
			"right":
				x0 += free
			"center":
				x0 += free * 0.5
		var by: float = org.y + (ln["y"] - GUTTER) * k + vy
		line_baselines.append(by)
		if first:
			first_baseline = Vector2(x0, by)
			first = false
		for it in ln["items"]:
			var item: Array = it
			if item[0] == "g":
				var fmt: GfxTextFmt = item[2]
				var font := fmt.font_obj()
				if font == null:
					continue
				var g: Variant = font.glyphs.get(int(item[3]))
				if g == null:
					continue
				var tris: PackedVector2Array = g[1]
				if tris.is_empty():
					continue
				var s := fmt.size / font.em * k
				var xf := Transform2D(Vector2(s, 0), Vector2(-s * 0.2 if fmt.italic and not font.italic else 0.0, s), Vector2(x0 + item[1] * k, by))
				var batch: PackedVector2Array = glyph_batches.get(fmt.color, PackedVector2Array())
				batch.append_array(xf * tris)
				if fmt.bold and not font.bold:
					var xf2 := xf
					xf2.origin.x += maxf(fmt.size * k / 24.0, 0.5)
					batch.append_array(xf2 * tris)
				glyph_batches[fmt.color] = batch
			elif item[0] == "i":
				var d: Dictionary = item[2]
				var r2 := Rect2(x0 + item[1] * k, by - (d["h"] - d.get("vspace", 0.0)) * k, d["w"] * k, d["h"] * k)
				images.append([d.get("tex"), r2, item[3]])
	lines = all_lines

## Breaks one paragraph into lines: [{items, w, asc, desc, lead, align, lm, rm, ind}]
func _break_para(para: Array, pfmt: GfxTextFmt, avail: float) -> Array:
	var out: Array = []
	# words: sequences of glyph items with their widths; spaces are break points
	var items: Array = []   # [kind, width, fmt, code-or-img, is_space]
	for seg in para:
		var fmt: GfxTextFmt = seg[1]
		if seg[0] == "img":
			var d: Dictionary = seg[2]
			var tex: Texture2D = player.image_texture(def, d.get("src", "")) if player else null
			d["tex"] = tex
			items.append(["i", float(d["w"]) + 2.0 * float(d.get("hspace", 0.0)), fmt, d, false])
			continue
		var font := fmt.font_obj()
		if font == null:
			continue
		var sc := fmt.size / font.em
		var s: String = seg[2]
		var prev := -1
		for ci in s.length():
			var code := s.unicode_at(ci)
			if code == 9:
				code = 32
			var adv := font.advance(code) * sc + fmt.letter_spacing
			if prev >= 0 and fmt.kerning and font.kerning.size() > 0:
				items[items.size() - 1][1] += font.kern(prev, code) * sc
			items.append(["g", adv, fmt, code, code == 32])
			prev = code
	var lm := pfmt.left_margin
	var rm := pfmt.right_margin
	var ind := pfmt.indent
	var width_limit := avail - lm - rm
	var line: Array = []
	var line_w := 0.0
	var last_space := -1
	var i := 0
	var first_line := true
	while i < items.size():
		var it: Array = items[i]
		var lim := width_limit - (ind if first_line else 0.0)
		if word_wrap:
			if not it[4] and line_w + it[1] > lim and not line.is_empty():
				# break at the last space, else before this item
				if last_space >= 0:
					var rest := line.slice(last_space + 1)
					line = line.slice(0, last_space)
					out.append(_make_line(line, pfmt, first_line))
					first_line = false
					line = rest
					line_w = 0.0
					for r in line:
						line_w += r[1]
					last_space = -1
				else:
					out.append(_make_line(line, pfmt, first_line))
					first_line = false
					line = []
					line_w = 0.0
					last_space = -1
				continue
		if it[4]:
			last_space = line.size()
		line.append(it)
		line_w += it[1]
		i += 1
	out.append(_make_line(line, pfmt, first_line))
	return out

func _make_line(items: Array, pfmt: GfxTextFmt, first: bool) -> Dictionary:
	# trailing spaces do not count towards the line width
	var n := items.size()
	while n > 0 and items[n - 1][4]:
		n -= 1
	var asc := 0.0
	var desc := 0.0
	var lead := pfmt.leading
	var placed: Array = []
	var x := 0.0
	var w := 0.0
	for k in items.size():
		var it: Array = items[k]
		var fmt: GfxTextFmt = it[2]
		var font := fmt.font_obj()
		if font != null:
			asc = maxf(asc, font.ascent * fmt.size / font.em)
			desc = maxf(desc, font.descent * fmt.size / font.em)
		lead = maxf(lead, fmt.leading)
		if it[0] == "g":
			if not it[4]:
				placed.append(["g", x, fmt, it[3]])
		else:
			var d: Dictionary = it[3]
			asc = maxf(asc, float(d["h"]) - float(d.get("vspace", 0.0)))
			placed.append(["i", x + float(d.get("hspace", 0.0)), d, fmt])
		x += it[1]
		if k < n:
			w = x
	if items.is_empty():
		var font := pfmt.font_obj()
		if font != null:
			asc = font.ascent * pfmt.size / font.em
			desc = font.descent * pfmt.size / font.em
	return {"items": placed, "w": w, "asc": asc, "desc": desc, "lead": lead, "align": pfmt.align,
		"lm": pfmt.left_margin, "rm": pfmt.right_margin, "ind": pfmt.indent if first else 0.0}
