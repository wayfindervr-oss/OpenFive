extends RefCounted
## Perf round 9: a vehicle body's surfaces of one render mode merged into one draw (VehicleMaterials' shader is one
## program per mode; the materials differ only in parameters and textures). A vehicle's GPU cost goes with its
## surfaces (QC_DIAG=vehgrid: ~2 us of proxy GPU per surface whatever its pixels), and a traffic car drew 14-25.
##
## The merged surface carries each vertex's slot (its material's place in the merge) in CUSTOM0.x. The merged shader
## is VehicleMaterials.shader_code() with the per-material uniforms read from `slot_data` (SLOT_VEC4 vec4 per slot)
## by the fragment's slot, and its four textures (diffuse, bump, spec, dirt) picked from per-role sampler lists with
## textureGrad on the surface's own UV derivatives (the LOD texture() takes; a 2 x 2 quad may straddle two slots).
## Emissive and plain slots of a mode share a surface (the emissive term x the slot's emissive flag), so the
## alpha-blended pieces keep their draw order. Same pixels as the per-material surfaces.
## Left out: licence plates (per-instance text), the dashboard (live dials replace its material), DiffuseSampler2
## (worn paint, UV2), the boats' no-water buckets, surfaces of other primitive types.
## QC_VEH_MERGE=0: off (with the same-material merge), QC_VEH_MERGE=1: the same-material merge only.

const SLOT_VEC4 := 11
const MAX_SLOTS := 12
## sampler budget per merged surface (diffuse, bump, spec, dirt): 15 material samplers, as the per-material
## shader's 7 + 6 reflection-map globals (dropped here when the map is off)
const CAP := {"albedo": 5, "normal": 4, "spec": 4, "dirt": 2}
const ROLE_KEY := {"albedo": "diffuse", "normal": "normal", "spec": "spec", "dirt": "dirt"}
const ROLE_PARAM := {"albedo": "albedo_tex", "normal": "normal_tex", "spec": "spec_tex", "dirt": "dirt_tex"}
const ROLE_HINT := {"albedo": "source_color, filter_linear_mipmap_anisotropic, repeat_enable",
	"normal": "hint_normal, filter_linear_mipmap, repeat_enable",
	"spec": "hint_default_white, filter_linear_mipmap, repeat_enable",
	"dirt": "hint_default_black, filter_linear_mipmap, repeat_enable"}
const ROLE_DEFAULT := {"albedo": "vec4(1.0)", "normal": "vec4(0.5, 0.5, 1.0, 1.0)", "spec": "vec4(1.0)", "dirt": "vec4(0.0)"}
const ROLE_FN := {"albedo": "_tex_alb", "normal": "_tex_nrm", "spec": "_tex_spc", "dirt": "_tex_drt"}

## per-slot parameters: [name, type, vec4 index, component]; type b bool, f float, c colour (sRGB -> linear), v vec3
const PARAMS := [
	["has_albedo", "b", 0, 0], ["has_normal", "b", 0, 1], ["has_spec", "b", 0, 2], ["has_dirt", "b", 0, 3],
	["use_vertex_ao", "b", 1, 0], ["is_tire", "b", 1, 1], ["bumpiness", "f", 1, 3],
	["spec_intensity", "f", 2, 0], ["spec_falloff", "f", 2, 1], ["spec_fresnel", "f", 2, 2], ["spec_scale", "f", 2, 3],
	["metal_k", "f", 3, 0], ["env_refl", "f", 3, 1], ["reflective_k", "f", 3, 2], ["glass_alpha", "f", 3, 3],
	["dash_dim", "f", 4, 0], ["lamp_off", "f", 4, 1], ["mirror_f0", "f", 4, 2], ["clearcoat_k", "f", 4, 3],
	["chrome_b", "f", 5, 0], ["amb_ground", "f", 5, 1], ["paint_sky", "f", 5, 2], ["spec_refl", "f", 5, 3],
	["paint_color", "c", 6, 0], ["emissive_mult", "f", 6, 3],
	["rim_tint", "c", 7, 0], ["dirt_color", "c", 8, 0], ["spec_mask", "v", 9, 0], ["dirt_uv2", "b", 10, 1], ["lamp_ids", "b", 10, 2],
	["albedo_bias", "f", 10, 3]]   # (text round 2: the dial faces' mip bias, as the merged fetch's gradient scale)
## texture index of each role: vec4 7.w, 8.w, 9.w, 10.x; the emissive flag 1.z
const ROLE_SLOT := {"albedo": [7, 3], "normal": [8, 3], "spec": [9, 3], "dirt": [10, 0]}
const ROLES := ["albedo", "normal", "spec", "dirt"]

static func enabled() -> bool:
	return OS.get_environment("QC_VEH_MERGE") not in ["0", "1"]

## A merged surface's slot_data with one float parameter of a slot set (GtaVehicleModel.seat_glass).
static func with_slot(slot_data: Variant, slot: int, name: String, v: float) -> Variant:
	for p: Array in PARAMS:
		if p[0] == name:
			var e: Vector4 = slot_data[slot * SLOT_VEC4 + int(p[2])]
			e[int(p[3])] = v
			slot_data[slot * SLOT_VEC4 + int(p[2])] = e
	return slot_data

## May this material join a merge?
static func mergeable(desc: Variant) -> bool:
	if not desc is Dictionary:
		return false
	var d: Dictionary = desc
	if int(d.get("bucket", 0)) in [4, 5] or d.has("diffuse2") or d.has("plate_bg") or d.has("plate_font"):
		return false
	if str(d.get("shader", "")) == "vehicle_licenseplate" or str(d.get("emissive_kind", "")) == "dash":
		return false
	return str(d.get("mode", "opaque")) in ["opaque", "cutout", "blend"]

## --- template time (worker) ---------------------------------------------------------------------------------

## A body mesh's mergeable surfaces of one mode (and vertex format) in chunks within the slot and sampler budgets,
## each chunk one surface with the slot in CUSTOM0.x and a placeholder material named "merge:<mode>:<key>,<key>..."
## (GtaVehicleModel builds the real one per vehicle). On the glTF's ImporterMesh (CPU arrays; the template worker).
## Returns the merged mesh, or null when nothing merges.
static func merge_mesh(im: ImporterMesh, manifest: Dictionary) -> ImporterMesh:
	if im == null or im.get_surface_count() < 2 or im.get_blend_shape_count() > 0:
		return null
	var mats: Dictionary = manifest.get("materials", {})
	# surfaces in order -> chunks: [mode, format, [surface indices], {role: {path: true}}]
	var chunks: Array = []
	var plan: Array = []   # per surface: chunk index or -1
	var open := {}         # "<mode>|<format>" -> chunk index being filled
	var last_blend := -1   # the alpha-blended pieces merge only in runs (their draw order kept)
	for s in im.get_surface_count():
		var src := im.get_surface_material(s)
		var key := src.resource_name if src else ""
		var desc = mats.get(key)
		var fmt := im.get_surface_format(s)
		var sig := _layout(im, s)
		if im.get_surface_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES or not mergeable(desc) \
				or (fmt & Mesh.ARRAY_FORMAT_CUSTOM0) != 0 or im.get_surface_lod_count(s) > 0:
			if desc is Dictionary and str(desc.get("mode", "")) == "blend":
				last_blend = -1
			plan.append(-1)
			continue
		var mode := str(desc.get("mode", "opaque"))
		var gk := "%s|%s" % [mode, sig]
		var ci: int = open.get(gk, -1)
		if mode == "blend" and ci != last_blend:
			ci = -1
		if ci >= 0:
			var c: Array = chunks[ci]
			var fits: bool = (c[2] as Array).size() < MAX_SLOTS
			for r in ROLES:
				var p := str(desc.get(ROLE_KEY[r], ""))
				if p != "" and not (c[3][r] as Dictionary).has(p) and (c[3][r] as Dictionary).size() >= int(CAP[r]):
					fits = false
			if not fits:
				ci = -1
		if ci < 0:
			chunks.append([mode, fmt, [], {"albedo": {}, "normal": {}, "spec": {}, "dirt": {}}])
			ci = chunks.size() - 1
			open[gk] = ci
		var ch: Array = chunks[ci]
		(ch[2] as Array).append(s)
		for r in ROLES:
			var p2 := str(desc.get(ROLE_KEY[r], ""))
			if p2 != "":
				ch[3][r][p2] = true
		if mode == "blend":
			last_blend = ci
		plan.append(ci)
	var any := false
	for c in chunks:
		if (c[2] as Array).size() > 1:
			any = true
	if not any:
		return null
	var out := ImporterMesh.new()
	out.resource_name = im.resource_name
	var done := {}
	for s in im.get_surface_count():
		var ci: int = plan[s]
		if ci >= 0 and (chunks[ci][2] as Array).size() > 1:
			if done.has(ci):
				continue
			done[ci] = true
			_add_chunk(out, im, chunks[ci])
		else:
			GtaVehicleModel.copy_surface(out, im, s)
	return out

## Arrays a merged surface fills in for pieces without them: tangents (the piece's bump map then off, as
## GtaVehicleModel does for such a surface), vertex colours (white: what the shader reads without them), UV2 (zero:
## only the plates and worn paint read it, never merged)
const PADDED := [Mesh.ARRAY_TANGENT, Mesh.ARRAY_COLOR, Mesh.ARRAY_TEX_UV2]

static func _pad(arrays: Array, t: int, nv: int) -> void:
	match t:
		Mesh.ARRAY_TANGENT:
			var a := PackedFloat32Array()
			a.resize(nv * 4)
			for i in nv:
				a[i * 4] = 1.0
				a[i * 4 + 3] = 1.0
			arrays[t] = a
		Mesh.ARRAY_COLOR:
			var c := PackedColorArray()
			c.resize(nv)
			c.fill(Color(1, 1, 1, 1))
			arrays[t] = c
		Mesh.ARRAY_TEX_UV2:
			var u := PackedVector2Array()
			u.resize(nv)
			arrays[t] = u

## array_sig without the padded arrays
static func _layout(im: ImporterMesh, s: int) -> String:
	var sig := GtaVehicleModel.array_sig(im, s).split("/")
	var a := sig[0].to_utf8_buffer()
	for t in PADDED:
		a[t] = 120   # "x"
	return "%s/%s/%s" % [a.get_string_from_utf8(), sig[1], sig[2]]

## The material keys of a merged surface's placeholder name (without the "~nt" marks)
static func slot_keys(name: String) -> PackedStringArray:
	var out := PackedStringArray()
	for k in name.split(":", true, 2)[2].split(","):
		out.append(k.trim_suffix("~nt"))
	return out

static func _has(arrays: Array, t: int) -> bool:
	return arrays[t] != null and arrays[t].size() > 0

static func _add_chunk(out: ImporterMesh, im: ImporterMesh, chunk: Array) -> void:
	var idx: Array = chunk[2]
	var parts: Array = []
	var need := {}
	for j in idx.size():
		var add := im.get_surface_arrays(idx[j])
		parts.append(add)
		for t in PADDED:
			if _has(add, t):
				need[t] = true
	var arrays: Array = []
	var slot := PackedFloat32Array()
	var keys := PackedStringArray()
	for j in idx.size():
		var add: Array = parts[j]
		var nv := (add[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		var key := im.get_surface_material(idx[j]).resource_name
		if not _has(add, Mesh.ARRAY_TANGENT):
			key += "~nt"   # no tangents: its bump map off
		keys.append(key)
		for t in need:
			if not _has(add, t):
				_pad(add, t, nv)
		var sl := PackedFloat32Array()
		sl.resize(nv)
		sl.fill(float(j))
		slot.append_array(sl)
		if j == 0:
			arrays = add
		else:
			GtaVehicleModel.append_arrays(arrays, add)
	arrays[Mesh.ARRAY_CUSTOM0] = slot
	var flags := GtaVehicleModel.surface_flags(int(chunk[1]), arrays) | (Mesh.ARRAY_CUSTOM_R_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
	var ph := StandardMaterial3D.new()
	ph.resource_name = "merge:%s:%s" % [chunk[0], ",".join(keys)]
	out.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, ph, "merge", flags)

## --- the merged shader -------------------------------------------------------------------------------------

static var _shaders := {}
static var _lock := Mutex.new()

static func shader_for(mode: String, gta_ambient: bool, rmap: bool) -> Shader:
	var key := "%s/%s/%s" % [mode, gta_ambient, rmap]
	_lock.lock()
	var sh: Shader = _shaders.get(key)
	_lock.unlock()
	if sh != null:
		return sh
	if gta_ambient:
		VehicleMaterials.ensure_globals()
	sh = Shader.new()
	sh.code = shader_code(mode, gta_ambient, rmap)
	_lock.lock()
	_shaders[key] = sh
	_lock.unlock()
	return sh

static func shader_code(mode: String, gta_ambient: bool, rmap: bool) -> String:
	var src := VehicleMaterials.shader_code(mode, true, gta_ambient)
	var names := {}
	for p in PARAMS:
		names[p[0]] = true
	for r in ROLES:
		names[ROLE_PARAM[r]] = true
	for extra in ["diffuse2_tex", "font_tex", "font_normal_tex"]:
		names[extra] = true
	var lines := src.split("\n")
	var out := PackedStringArray()
	var re := RegEx.create_from_string("^uniform\\s+\\w+\\s+(\\w+)")
	for ln in lines:
		var m := re.search(ln)
		if m != null and names.has(m.get_string(1)):
			continue
		out.append(ln)
	var s := "\n".join(out)
	# the plate and worn-paint paths never run here (their slots stay unmerged): no samplers for them
	s = s.replace("texture(diffuse2_tex, UV2)", "vec4(0.0)").replace("textureLod(font_tex, fuv, 0.0)", "vec4(0.0)") \
		.replace("texture(font_normal_tex, fuv)", "vec4(0.5)")
	if gta_ambient and not rmap:
		# the reflection map off (VehicleReflectionMap is QC_RMAP=1 only): veh_rmap_par.x is 0, rmap() never read
		var i0 := s.find("global uniform sampler2D veh_rmap_0")
		var i1 := s.find("global uniform vec4 veh_rmap_par;")
		if i0 >= 0 and i1 > i0:
			s = s.substr(0, i0) + s.substr(i1)
		var f0 := s.find("vec4 _rmap_face(")
		var f1 := s.find("vec3 rmap_graded(")
		var f2 := s.find("\n}\n", f1)
		if f0 >= 0 and f1 > f0 and f2 > f1:
			s = s.substr(0, f0) + "vec4 rmap(vec3 d) {\n\treturn vec4(0.0);\n}\nvec3 rmap_graded(vec3 d, vec3 fb) {\n\treturn fb * rmap_k;\n}" + s.substr(f2 + 2)
		s = s.replace("bool rmap_on = veh_rmap_par.x > 0.5;", "bool rmap_on = false;")
	var decl := "uniform vec4 slot_data[%d];\nvarying flat int v_slot;\n" % (MAX_SLOTS * SLOT_VEC4)
	for r in ROLES:
		for i in int(CAP[r]):
			decl += "uniform sampler2D %s_%d : %s;\n" % [ROLE_PARAM[r], i, ROLE_HINT[r]]
		decl += "vec4 %s(float i, vec2 uv, vec2 dx, vec2 dy) {\n\tif (i < -0.5) { return %s; }\n" % [ROLE_FN[r], ROLE_DEFAULT[r]]
		for i in int(CAP[r]):
			decl += "\tif (i < %d.5) { return textureGrad(%s_%d, uv, dx, dy); }\n" % [i, ROLE_PARAM[r], i]
		decl += "\treturn %s;\n}\n" % ROLE_DEFAULT[r]
	s = s.replace("void vertex() {\n", decl + "void vertex() {\n\tv_slot = int(CUSTOM0.x + 0.5);\n")
	var loc := "\tint _sb = clamp(v_slot, 0, %d) * %d;\n" % [MAX_SLOTS - 1, SLOT_VEC4]
	for k in SLOT_VEC4:
		loc += "\tvec4 _p%d = slot_data[_sb + %d];\n" % [k, k]
	var comp := ["x", "y", "z", "w"]
	for p in PARAMS:
		var v := "_p%d" % p[2]
		match str(p[1]):
			"b":
				loc += "\tbool %s = %s.%s > 0.5;\n" % [p[0], v, comp[p[3]]]
			"f":
				loc += "\tfloat %s = %s.%s;\n" % [p[0], v, comp[p[3]]]
			_:
				loc += "\tvec3 %s = %s.xyz;\n" % [p[0], v]
	loc += "\tfloat _emissive_on = _p1.z;\n"
	for r in ROLES:
		loc += "\tfloat _ti_%s = _p%d.%s;\n" % [r, ROLE_SLOT[r][0], comp[ROLE_SLOT[r][1]]]
	loc += "\tvec2 _uvdx = dFdx(v_uv);\n\tvec2 _uvdy = dFdy(v_uv);\n"
	s = s.replace("void fragment() {\n", "void fragment() {\n" + loc)
	# (a mip bias b is textureGrad's derivatives x 2^b)
	s = s.replace("texture(albedo_tex, v_uv, albedo_bias)", "_tex_alb(_ti_albedo, v_uv, _uvdx * exp2(albedo_bias), _uvdy * exp2(albedo_bias))")
	for r in ROLES:
		s = s.replace("texture(%s, v_uv)" % ROLE_PARAM[r], "%s(_ti_%s, v_uv, _uvdx, _uvdy)" % [ROLE_FN[r], r])
	s = s.replace("emit += a.rgb * emissive_mult * _lamp;", "emit += a.rgb * emissive_mult * _lamp * _emissive_on;")
	# the mud map on its own UV set (VehicleMaterials dirt_uv2): its gradients taken in uniform control flow
	s = s.replace("\tvec2 duv = dirt_uv2 ? UV2 : v_uv;\n", "\tvec2 duv = dirt_uv2 ? UV2 : v_uv;\n\tvec2 _duvdx = dFdx(duv);\n\tvec2 _duvdy = dFdy(duv);\n")
	s = s.replace("texture(dirt_tex, duv)", "_tex_drt(_ti_dirt, duv, _duvdx, _duvdy)")
	return s

## --- per vehicle --------------------------------------------------------------------------------------------

## The merged material of a placeholder name ("merge:<mode>:<keys>") from the vehicle's per-material ones (null if
## one is missing). `no_tangent`: the surface has no tangents (bump maps off, as GtaVehicleModel does per surface).
static func build(name: String, materials: Dictionary, no_tangent: bool) -> ShaderMaterial:
	var parts := name.split(":", true, 2)
	if parts.size() < 3:
		return null
	var keys := parts[2].split(",")
	var slots: Array = []
	for k in slot_keys(name):
		if not materials.has(k):
			return null
		slots.append(materials[k])
	if not _on_main() and not _prepared.has("%s/%s" % [VehicleMaterials.use_gta_ambient, VehicleMaterials.use_rmap]):
		return null
	var m := ShaderMaterial.new()
	m.shader = shader_for(parts[1], VehicleMaterials.use_gta_ambient, VehicleMaterials.use_rmap)
	m.set_meta("merge_keys", keys)
	m.set_meta("no_tangent", no_tangent)
	# the uniforms the slots share (tuning, lights, dirt, dents ...) from the first slot
	var first: ShaderMaterial = slots[0]
	for nm in _uniform_names(m.shader):
		var v = first.get_shader_parameter(nm)
		if v != null:
			m.set_shader_parameter(nm, v)
	m.render_priority = first.render_priority
	pack(m, materials)
	return m

## The rendering server's getters (shader uniform lists and defaults) wait on the main thread: called from the parts
## worker they hung the session. prepare() reads them on the main thread (GtaVehicleModel.request_parts); on a worker
## an uncached one makes build() return null (the main thread builds that material then).
static var _defaults := {}
static var _uniforms := {}   ## merged shader -> its uniform names
static func _on_main() -> bool:
	return OS.get_thread_caller_id() == OS.get_main_thread_id()

static func _default(sh: Shader, name: String) -> Variant:
	var k := "%d/%s" % [sh.get_instance_id(), name]
	_lock.lock()
	var have := _defaults.has(k)
	var v = _defaults.get(k)
	_lock.unlock()
	if not have:
		if not _on_main():
			return null
		v = RenderingServer.shader_get_parameter_default(sh.get_rid(), name)
		_lock.lock()
		_defaults[k] = v
		_lock.unlock()
	return v

static func _uniform_names(sh: Shader) -> Array:
	_lock.lock()
	var u = _uniforms.get(sh.get_instance_id())
	_lock.unlock()
	if u == null:
		if not _on_main():
			return []
		u = sh.get_shader_uniform_list().map(func(x): return str(x["name"]))
		_lock.lock()
		_uniforms[sh.get_instance_id()] = u
		_lock.unlock()
	return u

static var _prepared := {}
## Main thread: the per-material shaders' defaults and the merged shaders' uniform lists of the current flags.
static func prepare() -> void:
	var key := "%s/%s" % [VehicleMaterials.use_gta_ambient, VehicleMaterials.use_rmap]
	if _prepared.has(key):
		return
	_prepared[key] = true
	for mode in ["opaque", "cutout", "blend"]:
		for em in [false, true]:
			var sh := VehicleMaterials.shader_for(mode, em)
			for p in PARAMS:
				_default(sh, p[0])
		_uniform_names(shader_for(mode, VehicleMaterials.use_gta_ambient, VehicleMaterials.use_rmap))

## One colour parameter of every slot rewritten (the traffic's paint per spawn: the whole pack is ~700 reads).
static func pack_colour(m: ShaderMaterial, materials: Dictionary, param: String) -> void:
	var p: Array = []
	for q in PARAMS:
		if q[0] == param:
			p = q
	var data = m.get_shader_parameter("slot_data")
	if p.is_empty() or str(p[1]) != "c" or not data is PackedVector4Array:
		pack(m, materials)
		return
	if m == null or not m.has_meta("merge_keys"):
		return   # not a merged material (e.g. a burnt wreck's swapped one): nothing to pack
	var keys: PackedStringArray = m.get_meta("merge_keys")
	for i in keys.size():
		var sm: ShaderMaterial = materials.get(keys[i].trim_suffix("~nt"))
		if sm == null:
			continue
		var v = sm.get_shader_parameter(param)
		if v == null:
			v = _default(sm.shader, param)
		var col: Color = (v as Color).srgb_to_linear() if v is Color else Color(1, 1, 1)
		var vi := i * SLOT_VEC4 + int(p[2])
		var c: Vector4 = data[vi]
		data[vi] = Vector4(col.r, col.g, col.b, c.w)
	m.set_shader_parameter("slot_data", data)

## Writes the slots' parameters and textures into a merged material (after any change of the slot materials).
static func pack(m: ShaderMaterial, materials: Dictionary) -> void:
	if m == null or not m.has_meta("merge_keys"):
		return   # not a merged material (e.g. a burnt wreck's swapped one): nothing to pack
	var keys: PackedStringArray = m.get_meta("merge_keys")
	var no_tangent: bool = m.get_meta("no_tangent", false)
	var data := PackedVector4Array()
	data.resize(MAX_SLOTS * SLOT_VEC4)
	var tex := {"albedo": [], "normal": [], "spec": [], "dirt": []}
	for i in keys.size():
		var sm: ShaderMaterial = materials.get(keys[i].trim_suffix("~nt"))
		if sm == null:
			continue
		var b := i * SLOT_VEC4
		for p in PARAMS:
			var v = sm.get_shader_parameter(p[0])
			if v == null:   # never set on the material: the shader's default
				v = _default(sm.shader, p[0])
			var vi: int = b + int(p[2])
			var c := data[vi]
			match str(p[1]):
				"b":
					c[p[3]] = 1.0 if v else 0.0
				"f":
					c[p[3]] = float(v) if v != null else 0.0
				"c":
					var col: Color = (v as Color).srgb_to_linear() if v is Color else (Color(v.x, v.y, v.z).srgb_to_linear() if v is Vector3 else Color(1, 1, 1))
					c.x = col.r
					c.y = col.g
					c.z = col.b
				"v":
					var vv: Vector3 = v if v is Vector3 else (Vector3(v.r, v.g, v.b) if v is Color else Vector3.ZERO)
					c.x = vv.x
					c.y = vv.y
					c.z = vv.z
			data[vi] = c
		if no_tangent or keys[i].ends_with("~nt"):
			var c0 := data[b]
			c0.y = 0.0
			data[b] = c0
		var e := data[b + 1]
		e.z = 1.0 if sm.shader.code.contains("emit += a.rgb * emissive_mult * _lamp;") else 0.0
		data[b + 1] = e
		for r in ROLES:
			var t = sm.get_shader_parameter(ROLE_PARAM[r])
			var ti := -1.0
			if t is Texture2D:
				var at: int = (tex[r] as Array).find(t)
				if at < 0 and (tex[r] as Array).size() < int(CAP[r]):
					(tex[r] as Array).append(t)
					at = (tex[r] as Array).size() - 1
				ti = float(at) if at >= 0 else -1.0
			var rs: Array = ROLE_SLOT[r]
			var cc := data[b + int(rs[0])]
			cc[rs[1]] = ti
			data[b + int(rs[0])] = cc
	m.set_shader_parameter("slot_data", data)
	if OS.get_environment("QC_MERGE_DBG") == "1":
		for i in keys.size():
			var row := PackedStringArray()
			for k in SLOT_VEC4:
				row.append("%s" % data[i * SLOT_VEC4 + k])
			print("[merge] %s slot %d %s: %s" % [m.get_meta("merge_keys"), i, keys[i], " ".join(row)])
		print("[merge] textures %s" % [tex])
	for r in ROLES:
		for i in int(CAP[r]):
			m.set_shader_parameter("%s_%d" % [ROLE_PARAM[r], i], tex[r][i] if i < (tex[r] as Array).size() else null)
