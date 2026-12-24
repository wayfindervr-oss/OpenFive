class_name VehicleDials
extends Node
## The dashboard render target (script_rt_dials_* : the vehicle_dash_emissive
## surface over the dial faces). The game draws it each frame with a Scaleform
## movie: dashboard.gfx (cars, bikes, boats; vehicles.meta dashboardType ->
## SET_VEHICLE_TYPE with the movie's own DASHBOARD.VDT_* number) or
## aircraft_dials.gfx (VDT_MAVERICK: its layout is the script_rt_dials_maverick
## placeholder's), then SET_DASHBOARD_DIALS / SET_DASHBOARD_LIGHTS. Here the
## movies run in scripts/ui's player (converter: vehicles.py dials ->
## gamedata/ui/movies) inside a SubViewport whose texture replaces the
## placeholder.
##
## Budget: the vehicle the player sits in (or the one a capture looks into) gets
## a live viewport (redrawn when its values change); every other vehicle shares
## one at-rest render per dashboardType (rendered once).
##
## Values (the game's units are not documented; ASSUMED from the movies' own
## code): RPM, fuel, temperature 0..1; speed in the dial's unit against the
## class TOP_SPEED (km/h on the tailgater's face); aircraft compass / roll /
## pitch as fractions of a turn (getDialAngle(0, 360, x, false)).

const AIRCRAFT_TYPES := ["VDT_MAVERICK"]
## at rest, engine off (FITTED on the driver references: fuel needle position)
const REST_FUEL := 0.65
const REST_TEMP := 0.0

static var _shared: Dictionary = {}   # dashboardType -> VehicleDials (at rest)

var viewport: SubViewport
var player: GfxPlayer
var dash_type := ""
var aircraft := false
var _last := []

## Gauges round (11-30 headset: the asterope's dial faces with no needles). Four ways a dashboard the game draws got
## no needles here, fixed behind QC_OLD_DIALS=1 (all four as before):
##  * no dashboardType: vehicles.meta has none for asterope, asea2, felon and stockade3 (the raw entry has no
##    <dashboardType> at all), yet each has a dials render target (script_rt_schafter_dials: the tailgater's face;
##    stockade3's script_rt_dials_digital). The movie numbers VDT_DEFAULT -1 and draws DIAL_TAILGATER for it (and for
##    any type it has no branch for); a type left out is taken as that VDT_DEFAULT (INFERRED: the movie handles -1
##    explicitly, so the game sends it for some vehicles, and the three schafter-dash cars' placeholder is exactly the
##    tailgater's layout). Before: no type, no dials.
##  * a repeated element: tropic's entry has <dashboardType> twice (VDT_TRUCK both times); the export keeps both as a
##    list, read here as the last one (the later element overwrites). Before: '["VDT_TRUCK", "VDT_TRUCK"]', no layout.
##  * VDT_LAZER (the jets and big aircraft): dashboard.gfx has no DIAL_LAZER and draws the tailgater's car dials for
##    it. Their render target (script_rt_dials_lazer, 1024 x 512) is dials_lazer.gfx's layout (a 2048 x 1024 stage:
##    the aircraft gauges on the left, the HUD panel on the right; the same AIRCRAFT_DIALS class as aircraft_dials.gfx,
##    SET_DASHBOARD_DIALS with the same twelve values). Taken from dials_lazer.gfx once it is exported (converter:
##    vehicles.py dials); without it, dashboard.gfx as before.
##  * draw order (the live set): 19 of the 285 dials models (issi2, infernus, police2, stockade3, the boats' dinghy /
##    jetmax / tropic ...) lay a blended dial face (vehicle_dash_emissive, alpha bucket) under the render target, on
##    the same body mesh. Every blended vehicle surface has render priority 1 and the surfaces of one mesh share one
##    sort depth, so which of the two is drawn last was left to the sort: issi2's, infernus', police2's, bati's and
##    stockade3's needles came out under their faces (captures/veh_dials: none of them visible). The player's live copy
##    is drawn after the car's other blended surfaces (LIVE_RT_PRIORITY): the needles over the face as the face's
##    artwork expects. From the seat the glass beyond the dash is hidden by the dash's opaque surfaces under the
##    target, so the windows' order does not show. (The shared at-rest sets, seen from outside, keep priority 1.)
## And the aircraft values (update_aircraft): fractions of their dials, not knots and m/s.
static func old_dials() -> bool:
	return OS.get_environment("QC_OLD_DIALS") == "1"

const LIVE_RT_PRIORITY := 2

const LAZER_MOVIE := "dials_lazer"

## The dashboardType of a vehicle's manifest as the game reads it (see above): the vehicles.meta value, the last of a
## repeated one, VDT_DEFAULT for a model with a dials render target and no type. "" when it has no dials.
static func dash_type_of(manifest: Dictionary) -> String:
	var raw: Variant = manifest.get("vehicle", {}).get("dashboardType", "")
	if old_dials():
		return str(raw)
	var t := ""
	if raw is Array:
		for x in raw:
			if str(x) != "":
				t = str(x)
	elif raw != null:
		t = str(raw)
	if t == "" and not rt_name(manifest).is_empty():
		t = "VDT_DEFAULT"
	return t

## The first dials render target a manifest's materials draw (desc diffuse script_rt_*), or "".
static func rt_name(manifest: Dictionary) -> String:
	for key in manifest.get("materials", {}):
		var d = manifest["materials"][key]
		if d is Dictionary and str(d.get("diffuse", "")).begins_with("script_rt"):
			return str(d["diffuse"])
	return ""

static func movie_for(t: String) -> String:
	if t in AIRCRAFT_TYPES:
		return "aircraft_dials"
	if t == "VDT_LAZER" and not old_dials() and GfxLibrary.movie(LAZER_MOVIE) != null:   # (cached by GfxLibrary)
		return LAZER_MOVIE
	return "dashboard"

## Whether a dashboardType's movie is an aircraft one (AIRCRAFT_DIALS: update_aircraft's values).
static func is_aircraft_type(t: String) -> bool:
	return movie_for(t) != "dashboard"

## The render-target materials of a model (desc diffuse script_rt_*) and the
## placeholder's size.
static func rt_materials(model: GtaVehicleModel) -> Array:
	var out: Array = []
	var mats: Dictionary = model.manifest.get("materials", {})
	for key in model.materials:
		var d: Dictionary = mats.get(key, {})
		if str(d.get("diffuse", "")).begins_with("script_rt"):
			out.append([model.materials[key], str(d["diffuse"])])
	return out

## Shows the dials on `model`: live (its own viewport, driven by update_*) or
## the shared at-rest render of its dashboardType. Returns the VehicleDials used.
static func attach(model: GtaVehicleModel, live: bool) -> VehicleDials:
	var t := dash_type_of(model.manifest)
	var rts := rt_materials(model)
	if t.is_empty() or rts.is_empty() or GfxLibrary.movie(movie_for(t)) == null:
		if live:
			print("[dials] %s: none (type %s, %d render targets, movie %s)" % [model.model_name, t, rts.size(), movie_for(t)])
		return null
	var tex_size := Vector2i(512, 256)
	var img_path := GtaVehicleModel.VEH_DIR.path_join(model.model_name).path_join("tex").path_join(str(rts[0][1]))
	# the placeholder's size, from the imported texture (the headset's pack ships
	# only the imports: a raw PNG read failed there, "Error opening file ...
	# script_rt_*_dials.png"); the PNG itself only where there is no import
	if ResourceLoader.exists(img_path) or FileAccess.file_exists(img_path):
		var tex := VehicleMaterials.load_texture(img_path)
		if tex != null:
			tex_size = Vector2i(tex.get_size())
	var d: VehicleDials = null
	if live:
		# per-instance copies (the template's materials are shared by every
		# vehicle of the model)
		for r in rts:
			var copy: ShaderMaterial = GtaVehicleModel.copy_material(r[0] as ShaderMaterial) if GtaVehicleModel.COPY_NO_SYNC else (r[0] as ShaderMaterial).duplicate()   # (perf round 72 on High (5): no getters)
			if not old_dials():
				copy.render_priority = LIVE_RT_PRIORITY
			model.replace_material(r[0], copy)
			r[0] = copy
		# frontload round: a live set made ahead for this dashboardType and size (prewarm_spare, behind the loading
		# screen, or the last car's kept on exit), else made here (driver.enter.dials: 38-47 ms on the 10-22 headset)
		d = _take_spare("%s/%dx%d" % [t, tex_size.x, tex_size.y])
		if d != null:
			d.reparent(model, false)
			d.update_car(0.0, 0.0, REST_FUEL, REST_TEMP, 0)
			spares_used += 1
		else:
			d = VehicleDials.new()
			model.add_child(d)
			d._setup(t, tex_size, true)
			d.update_car(0.0, 0.0, REST_FUEL, REST_TEMP, 0)
	else:
		var key := "%s/%dx%d" % [t, tex_size.x, tex_size.y]
		var got: Variant = _shared.get(key)
		d = got if got != null and is_instance_valid(got) else null   # (one parented to a freed model: gone)
		if d == null:
			d = VehicleDials.new()
			var tree := Engine.get_main_loop() as SceneTree
			if tree != null:
				tree.root.add_child(d)
			else:
				model.add_child(d)   # (a SceneTree script's _init: no main loop yet)
			d._setup(t, tex_size)
			d.at_rest = true
			_shared[key] = d
			if d.aircraft:
				d.update_aircraft(0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
			else:
				d.update_car(0.0, 0.0, REST_FUEL, REST_TEMP, 0)
	if live:
		print("[dials] %s: live %s %s, %d surfaces" % [model.model_name, t, tex_size, rts.size()])
	for r in rts:
		var m: ShaderMaterial = r[0]
		m.set_shader_parameter("albedo_tex", d.texture())
		m.set_shader_parameter("has_albedo", true)
		m.set_shader_parameter("dash_dim", 1.0)
		m.set_shader_parameter("glass_alpha", 1.0)
	return d

## Frontload round: live dials made ahead, one per dashboardType and size ("<type>/<w>x<h>"), parked under the root
## (their movie asleep like the shared ones). A live set is a VehicleDials made as attach(live) makes it (_setup +
## update_car at rest), so a car entered with a spare starts from the same state. Made behind the loading screen for
## the pool's models and the scene's vehicles (prewarm_spare), and kept when the player leaves a car (park_spare;
## not after the Realism: Fuel lamp was lit). QC_FRONTLOAD=0: none.
static var _spares: Dictionary = {}
static var spares_used := 0

static func _take_spare(key: String) -> VehicleDials:
	var d: Variant = _spares.get(key)
	_spares.erase(key)
	return d if d != null and is_instance_valid(d) else null

## A live set for `model_name`'s dashboardType made now if there is none (true when one was already there or the model
## has no dials; false when this call made one: a heavy frame).
static func prewarm_spare(model_name: String, manifest: Dictionary) -> bool:
	if OS.get_environment("QC_DIALS") == "0" or not FrameProbe.frontload:
		return true
	var ts := _type_size(model_name, manifest)
	if ts.is_empty():
		return true
	var key := "%s/%dx%d" % [ts[0], (ts[1] as Vector2i).x, (ts[1] as Vector2i).y]
	var have: Variant = _spares.get(key)
	if have != null and is_instance_valid(have):
		return true
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return true
	var d := VehicleDials.new()
	d.name = "DialsSpare"
	tree.root.add_child(d)
	d._setup(str(ts[0]), ts[1], true)
	d.update_car(0.0, 0.0, REST_FUEL, REST_TEMP, 0)
	_spares[key] = d
	return false

## The player left the car: its live set is kept for the next car of that type and size (or freed).
static func park_spare(d: VehicleDials) -> void:
	if d == null or not is_instance_valid(d):
		return
	var tree := Engine.get_main_loop() as SceneTree
	var key := "%s/%dx%d" % [d.dash_type, d.rt_size.x, d.rt_size.y] if d.viewport != null else ""
	var have: Variant = _spares.get(key)
	if not FrameProbe.frontload or tree == null or key == "" or not d._lamps.is_empty() or (have != null and is_instance_valid(have)):
		d.queue_free()
		return
	d.reparent(tree.root, false)
	_spares[key] = d

## [dashboardType, render-target size] of a model, [] when it has no dials (as ensure_shared reads them).
static func _type_size(model_name: String, manifest: Dictionary) -> Array:
	var t := dash_type_of(manifest)
	var rt := rt_name(manifest)
	if t.is_empty() or rt.is_empty() or GfxLibrary.movie(movie_for(t)) == null:
		return []
	var tex_size := Vector2i(512, 256)
	var img_path := GtaVehicleModel.VEH_DIR.path_join(model_name).path_join("tex").path_join(rt)
	if ResourceLoader.exists(img_path) or FileAccess.file_exists(img_path):
		var tex := VehicleMaterials.load_texture(img_path)
		if tex != null:
			tex_size = Vector2i(tex.get_size())
	return [t, tex_size]

## Perf round 2: the shared at-rest dials a model's cars will use, made ahead in a frame of their own (traffic,
## trains): a dashboardType's first car made them in its own build (15-33 ms on the desktop proxy). True when
## they already exist (or the model has none); false when this call made them (the car waits a frame).
static func ensure_shared(model_name: String, manifest: Dictionary) -> bool:
	if OS.get_environment("QC_DIALS") == "0":
		return true
	var t := dash_type_of(manifest)
	var rt := rt_name(manifest)
	if t.is_empty() or rt.is_empty() or GfxLibrary.movie(movie_for(t)) == null:
		return true
	var tex_size := Vector2i(512, 256)
	var img_path := GtaVehicleModel.VEH_DIR.path_join(model_name).path_join("tex").path_join(rt)
	if ResourceLoader.exists(img_path) or FileAccess.file_exists(img_path):
		var tex := VehicleMaterials.load_texture(img_path)
		if tex != null:
			tex_size = Vector2i(tex.get_size())
	var key := "%s/%dx%d" % [t, tex_size.x, tex_size.y]
	var have: VehicleDials = _shared.get(key)
	if have != null and is_instance_valid(have):
		return true
	var d := VehicleDials.new()
	(Engine.get_main_loop() as SceneTree).root.add_child(d)
	d._setup(t, tex_size)
	d.at_rest = true
	_shared[key] = d
	if d.aircraft:
		d.update_aircraft(0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
	else:
		d.update_car(0.0, 0.0, REST_FUEL, REST_TEMP, 0)
	return false

const ViewportPool := preload("res://scripts/core/viewport_pool.gd")

## Text round 2 (11-08, user OK): the dials render at RT_SUPERSAMPLE x the placeholder's size and are copied into a
## mipmapped texture after each render (a SubViewport texture has no mip levels: seen from the driver's seat the
## 512 x 256 target was minified with no filtering below level 0, the LCD's radio text sparkled). The surfaces sample
## that copy (texture()). QC_OLD_DIAL_RT=1: the viewport's own texture at the placeholder's size, as before.
const RT_SUPERSAMPLE := 2
## (read when a set is made, not at class load: the headset's `--qc-env=` is applied by the Game autoload after the
## class may have loaded)
static func old_rt() -> bool:
	return OS.get_environment("QC_OLD_DIAL_RT") == "1"
## the placeholder's size (the shared / spare keys)
var rt_size := Vector2i.ZERO
var _mip_tex: DrawableTexture2D
var _blits := 0
static var blits_total := 0

## What the dial surfaces sample: the mipmapped copy, or the viewport's texture (QC_OLD_DIAL_RT=1).
func texture() -> Texture2D:
	return _mip_tex if _mip_tex != null else viewport.get_texture()

## `hi`: a live set (the player's car, the spares): supersampled and mipmapped. The shared at-rest sets (traffic,
## 20-29 types on a drive) stay at the placeholder's size (memory).
func _setup(t: String, size: Vector2i, hi := false) -> void:
	dash_type = t
	aircraft = is_aircraft_type(t)
	rt_size = size
	viewport = ViewportPool.take()   # (made ahead: perf round 72 on High (12))
	if hi and not old_rt():
		size *= RT_SUPERSAMPLE
		_mip_tex = DrawableTexture2D.new()
		_mip_tex.setup(size.x, size.y, DrawableTexture2D.DRAWABLE_FORMAT_RGBA8, Color(0, 0, 0, 0), true)
	viewport.size = size
	viewport.transparent_bg = true
	viewport.disable_3d = true
	# (a supersampled set needs no MSAA: 4 samples a texel already, and the 4x buffer would be 8 MB)
	viewport.msaa_2d = Viewport.MSAA_DISABLED if _mip_tex != null else Viewport.MSAA_4X
	viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	add_child(viewport)
	player = GfxPlayer.new()
	viewport.add_child(player)
	if not player.load_movie(movie_for(t)):
		return
	var st := player.stage_size()
	player.scale = Vector2(size.x / st.x, size.y / st.y)
	if not aircraft:
		player.call_method("SET_VEHICLE_TYPE", [float(type_number(player, t))])

var _frames_left := 0

## The movie's number for a dashboardType: DASHBOARD.prototype.VDT_* (the
## constants live on the class prototype, read through the root's TIMELINE
## instance). Until the feel round the lookup went through the class object
## (com.rockstargames...DASHBOARD.VDT_*), which has no such members: every
## vehicle got -1, VDT_DEFAULT (the tailgater's layout), so the needles of every
## other layout sat at the wrong pivots and angles (infernus VDT_BANSHEE, bagger
## VDT_ZTYPE, bodhi2 VDT_DUKES ...).
static func type_number(p: GfxPlayer, t: String) -> int:
	var n: Variant = p.get_value_path("TIMELINE." + t)
	if n == null:
		n = p.get_value_path("com.rockstargames.gtav.levelDesign.DashboardDials.DASHBOARD.prototype." + t)
	if n == null:
		push_warning("dials: no layout number for %s (VDT_DEFAULT)" % t)
		return -1
	return int(n)

func _redraw(vals: Array) -> void:
	_last = vals
	# the player redraws its canvas on its own frame: the viewport renders on
	# the next few frames (once each), then sleeps until the values change
	_frames_left = 4
	if player != null:
		player.paused = false
	set_process(true)

## Perf round 72 on High (6): with its frames done the dials node leaves the process list too (its _process did
## nothing until the next _redraw, which puts it back). QC_DIALS_IDLE_PROCESS=1: as before.
static var IDLE_PROCESS := OS.get_environment("QC_DIALS_IDLE_PROCESS") == "1"

func _ready() -> void:
	if _frames_left == 0 and not IDLE_PROCESS:
		set_process(false)

## Memory round 2 (10-31): a shared at-rest render (one per dashboardType and size, `at_rest`) is drawn once and never
## changes: once its last frame is drawn its movie goes (a dashboard.gfx player: ~2.9 MB of Godot memory and ~0.5 MB
## of the native AVM1 core's each; 20-29 of them on a drive), the viewport keeps the picture (UPDATE_DISABLED keeps
## the render target). The live dials (the player's car, the spares) keep theirs. QC_DIALS_KEEP_MOVIE=1: as before.
static var RELEASE_AT_REST := OS.get_environment("QC_DIALS_KEEP_MOVIE") != "1"
static var released_movies := 0
var at_rest := false
var _drawn_wait := 0

var _blit_next := false

## Headset bugs 11-10 (1): the engine's default texture_blit shader is `render_mode blend_mix`
## (servers/rendering/renderer_rd/storage_rd/texture_storage.cpp), so each copy was blended over the last one: the
## viewport's transparent texels left the old contents in place and every needle position the drive reached stayed
## drawn (the user's "yellow blur from 0 to the max"). The copy now replaces the texture (blend_disabled: the
## viewport's RGBA, transparent texels included, copied as is). QC_OLD_DIAL_BLIT_MIX=1: the default blend, as before.
const REPLACE_BLIT_CODE := "shader_type texture_blit;\nrender_mode blend_disabled;\nuniform sampler2D source_texture0 : hint_blit_source0;\nvoid blit() {\n\tCOLOR0 = texture(source_texture0, UV) * MODULATE;\n}\n"
static var _replace_mat: ShaderMaterial
static func old_blit_mix() -> bool:
	return OS.get_environment("QC_OLD_DIAL_BLIT_MIX") == "1"
static func replace_material() -> ShaderMaterial:
	if _replace_mat == null:
		var sh := Shader.new()
		sh.code = REPLACE_BLIT_CODE
		_replace_mat = ShaderMaterial.new()
		_replace_mat.shader = sh
	return _replace_mat

## Headset bugs 11-10 (5): DrawableTexture2D.generate_mipmaps() leaks on Godot 4.7.2. Each call makes a new texture view
## per mip level (TextureStorage::texture_drawable_generate_mipmaps: texture_create_shared_from_slice, never freed) and
## with it a framebuffer and uniform sets in the RD caches, keyed on that new view. The live dials called it after every
## render, and while driving that is every frame: native memory grew +230..300 MB/min on the 11-09 19:42 drive (pigalle,
## a 1024 x 1024 copy, 10 views a call) and lmkd killed the game at 6.3 GB. Now each level is written by its own blit
## from the viewport (blit_rect's `mipmap`: the level's cached slice, a framebuffer made once): level 0 is a copy, and
## level k a box filter over the 2^k x 2^k source texels under each texel (bilinear taps, at most 8 x 8 of them).
## QC_OLD_DIAL_MIPGEN=1: the engine's generate_mipmaps after a replace copy, as before (the leak).
const LEVEL_BLIT_CODE := "shader_type texture_blit;\nrender_mode blend_disabled;\nuniform sampler2D source_texture0 : hint_blit_source0, filter_linear;\nuniform int level = 0;\nvoid blit() {\n\tif (level <= 0) {\n\t\tCOLOR0 = texture(source_texture0, UV) * MODULATE;\n\t} else {\n\t\tvec2 ts = 1.0 / vec2(textureSize(source_texture0, 0));\n\t\tint n = min(1 << (level - 1), 8);\n\t\tfloat span = float(1 << level);\n\t\tvec2 base = UV - 0.5 * span * ts;\n\t\tvec4 acc = vec4(0.0);\n\t\tfor (int y = 0; y < n; y++) {\n\t\t\tfor (int x = 0; x < n; x++) {\n\t\t\t\tacc += texture(source_texture0, base + (vec2(float(x), float(y)) + 0.5) * (span / float(n)) * ts);\n\t\t\t}\n\t\t}\n\t\tCOLOR0 = acc / float(n * n) * MODULATE;\n\t}\n}\n"
static var _level_mats: Array = []
static func old_mipgen() -> bool:
	return OS.get_environment("QC_OLD_DIAL_MIPGEN") == "1"
## The mip levels of a mipmapped texture of `size` (as DrawableTexture2D makes them: Image's count + 1).
static func mip_levels(size: Vector2i) -> int:
	var n := 1
	var w := size.x
	var h := size.y
	while w > 1 or h > 1:
		w = maxi(1, w >> 1)
		h = maxi(1, h >> 1)
		n += 1
	return n
static func level_materials(levels: int) -> Array:
	if _level_mats.size() < levels:
		var sh: Shader = _level_mats[0].shader if not _level_mats.is_empty() else null
		if sh == null:
			sh = Shader.new()
			sh.code = LEVEL_BLIT_CODE
		for lv in range(_level_mats.size(), levels):
			var m := ShaderMaterial.new()
			m.shader = sh
			m.set_shader_parameter("level", lv)
			_level_mats.append(m)
	return _level_mats.slice(0, levels)

## The last frame's render copied into the mipmapped texture (its levels rebuilt): the copy runs one frame after the
## render was asked for (the viewport draws at the end of the frame that asked).
func _blit() -> void:
	_blit_next = false
	if _mip_tex == null or viewport == null:
		return
	var full := Rect2i(Vector2i.ZERO, viewport.size)
	if old_blit_mix():
		_mip_tex.blit_rect(full, viewport.get_texture())
		_mip_tex.generate_mipmaps()
	elif old_mipgen():
		_mip_tex.blit_rect(full, viewport.get_texture(), Color(1, 1, 1, 1), 0, replace_material())
		_mip_tex.generate_mipmaps()
	else:
		var mats := level_materials(mip_levels(viewport.size))
		for lv in mats.size():
			_mip_tex.blit_rect(full, viewport.get_texture(), Color(1, 1, 1, 1), lv, mats[lv])
	_blits += 1
	blits_total += 1

func _process(_dt: float) -> void:
	if _blit_next:
		_blit()
	if _frames_left > 0 and viewport != null:
		_frames_left -= 1
		viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
		_blit_next = _mip_tex != null
		# the movie sleeps with the viewport (stability: the shared at-rest dials of every dashboard type ran
		# their ActionScript frame loop every frame, drawn once): woken by the next value change
		if _frames_left == 0 and player != null:
			player.paused = true
		_drawn_wait = 0
		if _frames_left == 0 and at_rest and RELEASE_AT_REST and player != null:
			return   # (processed on: the movie goes once this render is drawn)
	elif at_rest and RELEASE_AT_REST and _frames_left == 0 and player != null:
		# (one frame after the last UPDATE_ONCE: that render has been queued with the movie still there)
		_drawn_wait += 1
		if _drawn_wait >= 2:
			player.queue_free()
			player = null
			released_movies += 1
		else:
			return
	if _frames_left == 0 and not IDLE_PROCESS and not _blit_next:
		set_process(false)

## Cars, bikes, boats: rpm 0..1, speed (dial unit), fuel 0..1, temp 0..1, gear.
func update_car(rpm: float, speed: float, fuel: float, temp: float, gear: int) -> void:
	if player == null or player.movie_def == null or aircraft:
		return
	var vals := [snappedf(rpm, 0.005), snappedf(speed, 0.5), fuel, temp, gear]
	if vals == _last:
		return
	player.call_method("SET_DASHBOARD_DIALS", [rpm, speed, fuel, temp, 0.0, 0.0, temp, 0.0, temp, float(gear)])
	_redraw(vals)

## The warning lamps (SET_DASHBOARD_LIGHTS: indicator left / right, handbrake, engine, ABS, petrol, oil,
## headlights, full beam, battery, shift lights 1-5; each lamp's frame 1 off, 2 on). Only the Realism: Fuel
## mode calls it (the petrol lamp, RealismFuel.LOW_FRAC); the default game never does, as before.
var _lamps := []
func update_lights(petrol: bool) -> void:
	if player == null or player.movie_def == null or aircraft:
		return
	var vals := [petrol]
	if vals == _lamps:
		return
	_lamps = vals
	var a: Array = []
	a.resize(15)
	a.fill(0.0)
	a[5] = 1.0 if petrol else 0.0
	player.call_method("SET_DASHBOARD_LIGHTS", a)
	_redraw(_last)

## Aircraft: GTA heading (degrees, 0 = north, counter-clockwise), roll / pitch
## (degrees), air speed (knots), vertical speed (m/s), altitude (m).
func update_aircraft(heading: float, roll: float, pitch: float, air_speed: float, vert_speed: float, altitude: float) -> void:
	if player == null or player.movie_def == null or not aircraft:
		return
	var vals := [snappedf(heading, 0.5), snappedf(roll, 0.5), snappedf(pitch, 0.5), snappedf(air_speed, 0.5),
		snappedf(vert_speed, 0.2), snappedf(altitude, 1.0)]
	if vals == _last:
		return
	# the card turns with the compass heading (clockwise from north): GTA's
	# heading grows counter-clockwise (veh_maverick_pilot, heading 270: E on top)
	var compass := fposmod(-heading, 360.0) / 360.0
	# altimeter: feet; the short hand (alt_small) 10000 ft per turn, the long one 1000
	# (the faces' scales; ASSUMED units)
	var ft := altitude * 3.28084
	var asi := air_speed
	var vsi := vert_speed
	if not old_dials():
		# gauges round (11-30): getDialAngle(min, max, scale) turns a needle to min + (max - min) x scale, so the
		# values are fractions of their dial; until now the knots and m/s went in as they were (at 120 knots the air
		# speed needle sat 120 turns on, on 0, and it spun 345 deg a knot in flight). Both movies' faces
		# (aircraft_dials, dials_lazer): AIR SPEED KNOTS with 0 at the top and 160 at AIR_SPEED_MAX_ROT 345 (20 knots a
		# 43 deg tick): knots / 160. VERTICAL SPEED 1000 FT PER MIN with 0 at 9 o'clock and 2 at 3 o'clock, down below;
		# the movie turns it by getDialAngle(-90, 90, value / 4): 0 -> -90 (the face's 0), 4 -> 90 (2000 ft/min), so
		# the value is ft/min / 500. INFERRED from the faces (the game's own values are not documented); held at the
		# faces' ends (160 knots, +-2000 ft/min) as a real gauge pegs.
		asi = clampf(air_speed / ASI_FULL_KNOTS, 0.0, 1.0)
		vsi = clampf(vert_speed * 196.850394 / VSI_FPM_PER_UNIT, -4.0, 4.0)
	# fuel, temp, oil pressure, battery, fuel psi, air speed, vertical air speed,
	# compass, roll, pitch, altitude small, altitude large (getDialAngle fractions)
	player.call_method("SET_DASHBOARD_DIALS", [REST_FUEL, REST_TEMP, 0.0, 0.0, 0.0, asi, vsi, compass,
		roll / 360.0, pitch / 360.0, fposmod(ft, 10000.0) / 10000.0, fposmod(ft, 1000.0) / 1000.0])
	_redraw(vals)

## the aircraft faces' scales (update_aircraft): the air speed dial's full turn, the vertical speed value's unit
const ASI_FULL_KNOTS := 160.0
const VSI_FPM_PER_UNIT := 500.0
