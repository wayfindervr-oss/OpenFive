extends SceneTree
## Frontload round (converter/FORMATS.md "Frontload: main thread and ready-made assets"), synthetic data only:
##  * FrameProbe's per-section p95 (frames a section did not run in count as 0);
##  * GfxRenderer's clip fast path gives exactly the slow path's triangles (random batches, one or two rectangles,
##    batches inside, outside, across and near the row edges);
##  * GfxMapData's per-layer runs emit the same vertices and colours in the same order as the old walk;
##  * GtaAudioBank.trim_lru (the worker half of the trim) evicts what is idle and over the cap, as trim() did;
##  * WarmPass: the bake materials' families, a stable key;
##  * PtfxVehicle stops its effects when its car is pooled (processing disabled).
##   Godot --headless --path . --script res://scripts/tests/test_frontload.gd

const WarmPass := preload("res://scripts/world/warm_pass.gd")

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _initialize() -> void:
	_p95()
	_clip()
	_map_runs()
	_audio_trim()
	_warm_pass()
	_ptfx_pool.call_deferred()

func _p95() -> void:
	var v := PackedInt32Array([5, 1, 9, 3])
	# 100 frames, 4 with the section: the 5th largest of 100 is 0
	check(is_equal_approx(FrameProbe.p95_of(v, 100), 0.0), "p95: a section in 4 of 100 frames is 0 at p95")
	var w := PackedInt32Array()
	for i in 100:
		w.append(i + 1)
	check(is_equal_approx(FrameProbe.p95_of(w, 100), 96.0), "p95: 1..100 -> 96 (the 5th largest)")
	check(is_equal_approx(FrameProbe.p95_of(PackedInt32Array([7]), 10), 7.0), "p95: one of 10 frames -> that frame")

func _clip() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1234
	var r := GfxRenderer.new()
	var cases := 0
	var fast_hits := 0
	var same := true
	for k in 600:
		var sy: float = [1.0, 4.0, 0.5][k % 3]
		r.pixel_xform = Transform2D.IDENTITY.scaled(Vector2(1.0, sy))
		var rects: Array[Rect2] = [Rect2(10, 10, 100, 60)]
		if k % 4 == 3:
			rects.append(Rect2(150, 10, 40, 40))
		r._clip_rects = rects
		r._clipping = true
		var verts := PackedVector2Array()
		var uvs := PackedVector2Array()
		var cx := rng.randf_range(-20.0, 200.0)
		var cy := rng.randf_range(-20.0, 90.0)
		var spread: float = [1.0, 5.0, 30.0, 120.0][k % 4]
		var n := 3 * rng.randi_range(1, 12)
		for i in n:
			if k % 5 == 0 and i % 3 == 0:
				# rectilinear triangles with a row near a rectangle's edge (the snap)
				var y0 := 10.0 + rng.randf_range(-0.6, 0.6)
				verts.append_array([Vector2(cx, y0), Vector2(cx + 4.0, y0), Vector2(cx, y0 + 4.0)])
				uvs.append_array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1)])
				continue
			if k % 5 == 0 and i % 3 != 0:
				continue
			verts.append(Vector2(cx + rng.randf_range(-spread, spread), cy + rng.randf_range(-spread, spread)))
			uvs.append(Vector2(rng.randf(), rng.randf()))
		if verts.size() % 3 != 0:
			continue
		var use_uv := k % 2 == 0
		var u := uvs if use_uv else PackedVector2Array()
		GfxRenderer.clip_fast = true
		var a: Array = r._clip_tris(verts, u)
		GfxRenderer.clip_fast = false
		var b: Array = r._clip_tris(verts, u)
		GfxRenderer.clip_fast = true
		cases += 1
		if r._clip_fast(verts) >= 0:
			fast_hits += 1
		if a[0] != b[0] or a[1] != b[1]:
			same = false
			print("  differs: case %d, %d verts, rects %s" % [k, verts.size(), rects])
			break
	check(same, "clip fast path: %d random batches clip exactly as triangle by triangle (%d took the fast path)" % [cases, fast_hits])
	check(fast_hits > cases / 5, "clip fast path: taken for the batches inside / outside (%d of %d)" % [fast_hits, cases])

class _Rec extends RefCounted:
	var pts := PackedVector2Array()
	var cols := PackedColorArray()
	var calls := 0
	func emit_vertex_colored(v: PackedVector2Array, c: PackedColorArray) -> void:
		pts.append_array(v)
		cols.append_array(c)
		calls += 1

func _map_runs() -> void:
	var m := GfxMapData.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var zs := [-12.0, 0.0, 6.0, 9.0]
	m.layers = zs
	for ti in 9:
		var x0 := float(ti % 3) * 100.0
		var y0 := float(ti / 3) * 100.0
		var groups: Array = []
		for gi in 6:
			var z: float = zs[rng.randi() % zs.size()]
			var pts := PackedVector2Array()
			var cols := PackedColorArray()
			for vi in 3 * rng.randi_range(1, 4):
				pts.append(Vector2(x0 + rng.randf() * 100.0, y0 + rng.randf() * 100.0))
				cols.append(Color(rng.randf(), rng.randf(), rng.randf(), rng.randf()))
			groups.append([z, pts, cols])
		m.tiles.append({"rect": Rect2(x0, y0, 100, 100), "groups": groups})
	var ok := true
	var drew := 0
	for view in [Rect2(0, 0, 300, 300), Rect2(20, 30, 90, 60), Rect2(150, 150, 40, 400)]:
		for xf in [Transform2D.IDENTITY, Transform2D(0.3, Vector2(2, 2), 0.0, Vector2(-40, 10))]:
			for args in [[1.0, -INF], [0.45, -INF], [1.0, 1.0]]:
				var a := _Rec.new()
				var b := _Rec.new()
				m.draw(a, xf, view, args[0], args[1])
				m.draw_reference(b, xf, view, args[0], args[1])
				drew += a.pts.size()
				if a.pts != b.pts or a.cols != b.cols:
					ok = false
	check(ok and drew > 0, "map runs: the same %d vertices and colours, in order, as the layer x tile x group walk" % drew)

func _audio_trim() -> void:
	var B := GtaAudioBank
	var now := Time.get_ticks_msec()
	B._lock.lock()
	for i in 6:
		var f := "qc_test/%d.wav" % i
		B._streams[f] = AudioStreamWAV.new()
		B._sizes[f] = 1000
		B._used[f] = now - (B.IDLE_MS + 1000 if i < 2 else 0)
	B._lock.unlock()
	var n := B.trim_lru(B.IDLE_MS, 1 << 30)
	check(n == 2 and not B._streams.has("qc_test/0.wav") and B._streams.has("qc_test/5.wav"), "audio trim_lru: the 2 idle files go (%d)" % n)
	# over the cap: the least recently used go first, never one used in the last KEEP_MS
	B._lock.lock()
	B._used["qc_test/2.wav"] = now - B.KEEP_MS - 3000
	B._used["qc_test/3.wav"] = now - B.KEEP_MS - 2000
	B._lock.unlock()
	var n2 := B.trim_lru(B.IDLE_MS, 2500)
	check(n2 == 2 and not B._streams.has("qc_test/2.wav") and not B._streams.has("qc_test/3.wav") and B._streams.has("qc_test/4.wav"),
		"audio trim_lru: over the cap the two oldest go, the recent ones stay (%d)" % n2)
	B._lock.lock()
	for i in 6:
		B._forget("qc_test/%d.wav" % i)
	B._lock.unlock()

func _sm(code: String) -> ShaderMaterial:
	var sh := Shader.new()
	sh.code = code
	var m := ShaderMaterial.new()
	m.shader = sh
	return m

func _warm_pass() -> void:
	var veh := _sm("shader_type spatial;\nuniform sampler2D albedo_tex;\nuniform sampler2D dirt_tex;\nvoid fragment() {}\n")
	var ped := _sm("shader_type spatial;\nuniform sampler2D albedo_tex;\nuniform float bumpiness;\nvoid fragment() {}\n")
	var ped2 := _sm("shader_type spatial;\nuniform sampler2D albedo_tex_0;\nvoid fragment() {}\n")
	var wpn := _sm("shader_type spatial;\nuniform sampler2D pal_tex;\nvoid fragment() {}\n")
	var map := _sm("shader_type spatial;\nuniform sampler2D albedo_tex1;\nvoid fragment() {}\n")
	var prt := _sm("shader_type particles;\nvoid process() {}\n")
	check(WarmPass.family(veh) == "vehicle" and WarmPass.family(ped) == "ped" and WarmPass.family(ped2) == "ped"
		and WarmPass.family(wpn) == "weapon" and WarmPass.family(map) == "static" and WarmPass.family(prt) == "none"
		and WarmPass.family(StandardMaterial3D.new()) == "static", "warm pass: material families from the codes' uniforms")
	var have := {"qc_g_a": true}
	PedMaterials.ensure_global("qc_g_c", RenderingServer.GLOBAL_VAR_TYPE_FLOAT, 0.0)
	check(WarmPass.globals_ok("shader_type spatial;\nglobal uniform float qc_g_c;\nvoid fragment() {}\n", WarmPass.known_globals()),
		"warm pass: a global registered through the game's registry is known (no editor-only query)")
	check(WarmPass.globals_ok("shader_type spatial;\nglobal uniform vec3 qc_g_a;\nvoid fragment() {}\n", have)
		and not WarmPass.globals_ok("shader_type spatial;\nglobal uniform highp float qc_g_b;\nvoid fragment() {}\n", have)
		and WarmPass.globals_ok("shader_type spatial;\nuniform float qc_g_b;\nvoid fragment() {}\n", have),
		"warm pass: a code with an unregistered global uniform is left out, registered / plain uniforms pass")
	check(WarmPass.key() == WarmPass.key() and WarmPass.key().length() == 32, "warm pass: the key is stable (%s)" % WarmPass.key().substr(0, 8))

func _ptfx_pool() -> void:
	var car := Node3D.new()
	root.add_child(car)
	var pv := PtfxVehicle.new()
	pv.vehicle = car
	car.add_child(pv)
	pv.handles.append(987654)   # (a handle the manager does not know: stop() is a no-op for it)
	car.process_mode = Node.PROCESS_MODE_DISABLED
	check(pv.handles.is_empty(), "ptfx vehicle: a pooled car (processing disabled) stops its exhaust")
	car.queue_free()
	print("test_frontload: %d failures" % fails)
	quit(1 if fails > 0 else 0)
