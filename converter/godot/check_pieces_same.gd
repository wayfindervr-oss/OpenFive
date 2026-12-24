extends SceneTree
## GPU vertex round (11-04): proof that a unit re-cut into other pieces draws the same triangles. For each listed unit,
## the triangles of `--a=<dir>/<unit>.res` and of `--b=<dir>/<unit>.res` (the unit's own surfaces plus every piece's,
## grouped by surface name and material) are compared as multisets of their vertices' decoded data (position, normal,
## tangent, colour, uv, uv2, custom0-3 as stored: the same bytes give the same floats), and the surface formats must
## match. Prints one line per unit that differs and a summary; exit 1 when any differs.
## Usage: Godot --headless --path . --script res://converter/godot/check_pieces_same.gd -- --a=res://build/gv/p_A
##   --b=res://build/gv/p_C --units=<file of unit ids> [--max=N]

const UnitPieces := preload("res://scripts/world/unit_pieces.gd")

func _init() -> void:
	var a := ""
	var b := ""
	var ids := PackedStringArray()
	var mx := 1 << 30
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--a="):
			a = arg.trim_prefix("--a=")
		elif arg.begins_with("--b="):
			b = arg.trim_prefix("--b=")
		elif arg.begins_with("--units="):
			ids = FileAccess.get_file_as_string(arg.trim_prefix("--units=")).split("\n", false)
		elif arg.begins_with("--max="):
			mx = int(arg.trim_prefix("--max="))
	var same := 0
	var diff := 0
	var missing := 0
	var tris := 0
	for i in mini(ids.size(), mx):
		var uid := ids[i].strip_edges()
		var pa := a.path_join(uid + ".res")
		var pb := b.path_join(uid + ".res")
		if not FileAccess.file_exists(pa) or not FileAccess.file_exists(pb):
			missing += 1
			continue
		var ma := _tris(load(pa) as Mesh)
		var mb := _tris(load(pb) as Mesh)
		var why := _compare(ma, mb)
		if why == "":
			same += 1
			for k in ma:
				tris += (ma[k] as Dictionary).get("n", 0)
		else:
			diff += 1
			if diff <= 30:
				print("[check_pieces] %s differs: %s" % [uid, why])
	print("[check_pieces] %d units the same (%d triangles), %d differ, %d missing" % [same, tris, diff, missing])
	quit(0 if diff == 0 else 1)

## surface key (name | material path | format) -> {"n": triangles, "h": {triangle hash: count}}
func _tris(mesh: Mesh) -> Dictionary:
	var out := {}
	if mesh == null:
		return out
	var meshes: Array = [mesh]
	if mesh.has_meta(UnitPieces.META_MESHES):
		meshes.append_array(mesh.get_meta(UnitPieces.META_MESHES))
	for m in meshes:
		var am := m as ArrayMesh
		for s in am.get_surface_count():
			var mat := am.surface_get_material(s)
			# (the format without the compression's per-surface data: the flags and the attribute formats)
			var key := "%s|%s|%d" % [am.surface_get_name(s), _mat_sig(mat), am.surface_get_format(s)]
			var e: Dictionary = out.get(key, {"n": 0, "h": {}})
			var arr := am.surface_get_arrays(s)
			var ix: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
			var h: Dictionary = e["h"]
			for t in range(0, ix.size(), 3):
				var th := _vh(arr, ix[t]) ^ (_vh(arr, ix[t + 1]) * 31) ^ (_vh(arr, ix[t + 2]) * 961)
				h[th] = int(h.get(th, 0)) + 1
			e["n"] = int(e["n"]) + ix.size() / 3
			out[key] = e
	return out

## A material by what it draws with: an external file by its path; one built into the unit (the grouped surfaces')
## by its shader and parameters (textures by path).
var _sigs := {}
func _mat_sig(mat: Material) -> String:
	if mat == null:
		return "-"
	if not mat.resource_path.contains("::"):
		return mat.resource_path
	if _sigs.has(mat):
		return _sigs[mat]
	var parts := PackedStringArray()
	if mat is ShaderMaterial:
		var sm := mat as ShaderMaterial
		parts.append(sm.shader.resource_path if sm.shader else "-")
		parts.append(str(sm.render_priority))
		for u in sm.shader.get_shader_uniform_list() if sm.shader else []:
			var v = sm.get_shader_parameter(u["name"])
			parts.append("%s=%s" % [u["name"], v.resource_path if v is Resource else str(v)])
	var sig := ";".join(parts)
	_sigs[mat] = sig
	return sig

## one vertex's stored data as a hash (every channel present)
func _vh(arr: Array, v: int) -> int:
	var parts := []
	for ch in Mesh.ARRAY_MAX:
		if ch == Mesh.ARRAY_INDEX or arr[ch] == null:
			continue
		var x = arr[ch]
		if x is PackedByteArray:
			var nv := (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			var st: int = (x as PackedByteArray).size() / maxi(1, nv)
			parts.append((x as PackedByteArray).slice(v * st, v * st + st))
		elif x is PackedFloat32Array:
			var nv2 := (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			var st2: int = (x as PackedFloat32Array).size() / maxi(1, nv2)
			parts.append((x as PackedFloat32Array).slice(v * st2, v * st2 + st2))
		else:
			parts.append(x[v])
	return hash(var_to_bytes(parts))

func _compare(a: Dictionary, b: Dictionary) -> String:
	for k in a:
		if not b.has(k):
			return "surface %s only in a" % k
	for k in b:
		if not a.has(k):
			return "surface %s only in b" % k
	for k in a:
		var ea: Dictionary = a[k]
		var eb: Dictionary = b[k]
		if ea["n"] != eb["n"]:
			return "%s: %d triangles against %d" % [k, ea["n"], eb["n"]]
		var ha: Dictionary = ea["h"]
		var hb: Dictionary = eb["h"]
		for t in ha:
			if int(hb.get(t, 0)) != int(ha[t]):
				return "%s: a triangle's vertex data differs" % k
	return ""
