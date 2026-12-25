class_name GtaSoundGraph
extends RefCounted
## Resolves a dat54 sound (the subset exported in ambient.json "sounds") to the
## voices to start now: [{file, volume_db, pitch_scale, delay_s, loop}].
##
## Round-1 interpreter: containers are flattened at trigger time. Randomized
## picks by weight, Multitrack / CollapsingStereo / Streaming start all
## children, Sequential and Switch take their first child, If takes the true
## branch, Crossfade takes the near sound, modifiers (Wrapper, Envelope,
## Variable*, ParameterTransform, Fluctuator, Directional, Kinetic,
## MathOperation, OnStop) pass through to their child, Looping marks its
## child as looping. Header volume (mB), pitch (cents) and predelay (ms)
## accumulate down the tree; the innermost category set on the way down gives the voice
## its dat22 mix level (GtaAudioBank.category_db), the header low / high-pass filters its
## "lpf" / "hpf" (Hz; AudioBuses.filtered gives the bus); CollapsingStereoSound's two children
## carry "pan" -1 / +1 (left / right channel). Not interpreted yet: game variables, envelopes
## over time, modular synths (FORMATS.md "Audio: sound graph").

const PASS_THROUGH := ["WrapperSound", "EnvelopeSound", "VariableCurveSound", "VariableBlockSound",
	"ParameterTransformSound", "FluctuatorSound", "DirectionalSound", "KineticSound",
	"MathOperationSound", "OnStopSound", "RetriggeredOverlappedSound", "SpeechSound"]

## One-shot SFX mode (audio round 13: weapons, impacts, crashes; set by the caller around a resolve, main
## thread only). Off, the graph behaves as before (the ambience / vehicle rounds were fitted that way):
## * EnvelopeSound with a finite hold and release gives its voices a life (attack + decay + hold + release)
##   and a release fade (GtaSoundVoice ends them): the weapons' layers are long waves cut by envelopes
##   (the assault rifle's shot: hold 150 ms, release 50 ms);
## * IfSound takes its false branch (the game variables it tests are not driven: a bullet impact's
##   "if the impulse > 15" debris loop must not play on every hit);
## * a loop with no envelope life is dropped (nothing would stop it);
## * the header pan (degrees, 0 = ahead, 90 = right) of a 2D voice pans it (the guns' stereo pairs:
##   315 / 45 = left / right).
static var one_shot := false
## Long sessions, round 2 (12-24): a continuous synth (ModularSynthSound, rendered as a loop) under an envelope came
## back without the envelope's life, so nothing ever ended it: every bullet into grass, sand, soil, gravel, leaves ...
## (20 materials) left a looping AudioStreamPlayer3D under Main for the rest of the session, 58 a gunfight of the long
## play, each panned every physics tick and mixed every audio step. Now it carries the life like a wave does, and one
## with no life is dropped like a wave's loop. Outside the one-shot mode a loop's envelope life goes along as "env_s" /
## "env_rel", for a play that was not asked to loop (GtaSoundVoice.end_loop). QC_OLD_ONE_SHOT_LOOPS=1: as before.
static var OLD_LOOPS := OS.get_environment("QC_OLD_ONE_SHOT_LOOPS") == "1"
const ALL_CHILDREN := ["MultitrackSound", "CollapsingStereoSound", "StreamingSound"]
const FIRST_CHILD := ["SequentialSound", "SwitchSound", "IfSound", "CrossfadeSound", "SequentialOverlapSound"]

## The voice's reverb sends [small, medium, large] as 0..1.
static func _reverb(vars: Dictionary) -> Vector3:
	return Vector3(float(vars.get("_small_reverb", 0.0)), float(vars.get("_medium_reverb", 0.0)),
		float(vars.get("_large_reverb", 0.0))) / 100.0

static func resolve(sounds: Dictionary, h: Variant, rng: RandomNumberGenerator, depth: int = 0,
		vol_db: float = 0.0, cents: float = 0.0, delay_s: float = 0.0, loop: bool = false, cat: int = 0, lpf: float = 24000.0, hpf: float = 0.0,
		vars: Dictionary = {}) -> Array:
	var key: String = h if h is String else "%08x" % int(h)
	var s: Variant = sounds.get(key)
	if s == null or depth > 16:
		return []
	var hd: Dictionary = s.get("header", {})
	# the header's volume_curve_scale (%): the distance rolloff's scale, the innermost one set wins
	if hd.has("volume_curve_scale"):
		vars = vars.duplicate()
		vars["_vcs"] = float(hd["volume_curve_scale"])
	# the header's environment reverb sends (small / medium / large, 0..100): the largest set on the way down
	for rk in ["small_reverb", "medium_reverb", "large_reverb"]:
		if float(hd.get(rk, 0)) > float(vars.get("_" + rk, 0.0)):
			vars = vars.duplicate()
			vars["_" + rk] = float(hd[rk])
	if one_shot and hd.has("pan") and not vars.has("_pan"):
		vars = vars.duplicate()
		vars["_pan"] = sin(deg_to_rad(float(hd["pan"])))
	vol_db += float(hd.get("volume", 0)) / 100.0
	cents += float(hd.get("pitch", 0))
	delay_s += float(hd.get("predelay", 0)) / 1000.0
	if int(hd.get("category", 0)) != 0:
		cat = int(hd.get("category", 0))
	# header filters (Hz): the lowest low-pass and highest high-pass on the way down
	if hd.has("lpf") and float(hd["lpf"]) > 0.0:
		lpf = minf(lpf, float(hd["lpf"]))
	if hd.has("hpf"):
		hpf = maxf(hpf, float(hd["hpf"]))
	var t: String = s["type"]
	var kids: Array = s.get("children", [])
	if t == "SimpleSound":
		var f: String = s.get("file", "")
		# a sound with no category on its way down is mixed in "base" (the root every chain ends in)
		var bank := preload("res://scripts/audio/gta_audio_bank.gd")
		if one_shot and loop and not vars.has("_life"):
			return []
		var leaf := {"file": f, "volume_db": vol_db + bank.category_db(cat if cat != 0 else bank.joaat("base")),
			"category": cat, "lpf": lpf, "hpf": hpf, "pitch_scale": pow(2.0, cents / 1200.0), "delay_s": delay_s,
			"loop": loop, "rolloff": float(vars.get("_vcs", 100.0)) / 100.0, "reverb": _reverb(vars)}
		if vars.has("_life"):
			leaf["life_s"] = float(vars["_life"])
			leaf["rel_s"] = float(vars.get("_rel", 0.05))
		if loop and vars.has("_env"):
			leaf["env_s"] = float(vars["_env"])
			leaf["env_rel"] = float(vars.get("_env_rel", 0.05))
		if vars.has("_pan"):
			leaf["pan"] = float(vars["_pan"])
		return [leaf]
	if t == "VariableBlockSound" and not kids.is_empty():
		var v2 := vars.duplicate()
		v2.merge(s.get("variables", {}), true)
		return resolve(sounds, kids[0], rng, depth + 1, vol_db, cents, delay_s, loop, cat, lpf, hpf, v2)
	if t == "MathOperationSound" and not kids.is_empty():
		# a beds' tone variable (the zones' directional beds: listener x / y -> sin -> product ->
		# op 22 remapped between two block variables, 2000 .. 5000 / 10000) read as a low-pass
		# cutoff in Hz at the middle of its range (INFERRED: the op codes and the variable's target
		# are code; the range is Hz-like and the beds' recordings are 4-10 kHz hiss at full band)
		var ops: Array = s.get("ops", [])
		if not ops.is_empty() and int(ops.back()[0]) == 22:
			var lo := float(vars.get(String(ops.back()[4]), 0.0))
			var hi := float(vars.get(String(ops.back()[6]), 0.0))
			if lo >= 200.0 and hi > lo and hi <= 24000.0:
				lpf = minf(lpf, 0.5 * (lo + hi))
		return resolve(sounds, kids[0], rng, depth + 1, vol_db, cents, delay_s, loop, cat, lpf, hpf, vars)
	if t == "ModularSynthSound":
		# its dat10 synth rendered at convert time (audio_ambient.render_synth_sound): a continuous
		# synth is a loop (started at a random point), a one-shot one of its seed variants
		var files: Array = s.get("files", [])
		if files.is_empty():
			return []
		var bank2 := preload("res://scripts/audio/gta_audio_bank.gd")
		var looped: bool = loop or bool(s.get("loops", false))
		if one_shot and looped and not vars.has("_life") and not OLD_LOOPS:
			return []
		if OS.has_environment("QC_SYNTH_NO_HPF"):
			hpf = 0.0
		var syn := {"file": String(files[rng.randi() % files.size()]),
			"volume_db": vol_db + float(s.get("gain_db", 0.0)) + bank2.category_db(cat if cat != 0 else bank2.joaat("base")),
			"category": cat, "lpf": lpf, "hpf": hpf, "pitch_scale": pow(2.0, cents / 1200.0), "delay_s": delay_s,
			"loop": looped, "rand_start": looped, "synth": true, "rolloff": float(vars.get("_vcs", 100.0)) / 100.0,
			"reverb": _reverb(vars)}
		if vars.has("_life") and not OLD_LOOPS:
			syn["life_s"] = float(vars["_life"])
			syn["rel_s"] = float(vars.get("_rel", 0.05))
		if looped and vars.has("_env"):
			syn["env_s"] = float(vars["_env"])
			syn["env_rel"] = float(vars.get("_env_rel", 0.05))
		return [syn]
	if t == "RandomizedSound":
		var w: Array = s.get("weights", [])
		var total := 0.0
		for x in w:
			total += float(x)
		var r := rng.randf() * total
		for i in kids.size():
			r -= float(w[i]) if i < w.size() else 1.0
			if r <= 0.0:
				return resolve(sounds, kids[i], rng, depth + 1, vol_db, cents, delay_s, loop, cat, lpf, hpf, vars)
		return resolve(sounds, kids.back(), rng, depth + 1, vol_db, cents, delay_s, loop, cat, lpf, hpf, vars) if not kids.is_empty() else []
	if not one_shot and not OLD_LOOPS and t == "EnvelopeSound" and float(s.get("hold", -1)) >= 0.0 and float(s.get("release", -1)) >= 0.0:
		var env := (float(s.get("attack", 0)) + float(s.get("decay", 0)) + float(s["hold"]) + float(s["release"])) / 1000.0
		if not vars.has("_env") or env < float(vars["_env"]):
			vars = vars.duplicate()
			vars["_env"] = env
			vars["_env_rel"] = float(s["release"]) / 1000.0
	if one_shot and t == "EnvelopeSound" and not kids.is_empty():
		var hold := float(s.get("hold", -1))
		var rel := float(s.get("release", -1))
		if hold >= 0.0 and rel >= 0.0:
			var life := (float(s.get("attack", 0)) + float(s.get("decay", 0)) + hold + rel) / 1000.0
			if not vars.has("_life") or life < float(vars["_life"]):
				vars = vars.duplicate()
				vars["_life"] = life
				vars["_rel"] = rel / 1000.0
		return resolve(sounds, kids[0], rng, depth + 1, vol_db, cents, delay_s, loop, cat, lpf, hpf, vars)
	if t == "SequentialSound" and kids.size() > 1:
		# the first step that makes a sound (round 13: LSIA's AIRPORT_IDLE_JETS sequence opens with a
		# MathOperationSound that only sets variables, so taking the first child played nothing: the airport
		# bed was missing, -60 against the game's -40 dBFS)
		for k in kids:
			var part := resolve(sounds, k, rng, depth + 1, vol_db, cents, delay_s, loop, cat, lpf, hpf, vars)
			if not part.is_empty():
				return part
		return []
	if one_shot and t == "IfSound":
		return resolve(sounds, kids[1], rng, depth + 1, vol_db, cents, delay_s, loop, cat, lpf, hpf, vars) if kids.size() > 1 else []
	if t == "RetriggeredOverlappedSound" and s.has("start_sound"):
		# its start child (the retrigger / stop children are the caller's: WeaponAudio's bursts)
		return resolve(sounds, s["start_sound"], rng, depth + 1, vol_db, cents, delay_s, loop, cat, lpf, hpf, vars)
	if t == "LoopingSound":
		return resolve(sounds, kids[0], rng, depth + 1, vol_db, cents, delay_s, true, cat, lpf, hpf, vars) if not kids.is_empty() else []
	if t in ALL_CHILDREN:
		var out: Array = []
		for i in kids.size():
			var part := resolve(sounds, kids[i], rng, depth + 1, vol_db, cents, delay_s, loop, cat, lpf, hpf, vars)
			if t == "CollapsingStereoSound" and kids.size() == 2:
				# its two children are the left and the right channel of one stereo sound
				for v in part:
					v["pan"] = -1.0 if i == 0 else 1.0
			out.append_array(part)
		return out
	if t == "TwinLoopSound" and not kids.is_empty():
		# two loops the game swaps between so the bed never repeats: every min_swap..max_swap ms
		# the silent one jumps to a random point and cross-fades in (min_xfade..max_xfade ms,
		# equal power) as the other fades out (GtaSoundVoice's twin controller; times read as ms,
		# INFERRED). Both start at random points.
		var out2: Array = []
		var tw := {"id": "%d_%d" % [Time.get_ticks_usec(), rng.randi()],
			"swap": [float(s.get("min_swap", 200)), float(s.get("max_swap", 1000))],
			"xfade": [float(s.get("min_xfade", 200)), float(s.get("max_xfade", 500))]}
		for i in kids.size():
			for v in resolve(sounds, kids[i], rng, depth + 1, vol_db, cents, delay_s, true, cat, lpf, hpf, vars):
				v["rand_start"] = true
				if kids.size() == 2:
					v["twin"] = tw
					v["twin_idx"] = i
				out2.append(v)
		return out2
	if (t in FIRST_CHILD or t in PASS_THROUGH) and not kids.is_empty():
		return resolve(sounds, kids[0], rng, depth + 1, vol_db, cents, delay_s, loop, cat, lpf, hpf, vars)
	return []
