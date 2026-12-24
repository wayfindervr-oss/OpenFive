extends RefCounted
## Stability round 21 (the 10-26 18:30 headset session froze at t=1242.9 on a sanchez2 north of Paleto, 17,742
## `SelfList` remove / add errors in 1.5 s from one `n.free()` in streamer._free_some, then nothing): freeing nodes
## whose materials the renderer may still have queued, without racing the loader threads.
##
## The engine side (Godot 4.7.2, servers/rendering/renderer_rd/storage_rd/material_storage.cpp): a material waiting
## for its uniform update sits in `material_update_list`. Loader threads add to it under its mutex (a mesh loaded with
## ResourceLoader.load_threaded_request or built in a WorkerThreadPool job gets its material RIDs on that thread:
## ArrayMesh surface_set_material -> material.get_rid() -> material_create_from_shader -> _material_queue_update; the
## RD renderer creates resources async). The main thread takes a material out of it WITHOUT the mutex when the
## material is freed while queued (~Material's SelfList destructor). Both at once corrupt the list, and the next
## `_update_queued_materials` (run by every RenderingServer instance free, i.e. every MeshInstance3D free, and every
## frame) loops for good on an element whose list is another one: `remove` fails ("p_elem->_root != this"), `add`
## fails ("p_elem->_root"), the first element never changes. That is the freeze: the log flood is its symptom.
##
## A freed material is queued at that moment because its textures die first: a ShaderMaterial's parameter cache
## (and a BaseMaterial3D's texture slots) are members of the derived class, released before the base Material frees
## the RID, and a texture's death invalidates the material's uniform set, whose callback queues the material. So every
## unit / car / ped whose last reference to a texture went with its material freed a queued material.
##
## free_node(n): the textures of every material in n's subtree are held across the free (no uniform set dies with
## them, nothing of the subtree is queued), the renderer's pending updates are run first (a material created or
## changed since the last frame is taken out of the list under the mutex), then n is freed and the textures go
## after their materials (their RD frees find no material uniform set left to invalidate).

static var nodes_freed := 0
static var textures_held := 0
static var _tex_params := {}   # Shader instance id -> its texture uniform names
static var _scenario := RID()

## Frees `n` (and its subtree) without leaving any of its materials in the renderer's update list.
## `flush` false: the caller freed another node just before, in the same loop, with nothing changed on any material
## in between (perf round 72 on High (5): with a render thread the flush is a getter, i.e. a wait for the frame being
## drawn; one per loop is enough there: a later node's materials were not touched since the first flush, its textures
## are held across its own free, and the render thread runs the queued frees in order). One thread: every node flushes.
static func free_node(n: Node, flush := true) -> void:
	if n == null or not is_instance_valid(n):
		return
	var keep: Array = []
	textures_of(n, keep)
	textures_held += keep.size()
	if flush or not RenderThread.separate:
		flush_material_updates()
	n.free()
	nodes_freed += 1
	keep.clear()   # (the textures after their materials)

## Runs the renderer's pending instance and material updates now (RendererSceneCull::update_dirty_instances, which
## the frame draw and every instance free run too): the material update list is drained under its mutex.
static func flush_material_updates() -> void:
	if not _scenario.is_valid():
		var ml := Engine.get_main_loop() as SceneTree
		if ml == null or ml.root == null or ml.root.world_3d == null:
			return
		_scenario = ml.root.world_3d.scenario
	if RenderThread.separate:
		# perf round 72 on High (5): with a render thread the frees run there, in queue order; the flush is queued just
		# before them (the update list drained right before the frees, on the thread that runs both), so the main thread
		# does not wait for the frame in flight (as a getter from here would: the drive's 335 waits a lap)
		RenderingServer.call_on_render_thread(_flush_on_render_thread)
		return
	RenderingServer.instances_cull_aabb(AABB(Vector3(0.0, -1.0e7, 0.0), Vector3(0.001, 0.001, 0.001)), _scenario)

static func _flush_on_render_thread() -> void:
	RenderingServer.instances_cull_aabb(AABB(Vector3(0.0, -1.0e7, 0.0), Vector3(0.001, 0.001, 0.001)), _scenario)

## Every texture of every material the subtree's geometry draws with (mesh surfaces, surface overrides, material
## override / overlay, next passes), appended to `out`.
static func textures_of(root: Node, out: Array) -> void:
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var nd: Node = stack.pop_back()
		if nd is GeometryInstance3D:
			var g := nd as GeometryInstance3D
			_material_textures(g.material_override, out)
			_material_textures(g.material_overlay, out)
			var mesh: Mesh = null
			if nd is MeshInstance3D:
				var mi := nd as MeshInstance3D
				mesh = mi.mesh
				for s in mi.get_surface_override_material_count():
					_material_textures(mi.get_surface_override_material(s), out)
			elif nd is MultiMeshInstance3D and (nd as MultiMeshInstance3D).multimesh != null:
				mesh = (nd as MultiMeshInstance3D).multimesh.mesh
			if mesh != null:
				for s in mesh.get_surface_count():
					_material_textures(mesh.surface_get_material(s), out)
		for c in nd.get_children(true):
			stack.append(c)

static func _material_textures(m: Material, out: Array) -> void:
	var depth := 0
	while m != null and depth < 8:
		if m is ShaderMaterial:
			var sm := m as ShaderMaterial
			if sm.shader != null:
				for p in _texture_params(sm.shader):
					var v = sm.get_shader_parameter(p)
					if v is Texture:
						out.append(v)
					elif v is Array:
						for t in v:
							if t is Texture:
								out.append(t)
		elif m is BaseMaterial3D:
			var bm := m as BaseMaterial3D
			for i in BaseMaterial3D.TEXTURE_MAX:
				var t := bm.get_texture(i)
				if t != null:
					out.append(t)
		m = m.next_pass
		depth += 1

static func _texture_params(sh: Shader) -> PackedStringArray:
	var id := sh.get_instance_id()
	var names: PackedStringArray = _tex_params.get(id, PackedStringArray())
	if _tex_params.has(id):
		return names
	for u in sh.get_shader_uniform_list():
		if int(u.get("type", 0)) == TYPE_OBJECT or int(u.get("type", 0)) == TYPE_ARRAY:
			names.append(String(u["name"]))
	_tex_params[id] = names
	return names
