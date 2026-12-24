extends SceneTree
## Memory round 3 (10-31): checks of the round's changes (FORMATS "Memory round 3 (10-31)").
##   * A big .qadp played from its file (GtaAdpcmVoice.open_file, the decode tasks reading their frames) decodes the
##     same samples as the whole file in memory (a synthetic 2-channel QADP over GtaAudioBank.BIG_SOURCE_BYTES).
##   * GtaAudioBank holds a big source's 32-byte header only (prefetch, source_bytes, cached_bytes); a small one whole;
##     QC_ADPCM_FILE=0 reads it whole (before). With the game's files: radio_11_talk_02's hour file (84 MB) the same.
##   * The streamer's squeeze keeps what the look-ahead wanted within one round of its points (_pred_round_s).
## Run: Godot --headless --path . --script res://scripts/tests/test_memory_round3.gd

const Voice := preload("res://scripts/audio/adpcm_voice.gd")
const Adpcm := preload("res://scripts/audio/awc_adpcm.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## A synthetic QADP: header + `frames` frames per channel of seeded random ADPCM bytes.
func _make_qadp(path: String, ch: int, frames: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(32 + ch * frames * Adpcm.FRAME)
	b.encode_u32(0, 0x50444151)   # "QADP"
	b.encode_u16(4, 1)
	b.encode_u16(6, ch)
	b.encode_u32(8, 32000)
	b.encode_u32(12, frames * Adpcm.FRAME_SAMPLES)
	b.encode_u32(16, frames)
	var rng := RandomNumberGenerator.new()
	rng.seed = 1031
	for i in range(32, b.size(), 4):
		b.encode_u32(i, rng.randi())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(b)
	f.close()
	return b

func _decode(data: PackedByteArray, path: String, ch: int, frames: int, first: int, n: int) -> PackedVector2Array:
	var slot := {"ready": false, "data": PackedVector2Array()}
	Voice._decode(data, ch, frames, first, n, slot, Voice.Shared.new(), path)
	return slot["data"]

func _run() -> void:
	# 1: file-backed decode == in-memory decode
	var frames := int(ceil(float(17 * 1048576) / float(2 * Adpcm.FRAME)))
	var path := ProjectSettings.globalize_path("user://mem3_big.qadp")
	var bytes := _make_qadp(path, 2, frames)
	check(bytes.size() > GtaAudioBank.BIG_SOURCE_BYTES, "synthetic QADP %.1f MB, over the big-source line" % (bytes.size() / 1048576.0))
	var same := true
	var n_cmp := 0
	for first in [0, 8, frames / 2, frames - 8, frames - 3]:
		var n := mini(8, frames - first)
		var a := _decode(bytes, "", 2, frames, first, n)
		var b := _decode(PackedByteArray(), path, 2, frames, first, n)
		same = same and a == b and a.size() == n * Adpcm.FRAME_SAMPLES
		n_cmp += a.size()
	check(same, "the file-backed voice decodes the same samples as the whole file in memory (%d samples compared, both channels)" % n_cmp)
	var v = Voice.new()
	check(v.open_file(path, bytes.slice(0, 32)) and v.channels == 2 and v.frames == frames and v._data.is_empty(),
		"open_file: header read, no frames held")
	v.free()
	DirAccess.remove_absolute(path)

	# 2: the bank holds a big source's header only (the game's files when present)
	var talk := "radio_11_talk_02/mono_bless_your_heart.qadp"
	if FileAccess.file_exists(GtaAudioBank.ROOT + "/" + talk):
		var full := FileAccess.open(GtaAudioBank.ROOT + "/" + talk, FileAccess.READ).get_length()
		var before := GtaAudioBank.cached_bytes()
		var s0 := OS.get_static_memory_usage()
		GtaAudioBank.prefetch(talk, true)
		var hb := GtaAudioBank.source_bytes(talk)
		check(hb.size() == 32 and GtaAudioBank.is_big_source(talk) and GtaAudioBank.cached_bytes() - before == 32,
			"%s (%.0f MB): the cache holds its 32-byte header (+%d bytes cached, static %+.1f MB)" % [talk, full / 1048576.0,
			GtaAudioBank.cached_bytes() - before, (OS.get_static_memory_usage() - s0) / 1048576.0])
		var p := AudioStreamPlayer.new()
		get_root().add_child(p)
		var voice: Node = GtaAudioBank.source_voice(talk, p)
		check(voice != null and String(voice.get("_path")).ends_with(talk) and (voice.get("_data") as PackedByteArray).is_empty(),
			"its voice plays from the file")
		# the same frames as the whole file read
		var whole := FileAccess.get_file_as_bytes(GtaAudioBank.ROOT + "/" + talk)
		var h := Voice.read_header(whole)
		var ok := true
		for first in [0, int(h["frames"]) / 3, int(h["frames"]) - 8]:
			ok = ok and _decode(whole, "", h["channels"], h["frames"], first, 8) == _decode(PackedByteArray(), GtaAudioBank.ROOT + "/" + talk, h["channels"], h["frames"], first, 8)
		check(ok, "%s: file-backed chunks equal the whole file's" % talk)
		whole = PackedByteArray()
		p.queue_free()
		var small := "radio_12_reggae/general__general_29.qadp"
		if FileAccess.file_exists(GtaAudioBank.ROOT + "/" + small):
			GtaAudioBank.prefetch(small, true)
			check(GtaAudioBank.source_bytes(small).size() == FileAccess.open(GtaAudioBank.ROOT + "/" + small, FileAccess.READ).get_length()
				and not GtaAudioBank.is_big_source(small), "a small source is held whole, as before")
		GtaAudioBank.big_from_file = false
		GtaAudioBank.trim_lru(0, 0)
		var talk2 := "radio_05_talk_01/mono_chakra_attack_part_1.qadp"
		if FileAccess.file_exists(GtaAudioBank.ROOT + "/" + talk2):
			GtaAudioBank.prefetch(talk2, true)
			check(GtaAudioBank.source_bytes(talk2).size() > GtaAudioBank.BIG_SOURCE_BYTES, "QC_ADPCM_FILE=0: read whole (before)")
		GtaAudioBank.big_from_file = true
		GtaAudioBank.trim_lru(0, 0)
	else:
		print("skip: the game's audio files are not here")

	# 3: the squeeze's look-ahead window
	var Streamer: GDScript = load("res://scripts/world/streamer.gd")
	var st: Node = Streamer.new()
	var r: float = st.call("_pred_round_s")
	check(is_equal_approx(r, 0.1 * (Streamer.predict_every * 3 + 1)), "the look-ahead's round: %.2f s (every %d updates x 3 points + 1)" % [r, Streamer.predict_every])
	st.free()

	print("memory round 3 tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
