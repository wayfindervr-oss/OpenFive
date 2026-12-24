class_name GfxTextFmt
extends RefCounted
## A run's text format (Flash TextFormat values, pixels).

var font := "$Font2"
var size := 12.0
var color := Color.BLACK
var bold := false
var italic := false
var underline := false
var align := "left"
var left_margin := 0.0
var right_margin := 0.0
var indent := 0.0
var leading := 0.0
var letter_spacing := 0.0
var kerning := false
var url := ""
var _font_obj: GfxFont = null
var _font_key := ""

func copy() -> GfxTextFmt:
	var f := GfxTextFmt.new()
	f.font = font
	f.size = size
	f.color = color
	f.bold = bold
	f.italic = italic
	f.underline = underline
	f.align = align
	f.left_margin = left_margin
	f.right_margin = right_margin
	f.indent = indent
	f.leading = leading
	f.letter_spacing = letter_spacing
	f.kerning = kerning
	f.url = url
	f._font_obj = _font_obj
	f._font_key = _font_key
	return f

func font_obj() -> GfxFont:
	if _font_obj == null or _font_key != font:
		_font_key = font
		_font_obj = GfxLibrary.font(font)
		if _font_obj == null:
			_font_obj = GfxLibrary.default_font()
	return _font_obj

func same_as(o: GfxTextFmt) -> bool:
	return font == o.font and size == o.size and color == o.color and bold == o.bold and italic == o.italic \
		and underline == o.underline and align == o.align and left_margin == o.left_margin \
		and right_margin == o.right_margin and indent == o.indent and leading == o.leading \
		and letter_spacing == o.letter_spacing and kerning == o.kerning and url == o.url

static func align_name(i: int) -> String:
	return ["left", "right", "center", "justify"][clampi(i, 0, 3)]
