class_name GfxPanel3D
extends Node3D
## Shows 2D Scaleform content (a GfxPlayer, GfxRadar, GfxPauseMap ...) in VR:
## the content renders into a SubViewport (only when it changed) that textures
## an unshaded quad. This is the one deliberate VR difference: the game draws
## these movies flat on the screen; here they sit on a surface in the world
## (the phone screen in the hand, the HUD on a panel), at the movie's own
## layout, fonts and colours.

var viewport: SubViewport
var quad: MeshInstance3D
var content: Node2D
var size_m := Vector2(0.3, 0.2)
var _last_renders := -1

static func make(p_content: Node2D, px: Vector2i, metres: Vector2) -> GfxPanel3D:
	var p := GfxPanel3D.new()
	p.content = p_content
	p.size_m = metres
	p.viewport = SubViewport.new()
	p.viewport.size = px
	p.viewport.transparent_bg = true
	p.viewport.msaa_2d = Viewport.MSAA_4X
	p.viewport.disable_3d = true
	p.viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	p.add_child(p.viewport)
	p.viewport.add_child(p_content)
	p.quad = MeshInstance3D.new()
	var m := QuadMesh.new()
	m.size = metres
	p.quad.mesh = m
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_texture = p.viewport.get_texture()
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	p.quad.material_override = mat
	p.quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.add_child(p.quad)
	if not old_help_text():
		p._make_eye_quad()
	_panels.append(weakref(p))
	_hook_late()
	return p

# --- Help text legibility (11-11): the eye-buffer quad's sampling ----------------------------------------------------
## A panel's SubViewport texture has no mip levels (a ViewportTexture: "linear with mipmaps" on it is plain bilinear),
## and on the headset the eye buffer is coarser than the panel: the script screen's 1280 px over 1.6 m at 1.6 m are
## 1280 texels per radian against the eye buffer's ~696 px per radian at Normal (2208 x 0.7 px over 96 degrees), 1.84
## texels per eye pixel (more at the GPU governor's lower scales and where foveation thins the pixels). One bilinear
## fetch per pixel weighs the texels by a two-texel tent around the pixel's centre: a one-texel glyph stroke counts
## fully when it lies on a pixel's centre and 8 % when it lies between two (0.92 texels from both), so strokes came
## and went with the head's sub-pixel motion: the help text "broken up and smeared, strokes missing" (headset 11-11).
## Now the quad in the eye buffer is drawn by `eye_quad` with 2 x 2 fetches over the pixel's footprint (four bilinear
## fetches a quarter pixel out along the screen-space derivatives: the same stroke counts 27 - 54 % wherever it lies;
## `stroke_weight`), blended as what the texture is, premultiplied by its alpha (canvas blending over a transparent
## target leaves colour x alpha; the StandardMaterial3D multiplied by alpha once more, so soft edges and text with no
## box behind it, the subtitles, came out at alpha squared: thinner and darker than on the game's flat screen).
## `quad` stays the panel's handle: its transform, its visibility (the layer switch) and its StandardMaterial3D
## (no_depth_test, render_priority, albedo_color: what the callers and the layer code set and read) are followed
## every frame; it is in no render layer itself.
## QC_OLD_HELP_TEXT=1: before (the quad drawn by its StandardMaterial3D, one fetch; the script screens in the eye
## buffer, GfxScreen).
static var _old_help := -1
var eye_quad: MeshInstance3D
var _eye_mat: ShaderMaterial
var _eye_nodepth := false
static var _eye_shaders := {}
## the fetches per axis of the eye quad's footprint filter (2 x 2)
const EYE_TAPS := 2

static func old_help_text() -> bool:
	if _old_help < 0:
		_old_help = 1 if OS.get_environment("QC_OLD_HELP_TEXT") == "1" else 0
	return _old_help == 1

## Panel texels per eye-buffer pixel at the centre of a view straight at a panel `px_per_m` dense, `dist` m away, in
## an eye buffer `eye_h` px high over `fov_deg` vertically (above 1: the panel is minified).
static func texels_per_eye_pixel(px_per_m: float, dist: float, eye_h: float, fov_deg: float) -> float:
	var eye_px_per_rad := 0.5 * eye_h / tan(deg_to_rad(fov_deg) * 0.5)
	return px_per_m * dist / eye_px_per_rad

## The weight of a one-texel-wide stroke in a pixel whose centre is `d` texels from it, with `taps` bilinear fetches
## per axis spread over a footprint `fp` texels wide (1 tap: the centre; 2: a quarter of the footprint out, the eye
## quad's shader). Along one axis.
static func stroke_weight(fp: float, taps: int, d: float) -> float:
	var w := 0.0
	for i in taps:
		var o := ((i + 0.5) / taps - 0.5) * fp
		w += maxf(0.0, 1.0 - absf(d - o))
	return w / taps

static func eye_shader(no_depth: bool) -> Shader:
	if not _eye_shaders.has(no_depth):
		var sh := Shader.new()
		sh.code = "shader_type spatial;
render_mode unshaded, blend_premul_alpha, cull_disabled, shadows_disabled, depth_draw_never%s;
uniform sampler2D panel_tex : source_color, filter_linear, repeat_disable;
uniform vec4 tint : source_color = vec4(1.0);
void fragment() {
	// the pixel's footprint on the panel, 2 x 2 bilinear fetches a quarter of it out from the centre
	vec2 dx = dFdx(UV) * 0.25;
	vec2 dy = dFdy(UV) * 0.25;
	vec4 a = texture(panel_tex, UV - dx - dy);
	vec4 b = texture(panel_tex, UV + dx - dy);
	vec4 c = texture(panel_tex, UV - dx + dy);
	vec4 d = texture(panel_tex, UV + dx + dy);
	// (the panel's texture is premultiplied by its alpha, and so is what goes out)
	vec4 s = (a + b + c + d) * 0.25;
	ALBEDO = s.rgb * tint.rgb * tint.a;
	ALPHA = s.a * tint.a;
}
" % (", depth_test_disabled" if no_depth else "")
		_eye_shaders[no_depth] = sh
	return _eye_shaders[no_depth]

func _make_eye_quad() -> void:
	eye_quad = MeshInstance3D.new()
	eye_quad.name = "EyeQuad"
	eye_quad.mesh = quad.mesh
	eye_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	quad.add_child(eye_quad)
	quad.layers = 0
	_sync_eye_quad()

## The eye quad follows the handle quad's mesh and material settings (see above). A caller that replaced the quad's
## material with one of its own gets its quad back as it is.
func _sync_eye_quad() -> void:
	if eye_quad == null:
		return
	var m := quad.material_override as BaseMaterial3D
	if m == null:
		eye_quad.visible = false
		quad.layers = 1
		return
	if eye_quad.mesh != quad.mesh:
		eye_quad.mesh = quad.mesh
	if _eye_mat == null or _eye_nodepth != m.no_depth_test:
		_eye_nodepth = m.no_depth_test
		_eye_mat = ShaderMaterial.new()
		_eye_mat.shader = eye_shader(_eye_nodepth)
		_eye_mat.set_shader_parameter("panel_tex", m.albedo_texture)
		_eye_mat.set_shader_parameter("tint", m.albedo_color)
		_eye_tint = m.albedo_color
		_eye_tex = m.albedo_texture
		eye_quad.material_override = _eye_mat
	if _eye_mat.render_priority != m.render_priority:
		_eye_mat.render_priority = m.render_priority
	if _eye_tint != m.albedo_color:
		_eye_tint = m.albedo_color
		_eye_mat.set_shader_parameter("tint", _eye_tint)
	if _eye_tex != m.albedo_texture:
		_eye_tex = m.albedo_texture
		_eye_mat.set_shader_parameter("panel_tex", _eye_tex)

var _eye_tint := Color.WHITE
var _eye_tex: Texture2D

# --- Text round 2 (11-08, user OK): the panels as OpenXR quad composition layers ------------------------------------
## On the headset each panel's SubViewport renders into an OpenXR quad layer (OpenXRCompositionLayerQuad) that the
## compositor samples at display resolution, instead of the 0.7-0.9x eye buffer re-sampling the panel's texture (no
## mip levels: the HUD text sparkled, the phone's small text blurred). Same content, size, place and order:
##   * a panel drawn over everything (its quad's material has no depth test: the radar, the script screen, the
##     pause / save menus, the radio wheel, the weapon HUD) is an overlay layer, sort order 1000 + its render
##     priority, so the panels keep their order among themselves and stay over the whole eye buffer as before;
##   * a depth-tested panel (the phone in the hand) is an underlay (sort order -1) with Godot's hole punch: its quad
##     in the eye buffer is a depth-tested hole, so a hand or a gun in front of it still covers it.
##   * while an eye-buffer cover above a panel's priority is up (the pause backdrop, `eye_cover_priority`), that
##     panel goes back to its eye-buffer quad, so it is dimmed under the backdrop exactly as before.
## The layer follows the quad each frame just before drawing (RenderingServer.frame_pre_draw), in the XR origin's
## space, scale folded into its size. QC_OLD_HUD_IN_EYE=1 or `--hud-in-eye`: the quads in the eye buffer, as before
## (critic runs, a fallback); the desktop never uses layers.
static var _panels: Array = []
static var _hooked := false
static var _old_in_eye := -1
static var _origin: XROrigin3D
static var _last_use := false
## an eye-buffer element over the panels below this render priority is visible (game_ui: the pause backdrop, 100)
static var eye_cover_priority := -1000
## counts (tests, logs)
static var layers_live := 0
## supersampling of the compositor's sampling (XR_FB_composition_layer_settings: 0 off, 1 normal, 2 quality): the
## panels' textures are larger than their size on the display (the radar 764 px over ~260 display px)
const LAYER_SUPERSAMPLING := 2
const OVERLAY_BASE := 1000

var layer: OpenXRCompositionLayerQuad
var _layer_failed := false
var _layer_forced_frames := 0
var _layer_mode := 0   # 0 eye quad, 1 overlay layer, 2 underlay layer (hole punch)
## (log) times this panel's layer was shown: each show gives the layer a new swapchain (OpenXRCompositionLayer drops its
## viewport while hidden)
var layer_shows := 0
var _shown_frames := 0
## false: this panel stays in the eye buffer. Content that reads the screen (hint_screen_texture, a CanvasGroup: the
## pause map, the pause backdrop, the weapon wheel's blur) cannot draw into a layer's swapchain on Godot 4.7 Mobile
## (headset 11-08: "Mismatch fragment shader output mask (1) and framebuffer color output mask (2)", then a null
## pipeline and a crash): the pause / save menus and the weapon HUD. Opt-in: only the panels checked on the headset
## (show / hide / back from the pause backdrop) set it: the radar HUD and the phone (game_ui.gd).
var layer_ok := false
const LAYER_AFTER_FRAMES := 3
## Help text legibility (11-11). true: the layer shows a copy of the panel's viewport, not the viewport itself: a
## second SubViewport holding one TextureRect of the panel's texture draws into the layer's swapchain, after each
## draw of the panel. The panel's own viewport keeps its 4x MSAA (the movies' glyphs are triangle meshes: their only
## edge antialiasing), which a layer's single-sampled swapchain cannot have. For a panel the compositor shows near
## 1 : 1 (the script screen: 1280 texels per radian on a ~25 px per degree display); the radar and the phone are
## minified ~3x there and stay as they were checked on the headset.
var layer_copy := false
var _copy_vp: SubViewport
const COPY_FRAMES := 2

## Text layers round (12-01; the user: "the radio menu did not get the same treatment that the pause menu got, please
## also do it for any and all text being displayed"). The panels that show text and had no copy (the radio wheel, the
## phone) get the help text's treatment: a composition layer drawn from a copy of their antialiased viewport, the
## per-frame check leaving SubViewports out. QC_OLD_TEXT_LAYERS=1: before (the radio wheel in the eye buffer, the
## phone's viewport single-sampled straight into its layer).
static var _old_text_layers := -1

static func old_text_layers() -> bool:
	if _old_text_layers < 0:
		_old_text_layers = 1 if OS.get_environment("QC_OLD_TEXT_LAYERS") == "1" else 0
	return _old_text_layers == 1

## The help text's treatment for this panel (layer from a copy, SubViewports out of the check); false under
## QC_OLD_TEXT_LAYERS=1.
func text_layer() -> bool:
	if old_text_layers():
		return false
	layer_ok = true
	layer_copy = true
	skip_viewports = true
	return true

## Text layers round (12-01, the lead): the screen fades are eye-buffer covers in front of the eyes (the death / arrest
## fade, DeathFlow, priority 127; the cutscene cut's black, the comfort fade on seating, the switch blink, 127; the
## loading screen's void, 100), and a composition layer is composited over the whole eye buffer: the layered text
## (the WASTED shard on the weapon HUD stage, the script screen's copy) stayed bright through the 2.5 s death fade,
## where the game's fade darkens the whole screen, HUD and messages included. While any fade is up (`set_fade`, its
## source's opacity above FADE_EPS) every layered panel goes back to its eye-buffer quad, as under the pause backdrop,
## so the fade covers it exactly as it covered the eye-buffer panels before the layers (the same quad, the same
## priority order: a panel at or under the fade's priority darkens with it). Composition layers have no colour scale
## in Godot 4.7's OpenXRCompositionLayer (XR_KHR_composition_layer_color_scale_bias is not exposed), so the layer
## itself cannot be dimmed in step. QC_OLD_FADE_LAYERS=1 (or QC_OLD_TEXT_LAYERS=1): the layers stay up through fades.
static var _fades := {}
static var _old_fade_layers := -1
const FADE_EPS := 0.001

## A screen fade's opacity now (0 clear .. 1 black), by source (&"death", &"cutscene", &"comfort", &"switch",
## &"loading"); 0 (or a freed source calling it with 0) ends it.
static func set_fade(source: StringName, a: float) -> void:
	if a > FADE_EPS:
		_fades[source] = a
	else:
		_fades.erase(source)

## Whether a screen fade covers the layered panels now (they draw in the eye buffer under it).
static func fade_cover() -> bool:
	if _fades.is_empty():
		return false
	if _old_fade_layers < 0:
		_old_fade_layers = 1 if OS.get_environment("QC_OLD_FADE_LAYERS") == "1" or old_text_layers() else 0
	return _old_fade_layers == 0

## The viewport that draws into the layer's swapchain.
func layer_source() -> SubViewport:
	return _copy_vp if _copy_vp != null else viewport

func _make_copy() -> void:
	_copy_vp = SubViewport.new()
	_copy_vp.name = "LayerCopy"
	_copy_vp.size = viewport.size
	_copy_vp.transparent_bg = true
	_copy_vp.disable_3d = true
	_copy_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var tr := TextureRect.new()
	tr.name = "Copy"
	tr.texture = viewport.get_texture()
	tr.stretch_mode = TextureRect.STRETCH_SCALE
	tr.set_anchors_preset(Control.PRESET_FULL_RECT)
	tr.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	# the panel's texture is premultiplied by its alpha (canvas blending over a transparent target): copied as it is
	var cm := CanvasItemMaterial.new()
	cm.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
	tr.material = cm
	_copy_vp.add_child(tr)
	add_child(_copy_vp)

static func layers_wanted() -> bool:
	if _old_in_eye < 0:
		var off := OS.get_environment("QC_OLD_HUD_IN_EYE") == "1" or "--hud-in-eye" in OS.get_cmdline_user_args() \
			or "--hud-in-eye" in LaunchGuard.file_args()
		_old_in_eye = 1 if off else 0
	return _old_in_eye == 0

static func _hook_late() -> void:
	if _hooked:
		return
	_hooked = true
	RenderingServer.frame_pre_draw.connect(_late_update)

## The XR origin the layers sit under (the current one).
static func _find_origin() -> XROrigin3D:
	if is_instance_valid(_origin) and _origin.is_inside_tree():
		return _origin
	_origin = null
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	var first: XROrigin3D = null
	for n in tree.root.find_children("*", "XROrigin3D", true, false):
		if first == null:
			first = n
		if (n as XROrigin3D).current:
			_origin = n
			break
	if _origin == null:
		# (no origin marked current: the XR camera's)
		var cam := tree.root.get_viewport().get_camera_3d()
		_origin = cam.get_parent() as XROrigin3D if cam != null and cam.get_parent() is XROrigin3D else first
	if _origin != null:
		print("[gfx_panel] layers under %s (current %s)" % [_origin.get_path(), _origin.current])
	return _origin

static func _xr_running() -> bool:
	var xr := XRServer.find_interface("OpenXR")
	return xr != null and xr.is_initialized() and OS.has_feature("android")

static func _late_update() -> void:
	var alive: Array = []
	var origin: XROrigin3D = null
	var use := layers_wanted() and _xr_running()
	if use:
		origin = _find_origin()
		use = origin != null
	if use != _last_use:
		_last_use = use
		print("[gfx_panel] composition layers %s (wanted %s, xr running %s, origin %s)" % [
			"on" if use else "off", layers_wanted(), _xr_running(), origin != null])
	var live := 0
	for w in _panels:
		var p := (w as WeakRef).get_ref() as GfxPanel3D
		if p == null:
			continue
		alive.append(w)
		if not p.is_inside_tree():
			continue
		if emulate_layers and not use:
			p._emulate_update()
			continue
		p._layer_update(origin if use else null)
		if p._layer_mode != 0 and p.layer != null and p.layer.visible:
			live += 1
	_panels = alive
	layers_live = live

## The layer mode the panel's quad material asks for (see above), 0 when its quad stays in the eye buffer.
func _wanted_mode() -> int:
	var m := quad.material_override as BaseMaterial3D if quad != null else null
	if m == null or not layer_ok or fade_cover():
		return 0
	if m.no_depth_test:
		return 0 if m.render_priority < eye_cover_priority else 1
	return 2

func _layer_update(origin: XROrigin3D) -> void:
	var want := 0 if origin == null or _layer_failed else _wanted_mode()
	var shown := is_visible_in_tree()
	_shown_frames = _shown_frames + 1 if shown else 0
	# a panel's first layer waits until its viewport has drawn a few frames in the eye buffer (the pause menu made and
	# shown in one frame crashed the headset when its layer took over a render target not yet drawn)
	if want != 0 and layer == null and shown and _shown_frames > LAYER_AFTER_FRAMES:
		_make_layer(origin)
		if layer == null:
			want = 0
	if layer != null and layer.get_parent() != origin and origin != null:
		layer.reparent(origin, false)
	if want == 0 or layer == null:
		# (no layer yet: a hidden panel keeps its quad until it is first shown)
		if _layer_mode != 0:
			_set_mode(0)
		return
	if want != _layer_mode:
		_set_mode(want)
	# the layer on the quad: world-locked in the origin's space, no scale (the size carries it)
	var g := quad.global_transform
	var s := g.basis.get_scale()
	var msize := (quad.mesh as QuadMesh).size if quad.mesh is QuadMesh else size_m
	var qs := Vector2(msize.x * s.x, msize.y * s.y)
	if not qs.is_equal_approx(layer.quad_size):
		layer.quad_size = qs
	var xf := origin.global_transform.affine_inverse() * Transform3D(g.basis.orthonormalized(), g.origin)
	if not xf.is_equal_approx(layer.transform):
		layer.transform = xf
	var so := OVERLAY_BASE + int((quad.material_override as BaseMaterial3D).render_priority) if _layer_mode == 1 else -1
	if layer.sort_order != so:
		layer.sort_order = so
	if layer.visible != shown:
		layer.visible = shown
		if shown:
			layer_shows += 1
			if layer_shows <= 5 or layer_shows % 50 == 0:
				print("[gfx_panel] %s: layer shown (%d times)" % [name, layer_shows])
			_layer_forced_frames = 1 if _copy_vp == null else COPY_FRAMES   # (a layer shown again has a new swapchain: draw it)
			layer_source().render_target_update_mode = SubViewport.UPDATE_ALWAYS
			return
	if _copy_vp != null:
		if not shown and not OLD_COPY_FOLLOW:
			# (11-30 follow-up) a hidden layer submits nothing and shows no copy: none is drawn (the panel's showing again
			# draws the copy anew, above)
			_copy_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
			return
		_drive_copy()
		return
	# the viewport draws into the layer's swapchain: a frame asked for (UPDATE_ONCE) is drawn as UPDATE_ALWAYS (an
	# UPDATE_ONCE viewport would get a static swapchain made anew for every draw), then the viewport sleeps again
	# (the layer keeps showing its last image)
	var um := viewport.render_target_update_mode
	if um == SubViewport.UPDATE_ONCE:
		viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_layer_forced_frames = 1
	elif um == SubViewport.UPDATE_ALWAYS and _layer_forced_frames > 0:
		_layer_forced_frames -= 1
		if _layer_forced_frames == 0:
			viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED

## The copy draws on the frames the panel draws and one more (should the copy's viewport be drawn before the panel's in
## a frame, the next one has it), then sleeps.
func _drive_copy() -> void:
	if _copy_vp.size != viewport.size:
		_copy_vp.size = viewport.size
	if _drawing_now():
		_copy_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_layer_forced_frames = COPY_FRAMES
	elif _copy_vp.render_target_update_mode == SubViewport.UPDATE_ALWAYS:
		_layer_forced_frames -= 1
		if _layer_forced_frames <= 0:
			_copy_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED

## Weapon wheel / pause menu round (11-30), desktop measurement and tests only: QC_LAYER_EMULATE=1 (or `emulate_layers`)
## runs a copy panel's layer work without a headset: the copy viewport made and drawn as `_layer_update` draws it for
## a shown layer, the eye quad hidden as a shown layer hides it. Nothing reaches a compositor; the panel's image is the
## copy's texture. Off the headset only (layers_wanted, a layer-capable panel in a layer mode).
static var emulate_layers := OS.get_environment("QC_LAYER_EMULATE") == "1"
var emulating := false

func _emulate_update() -> void:
	var want := layer_ok and layer_copy and layers_wanted() and _wanted_mode() != 0 and is_visible_in_tree()
	if want and not emulating:
		emulating = true
		if _copy_vp == null:
			_make_copy()
		quad.visible = false
		_layer_forced_frames = COPY_FRAMES
		_copy_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		if viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED:
			_ask_draw()
		return
	if not want and emulating:
		emulating = false
		quad.visible = true
		if _copy_vp != null:
			_copy_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		if viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED:
			_ask_draw()
		return
	if emulating:
		_drive_copy()

func _make_layer(origin: XROrigin3D) -> void:
	if layer_copy and _copy_vp == null:
		_make_copy()
	if _copy_vp == null and viewport.msaa_2d != Viewport.MSAA_DISABLED:
		_eye_msaa = viewport.msaa_2d
		viewport.msaa_2d = Viewport.MSAA_DISABLED
	print("[gfx_panel] %s: making a composition layer (%s px%s)" % [name, viewport.size, ", a copy" if _copy_vp != null else ""])
	var l := OpenXRCompositionLayerQuad.new()
	l.name = "%sLayer" % name
	l.layer_viewport = layer_source()
	l.alpha_blend = true
	l.quad_size = size_m
	l.visible = false
	origin.add_child(l)
	if not l.is_natively_supported():
		print("[gfx_panel] %s: composition layers not supported: the panel stays in the eye buffer" % name)
		l.queue_free()
		_layer_failed = true
		if _copy_vp != null:
			_copy_vp.queue_free()
			_copy_vp = null
		if _eye_msaa >= 0:
			viewport.msaa_2d = _eye_msaa as Viewport.MSAA
			_eye_msaa = -1
		return
	var ss := int(OS.get_environment("QC_LAYER_SS")) if OS.has_environment("QC_LAYER_SS") else LAYER_SUPERSAMPLING
	if ss > 0:
		l.set("XR_FB_composition_layer_settings/manual/supersampling_mode", ss)
	layer = l
	print("[gfx_panel] %s: composition layer %s px on %s m (supersampling %d)" % [name, viewport.size, size_m, ss])

## the viewport's 2D MSAA in the eye buffer (a layer's swapchain is single-sampled: a multisampled viewport drawing
## into it crashed the render thread on the headset; the layer's texture is minified ~3x on the display anyway)
var _eye_msaa := -1

func _set_mode(mode: int) -> void:
	if mode != 0 and _copy_vp == null and viewport.msaa_2d != Viewport.MSAA_DISABLED:
		_eye_msaa = viewport.msaa_2d
		viewport.msaa_2d = Viewport.MSAA_DISABLED
	# (back in the eye buffer the viewport stays single-sampled: switching a viewport that drew into a layer's swapchain
	# back to 4x MSAA crashed the headset (headset 11-08, the HUD under the pause backdrop); QC_LAYER_RESTORE_MSAA=1:
	# restore it, a test)
	elif mode == 0 and _eye_msaa >= 0 and OS.get_environment("QC_LAYER_RESTORE_MSAA") == "1":
		viewport.msaa_2d = _eye_msaa as Viewport.MSAA
		_eye_msaa = -1
	_layer_mode = mode
	if layer != null:
		layer.enable_hole_punch = mode == 2
		layer.sort_order = -1 if mode == 2 else OVERLAY_BASE
		if mode == 0:
			layer.visible = false
			if _copy_vp != null:
				_copy_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	quad.visible = mode == 0
	# (back in the eye buffer, or a new mode: the texture / swapchain needs a fresh draw)
	if viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED:
		_ask_draw()

func _exit_tree() -> void:
	if layer != null and is_instance_valid(layer):
		layer.queue_free()
	layer = null
	_layer_mode = 0

func _enter_tree() -> void:
	if quad != null:
		quad.visible = true

## Total renders of every GfxRenderer under the content (changes when a movie redrew).
func _render_count(n: Node) -> int:
	var c := 0
	if n is GfxPlayer:
		c += (n as GfxPlayer).renderer.render_count
	elif n is GfxPauseMap:
		c += (n as GfxPauseMap)._renderer.render_count
	elif n is GfxRadar:
		c += (n as GfxRadar).ret_changes   # the kept map moved (no movie render: perf round 72 (3))
	elif n is CanvasItem and not PANEL_MOVIES_ONLY and not n.has_meta(&"_qc_panel_draw"):
		# perf round 72 on High (8): engine-drawn content beside the movies (the weapon HUD's AmmuNation menu, a Node2D
		# with _draw) redraws the panel the frame it draws; it used to wait for hud.gfx's next movie frame, which
		# re-rendered at 30 Hz whatever changed (no longer: GfxPlayer.calls_dirty)
		n.set_meta(&"_qc_panel_draw", true)
		(n as CanvasItem).draw.connect(refresh)
	if not PANEL_MOVIES_ONLY and n is CanvasItem:
		# (a node shown / hidden / moved inside the panel redraws it too)
		var ci := n as CanvasItem
		_sig.append(ci.visible)
		_sig.append(ci.modulate)
		_sig.append(ci.self_modulate)
		if ci is Node2D:
			_sig.append((ci as Node2D).transform)
	for ch in n.get_children():
		if skip_viewports and ch is Viewport:
			continue
		c += _render_count(ch)
	return c

## Weapon wheel / pause menu round (11-30): the per-frame walk leaves out SubViewports inside the content (the pause
## header's ped headshot: a 3D ped's node tree walked every frame); nothing under one draws into this panel's canvas
## (its texture reaches the panel through a movie, whose render the walk counts). Set by the wheel's and the menus'
## panels (WeaponHud.configure_panel, GameUi.configure_menu_panel; their QC_OLD_* switches leave it off).
var skip_viewports := false

## QC_GFX_CALL_DIRTY=1 (before perf round 72 (8)): the panel follows its movies' renders only
static var PANEL_MOVIES_ONLY := OS.get_environment("QC_GFX_CALL_DIRTY") == "1"
var _sig: Array = []
var _last_sig: Array = []

## Redraw on the next frame (content shown / hidden: no movie render to notice).
func refresh() -> void:
	if viewport != null:
		_ask_draw()

## Weapon wheel / pause menu round (11-30): every draw this panel asks of its viewport goes through here. The process
## frame of the last one (`_ask_frame`) is what the layer's copy follows (_drive_copy): a SubViewport set to UPDATE_ONCE
## keeps reading UPDATE_ONCE after its one draw (the rendering server switches itself off, the node's property stays),
## so "not UPDATE_DISABLED" was true on every frame after the panel's first draw and the copy drew on every frame.
## `draws_asked` counts them (benches).
var _ask_frame := -1
var draws_asked := 0
## QC_OLD_WHEEL=1 or QC_OLD_PAUSE_LAYER=1: the copy follows the viewport's update mode (before)
static var OLD_COPY_FOLLOW := OS.get_environment("QC_OLD_WHEEL") == "1" or OS.get_environment("QC_OLD_PAUSE_LAYER") == "1"

func _ask_draw() -> void:
	viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	_ask_frame = Engine.get_process_frames()
	draws_asked += 1

## Whether the panel's viewport draws this frame (asked this process frame).
func _drawing_now() -> bool:
	if OLD_COPY_FOLLOW:
		return viewport.render_target_update_mode != SubViewport.UPDATE_DISABLED
	return _ask_frame == Engine.get_process_frames()

func _process(_d: float) -> void:
	var t0 := Time.get_ticks_usec()
	_sync_eye_quad()
	if content == null or viewport == null:
		return
	_sig = []
	var rc := _render_count(content)
	if rc != _last_renders or _sig != _last_sig:
		_last_renders = rc
		_last_sig = _sig
		_ask_draw()
	if skip_viewports:
		# (weapon wheel / pause menu round 11-30: the panel's own check as a section, gfx.panel.<name>)
		if _probe == &"":
			_probe = StringName("gfx.panel." + str(name))
		FrameProbe.add(_probe, Time.get_ticks_usec() - t0)

var _probe := &""
