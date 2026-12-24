class_name ScriptDraw
extends RefCounted
## The scripts' immediate-mode drawing (shops round 10-27): DRAW_RECT, DRAW_SPRITE and the display-text command
## (BEGIN_TEXT_COMMAND_DISPLAY_TEXT ... END_TEXT_COMMAND_DISPLAY_TEXT with the SET_TEXT_* state), the way the game's
## own menus (the shops: carmod_shop, clothes_shop_sp, hairdo_shop_sp, tattoo_shop, gunclub_shop) and many mission
## HUD pieces draw themselves every frame. The calls of one script frame are collected here; ScriptDrawLayer draws the
## last complete frame on the HUD stage (1280 x 720, the game's normalised 0..1 screen coordinates) with the game's
## fonts (GfxLibrary), text (GfxText, the loaded text blocks) and textures (the streamed texture dictionaries,
## gamedata/ui/tex/<dict>/<texture>.png).
##
## Coordinates as the natives' public docs give them: DRAW_RECT / DRAW_SPRITE take the centre and the full size, the
## text its top-left (centred / right-justified by SET_TEXT_CENTRE / _RIGHT_JUSTIFY / _JUSTIFICATION, the right edge
## SET_TEXT_WRAP's end). The text state resets after each text command (the game's behaviour per the docs).
## SET_SCRIPT_GFX_ALIGN: INFERRED as the safe-zone shift of the aligned edge (ALIGN_SAFE below: none at the default
## full-size safe zone).

const SAFE_ZONE := 1.0    ## INFERRED: the game's default safe-zone size (the settings slider's full size)
const ALIGN_SAFE := (1.0 - SAFE_ZONE) * 0.5   ## the aligned edge's shift (normalised): none at the full size

var host: Object
var pending: Array = []          ## this script frame's commands
var frame: Array = []            ## the last complete frame's commands
var frame_no := -1               ## its VM frame
var _cur_frame := -1
var text := {}                   ## SET_TEXT_* state for the next text command
var align := Vector2(0, 0)       ## SET_SCRIPT_GFX_ALIGN: x -1 left / 0 none / 1 right / 2 centre, y -1 top / 1 bottom
var align_params := [0.0, 0.0, 0.0, 0.0]
var order := 0
var dicts := {}                  ## requested texture dictionaries -> true

static func of(h: Object) -> ScriptDraw:
	if h == null:
		return null
	return h.get_meta("script_draw") if h.has_meta("script_draw") else null

static func install(vm, h) -> void:
	var sd := ScriptDraw.new()
	sd.host = h
	sd._reset_text()
	h.set_meta("script_draw", sd)
	if h.has_signal("ui_called"):
		h.ui_called.connect(sd._on_ui)
	vm.register("DRAW_RECT", func(v, _t, a: Array) -> Variant:
		sd._tick(v)
		sd.pending.append({"k": "rect", "x": v.as_float(a[0]), "y": v.as_float(a[1]), "w": v.as_float(a[2]), "h": v.as_float(a[3]),
			"c": Color8(v.as_int(a[4]) & 255, v.as_int(a[5]) & 255, v.as_int(a[6]) & 255, v.as_int(a[7]) & 255),
			"al": sd.align, "o": sd.order})
		return null)
	vm.register("DRAW_SPRITE", func(v, t, a: Array) -> Variant:
		sd._tick(v)
		sd.pending.append({"k": "sprite", "dict": str(v.read_string(t, a[0])).to_lower(), "tex": str(v.read_string(t, a[1])).to_lower(),
			"x": v.as_float(a[2]), "y": v.as_float(a[3]), "w": v.as_float(a[4]), "h": v.as_float(a[5]), "rot": v.as_float(a[6]),
			"c": Color8(v.as_int(a[7]) & 255, v.as_int(a[8]) & 255, v.as_int(a[9]) & 255, v.as_int(a[10]) & 255),
			"al": sd.align, "o": sd.order})
		return null)
	vm.register("SET_TEXT_SCALE", func(v, _t, a: Array) -> Variant:
		sd.text["scale"] = v.as_float(a[1])
		return null)
	vm.register("SET_TEXT_COLOUR", func(v, _t, a: Array) -> Variant:
		sd.text["c"] = Color8(v.as_int(a[0]) & 255, v.as_int(a[1]) & 255, v.as_int(a[2]) & 255, v.as_int(a[3]) & 255)
		return null)
	vm.register("SET_TEXT_FONT", func(v, _t, a: Array) -> Variant:
		sd.text["font"] = v.as_int(a[0])
		return null)
	vm.register("SET_TEXT_CENTRE", func(v, _t, a: Array) -> Variant:
		sd.text["just"] = 0 if v.as_int(a[0]) != 0 else int(sd.text.get("just", 1))
		return null)
	vm.register("SET_TEXT_RIGHT_JUSTIFY", func(v, _t, a: Array) -> Variant:
		if v.as_int(a[0]) != 0:
			sd.text["just"] = 2
		return null)
	# (0 centre, 1 left, 2 right: the docs' justification ids)
	vm.register("SET_TEXT_JUSTIFICATION", func(v, _t, a: Array) -> Variant:
		sd.text["just"] = v.as_int(a[0])
		return null)
	vm.register("SET_TEXT_WRAP", func(v, _t, a: Array) -> Variant:
		sd.text["wrap"] = [v.as_float(a[0]), v.as_float(a[1])]
		return null)
	vm.register("SET_TEXT_LEADING", func(v, _t, a: Array) -> Variant:
		sd.text["leading"] = v.as_int(a[0])
		return null)
	vm.register("GET_RENDERED_CHARACTER_HEIGHT", func(v, _t, a: Array) -> Variant:
		return v.f32(ScriptDraw.char_height(v.as_float(a[0]), v.as_int(a[1]))))
	for n in ["SET_TEXT_DROP_SHADOW", "SET_TEXT_OUTLINE", "SET_TEXT_DROPSHADOW", "SET_TEXT_EDGE", "SET_TEXT_PROPORTIONAL"]:
		var nm: String = n
		vm.register(n, func(_v, _t, _a: Array) -> Variant:
			sd.text[nm] = true
			return null)
	vm.register("SET_SCRIPT_GFX_ALIGN", func(v, _t, a: Array) -> Variant:
		sd.align = Vector2(ScriptDraw.align_of(v.as_int(a[0])), ScriptDraw.align_of(v.as_int(a[1])))
		return null)
	vm.register("SET_SCRIPT_GFX_ALIGN_PARAMS", func(v, _t, a: Array) -> Variant:
		sd.align_params = [v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3])]
		return null)
	vm.register("RESET_SCRIPT_GFX_ALIGN", func(_v, _t, _a: Array) -> Variant:
		sd.align = Vector2.ZERO
		sd.align_params = [0.0, 0.0, 0.0, 0.0]
		return null)
	vm.register("SET_SCRIPT_GFX_DRAW_ORDER", func(v, _t, a: Array) -> Variant:
		sd.order = v.as_int(a[0])
		return null)
	# the texture dictionaries: loaded when exported (gamedata/ui/tex/<dict>/_index.json), else answered loaded (the
	# sprites of a dictionary we lack are not drawn)
	vm.register("REQUEST_STREAMED_TEXTURE_DICT", func(v, t, a: Array) -> Variant:
		sd.dicts[str(v.read_string(t, a[0])).to_lower()] = true
		return null)
	vm.register("HAS_STREAMED_TEXTURE_DICT_LOADED", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("SET_STREAMED_TEXTURE_DICT_AS_NO_LONGER_NEEDED", func(v, t, a: Array) -> Variant:
		sd.dicts.erase(str(v.read_string(t, a[0])).to_lower())
		return null)
	# the screen the scripts lay out on: the game's fixed 1280 x 720 script resolution, 16:9
	vm.register("GET_SCREEN_RESOLUTION", func(v, t, a: Array) -> Variant:
		v.store_ptr(t, a[0], 1280)
		v.store_ptr(t, a[1], 720)
		return null)
	vm.register("GET_ACTUAL_SCREEN_RESOLUTION", func(v, t, a: Array) -> Variant:
		v.store_ptr(t, a[0], 1280)
		v.store_ptr(t, a[1], 720)
		return null)
	vm.register("GET_ASPECT_RATIO", func(v, _t, _a: Array) -> Variant: return v.f32(16.0 / 9.0))
	vm.register("GET_IS_WIDESCREEN", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("GET_IS_HIDEF", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("GET_SAFE_ZONE_SIZE", func(v, _t, _a: Array) -> Variant: return v.f32(SAFE_ZONE))
	# (x, y, &x', &y'): the point as the current SET_SCRIPT_GFX_ALIGN places it
	vm.register("GET_SCRIPT_GFX_ALIGN_POSITION", func(v, t, a: Array) -> Variant:
		var p := ScriptDrawStage.aligned(v.as_float(a[0]), v.as_float(a[1]), sd.align)
		v.store_ptr(t, a[2], v.f32(p.x))
		v.store_ptr(t, a[3], v.f32(p.y))
		return null)
	# (hud colour, &r, &g, &b, &a): hudcolor.dat's colour (gamedata/ui/hudcolours.json), 0..255 each
	vm.register("GET_HUD_COLOUR", func(v, t, a: Array) -> Variant:
		var c := GfxGameServices.hud_colour(v.as_int(a[0]))
		v.store_ptr(t, a[1], c.r8)
		v.store_ptr(t, a[2], c.g8)
		v.store_ptr(t, a[3], c.b8)
		v.store_ptr(t, a[4], c.a8)
		return null)
	# (dict, name) -> the texture's size in pixels as a vector (x, y, 0): the exported texture's index
	vm.register("GET_TEXTURE_RESOLUTION", func(v, t, a: Array) -> Variant:
		var wh := ScriptDraw.texture_size(str(v.read_string(t, a[0])), str(v.read_string(t, a[1])))
		return [v.f32(wh.x), v.f32(wh.y), v.f32(0.0)])

## The text-measuring commands (natives_ui hands their label and components over at the END_ call), with the current
## SET_TEXT_* state, which they consume like a display does:
##   * width: END_TEXT_COMMAND_GET_SCREEN_WIDTH_OF_DISPLAY_TEXT -> the widest line's width (normalised screen x);
##   * lines: END_TEXT_COMMAND_GET_NUMBER_OF_LINES_FOR_STRING(x, y) -> the lines it wraps to at (x, y) under
##     SET_TEXT_WRAP.
## Without the exported fonts the width is 0.1 and one line (what the scripts got before).
func measure(kind: String, label: String, parts: Array, x := 0.0) -> Variant:
	var c := text.duplicate()
	c.merge({"label": label, "parts": parts}, true)
	_reset_text()
	var f := ScriptDrawStage.font_of(int(c.get("font", 0)))
	if f == null:
		return 0.1 if kind == "width" else 1
	var s := ScriptDrawStage.compose_text(host, c)
	var k := ScriptDrawStage.font_k(f, float(c.get("scale", 1.0)))
	if kind == "width":
		var w := 0.0
		for line in s.split("\n"):
			w = maxf(w, ScriptDrawStage.text_width_px(f, line, k))
		return w / ScriptDrawStage.STAGE.x
	var p := ScriptDrawStage.aligned(x, 0.0, align) * ScriptDrawStage.STAGE
	var avail := ScriptDrawStage.avail_px(p.x, c.get("wrap", [0.0, 1.0]), int(c.get("just", 1)))
	return ScriptDrawStage.wrap_lines(f, s, k, avail).size()

## GET_RENDERED_CHARACTER_HEIGHT(scale, font): a line's height (normalised screen y) at that scale, the step the
## scripts multiply by their line counts for the boxes behind wrapped text.
static func char_height(scale: float, font: int) -> float:
	var f := ScriptDrawStage.font_of(font)
	if f == null:
		return scale * ScriptDrawStage.EM_PX_PER_SCALE * 1.2 / ScriptDrawStage.STAGE.y
	return ScriptDrawStage.line_height(f, ScriptDrawStage.font_k(f, scale)) / ScriptDrawStage.STAGE.y

## 'L' (76) / 'R' (82) / 'C' (67) / 'T' (84) / 'B' (66) / 'I' (73: ignore)
static func align_of(c: int) -> float:
	match c:
		76, 84:
			return -1.0
		82, 66:
			return 1.0
		67:
			return 2.0
	return 0.0

static func texture_size(dict: String, name: String) -> Vector2:
	var idx: Dictionary = GfxLibrary.tex_index(dict.to_lower())
	var wh: Variant = idx.get(name.to_lower())
	return Vector2(float(wh[0]), float(wh[1])) if wh is Array and (wh as Array).size() >= 2 else Vector2(256, 256)

func _reset_text() -> void:
	text = {"scale": 1.0, "c": Color(1, 1, 1, 1), "font": 0, "just": 1, "wrap": [0.0, 1.0], "leading": 0}

## A new script frame: the one collected is complete.
func _tick(v) -> void:
	var f := int(v.frame)
	if f != _cur_frame:
		frame = pending
		frame_no = _cur_frame
		pending = []
		_cur_frame = f

## The display-text command (natives_ui records it as a "text" UI call of kind "text": label, components, x / y).
func _on_ui(kind: String, d: Dictionary) -> void:
	if kind != "text" or str(d.get("kind", "")) != "text":
		return
	var args: Array = d.get("args", [])
	if args.size() < 2:
		return
	var vm = host.get("vm")
	if vm != null:
		_tick(vm)
	# (the VM hands floats over as their bits: as_float reads them back; a real float stays)
	var x: float = vm.as_float(args[0]) if vm != null else float(args[0])
	var y: float = vm.as_float(args[1]) if vm != null else float(args[1])
	var cmd := text.duplicate()
	cmd.merge({"k": "text", "label": str(d.get("label", "")), "parts": d.get("parts", []), "x": x,
		"y": y, "al": align, "o": order}, true)
	pending.append(cmd)
	_reset_text()

## The commands to draw now: those of the script frame just run (the VM's frame counter may already have moved on
## after its tick: one frame of slack), nothing once a frame went by in which no script drew.
func current(vm_frame: int) -> Array:
	return pending if vm_frame - _cur_frame <= 1 else []
