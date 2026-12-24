class_name GfxCxform
extends RefCounted
## SWF colour transform: out = in * mul + add (channels 0..1; add in 0..1 units
## of 255). Concatenation: parent applied after child.

var mul := Color(1, 1, 1, 1)
var add := Color(0, 0, 0, 0)

static func from_array(a: Array) -> GfxCxform:
	var c := GfxCxform.new()
	c.mul = Color(a[0], a[1], a[2], a[3])
	c.add = Color(a[4] / 255.0, a[5] / 255.0, a[6] / 255.0, a[7] / 255.0)
	return c

func copy() -> GfxCxform:
	var c := GfxCxform.new()
	c.mul = mul
	c.add = add
	return c

func is_identity() -> bool:
	return mul == Color(1, 1, 1, 1) and add == Color(0, 0, 0, 0)

## parent.concat: result(x) = parent(child(x))
static func concat(parent: GfxCxform, child: GfxCxform) -> GfxCxform:
	var c := GfxCxform.new()
	c.mul = Color(parent.mul.r * child.mul.r, parent.mul.g * child.mul.g, parent.mul.b * child.mul.b, parent.mul.a * child.mul.a)
	c.add = Color(parent.mul.r * child.add.r + parent.add.r, parent.mul.g * child.add.g + parent.add.g,
		parent.mul.b * child.add.b + parent.add.b, parent.mul.a * child.add.a + parent.add.a)
	return c

func apply(col: Color) -> Color:
	return Color(clampf(col.r * mul.r + add.r, 0.0, 1.0), clampf(col.g * mul.g + add.g, 0.0, 1.0),
		clampf(col.b * mul.b + add.b, 0.0, 1.0), clampf(col.a * mul.a + add.a, 0.0, 1.0))
