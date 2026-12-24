class_name GtaEngineDistant
extends Node3D
## The cheap traffic engine for cars beyond the few full granular engines (GtaEngineAudio): one
## looping AudioStreamPlayer3D per car and no per-sample script work. The engine's own NPC
## exhaust accel bank is cut, once per model, to LOOP_GRAINS consecutive engine cycles starting at
## the grain nearest LOOP_REVS (a whole number of cycles: the loop joins in phase). Godot's mixer
## resamples it: pitch_scale = the car's cycle frequency / the loop's. Revs come from the car's
## motion and the handling's gear speeds, as the full engine's traffic path. Level: the bank's
## volume, the engine's category chain, TRIM / NPC trim as GtaEngineAudio, x DISTANT_TRIM_DB.
## Cost (round 11, measured): see FORMATS "Audio round 11".

const Bank := preload("res://scripts/audio/gta_audio_bank.gd")
const EngineG := preload("res://scripts/audio/engine_granular.gd")
const LOOP_GRAINS := 24
const LOOP_REVS := 0.35          ## revs (0..1 above idle) the loop is cut at
const DISTANT_TRIM_DB := 0.0     ## FITTED against the full engine at the same revs (round 11)

static var _loops: Dictionary = {}   # model -> {stream, hz, db}

var model := ""
var _player: AudioStreamPlayer3D
var _loop: Dictionary = {}
var _lo := 14.0
var _hi := 56.0
var _prev := Vector3.ZERO
var _have := false
var _speed := 0.0

static func _cut(engines: Dictionary, m: String) -> Dictionary:
	if _loops.has(m):
		return _loops[m]
	var d := cut_with(engines, m, EngineG._bank_tables)
	_loops[m] = d
	return d

## Stability round 7: forgets a model's loop (its vehicle template was evicted; players keep their stream).
static func drop_loop(m: String) -> void:
	_loops.erase(m)

## The prepared loop of a model (EngineG.prepare_model's worker result; null: none prepared).
static func store_loop(m: String, d: Variant) -> void:
	if d is Dictionary and not _loops.has(m):
		if not (d as Dictionary).is_empty() and not bool(d.get("has_cat", true)):
			d["db"] = float(d["db"]) + Bank.category_db(int(d["cat"]))
			d["has_cat"] = true
		_loops[m] = d

## The loop of a model (pure: a worker may call it, with_category false: the category chain's static cache is
## main-thread only, store_loop adds it); `tables`: bank file -> EngineG.bank_tables (the bank's
## float samples are decoded here when absent).
static func cut_with(engines: Dictionary, m: String, tables: Dictionary, with_category := true) -> Dictionary:
	var e: Dictionary = engines.get(m, {})
	var src: Dictionary = e.get("npc", e)
	var b: Dictionary = src.get("banks", {}).get("exhaust_accel", src.get("banks", {}).get("engine_accel", {}))
	if b.is_empty():
		return {}
	var pcm: PackedFloat32Array = (tables[b["file"]]["pcm"] as PackedFloat32Array) if tables.has(b["file"]) else Bank.pcm(b["file"])
	var gr: Array = b["grains"]
	var clocks: Array = src["clocks"]
	var lo := float(clocks[0][0])
	var hi := float(clocks[0][1])
	var want := lo + LOOP_REVS * (hi - lo)
	var best := 0
	for i in gr.size() - LOOP_GRAINS - 1:
		if absf(float(gr[i][1]) - want) < absf(float(gr[best][1]) - want):
			best = i
	var a := int(gr[best][0])
	var z := int(gr[mini(best + LOOP_GRAINS, gr.size() - 1)][0])
	if pcm.is_empty() or z <= a:
		return {}
	var data := PackedByteArray()
	data.resize((z - a) * 2)
	for i in z - a:
		data.encode_s16(i * 2, int(clampf(pcm[a + i], -1.0, 1.0) * 32767.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = int(b.get("rate", 48000))
	w.data = data
	w.loop_mode = AudioStreamWAV.LOOP_FORWARD
	w.loop_begin = 0
	w.loop_end = z - a
	var hd: Dictionary = e.get("header", {})
	var st: Dictionary = e.get("settings", {})
	var db := float(b["volume_mb"]) / 100.0 + Bank.headroom_db(b["file"]) + float(st.get("master_volume", 0)) / 100.0 \
		+ float(hd.get("volume", 0)) / 100.0 + (Bank.category_db(int(hd.get("category", 0))) if with_category else 0.0) \
		+ (float(st.get("exhaust_vol_pre", 0)) + float(st.get("exhaust_vol_post", 0))) / 100.0 \
		+ EngineG.TRIM_DB + EngineG.NPC_TRIM_DB + DISTANT_TRIM_DB
	return {"stream": w, "hz": float(gr[best][1]), "db": db, "lo": lo, "hi": hi, "cat": int(hd.get("category", 0)),
		"has_cat": with_category}

func setup(engines: Dictionary, p_model: String) -> bool:
	model = p_model
	_loop = _cut(engines, p_model)
	if _loop.is_empty():
		return false
	_lo = float(_loop["lo"])
	_hi = float(_loop["hi"])
	_player = AudioBuses.setup_3d(AudioStreamPlayer3D.new())
	_player.stream = _loop["stream"]
	_player.unit_size = EngineG.NPC_UNIT
	_player.max_db = 0.0
	_player.max_distance = 250.0
	_player.bus = AudioBuses.bus("SFX")
	_player.volume_db = float(_loop["db"])
	add_child(_player)
	_player.play(randf() * maxf(_player.stream.get_length() - 0.05, 0.0))
	return true

func _process(dt: float) -> void:
	if _player == null or dt <= 0.0:
		return
	var host := get_parent() as GtaVehicle
	if host == null:
		return
	var p := host.global_position
	if _have:
		_speed = lerpf(_speed, p.distance_to(_prev) / dt, clampf(dt * 4.0, 0.0, 1.0))
	_prev = p
	_have = true
	var rf := 0.0
	if host.hd != null:
		var gear := 0
		while gear < host.hd.gears - 1 and _speed > host.hd.gear_top_speed(gear) * 0.9:
			gear += 1
		rf = _speed / maxf(host.hd.gear_top_speed(gear), 0.1)
	var rpm := clampf(maxf(rf, EngineG.IDLE_RPM), EngineG.IDLE_RPM, 1.0)
	var rev01 := (rpm - EngineG.IDLE_RPM) / (1.0 - EngineG.IDLE_RPM)
	_player.pitch_scale = clampf((_lo + rev01 * (_hi - _lo)) / float(_loop["hz"]), 0.25, 4.0)
	# a standing car: as the full NPC engine (GtaEngineAudio.NPC_IDLE_DB, round 12) - the loop is the
	# accel bank, so a queue at the lights held the 63-100 Hz band +20 dB over the game
	_player.volume_db = float(_loop["db"]) + EngineG.NPC_IDLE_DB * clampf(1.0 - _speed / EngineG.NPC_IDLE_SPEED, 0.0, 1.0)
