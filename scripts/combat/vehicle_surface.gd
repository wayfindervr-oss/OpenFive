extends RefCounted
## Playtest 11-07 evening ("no bullet holes on the body"): where a bullet meets a vehicle's visible body, not its
## convex collision hull (which stands up to ~0.5 m off the bonnet, the cowl and the flanks: a hole decal 0.12 m deep
## placed on the hull reached nothing). Per model, once, on the first body hit: a worker reads the model's glb again
## (GtaVehicleModel._hd_source_from_glb, the parts' cut path: the template keeps no CPU mesh since memory round 7) and
## takes the hd body's triangles minus its glass surfaces, in the vehicle's frame; the main thread puts them into a
## ConcavePolygonShape3D in a private physics space (never stepped) and rays it there. Until the worker is done the
## hull's point stands (as before). At most MAX_MODELS models kept (the oldest dropped: its shape and space freed).
## QC_OLD_BODY_HOLES=1: off (VehicleHits).

const MAX_MODELS := 4
static var _models: Dictionary = {}     ## model -> {"task": int, "holder": {}, "space": RID, "body": RID, "shape": Shape3D, "used": int}
static var _clock := 0
static var stats := {"built": 0, "faces": 0, "build_us": 0, "rays": 0, "hits": 0}

## The first body surface along a ray in the vehicle's frame (o, d unit) within max_t: {"t", "normal"} (vehicle frame),
## {} when there is none or the model's surface is not ready yet (its worker started on the first call).
static func ray(v: Node3D, o: Vector3, d: Vector3, max_t: float) -> Dictionary:
	var m: Variant = v.get("model")
	if m == null:
		return {}
	var name := str(m.get("model_name"))
	var e: Dictionary = _models.get(name, {})
	_clock += 1
	if e.is_empty():
		_start(name, m.get("manifest") if m.get("manifest") is Dictionary else {})
		return {}
	e["used"] = _clock
	if not (e.get("space", RID()) as RID).is_valid():
		if not _finish(name, e):
			return {}
	stats["rays"] += 1
	var st := PhysicsServer3D.space_get_direct_state(e["space"])
	if st == null:
		return {}
	var q := PhysicsRayQueryParameters3D.create(o, o + d * max_t)
	q.hit_back_faces = false
	var r := st.intersect_ray(q)
	if r.is_empty():
		return {}
	stats["hits"] += 1
	return {"t": o.distance_to(r["position"]), "normal": (r["normal"] as Vector3).normalized()}

static func _start(name: String, manifest: Dictionary) -> void:
	var glb := ProjectSettings.globalize_path("res://gamedata/vehicles".path_join(name).path_join("%s.glb" % name))
	var holder := {}
	var mats: Dictionary = manifest.get("materials", {})
	var id := LoaderWatch.add_task(func() -> void:
		var src: ImporterMesh = GtaVehicleModel._hd_source_from_glb(glb, manifest) if FileAccess.file_exists(glb) else null
		holder["faces"] = faces_of(src, mats), false, "vehicle surface")
	_models[name] = {"task": id, "holder": holder, "used": _clock}
	_trim()

## The body's triangles (glass surfaces left out: the windows are VehicleHits' glass boxes) as a face list.
static func faces_of(src: ImporterMesh, mats: Dictionary) -> PackedVector3Array:
	var out := PackedVector3Array()
	if src == null:
		return out
	for s in src.get_surface_count():
		if src.get_surface_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var mat := src.get_surface_material(s)
		var key := mat.resource_name if mat else ""
		if str((mats.get(key, {}) as Dictionary).get("shader", "")).contains("glass"):
			continue
		var arr: Array = src.get_surface_arrays(s)
		var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var ix: Variant = arr[Mesh.ARRAY_INDEX]
		var n := vs.size()
		if ix is PackedInt32Array and not (ix as PackedInt32Array).is_empty():
			var ia := ix as PackedInt32Array
			# (whole triangles only, and only those whose indices are in the surface's vertices: the merged surfaces
			# of some bodies carry indices past their vertex arrays)
			for k in range(0, ia.size() - 2, 3):
				var a := ia[k]
				var b := ia[k + 1]
				var c := ia[k + 2]
				if a < n and b < n and c < n:
					out.append(vs[a])
					out.append(vs[b])
					out.append(vs[c])
		else:
			out.append_array(vs.slice(0, n - n % 3))
	return out

## The worker's faces into a shape in a private space (main thread), once the task is done; false while it runs.
static func _finish(name: String, e: Dictionary) -> bool:
	var id := int(e.get("task", -1))
	if id >= 0:
		if not WorkerThreadPool.is_task_completed(id):
			return false
		WorkerThreadPool.wait_for_task_completion(id)
		e["task"] = -1
	var faces: PackedVector3Array = (e["holder"] as Dictionary).get("faces", PackedVector3Array())
	if faces.size() < 3:
		e["space"] = RID()
		e["holder"] = {}
		return false
	var t0 := Time.get_ticks_usec()
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = false
	shape.set_faces(faces)
	var space := PhysicsServer3D.space_create()
	PhysicsServer3D.space_set_active(space, true)
	var body := PhysicsServer3D.body_create()
	PhysicsServer3D.body_set_mode(body, PhysicsServer3D.BODY_MODE_STATIC)
	PhysicsServer3D.body_add_shape(body, shape.get_rid())
	PhysicsServer3D.body_set_space(body, space)
	PhysicsServer3D.body_set_state(body, PhysicsServer3D.BODY_STATE_TRANSFORM, Transform3D.IDENTITY)
	e["space"] = space
	e["body"] = body
	e["shape"] = shape
	e["holder"] = {}
	stats["built"] += 1
	stats["faces"] = int(stats["faces"]) + faces.size() / 3
	stats["build_us"] = int(stats["build_us"]) + Time.get_ticks_usec() - t0
	return true

static func _trim() -> void:
	while _models.size() > MAX_MODELS:
		var oldest := ""
		var u := 1 << 62
		for k in _models:
			var e: Dictionary = _models[k]
			# (a model whose worker still runs is not dropped: every task is waited for)
			if int(e.get("task", -1)) < 0 and int(e["used"]) < u:
				u = int(e["used"])
				oldest = k
		if oldest == "":
			return
		_free(_models[oldest])
		_models.erase(oldest)

static func _free(e: Dictionary) -> void:
	if (e.get("body", RID()) as RID).is_valid():
		PhysicsServer3D.free_rid(e["body"])
	if (e.get("space", RID()) as RID).is_valid():
		PhysicsServer3D.free_rid(e["space"])

## Every worker waited for and every space freed (tests, the end of a session).
static func clear() -> void:
	for k in _models:
		var e: Dictionary = _models[k]
		if int(e.get("task", -1)) >= 0:
			WorkerThreadPool.wait_for_task_completion(int(e["task"]))
		_free(e)
	_models.clear()
