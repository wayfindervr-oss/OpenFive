extends Node
## The map's UV animations (headset round 11-02; converter/uv_anims.py, FORMATS "Headset round 11-02" item 5): the
## clips that step a shader's globalAnimUV0 / UV1 rows (the Del Perro ferris wheel's LED sheet, signs, running water).
## The pack marks those surfaces' vertices with a slot (CUSTOM1.z = -(64 + slot), build_quest_pack UVANIM_Z0); the
## map shaders read the slot's two rows from the global texture gta_uv_anim (slots x 2, RGBA float: x, y the row's
## scale / shear, z its offset, w 1 = set) and transform the UV. This node plays every clip on the game's clock,
## looped (INFERRED: all instances in step), and writes the rows whose frame changed: a few hundred floats a frame at
## most, no per-surface work. Without the table (an older pack) it does nothing and the shaders keep their UVs.

const PATH := "res://gamedata/quest/uv_anims.json"
const UVANIM_Z0 := 64

var slots: Array = []
var _img: Image
var _tex: ImageTexture
var _frame: PackedInt32Array = PackedInt32Array()
var _fps: PackedFloat32Array = PackedFloat32Array()
var clock := 0.0   ## s, the clips' time (tests set it)

## Drive perf round (11-08; the subtree 0.57-0.68 ms a frame on the headset): step() read every slot's dictionary each
## frame (four gets with a default array made each, ~100 of the 143 clips stepping a frame at ~30 fps) and wrote the
## changed rows with two Image.set_pixel each. The slots' values are kept in packed arrays at load (the same doubles)
## and the rows written into a float buffer handed to the image once a frame something changed: the same floats in the
## same texels (Color and RGBAF are both 32-bit floats). QC_OLD_UV_ANIMS=1: as before.
static var OLD := OS.get_environment("QC_OLD_UV_ANIMS") == "1"
var _nf := PackedInt32Array()       ## frames per slot
var _a := PackedFloat64Array()      ## uv0 x, y per slot
var _b := PackedFloat64Array()      ## uv1 x, y per slot
var _u: Array[PackedFloat64Array] = []
var _v: Array[PackedFloat64Array] = []
var _buf := PackedFloat32Array()    ## the image's texels (RGBA float), row 0 then row 1
var _n := 1

func _ready() -> void:
	if not FileAccess.file_exists(PATH):
		set_process(false)
		return
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
	if not d is Dictionary:
		set_process(false)
		return
	load_table(d)
	print("[uv_anims] %d clips" % slots.size())

## The table (uv_anims.json): makes the texture, registers gta_uv_anim and writes frame 0.
func load_table(d: Dictionary) -> void:
	slots = d.get("slots", [])
	var n := maxi(slots.size(), 1)
	_img = Image.create(n, 2, false, Image.FORMAT_RGBAF)
	_frame.resize(slots.size())
	_fps.resize(slots.size())
	for i in slots.size():
		var s: Dictionary = slots[i]
		var frames := int(s.get("frames", 1))
		var dur := float(s.get("duration", 0.0))
		_fps[i] = (frames - 1) / dur if dur > 0.0 and frames > 1 else 0.0
		_frame[i] = -1
	_n = n
	_nf.resize(slots.size())
	_a.resize(slots.size() * 2)
	_b.resize(slots.size() * 2)
	_u.clear()
	_v.clear()
	for i in slots.size():
		var s: Dictionary = slots[i]
		_nf[i] = int(s.get("frames", 1))
		var a: Array = s.get("uv0", [1.0, 0.0])
		var b: Array = s.get("uv1", [0.0, 1.0])
		_a[i * 2] = float(a[0])
		_a[i * 2 + 1] = float(a[1])
		_b[i * 2] = float(b[0])
		_b[i * 2 + 1] = float(b[1])
		var pu := PackedFloat64Array()
		for x in (s.get("u", [0.0]) as Array):
			pu.append(float(x))
		var pv := PackedFloat64Array()
		for x in (s.get("v", [0.0]) as Array):
			pv.append(float(x))
		_u.append(pu)
		_v.append(pv)
	_buf.resize(n * 2 * 4)
	_buf.fill(0.0)
	_tex = ImageTexture.create_from_image(_img)
	step(0.0)
	BreakableProps._set_global(&"gta_uv_anim", RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, _tex)

func _process(delta: float) -> void:
	step(delta)

## Advances the clock and writes the slots whose frame changed.
func step(delta: float) -> void:
	if not OLD:
		_step_packed(delta)
		return
	clock += delta
	var changed := false
	for i in slots.size():
		var s: Dictionary = slots[i]
		var frames := int(s.get("frames", 1))
		var f := int(fposmod(floor(clock * _fps[i]), float(maxi(frames - 1, 1)))) if frames > 1 else 0
		if f == _frame[i]:
			continue
		_frame[i] = f
		var u: Array = s.get("u", [0.0])
		var v: Array = s.get("v", [0.0])
		var a: Array = s.get("uv0", [1.0, 0.0])
		var b: Array = s.get("uv1", [0.0, 1.0])
		_img.set_pixel(i, 0, Color(float(a[0]), float(a[1]), fposmod(float(u[mini(f, u.size() - 1)]), 1.0), 1.0))
		_img.set_pixel(i, 1, Color(float(b[0]), float(b[1]), fposmod(float(v[mini(f, v.size() - 1)]), 1.0), 1.0))
		changed = true
	if changed and _tex != null:
		_tex.update(_img)

## The rows of a slot now: [UV0 (x, y, z), UV1 (x, y, z)] (tests).
func rows(i: int) -> Array:
	var p0 := _img.get_pixel(i, 0)
	var p1 := _img.get_pixel(i, 1)
	return [Vector3(p0.r, p0.g, p0.b), Vector3(p1.r, p1.g, p1.b)]

func _step_packed(delta: float) -> void:
	clock += delta
	var changed := false
	for i in _nf.size():
		var frames := _nf[i]
		var f := int(fposmod(floor(clock * _fps[i]), float(maxi(frames - 1, 1)))) if frames > 1 else 0
		if f == _frame[i]:
			continue
		_frame[i] = f
		var u := _u[i]
		var v := _v[i]
		var o0 := i * 4
		var o1 := (_n + i) * 4
		_buf[o0] = _a[i * 2]
		_buf[o0 + 1] = _a[i * 2 + 1]
		_buf[o0 + 2] = fposmod(u[mini(f, u.size() - 1)], 1.0)
		_buf[o0 + 3] = 1.0
		_buf[o1] = _b[i * 2]
		_buf[o1 + 1] = _b[i * 2 + 1]
		_buf[o1 + 2] = fposmod(v[mini(f, v.size() - 1)], 1.0)
		_buf[o1 + 3] = 1.0
		changed = true
	if changed and _tex != null:
		_img.set_data(_n, 2, false, Image.FORMAT_RGBAF, _buf.to_byte_array())
		_tex.update(_img)