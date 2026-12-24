class_name PedLight
extends DirectionalLight3D
## GTA's daytime ped fill light: a shadowless directional light that lights
## peds only (cull layer PED_LAYER), from the timecycle's ped_light_col_r/g/b x
## ped_light_mult, between visualsettings ped.light.fade.day.end and
## ped.light.fade.night.start (06:00 -> 20:00), its direction fixed to the
## camera (visualsettings ped.light.direction, camera space: x right, y
## forward, z up; the light travels that way, i.e. it comes from the right of
## and behind the camera). Energy on the scale of the other timecycle lights
## (x HDR_SCALE x pre-exposure x pi), K_FIT 1 (the data as it is: a weak,
## warm fill). The ped ambient (below) carries the shadowed side: with Godot's
## sky ambient the peds' shadowed sides were 1.8-2.2x darker than the
## references' while the map's shadowed faces matched (FORMATS.md).

const PED_LAYER := 1 << 19   ## render layer 20: ped meshes (PedAvatar sets it)
const K_FIT := 1.0
## ped ambient (PedMaterials.use_gta_ambient): the timecycle's natural ambient
## hemisphere, light_natural_amb_down/up_col x intensity, on the environment's
## ambient scale (HDR_SCALE x pre-exposure x AMB_SCALE) x K_AMB, fitted on the
## seven character references at 14:00 Clear: ped-pixel luminance ref / ours
## 1.88-2.33 at 1, 1.10-1.33 at 4, 0.94-1.12 at 6, 0.83-0.99 at 8; the
## hemisphere colours leave no colour cast (bias within 3 levels per channel).
## Round 6 refit (the environment's exposure has moved since): 6 left the peds
## 1.08-1.30x too bright (ped-pixel luminance ref / ours 0.77-0.93); at 3 the
## full shots are 0.99-1.02 and the faces of the head shots within 5 levels
## per channel (FORMATS.md Characters round 6).
const K_AMB := 3.0
## the ped ambient once the ped light is off (ped.light.fade.night: 20:00 -> 06:00) x this: the
## natural hemisphere is the moon's blue fill, which K_AMB (a 14:00 fit) took to 2.4x the game's
## ped luminance at Legion 23:00, with a blue cast the game has not (night refit, bar/reference
## char_night_*: Franklin at 3.4 m, 23:00 Clear). Fitted on char_night_legion_square with K_ART below:
## ped-pixel luminance ref / ours 0.92 (2.4x too bright before), red and green within 4 %, blue still
## +21 % (the night hemisphere's colour; the map shows the same cast). The Vinewood and Del Perro
## rows could not be placed in this run (the ground probe failed there), so they are not in the fit.
const K_AMB_NIGHT := 0.30  ## (0.15 x K_AMB 6 before round 6: the same night ambient)
## the city's artificial exterior ambient on peds (light_artificial_ext_*, the map's gta_art_amb),
## x this: the warm part of the game's night ped fill (0.04: red and green of the Legion 23:00 ped
## matched; 0.1 already turned the ped orange-red)
const K_ART := 0.04

var env: Node           ## QuestEnvironment (tc, HDR_SCALE, pre_exposure); null: off
var k := K_FIT
var k_amb := K_AMB
var k_amb_night := K_AMB_NIGHT
var k_art := K_ART
## by day: the map's hemisphere x this (0 = the round-6 path); QC_PED_MAP_AMB_K. Round 7 sweep (6 standing
## shots, ped-pixel luminance ref / ours): 0.8 -> 1.11-1.26, 1.0 -> 0.99-1.16, 1.3 -> 0.88-1.05; 1.15 between.
const K_MAP := 1.15
var k_map := K_MAP
## round 10: saturation of that hemisphere on peds (the map's blue sky term plus its warm directional term sum
## to a green-cyan cast on grey cloth: Michael's suit side 57 / 63 / 60 against the game's 69 / 71 / 74);
## QC_PED_AMB_SAT
const AMB_SAT := 0.5
var amb_sat := float(OS.get_environment("QC_PED_AMB_SAT")) if OS.has_environment("QC_PED_AMB_SAT") else AMB_SAT

static func _sat(c: Vector3, s: float) -> Vector3:
	var l := c.dot(Vector3(0.2126, 0.7152, 0.0722))
	return Vector3(l, l, l).lerp(c, s)

func _ready() -> void:
	shadow_enabled = false
	light_cull_mask = PED_LAYER
	sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	if OS.has_environment("QC_PED_LIGHT_K"):
		k = float(OS.get_environment("QC_PED_LIGHT_K"))
	if OS.has_environment("QC_PED_AMB_K"):
		k_amb = float(OS.get_environment("QC_PED_AMB_K"))
	if OS.has_environment("QC_PED_AMB_NIGHT_K"):
		k_amb_night = float(OS.get_environment("QC_PED_AMB_NIGHT_K"))
	if OS.has_environment("QC_PED_MAP_AMB_K"):
		k_map = float(OS.get_environment("QC_PED_MAP_AMB_K"))
	if OS.has_environment("QC_PED_ART_K"):
		k_art = float(OS.get_environment("QC_PED_ART_K"))

func _vs(key: String, def: float) -> float:
	var tc = env.get("timecycle")
	return float(tc.vs(key, def)) if tc != null and tc.has_method("vs") else def

func _process(_delta: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if env == null or cam == null or not ("tc" in env) or env.tc == null or env.tc.is_empty():
		light_energy = 0.0
		return
	var tc: Dictionary = env.tc
	var h: float = env.hour
	var on_start := _vs("ped.light.fade.day.end", 6.0)
	var on_fade := on_start - _vs("ped.light.fade.day.start", 5.99)
	var off_start := _vs("ped.light.fade.night.start", 19.99)
	var off_fade := _vs("ped.light.fade.night.end", 20.0) - off_start
	var day := clampf((h - (on_start - on_fade)) / maxf(on_fade, 1e-3), 0.0, 1.0) \
		* clampf((off_start + off_fade - h) / maxf(off_fade, 1e-3), 0.0, 1.0)
	var col := Color(float(tc.get("ped_light_col_r", 1.0)), float(tc.get("ped_light_col_g", 1.0)), float(tc.get("ped_light_col_b", 1.0)))
	var hdr: float = float(env.get("HDR_SCALE")) * float(env.get("pre_exposure"))
	var lpi = env.get("LIGHT_PI")
	# the environment's night cut of the natural sky ambient (NIGHT_AMB_K while the sun is down,
	# QuestEnvironment.natural_amb_scale): peds take it too, or they stay lit like daytime at night
	var night = env.get("natural_amb_scale")
	var amb_scale: float = float(env.get("AMB_SCALE") if env.get("AMB_SCALE") != null else 1.0)
	var amb_s: float = hdr * amb_scale * k_amb * lerpf(1.0, k_amb_night, 1.0 - day) \
		* (float(night) if night != null else 1.0)
	var art_k: float = hdr * amb_scale * k_art * (1.0 - day)
	var art_d := Vector3(float(tc.get("light_artificial_ext_down_col_r", 0.0)), float(tc.get("light_artificial_ext_down_col_g", 0.0)),
		float(tc.get("light_artificial_ext_down_col_b", 0.0))) * float(tc.get("light_artificial_ext_down_intensity", 0.0)) * art_k
	var art_u := Vector3(float(tc.get("light_artificial_ext_up_col_r", 0.0)), float(tc.get("light_artificial_ext_up_col_g", 0.0)),
		float(tc.get("light_artificial_ext_up_col_b", 0.0))) * float(tc.get("light_artificial_ext_up_intensity", 0.0)) * art_k
	var down := Vector3(float(tc.get("light_natural_amb_down_col_r", 0.0)), float(tc.get("light_natural_amb_down_col_g", 0.0)),
		float(tc.get("light_natural_amb_down_col_b", 0.0))) * float(tc.get("light_natural_amb_down_intensity", 0.0))
	var up := Vector3(float(tc.get("light_natural_amb_up_col_r", 0.0)), float(tc.get("light_natural_amb_up_col_g", 0.0)),
		float(tc.get("light_natural_amb_up_col_b", 0.0))) * float(tc.get("light_natural_amb_up_intensity", 0.0)) \
		* float(tc.get("light_natural_amb_up_intensity_mult", 1.0))
	var pd := down * amb_s + art_d
	var pu := up * amb_s + art_u
	# round 7: by day the map's own fitted hemisphere (QuestEnvironment gta_amb_nat_down / up: the sky term at the
	# day saturation plus the timecycle's warm directional ambient, the terms the critics calibrated on the map) x
	# k_map. The raw natural hemisphere above left the peds' clothes blue (B - R +13..+17 against the game's
	# 0..-11 on the suit, vest and T-shirt). The night keeps its own fit (K_AMB_NIGHT, K_ART).
	if k_map > 0.0 and env.has_method("global_value"):
		var md = env.global_value("gta_amb_nat_down")
		var mu = env.global_value("gta_amb_nat_up")
		if md is Vector3 and mu is Vector3:
			pd = pd.lerp(_sat(md as Vector3, amb_sat) * k_map, day)
			pu = pu.lerp(_sat(mu as Vector3, amb_sat) * k_map, day)
	if PedMaterials.use_gta_ambient:
		RenderingServer.global_shader_parameter_set("ped_amb_down", pd)
		RenderingServer.global_shader_parameter_set("ped_amb_up", pu)
	light_color = col
	light_energy = float(tc.get("ped_light_mult", 0.0)) * hdr * (float(lpi) if lpi != null else PI) * k * day
	# camera space (x right, y forward, z up) -> world: the light travels along d
	var d := Vector3(_vs("ped.light.direction.x", -0.825), _vs("ped.light.direction.y", 0.565), _vs("ped.light.direction.z", 0.0))
	var cb := cam.global_basis
	var w := (cb.x * d.x + (-cb.z) * d.y + cb.y * d.z).normalized()
	if w.length_squared() > 0.5:
		global_basis = Basis.looking_at(w, Vector3.UP if absf(w.y) < 0.99 else Vector3.BACK)
