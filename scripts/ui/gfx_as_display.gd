class_name GfxAsDisplay
extends RefCounted
## MovieClip, TextField and BitmapData classes for the VM (methods from
## Adobe's public ActionScript 2.0 Language Reference).

static func _clip(t: Variant) -> GfxSprite:
	if t is AsObject:
		var d: Variant = (t as AsObject).display()
		if d is GfxSprite:
			return d
	return null

static func _tf(t: Variant) -> GfxTextField:
	if t is AsObject:
		var d: Variant = (t as AsObject).display()
		if d is GfxTextField:
			return d
	return null

static func _disp(t: Variant) -> GfxDisplayObject:
	if t is AsObject:
		var d: Variant = (t as AsObject).display()
		if d is GfxDisplayObject:
			return d
	return null

static func _num(a: Array, i: int, def := 0.0) -> float:
	if i >= a.size() or a[i] == null:
		return def
	var n := Avm1.to_number(a[i])
	return def if is_nan(n) else n

static func _rgb_alpha(a: Array, i_rgb: int, i_alpha: int) -> Color:
	var c := Avm1.to_uint32(a[i_rgb]) if i_rgb < a.size() and a[i_rgb] != null else 0
	var al := _num(a, i_alpha, 100.0) / 100.0
	return Color8((c >> 16) & 255, (c >> 8) & 255, c & 255, int(clampf(al, 0.0, 1.0) * 255.0))

static func install(vm: Avm1, G: AsObject) -> void:
	var mc := AsGlobals.make_class(vm, "MovieClip", func(_v: Avm1, _t: Variant, _a: Array) -> Variant:
		return null)
	G.props["MovieClip"] = mc
	vm.movieclip_proto = mc.props["prototype"]
	var p := vm.movieclip_proto
	AsGlobals.defn(vm, p, "attachMovie", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var c := _clip(t)
		if c == null or a.size() < 3:
			return null
		var s := c.attach_movie(v.to_str(a[0]), v.to_str(a[1]), int(_num(a, 2)) + GfxDisplayObject.DEPTH_OFFSET, a[3] if a.size() > 3 else null)
		return s.as_object() if s != null else null)
	AsGlobals.defn(vm, p, "createEmptyMovieClip", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var c := _clip(t)
		if c == null or a.size() < 2:
			return null
		return c.create_empty(v.to_str(a[0]), int(_num(a, 1)) + GfxDisplayObject.DEPTH_OFFSET).as_object())
	AsGlobals.defn(vm, p, "createTextField", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var c := _clip(t)
		if c == null or a.size() < 6:
			return null
		var tf := GfxTextField.new()
		tf.player = c.player
		tf.def = c.def
		tf.rect = Rect2(0, 0, _num(a, 4), _num(a, 5))
		tf.name = v.to_str(a[0])
		tf.default_fmt.font = "$Font2"
		tf.default_fmt.size = 12.0
		c.add_child_at(tf, int(_num(a, 1)) + GfxDisplayObject.DEPTH_OFFSET)
		tf.matrix.origin = Vector2(_num(a, 2), _num(a, 3))
		return tf.as_object())
	AsGlobals.defn(vm, p, "duplicateMovieClip", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var c := _clip(t)
		if c == null or a.size() < 2:
			return null
		var d := c.duplicate_clip(v.to_str(a[0]), int(_num(a, 1)))
		return d.as_object() if d != null else null)
	AsGlobals.defn(vm, p, "removeMovieClip", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var c := _clip(t)
		if c != null:
			c.remove_clip()
		return null)
	AsGlobals.defn(vm, p, "unloadMovie", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var c := _clip(t)
		if c != null:
			c.unload_content()
		return null)
	AsGlobals.defn(vm, p, "loadMovie", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var c := _clip(t)
		if c != null and v.host != null:
			v.host.load_clip(v.to_str(AsGlobals.arg(a, 0)), c, null)
		return null)
	AsGlobals.defn(vm, p, "getNextHighestDepth", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var c := _clip(t)
		return float(c.next_highest_depth() - GfxDisplayObject.DEPTH_OFFSET) if c != null else 0.0)
	AsGlobals.defn(vm, p, "getInstanceAtDepth", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var c := _clip(t)
		if c == null:
			return null
		var o := c.child_at(int(_num(a, 0)) + GfxDisplayObject.DEPTH_OFFSET)
		return o.as_object() if o != null else null)
	AsGlobals.defn(vm, p, "getDepth", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var d := _disp(t)
		return float(d.depth - GfxDisplayObject.DEPTH_OFFSET) if d != null else 0.0)
	AsGlobals.defn(vm, p, "swapDepths", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var c := _clip(t)
		if c != null and a.size() > 0:
			var tg: Variant = a[0]
			if tg is AsObject and (tg as AsObject).display() != null:
				c.swap_depths((tg as AsObject).display())
			else:
				c.swap_depths(tg)
		return null)
	AsGlobals.defn(vm, p, "gotoAndPlay", func(v: Avm1, t: Variant, a: Array) -> Variant:
		_goto(v, _clip(t), AsGlobals.arg(a, 0), true)
		return null)
	AsGlobals.defn(vm, p, "gotoAndStop", func(v: Avm1, t: Variant, a: Array) -> Variant:
		_goto(v, _clip(t), AsGlobals.arg(a, 0), false)
		return null)
	AsGlobals.defn(vm, p, "play", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var c := _clip(t)
		if c != null:
			c.play()
		return null)
	AsGlobals.defn(vm, p, "stop", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var c := _clip(t)
		if c != null:
			c.stop()
		return null)
	AsGlobals.defn(vm, p, "nextFrame", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var c := _clip(t)
		if c != null:
			c.next_frame()
		return null)
	AsGlobals.defn(vm, p, "prevFrame", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var c := _clip(t)
		if c != null:
			c.prev_frame()
		return null)
	AsGlobals.defn(vm, p, "getBounds", func(v: Avm1, t: Variant, a: Array) -> Variant:
		return _bounds_obj(v, _disp(t), AsGlobals.arg(a, 0)))
	AsGlobals.defn(vm, p, "getRect", func(v: Avm1, t: Variant, a: Array) -> Variant:
		return _bounds_obj(v, _disp(t), AsGlobals.arg(a, 0)))
	AsGlobals.defn(vm, p, "localToGlobal", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var d := _disp(t)
		var pt: Variant = AsGlobals.arg(a, 0)
		if d != null and pt is AsObject:
			var q := d.world_matrix() * Vector2(Avm1.to_number(v.get_member(pt, "x")), Avm1.to_number(v.get_member(pt, "y")))
			v.set_member(pt, "x", q.x)
			v.set_member(pt, "y", q.y)
		return null)
	AsGlobals.defn(vm, p, "globalToLocal", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var d := _disp(t)
		var pt: Variant = AsGlobals.arg(a, 0)
		if d != null and pt is AsObject:
			var q := d.world_matrix().affine_inverse() * Vector2(Avm1.to_number(v.get_member(pt, "x")), Avm1.to_number(v.get_member(pt, "y")))
			v.set_member(pt, "x", q.x)
			v.set_member(pt, "y", q.y)
		return null)
	AsGlobals.defn(vm, p, "hitTest", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var d := _disp(t)
		if d == null:
			return false
		var wb := d.bounds_in(d.parent.world_matrix() if d.parent != null else Transform2D.IDENTITY)
		if a.size() >= 2 and (typeof(a[0]) == TYPE_FLOAT or typeof(a[0]) == TYPE_INT):
			return wb.has_point(Vector2(_num(a, 0), _num(a, 1)))
		var o := _disp(AsGlobals.arg(a, 0))
		if o == null:
			return false
		return wb.intersects(o.bounds_in(o.parent.world_matrix() if o.parent != null else Transform2D.IDENTITY)))
	AsGlobals.defn(vm, p, "setMask", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var d := _disp(t)
		if d == null:
			return null
		if d.mask_clip != null:
			d.mask_clip.is_mask_of = null
		var m := _disp(AsGlobals.arg(a, 0))
		d.mask_clip = m
		if m != null:
			m.is_mask_of = d
			if d.player is GfxPlayer:
				(d.player as GfxPlayer).note_mask(m)
		if d.player != null:
			d.player.dirty = true   # (an old mask may show again anywhere: perf round 72 (8))
		return null)
	AsGlobals.defn(vm, p, "getBytesLoaded", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return 1.0)
	AsGlobals.defn(vm, p, "getBytesTotal", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return 1.0)
	AsGlobals.defn(vm, p, "getSWFVersion", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return 8.0)
	AsGlobals.defn(vm, p, "getURL", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		if v.host != null:
			v.host.get_url(v.to_str(AsGlobals.arg(a, 0)), v.to_str(AsGlobals.arg(a, 1)))
		return null)
	AsGlobals.defn(vm, p, "startDrag", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return null)
	AsGlobals.defn(vm, p, "stopDrag", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return null)
	AsGlobals.defn(vm, p, "attachBitmap", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var c := _clip(t)
		var bd: Variant = AsGlobals.arg(a, 0)
		if c != null and bd is AsObject and (bd as AsObject).native is Dictionary:
			var nd: Dictionary = (bd as AsObject).native
			var s := GfxShapeInst.new()
			s.setup_bitmap(c.player, nd.get("tex"), float(nd.get("w", 0)), float(nd.get("h", 0)))
			s.name = "bitmap"
			c.add_child_at(s, int(_num(a, 1)) + GfxDisplayObject.DEPTH_OFFSET)
		return null)
	# drawing API
	AsGlobals.defn(vm, p, "clear", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var c := _clip(t)
		if c != null and c.graphics != null:
			c.graphics.clear()
			c.mark_content()
		return null)
	AsGlobals.defn(vm, p, "lineStyle", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var g := _gfx(t)
		if g != null:
			if a.is_empty() or a[0] == null:
				g.no_line()
			else:
				g.line_style(_num(a, 0), _rgb_alpha(a, 1, 2))
			_clip(t).mark_content()   # (perf round 72 (8): it may flush a pending stroke into the draws)
		return null)
	AsGlobals.defn(vm, p, "beginFill", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var g := _gfx(t)
		if g != null:
			g.begin_fill({"k": "s", "c": _rgb_alpha(a, 0, 1)})
			_clip(t).mark_content()   # (it ends a pending fill)
		return null)
	AsGlobals.defn(vm, p, "beginBitmapFill", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var g := _gfx(t)
		var bd: Variant = AsGlobals.arg(a, 0)
		if g != null and bd is AsObject and (bd as AsObject).native is Dictionary:
			var nd: Dictionary = (bd as AsObject).native
			var m: Variant = AsGlobals.arg(a, 1)
			g.begin_fill({"k": "b", "tex": nd.get("tex"), "size": Vector2(float(nd.get("w", 1)), float(nd.get("h", 1))),
				"m": AsGlobals.get_matrix(v, m) if m is AsObject else Transform2D.IDENTITY,
				"rp": a.size() < 3 or Avm1.to_bool(a[2]), "sm": a.size() >= 4 and Avm1.to_bool(a[3])})
			_clip(t).mark_content()
		return null)
	AsGlobals.defn(vm, p, "beginGradientFill", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var g := _gfx(t)
		if g == null or a.size() < 5:
			return null
		var cols: Array = []
		var rat: Array = []
		var ca: Variant = a[1]
		var aa: Variant = a[2]
		var ra: Variant = a[3]
		if ca is AsArray and aa is AsArray and ra is AsArray:
			for i in (ca as AsArray).items.size():
				var c := Avm1.to_uint32((ca as AsArray).items[i])
				var al := Avm1.to_number((aa as AsArray).items[i]) / 100.0 if i < (aa as AsArray).items.size() else 1.0
				cols.append(Color8((c >> 16) & 255, (c >> 8) & 255, c & 255, int(clampf(al, 0, 1) * 255)))
				rat.append(Avm1.to_number((ra as AsArray).items[i]) if i < (ra as AsArray).items.size() else 255.0)
		if cols.is_empty():
			return null
		var m: Variant = a[4]
		var mt := Transform2D.IDENTITY
		if m is AsObject:
			if (m as AsObject).has_property("matrixType"):
				# {matrixType:"box", x, y, w, h, r}
				var w := Avm1.to_number(v.get_member(m, "w"))
				var h := Avm1.to_number(v.get_member(m, "h"))
				mt = Transform2D(Avm1.to_number(v.get_member(m, "r")), Vector2(Avm1.to_number(v.get_member(m, "x")) + w * 0.5, Avm1.to_number(v.get_member(m, "y")) + h * 0.5))
				mt = mt.scaled_local(Vector2(w / 1638.4, h / 1638.4))
			else:
				mt = AsGlobals.get_matrix(v, m)
		g.begin_fill({"k": "g", "tex": GfxGraphics.gradient_texture(v.to_str(a[0]), cols, rat), "m": mt})
		_clip(t).mark_content()
		return null)
	AsGlobals.defn(vm, p, "moveTo", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var g := _gfx(t)
		if g != null:
			g.move_to(Vector2(_num(a, 0), _num(a, 1)))
			_clip(t).mark_content()   # (it flushes a pending stroke)
		return null)
	AsGlobals.defn(vm, p, "lineTo", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var g := _gfx(t)
		if g != null:
			g.line_to(Vector2(_num(a, 0), _num(a, 1)))
			_clip(t).mark_content()
		return null)
	AsGlobals.defn(vm, p, "curveTo", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var g := _gfx(t)
		if g != null:
			g.curve_to(Vector2(_num(a, 0), _num(a, 1)), Vector2(_num(a, 2), _num(a, 3)))
			_clip(t).mark_content()
		return null)
	AsGlobals.defn(vm, p, "endFill", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var g := _gfx(t)
		if g != null:
			g.finish()
			_clip(t).mark_content()
		return null)
	_textfield(vm, G)
	_bitmapdata(vm, G)

static func _gfx(t: Variant) -> GfxGraphics:
	var c := _clip(t)
	if c == null:
		return null
	if c.graphics == null:
		c.graphics = GfxGraphics.new()
	return c.graphics

static func _goto(v: Avm1, c: GfxSprite, f: Variant, play_it: bool) -> void:
	if c == null:
		return
	if typeof(f) == TYPE_STRING:
		if (f as String).is_valid_int():
			c.goto_frame((f as String).to_int(), play_it)
		else:
			c.goto_label(f, play_it)
	else:
		var n := Avm1.to_number(f)
		if not is_nan(n):
			c.goto_frame(int(n), play_it)

static func _bounds_obj(v: Avm1, d: GfxDisplayObject, target: Variant) -> Variant:
	var o := v.new_object()
	if d == null:
		return o
	var space := Transform2D.IDENTITY
	var tgt := _disp(target)
	if tgt != null:
		space = tgt.world_matrix().affine_inverse() * d.world_matrix()
	var b := d.local_bounds()
	var r := Rect2(space * b.position, Vector2.ZERO)
	r = r.expand(space * Vector2(b.end.x, b.position.y))
	r = r.expand(space * Vector2(b.position.x, b.end.y))
	r = r.expand(space * b.end)
	o.props["xMin"] = r.position.x
	o.props["xMax"] = r.end.x
	o.props["yMin"] = r.position.y
	o.props["yMax"] = r.end.y
	return o

static func _textfield(vm: Avm1, G: AsObject) -> void:
	var tfc := AsGlobals.make_class(vm, "TextField", func(_v: Avm1, _t: Variant, _a: Array) -> Variant:
		return null)
	G.props["TextField"] = tfc
	vm.textfield_proto = tfc.props["prototype"]
	var p := vm.textfield_proto
	AsGlobals.defn(vm, tfc, "getFontList", func(v: Avm1, _t: Variant, _a: Array) -> Variant:
		return v.new_array(["$Font2", "$Font2_cond", "$Font5", "$gtaCash"]))
	AsGlobals.defn(vm, p, "setTextFormat", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var tf := _tf(t)
		if tf == null or a.is_empty():
			return null
		var f: Variant = a[a.size() - 1]
		if not (f is AsObject):
			return null
		if a.size() == 1:
			tf.set_text_format(f, v)
		elif a.size() == 2:
			tf.set_text_format(f, v, int(_num(a, 0)), int(_num(a, 0)) + 1)
		else:
			tf.set_text_format(f, v, int(_num(a, 0)), int(_num(a, 1)))
		return null)
	AsGlobals.defn(vm, p, "getTextFormat", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var tf := _tf(t)
		if tf == null:
			return null
		var fmt := tf.first_fmt()
		if a.size() >= 1:
			var idx := int(_num(a, 0))
			var pos := 0
			for r in tf.runs:
				var ln := (r[0] as String).length() if r[0] != null else 1
				if idx < pos + ln:
					fmt = r[1]
					break
				pos += ln
		return tf.fmt_to_as(fmt, v))
	AsGlobals.defn(vm, p, "setNewTextFormat", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var tf := _tf(t)
		if tf != null and a.size() > 0 and a[0] is AsObject:
			GfxTextField._apply_as_fmt(tf.default_fmt, a[0], v)
		return null)
	AsGlobals.defn(vm, p, "getNewTextFormat", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		var tf := _tf(t)
		return tf.fmt_to_as(tf.default_fmt, v) if tf != null else null)
	AsGlobals.defn(vm, p, "replaceText", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var tf := _tf(t)
		if tf != null and a.size() >= 3:
			var s := tf.get_text()
			var b := int(_num(a, 0))
			var e := int(_num(a, 1))
			tf.set_text(s.substr(0, b) + v.to_str(a[2]) + s.substr(e))
		return null)
	AsGlobals.defn(vm, p, "replaceSel", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return null)
	AsGlobals.defn(vm, p, "getDepth", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var d := _disp(t)
		return float(d.depth - GfxDisplayObject.DEPTH_OFFSET) if d != null else 0.0)
	AsGlobals.defn(vm, p, "removeTextField", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var d := _disp(t)
		if d != null and d.parent != null:
			d.parent.remove_child(d)
		return null)
	AsGlobals.defn(vm, p, "swapDepths", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return null)
	AsGlobals.defn(vm, p, "addListener", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return true)
	AsGlobals.defn(vm, p, "removeListener", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return true)
	AsGlobals.defn(vm, p, "getLineMetrics", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var tf := _tf(t)
		var o := v.new_object()
		if tf != null:
			tf.text_metrics()
			var i := int(_num(a, 0))
			if i >= 0 and i < tf.lines.size():
				var ln: Dictionary = tf.lines[i]
				o.props["ascent"] = ln["asc"]
				o.props["descent"] = ln["desc"]
				o.props["width"] = ln["w"]
				o.props["height"] = ln["asc"] + ln["desc"]
				o.props["leading"] = ln["lead"]
				o.props["x"] = ln["lm"]
		return o)

static func _bitmapdata(vm: Avm1, G: AsObject) -> void:
	var disp := AsGlobals._pkg(vm, G, "flash.display")
	var bdc := AsGlobals.make_class(vm, "BitmapData", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject:
			(t as AsObject).native = {"w": _num(a, 0), "h": _num(a, 1), "tex": null}
			(t as AsObject).props["width"] = _num(a, 0)
			(t as AsObject).props["height"] = _num(a, 1)
		return null)
	disp.props["BitmapData"] = bdc
	var bproto: AsObject = bdc.props["prototype"]
	AsGlobals.defn(vm, bdc, "loadBitmap", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		var id := v.to_str(AsGlobals.arg(a, 0))
		if v.host == null:
			return null
		var info: Dictionary = v.host.load_bitmap(id)
		if info.is_empty():
			return null
		var o := AsObject.new(bproto)
		o.cls = "BitmapData"
		o.native = info
		o.props["width"] = float(info.get("w", 0))
		o.props["height"] = float(info.get("h", 0))
		return o)
	AsGlobals.defn(vm, bproto, "dispose", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return null)
