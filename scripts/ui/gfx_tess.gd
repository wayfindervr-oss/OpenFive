class_name GfxTess
extends RefCounted
## Run-time tessellation for the AS2 drawing API (beginFill/lineTo/curveTo):
## the same trapezoidal y-sweep as converter/gta5/gfx_geom.py (our own code).

const EPS := 1e-6

## segs: flat [x0, y0, x1, y1, ...] directed segments; returns a triangle list.
static func triangulate(segs: PackedFloat64Array, even_odd := true) -> PackedVector2Array:
	var S: Array = []   # [xa, ya, xb, yb, w]
	for i in range(0, segs.size(), 4):
		var x0 := segs[i]
		var y0 := segs[i + 1]
		var x1 := segs[i + 2]
		var y1 := segs[i + 3]
		if absf(y1 - y0) <= EPS:
			continue
		if y0 < y1:
			S.append([x0, y0, x1, y1, 1])
		else:
			S.append([x1, y1, x0, y0, -1])
	var out := PackedVector2Array()
	if S.is_empty():
		return out
	S.sort_custom(func(a: Array, b: Array) -> bool: return a[1] < b[1])
	var ys_d := {}
	for s in S:
		ys_d[s[1]] = true
		ys_d[s[3]] = true
	var ys: Array = ys_d.keys()
	ys.sort()
	var active: Array = []
	var oi := 0
	var open: Dictionary = {}
	var k := 0
	while k < ys.size() - 1:
		var y0: float = ys[k]
		var y1: float = ys[k + 1]
		if y1 - y0 <= EPS:
			k += 1
			continue
		while oi < S.size() and S[oi][1] <= y0 + EPS:
			active.append(oi)
			oi += 1
		var keep: Array = []
		for i in active:
			if S[i][3] > y0 + EPS:
				keep.append(i)
		active = keep
		var band: Array = []
		for i in active:
			band.append([i, _x_at(S[i], y0), _x_at(S[i], y1)])
		band.sort_custom(func(a: Array, b: Array) -> bool: return a[1] + a[2] < b[1] + b[2])
		var split := INF
		for a in range(band.size() - 1):
			var ta: float = band[a][1]
			var ba: float = band[a][2]
			var tb: float = band[a + 1][1]
			var bb: float = band[a + 1][2]
			if ba > bb + EPS and ta < tb - EPS:
				var denom := (ba - ta) - (bb - tb)
				if absf(denom) > 1e-12:
					var t := (tb - ta) / denom
					var yc := y0 + t * (y1 - y0)
					if yc > y0 + EPS and yc < y1 - EPS:
						split = minf(split, yc)
		if split < INF:
			ys.insert(k + 1, split)
			continue
		var w := 0
		var cur: Dictionary = {}
		var left := -1
		var left_x := 0.0
		for b in band:
			var before := w
			w += int(S[b[0]][4])
			var inb := (before & 1) != 0 if even_odd else before != 0
			var ina := (w & 1) != 0 if even_odd else w != 0
			if not inb and ina:
				left = b[0]
				left_x = b[1]
			elif inb and not ina and left >= 0:
				var key := Vector2i(left, b[0])
				var tr: Variant = open.get(key)
				if tr == null:
					tr = [y0, left_x, b[1]]
				else:
					open.erase(key)
				cur[key] = tr
				left = -1
		for key in open.keys():
			_close(out, S, key, open[key], y0)
		open = cur
		k += 1
	for key in open.keys():
		_close(out, S, key, open[key], ys[ys.size() - 1])
	return out

static func _x_at(s: Array, y: float) -> float:
	var y0: float = s[1]
	var y1: float = s[3]
	if y1 == y0:
		return s[0]
	return s[0] + (s[2] - s[0]) * (y - y0) / (y1 - y0)

static func _close(out: PackedVector2Array, S: Array, key: Vector2i, tr: Array, yb: float) -> void:
	var yt: float = tr[0]
	if yb - yt <= EPS:
		return
	var xlt: float = tr[1]
	var xrt: float = tr[2]
	var xlb := _x_at(S[key.x], yb)
	var xrb := _x_at(S[key.y], yb)
	if xrt - xlt > EPS:
		out.append(Vector2(xlt, yt))
		out.append(Vector2(xrt, yt))
		out.append(Vector2(xlb, yb))
	if xrb - xlb > EPS:
		out.append(Vector2(xrt, yt))
		out.append(Vector2(xrb, yb))
		out.append(Vector2(xlb, yb))

static func flatten_quad(p0: Vector2, c: Vector2, p1: Vector2, tol := 0.1) -> PackedVector2Array:
	var dev := (c - (p0 + p1) * 0.5).length() * 0.5
	var n := clampi(int(ceil(sqrt(dev / tol))), 1, 64)
	var out := PackedVector2Array()
	for i in range(1, n + 1):
		var t := float(i) / n
		var u := 1.0 - t
		out.append(p0 * u * u + c * 2.0 * u * t + p1 * t * t)
	return out

static func stroke(pts: PackedVector2Array, width: float, closed: bool) -> PackedVector2Array:
	var out := PackedVector2Array()
	var hw := maxf(width, 1.0) * 0.5
	for i in pts.size() - 1:
		var a := pts[i]
		var b := pts[i + 1]
		var d := b - a
		if d.length_squared() < 1e-12:
			continue
		var nrm := Vector2(-d.y, d.x).normalized() * hw
		out.append_array(PackedVector2Array([a + nrm, b + nrm, b - nrm, a + nrm, b - nrm, a - nrm]))
	if hw > 1.0:
		var joints := pts if closed else pts
		for p in joints:
			for j in 6:
				var a0 := TAU * j / 6.0
				var a1 := TAU * (j + 1) / 6.0
				out.append(p)
				out.append(p + Vector2(cos(a0), sin(a0)) * hw)
				out.append(p + Vector2(cos(a1), sin(a1)) * hw)
	return out
