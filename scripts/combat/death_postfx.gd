class_name DeathPostFx
extends RefCounted
## The death / arrest flow's anim postfx (respawn.json "postfx", converter respawn_data.postfx_stage: the player's
## animpostfx.ymt effects DeathFail<char>In, DeathFailOut, Respawn<char> and the timecycle modifiers their layers name).
## Each layer runs its modifier through its envelope (mode 0 constant, 1 in / hold / out, 2 ease in and stay, 3 ease
## out; delay, in, hold, out in ms, real time: INFERRED) and the modifiers stack in layer order, each one taking the
## values it sets towards its own by its weight (as timecycle modifiers mix).
## look() reduces the stack to what the death screens show:
##   desat, tint (rgb gain), contrast, vignette (strength, falloff contrast), grain, blur, bloom, lens (barrel coeff).
## The game's colour chain (filmic overrides, correct / shift colours with cutoffs) is not documented, so where a
## modifier's effect is not one of its plain values it is MEASURED on bar/reference/combat2_wasted_* (MEASURED below).

## MEASURED on bar/reference/combat2_wasted_00 (the frame before) -> 01 (DeathFailTrevorIn, 252 ms) and 02 / 03 (the
## Out, 500 / 750 ms; other camera, same plaza): the parts of the modifiers' effect that are not their plain values.
##  * ng_deathfail_bw_base: the frame grey (chroma 7 / 255 with the red shard; its own desaturation is 0, the grey
##    comes from its filmic override), median luminance x1.45 (146 / 168 against 102), contrast 1.2, the vignette
##    from 0.45 of the half screen to black by 1.3 (elliptical; the radial profile is flat to 0.65 and black by 1.1,
##    softened: the hard 0.65..1.1 ramp drew a visible ellipse; the top and bottom bands average 10 / 255), the
##    environmental blur at the edges.
##  * the character colour codes: desaturation 0.3 (the In keeps the red cubes; the data's 0.75 greys them), gain
##    1, contrast 1.15, a softer vignette (0.75 from 0.2 to 1.2; frame 01 centre 162,126,96, ours 156,123,94); the blue of the correct colour lifted by the cold
##    shift (hud_def_desat_cold): b' = 1 - (1 - b) x BLUE_KEEP (Trevor's 1, 0.863, 0.322 -> the frame's 1, 0.876, 0.715).
##    Measured on Trevor; Michael and Franklin take the same rule on their own colours (no reference yet).
const CODE_LOOK := {"desat": 0.3, "contrast": 1.15, "gain": 1.0, "vig_i": 0.75, "vig_r0": 0.2, "vig_r1": 1.2}
const MEASURED := {
	"ng_deathfail_bw_base": {"desat": 1.0, "contrast": 1.2, "gain": 1.45, "blur": 0.6, "vig_r0": 0.45, "vig_r1": 1.3},
	"hud_def_desat_cold": {"vig_i": 0.75, "vig_r0": 0.2, "vig_r1": 1.2},
	"michaelcolorcode": CODE_LOOK, "franklincolorcode": CODE_LOOK, "trevorcolorcode": CODE_LOOK,
	"neutralcolorcode": CODE_LOOK,
}
const BLUE_KEEP := 0.42
## film grain per unit of postfx_noise (FITTED by eye on combat2_wasted_02)
const GRAIN_K := 0.4

const NEUTRAL := {"desat": 0.0, "tint_r": 1.0, "tint_g": 1.0, "tint_b": 1.0, "contrast": 1.0, "gain": 1.0,
	"vig_i": 0.0, "vig_r0": 0.3, "vig_r1": 1.5, "grain": 0.0, "blur": 0.0, "bloom": 0.0, "lens": 0.0}

var effects: Dictionary = {}    ## name -> {layers: [...]}
var modifiers: Dictionary = {}  ## modifier -> {var: [value, ...]}
var _playing: Array = []        ## [[name, start ms]]

func _init(doc: Dictionary = {}) -> void:
	effects = doc.get("effects", {})
	modifiers = doc.get("modifiers", {})

func has_effect(name: String) -> bool:
	return effects.has(name)

func play(name: String, now_ms: float) -> void:
	if effects.has(name):
		stop(name)
		_playing.append([name, now_ms])

func stop(name: String) -> void:
	_playing = _playing.filter(func(p: Array) -> bool: return p[0] != name)

func stop_all() -> void:
	_playing.clear()

## Something plays (effects whose layers have all run out are dropped first).
func is_playing(now_ms: float = -1.0) -> bool:
	if now_ms < 0.0:
		now_ms = Time.get_ticks_msec()
	_playing = _playing.filter(func(p: Array) -> bool: return not ended(str(p[0]), now_ms - float(p[1])))
	return not _playing.is_empty()

## An effect `t_ms` after its start has nothing left to show: every layer is an envelope that has run out (a
## constant or ease-in layer runs until the effect is stopped).
func ended(name: String, t_ms: float) -> bool:
	for ly in (effects.get(name, {}) as Dictionary).get("layers", []):
		var mode := int(ly.get("mode", 0))
		if mode == 0 or mode == 2:
			return false
		if t_ms < float(ly.get("delay", 0)) + float(ly.get("in", 0)) + float(ly.get("hold", 0)) + float(ly.get("out", 0)):
			return false
	return true

## A layer's weight `t_ms` after its effect started.
static func layer_weight(ly: Dictionary, t_ms: float) -> float:
	var t := t_ms - float(ly.get("delay", 0))
	var t_in := float(ly.get("in", 0))
	var hold := float(ly.get("hold", 0))
	var t_out := float(ly.get("out", 0))
	match int(ly.get("mode", 0)):
		0:
			return 1.0
		1:
			if t < 0.0:
				return 0.0
			if t < t_in:
				return smoothstep(0.0, t_in, t)
			t -= t_in + hold
			if t <= 0.0:
				return 1.0
			return 1.0 - smoothstep(0.0, maxf(t_out, 1.0), t)
		2:
			return 1.0 if t_in <= 0.0 else smoothstep(0.0, t_in, maxf(t, 0.0))
		3:
			if t < 0.0:
				return 1.0
			return 1.0 - smoothstep(0.0, maxf(t_out, 1.0), t)
	return 0.0

## One modifier's look values (only those it sets).
func modifier_look(name: String) -> Dictionary:
	var m: Dictionary = modifiers.get(name, {})
	var out := {}
	var v := func(k: String) -> Variant:
		return float((m[k] as Array)[0]) if m.has(k) else null
	if v.call("postfx_desaturation") != null:
		out["desat"] = v.call("postfx_desaturation")
	if v.call("postfx_correct_col_r") != null:
		out["tint_r"] = clampf(float(v.call("postfx_correct_col_r")), 0.0, 1.0)
		out["tint_g"] = clampf(float(v.call("postfx_correct_col_g")), 0.0, 1.0)
		out["tint_b"] = 1.0 - (1.0 - clampf(float(v.call("postfx_correct_col_b")), 0.0, 1.0)) * BLUE_KEEP
	if v.call("postfx_vignetting_intensity") != null:
		out["vig_i"] = v.call("postfx_vignetting_intensity")
	if v.call("postfx_noise") != null:
		out["grain"] = float(v.call("postfx_noise")) * GRAIN_K
	if v.call("screen_blur_intensity") != null:
		out["blur"] = v.call("screen_blur_intensity")
	if v.call("postfx_intensity_bloom") != null:
		out["bloom"] = v.call("postfx_intensity_bloom")
	if v.call("lens_dist_coeff") != null:
		out["lens"] = v.call("lens_dist_coeff")
	out.merge(MEASURED.get(name, {}), true)
	return out

## The stacked look at `now_ms`.
func look(now_ms: float) -> Dictionary:
	var out := NEUTRAL.duplicate()
	for p in _playing:
		var t := now_ms - float(p[1])
		for ly in (effects[p[0]] as Dictionary).get("layers", []):
			var w := layer_weight(ly, t)
			if w <= 0.0:
				continue
			var ml := modifier_look(str(ly["mod"]))
			for k in ml:
				out[k] = lerpf(float(out[k]), float(ml[k]), w)
	return out

## The look as the shaders take it (tint as a Color, the rest as floats).
static func uniforms(l: Dictionary) -> Dictionary:
	return {"desat": l["desat"], "tint": Color(l["tint_r"], l["tint_g"], l["tint_b"]), "contrast": l["contrast"],
		"gain": l["gain"], "vig_i": l["vig_i"], "vig_r0": l["vig_r0"], "vig_r1": l["vig_r1"], "grain": l["grain"],
		"blur": l["blur"], "bloom": l["bloom"],
		"lens": l["lens"]}
