extends SceneTree
## Vehicles and wildlife round (10-31), Self Radio at the stations' level (an optional mode, user 10-30): the stations'
## playback loudness measured from their own waves (gamedata/audio radio.json "music" tracks, the .qadp ADPCM the
## stations play), with GtaLoudness's windows and gates, plus each wave's headroom gain (GtaAudioBank.headroom_db: what
## GtaRadioStation adds when it plays it). Prints each station's mean and the mean over every song (dB, the mean of the
## songs' LUFS), the figure GtaSelfRadio levels the player's tracks to (STATION_LUFS). `-- --write` also writes it to
## gamedata/audio/radio_loudness.json (packed with the audio delta; the runtime falls back to STATION_LUFS without it).
## Run: Godot --headless --path . --script res://scripts/audio/tools/station_loudness.gd [-- --write]

const LOUD := preload("res://scripts/audio/loudness.gd")
const ADPCM := preload("res://scripts/audio/awc_adpcm.gd")
const ROOT := "res://gamedata/audio"

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var doc: Variant = JSON.parse_string(FileAccess.get_file_as_string(ROOT + "/radio.json")) if FileAccess.file_exists(ROOT + "/radio.json") else null
	if not (doc is Dictionary):
		print("skip  (no gamedata/audio/radio.json)")
		quit(0)
		return
	var bank: GDScript = load("res://scripts/audio/gta_audio_bank.gd")
	var all := []
	var per := {}
	var t0 := Time.get_ticks_msec()
	for s in doc["stations"]:
		var key := str(s.get("key", ""))
		var vals := []
		for t in s.get("tracks", {}).get("music", []):
			var file := str(t.get("file", ""))
			if file.is_empty() or not FileAccess.file_exists(ROOT + "/" + file):
				continue
			var l := _measure(ROOT + "/" + file)
			if not is_finite(l):
				continue
			var play := l + float(bank.headroom_db(file))
			vals.append(play)
			all.append(play)
		if not vals.is_empty():
			per[key] = [_mean(vals), vals.size()]
			print("     %-22s %2d songs, playback %.1f LUFS (min %.1f, max %.1f)" % [key, vals.size(), _mean(vals), vals.min(), vals.max()])
	if all.is_empty():
		print("skip  (no station music decoded)")
		quit(0)
		return
	var mean := _mean(all)
	print("[station_loudness] %d songs of %d stations: mean playback loudness %.2f LUFS (%.0f s)" % [all.size(), per.size(), mean,
		(Time.get_ticks_msec() - t0) / 1000.0])
	if "--write" in OS.get_cmdline_user_args():
		var f := FileAccess.open(ROOT + "/radio_loudness.json", FileAccess.WRITE)
		f.store_string(JSON.stringify({"version": 1, "station_lufs": mean, "songs": all.size(), "stations": per,
			"method": "GtaLoudness: BS.1770 K-weighted, gated, %d x %.0f s windows; + wave headroom" % [LOUD.WINDOWS, LOUD.WINDOW_S]}))
		f.close()
		print("[station_loudness] wrote %s/radio_loudness.json" % ROOT)
	quit(0)

static func _mean(a: Array) -> float:
	var s := 0.0
	for x in a:
		s += float(x)
	return s / maxf(float(a.size()), 1.0)

## One song's loudness (LUFS of the file's samples, before the headroom gain).
static func _measure(path: String) -> float:
	var b := FileAccess.get_file_as_bytes(path)
	if b.size() < 32 or b.slice(0, 4).get_string_from_ascii() != "QADP":
		return -INF
	var ch := b.decode_u16(6)
	var rate := b.decode_u32(8)
	var samples := b.decode_u32(12)
	var frames := b.decode_u32(16)
	var blocks := PackedFloat64Array()
	var starts := LOUD.window_starts(float(samples) / float(rate))
	for st in starts:
		var s0 := int(st * rate)
		var n := samples if starts.size() == 1 else mini(int(LOUD.WINDOW_S * rate), samples - s0)
		var f0 := s0 / ADPCM.FRAME_SAMPLES
		var f1 := mini((s0 + n) / ADPCM.FRAME_SAMPLES + 1, frames)
		var chans := []
		for c in ch:
			var base := 32 + c * frames * ADPCM.FRAME
			chans.append(ADPCM.decode_frames(b.slice(base + f0 * ADPCM.FRAME, base + f1 * ADPCM.FRAME), 0, f1 - f0))
		var a: PackedInt32Array = chans[0]
		var r: PackedInt32Array = chans[mini(1, ch - 1)]
		var off := s0 - f0 * ADPCM.FRAME_SAMPLES
		var pcm := PackedVector2Array()
		var m := mini(n, a.size() - off)
		pcm.resize(maxi(m, 0))
		for i in m:
			pcm[i] = Vector2(a[off + i] / 32768.0, r[off + i] / 32768.0)
		blocks.append_array(LOUD.blocks(pcm, float(rate)))
	return LOUD.integrated(blocks)
