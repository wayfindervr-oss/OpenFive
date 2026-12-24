extends SceneTree
## Shader baker (converter/FORMATS.md "Shader baker"): the census (scripts/core/shader_census.gd) and the bake list
## generator (converter/godot/gen_bake_scene.gd), synthetic shaders only. The census finds codes on a material, its
## next pass, a mesh surface and a CanvasItem, and a built-in material's settings without its textures; the file
## survives a save / load; the generator writes one material per code (and the built-in one rebuilt), plus the
## global uniforms the codes and their includes declare.
##   Godot --headless --path . --script res://scripts/tests/test_shader_bake.gd

const Gen := preload("res://converter/godot/gen_bake_scene.gd")

const CODE_A := "shader_type spatial;\nglobal uniform vec3 qc_test_global_a;\nvoid fragment() { ALBEDO = qc_test_global_a; }\n"
const CODE_B := "shader_type spatial;\nrender_mode unshaded;\nvoid fragment() { ALBEDO = vec3(0.25); }\n"
const CODE_C := "shader_type canvas_item;\nvoid fragment() { COLOR = vec4(0.5); }\n"
const CODE_D := "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(0.75); }\n"

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _sm(code: String) -> ShaderMaterial:
	var sh := Shader.new()
	sh.code = code
	var m := ShaderMaterial.new()
	m.shader = sh
	return m

func _initialize() -> void:
	var census_path := "user://test_shader_census.json"
	if FileAccess.file_exists(census_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(census_path))
	var holder := Node3D.new()
	root.add_child(holder)
	var mi := MeshInstance3D.new()
	var a := _sm(CODE_A)
	a.next_pass = _sm(CODE_B)
	mi.material_override = a
	var box := BoxMesh.new()
	var std := StandardMaterial3D.new()
	std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	std.albedo_texture = ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8))
	box.material = std
	mi.mesh = box
	holder.add_child(mi)
	var cr := ColorRect.new()
	cr.material = _sm(CODE_C)
	root.add_child(cr)
	var census := ShaderCensus.new()
	census.path = census_path
	root.add_child(census)
	census.collect(root)
	var codes: Array = census.codes.values()
	check(CODE_A in codes, "census: a material override's code")
	check(CODE_B in codes, "census: its next pass")
	check(CODE_C in codes, "census: a CanvasItem's material")
	check(census.materials.size() == 1, "census: one built-in material (the mesh surface's StandardMaterial3D): %d" % census.materials.size())
	var md: Variant = str_to_var(str(census.materials.values()[0])) if census.materials.size() > 0 else {}
	check(md is Dictionary and str(md.get("class", "")) == "StandardMaterial3D", "census: its class")
	var props: Dictionary = md.get("props", {}) if md is Dictionary else {}
	check(not props.has("albedo_texture"), "census: no texture kept")
	check(int(props.get("shading_mode", -1)) == BaseMaterial3D.SHADING_MODE_UNSHADED, "census: its settings kept")
	census.save()
	var again := ShaderCensus.new()
	again.path = census_path
	again.load_file()
	root.add_child(again)
	check(again.codes.size() == census.codes.size() and again.materials.size() == census.materials.size(), "census: saved and loaded back")
	# a code seen in a later session is added to the same file
	var mi2 := MeshInstance3D.new()
	mi2.material_override = _sm(CODE_D)
	holder.add_child(mi2)
	check(again.collect(root) == 1, "census: one new code later")

	var out := "user://test_shader_bake"
	var r := Gen.generate(PackedStringArray([ProjectSettings.globalize_path(census_path)]), out, "res://scripts/core/shaders")
	check(int(r["err"]) == OK, "generator: saved")
	check(int(r["files"]) >= 1, "generator: the folder's .gdshader files: %d" % int(r["files"]))
	check(int(r["builtin"]) == 1, "generator: the built-in material rebuilt")
	var ps := load(out.path_join("bake_materials.tscn")) as PackedScene
	check(ps != null, "generator: the bake scene loads")
	if ps != null:
		var n := ps.instantiate()
		var got := []
		var got_std := 0
		for c in n.get_children():
			var m := (c as MeshInstance3D).material_override
			if m is ShaderMaterial:
				got.append((m as ShaderMaterial).shader.code)
			elif m is StandardMaterial3D:
				got_std += 1
				check((m as StandardMaterial3D).shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED and (m as StandardMaterial3D).albedo_texture == null,
					"generator: the built-in material's settings, no texture")
		for code in [CODE_A, CODE_B, CODE_C]:
			check(code in got, "generator: a material of the census code %s" % code.sha1_text().substr(0, 8))
		check(got.size() == int(r["files"]) + int(r["census"]), "generator: one material per code (%d)" % got.size())
		check(got_std == 1, "generator: one StandardMaterial3D")
		n.free()
	var gf := FileAccess.open(out.path_join("globals.json"), FileAccess.READ)
	var g: Variant = JSON.parse_string(gf.get_as_text()) if gf != null else null
	check(g is Dictionary and str(g.get("qc_test_global_a", "")) == "vec3", "generator: the global uniform and its type")
	# an include's globals (recursively): quest_opaque includes the shared GTA code
	var inc := {}
	Gen._globals((load("res://scripts/world/shaders/quest_opaque.gdshader") as Shader).code, inc)
	check(inc.has("gta_wet") or inc.size() > 0, "generator: globals found through includes (%d)" % inc.size())
	print("test_shader_bake: %s (%d fails)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(fails)
