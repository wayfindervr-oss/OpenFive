class_name GtaMp3Info
extends RefCounted
## MPEG audio file facts for Self Radio (the player's own MP3s): frame headers, the
## Xing / Info / VBRI header and its seek table, the LAME encoder delay / padding, ID3v2 /
## ID3v1 artist and title. Reads a few KB at the start and 128 bytes at the end of a file,
## never the whole file (some of the player's files are 500 MB mixtapes). Written from the
## public format descriptions (ISO 11172-3 / 13818-3 header layout, the Xing / LAME tag and
## VBRI notes, id3.org's ID3v2.3 / v2.4 / ID3v1 documents); nothing of the game's.
##
## info(path, full) -> Dictionary (empty when no MPEG audio is found):
##   rate, channels, version (1, 2, 25), layer (1..3), spf (samples per frame),
##   first (byte offset of the first audio frame, after the ID3v2 tag and the Xing frame),
##   end (byte offset after the last frame: before ID3v1), size, mtime,
##   frames, samples (decoded samples per channel, before the delay / padding trims),
##   duration_ms (after the trims), bitrate (kbit/s, average), cbr (bool),
##   delay, padding (LAME encoder delay / padding, 0 when no LAME tag),
##   xing_bytes, toc (Xing: 100 entries 0..255), walk_toc (full scan: 101 byte offsets at
##   every 1 % of the frames), exact (frame count from a header or a full walk, not estimated),
##   artist, title (ID3; "" when absent).

const HEAD_BYTES := 65536
## bytes read by info() so far (all threads; tests check the quick scan stays in the headers)
static var bytes_read := 0

const BR_V1 := [
	[0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448],
	[0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384],
	[0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]]
const BR_V2 := [
	[0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256],
	[0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],
	[0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]]
const SR := {1: [44100, 48000, 32000], 2: [22050, 24000, 16000], 25: [11025, 12000, 8000]}
## decoder delay of the reference decoder that the LAME delay excludes (minimp3 applies the same)
const DECODER_DELAY := 529

## Frame header at b[i..i+4] -> {version, layer, rate, channels, bitrate, spf, len, pad} or {}.
static func header(b: PackedByteArray, i: int) -> Dictionary:
	if i < 0 or i + 4 > b.size():
		return {}
	var h0 := b[i]
	var h1 := b[i + 1]
	if h0 != 0xFF or (h1 & 0xE0) != 0xE0:
		return {}
	var vbits := (h1 >> 3) & 3
	var lbits := (h1 >> 1) & 3
	if vbits == 1 or lbits == 0:
		return {}
	var version: int = [25, 0, 2, 1][vbits]
	var layer := 4 - lbits
	var h2 := b[i + 2]
	var bri := h2 >> 4
	var sri := (h2 >> 2) & 3
	if bri == 0 or bri == 15 or sri == 3:
		return {}
	var pad := (h2 >> 1) & 1
	var mode := (b[i + 3] >> 6) & 3
	var kbps: int = (BR_V1 if version == 1 else BR_V2)[layer - 1][bri]
	var rate: int = SR[version][sri]
	var spf := 384 if layer == 1 else (1152 if layer == 2 or version == 1 else 576)
	var length := 0
	if layer == 1:
		length = (12 * kbps * 1000 / rate + pad) * 4
	else:
		length = (spf / 8) * kbps * 1000 / rate + pad
	if length < 21:
		return {}
	return {"version": version, "layer": layer, "rate": rate, "channels": 1 if mode == 3 else 2,
		"bitrate": kbps, "spf": spf, "len": length, "pad": pad, "mode": mode}

## Same stream: version, layer and rate agree (the sync check used when resyncing).
static func same_stream(a: Dictionary, b: Dictionary) -> bool:
	return not a.is_empty() and not b.is_empty() and a["version"] == b["version"] \
		and a["layer"] == b["layer"] and a["rate"] == b["rate"]

## First offset >= `from` holding a frame whose next two frames chain on (a false sync in
## the audio data almost never does), or -1.
static func sync(b: PackedByteArray, from: int, need := 3) -> int:
	var i := maxi(from, 0)
	var n := b.size()
	while i + 4 <= n:
		i = b.find(0xFF, i)
		if i < 0 or i + 4 > n:
			return -1
		var h := header(b, i)
		if not h.is_empty():
			var j := i + int(h["len"])
			var ok := true
			var k := 1
			while k < need:
				if j + 4 > n:
					break   # the buffer ends: accept what chained so far
				var h2 := header(b, j)
				if not same_stream(h, h2):
					ok = false
					break
				j += int(h2["len"])
				k += 1
			if ok:
				return i
		i += 1
	return -1

static func _synchsafe(b: PackedByteArray, i: int) -> int:
	return ((b[i] & 0x7F) << 21) | ((b[i + 1] & 0x7F) << 14) | ((b[i + 2] & 0x7F) << 7) | (b[i + 3] & 0x7F)

static func _be32(b: PackedByteArray, i: int) -> int:
	return (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]

## Size of an ID3v2 tag at the start of `b` (header + body + footer), 0 when none.
static func id3v2_size(b: PackedByteArray) -> int:
	if b.size() < 10 or b[0] != 0x49 or b[1] != 0x44 or b[2] != 0x33:
		return 0
	return 10 + _synchsafe(b, 6) + (10 if (b[5] & 0x10) != 0 else 0)

static func latin1(b: PackedByteArray) -> String:
	var s := ""
	for c in b:
		if c == 0:
			break
		s += char(c)
	return s

## An ID3 text field's bytes (after the encoding byte) -> String.
static func id3_text(enc: int, b: PackedByteArray) -> String:
	match enc:
		1, 2:
			var be := enc == 2
			var start := 0
			if b.size() >= 2 and b[0] == 0xFE and b[1] == 0xFF:
				be = true
				start = 2
			elif b.size() >= 2 and b[0] == 0xFF and b[1] == 0xFE:
				be = false
				start = 2
			var u := PackedByteArray()
			var i := start
			while i + 1 < b.size():
				var lo := b[i + 1] if be else b[i]
				var hi := b[i] if be else b[i + 1]
				if lo == 0 and hi == 0:
					break
				u.append(lo)
				u.append(hi)
				i += 2
			return u.get_string_from_utf16().strip_edges()
		3:
			var z := b.find(0)
			return (b.slice(0, z) if z >= 0 else b).get_string_from_utf8().strip_edges()
	return latin1(b).strip_edges()

## ID3v2 (v2.2 / v2.3 / v2.4) artist and title from the tag at the start of `b`.
static func id3v2_tags(b: PackedByteArray) -> Dictionary:
	var out := {}
	var total := id3v2_size(b)
	if total == 0:
		return out
	var major := b[3]
	var flags := b[5]
	var end := mini(10 + _synchsafe(b, 6), b.size())
	var i := 10
	if (flags & 0x40) != 0 and major >= 3 and i + 4 <= end:   # extended header
		i += (_synchsafe(b, i) if major == 4 else _be32(b, i) + 4)
	var want := {"TPE1": "artist", "TIT2": "title", "TP1": "artist", "TT2": "title"}
	while i + (6 if major == 2 else 10) <= end:
		var fid := ""
		var sz := 0
		var hdr := 10
		if major == 2:
			fid = latin1(b.slice(i, i + 3))
			sz = (b[i + 3] << 16) | (b[i + 4] << 8) | b[i + 5]
			hdr = 6
		else:
			fid = latin1(b.slice(i, i + 4))
			sz = _synchsafe(b, i + 4) if major == 4 else _be32(b, i + 4)
		if fid.is_empty() or b[i] == 0 or sz <= 0:
			break
		if want.has(fid) and i + hdr + sz <= end and not out.has(want[fid]):
			var body := b.slice(i + hdr, i + hdr + sz)
			if body.size() >= 1:
				var t := id3_text(body[0], body.slice(1))
				if not t.is_empty():
					out[want[fid]] = t
		i += hdr + sz
	return out

## Facts of one file (see the class doc). `full`: walk every frame header when the file's
## length cannot be read from a header (VBR without a Xing / VBRI frame), which gives the
## exact length and a seek table; otherwise the CBR estimate is kept.
static func info(path: String, full := false) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var size := f.get_length()
	var head := f.get_buffer(mini(HEAD_BYTES, size))
	bytes_read += head.size()
	var tag_size := id3v2_size(head)
	if tag_size > head.size() - 4096 and tag_size < size:
		# a large tag (cover art): read the tag for the text, then the audio after it
		f.seek(0)
		var tag := f.get_buffer(mini(tag_size, 1 << 20))
		bytes_read += tag.size()
		var tags := id3v2_tags(tag)
		f.seek(tag_size)
		head = f.get_buffer(mini(HEAD_BYTES, size - tag_size))
		bytes_read += head.size()
		var r := _audio_info(f, head, tag_size, size, full)
		if not r.is_empty():
			r.merge(tags, true)
		return _finish(f, r, path)
	var r2 := _audio_info(f, head.slice(tag_size), tag_size, size, full)
	if not r2.is_empty():
		r2.merge(id3v2_tags(head), true)
	return _finish(f, r2, path)

static func _finish(f: FileAccess, r: Dictionary, path: String) -> Dictionary:
	if r.is_empty():
		f.close()
		return r
	# ID3v1 at the very end: the audio ends before it; its fields fill what ID3v2 left empty
	var size := f.get_length()
	if size >= 128:
		f.seek(size - 128)
		var t := f.get_buffer(128)
		bytes_read += t.size()
		if t.size() == 128 and t[0] == 0x54 and t[1] == 0x41 and t[2] == 0x47:
			r["end"] = mini(int(r["end"]), size - 128)
			if not r.has("title"):
				var ti := latin1(t.slice(3, 33)).strip_edges()
				if not ti.is_empty():
					r["title"] = ti
			if not r.has("artist"):
				var ar := latin1(t.slice(33, 63)).strip_edges()
				if not ar.is_empty():
					r["artist"] = ar
	f.close()
	r["size"] = size
	r["mtime"] = FileAccess.get_modified_time(path)
	if not r.has("artist"):
		r["artist"] = ""
	if not r.has("title"):
		r["title"] = ""
	return r

static func _audio_info(f: FileAccess, b: PackedByteArray, base: int, size: int, full: bool) -> Dictionary:
	var at := sync(b, 0)
	if at < 0:
		return {}
	var h := header(b, at)
	var r := {"rate": h["rate"], "channels": h["channels"], "version": h["version"], "layer": h["layer"],
		"spf": h["spf"], "first": base + at, "end": size, "delay": 0, "padding": 0, "frames": 0,
		"xing_bytes": 0, "toc": [], "walk_toc": [], "exact": false, "cbr": true, "bitrate": h["bitrate"]}
	# Xing / Info (+ LAME) in the first frame: side info is 32 / 17 (MPEG-1) or 17 / 9 bytes
	var side := (32 if h["channels"] == 2 else 17) if h["version"] == 1 else (17 if h["channels"] == 2 else 9)
	var x := at + 4 + side
	if h["layer"] == 3 and x + 8 <= b.size():
		var magic := latin1(b.slice(x, x + 4))
		if magic == "Xing" or magic == "Info":
			var flags := _be32(b, x + 4)
			var p := x + 8
			if flags & 1:
				r["frames"] = _be32(b, p)
				r["exact"] = true
				p += 4
			if flags & 2:
				r["xing_bytes"] = _be32(b, p)
				p += 4
			if flags & 4:
				r["toc"] = Array(b.slice(p, p + 100))
				p += 100
			if flags & 8:
				p += 4
			r["cbr"] = magic == "Info"
			# LAME tag: 9-byte version string, then delay / padding 12 + 12 bits at +21
			if p + 24 <= b.size() and latin1(b.slice(p, p + 4)) in ["LAME", "Lavf", "Lavc", "GOGO"]:
				r["delay"] = (b[p + 21] << 4) | (b[p + 22] >> 4)
				r["padding"] = ((b[p + 22] & 0x0F) << 8) | b[p + 23]
			r["first"] = base + at + int(h["len"])   # the tag frame is not audio
	var v := at + 4 + 32
	if h["layer"] == 3 and v + 18 <= b.size() and latin1(b.slice(v, v + 4)) == "VBRI":
		r["xing_bytes"] = _be32(b, v + 10)
		r["frames"] = _be32(b, v + 14)
		r["exact"] = true
		r["cbr"] = false
		r["delay"] = (b[v + 6] << 8) | b[v + 7]
		r["first"] = base + at + int(h["len"])
	# bitrate over the first frames (the audio after the tag frame)
	var i := int(r["first"]) - base
	var n := 0
	var bytes := 0
	var rates := {}
	while n < 400:
		var hh := header(b, i)
		if not same_stream(h, hh):
			break
		bytes += int(hh["len"])
		rates[hh["bitrate"]] = true
		i += int(hh["len"])
		n += 1
	if n == 0:
		return {}
	if rates.size() > 1:
		r["cbr"] = false
	var avg_len := float(bytes) / float(n)
	r["avg_len"] = avg_len
	var audio_bytes := size - int(r["first"])
	if int(r["frames"]) <= 0:
		r["frames"] = int(round(float(audio_bytes) / avg_len))
	if full and not bool(r["exact"]):
		_walk(f, r)
	_lengths(r)
	return r

static func _lengths(r: Dictionary) -> void:
	r["samples"] = int(r["frames"]) * int(r["spf"])
	var trim := 0
	if int(r["delay"]) > 0 or int(r["padding"]) > 0:
		trim = int(r["delay"]) + DECODER_DELAY + maxi(int(r["padding"]) - DECODER_DELAY, 0)
	r["duration_ms"] = int(float(maxi(int(r["samples"]) - trim, 0)) * 1000.0 / float(r["rate"]))
	var secs := float(r["samples"]) / float(r["rate"])
	if secs > 0.0:
		r["bitrate"] = int(round(float(int(r["end"]) - int(r["first"])) * 8.0 / secs / 1000.0))

## Full scan: every frame header from the first audio frame to the end (1 MB reads), the
## exact frame count and a 101-point byte table at every 1 % of the frames.
static func _walk(f: FileAccess, r: Dictionary) -> void:
	var offsets := PackedInt64Array()
	var pos := int(r["first"])
	var frames := 0
	var ref := {"version": r["version"], "layer": r["layer"], "rate": r["rate"]}
	var block := 1 << 20
	var end := int(r["end"])
	while pos + 4 <= end:
		f.seek(pos)
		var b := f.get_buffer(mini(block, end - pos))
		bytes_read += b.size()
		if b.size() < 4:
			break
		var last := b.size() < block
		var i := 0
		while i + 4 <= b.size():
			var h := header(b, i)
			if same_stream(ref, h):
				if frames % 64 == 0:
					offsets.append(pos + i)
				frames += 1
				i += int(h["len"])
				continue
			# lost sync (junk inside the stream): find the next chained frame
			var s := sync(b, i + 1)
			if s < 0:
				i = b.size() if last else maxi(b.size() - 4096, i + 1)
				break
			i = s
		if last:
			break
		pos += maxi(i, 1)
	r["frames"] = frames
	r["exact"] = true
	if frames > 0 and offsets.size() > 0:
		var toc: Array = []
		for k in 101:
			var fi := mini(int(float(frames) * k / 100.0) / 64, offsets.size() - 1)
			toc.append(offsets[fi])
		r["walk_toc"] = toc

## Byte offset to start reading at for `ms` into the track (a frame boundary near it after
## a resync), from the full-scan table, the Xing table or the CBR line.
static func byte_for_ms(r: Dictionary, ms: int) -> int:
	var dur := maxf(float(int(r["samples"])) * 1000.0 / float(r["rate"]), 1.0)
	var frac := clampf(float(ms) / dur, 0.0, 1.0)
	var first := int(r["first"])
	var end := int(r["end"])
	var wt: Array = r.get("walk_toc", [])
	if wt.size() == 101:
		var k := frac * 100.0
		var a := int(floor(k))
		var bb := mini(a + 1, 100)
		return int(lerpf(float(wt[a]), float(wt[bb]), k - a))
	var toc: Array = r.get("toc", [])
	if toc.size() == 100 and int(r.get("xing_bytes", 0)) > 0:
		var k2 := frac * 100.0
		var a2 := mini(int(floor(k2)), 99)
		var fa := float(toc[a2])
		var fb := float(toc[a2 + 1]) if a2 < 99 else 256.0
		var t := lerpf(fa, fb, k2 - a2) / 256.0
		return first + int(t * float(r["xing_bytes"]))
	return first + int(frac * float(end - first))
