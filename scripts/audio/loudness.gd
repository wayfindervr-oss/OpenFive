class_name GtaLoudness
extends RefCounted
## Loudness of a piece of music (vehicles and wildlife round 10-31: Self Radio at the stations' level, an optional mode
## the user asked for on 10-30; FORMATS "Optional modes (not 1:1)"). ITU-R BS.1770 integrated loudness (K-weighting:
## the spec's high shelf and high pass, their coefficients derived for the file's rate the way pyloudnorm does; 400 ms
## blocks, the -70 LUFS absolute and -10 LU relative gates) over WINDOWS windows of WINDOW_S seconds spread between
## 10 % and 90 % of the track (the whole of it when shorter): a sample of the track, not every block, so a scan of the
## player's library stays a background job on the headset. The stations' reference (scripts/audio/tools/
## station_loudness.gd) is measured from their own waves with the same windows and the same code.
## Blocks do not overlap (the spec's 75 % overlap changes the figure by a few tenths of a dB on music; INFERRED).

const WINDOWS := 6
const WINDOW_S := 3.0
const BLOCK_S := 0.4
const ABS_GATE := -70.0
const REL_GATE := -10.0

## The two K-weighting biquads at `rate` (Hz): [[b0, b1, b2, a1, a2], [b0, b1, b2, a1, a2]].
static func k_filters(rate: float) -> Array:
	# stage 1: high shelf, +3.999843853973347 dB at 1681.974450955533 Hz, Q 0.7071752369554196
	var g := 3.999843853973347
	var q := 0.7071752369554196
	var fc := 1681.974450955533
	var a := pow(10.0, g / 40.0)
	var w0 := TAU * fc / rate
	var alpha := sin(w0) / (2.0 * q)
	var cw := cos(w0)
	var sa := 2.0 * sqrt(a) * alpha
	var b0 := a * ((a + 1.0) + (a - 1.0) * cw + sa)
	var b1 := -2.0 * a * ((a - 1.0) + (a + 1.0) * cw)
	var b2 := a * ((a + 1.0) + (a - 1.0) * cw - sa)
	var a0 := (a + 1.0) - (a - 1.0) * cw + sa
	var a1 := 2.0 * ((a - 1.0) - (a + 1.0) * cw)
	var a2 := (a + 1.0) - (a - 1.0) * cw - sa
	var shelf := [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
	# stage 2: high pass at 38.13547087602444 Hz, Q 0.5003270373238773
	q = 0.5003270373238773
	fc = 38.13547087602444
	w0 = TAU * fc / rate
	alpha = sin(w0) / (2.0 * q)
	cw = cos(w0)
	a0 = 1.0 + alpha
	var hp := [(1.0 + cw) / 2.0 / a0, -(1.0 + cw) / a0, (1.0 + cw) / 2.0 / a0, -2.0 * cw / a0, (1.0 - alpha) / a0]
	return [shelf, hp]

## The K-weighted mean square of each whole BLOCK_S block of `pcm` (stereo frames at `rate`), the channels summed
## (L and R weigh 1). The filters start from rest; the first block's start is the filter's settling.
static func blocks(pcm: PackedVector2Array, rate: float) -> PackedFloat64Array:
	var f := k_filters(rate)
	var s0: Array = f[0]
	var s1: Array = f[1]
	var b0 := float(s0[0]); var b1 := float(s0[1]); var b2 := float(s0[2]); var a1 := float(s0[3]); var a2 := float(s0[4])
	var c0 := float(s1[0]); var c1 := float(s1[1]); var c2 := float(s1[2]); var d1 := float(s1[3]); var d2 := float(s1[4])
	# direct form I, per channel: x1 x2 (input), y1 y2 (stage 1 out), z1 z2 (stage 2 out)
	var lx1 := 0.0; var lx2 := 0.0; var ly1 := 0.0; var ly2 := 0.0; var lz1 := 0.0; var lz2 := 0.0
	var rx1 := 0.0; var rx2 := 0.0; var ry1 := 0.0; var ry2 := 0.0; var rz1 := 0.0; var rz2 := 0.0
	var n := int(BLOCK_S * rate)
	var out := PackedFloat64Array()
	var acc := 0.0
	var k := 0
	for v in pcm:
		var x := v.x
		var y := b0 * x + b1 * lx1 + b2 * lx2 - a1 * ly1 - a2 * ly2
		var z := c0 * y + c1 * ly1 + c2 * ly2 - d1 * lz1 - d2 * lz2
		lx2 = lx1; lx1 = x; ly2 = ly1; ly1 = y; lz2 = lz1; lz1 = z
		x = v.y
		var yr := b0 * x + b1 * rx1 + b2 * rx2 - a1 * ry1 - a2 * ry2
		var zr := c0 * yr + c1 * ry1 + c2 * ry2 - d1 * rz1 - d2 * rz2
		rx2 = rx1; rx1 = x; ry2 = ry1; ry1 = yr; rz2 = rz1; rz1 = zr
		acc += z * z + zr * zr
		k += 1
		if k >= n:
			out.append(acc / float(n))
			acc = 0.0
			k = 0
	return out

static func block_lufs(ms: float) -> float:
	return -0.691 + 10.0 * log(maxf(ms, 1e-12)) / log(10.0)

## Integrated loudness (LUFS) of the blocks' mean squares, gated; -INF when nothing passes the gates.
static func integrated(ms: PackedFloat64Array) -> float:
	var sum := 0.0
	var n := 0
	for m in ms:
		if block_lufs(m) > ABS_GATE:
			sum += m
			n += 1
	if n == 0:
		return -INF
	var rel := block_lufs(sum / n) + REL_GATE
	sum = 0.0
	n = 0
	for m in ms:
		var l := block_lufs(m)
		if l > ABS_GATE and l > rel:
			sum += m
			n += 1
	return block_lufs(sum / n) if n > 0 else -INF

## The windows' starts (s) for a track `length_s` long: WINDOWS of WINDOW_S spread over 10-90 % ([0] when shorter).
static func window_starts(length_s: float) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	if length_s <= WINDOWS * WINDOW_S * 1.5:
		out.append(0.0)
		return out
	var a := length_s * 0.1
	var b := length_s * 0.9 - WINDOW_S
	for i in WINDOWS:
		out.append(a + (b - a) * float(i) / float(WINDOWS - 1))
	return out
