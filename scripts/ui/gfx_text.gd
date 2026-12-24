class_name GfxText
extends RefCounted
## The game's text (GXT2 tables exported by converter/gta5/gfx_text.py) and
## the conversion of GTA text tokens into what the Scaleform movies receive.
## Labels are looked up by joaat (Jenkins one-at-a-time on the lower-cased
## label), the hash GXT2 stores.

static var language := "american"
static var _tables: Dictionary = {}

static func joaat(s: String) -> int:
	var h := 0
	for b in s.to_lower().to_utf8_buffer():
		h = (h + b) & 0xFFFFFFFF
		h = (h + (h << 10)) & 0xFFFFFFFF
		h ^= h >> 6
	h = (h + (h << 3)) & 0xFFFFFFFF
	h ^= h >> 11
	h = (h + (h << 15)) & 0xFFFFFFFF
	return h

## Memory round 4 (11-01): one text table, compact. Parsed as a Dictionary of "%08x" hash -> String the 610 tables a
## session reads held 23 MB in 213k allocations (a UTF-32 String and a hash-map node an entry); here the hashes are a
## sorted PackedInt64Array (hash << 20 | entry), the texts one UTF-8 PackedByteArray with offsets. Lookups
## (has / get_text, `table[key]`) answer the same strings. Keys that are not 8 hex digits stay in `other`.
class Table extends RefCounted:
	var keys := PackedInt64Array()    ## (hash << 20) | entry, sorted
	var offs := PackedInt32Array()    ## entry -> start in blob (n + 1)
	var blob := PackedByteArray()
	var other := {}

	static func from_dict(d: Dictionary) -> Table:
		var t := Table.new()
		var n := 0
		var parts := PackedStringArray()
		for k in d:
			var ks := String(k)
			if ks.length() == 8 and ks.is_valid_hex_number() and n < (1 << 20):
				t.keys.append((ks.hex_to_int() << 20) | n)
				parts.append(String(d[k]))
				n += 1
			else:
				t.other[ks] = d[k]
		t.keys.sort()
		t.offs.resize(n + 1)
		for i in n:
			t.offs[i] = t.blob.size()
			t.blob.append_array(parts[i].to_utf8_buffer())
		t.offs[n] = t.blob.size()
		return t

	## The entry of a hash, -1 when absent.
	func _find(h: int) -> int:
		var i := keys.bsearch(h << 20)
		if i < keys.size() and (keys[i] >> 20) == h:
			return keys[i] & 0xFFFFF
		return -1

	func _text(e: int) -> String:
		return blob.slice(offs[e], offs[e + 1]).get_string_from_utf8()

	func has(key: String) -> bool:
		if key.length() == 8 and key.is_valid_hex_number():
			return _find(key.hex_to_int()) >= 0
		return other.has(key)

	func has_hash(h: int) -> bool:
		return _find(h & 0xFFFFFFFF) >= 0

	func text_hash(h: int, default := "") -> String:
		var e := _find(h & 0xFFFFFFFF)
		return _text(e) if e >= 0 else default

	func get_text(key: String, default: Variant = "") -> Variant:
		if key.length() == 8 and key.is_valid_hex_number():
			var e := _find(key.hex_to_int())
			return _text(e) if e >= 0 else default
		return other.get(key, default)

	func size() -> int:
		return keys.size() + other.size()

	func is_empty() -> bool:
		return size() == 0

	func _get(property: StringName) -> Variant:   # (table[key])
		var k := String(property)
		return get_text(k, null) if has(k) else null

static var _empty_table := Table.new()

static func _table(t: String) -> Table:
	if _tables.has(t):
		return _tables[t]
	var p := "%s/text/%s/%s.json" % [GfxLibrary.root, language, t]
	var d: Variant = {}
	if FileAccess.file_exists(p):
		d = JSON.parse_string(FileAccess.get_file_as_string(p))
	elif not GfxLibrary.data_present():
		return _empty_table   # before the UI pack is mounted (the start picker): not cached (GfxLibrary.data_present)
	_tables[t] = Table.from_dict(d if d is Dictionary else {})
	return _tables[t]

## Text for a label (raw, with GTA tokens), or "" when missing.
static func raw(label: String, tables: PackedStringArray = ["global"]) -> String:
	var h := joaat(label)
	for t in tables:
		var d := _table(t)
		if d.has_hash(h):
			return d.text_hash(h)
	return _extra(h)

## Text the weapon deltas carry (the revolver round: a DLC weapon's name from its own pack's table, which the story
## text leaves out; WeaponDeltas puts it in Engine meta "qc_text_extra": "<hash hex>" -> text). Never replaces the
## game's tables.
static func _extra(h: int) -> String:
	if not Engine.has_meta(&"qc_text_extra"):
		return ""
	return str((Engine.get_meta(&"qc_text_extra") as Dictionary).get("%08x" % (h & 0xFFFFFFFF), ""))

static func has(label: String) -> bool:
	return not raw(label).is_empty()

## Text for a label hash (ADD_TEXT_COMPONENT_SUBSTRING_TEXT_LABEL_HASH_KEY, subtitles named by hash).
static func raw_hash(h: int, tables: PackedStringArray = ["global"]) -> String:
	for t in tables:
		var d := _table(t)
		if d.has_hash(h):
			return d.text_hash(h)
	return _extra(h)

## A text command's string as the game builds it: the label's text with its components filled in order,
## ~a~ taking the next string component (a {label} / {hash} component is that label's text, a plain
## string is literal: a player name) and ~1~ the next number. Label "STRING" is "~a~".
static func compose(label: String, parts: Array, tables: PackedStringArray = ["global"]) -> String:
	var s := raw(label, tables) if label != "" else ""
	if s.is_empty():
		if label.begins_with("0x") and label.length() <= 10:
			s = raw_hash(label.hex_to_int(), tables)
		elif label == "STRING" or label == "":
			s = "~a~"
	var out := ""
	var k := 0
	var i := 0
	while i < s.length():
		if s[i] == "~":
			var j := s.find("~", i + 1)
			if j > i:
				var tok := s.substr(i + 1, j - i - 1)
				if (tok == "a" or tok == "1" or tok.begins_with("a_") or tok.begins_with("1_")) and k < parts.size():
					out += _part_text(parts[k], tables)
					k += 1
					i = j + 1
					continue
				out += s.substr(i, j - i + 1)
				i = j + 1
				continue
		out += s[i]
		i += 1
	return out

static func _part_text(p: Variant, tables: PackedStringArray) -> String:
	if p is Dictionary:
		if (p as Dictionary).has("label"):
			var t := raw(str(p["label"]), tables)
			return t if not t.is_empty() else str(p["label"])
		if (p as Dictionary).has("hash"):
			return raw_hash(int(p["hash"]), tables)
		if (p as Dictionary).has("gxt"):
			return compose(str(p["gxt"]), p.get("parts", []), tables)
	if typeof(p) == TYPE_FLOAT:
		return str(snappedf(float(p), 0.01))
	return str(p)

## ~INPUT_*~ button tokens -> the Quest Touch control the action is on (scripts/script_vm/script_controls.gd).
## The game draws its pad / keyboard glyph there; VR-forced: the headset's controls are neither, so the
## prompt names the Touch button (documented in FORMATS.md, UI step "Story UI").
const VR_BUTTONS := {
	"CELLPHONE_SELECT": "A", "FRONTEND_ACCEPT": "A", "FRONTEND_RDOWN": "A", "JUMP": "L-stick",
	"CELLPHONE_CANCEL": "B", "FRONTEND_CANCEL": "B", "FRONTEND_RRIGHT": "B", "DUCK": "B",
	"CONTEXT": "X", "ENTER": "B", "VEH_EXIT": "B", "PICKUP": "X", "TALK": "X",  # 12-01 vehicle buttons: B gets in / out
	"PHONE": "Y", "FRONTEND_PAUSE": "Menu", "FRONTEND_PAUSE_ALTERNATE": "Menu",
	"SKIP_CUTSCENE": "R-stick", "LOOK_BEHIND": "R-stick", "RELOAD": "R-stick", "VEH_HORN": "L-stick", "VEH_HEADLIGHT": "R-stick",
	"ATTACK": "R-trigger", "VEH_ACCELERATE": "R-trigger", "AIM": "L-trigger", "VEH_BRAKE": "L-trigger",
	"SPRINT": "L-grip", "VEH_HANDBRAKE": "A", "MELEE_ATTACK_LIGHT": "R-trigger", "MELEE_BLOCK": "R-grip",
	"CELLPHONE_UP": "L-stick", "CELLPHONE_DOWN": "L-stick", "CELLPHONE_LEFT": "L-stick", "CELLPHONE_RIGHT": "L-stick",
	"FRONTEND_UP": "L-stick", "FRONTEND_DOWN": "L-stick", "FRONTEND_LEFT": "L-stick", "FRONTEND_RIGHT": "L-stick",
	"MOVE_UD": "L-stick", "MOVE_LR": "L-stick", "LOOK_UD": "R-stick", "LOOK_LR": "R-stick", "LOOK": "R-stick", "MOVE": "L-stick",
}

static func strip_buttons(s: String, keep_blips := false) -> String:
	if not s.contains("~INPUT") and not s.contains("~BLIP_"):
		return s
	var out := ""
	var i := 0
	while i < s.length():
		if s[i] == "~":
			var j := s.find("~", i + 1)
			if j > i:
				var tok := s.substr(i + 1, j - i - 1)
				if tok.begins_with("INPUT_") or tok.begins_with("INPUTGROUP_"):
					var nm := tok.trim_prefix("INPUTGROUP_").trim_prefix("INPUT_")
					out += VR_BUTTONS.get(nm, "")
					i = j + 1
					continue
				if tok.begins_with("BLIP_") and not keep_blips:
					i = j + 1   # inline blip icons: not drawn (see FORMATS.md)
					continue
		out += s[i]
		i += 1
	return out

## GTA text tokens -> Scaleform HTML: ~n~ line break, colour tokens as
## <font color> with the HUD colours of hudcolor.dat, ~s~ back to the
## default colour, ~h~ (bold highlight) dropped.
const TOKEN_COLOURS := {"r": "HUD_COLOUR_RED", "b": "HUD_COLOUR_BLUE", "g": "HUD_COLOUR_GREEN",
	"y": "HUD_COLOUR_YELLOW", "p": "HUD_COLOUR_PURPLE", "o": "HUD_COLOUR_ORANGE", "c": "HUD_COLOUR_GREY",
	"m": "HUD_COLOUR_GREYDARK", "u": "HUD_COLOUR_BLACK", "l": "HUD_COLOUR_BLACK", "w": "HUD_COLOUR_WHITE",
	"f": "HUD_COLOUR_FRIENDLY", "q": "HUD_COLOUR_PINK", "t": "HUD_COLOUR_GREYLIGHT", "v": "HUD_COLOUR_VEHICLE"}

static func token_colour(tok: String) -> Color:
	return GfxGameServices.hud_colour(TOKEN_COLOURS.get(tok, "HUD_COLOUR_WHITE"))

static func to_scaleform(s: String) -> String:
	if not s.contains("~"):
		return s
	var out := ""
	var open_font := false
	var i := 0
	while i < s.length():
		var c := s[i]
		if c == "~":
			var j := s.find("~", i + 1)
			if j > i:
				var tok := s.substr(i + 1, j - i - 1)
				i = j + 1
				match tok:
					"n":
						out += "<br/>"
					"s":
						if open_font:
							out += "</font>"
							open_font = false
					"h", "a", "1":
						pass
					_:
						if TOKEN_COLOURS.has(tok) or tok.begins_with("HUD_COLOUR_"):
							if open_font:
								out += "</font>"
							var col := token_colour(tok) if TOKEN_COLOURS.has(tok) else GfxGameServices.hud_colour(tok)
							out += "<font color='#%s'>" % col.to_html(false)
							open_font = true
						elif tok.begins_with("BLIP_"):
							out += "~" + tok + "~"   # inline blip icon: the movie's own Text.setTextWithIcons draws it
				continue
		out += c
		i += 1
	if open_font:
		out += "</font>"
	return out
