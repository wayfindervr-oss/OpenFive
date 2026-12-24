class_name PtfxCurve
extends RefCounted
## One keyframe prop (ptxKeyframeProp) of the game's particle data: piecewise-linear keys over a
## 0..1 axis (particle life, effect life or an evolution value), value vec4 per key. The data's rows
## are [t, 1 / (t - t_prev), 0, 0, x, y, z, w]; between keys the value is linear in t and it holds
## beyond the first / last key.
##
## Compiled to a 33-sample table (SAMPLES + 1 rows of 4 floats) so the per-particle cost is constant;
## the table reproduces every key exactly when keys sit on 1/32 steps and is within 1/64 of the axis
## otherwise (all keyframe props are piecewise linear). One key: a constant.

const SAMPLES := 32

var keys := 0                 ## number of keys in the data (0 = the prop is empty)
var rnd := 0                  ## the prop's random index (ptxKeyframeProp.m_randomIndex)
var c := Vector4.ZERO         ## the value when constant (keys <= 1)
var table := PackedFloat32Array()

## Memory round (11-02): a curve is never changed once made, and most of the particle data's props are the same few
## (empty, constant 0 / 1, the same ramps): 20,900 PtfxCurve objects after a 12 min island drive (the largest class in
## ObjectDB). Equal curves are now one shared object (by random index, key count, value and table). QC_PTFX_SHARE=0:
## one object per prop, as before.
static var _share := OS.get_environment("QC_PTFX_SHARE") != "0"
static var _shared: Dictionary = {}   ## [rnd, keys, c, table] -> PtfxCurve
static var _share_lock := Mutex.new()
static var made := 0                  ## curves asked for (from_keys / constant)

static func _intern(o: PtfxCurve) -> PtfxCurve:
	made += 1
	if not _share or _share_lock == null:
		return o
	var k := [o.rnd, o.keys, o.c, o.table]
	_share_lock.lock()
	var have: PtfxCurve = _shared.get(k)
	if have == null:
		_shared[k] = o
		have = o
	_share_lock.unlock()
	return have

## Distinct curves held by the share table.
static func live_shared() -> int:
	return _shared.size()

static func constant(v: Vector4) -> PtfxCurve:
	var o := PtfxCurve.new()
	o.keys = 1
	o.c = v
	return _intern(o)

static func from_keys(rows: Array, random_index := 0) -> PtfxCurve:
	var o := PtfxCurve.new()
	o.rnd = random_index
	o.keys = rows.size()
	if rows.is_empty():
		return _intern(o)
	if rows.size() == 1:
		var r: Array = rows[0]
		o.c = Vector4(float(r[4]), float(r[5]), float(r[6]), float(r[7]))
		return _intern(o)
	o.table.resize((SAMPLES + 1) * 4)
	for i in SAMPLES + 1:
		var v := _eval_rows(rows, float(i) / SAMPLES)
		o.table[i * 4] = v.x
		o.table[i * 4 + 1] = v.y
		o.table[i * 4 + 2] = v.z
		o.table[i * 4 + 3] = v.w
	return _intern(o)

static func _eval_rows(rows: Array, t: float) -> Vector4:
	var first: Array = rows[0]
	if t <= float(first[0]):
		return Vector4(float(first[4]), float(first[5]), float(first[6]), float(first[7]))
	for i in range(1, rows.size()):
		var b: Array = rows[i]
		var tb := float(b[0])
		if t <= tb:
			var a: Array = rows[i - 1]
			var ta := float(a[0])
			var f := 0.0 if tb <= ta else (t - ta) / (tb - ta)
			return Vector4(lerpf(float(a[4]), float(b[4]), f), lerpf(float(a[5]), float(b[5]), f),
				lerpf(float(a[6]), float(b[6]), f), lerpf(float(a[7]), float(b[7]), f))
	var last: Array = rows[rows.size() - 1]
	return Vector4(float(last[4]), float(last[5]), float(last[6]), float(last[7]))

func is_empty() -> bool:
	return keys == 0

func at(t: float) -> Vector4:
	if keys <= 1:
		return c
	var f := clampf(t, 0.0, 1.0) * SAMPLES
	var i := mini(int(f), SAMPLES - 1)
	var u := f - i
	var j := i * 4
	return Vector4(
		lerpf(table[j], table[j + 4], u), lerpf(table[j + 1], table[j + 5], u),
		lerpf(table[j + 2], table[j + 6], u), lerpf(table[j + 3], table[j + 7], u))

## The x component only (scalar props).
func x_at(t: float) -> float:
	if keys <= 1:
		return c.x
	var f := clampf(t, 0.0, 1.0) * SAMPLES
	var i := mini(int(f), SAMPLES - 1)
	return lerpf(table[i * 4], table[i * 4 + 4], f - i)

## A min / max pair stored in x / y, blended by the particle's (or emitter's) random bias.
func range_at(t: float, bias: float) -> float:
	var v := at(t)
	return lerpf(v.x, v.y, bias)
