class_name RenderThread
extends RefCounted
## Perf round 72 on High (5): the separate render thread (Godot's `rendering/driver/threads/thread_model` 2,
## "Separate"; converter/FORMATS.md "Perf round 72 on High (5)").
##
## The engine reads the thread model once, at startup, from project.godot, the project settings override
## (/sdcard/Android/data/com.questcity.game/files/override.cfg on the headset: tools/render_thread.ps1 writes or
## removes the key) or the engine argument `--render-thread separate` (desktop). Default: Separate on Android
## (project.godot `thread_model.android=2`, perf round 72 on High (10)), Safe (one thread) elsewhere.
##
## With a render thread every RenderingServer call from a script is queued, except the getters: a getter (FUNC*R /
## FUNC*RC in servers/server_wrap_mt_common.h) waits until the render thread has run everything queued before it,
## i.e. it waits out the frame being drawn. One getter a frame makes the two threads take turns again (the desktop
## proxy: 5.3 ms a frame without the perf log's four getters, 11.5 ms with them). So the per-frame readers go through
## `stats()`: the getters run ON the render thread (RenderingServer.call_on_render_thread, queued after the frame's
## draw; on the render thread a getter is a plain call) and the main thread reads the sums. One thread (Safe): the
## same calls run at once on the main thread, as before.

## True when this run renders on its own thread (the main thread is not the render thread then). Decided on the main
## thread (a script's statics may first load on a loader thread, which is never the render thread).
static var separate := _detect()

static func _detect() -> bool:
	if OS.get_thread_caller_id() == OS.get_main_thread_id():
		return not RenderingServer.is_on_render_thread()
	var tm: Variant = setting()
	return int(tm) == 2 if tm != null else false

## The thread-model setting as the engine resolved it (feature overrides such as `.android` included), or null when
## it does not exist: with `--render-thread <mode>` on the command line the engine never defines it (main.cpp reads
## the setting only without the argument). Never ask ProjectSettings for a missing key: get_setting_with_override
## raises its "Property not found" warning while it holds the ProjectSettings lock (perf round 72 on High (10)).
static func setting() -> Variant:
	var key := "rendering/driver/threads/thread_model"
	if not ProjectSettings.has_setting(key):
		return null
	return ProjectSettings.get_setting_with_override(key)

## (main thread, at startup: FrameProbe.install) settles `separate` from the main thread.
static func init() -> void:
	separate = not RenderingServer.is_on_render_thread()

## The XR / main viewport's frame statistics, summed on the render thread for the perf log: the render step's CPU
## and GPU time, the shadow pass's draws and primitives. `sample(vrid)` once a frame queues the reads; `take()`
## returns the sums since the last take and clears them.
static var _mx := Mutex.new()
static var _cpu := 0.0
static var _gpu := 0.0
static var _sh_draws := 0.0
static var _sh_prims := 0.0
static var _frames := 0
## the render thread's own frame: the time between two samples' runs on it (its loop: draw + the queued calls)
static var _rt_last_us := 0
static var _rt_frame_us := 0

static func sample(vrid: RID) -> void:
	if separate:
		RenderingServer.call_on_render_thread(_read.bind(vrid))
	else:
		_read(vrid)

static func _read(vrid: RID) -> void:
	var cpu := RenderingServer.viewport_get_measured_render_time_cpu(vrid)
	var gpu := RenderingServer.viewport_get_measured_render_time_gpu(vrid)
	var sd := RenderingServer.viewport_get_render_info(vrid, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
	var sp := RenderingServer.viewport_get_render_info(vrid, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME)
	var now := Time.get_ticks_usec()
	var pt := _pass_times() if (_frames + 1) % 4 == 0 else Vector2(-1.0, -1.0)
	_mx.lock()
	if pt.x >= 0.0:
		_ts_shadow += pt.x
		_ts_main += pt.y
		_ts_n += 1
	_cpu += cpu
	_gpu += gpu
	_sh_draws += sd
	_sh_prims += sp
	_frames += 1
	if _rt_last_us > 0:
		_rt_frame_us += now - _rt_last_us
	_rt_last_us = now
	_mx.unlock()

## perf round 72 on High: the last captured frame's "Render Shadows" and "Render Opaque..." GPU spans (each to the
## next timestamp), when the renderer captures timestamps (`--gpu-profile`); one frame in four. (On the render
## thread when there is one: the RenderingDevice is the render thread's.) (-1, -1): none captured.
static var _ts_shadow := 0.0
static var _ts_main := 0.0
static var _ts_n := 0

static func _pass_times() -> Vector2:
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		return Vector2(-1.0, -1.0)
	var c := rd.get_captured_timestamps_count()
	if c < 2:
		return Vector2(-1.0, -1.0)
	var sh := 0.0
	var mn := 0.0
	for i in range(c - 1):
		var nm := rd.get_captured_timestamp_name(i)
		if nm.begins_with("Render Shadows"):
			sh += (rd.get_captured_timestamp_gpu_time(i + 1) - rd.get_captured_timestamp_gpu_time(i)) / 1000000.0
		elif nm.begins_with("Render Opaque"):
			mn += (rd.get_captured_timestamp_gpu_time(i + 1) - rd.get_captured_timestamp_gpu_time(i)) / 1000000.0
	return Vector2(sh, mn)

## [cpu ms, gpu ms, shadow draws, shadow prims, samples, render-thread loop ms, gpu shadow ms, gpu main ms, pass
## samples] summed since the last take.
static func take() -> Array:
	_mx.lock()
	var out := [_cpu, _gpu, _sh_draws, _sh_prims, _frames, _rt_frame_us / 1000.0, _ts_shadow, _ts_main, _ts_n]
	_ts_shadow = 0.0
	_ts_main = 0.0
	_ts_n = 0
	_cpu = 0.0
	_gpu = 0.0
	_sh_draws = 0.0
	_sh_prims = 0.0
	_frames = 0
	_rt_frame_us = 0
	_mx.unlock()
	return out

## One line for the session log at startup.
static func describe() -> String:
	return "[render_thread] %s (thread_model setting %s)" % ["separate" if separate else "safe (one thread)",
		str(setting()) if setting() != null else "unset: command line"]
