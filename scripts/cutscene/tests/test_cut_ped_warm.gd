extends SceneTree
## 12-24 (the first cutscene's 4.4 s frame): the ped shader variants a cutscene asks for (the GTA ambient ones) are made
## with the others, on the preload worker, without touching use_gta_ambient; PipelineWarmup draws each on the vertex
## format the cutscenes' ped parts have (checked against the real parts of pro_mcs_1's peds, every LOD), one more a
## frame, then under one and two spot lights, and clears up. Headless: what is drawn is checked, not the pipelines.
## Skips when the cutscenes are not exported (nothing is warmed then, checked).
## Run: Godot --headless --path . --script res://scripts/cutscene/tests/test_cut_ped_warm.gd (QC_OLD_CUT_PED_WARM=1 fails)

const MODELS := ["player_zero", "player_two", "a_m_m_prolhost_01", "cs_prolsec_02"]   ## pro_mcs_1's
var fails := 0

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	PedMaterials.OLD_CUT_WARM = OS.get_environment("QC_OLD_CUT_PED_WARM") == "1"   # (a --script run reads no static env)
	PedMaterials._shader_mutex = Mutex.new()
	PedMaterials.hair_mode = PedMaterials.HAIR_MODE
	PedMaterials.light_model = "gta"
	PedMaterials._shaders.clear()
	var there := FileAccess.file_exists(PedMaterials.CUT_DATA)
	PedMaterials.prepare_globals()
	var task := WorkerThreadPool.add_task(PedMaterials.warm_variants)
	var flipped := false
	while not WorkerThreadPool.is_task_completed(task):
		flipped = flipped or PedMaterials.use_gta_ambient
		await process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	check(not flipped and not PedMaterials.use_gta_ambient, "the flag stays as it was")
	var n0 := PedMaterials._shaders.size()
	if not there:
		check(PedMaterials._shaders.keys().all(func(k: String) -> bool: return k.split("/")[3] != "true"), "no cutscene data: no more variants than before")
		print("skip: pro_mcs_1 not exported")
		print("[test_cut_ped_warm] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
		quit(1 if fails else 0)
		return
	var usual := PedMaterials.shader_for("opaque", false, false)
	check(PedMaterials._shaders.size() == n0 and not usual.code.contains("ped_amb_down"), "the usual variants as before (%d in all)" % n0)
	# what START_CUTSCENE does
	PedMaterials.use_gta_ambient = true
	var asked := {}
	for s in PedMaterials.CUT_SURFACES:
		var m := PedMaterials.build({"mode": s[0], "skin": s[1], "double_sided": s[2]}, "")
		asked["%s/%s/%s" % [s[0], s[1], s[2]]] = m.shader
		check(m.shader.code.contains("ped_amb_down"), "%s: the GTA ambient variant" % s[0])
	PedMaterials.use_gta_ambient = false
	check(PedMaterials._shaders.size() == n0, "the cutscene's materials: %d variants made in play" % (PedMaterials._shaders.size() - n0))
	# the formats of the real parts
	var Warm: GDScript = load("res://scripts/world/pipeline_warmup.gd")
	var formats := {}
	for s in PedMaterials.CUT_SURFACES:
		var am: ArrayMesh = Warm.cut_mesh(s[3], s[4])
		formats["%s/%s/%s/%d" % [s[0], s[1], s[2], am.surface_get_format(0)]] = false
	var surfaces := 0
	var other := {}
	for model in MODELS:
		var man := ScriptPed.model_manifest(model)
		for c in man.get("components", {}):
			for d in (man["components"][c]["drawables"] as Array).slice(0, 2):
				for e in [d] + (d.get("lods", {}) as Dictionary).values():
					if not e.has("glb"):
						continue
					var t := ScriptPed._parse_part(ScriptPed.PEDS_DIR.path_join(model).path_join(e["glb"]))
					if t == null:
						continue
					for mi in t.find_children("*", "MeshInstance3D", true, false):
						var mesh: ArrayMesh = mi.mesh
						for s in mesh.get_surface_count():
							var desc: Dictionary = e.get("materials", {}).get(mesh.surface_get_material(s).resource_name, {})
							if desc.is_empty() or bool(desc.get("hidden", false)):
								continue
							var k := "%s/%s/%s/%d" % [desc.get("mode", "opaque"), bool(desc.get("skin", false)), bool(desc.get("double_sided", false)), mesh.surface_get_format(s)]
							surfaces += 1
							if formats.has(k):
								formats[k] = true
							else:
								other[k] = "%s %s" % [model, e["glb"]]
					t.free()
	check(surfaces > 20 and other.is_empty(), "every surface of pro_mcs_1's peds (%d) has a proxy: %s" % [surfaces, other])
	check(formats.values().count(true) >= 5, "%d of the %d proxies are met there" % [formats.values().count(true), formats.size()])
	# the drawing
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.make_current()
	var w: Node3D = Warm.new()
	root.add_child(w)
	w.set_process(false)
	var most := 0
	var seen := 0
	var frames := 0
	var lights: Array = []
	while not w._step_cut_peds() and frames < 100:
		frames += 1
		var mis := w.find_children("*", "MeshInstance3D", true, false)
		most = maxi(most, mis.size() - seen)
		seen = mis.size()
		var l := w.find_children("*", "SpotLight3D", true, false).size()
		if not lights.has(l):
			lights.append(l)
		await process_frame
	check(seen == PedMaterials.CUT_SURFACES.size() and most == 1 and frames < 30, "%d proxies, at most %d more a frame, in %d frames" % [seen, most, frames])
	check(lights == [0, 1, 2], "without a light, then one spot, then two: %s" % [lights])
	var same := true
	var apart := true
	var i := 0
	for mi in w.find_children("*", "MeshInstance3D", true, false):
		var s: Array = PedMaterials.CUT_SURFACES[i]
		same = same and (mi.get_surface_override_material(0) as ShaderMaterial).shader == asked["%s/%s/%s" % [s[0], s[1], s[2]]]
		same = same and mi.skin != null and mi.get_node_or_null(mi.skeleton) is Skeleton3D
		apart = apart and (mi.layers & 1) == 0 and (mi.layers & PedLight.PED_LAYER) != 0
		i += 1
	check(same and i > 0, "skinned, with the very shaders the cutscene's materials get")
	check(apart and i > 0, "out of the reflection probe, lit by the ped lights")
	check(PedMaterials._shaders.size() == n0, "no variant made by the drawing")
	w._restore()
	await process_frame
	await process_frame
	check(w.get_child_count() == 0 and w._step_cut_peds(), "cleared, and done")
	w.free()
	cam.free()
	print("[test_cut_ped_warm] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails else 0)
