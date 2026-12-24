extends Node3D
## Sky, sun, ambient, fog and exposure from the game's timecycle snapshot
## (converter/timecycle.py -> res://gamedata/scenes/timecycle_<w>_<hhmm>.json).
##
## Units: timecycle light values are HDR multipliers (sun ~50, ambient ~5,
## sky_hdr ~32). They are brought into Godot's range by one global scale
## (HDR_SCALE) so every ratio between sun, ambient and sky stays the game's.
## The sun position comes from the time of day (solar model, see
## sun_direction()): Los Santos latitude 34 N, declination 1.6 deg, solar noon
## at 13:04 (daylight saving). These were solved from the sun direction that
## reproduces the reference shots' shadows at 14:00 (bearing 205 deg,
## elevation 55 deg: the Del Perro ferris-wheel shadow, Legion Square faces).
## The sky gradient scale and elevation curve (SKY_SCALE, SKY_ELEV_POWER) were
## fitted to the references' sky colours through the same tonemapper.

const SKY_SHADER := preload("res://scripts/world/shaders/gta_sky.gdshader")
## the sky shader (the Quest environment swaps in its own, self-contained one)
var sky_shader: Shader = SKY_SHADER

## GTA HDR value -> Godot light energy
var HDR_SCALE := 0.028
## sky_hdr -> sky radiance, and the elevation curve of the zenith blend
var SKY_SCALE := 0.09
var SKY_ELEV_POWER := 0.25
## natural ambient (sky/ground hemisphere) relative to the sun, and the sun
## colour's saturation: fitted per pixel over all eight reference shots from
## albedo / sun / ambient passes of our own renders (calibration passes below):
## best fit sun x1.0, ambient x2.0, sun saturation 0.8 (mean error 30.0 -> 27.2).
var AMB_SCALE := 2.4
## Godot's lights carry a 1/pi in their diffuse term while sky ambient does not;
## GTA's timecycle gives sun and ambient on one scale, so lights get x pi.
var LIGHT_PI := PI
var AMB_SATURATION := 0.75
## the upward (ground-bounce) ambient's own saturation (< 0: AMB_SATURATION's)
var AMB_UP_SATURATION := -1.0
## the upward natural ambient (light_natural_amb_up_*, from the ground) relative to the downward one
var AMB_UP_K := 1.0
## scale of the timecycle's light_amb_down_wrap in the ambient hemisphere (quest_sky /
## gta_sky cubemap pass; tuning knob, step 2 round 9)
var AMB_WRAP_K := 1.0
var SHADOW_BIAS := 0.02
var REFLECT_SCALE := 0.5
var SHADOW_NORMAL_BIAS := 0.6
var SHADOW_ATLAS := 8192
var SHADOW_BLUR := 3.0
var SUN_ANGULAR_DIAMETER := 0.53   # degrees, the real sun
## directional ambient (the timecycle's warm "bounce" term) energy scale
var DIR_AMB_SCALE := 1.0
var SUN_SATURATION := 0.8
## Atmosphere (gta_fog.gdshaderinc). Data: fog/haze colours, densities
## (relative), start distances, sun-direction power, base height. Fitted on
## depth + no-fog passes of all 8 poses against the references (far pixels,
## mean error 37 -> 17): extinction = density / 10^log10_visibility x 8.3
## (fog 6.6e-4 + haze 3.3e-4 per metre at 14:00 Clear), scale height
## fog_falloff x 100 m. Colours are the data's (x1.0).
var FOG_DENSITY_K := 8.3
var HAZE_DENSITY_K := 8.3
var FOG_HEIGHT_K := 100.0
## atmosphere thickness (m) for the haze seen in the sky towards the horizon
var SKY_HAZE_HEIGHT := 0.0
## distance shape of the fog and haze optical depth (gta_fog_shape): within
## FOG_SHAPE_START m it is the data's exponential; beyond it the optical depth
## grows as (d / FOG_SHAPE_START)^(FOG_SHAPE_POWER - 1) faster (1 = off)
var FOG_SHAPE_POWER := 1.0
var FOG_SHAPE_START := 800.0
## step 2 round 10: the fog's sun-side colour by azimuth (1) or by the 3D angle to the sun (0)
var FOG_AZIMUTH := 0.0
## step 2 round 11: the haze's scale height (m) above the fog base (0 = off: the same haze at every height)
var HAZE_HEIGHT := 0.0
var FOG_COLOUR_K := 1.0
var HAZE_COLOUR_K := 1.0
var region := "GLOBAL"
var tc: Dictionary = {}
var vs: Dictionary = {}
var env: Environment
var sun: DirectionalLight3D
var bounce: DirectionalLight3D
var sky_mat: ShaderMaterial
var hour := 14.0

func load_timecycle(path: String, region_name := "GLOBAL") -> bool:
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not d is Dictionary:
		push_error("gta_environment: cannot read " + path)
		return false
	region = region_name if d["regions"].has(region_name) else "GLOBAL"
	tc = d["regions"][region]
	vs = d.get("visualsettings", {})
	hour = float(d.get("hour", 14)) + float(d.get("minute", 0)) / 60.0
	_build()
	return true

func v(name: String, def := 0.0) -> float:
	return float(tc.get(name, def))

func col(prefix: String) -> Color:
	return Color(v(prefix + "_r"), v(prefix + "_g"), v(prefix + "_b"))

func vec(prefix: String) -> Vector3:
	return Vector3(v(prefix + "_r"), v(prefix + "_g"), v(prefix + "_b"))

## Direction towards the sun in Godot axes (x east, y up, -z north):
## a sun at latitude `sun_latitude` with declination `sun_declination`,
## hour angle 15 deg per hour from solar noon (12:00).
var sun_latitude := 34.0
var sun_declination := 1.6
var sun_azimuth_offset := 0.0
var sun_noon_hour := 13.07

## When set (two numbers): compass bearing of the sun (deg from north, clockwise) and elevation (deg).
var sun_bearing_elevation: Array = []

func sun_direction() -> Vector3:
	if sun_bearing_elevation.size() == 2:
		var b := deg_to_rad(float(sun_bearing_elevation[0]))
		var e := deg_to_rad(float(sun_bearing_elevation[1]))
		# GTA axes: x east, y north, z up -> Godot (x, z, -y)
		return Vector3(sin(b) * cos(e), sin(e), -cos(b) * cos(e)).normalized()
	var h := deg_to_rad((hour - sun_noon_hour) * 15.0)
	var phi := deg_to_rad(sun_latitude)
	var dec := deg_to_rad(sun_declination)
	var east := -cos(dec) * sin(h)
	var north := sin(dec) * cos(phi) - cos(dec) * sin(phi) * cos(h)
	var up := sin(dec) * sin(phi) + cos(dec) * cos(phi) * cos(h)
	var g := Vector3(east, north, up).rotated(Vector3(0, 0, 1), deg_to_rad(sun_azimuth_offset))
	return Vector3(g.x, g.z, -g.y).normalized()

## Calibration passes: linear output, black background, no fog; "albedo" no
## lights, "sun" sun only (energy / 4), "amb" natural ambient only.
func _calibration_pass(p: String) -> void:
	if p.is_empty():
		return
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color.BLACK
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.tonemap_exposure = 1.0
	_set_global("gta_fog_alpha", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, 0.0)
	_set_global("gta_haze_params", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(0, 0, 0, 8))
	if p == "depth":
		# fog-only pass to recover view distance: white fog, 1/2000 m extinction, no height falloff
		for n in ["gta_fog_col", "gta_fog_east_col", "gta_fog_near_col"]:
			_set_global(n, RenderingServer.GLOBAL_VAR_TYPE_VEC3, Vector3.ONE)
		_set_global("gta_fog_params", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(1.0 / 2000.0, 0.0, 1e9, -1e6))
		_set_global("gta_fog_alpha", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, 1.0)
		_set_global("gta_fog_shape", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(0.0, 1e-3, 0.0, 0.0))
	if p == "albedo" or p == "sun" or p == "depth":
		env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		env.ambient_light_color = Color.BLACK
		env.ambient_light_energy = 0.0
		env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	if p == "albedo" or p == "amb" or p == "depth":
		sun.visible = false
		if bounce:
			bounce.visible = false
	if p == "sun":
		sun.light_energy *= 0.25
	print("[gta_environment] calibration pass ", p)

## Calibration overrides for tuning runs: QC_TUNE='{"HDR_SCALE": 0.05, "sun_declination": 15}'
func _apply_tune() -> void:
	var t := OS.get_environment("QC_TUNE")
	if t.is_empty():
		return
	var d = JSON.parse_string(t)
	if d is Dictionary:
		for k in d:
			if k in self:
				set(k, d[k])
		print("[gta_environment] tune ", d)

## name -> value: the global shader parameters as last set (RenderingServer
## does not return them outside the editor; read by the capture scripts)
static var _globals_added := {}

func _set_global(name: String, type: int, value) -> void:
	if _globals_added.has(name):
		RenderingServer.global_shader_parameter_set(name, value)
	else:
		RenderingServer.global_shader_parameter_add(name, type, value)
	_globals_added[name] = value

func global_value(name: String) -> Variant:
	return _globals_added.get(name)

## fog_density -> the extinction scale: linear (power 1) on the desktop path;
## the Quest environment compresses the dense weathers (FOG_DENSITY_POWER),
## anchored at the 14:00 Clear value (8) the extinction was fitted on.
var FOG_DENSITY_POWER := 1.0
func _fog_density(d: float) -> float:
	return 8.0 * pow(maxf(d, 0.0) / 8.0, FOG_DENSITY_POWER)

func _set_fog_globals(sd: Vector3) -> void:
	var vis := pow(10.0, v("fog_shape_log_10_of_visibility", 5.0))
	var radiance := SKY_SCALE   # the sky's HDR -> radiance scale, shared with fog colours
	var fog_hdr := v("fog_hdr", 1.0) * radiance * FOG_COLOUR_K
	_set_global("gta_fog_col", RenderingServer.GLOBAL_VAR_TYPE_VEC3, vec("fog_col") * fog_hdr)
	_set_global("gta_fog_east_col", RenderingServer.GLOBAL_VAR_TYPE_VEC3, vec("fog_east_col") * fog_hdr)
	_set_global("gta_fog_near_col", RenderingServer.GLOBAL_VAR_TYPE_VEC3, vec("fog_near_col") * fog_hdr)
	_set_global("gta_haze_col", RenderingServer.GLOBAL_VAR_TYPE_VEC3, vec("fog_haze_col") * v("fog_haze_hdr", 1.0) * radiance * HAZE_COLOUR_K)
	_set_global("gta_sun_dir", RenderingServer.GLOBAL_VAR_TYPE_VEC3, sd)
	_set_global("gta_fog_params", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(
		_fog_density(v("fog_density")) / vis * FOG_DENSITY_K, v("fog_start"), maxf(v("fog_falloff", 10.0), 0.1) * FOG_HEIGHT_K, v("fog_base_height")))
	_set_global("gta_haze_params", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(
		v("fog_haze_density") / vis * HAZE_DENSITY_K, v("fog_haze_start"), v("fog_haze_alpha", 1.0), v("fog_sun_lighting_calc_pow", 8.0)))
	_set_global("gta_fog_alpha", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, v("fog_alpha", 1.0))
	_set_global("gta_fog_shape", RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(FOG_SHAPE_POWER - 1.0, 1.0 / maxf(FOG_SHAPE_START, 1.0), FOG_AZIMUTH, 1.0 / HAZE_HEIGHT if HAZE_HEIGHT > 0.0 else 0.0))
	_set_global("gta_mist", RenderingServer.GLOBAL_VAR_TYPE_VEC4, _mist_params())

## step 2 round 12: the ground mist layer (gta_mist: extinction 1/m, 1 / scale height, base height, 0); none on
## the desktop path, the Quest environment sets it from the weather
func _mist_params() -> Vector4:
	return Vector4.ZERO

func _saturate(c: Vector3, k: float) -> Vector3:
	var g := (c.x + c.y + c.z) / 3.0
	return Vector3(g, g, g) + (c - Vector3(g, g, g)) * k

func _build() -> void:
	_apply_tune()
	sky_mat = ShaderMaterial.new()
	sky_mat.shader = sky_shader
	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	sky.sky_material = sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_64
	sky.process_mode = Sky.PROCESS_MODE_QUALITY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 1.0
	env.ambient_light_energy = 1.0
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	# Atmosphere: GTA's fog + haze model in the map shaders (gta_fog.gdshaderinc).
	# The engine fog stays enabled at zero density: Godot only runs the shaders'
	# custom FOG output when environment fog is on.
	env.fog_enabled = true
	env.fog_density = 0.0
	env.fog_sky_affect = 0.0
	env.fog_aerial_perspective = 0.0
	var we := WorldEnvironment.new()
	we.name = "GtaWorldEnvironment"
	we.environment = env
	add_child(we)

	sun = DirectionalLight3D.new()
	sun.name = "GtaSun"
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 300.0
	sun.shadow_blur = SHADOW_BLUR
	# Contact shadows at the foot of props (pots, poles) need small biases; the
	# atlas is raised for the desktop captures (Quest budget: one 40 m cascade).
	sun.shadow_bias = SHADOW_BIAS
	sun.shadow_normal_bias = SHADOW_NORMAL_BIAS
	RenderingServer.directional_shadow_atlas_set_size(SHADOW_ATLAS, true)
	# Soft shadows: GTA filters its cascades (soft penumbra, thin struts give
	# lighter bands). Godot PCSS from the sun's angular size; desktop quality
	# (the Quest profile keeps hard 2x2 PCF).
	sun.light_angular_distance = SUN_ANGULAR_DIAMETER
	RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_HIGH)
	add_child(sun)
	# Directional ambient with bounce: warm light thrown back from the sunlit
	# ground, arriving from the side away from the sun and from below.
	bounce = DirectionalLight3D.new()
	bounce.name = "GtaDirectionalAmbient"
	bounce.shadow_enabled = false
	bounce.light_specular = 0.0
	add_child(bounce)
	var sd := apply_values()
	_calibration_pass(OS.get_environment("QC_PASS"))
	print("[gta_environment] region=%s sun_dir=%s sun_energy=%.2f" % [region, sd, sun.light_energy])

## Directional light direction (towards the light): the sun by day. The Quest
## environment overrides this to switch to the moon at night.
func light_direction() -> Vector3:
	return sun_direction()

## Every timecycle-driven value (sky, sun, ambient, fog, exposure) from `tc`;
## called once by _build() and again whenever the frame changes (time of day,
## weather). Returns the sun direction used.
func apply_values() -> Vector3:
	var s := HDR_SCALE
	sky_mat.set_shader_parameter("zenith_col", vec("sky_zenith_col") * v("sky_zenith_col_inten", 1.0))
	sky_mat.set_shader_parameter("zenith_transition_col", vec("sky_zenith_transition_col") * v("sky_zenith_transition_col_inten", 1.0))
	sky_mat.set_shader_parameter("azimuth_east_col", vec("sky_azimuth_east_col") * v("sky_azimuth_east_col_inten", 1.0))
	sky_mat.set_shader_parameter("azimuth_transition_col", vec("sky_azimuth_transition_col") * v("sky_azimuth_transition_col_inten", 1.0))
	sky_mat.set_shader_parameter("azimuth_west_col", vec("sky_azimuth_west_col") * v("sky_azimuth_west_col_inten", 1.0))
	sky_mat.set_shader_parameter("zenith_transition_position", v("sky_zenith_transition_position", 0.3))
	sky_mat.set_shader_parameter("zenith_transition_east_blend", v("sky_zenith_transition_east_blend", 0.7))
	sky_mat.set_shader_parameter("zenith_transition_west_blend", v("sky_zenith_transition_west_blend", 0.7))
	sky_mat.set_shader_parameter("zenith_blend_start", v("sky_zenith_blend_start", 0.0))
	sky_mat.set_shader_parameter("azimuth_transition_position", v("sky_azimuth_transition_position", 0.5))
	sky_mat.set_shader_parameter("sky_hdr", v("sky_hdr", 32.0) * SKY_SCALE)
	sky_mat.set_shader_parameter("elev_power", SKY_ELEV_POWER)
	sky_mat.set_shader_parameter("haze_height", SKY_HAZE_HEIGHT)
	sky_mat.set_shader_parameter("sun_col", vec("sky_sun_col"))
	sky_mat.set_shader_parameter("sun_disc_col", vec("sky_sun_disc_col"))
	sky_mat.set_shader_parameter("sun_disc_size", v("sky_sun_disc_size", 2.0))
	sky_mat.set_shader_parameter("sun_hdr", v("sky_sun_hdr", 255.0) * s)
	sky_mat.set_shader_parameter("sun_influence_radius", v("sky_sun_influence_radius", 30.0))
	sky_mat.set_shader_parameter("sun_scatter_inten", v("sky_sun_scatter_inten", 4.0))
	sky_mat.set_shader_parameter("sun_mie_phase", v("sky_sun_miephase", 0.9))
	var sd := sun_direction()
	sky_mat.set_shader_parameter("sun_dir", sd)
	sky_mat.set_shader_parameter("east_dir", Vector3(1, 0, 0))
	var down := vec("light_natural_amb_down_col") * v("light_natural_amb_down_intensity") * s * AMB_SCALE
	var up := vec("light_natural_amb_up_col") * v("light_natural_amb_up_intensity") * v("light_natural_amb_up_intensity_mult", 1.0) * s * AMB_SCALE * AMB_UP_K
	down = _saturate(down, AMB_SATURATION)
	up = _saturate(up, AMB_UP_SATURATION if AMB_UP_SATURATION >= 0.0 else AMB_SATURATION)
	sky_mat.set_shader_parameter("amb_down", down)
	sky_mat.set_shader_parameter("amb_up", up)
	sky_mat.set_shader_parameter("amb_down_wrap", v("light_amb_down_wrap", 0.4) * AMB_WRAP_K)
	env.tonemap_white = v("postfx_tonemap_filmic_w", 4.0)
	env.tonemap_exposure = pow(2.0, v("postfx_exposure", 0.0))
	_set_fog_globals(sd)

	var ld := light_direction()
	var sc := col("light_dir_col")
	var grey := (sc.r + sc.g + sc.b) / 3.0
	sc = Color(grey + (sc.r - grey) * SUN_SATURATION, grey + (sc.g - grey) * SUN_SATURATION, grey + (sc.b - grey) * SUN_SATURATION)
	sun.light_color = sc.linear_to_srgb()  # timecycle colours are linear; Godot light colours are sRGB
	sun.light_energy = v("light_dir_mult") * s * LIGHT_PI
	sun.look_at_from_position(Vector3.ZERO, -ld, Vector3.UP if absf(ld.y) < 0.99 else Vector3.FORWARD)
	bounce.light_color = col("light_directional_amb_col").linear_to_srgb()
	bounce.light_energy = v("light_directional_amb_intensity") * v("light_directional_amb_intensity_mult", 1.0) * s * LIGHT_PI * DIR_AMB_SCALE * v("light_directional_amb_bounce_enabled", 1.0)
	var bd := Vector3(-ld.x, -0.5, -ld.z).normalized()   # direction towards the light
	bounce.look_at_from_position(Vector3.ZERO, -bd, Vector3.UP)
	# sky colour for specular reflections (gta_common.gdshaderinc): the
	# timecycle zenith-transition colour at sky brightness
	var skyc := vec("sky_zenith_transition_col") * v("sky_zenith_transition_col_inten", 1.0) * v("sky_hdr", 32.0) * SKY_SCALE
	_set_global("gta_sky_reflect", RenderingServer.GLOBAL_VAR_TYPE_VEC3, skyc)
	_set_global("gta_reflect_scale", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, REFLECT_SCALE)
	return sd
