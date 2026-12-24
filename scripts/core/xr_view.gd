class_name XrView
extends RefCounted
## Main-thread-safe view tests for the XR camera (converter/FORMATS.md "Loader jam and vehicle-entry freeze (10-30)").
## XRCamera3D's is_position_in_frustum / get_frustum / unproject_position ask the XR interface for view 0's projection
## (OpenXRAPI::get_view_projection), which only answers on the render thread: with the separate render thread
## (rendering/driver/threads/thread_model = 2, tools/render_thread.ps1) every call from the main thread or physics
## failed with `Condition "!rendering_server->is_on_render_thread()"` and an empty frustum (the 10-29 headset session's
## last lines: a flood of them from traffic_population _in_view after getting in a car). Here view 0's projection is
## read on the render thread (RenderingServer.call_on_render_thread: at once with the render thread off, at the next
## draw with it on) once a frame, cached, and the tests run against the cache with the camera's transform: the same
## matrix, the same planes (Projection::get_projection_planes) as XRCamera3D's own, one frame late at most with the
## separate render thread (the eye tangents are fixed per headset). Other cameras (the desktop) use their own methods.

static var _mtx := Mutex.new()
static var _proj := Projection.IDENTITY
static var _have := false
static var _req_frame := -1
static var _key := Vector3.ZERO   ## aspect, near, far of the cached projection

## The XR camera that the interface projects (else null: an ordinary Camera3D answers itself).
static func _xr(cam: Camera3D) -> bool:
	return cam is XRCamera3D and XRServer.primary_interface != null

## View 0's projection for `cam` (cached; requested on the render thread at most once a frame). false while none yet.
static func projection(cam: Camera3D, out: Array) -> bool:
	var vp := cam.get_viewport()
	var sz := vp.get_visible_rect().size if vp != null else Vector2(1, 1)
	var key := Vector3(sz.x / maxf(sz.y, 1.0), cam.near, cam.far)
	var f := Engine.get_process_frames()
	if _req_frame != f:
		_req_frame = f
		RenderingServer.call_on_render_thread(_fetch.bind(key))
	_mtx.lock()
	var ok := _have and _key.is_equal_approx(key)
	var p := _proj
	_mtx.unlock()
	if ok:
		out.append(p)
	return ok

## (render thread)
static func _fetch(key: Vector3) -> void:
	var xr := XRServer.primary_interface
	if xr == null:
		return
	var p := xr.get_projection_for_view(0, key.x, key.y, key.z)
	_mtx.lock()
	_proj = p
	_key = key
	_have = true
	_mtx.unlock()

## Camera3D.is_position_in_frustum, safe on the main thread with the XR camera. Before the first projection is in
## (the first frame with the separate render thread) every point counts as in view (nothing culled by mistake).
static func in_frustum(cam: Camera3D, p: Vector3) -> bool:
	if cam == null:
		return false
	if not _xr(cam):
		return cam.is_position_in_frustum(p)
	if not cam.is_inside_tree():
		return false
	var o: Array = []
	if not projection(cam, o):
		return true
	var xf := cam.get_camera_transform()
	var planes: Array
	# (drive perf round 11-08) the planes kept with the projection and transform they were made from, on the main thread,
	# and made again when either differs (Projection / Transform3D ==: exact; as the traffic's own cache, 11-05 n): the
	# callers ask many points a frame (the air and sea starts' scan: hundreds every 3 s). QC_OLD_XR_PLANES=1: every call
	if not OLD_PLANES and OS.get_thread_caller_id() == _main_id:
		var pr: Projection = o[0]
		if not _pl_have or pr != _pl_proj or xf != _pl_xf:
			_pl = _planes(pr, xf)
			_pl_proj = pr
			_pl_xf = xf
			_pl_have = true
		planes = _pl
	else:
		planes = _planes(o[0], xf)
	for pl in planes:
		if (pl as Plane).is_point_over(p):
			return false
	return true

static var OLD_PLANES := OS.get_environment("QC_OLD_XR_PLANES") == "1"
static var _main_id := OS.get_main_thread_id()
static var _pl: Array = []
static var _pl_proj := Projection.IDENTITY
static var _pl_xf := Transform3D()
static var _pl_have := false

## Camera3D.get_frustum, safe on the main thread with the XR camera ([] before the first projection is in).
static func frustum(cam: Camera3D) -> Array:
	if cam == null:
		return []
	if not _xr(cam):
		return cam.get_frustum()
	var o: Array = []
	if not cam.is_inside_tree() or not projection(cam, o):
		return []
	return _planes(o[0], cam.get_camera_transform())

## Camera3D.unproject_position, safe on the main thread with the XR camera (XRCamera3D's own: view 0's projection
## over the viewport's visible rect). Vector2.INF before the first projection is in.
static func unproject(cam: Camera3D, p: Vector3) -> Vector2:
	if not _xr(cam):
		return cam.unproject_position(p)
	var o: Array = []
	if not cam.is_inside_tree() or not projection(cam, o):
		return Vector2.INF
	var sz := cam.get_viewport().get_visible_rect().size
	var l := cam.get_camera_transform().affine_inverse() * p
	var c: Vector4 = (o[0] as Projection) * Vector4(l.x, l.y, l.z, 1.0)
	var n := Vector3(c.x, c.y, c.z) / c.w
	return Vector2((n.x * 0.5 + 0.5) * sz.x, (-n.y * 0.5 + 0.5) * sz.y)

## Projection::get_projection_planes (core/math/projection.cpp), in the transform's space: near, far, left, top,
## right, bottom.
static func _planes(m: Projection, xf: Transform3D) -> Array:
	var r3 := Vector4(m.x.w, m.y.w, m.z.w, m.w.w)
	var r2 := Vector4(m.x.z, m.y.z, m.z.z, m.w.z)
	var r0 := Vector4(m.x.x, m.y.x, m.z.x, m.w.x)
	var r1 := Vector4(m.x.y, m.y.y, m.z.y, m.w.y)
	var out: Array = []
	for v: Vector4 in [r3 + r2, r3 - r2, r3 + r0, r3 - r1, r3 - r0, r3 + r1]:
		var n := Vector3(v.x, v.y, v.z)
		var ln := n.length()
		if ln <= 0.0:
			continue
		# (the C++: the normal negated, the plane normalised; Plane(a, b, c, d) is a*x + b*y + c*z = d)
		var pl := Plane(-n / ln, v.w / ln)
		out.append(xf * pl)
	return out
