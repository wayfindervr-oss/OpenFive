class_name WorldMenuView
extends Node2D
## The optional World menu's drawing (scripts/world_menu/world_menu.gd), on the game's screen stage (1280 x 720).
## Not in GTA V: an OPTIONAL MODE (user-approved 2026-10-26). It is drawn in the style the game's own script menus
## have (the Ammu-Nation menu's layout, FITTED on the bar capture combat2_shop_pillbox: the same values as
## AmmuNation.X0 / W / ROW_H ..., copied so the two menus do not depend on each other): the banner is the game's CommonMenu interaction_bgd sprite with the title in its script-menu font
## ($Font5, SignPainter), the subtitle bar with the page title and the "n / m" counter, the rows in $Font2 (Chalet)
## with the selected row's grey gradient, list rows between CommonMenu arrowleft / arrowright, toggles as
## CommonMenu shop_box_tick / shop_box_blank, the up-and-down arrows under a long page, and the description box.

## the script menu layout (stage px; AmmuNation's FITTED values)
const X0 := 19.6
const Y0 := 10.9
const W := 288.0
const BANNER_H := 71.3
const ROW_H := 25.0
const MAX_ROWS := 10
const TEXT_PX := 14.0
const BG := Color(0, 0, 0, 0.63)
const TITLE_PX := 34.0           ## the banner title (INFERRED size: the game's script banners)
const DISABLED := Color(0.6, 0.6, 0.6, 1.0)

var menu  # WorldMenu
var _font: GfxFont
var _title_font: GfxFont

func _ready() -> void:
	_font = GfxLibrary.font("$Font2")
	_title_font = GfxLibrary.font("$Font5")
	if _title_font == null:
		_title_font = _font

static func tex(name: String) -> Texture2D:
	var t := GfxLibrary.texture("commonmenu", name)
	if t == null:
		# (the weapons pack holds a copy of CommonMenu for Ammu-Nation)
		var p := "res://gamedata/weapons/tex/commonmenu/%s.png" % name
		if FileAccess.file_exists(p):
			var img := Image.new()
			if img.load_png_from_buffer(FileAccess.get_file_as_bytes(p)) == OK:
				t = ImageTexture.create_from_image(img)
	return t

func _draw() -> void:
	if menu == null or not menu.open or menu.stack.is_empty():
		return
	var pg: Dictionary = menu.stack[-1]
	var RH := ROW_H
	var y := Y0
	var banner := tex("interaction_bgd")
	if banner != null:
		draw_texture_rect(banner, Rect2(X0, y, W, BANNER_H), false)
	else:
		draw_rect(Rect2(X0, y, W, BANNER_H), Color(0.1, 0.1, 0.1, 0.9))
	_text(_title_font, TITLE_PX, Vector2(X0 + W * 0.5, y + BANNER_H * 0.66), str(menu.title()), Color(1, 1, 1), 1)
	y += BANNER_H
	var rows: Array = pg["rows"]
	draw_rect(Rect2(X0, y, W, RH), Color(0, 0, 0, 1))
	_text(_font, TEXT_PX, Vector2(X0 + 7, y + RH * 0.72), str(pg["title"]).to_upper(), Color(1, 1, 1), 0)
	if rows.size() > 1:
		_text(_font, TEXT_PX, Vector2(X0 + W - 8, y + RH * 0.72), "%d / %d" % [int(pg["sel"]) + 1, rows.size()], Color(1, 1, 1), 2)
	y += RH
	var top := int(pg["top"])
	for i in range(top, mini(rows.size(), top + MAX_ROWS)):
		var r: Dictionary = rows[i]
		var sel := i == int(pg["sel"])
		if sel:
			var c0 := Color8(240, 240, 240)
			var c1 := Color8(173, 173, 172)
			draw_polygon(PackedVector2Array([Vector2(X0, y), Vector2(X0 + W, y), Vector2(X0 + W, y + RH), Vector2(X0, y + RH)]),
				PackedColorArray([c0, c1, c1, c0]))
		else:
			draw_rect(Rect2(X0, y, W, RH), BG)
		var on_row := bool(r.get("enabled", true))
		var col := (Color(0, 0, 0) if sel else Color(1, 1, 1)) if on_row else DISABLED
		_text(_font, TEXT_PX, Vector2(X0 + 7, y + RH * 0.72), str(r["label"]), col, 0, W * 0.55)
		match str(r.get("kind", "button")):
			"toggle":
				var box := tex(("shop_box_tickb" if sel else "shop_box_tick") if bool(r.get("on", false)) else ("shop_box_blankb" if sel else "shop_box_blank"))
				if box != null:
					var s := 32.0
					draw_texture_rect(box, Rect2(X0 + W - 2.8 - s, y + (RH - s) * 0.5, s, s), false)
			"list":
				var vals: Array = r.get("values", [])
				var v := str(vals[int(r.get("index", 0))]) if not vals.is_empty() else ""
				var right := X0 + W - 8.0
				if sel:
					# the selected list row: its value between the CommonMenu arrows
					var aw := 16.0
					var ar := tex("arrowright")
					if ar != null:
						draw_texture_rect(ar, Rect2(right - aw, y + (RH - aw) * 0.5, aw, aw), false, col)
					right -= aw + 2.0
					_text(_font, TEXT_PX, Vector2(right, y + RH * 0.72), v, col, 2)
					var al := tex("arrowleft")
					if al != null:
						draw_texture_rect(al, Rect2(right - _width(_font, TEXT_PX, v) - aw - 2.0, y + (RH - aw) * 0.5, aw, aw), false, col)
				else:
					_text(_font, TEXT_PX, Vector2(right, y + RH * 0.72), v, col, 2)
			_:
				if str(r.get("right", "")) != "":
					_text(_font, TEXT_PX, Vector2(X0 + W - 8, y + RH * 0.72), str(r["right"]), col, 2)
		y += RH
	if rows.size() > MAX_ROWS:
		draw_rect(Rect2(X0, y, W, RH), BG)
		var arr := tex("shop_arrows_upanddown")
		if arr != null:
			draw_texture_rect(arr, Rect2(X0 + W * 0.5 - RH * 0.5, y, RH, RH), false)
		y += RH
	var desc := str(menu.message)
	if desc == "" and not rows.is_empty():
		desc = str((rows[int(pg["sel"])] as Dictionary).get("desc", ""))
	if desc != "":
		y += 3.0
		var lines := _wrap(desc, W - 16)
		var lh := TEXT_PX * 1.08
		var hh := lh * lines.size() + 12.0
		draw_rect(Rect2(X0, y, W, hh), BG)
		for i in lines.size():
			_text(_font, TEXT_PX, Vector2(X0 + 7, y + 6.0 + lh * (i + 0.8)), lines[i], Color(1, 1, 1), 0)

func _width(f: GfxFont, px: float, s: String) -> float:
	var w := 0.0
	if f != null:
		for ch in s:
			w += f.advance(ch.unicode_at(0)) * px / f.em
	return w

func _wrap(s: String, max_w: float) -> PackedStringArray:
	var out := PackedStringArray()
	var cur := ""
	for word in s.split(" ", false):
		var cand := word if cur == "" else cur + " " + word
		if cur != "" and _width(_font, TEXT_PX, cand) > max_w:
			out.append(cur)
			cur = word
		else:
			cur = cand
	if cur != "":
		out.append(cur)
	return out

## Text in a game font at `px`; align 0 left, 1 centred, 2 right (x is the right edge). Cut at `max_w`.
func _text(f: GfxFont, px: float, pos: Vector2, s: String, col: Color, align: int, max_w := 1e9) -> void:
	if f == null or s.is_empty():
		return
	var k := px / f.em
	var w := _width(f, px, s)
	var x := pos.x - (w if align == 2 else (w * 0.5 if align == 1 else 0.0))
	var x0 := x
	var pts := PackedVector2Array()
	for ch in s:
		var c := ch.unicode_at(0)
		if x - x0 > max_w:
			break
		if f.glyphs.has(c):
			for v in (f.glyphs[c][1] as PackedVector2Array):
				pts.append(Vector2(x + v.x * k, pos.y + v.y * k))
		x += f.advance(c) * k
	if pts.size() >= 3:
		var cols := PackedColorArray()
		cols.resize(pts.size())
		cols.fill(col)
		var idx := PackedInt32Array()
		idx.resize(pts.size())
		for i in pts.size():
			idx[i] = i
		RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), idx, pts, cols)
