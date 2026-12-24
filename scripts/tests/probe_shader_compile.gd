extends SceneTree
## Stability round 15 diagnostic: what a new shader's first draw costs the render step, and whether Godot compiles a
## shader when its code is set (on the pool, in the background) or only at the first draw. Each phase takes a fresh
## copy of a world shader (a unique constant appended: no shader-cache hit) and:
##   draw_now     sets the code and draws it in the same frame
##   wait_draw    sets the code (and a material using it), waits WAIT_FRAMES frames, then draws it
##   cached       draws a second material of an already-drawn shader (pipelines only)
## Prints per phase the worst render step (frame_pre_draw -> frame_post_draw) over the next frames and the pipeline
## compilations by source. Needs a window (no --headless: the dummy renderer compiles nothing):
##   Godot --path . --resolution 640x360 --position -30000,-30000 --script res://scripts/tests/probe_shader_compile.gd
##   [-- --shader=res://scripts/world/shaders/quest_opaque.gdshader]

const WAIT_FRAMES := 90
const MEASURE_FRAMES := 6

var _src := "res://scripts/world/shaders/quest_grass.gdshader"
var _r0 := 0
var _r_us := 0
var _cam: Camera3D
var _mesh: Mesh
var _salt := 0
var _added := {}

func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shader="):
			_src = a.trim_prefix("--shader=")
	_salt = int(Time.get_unix_time_from_system()) % 100000
	RenderingServer.frame_pre_draw.connect(func() -> void: _r0 = Time.get_ticks_usec())
	RenderingServer.frame_post_draw.connect(func() -> void: _r_us = Time.get_ticks_usec() - _r0)
	_cam = Camera3D.new()
	root.add_child(_cam)
	_cam.position = Vector3(0, 0, 3)
	var bm := BoxMesh.new()
	_mesh = bm
	_globals(FileAccess.get_file_as_string(_src))
	_run.call_deferred()

## The world shaders' global uniforms (QuestEnvironment adds them in the game)
func _globals(code: String) -> void:
	var types := {"float": RenderingServer.GLOBAL_VAR_TYPE_FLOAT, "vec2": RenderingServer.GLOBAL_VAR_TYPE_VEC2,
		"vec3": RenderingServer.GLOBAL_VAR_TYPE_VEC3, "vec4": RenderingServer.GLOBAL_VAR_TYPE_VEC4,
		"int": RenderingServer.GLOBAL_VAR_TYPE_INT, "bool": RenderingServer.GLOBAL_VAR_TYPE_BOOL,
		"sampler2D": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, "sampler2DArray": RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2DARRAY,
		"mat4": RenderingServer.GLOBAL_VAR_TYPE_MAT4}
	var defaults := {"float": 0.0, "vec2": Vector2.ZERO, "vec3": Vector3.ZERO, "vec4": Vector4.ZERO, "int": 0, "bool": false,
		"sampler2D": null, "sampler2DArray": null, "mat4": Projection()}
	var rx := RegEx.create_from_string("global uniform\\s+(\\w+)\\s+(\\w+)")
	for m in rx.search_all(code):
		var t := m.get_string(1)
		if types.has(t) and not _added.has(m.get_string(2)):
			_added[m.get_string(2)] = true
			RenderingServer.global_shader_parameter_add(m.get_string(2), types[t], defaults[t])

func _fresh(tag: String) -> Shader:
	var sh := Shader.new()
	sh.code = FileAccess.get_file_as_string(_src) + "\nconst float QC_PROBE_SALT_%s_%d = 0.0;\n" % [tag, _salt]
	return sh

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _measure(label: String, t_set: int) -> void:
	var by0 := _by()
	var worst := 0.0
	var first := 0.0
	for i in MEASURE_FRAMES:
		await process_frame
		var r := _r_us / 1000.0
		if i == 1:
			first = r
		worst = maxf(worst, r)
	var by := _by()
	print("[probe_shader] %s: worst render %.1f ms (first draw frame %.1f), %.0f ms since the code was set; pipelines draw %d surface %d mesh %d spec %d" % [
		label, worst, first, (Time.get_ticks_usec() - t_set) / 1000.0, by[0] - by0[0], by[1] - by0[1], by[2] - by0[2], by[3] - by0[3]])

func _by() -> PackedInt32Array:
	return PackedInt32Array([int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_DRAW)),
		int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_SURFACE)), int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_MESH)),
		int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_SPECIALIZATION))])

func _show(sh: Shader, x: float) -> MeshInstance3D:
	var m := ShaderMaterial.new()
	m.shader = sh
	var mi := MeshInstance3D.new()
	mi.mesh = _mesh
	mi.material_override = m
	mi.position = Vector3(x, 0, 0)
	root.add_child(mi)
	return mi

## --busy-low: the pool's low-priority threads kept busy (sleeping tasks: the world's streaming loads), --busy-high
## the same at high priority
var _busy := ""
var _busy_until := 0

static func _sleep_task(_i: int) -> void:
	OS.delay_msec(200)

func _keep_busy() -> void:
	while Time.get_ticks_msec() < _busy_until:
		var g := WorkerThreadPool.add_group_task(_sleep_task, OS.get_processor_count() * 2, -1, _busy == "high", "busy")
		while not WorkerThreadPool.is_group_task_completed(g):
			await process_frame
		WorkerThreadPool.wait_for_group_task_completion(g)

func _run() -> void:
	for a in OS.get_cmdline_user_args():
		if a == "--busy-low":
			_busy = "low"
		elif a == "--busy-high":
			_busy = "high"
	await _frames(30)
	print("[probe_shader] %s busy=%s" % [_src, _busy])
	if _busy != "":
		_busy_until = Time.get_ticks_msec() + 20000
		_keep_busy()
		await _frames(5)
	# a warm-up draw of the engine's own default shaders first
	var base := MeshInstance3D.new()
	base.mesh = _mesh
	root.add_child(base)
	await _frames(30)
	var t := Time.get_ticks_usec()
	var a := _fresh("a")
	_show(a, -1.0)
	await _measure("draw_now", t)
	t = Time.get_ticks_usec()
	var b := _fresh("b")
	var holder := ShaderMaterial.new()
	holder.shader = b
	await _frames(WAIT_FRAMES)
	_show(b, 1.0)
	await _measure("wait_draw (%d frames after the code)" % WAIT_FRAMES, t)
	# set the code, make a RID-level material and ask the server for the shader's uniform list (forces the parse)
	t = Time.get_ticks_usec()
	var c := _fresh("c")
	var _l := RenderingServer.get_shader_parameter_list(c.get_rid())
	await _frames(WAIT_FRAMES)
	_show(c, 0.0)
	await _measure("param_list_then_wait", t)
	t = Time.get_ticks_usec()
	_show(a, 0.5)
	await _measure("cached (second material of draw_now's shader)", t)
	quit(0)
