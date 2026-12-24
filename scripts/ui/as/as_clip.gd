class_name AsClip
extends AsObject
## The ActionScript face of a display object (MovieClip, TextField, or a
## shape/button instance): display properties (_x, _alpha, text ...),
## children by instance name, then ordinary properties and the prototype.

var target: GfxDisplayObject = null
## added to the text width before textWidth floors it (see "textWidth")
const TEXT_WIDTH_BIAS := 0.25

func display() -> Variant:
	return target

func type_name() -> String:
	return "movieclip" if target is GfxSprite else "object"

func _vm_of() -> Avm1:
	return target.player.vm if target != null and target.player != null else null

func get_member(vm: Avm1, name: String, this_obj: Variant = null) -> Variant:
	if props.has(name):
		return props[name]
	if target != null:
		if name.begins_with("_"):
			var r: Array = _get_display_prop(vm, name)
			if r[0]:
				return r[1]
		if target is GfxTextField:
			var r2: Array = _get_text_prop(vm, name)
			if r2[0]:
				return r2[1]
		elif target is GfxSprite:
			var c := (target as GfxSprite).child_by_name(name)
			if c != null:
				return c.as_object()
			match name:
				"enabled":
					return (target as GfxSprite).enabled
				"transform":
					return vm.construct(vm.get_member(vm.get_member(vm.global, "flash"), "geom").get_member(vm, "Transform"), [self])
				"filters":
					return vm.new_array()
				"blendMode":
					return float(target.blend_mode)
				"scale9Grid":
					return null
				"hitArea":
					var h := (target as GfxSprite).hit_area
					return h.as_object() if h != null else null
		if name == "transform" and not (target is GfxSprite):
			return vm.construct(vm.get_member(vm.get_member(vm.global, "flash"), "geom").get_member(vm, "Transform"), [self])
	return super.get_member(vm, name, this_obj)

func set_member(vm: Avm1, name: String, value: Variant) -> void:
	if target != null:
		if name.begins_with("_") and _set_display_prop(vm, name, value):
			return
		if target is GfxTextField and _set_text_prop(vm, name, value):
			return
		if target is GfxSprite:
			match name:
				"enabled":
					(target as GfxSprite).enabled = Avm1.to_bool(value)
					return
				"blendMode":
					target.blend_mode = int(Avm1.to_number(value)) if typeof(value) != TYPE_STRING else 0
					target.mark_dirty()
					return
				"filters":
					return
				"hitArea":
					(target as GfxSprite).hit_area = (value as AsObject).display() if value is AsObject else null
					return
				"onEnterFrame":
					target.player.track_enter_frame(target)
	super.set_member(vm, name, value)

func has_property(name: String) -> bool:
	if props.has(name):
		return true
	if target is GfxSprite and (target as GfxSprite).child_by_name(name) != null:
		return true
	if name.begins_with("_") and target != null:
		return name in ["_x", "_y", "_xscale", "_yscale", "_rotation", "_alpha", "_visible", "_width", "_height",
			"_name", "_parent", "_currentframe", "_totalframes", "_target", "_framesloaded", "_url"]
	return super.has_property(name)

func _get_display_prop(vm: Avm1, name: String) -> Array:
	var t := target
	match name:
		"_x":
			return [true, t.get_x()]
		"_y":
			return [true, t.get_y()]
		"_xscale":
			return [true, t.get_xscale()]
		"_yscale":
			return [true, t.get_yscale()]
		"_rotation":
			return [true, t.get_rotation()]
		"_alpha":
			return [true, t.cxform.mul.a * 100.0]
		"_visible":
			return [true, t.visible]
		"_width":
			return [true, t.get_width()]
		"_height":
			return [true, t.get_height()]
		"_name":
			return [true, t.name]
		"_parent":
			return [true, t.parent.as_object() if t.parent != null and not t.is_level_root() else null]
		"_target":
			return [true, t.target_path().replace("_level0", "").replace(".", "/") if true else ""]
		"_currentframe":
			return [true, float((t as GfxSprite).cur + 1) if t is GfxSprite else 1.0]
		"_totalframes", "_framesloaded":
			return [true, float((t as GfxSprite).total) if t is GfxSprite else 1.0]
		"_url":
			return [true, t.def.name + ".swf" if t.def != null else ""]
		"_xmouse", "_ymouse":
			return [true, 0.0]
		"_lockroot":
			return [true, (t as GfxSprite).lock_root if t is GfxSprite else false]
		"_highquality", "_quality", "_focusrect", "_soundbuftime":
			return [true, null]
	return [false, null]

func _set_display_prop(vm: Avm1, name: String, value: Variant) -> bool:
	var t := target
	match name:
		"_x":
			# (Flash ignores NaN for every display property: hud_saving's SET_SAVING_TEXT sets saveTF._x from
			# htmlText._width, undefined, and the text keeps its authored place)
			var n := Avm1.to_number(value)
			if not is_nan(n):
				t.set_x(n)
		"_y":
			var n := Avm1.to_number(value)
			if not is_nan(n):
				t.set_y(n)
		"_xscale":
			var n := Avm1.to_number(value)
			if not is_nan(n):
				t.set_xscale(n)
		"_yscale":
			var n := Avm1.to_number(value)
			if not is_nan(n):
				t.set_yscale(n)
		"_rotation":
			var n := Avm1.to_number(value)
			if not is_nan(n):
				t.set_rotation(n)
		"_alpha":
			var n := Avm1.to_number(value)
			if not is_nan(n):
				var was_a := t.cxform.mul.a
				t.cxform = t.cxform.copy()
				t.cxform.mul.a = n / 100.0
				if not GfxDisplayObject.skip_same or t.cxform.mul.a != was_a:
					t.mark_dirty()
		"_visible":
			var was_v := t.visible
			t.visible = Avm1.to_bool(value) if typeof(value) != TYPE_FLOAT else Avm1.to_number(value) != 0.0
			if not GfxDisplayObject.skip_same or t.visible != was_v:
				t.mark_dirty()
		"_width":
			var n := Avm1.to_number(value)
			if not is_nan(n):
				t.set_width(n)
		"_height":
			var n := Avm1.to_number(value)
			if not is_nan(n):
				t.set_height(n)
		"_name":
			t.name = vm.to_str(value)
		"_lockroot":
			if t is GfxSprite:
				(t as GfxSprite).lock_root = Avm1.to_bool(value)
		"_highquality", "_quality", "_focusrect", "_soundbuftime", "_xmouse", "_ymouse", "_currentframe", \
				"_totalframes", "_framesloaded", "_target", "_url", "_parent":
			pass
		_:
			return false
	return true

func _get_text_prop(vm: Avm1, name: String) -> Array:
	var tf: GfxTextField = target
	match name:
		"text":
			return [true, tf.get_text()]
		"htmlText":
			return [true, tf.get_html_text() if tf.html else tf.get_text()]
		"html":
			return [true, tf.html]
		"textColor":
			var c := tf.first_fmt().color
			return [true, float((c.r8 << 16) | (c.g8 << 8) | c.b8)]
		"autoSize":
			return [true, tf.auto_size]
		"verticalAlign":
			return [true, tf.vertical_align]
		"textAutoSize", "autoTextSize":
			return [true, tf.text_auto_size]
		"textWidth":
			# whole pixels, as the player reports it: the instructional buttons lay their prompts
			# out from right to left by textWidth, and only floored widths put Caps / Tab / Esc on
			# the references' pixels (ui_pause_settings_03: they drifted 1-2 px left otherwise).
			# Round 6 (unsharpened references): "Rockstar Games Account" (140.81 units here) must report
			# 141 to put the bumpers' Q / E boxes on the game's pixels (they sat 1.3 px right), while
			# "Back" (27.66) must stay 27 for Tab: the player's own width runs a little above ours. The
			# offset is fitted between those two (0.19 .. 0.34 both hold).
			return [true, floorf(tf.text_metrics().x + TEXT_WIDTH_BIAS)]
		"textHeight":
			return [true, tf.text_metrics().y]
		"multiline":
			return [true, tf.multiline]
		"wordWrap":
			return [true, tf.word_wrap]
		"length":
			return [true, float(tf.get_text().length())]
		"maxChars":
			return [true, float(tf.max_chars) if tf.max_chars > 0 else Avm1.NULL]
		"selectable":
			return [true, tf.selectable]
		"border":
			return [true, tf.border]
		"background":
			return [true, tf.background]
		"borderColor":
			return [true, float(tf.border_color.to_rgba32() >> 8)]
		"backgroundColor":
			return [true, float(tf.background_color.to_rgba32() >> 8)]
		"embedFonts":
			return [true, true]
		"variable":
			return [true, tf.variable]
		"scroll":
			return [true, float(tf.scroll)]
		"maxscroll":
			return [true, 1.0]
		"bottomScroll":
			return [true, float(max(tf.line_count, 1))]
		"condenseWhite":
			return [true, tf.condense_white]
		"password":
			return [true, tf.password]
		"type":
			return [true, "dynamic"]
		"numLines":
			tf.text_metrics()
			return [true, float(tf.line_count)]
	return [false, null]

func _set_text_prop(vm: Avm1, name: String, value: Variant) -> bool:
	var tf: GfxTextField = target
	match name:
		"text":
			tf.set_text(vm.to_str(value) if value != null else "")
		"htmlText":
			var s := vm.to_str(value) if value != null else ""
			if tf.html:
				tf.set_html_text(s)
			else:
				tf.set_text(s)
		"html":
			tf.html = Avm1.to_bool(value)
		"textColor":
			var c := Avm1.to_uint32(value)
			var col := Color8((c >> 16) & 255, (c >> 8) & 255, c & 255, 255)
			tf.default_fmt.color = col
			for r in tf.runs:
				(r[1] as GfxTextFmt).color = col
			tf._changed()
		"outline":
			# GFx extension: an outline round the glyphs in the text's colour. hud.gfx's HUD_WEAPON_ICON sets 15 on
			# its black stroke fields (ammoStrokeTF / clipCountStrokeTF) under the ammo digits: drawn as the strong
			# glow the wheel's digits use (blur 1.5, strength 10) at blur = outline / 10 (FITTED on the bar's
			# combat2_ammo_pistol: a ~2 px black edge on the 1760-wide frame; combat round 2)
			var n := float(Avm1.to_number(value))
			var kept: Array = []
			for f in tf.filters:
				if not (f is Dictionary and (f as Dictionary).get("_outline", false)):
					kept.append(f)
			if n > 0.0:
				var c: Color = tf.default_fmt.color
				kept.append({"type": "glow", "_outline": true, "color": [int(c.r8), int(c.g8), int(c.b8), 255],
					"blur_x": n / 10.0, "blur_y": n / 10.0, "strength": 10.0})
			tf.filters = kept
			tf._changed()
		"verticalAlign":
			# GFx extension: "none" / "top" / "center" / "bottom"
			tf.vertical_align = vm.to_str(value).to_lower()
			tf._changed()
		"textAutoSize", "autoTextSize":
			# GFx extension: "none" / "shrink" (scale down to fit) / "fit" (scale to fill); the
			# instructional buttons spell it autoTextSize (button_999 keys: "Esc" shrinks into the box)
			tf.text_auto_size = vm.to_str(value).to_lower()
			tf._changed()
		"autoSize":
			if typeof(value) == TYPE_BOOL:
				tf.auto_size = "left" if value else "none"
			elif value == null or Avm1.is_null(value):
				tf.auto_size = "none"
			else:
				tf.auto_size = vm.to_str(value).to_lower()
				if not (tf.auto_size in ["left", "right", "center"]):
					tf.auto_size = "none"
			tf._changed()
		"multiline":
			tf.multiline = Avm1.to_bool(value)
			tf._changed()
		"wordWrap":
			tf.word_wrap = Avm1.to_bool(value)
			tf._changed()
		"maxChars":
			tf.max_chars = int(Avm1.to_number(value)) if not Avm1.is_nullish(value) else 0
		"selectable":
			tf.selectable = Avm1.to_bool(value)
		"border":
			tf.border = Avm1.to_bool(value)
			tf.mark_content()
		"background":
			tf.background = Avm1.to_bool(value)
			tf.mark_content()
		"borderColor":
			var c2 := Avm1.to_uint32(value)
			tf.border_color = Color8((c2 >> 16) & 255, (c2 >> 8) & 255, c2 & 255, 255)
			tf.mark_content()   # (drawn when the border is on: perf round 72 (8), no movie frame redraws it any more)
		"backgroundColor":
			var c3 := Avm1.to_uint32(value)
			tf.background_color = Color8((c3 >> 16) & 255, (c3 >> 8) & 255, c3 & 255, 255)
			tf.mark_content()
		"embedFonts", "type", "scroll", "variable", "tabIndex", "mouseWheelEnabled", "antiAliasType", \
				"gridFitType", "sharpness", "thickness", "styleSheet", "restrict":
			pass
		"condenseWhite":
			tf.condense_white = Avm1.to_bool(value)
		"password":
			tf.password = Avm1.to_bool(value)
			tf._changed()
		_:
			return false
	return true
