extends Node
## Frame grabs on the headset, where `adb screencap` returns nothing: every
## `interval` seconds a SubViewport camera at the head's pose renders one
## frame of the same world (1280x720, 90 deg vertical FOV) and saves it as
## PNG to the app's external files dir (pull with adb). The grab frame costs
## one extra view; the other frames are untouched.
## Enabled with `--shots=<seconds>` (command line or questcity_args.txt).
##
## The SubViewport is a separate mono view: it does not show what the XR
## path (stereo, foveation, MSAA) puts in front of the eyes. Each shot also
## tries to read back the XR viewport's own render target (left eye, layer 0)
## right after drawing, through RenderingServer.texture_get_rd_texture and
## RenderingDevice.texture_get_data, saved as xr_<n>.png; the log says why
## when that is not possible (e.g. a runtime swapchain image that cannot be
## copied from). The OS capture (Meta's screenshot service, compositor output)
## is the other way to see the eyes' view, see FORMATS.md "Headset deploy".

const OUT_ANDROID := "/sdcard/Android/data/com.questcity.game/files/shots"
const OUT_DESKTOP := "res://captures/quest_shots"

var head: Node3D
var interval := 10.0
var _vp: SubViewport
var _cam: Camera3D
var _t := 0.0
var _n := 0
var _pending := 0
var _dir := ""
var _want_xr := false

func _ready() -> void:
	_dir = OUT_ANDROID if OS.has_feature("android") else ProjectSettings.globalize_path(OUT_DESKTOP)
	DirAccess.make_dir_recursive_absolute(_dir)
	_vp = SubViewport.new()
	_vp.size = Vector2i(1280, 720)
	_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_vp.msaa_3d = Viewport.MSAA_2X
	add_child(_vp)
	_cam = Camera3D.new()
	_cam.fov = 90.0
	_cam.near = 0.05
	_cam.far = 6000.0
	_vp.add_child(_cam)
	_cam.current = true
	print("[quest_shots] every %.0f s -> %s" % [interval, _dir])
	RenderingServer.frame_post_draw.connect(_on_post_draw)

func _on_post_draw() -> void:
	if not _want_xr:
		return
	_want_xr = false
	print("[quest_shots] xr readback: ", _grab_xr("%s/xr_%03d.png" % [_dir, _n - 1]))

## Left eye of the XR viewport's render target -> PNG; returns what happened.
func _grab_xr(path: String) -> String:
	var vp := get_viewport()
	if not vp.use_xr:
		return "viewport is not XR"
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		return "no RenderingDevice"
	var rt := RenderingServer.texture_get_rd_texture(vp.get_texture().get_rid(), false)
	if not rt.is_valid():
		return "no RD texture behind the viewport texture"
	var f := rd.texture_get_format(rt)
	var data := rd.texture_get_data(rt, 0)
	if data.is_empty():
		return "texture_get_data empty (format %d, %dx%d, %d layers, usage 0x%x)" % [f.format, f.width, f.height, f.array_layers, f.usage_bits]
	var fmt := -1
	match f.format:
		RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM, RenderingDevice.DATA_FORMAT_R8G8B8A8_SRGB:
			fmt = Image.FORMAT_RGBA8
		RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT:
			fmt = Image.FORMAT_RGBAH
	if fmt < 0:
		return "unhandled format %d (%dx%d)" % [f.format, f.width, f.height]
	var need := f.width * f.height * (4 if fmt == Image.FORMAT_RGBA8 else 8)
	if data.size() < need:
		return "short data %d < %d" % [data.size(), need]
	var img := Image.create_from_data(f.width, f.height, false, fmt, data.slice(0, need))
	if fmt != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	img.save_png(path)
	return "saved %s (%dx%d, format %d)" % [path, f.width, f.height, f.format]

func _process(delta: float) -> void:
	if head == null:
		return
	if _pending > 0:
		_pending -= 1
		if _pending == 0:
			var img := _vp.get_texture().get_image()
			var path := "%s/shot_%03d.png" % [_dir, _n]
			img.save_png(path)
			print("[quest_shots] saved %s (head %s)" % [path, head.global_position.snapped(Vector3.ONE * 0.01)])
			_n += 1
		return
	_t += delta
	if _t >= interval:
		_t = 0.0
		# level the view (the headset may lie at any angle when nobody wears it)
		var yaw := head.global_basis.get_euler().y
		_cam.global_transform = Transform3D(Basis(Vector3.UP, yaw), head.global_position)
		_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		_pending = 2
