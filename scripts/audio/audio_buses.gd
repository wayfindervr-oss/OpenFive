class_name AudioBuses
extends RefCounted
## The game's three volume groups (pause menu Audio page: SFX Volume, Music Volume,
## Dialogue Boost) as Godot buses under Master: "SFX" (ambience, engines), "Music"
## (radio) and "Dialogue" (speech; the Phone / Headset buses send to it).
## Players pick their bus with AudioBuses.bus("Music"): the bus name when it exists,
## else "Master" (headless tests, tools).

const GROUPS := ["SFX", "Music", "Dialogue"]

## Master safety limiter (stand-in): the game's dat15 mixer data holds patches, scenes, groups and
## scene / transition modules (category volume, filters, pitch, rolloff), no compressor or
## limiter: the game's master dynamics are code. A transparent peak limiter on Master (ceiling
## -0.3 dBFS, 0 dB pre-gain, 100 ms release) keeps stacked sources (full rain sits at radio
## level by the data) from clipping; below the ceiling it does nothing.
const LIMIT_CEILING_DB := -0.3

static func ensure_limiter() -> void:
	var m := AudioServer.get_bus_index("Master")
	for k in AudioServer.get_bus_effect_count(m):
		if AudioServer.get_bus_effect(m, k) is AudioEffectHardLimiter:
			return
	var l := AudioEffectHardLimiter.new()
	l.ceiling_db = LIMIT_CEILING_DB
	l.pre_gain_db = 0.0
	l.release = 0.1
	AudioServer.add_bus_effect(m, l)

static func ensure() -> void:
	ensure_limiter()
	for g in GROUPS:
		if AudioServer.get_bus_index(g) < 0:
			FrameProbe.at("bus.add " + g)
			var i := AudioServer.bus_count
			AudioServer.add_bus(i)
			AudioServer.set_bus_name(i, g)
			AudioServer.set_bus_send(i, "Master")

static func bus(group: String) -> String:
	ensure()
	return group if AudioServer.get_bus_index(group) >= 0 else "Master"

## A child bus of `group` with the sound header's low-pass / high-pass filters (dat54
## header lpf / hpf, Hz); `group` itself when neither filters (lpf >= 20 kHz, hpf <= 20 Hz).
## One bus per distinct (group, lpf, hpf), made on first use.
static func filtered(group: String, lpf: float, hpf: float) -> String:
	var base := bus(group)
	var lo := lpf < 20000.0 and lpf > 0.0
	var hi := hpf > 20.0
	if not lo and not hi:
		return base
	var name := "%s_lp%d_hp%d" % [base, int(lpf) if lo else 0, int(hpf) if hi else 0]
	if AudioServer.get_bus_index(name) >= 0:
		return name
	FrameProbe.at("bus.add " + name)
	var i := AudioServer.bus_count
	AudioServer.add_bus(i)
	AudioServer.set_bus_name(i, name)
	AudioServer.set_bus_send(i, base)
	if lo:
		var f := AudioEffectLowPassFilter.new()
		f.cutoff_hz = lpf
		f.resonance = 0.5
		AudioServer.add_bus_effect(i, f)
	if hi:
		var h := AudioEffectHighPassFilter.new()
		h.cutoff_hz = hpf
		h.resonance = 0.5
		AudioServer.add_bus_effect(i, h)
	return name

## A child bus of `base` panned hard left (-1) or right (+1): the channels of a 2D stereo sound
## made of two mono waves (CollapsingStereoSound).
static func panned(base: String, pan: float) -> String:
	if absf(pan) < 0.01:
		return base
	var q := clampf(snappedf(pan, 0.05), -1.0, 1.0)
	var name := "%s_pan%d" % [base, int(round(q * 100.0))]
	if AudioServer.get_bus_index(name) >= 0:
		return name
	FrameProbe.at("bus.add " + name)
	var i := AudioServer.bus_count
	AudioServer.add_bus(i)
	AudioServer.set_bus_name(i, name)
	AudioServer.set_bus_send(i, base)
	var e := AudioEffectPanner.new()
	e.pan = q
	AudioServer.add_bus_effect(i, e)
	return name

## A child bus of `base` that widens a near-mono source into stereo: a Haas time pull-out on one side
## (AudioEffectStereoEnhance, WIDE_PULLOUT_MS). Stand-in for the space the game adds around close
## sources (its environment rules' early reflections are not modelled): the game's engines measure
## L/R correlation 0.79-0.87 and footsteps 0.78-0.80 in the capture, ours were 0.98-0.99.
const WIDE_PULLOUT_MS := 7.0

static func wide(base: String, pullout_ms: float = WIDE_PULLOUT_MS) -> String:
	var name := base + "_wide" + ("" if pullout_ms == WIDE_PULLOUT_MS else "%d" % int(pullout_ms * 10.0))
	if AudioServer.get_bus_index(name) >= 0:
		return name
	FrameProbe.at("bus.add " + name)
	var i := AudioServer.bus_count
	AudioServer.add_bus(i)
	AudioServer.set_bus_name(i, name)
	AudioServer.set_bus_send(i, base)
	var e := AudioEffectStereoEnhance.new()
	e.time_pullout_ms = pullout_ms
	e.pan_pullout = 1.0
	AudioServer.add_bus_effect(i, e)
	return name

## Every positional player of the audio runtime: no Godot distance low-pass (its attenuation
## filter, -24 dB at 5 kHz by default, dulled every bed and one-shot more than a few metres away;
## the game's distance filter is the categories' curve, applied by the callers), and panning
## strength 1.0 (x the project's 0.5). Godot's 3D pan is a side switch, not a smooth law: measured
## on a noise source, strength 2.0 sends anything a few degrees off-centre fully to one side (the
## other channel -90 dB), 1.0 gives a fixed 6 dB, 0.5 2.5 dB. 2.0 (tried) made engines and close
## ambience one-sided; 1.0 is kept. A smooth pan law is the next step (a custom panner).
const PANNING_STRENGTH := 1.0

static func setup_3d(p: AudioStreamPlayer3D) -> AudioStreamPlayer3D:
	p.panning_strength = PANNING_STRENGTH
	p.attenuation_filter_db = 0.0
	return p

## Slider step 0..10 -> gain: 10 = 0 dB, 0 = silent, linear in amplitude between.
static func step_db(step: int, steps: int) -> float:
	if step <= 0:
		return -80.0
	return linear_to_db(float(step) / float(steps))

static func apply(prefs: Object) -> void:
	ensure()
	var steps: int = QuestPrefs.SLIDER_STEPS
	AudioServer.set_bus_volume_db(AudioServer.get_bus_index("SFX"), step_db(prefs.get_value("PREF_SFX_VOLUME"), steps))
	AudioServer.set_bus_volume_db(AudioServer.get_bus_index("Music"), step_db(prefs.get_value("PREF_MUSIC_VOLUME"), steps))
	# Dialogue Boost: 0 = as mixed, each step +0.6 dB (up to +6 dB at 10); the game's curve is
	# in code, this is our estimate
	AudioServer.set_bus_volume_db(AudioServer.get_bus_index("Dialogue"), 0.6 * float(prefs.get_value("PREF_DIAG_BOOST")))

## A small, short room on a bus (stereo spread 1): the early reflections that make a close source
## less than mono (the game's engines: L/R correlation 0.79-0.84). Bus "<base>_room".
static func room(base: String, wet: float, size: float) -> String:
	var name := base + "_room%d_%d" % [int(wet * 100.0), int(size * 100.0)]
	if AudioServer.get_bus_index(name) >= 0:
		return name
	FrameProbe.at("bus.add " + name)
	var i := AudioServer.bus_count
	AudioServer.add_bus(i)
	AudioServer.set_bus_name(i, name)
	AudioServer.set_bus_send(i, base)
	var r := AudioEffectReverb.new()
	r.room_size = size
	r.damping = 0.5
	r.spread = 1.0
	r.wet = wet
	r.dry = 1.0
	r.predelay_msec = 5.0
	r.predelay_feedback = 0.0
	r.hipass = 0.0
	AudioServer.add_bus_effect(i, r)
	return name
