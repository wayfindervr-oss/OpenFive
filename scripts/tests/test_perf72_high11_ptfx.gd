extends RefCounted
## Part (1) of test_perf72_high11 (particle effects, PtfxInstance.fast): loaded at run time, so the ptfx scripts compile
## after the Game autoload exists (a --script test that names them compiles them first, and they fail).

var t: SceneTree

func _init(tree: SceneTree) -> void:
	t = tree

func run() -> void:
	await _ptfx()

func _ptfx() -> void:
	if not PtfxLibrary.exists():
		print("[test_perf72_high11] SKIP ptfx: gamedata/ptfx missing")
		return
	var cam := Camera3D.new()
	t.root.add_child(cam)
	cam.current = true
	var keep: bool = PtfxInstance.fast
	for spec in ["core:veh_exhaust_car", "core:veh_exhaust_boat", "core:ent_amb_fountain_rodeo", "core:exp_grd_grenade"]:
		var def := PtfxLibrary.effect(String(spec).get_slice(":", 0), String(spec).get_slice(":", 1))
		if def == null:
			print("[test_perf72_high11] SKIP %s (missing)" % spec)
			continue
		await _ptfx_pair(spec, def, cam)
	PtfxInstance.fast = keep
	cam.queue_free()

## Copies the random draws of setup() from a to b (both from the same seed afterwards).
func _align(a: PtfxInstance, b: PtfxInstance) -> void:
	b._dur = a._dur
	b._pb = a._pb
	b._zoom = a._zoom
	b.xform = a.xform
	for i in a._em.size():
		var xa = a._em[i]
		var xb = b._em[i]
		xb.bias = xa.bias
		xb.pb = xa.pb
		xb.zoom = xa.zoom
	b._rng.state = a._rng.state

func _tex_bytes(t: Variant) -> PackedByteArray:
	if t is ImageTexture:
		var img := (t as ImageTexture).get_image()
		if img != null:
			return img.get_data()
	return PackedByteArray()

func _ptfx_pair(spec: String, def: PtfxLibrary.EffectDef, cam: Camera3D) -> void:
	var at := Transform3D(Basis(), Vector3(3, 0.5, -2))
	var a := PtfxInstance.new()
	var b := PtfxInstance.new()
	t.root.add_child(a)
	t.root.add_child(b)
	a.setup(def, PtfxInstance.to_gta_xform(at), 1.0, true)
	b.setup(def, PtfxInstance.to_gta_xform(at), 1.0, true)
	_align(a, b)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var steps := 240
	var bad := 0
	var compared := 0
	var tex_cmp := 0
	var tex_skip := 0
	var first_bad := ""
	var bakes0: int = PtfxInstance.curve_stats["bakes"]
	for f in steps:
		# evolutions as a car's exhaust gets them (speed / throttle / damage / temp), moving most frames; the camera
		# walks so the distance LOD (and the far-step skipping) moves too
		var evo := {"speed": clampf(0.5 + 0.5 * sin(f * 0.07), 0.0, 1.0), "throttle": 1.0 if (f / 20) % 2 == 0 else rng.randf(),
			"damage": 0.0 if f < 120 else 0.4, "temp": clampf(f / 200.0, 0.0, 1.0)}
		a.evolutions = evo.duplicate()
		b.evolutions = evo.duplicate()
		cam.position = Vector3(0, 1.7, 2.0 + 60.0 * (0.5 + 0.5 * sin(f * 0.031)))
		PtfxInstance.fast = false
		a._process(1.0 / 36.0)
		PtfxInstance.fast = true
		b._process(1.0 / 36.0)
		for i in a._em.size():
			var xa = a._em[i]
			var xb = b._em[i]
			if xa.node == null or xb.node == null:
				if (xa.node == null) != (xb.node == null):
					bad += 1
				continue
			if xa.node.emitting != xb.node.emitting or xa.node.amount_ratio != xb.node.amount_ratio \
					or xa.node.visible != xb.node.visible or xa.node.position != xb.node.position:
				bad += 1
				if first_bad == "":
					first_bad = "step %d emitter %d node state" % [f, i]
			for pair in [[xa.proc, xb.proc], [xa.mat, xb.mat]]:
				var ma: ShaderMaterial = pair[0]
				var mb: ShaderMaterial = pair[1]
				for u in ma.shader.get_shader_uniform_list():
					var nm := String(u["name"])
					if nm == "stamp":
						continue   # (each emitter's own id: different by design)
					var va: Variant = ma.get_shader_parameter(nm)
					var vb: Variant = mb.get_shader_parameter(nm)
					compared += 1
					if va is Texture or vb is Texture:
						if nm == "curves" and va != vb:
							var ba := _tex_bytes(va)
							var bb := _tex_bytes(vb)
							if ba.is_empty() or bb.is_empty():
								tex_skip += 1
							else:
								tex_cmp += 1
								if ba != bb:
									bad += 1
									if first_bad == "":
										first_bad = "step %d emitter %d curves texels" % [f, i]
						elif nm != "curves" and va != vb:
							bad += 1
							if first_bad == "":
								first_bad = "step %d emitter %d %s (texture)" % [f, i, nm]
					elif va != vb:
						bad += 1
						if first_bad == "":
							first_bad = "step %d emitter %d %s: %s vs %s" % [f, i, nm, va, vb]
		if a.finished != b.finished:
			bad += 1
		if a.finished:
			break
	t.check(bad == 0, "%s: before vs fast, %d uniform reads over %d steps equal (%d curve textures compared texel by texel, %d not readable)%s" % [
		spec, compared, steps, tex_cmp, tex_skip, "" if bad == 0 else ": first difference " + first_bad])
	# a second fast instance at the same values reuses the first one's curve textures
	var beh := false
	for x in b._em:
		beh = beh or x.beh_evo
	if beh:
		# (camera close: no far-step skipping; b stepped there first, so c meets the same values)
		cam.position = Vector3(0, 1.7, 6.0)
		PtfxInstance.fast = true
		b._process(1.0 / 36.0)
		var hits0: int = PtfxInstance.curve_stats["hits"]
		var c := PtfxInstance.new()
		t.root.add_child(c)
		c.setup(def, PtfxInstance.to_gta_xform(at), 1.0, true)
		c.evolutions = b.evolutions.duplicate()
		c._process(1.0 / 36.0)
		t.check(int(PtfxInstance.curve_stats["hits"]) > hits0, "%s: a second instance at the same evolutions shares the baked curve texture (bakes %d this run)" % [
			spec, int(PtfxInstance.curve_stats["bakes"]) - bakes0])
		c.queue_free()
	a.queue_free()
	b.queue_free()
	await t.process_frame
