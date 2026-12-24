extends SceneTree
## Memory round 3 (10-31): what a car radio warm-up (GtaRadioStation.prepare: the files due within 15 s) puts in the
## audio cache, per station, sampled over an hour of each station's programme; then the 10-31 session's tune
## (radio_12_reggae and its wheel neighbours) with the big sources read whole (QC_ADPCM_FILE=0) and from their files.
## Run: Godot --headless --path . --script res://scripts/tests/probe_radio_warm_mem.gd

const Station := preload("res://scripts/audio/radio_station.gd")

func _init() -> void:
	_run.call_deferred()

func _cache_after(keys: Array, t: int, from_file: bool) -> Array:
	GtaAudioBank.big_from_file = from_file
	GtaAudioBank.trim_lru(0, 0)
	var s0 := OS.get_static_memory_usage()
	var b0 := GtaAudioBank.cached_bytes()
	var m := Station.load_manifest()
	var nodes := []
	for k in keys:
		var r: Node = Station.new()
		if r.setup(m, k, 1, 14):
			r.prepare(t)
			nodes.append(r)
	for f in GtaAudioBank._pending.keys():
		GtaAudioBank.stream(f)   # (the prefetches finished)
	var out := [(GtaAudioBank.cached_bytes() - b0) / 1048576.0, (OS.get_static_memory_usage() - s0) / 1048576.0, GtaAudioBank.largest(3)]
	for r in nodes:
		r.free()
	return out

func _run() -> void:
	if GtaAudioBank._lock == null:
		GtaAudioBank._lock = Mutex.new()   # (a --script run skips the static initialisers: test_memory_round)
	var m := Station.load_manifest()
	var big := GtaAudioBank.BIG_SOURCE_BYTES
	print("[probe_radio] station: share of an hour's warm-ups that hold a file over %d MB (and the largest)" % (big / 1048576))
	for s in m.get("stations", []):
		var r: Node = Station.new()
		if not r.setup(m, s["key"], 1, 14):
			r.free()
			continue
		r.generate_until(3600000 + 60000)
		var hits := 0
		var n := 0
		var mx := 0
		for t in range(0, 3600000, 30000):
			n += 1
			var hit := false
			for seg in r.segments:
				var st: int = int(seg["start"])
				if st > t + 15000:
					break
				if st + int(seg["dur"]) > t:
					var f := FileAccess.open(GtaAudioBank.ROOT + "/" + str(seg["file"]), FileAccess.READ)
					var sz := f.get_length() if f != null else 0
					mx = maxi(mx, sz)
					hit = hit or sz > big
			hits += 1 if hit else 0
		print("[probe_radio]   %s: %d %% (largest %.0f MB)" % [s["key"], 100 * hits / maxi(n, 1), mx / 1048576.0])
		r.free()
	for t in [60000, 900000, 1800000]:
		var keys := ["radio_12_reggae", "radio_11_talk_02", "radio_13_jazz"]
		var old := _cache_after(keys, t, false)
		var new := _cache_after(keys, t, true)
		print("[probe_radio] tune at %d s %s: read whole %.1f MB cached (static %+.1f), largest %s | from file %.1f MB (static %+.1f), largest %s" % [
			t / 1000, keys, old[0], old[1], old[2], new[0], new[1], new[2]])
	quit(0)
