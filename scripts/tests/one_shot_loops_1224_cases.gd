extends RefCounted
## The checks of test_one_shot_loops_1224.gd (loaded by it once the autoloads exist): a sound played once never leaves a looping player behind. Synthetic sounds and waves only.
## (QC_OLD_ONE_SHOT_LOOPS=1: the old way; the counts then show the leak, the checks that name it fail.)

const Graph := preload("res://scripts/audio/sound_graph.gd")
const Voice := preload("res://scripts/audio/sound_voice.gd")
const Bank := preload("res://scripts/audio/gta_audio_bank.gd")
const Ambience := preload("res://scripts/audio/ambient_zones.gd")

const SOUNDS := {
	# an impact: a wave and a continuous synth under an envelope (hold 80 ms, release 20 ms)
	"00000001": {"type": "MultitrackSound", "header": {}, "children": ["00000002", "00000003"]},
	"00000002": {"type": "SimpleSound", "header": {}, "children": [], "file": "t/hit.wav"},
	"00000003": {"type": "EnvelopeSound", "header": {}, "children": ["00000004"], "attack": 0, "decay": 0, "hold": 80, "release": 20},
	"00000004": {"type": "ModularSynthSound", "header": {}, "children": [], "files": ["t/noise.wav"], "loops": true},
	# a loop nothing ends
	"00000005": {"type": "LoopingSound", "header": {}, "children": ["00000002"]},
	# a wave's loop under an envelope
	"00000006": {"type": "EnvelopeSound", "header": {}, "children": ["00000005"], "attack": 0, "decay": 0, "hold": 80, "release": 20},
}

var tree: SceneTree
var root: Window
var fails := 0
var oks := 0

func check(cond: bool, what: String) -> void:
	if cond:
		oks += 1
		print("ok   ", what)
	else:
		fails += 1
		printerr("FAIL: ", what)

func _wave(n: int) -> AudioStreamWAV:
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = 48000
	var d := PackedByteArray()
	d.resize(n * 2)
	w.data = d
	return w

func _loops_under(n: Node) -> int:
	var c := 0
	for k in n.get_children():
		if (k is AudioStreamPlayer3D or k is AudioStreamPlayer) and not k.is_queued_for_deletion():
			c += 1
	return c

func _wait(s: float) -> void:
	await tree.create_timer(s).timeout

func run(t: SceneTree) -> int:
	tree = t
	root = t.root
	Bank._loaded = true
	Bank._weapons_loaded = true
	for f in [["t/hit.wav", 2400], ["t/noise.wav", 9600]]:
		Bank._streams[f[0]] = _wave(f[1])
		Bank._waves[f[0]] = {"rate": 48000, "channels": 1, "samples": f[1], "headroom": 0}
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	Graph.one_shot = true
	var v: Array = Graph.resolve(SOUNDS, "00000003", rng)
	check(v.size() == 1 and bool(v[0]["loop"]) and is_equal_approx(float(v[0].get("life_s", -1.0)), 0.1), "one-shot: a synth under an envelope carries its life: %s" % [v])
	check(is_equal_approx(float(v[0].get("rel_s", -1.0)) if not v.is_empty() else -1.0, 0.02), "... and its release")
	check(Graph.resolve(SOUNDS, "00000004", rng).is_empty(), "one-shot: a continuous synth with no envelope is dropped, as a wave's loop is")
	Graph.one_shot = false
	v = Graph.resolve(SOUNDS, "00000003", rng)
	check(not v[0].has("life_s") and is_equal_approx(float(v[0].get("env_s", -1.0)), 0.1), "outside the one-shot mode the life goes along as env_s only (beds and drives as before)")

	# played: twenty impacts leave nothing (the first ones before the pool and its ticker exist)
	var host := Node3D.new()
	root.add_child(host)
	for mode in [true, false]:
		for i in 20:
			Graph.one_shot = mode
			Voice.play(SOUNDS, "00000001", host, Vector3(1, 0, 0))
			Voice.play(SOUNDS, "00000006", host, null)
			Graph.one_shot = false
			if i % 5 == 4:
				await tree.process_frame
		var most := _loops_under(host)
		await _wait(0.6)
		check(most > 0, "%s: the enveloped loops do play (%d)" % ["one-shot" if mode else "plain play", most])
		check(_loops_under(host) == 0, "%s: none left after their envelopes (%d)" % ["one-shot" if mode else "plain play", _loops_under(host)])
	check(Voice.play(SOUNDS, "00000005", host, Vector3.ZERO).is_empty(), "a loop with no end, not asked for as a loop: not played")
	var asked: Array = Voice.play(SOUNDS, "00000006", host, Vector3.ZERO, true)
	await _wait(0.4)
	check(asked.size() == 1 and is_instance_valid(asked[0]) and asked[0].playing, "asked for as a loop (a siren, a scrape): plays until its caller stops it")
	Voice.stop(asked)

	# an ambience rule judged a one-shot that fires a loop becomes a bed, with no voice left over
	var amb: Node3D = Ambience.new()
	root.add_child(amb)
	amb.data = {"zones": [], "rules": {}, "emitters": [], "directional": {}, "sounds": SOUNDS}
	var lis := Node3D.new()
	root.add_child(lis)
	amb.listener = lis
	var rule := {"sound": "00000005", "position": [0.0, 0.0, 0.0], "min_dist": 5.0, "max_dist": 20.0, "spawn_height": 0.0,
		"repeat_s": [20.0, 5.0], "minutes": [0, 1440], "category": "0"}
	amb._bed_kind["0000000a"] = false
	for i in 5:
		amb._fire(rule, Vector3.ZERO, "0000000a")
	check(amb._voices == 0 and bool(amb._bed_kind["0000000a"]), "a rule that fires a loop is a bed from then on (%d voices)" % amb._voices)
	rule["sound"] = "00000003"
	amb._fire(rule, Vector3.ZERO, "0000000b")
	check(amb._voices == 1, "a rule's enveloped loop plays")
	await _wait(0.4)
	check(amb._voices == 0, "... and gives its place back (%d)" % amb._voices)
	print("%s: %d ok, %d failed" % ["PASS" if fails == 0 else "FAIL", oks, fails])
	return fails
