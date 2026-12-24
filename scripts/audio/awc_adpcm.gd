class_name GtaAdpcm
extends RefCounted
## On-device decoder for the game's own IMA ADPCM (AWC 2048-byte frames: u8 step
## index, u8 pad, s16 predictor, 2044 bytes of nibbles, low nibble first), so the
## pack can carry the source waves unchanged (no Ogg re-encode). Same rules as
## converter/gta5/audio_awc.py `_adpcm_decode`, checked bit-exact by
## scripts/audio/audio_selftest.gd. Decode cost is measured there too.

const FRAME := 2048
const FRAME_SAMPLES := 4088
const INDEX := [-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8]
const STEP := [7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
	50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230,
	253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963,
	1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327,
	3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442,
	11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794,
	32767]

## Decodes `frames` whole frames starting at frame `first` -> PackedInt32Array of samples.
static func decode_frames(src: PackedByteArray, first: int, frames: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(frames * FRAME_SAMPLES)
	var w := 0
	var idx_t: Array = INDEX
	var step_t: Array = STEP
	for f in frames:
		var pos := (first + f) * FRAME
		if pos + 4 > src.size():
			break
		var si: int = mini(src[pos], 88)
		var pred: int = src.decode_s16(pos + 2)
		var end := mini(pos + FRAME, src.size())
		for p in range(pos + 4, end):
			var b: int = src[p]
			for half in 2:
				var nib: int = (b & 15) if half == 0 else (b >> 4)
				var step: int = step_t[si]
				var diff: int = (((nib & 7) * 2 + 1) * step) >> 3
				pred = pred - diff if (nib & 8) != 0 else pred + diff
				pred = clampi(pred, -32768, 32767)
				si = clampi(si + idx_t[nib], 0, 88)
				out[w] = pred
				w += 1
	out.resize(w)
	return out
