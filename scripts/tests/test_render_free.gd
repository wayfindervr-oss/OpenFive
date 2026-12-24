extends SceneTree
## Stability round 21: RenderFree.free_node (scripts/core/render_free.gd), the fix for the 10-26 headset freeze (the
## renderer's material update list corrupted by a main-thread material free racing loader-thread material creation,
## then `_update_queued_materials` looping for good on SelfList remove / add errors). Synthetic meshes, materials and
## textures only. Needs the real renderer (the dummy one of --headless has no material update list):
##   Godot --path . --position -30000,-30000 --script res://scripts/tests/test_render_free.gd
## Part 1: textures_of finds every texture (surfaces, overrides, override / overlay, next passes, child pieces).
## Part 2 (the race, STRESS_S seconds): WORKERS threads create ShaderMaterial RIDs nonstop (what a threaded mesh load
## does) while the main thread frees PER_FRAME nodes a frame whose materials each own a unique texture.
## QC_RENDER_FREE=plain frees them with n.free() (the old way: on the desktop it hangs or floods SelfList errors);
## the default frees them with RenderFree.free_node and must see no SelfList error.

const RenderFree := preload("res://scripts/core/render_free.gd")
var WORKERS := int(OS.get_environment("QC_RENDER_FREE_WORKERS")) if OS.has_environment("QC_RENDER_FREE_WORKERS") else 3
var PACE_US := int(OS.get_environment("QC_RENDER_FREE_PACE")) if OS.has_environment("QC_RENDER_FREE_PACE") else 20
var PER_FRAME := int(OS.get_environment("QC_RENDER_FREE_N")) if OS.has_environment("QC_RENDER_FREE_N") else 400

var fails := 0
var _plain := OS.get_environment("QC_RENDER_FREE") == "plain"
var _stress_s := float(OS.get_environment("QC_RENDER_FREE_S")) if OS.has_environment("QC_RENDER_FREE_S") else 20.0
var _shader: Shader
var _stop := false
var _made := 0
var _made_mutex := Mutex.new()
var _threads: Array[Thread] = []
var _nodes: Array = []
var _handoff: Array = []
var _held: Array = []
var PER_WORKER_FRAME := int(OS.get_environment("QC_RENDER_FREE_CAP")) if OS.has_environment("QC_RENDER_FREE_CAP") else 600
var _t0 := 0
var _frames := 0
var _freed := 0
var _part := 1
var _log: ErrorCount

class ErrorCount extends Logger:
	var self_list := 0
	var other := 0
	var _m := Mutex.new()
	func _log_error(_function: String, file: String, _line: int, _code: String, _rationale: String,
			_editor_notify: bool, error_type: int, _bt: Array[ScriptBacktrace]) -> void:
		if error_type == 1:
			return
		_m.lock()
		if file.ends_with("self_list.h"):
			self_list += 1
			if self_list == 2000:   # the endless loop: say so and end the run (nothing else can)
				printerr("FAIL material update list corrupted: SelfList loop (2000 errors), exiting")
				OS.kill(OS.get_process_id())
		else:
			other += 1
		_m.unlock()

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _tex(c: Color) -> ImageTexture:
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(c)
	return ImageTexture.create_from_image(img)

func _mesh(mat: Material) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.UP])
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	m.surface_set_material(0, mat)
	return m

func _shader_mat(t: Texture2D) -> ShaderMaterial:
	var sm := ShaderMaterial.new()
	sm.shader = _shader
	sm.set_shader_parameter("tex", t)
	return sm

func _initialize() -> void:
	_log = ErrorCount.new()
	OS.add_logger(_log)
	_shader = Shader.new()
	_shader.code = "shader_type spatial;\nuniform sampler2D tex;\nuniform vec4 tint = vec4(1.0);\n" \
		+ "void fragment() { ALBEDO = texture(tex, UV).rgb * tint.rgb; }\n"
	_part1()
	print("part 2: %s, %d workers creating materials, %d frees a frame, %.0f s" % [
		"n.free() (QC_RENDER_FREE=plain)" if _plain else "RenderFree.free_node", WORKERS, PER_FRAME, _stress_s])
	for i in WORKERS:
		var th := Thread.new()
		th.start(_worker)
		_threads.append(th)
	_t0 = Time.get_ticks_msec()

func _part1() -> void:
	var a := _tex(Color.RED)
	var b := _tex(Color.GREEN)
	var c := _tex(Color.BLUE)
	var d := _tex(Color.WHITE)
	var e := _tex(Color.BLACK)
	var root_mi := MeshInstance3D.new()
	var sm := _shader_mat(a)
	var nxt := StandardMaterial3D.new()
	nxt.albedo_texture = b
	sm.next_pass = nxt
	root_mi.mesh = _mesh(sm)
	var ov := StandardMaterial3D.new()
	ov.normal_texture = c
	root_mi.set_surface_override_material(0, ov)
	var piece := MeshInstance3D.new()
	piece.mesh = _mesh(_shader_mat(d))
	var mo := StandardMaterial3D.new()
	mo.emission_texture = e
	piece.material_override = mo
	root_mi.add_child(piece)
	var out: Array = []
	RenderFree.textures_of(root_mi, out)
	for t in [a, b, c, d, e]:
		check(out.has(t), "textures_of finds %s" % ["surface shader param", "next pass", "surface override",
			"child piece surface", "child material_override"][[a, b, c, d, e].find(t)])
	root.add_child(root_mi)
	var held_before := RenderFree.textures_held
	RenderFree.free_node(root_mi)
	check(not is_instance_valid(root_mi) and not is_instance_valid(piece), "free_node frees the subtree")
	check(RenderFree.textures_held - held_before == 5, "free_node held the 5 textures across the free (%d)" % (RenderFree.textures_held - held_before))
	out.clear()

func _worker() -> void:
	var frame := -1
	var this_frame := 0
	while true:
		_made_mutex.lock()
		var stop := _stop
		_made_mutex.unlock()
		if stop:
			break
		if _frames != frame:
			frame = _frames
			this_frame = 0
		if this_frame >= PER_WORKER_FRAME:
			OS.delay_usec(50)   # (a frame's share made: the main thread drops them, as it does loaded meshes)
			continue
		this_frame += 1
		var sm := ShaderMaterial.new()
		sm.shader = _shader
		sm.get_rid()   # material_create_from_shader on this thread: _material_queue_update under the mutex
		_made_mutex.lock()
		_made += 1
		_handoff.append(sm)
		_made_mutex.unlock()
		var until := Time.get_ticks_usec() + PACE_US
		while Time.get_ticks_usec() < until:
			pass

func _process(_delta: float) -> bool:
	_frames += 1
	# the workers' materials of two frames ago go (drawn since: out of the update list; nothing to race)
	_made_mutex.lock()
	_held.append(_handoff)
	_handoff = []
	_made_mutex.unlock()
	if _held.size() > 2:
		_held.pop_front()
	# last frame's nodes go (their materials have had their uniform sets made at the frame's draw)
	for n in _nodes:
		if _plain:
			(n as Node).free()
		else:
			RenderFree.free_node(n)
		_freed += 1
	_nodes.clear()
	var elapsed := (Time.get_ticks_msec() - _t0) / 1000.0
	if elapsed < _stress_s:
		for i in PER_FRAME:
			var mi := MeshInstance3D.new()
			mi.mesh = _mesh(_shader_mat(_tex(Color(randf(), randf(), randf()))))
			mi.position = Vector3(randf_range(-2, 2), randf_range(-2, 2), -5.0)
			root.add_child(mi)
			_nodes.append(mi)
		return false
	_made_mutex.lock()
	_stop = true
	_made_mutex.unlock()
	for th in _threads:
		th.wait_to_finish()
	_held.clear()
	_handoff.clear()
	print("part 2: %d frames, %d nodes freed, %d worker materials, SelfList errors %d, other errors %d" % [
		_frames, _freed, _made, _log.self_list, _log.other])
	check(_log.self_list == 0, "no SelfList error while freeing against loader-thread material creation")
	print("PASS" if fails == 0 else "FAILED (%d)" % fails)
	quit(1 if fails > 0 else 0)
	return true
