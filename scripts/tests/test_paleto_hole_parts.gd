extends RefCounted
## test_paleto_hole's parts (the streamer's static switches need the Game autoload): loaded at run time.

const Streamer := preload("res://scripts/world/streamer.gd")
const FadeSolo := preload("res://converter/godot/fade_solo.gd")
const DIR := "user://test_paleto_hole"
var t: SceneTree

func _init(tree: SceneTree) -> void:
	t = tree

func check(ok: bool, what: String) -> void:
	t.check(ok, what)

## A mesh of two triangles: a family LOD model (fade code `model`) and a child (fade code `child`, 0: none).
static func _family_mesh(model: float, child: float) -> ArrayMesh:
	var v := PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0), Vector3(2, 0, 0), Vector3(3, 0, 0), Vector3(2, 1, 0)])
	var c2 := PackedByteArray()
	c2.resize(6 * 8)
	for i in 6:
		c2.encode_half(i * 8 + 6, model if i < 3 else child)
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = v
	a[Mesh.ARRAY_CUSTOM2] = c2
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, Mesh.ARRAY_CUSTOM_RGBA_HALF << Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT)
	return m

## The map shaders' vertex rule with the fades off (quest_opaque / cutout / blend / terrain: qc_fade_alone and the
## GTA_FADES-off collapse): of the vertices with fade code w, how many are drawn, given the instance's qc_fade_solo.
static func drawn_fades_off(mesh: Mesh, w: float, solo: Array) -> int:
	var n := 0
	for i in mesh.get_surface_count():
		var c2: PackedByteArray = mesh.surface_get_arrays(i)[Mesh.ARRAY_CUSTOM2]
		for k in range(6, c2.size(), 8):
			var cw: float = c2.decode_half(k)
			if cw != w:
				continue
			var alone := false
			if cw <= -2.0:
				alone = (solo[0] as Vector4).x < 0.0
				for v4 in solo:
					for c in 4:
						alone = alone or absf((v4 as Vector4)[c] + cw) < 0.25
			if not (cw <= -2.0 and not alone):
				n += 1
	return n

## the instance's qc_fade_solo / qc_fade_solo2
func _solo_of(s, mi: MeshInstance3D, u: int) -> Array:
	var v = mi.get_instance_shader_parameter(&"qc_fade_solo")
	if v is Vector4:
		var v2 = mi.get_instance_shader_parameter(&"qc_fade_solo2")
		return [v, v2 if v2 is Vector4 else Vector4.ZERO]
	# (headless: the dummy RenderingServer keeps no instance parameters; the streamer's own table is what it set)
	return s._fade_solo.get(u, [Vector4.ZERO, Vector4.ZERO])

func synthetic() -> bool:
	var s = Streamer.new()
	s.hd_scale = 0.5   # High
	s.variants = [0.0, 20.0, 60.0, 90.0, 100.0, 120.0, 150.0, 250.0]
	s._nv = 8
	var ids := PackedStringArray()
	var sv := PackedInt32Array()
	for v in 8:
		ids.append("s0d%d" % v)
		sv.append(v)
	s.u_id = ids
	s.s_var = sv
	s.s_core = PackedInt32Array([-1])
	s.s_aabb = PackedFloat32Array([44.0, 0.0, -1.0, 60.0, 2.0, 1.0])
	s.s_lbox = s.s_aabb
	s.s_tm_off = PackedInt32Array([0, 0])
	var meshes := {2: _family_mesh(-69.0, 0.0), 1: _family_mesh(-69.0, 69.0)}   # 60 m: the model alone; 20 m: both
	for u in 8:
		var mi := MeshInstance3D.new()
		mi.mesh = meshes.get(u, _family_mesh(0.0, 0.0))
		s._st[u] = {"state": Streamer.READY, "node": mi, "used": 0.0}
	# the bad load order: the variant chosen while the camera was nearer, then the camera at the probe's pose
	var out := []
	s._sub(0, Vector3(0.0, 1.0, 0.0), out)
	check(out == [2] and s._sub_vi.get(0) == 2, "at 44 m the 60 m variant shows (%s)" % [out])
	out = []
	s._sub(0, Vector3(-3.0, 1.0, 0.0), out)
	check(out == [2], "at 47 m the variant hysteresis keeps it (%s): the probe's stuck state" % [out])
	# the pack's list of lone models, read as the streamer reads it
	DirAccess.make_dir_recursive_absolute(DIR)
	var f := FileAccess.open(DIR + "/fade_solo.json", FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "units": {"s0d2": [69.0], "s9d1": [12.0], "c3": [5.0]}}))
	f.close()
	var scr: GDScript = s.get_script()
	var env_list = scr.get("fade_solo_env")   # (a QC_FADE_SOLO override is for the pack check below)
	scr.set("fade_solo_env", "")
	s._load_fade_solo(DIR)
	scr.set("fade_solo_env", env_list)
	check(s._fade_solo.size() == 1 and s._fade_solo.get(2) == [Vector4(69.0, 0.0, 0.0, 0.0), Vector4.ZERO], "fade_solo.json read: the lone model's unit (%s)" % [s._fade_solo])
	for u in [1, 2]:
		s._unit_params(s._st[u]["node"], u)
	var shown: MeshInstance3D = s._st[2]["node"]
	var n2 := drawn_fades_off(shown.mesh, -69.0, _solo_of(s, shown, 2))
	check(n2 == 3, "fades off: the stuck variant draws its lone LOD model (%d of 3 vertices; 0 was the hole)" % n2)
	var cross: MeshInstance3D = s._st[1]["node"]
	var n1 := drawn_fades_off(cross.mesh, -69.0, _solo_of(s, cross, 1))
	var k1 := drawn_fades_off(cross.mesh, 69.0, _solo_of(s, cross, 1))
	check(n1 == 0 and k1 == 3, "fades off: a cross-fade variant still draws the children only (model %d, children %d)" % [n1, k1])
	for u in s._st:
		s._st[u]["node"].free()
	s.free()
	return true

func shaders() -> bool:
	for k in ["opaque", "cutout", "blend", "terrain"]:
		var src := FileAccess.get_file_as_string("res://scripts/world/shaders/quest_%s.gdshader" % k)
		var ok := src.contains("instance uniform vec4 qc_fade_solo : instance_index(3) = vec4(0.0);") \
			and src.contains("instance uniform vec4 qc_fade_solo2 : instance_index(4) = vec4(0.0);") \
			and src.contains("return w <= -2.0 && (qc_fade_solo.x < 0.0 || any(lessThan(abs(qc_fade_solo + vec4(w)), vec4(0.25)))") \
			and src.contains("|| any(lessThan(abs(qc_fade_solo2 + vec4(w)), vec4(0.25))));") \
			and src.contains("if (!GTA_FADES && CUSTOM2.w <= -2.0 && !fade_alone) {") \
			and src.contains("vec2 fade_r = fade_alone ? vec2(2.0, 0.0) : gta_fade_vertex(")
		check(ok, "quest_%s: a lone LOD model is drawn whole, fades on or off" % k)
	var lone := FadeSolo.solo_codes(FadeSolo.mesh_codes(_family_mesh(-69.0, 0.0)))
	var paired := FadeSolo.solo_codes(FadeSolo.mesh_codes(_family_mesh(-69.0, 69.0)))
	check(lone == [69.0] and paired.is_empty(), "fade_solo.gd: a lone code found (%s), a paired one not (%s)" % [lone, paired])
	var many := {}
	for w in range(10, 20):
		many[-float(w)] = 3
	var many_paired := many.duplicate()
	many_paired[30.0] = 3
	many_paired[-30.0] = 3
	check(FadeSolo.instance_codes(many) == [-1.0] and FadeSolo.instance_codes(many_paired).size() == 8,
		"fade_solo.gd: over eight lone codes: [-1] alone, the first eight beside a paired one")
	return true

func pack() -> bool:
	if not FileAccess.file_exists("res://gamedata/quest/m/s21711d2.res"):
		print("[test_paleto_hole] skip the pack check: no gamedata/quest")
		return true
	var lone := FadeSolo.solo_codes(FadeSolo.mesh_codes(load("res://gamedata/quest/m/s21711d2.res")))
	check(lone.has(69.0), "s21711d2 (Paleto's shops, the 60 m variant) holds its family model alone (%s)" % [lone])
	var list := OS.get_environment("QC_FADE_SOLO") if OS.has_environment("QC_FADE_SOLO") else "res://gamedata/quest/fade_solo.json"
	if not FileAccess.file_exists(list):
		print("[test_paleto_hole] skip the pack list check: no %s (converter/godot/fade_solo.gd)" % list)
		return true
	var s = Streamer.new()
	s.load_manifest()
	var u: int = Array(s.u_id).find("s21711d2")
	check(u >= 0 and s._fade_solo.has(u) and (s._fade_solo[u][0] as Vector4).x == 69.0, "the streamer reads s21711d2's lone code from %s" % list)
	s.free()
	return true
