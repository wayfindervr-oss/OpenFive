class_name GfxHtml
extends RefCounted
## The HTML subset Flash text fields accept (ActionScript 2.0 Language
## Reference, "Supported HTML tags"): <p align>, <br>, <font face size color
## letterSpacing kerning>, <b>, <i>, <u>, <a href>, <img src width height
## hspace vspace>, <textformat leading indent leftmargin rightmargin>, <span>,
## <li>, entities. Parses into runs [text or null, GfxTextFmt, image or null].

static func _entity(s: String) -> String:
	match s:
		"amp":
			return "&"
		"lt":
			return "<"
		"gt":
			return ">"
		"quot":
			return "\""
		"apos":
			return "'"
		"nbsp":
			return " "
	if s.begins_with("#x") or s.begins_with("#X"):
		return String.chr(s.substr(2).hex_to_int())
	if s.begins_with("#"):
		return String.chr(s.substr(1).to_int())
	return "&" + s + ";"

static func unescape(s: String) -> String:
	if not s.contains("&"):
		return s
	var out := ""
	var i := 0
	while i < s.length():
		var c := s[i]
		if c == "&":
			var j := s.find(";", i)
			if j > i and j - i < 10:
				out += _entity(s.substr(i + 1, j - i - 1))
				i = j + 1
				continue
		out += c
		i += 1
	return out

static func _attrs(tag: String) -> Dictionary:
	var out := {}
	var i := 0
	var n := tag.length()
	while i < n:
		while i < n and tag[i] in " \t\n\r/":
			i += 1
		var k0 := i
		while i < n and not (tag[i] in " =\t\n\r/>"):
			i += 1
		var key := tag.substr(k0, i - k0).to_lower()
		while i < n and tag[i] in " \t":
			i += 1
		var val := ""
		if i < n and tag[i] == "=":
			i += 1
			while i < n and tag[i] in " \t":
				i += 1
			if i < n and (tag[i] == "\"" or tag[i] == "'"):
				var q := tag[i]
				var j := tag.find(q, i + 1)
				if j < 0:
					j = n
				val = tag.substr(i + 1, j - i - 1)
				i = j + 1
			else:
				var v0 := i
				while i < n and not (tag[i] in " \t>"):
					i += 1
				val = tag.substr(v0, i - v0)
		if not key.is_empty():
			out[key] = unescape(val)
		elif i < n:
			i += 1
	return out

static func parse_color(s: String) -> Variant:
	var t := s.strip_edges()
	if t.begins_with("#"):
		t = t.substr(1)
	elif t.begins_with("0x") or t.begins_with("0X"):
		t = t.substr(2)
	if t.is_valid_hex_number(false):
		var c := t.hex_to_int()
		return Color8((c >> 16) & 255, (c >> 8) & 255, c & 255, 255)
	return null

static func _flush(runs: Array, stack: Array, buf: String, condense_white: bool) -> void:
	if buf.is_empty():
		return
	var t := unescape(buf)
	if condense_white:
		t = " ".join(t.split(" ", false))
	runs.append([t, (stack[stack.size() - 1] as GfxTextFmt).copy(), null])

static func parse(h: String, base: GfxTextFmt, condense_white := false) -> Array:
	var runs: Array = []
	var stack: Array = [base.copy()]
	var i := 0
	var n := h.length()
	var buf := ""
	var para_open := false
	var any_para := false
	while i < n:
		var c := h[i]
		if c == "<":
			var j := h.find(">", i)
			if j < 0:
				buf += h.substr(i)
				break
			var raw := h.substr(i + 1, j - i - 1)
			i = j + 1
			var closing := raw.begins_with("/")
			var body := raw.substr(1) if closing else raw
			var sp := body.find(" ")
			var tag := (body if sp < 0 else body.substr(0, sp)).to_lower().trim_suffix("/")
			var attrs := _attrs(body.substr(sp + 1)) if sp >= 0 else {}
			_flush(runs, stack, buf, condense_white)
			buf = ""
			var top: GfxTextFmt = stack[stack.size() - 1]
			if closing:
				match tag:
					"font", "b", "i", "u", "a", "span", "textformat", "li":
						if stack.size() > 1:
							stack.pop_back()
					"p":
						if stack.size() > 1:
							stack.pop_back()
						runs.append(["\n", top.copy(), null])
						para_open = false
				continue
			match tag:
				"br", "sbr":
					runs.append(["\n", top.copy(), null])
				"p":
					var f := top.copy()
					if attrs.has("align"):
						f.align = (attrs["align"] as String).to_lower()
					stack.push_back(f)
					para_open = true
					any_para = true
				"font":
					var f := top.copy()
					if attrs.has("face"):
						f.font = attrs["face"]
					if attrs.has("size"):
						var sz: String = attrs["size"]
						if sz.begins_with("+") or sz.begins_with("-"):
							f.size += sz.to_float()
						else:
							f.size = sz.to_float()
					if attrs.has("color"):
						var col: Variant = parse_color(attrs["color"])
						if col != null:
							f.color = Color(col.r, col.g, col.b, f.color.a)
					if attrs.has("letterspacing"):
						f.letter_spacing = (attrs["letterspacing"] as String).to_float()
					if attrs.has("kerning"):
						f.kerning = (attrs["kerning"] as String) != "0"
					stack.push_back(f)
				"b":
					var f := top.copy()
					f.bold = true
					stack.push_back(f)
				"i":
					var f := top.copy()
					f.italic = true
					stack.push_back(f)
				"u":
					var f := top.copy()
					f.underline = true
					stack.push_back(f)
				"a":
					var f := top.copy()
					f.url = attrs.get("href", "")
					stack.push_back(f)
				"span", "li":
					stack.push_back(top.copy())
				"textformat":
					var f := top.copy()
					if attrs.has("leading"):
						f.leading = (attrs["leading"] as String).to_float()
					if attrs.has("indent"):
						f.indent = (attrs["indent"] as String).to_float()
					if attrs.has("leftmargin"):
						f.left_margin = (attrs["leftmargin"] as String).to_float()
					if attrs.has("rightmargin"):
						f.right_margin = (attrs["rightmargin"] as String).to_float()
					stack.push_back(f)
				"img":
					var d := {"src": attrs.get("src", ""), "w": (attrs.get("width", "0") as String).to_float(),
						"h": (attrs.get("height", "0") as String).to_float(),
						"hspace": (attrs.get("hspace", "0") as String).to_float(),
						"vspace": (attrs.get("vspace", "0") as String).to_float(), "id": attrs.get("id", "")}
					runs.append([null, top.copy(), d])
			continue
		buf += c
		i += 1
	_flush(runs, stack, buf, condense_white)
	# a trailing paragraph break from the last </p> does not add an empty line
	if any_para and not runs.is_empty() and runs[runs.size() - 1][0] == "\n":
		runs.pop_back()
	return runs

static func _hex(c: Color) -> String:
	return "#%02X%02X%02X" % [c.r8, c.g8, c.b8]

static func generate(runs: Array, base: GfxTextFmt) -> String:
	# Flash's own output shape: <P ALIGN="LEFT"><FONT FACE=... SIZE=... COLOR=...>text</FONT></P>
	var out := ""
	var para := ""
	var para_align := base.align
	var paras: Array = []
	for r in runs:
		var fmt: GfxTextFmt = r[1]
		if r[0] == null:
			var d: Dictionary = r[2]
			para += "<IMG SRC=\"%s\" WIDTH=\"%d\" HEIGHT=\"%d\">" % [d.get("src", ""), int(d["w"]), int(d["h"])]
			continue
		var parts := (r[0] as String).split("\n")
		for pi in parts.size():
			if pi > 0:
				paras.append([para_align, para])
				para = ""
			para_align = fmt.align
			if parts[pi].is_empty():
				continue
			var t: String = parts[pi].replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
			var inner := "<FONT FACE=\"%s\" SIZE=\"%d\" COLOR=\"%s\" LETTERSPACING=\"%s\" KERNING=\"%d\">%s</FONT>" % [
				fmt.font, int(fmt.size), _hex(fmt.color), Avm1.num_to_str(fmt.letter_spacing), 1 if fmt.kerning else 0, t]
			if fmt.bold:
				inner = "<B>" + inner + "</B>"
			if fmt.italic:
				inner = "<I>" + inner + "</I>"
			if fmt.underline:
				inner = "<U>" + inner + "</U>"
			para += inner
	paras.append([para_align, para])
	for p in paras:
		out += "<P ALIGN=\"%s\">%s</P>" % [(p[0] as String).to_upper(), p[1]]
	return out
