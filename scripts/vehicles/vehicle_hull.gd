class_name VehicleHull
extends Node
## Main-thread round 2 (11-10): a vehicle's collision hull with fewer points, within a hard error bound.
##
## A vehicle's body is one convex hull of its model's bound points (300-1,650 of them: GtaVehicle._setup_body); the
## physics step tests it against every triangle of the collision around it and every other body it meets, each test
## over the hull's vertices. Round 1's proposal (QC_HULL_DIRS: the extreme points along 26 / 98 fixed directions) had no
## bound: the taxi lost its roof sign (0.23 m). Here the points are chosen greedily until the reduced hull is nowhere
## more than the bound (3 cm, the lead's: not perceivable) inside the full one:
##   the hull of the extreme points along 26 directions; then, until nothing is further out than the bound: every
##   original point's exact distance to that hull (0 inside; outside, the distance to the nearest face, edge or corner
##   it can see), and the furthest point of each face's outside is added to the hull (an incremental convex hull: the
##   faces the point sees go, a fan from their rim to the point comes).
## The result is a subset of the model's own points (the final hull's corners), so the reduced hull lies inside the
## full one (it never reaches lower, wider or longer), and `err` is the measured Hausdorff distance between the two
## hulls (the furthest any point of the full hull is from the reduced one: attained at one of its points), <= the
## bound by construction. The test checks every vehicle of the pack against the engine's own hull of the result.
##
## All of it is plain data and script loops, so it runs on a worker thread (the first version asked the engine for
## the faces, a debug mesh on the main thread: 6-10 ms a round and 210 ms at the first one). A model's first body is
## given its full points, as before; the shared shape's points are swapped when the task is done (the shape shrinks by
## at most the bound under the bodies that use it). `reduce_sync` is the same in one call (tests).
## QC_OLD_HULL_FULL=1: the full points, as before. QC_HULL_TOL=<m>: another bound.

static var OLD_HULL_FULL := OS.get_environment("QC_OLD_HULL_FULL") == "1"
## the bound (m): QC_HULL_TOL, else 3 cm. Read at the first ask (a static initialiser does not run in a headless
## `--script` run whose first compile failed for the autoloads not being there yet: the value stayed 0).
static var TOL := -1.0
static func tol() -> float:
	if TOL <= 0.0:
		var v := OS.get_environment("QC_HULL_TOL")
		TOL = float(v) if v.is_valid_float() and float(v) > 0.0 else 0.03
	return TOL

const MAX_ROUNDS := 64
## a point this far in front of a face sees it (m; above the float noise of a plane test on a few metres)
const SEE_EPS := 1e-5

## (measurement) key -> [points before, points after, err m, rounds, task us]
static var report: Dictionary = {}
static var _jobs: Array = []
static var _node: VehicleHull

## A convex hull being grown: triangles over indices into `pts`, outward normals.
class Hull:
	var pts: PackedVector3Array
	var fa := PackedInt32Array()
	var fb := PackedInt32Array()
	var fc := PackedInt32Array()
	var fn := PackedVector3Array()
	var fd := PackedFloat64Array()
	var inner := Vector3.ZERO   ## a point strictly inside (the first tetrahedron's centre)

	func _push(a: int, b: int, c: int) -> void:
		var pa := pts[a]
		var n := (pts[b] - pa).cross(pts[c] - pa)
		var l := n.length()
		if l < 1e-12:
			n = Vector3.ZERO   # (a sliver: never seen; its edges are its neighbours' too)
		else:
			n /= l
			if n.dot(inner - pa) > 0.0:
				# (kept outward whatever the rim's winding)
				n = -n
				var t := b
				b = c
				c = t
		fa.append(a)
		fb.append(b)
		fc.append(c)
		fn.append(n)
		fd.append(n.dot(pa))

	## The first tetrahedron from `cand` (indices): false when they are flat.
	func start(cand: PackedInt32Array) -> bool:
		if cand.size() < 4:
			return false
		var i0 := cand[0]
		var i1 := -1
		var best := 0.0
		for i in cand:
			var d := pts[i].distance_squared_to(pts[i0])
			if d > best:
				best = d
				i1 = i
		if i1 < 0 or best < 1e-8:
			return false
		var ab := (pts[i1] - pts[i0]).normalized()
		var i2 := -1
		best = 0.0
		for i in cand:
			var v := pts[i] - pts[i0]
			var d := (v - ab * v.dot(ab)).length_squared()
			if d > best:
				best = d
				i2 = i
		if i2 < 0 or best < 1e-8:
			return false
		var n := (pts[i1] - pts[i0]).cross(pts[i2] - pts[i0]).normalized()
		var i3 := -1
		best = 0.0
		for i in cand:
			var d := absf(n.dot(pts[i] - pts[i0]))
			if d > best:
				best = d
				i3 = i
		if i3 < 0 or best < 1e-4:
			return false
		inner = (pts[i0] + pts[i1] + pts[i2] + pts[i3]) * 0.25
		_push(i0, i1, i2)
		_push(i0, i1, i3)
		_push(i0, i2, i3)
		_push(i1, i2, i3)
		return true

	## Adds point `p` (an index): true when it was outside (the hull grew).
	func add(p: int) -> bool:
		var q := pts[p]
		var vis := PackedInt32Array()
		for f in fa.size():
			if fn[f].dot(q) - fd[f] > SEE_EPS:
				vis.append(f)
		if vis.is_empty():
			return false
		# the rim: the seen faces' edges whose other side is not seen
		var edges := {}
		for f in vis:
			edges[Vector2i(fa[f], fb[f])] = true
			edges[Vector2i(fb[f], fc[f])] = true
			edges[Vector2i(fc[f], fa[f])] = true
		var rim := PackedInt32Array()
		for e in edges:
			if not edges.has(Vector2i(e.y, e.x)):
				rim.append(e.x)
				rim.append(e.y)
		# the seen faces out (from the back: the earlier indices stay valid)
		for k in range(vis.size() - 1, -1, -1):
			var f := vis[k]
			var last := fa.size() - 1
			if f != last:
				fa[f] = fa[last]
				fb[f] = fb[last]
				fc[f] = fc[last]
				fn[f] = fn[last]
				fd[f] = fd[last]
			fa.resize(last)
			fb.resize(last)
			fc.resize(last)
			fn.resize(last)
			fd.resize(last)
		for k in range(0, rim.size(), 2):
			_push(rim[k], rim[k + 1], p)
		return true

	## The hull's corners (indices, ascending: the model's own order).
	func corners() -> PackedInt32Array:
		var have := {}
		for f in fa.size():
			have[fa[f]] = true
			have[fb[f]] = true
			have[fc[f]] = true
		var out := PackedInt32Array(have.keys())
		out.sort()
		return out

## One reduction.
class Job:
	var key := ""
	var pts: PackedVector3Array
	var hull: Hull
	var inside: PackedByteArray         ## known inside the reduced hull (it only grows): not scanned again
	var shape: ConvexPolygonShape3D     ## the shared shape to swap (null: none)
	var tol := 0.03
	var err := INF
	var rounds := 0
	var us := 0
	var task := -1
	var flat := false
	var done := false
	var out: PackedVector3Array

static func _dirs26() -> PackedVector3Array:
	var out := PackedVector3Array()
	for i in [-1, 0, 1]:
		for j in [-1, 0, 1]:
			for k in [-1, 0, 1]:
				if i != 0 or j != 0 or k != 0:
					out.append(Vector3(i, j, k).normalized())
	return out

static func _new_job(key: String, pts: PackedVector3Array, p_tol: float) -> Job:
	var jb := Job.new()
	jb.key = key
	jb.pts = pts
	jb.tol = p_tol
	return jb

## (main thread; tests) The triangles of the convex hull of `points`, as the physics shape builds it.
static func hull_triangles(points: PackedVector3Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	var sh := ConvexPolygonShape3D.new()
	sh.points = points
	var m := sh.get_debug_mesh()
	for s in m.get_surface_count():
		if m.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var a := m.surface_get_arrays(s)
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var idx: Variant = a[Mesh.ARRAY_INDEX]
		if idx is PackedInt32Array and not (idx as PackedInt32Array).is_empty():
			for i in idx as PackedInt32Array:
				out.append(v[i])
		else:
			out.append_array(v)
	return out

## Closest point of triangle abc to p (Ericson, Real-Time Collision Detection 5.1.5).
static func closest_on_triangle(p: Vector3, a: Vector3, b: Vector3, c: Vector3) -> Vector3:
	var ab := b - a
	var ac := c - a
	var ap := p - a
	var d1 := ab.dot(ap)
	var d2 := ac.dot(ap)
	if d1 <= 0.0 and d2 <= 0.0:
		return a
	var bp := p - b
	var d3 := ab.dot(bp)
	var d4 := ac.dot(bp)
	if d3 >= 0.0 and d4 <= d3:
		return b
	var vc := d1 * d4 - d3 * d2
	if vc <= 0.0 and d1 >= 0.0 and d3 <= 0.0:
		return a + ab * (d1 / (d1 - d3))
	var cp := p - c
	var d5 := ab.dot(cp)
	var d6 := ac.dot(cp)
	if d6 >= 0.0 and d5 <= d6:
		return c
	var vb := d5 * d2 - d1 * d6
	if vb <= 0.0 and d2 >= 0.0 and d6 <= 0.0:
		return a + ac * (d2 / (d2 - d6))
	var va := d3 * d6 - d5 * d4
	if va <= 0.0 and (d4 - d3) >= 0.0 and (d5 - d6) >= 0.0:
		return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)))
	var den := 1.0 / (va + vb + vc)
	return a + ab * (vb * den) + ac * (vc * den)

## The furthest any of `pts` is from the hull of the triangles `tris` (a, b, c each; any winding): the Hausdorff
## distance of the points' hull from it when the triangles' hull lies inside. (Tests: the engine's faces.)
static func distance_to_triangles(pts: PackedVector3Array, tris: PackedVector3Array) -> float:
	var nt := tris.size() / 3
	if nt < 4:
		return INF
	var centre := Vector3.ZERO
	for v in tris:
		centre += v
	centre /= float(tris.size())
	var nrm := PackedVector3Array()
	var dd := PackedFloat64Array()
	for t in nt:
		var a := tris[t * 3]
		var n := (tris[t * 3 + 1] - a).cross(tris[t * 3 + 2] - a)
		var l := n.length()
		if l < 1e-12:
			nrm.append(Vector3.ZERO)
			dd.append(0.0)
			continue
		n /= l
		if n.dot(centre - a) > 0.0:
			n = -n
		nrm.append(n)
		dd.append(n.dot(a))
	var worst := 0.0
	for p in pts:
		var best := INF
		var out := false
		for t in nt:
			var v := nrm[t].dot(p) - dd[t]
			if v > 1e-6:
				out = true
			if v > 0.0:
				var q := closest_on_triangle(p, tris[t * 3], tris[t * 3 + 1], tris[t * 3 + 2])
				best = minf(best, p.distance_squared_to(q))
		if out and is_finite(best):
			worst = maxf(worst, sqrt(best))
	return worst

## One scan: every point's distance to the hull; returns the points to add (the furthest outside each face, when
## further than the bound) and sets jb.err to the furthest of all.
static func _scan(jb: Job) -> PackedInt32Array:
	var h := jb.hull
	var pts := jb.pts
	var nf := h.fa.size()
	var far_d := PackedFloat64Array()
	var far_i := PackedInt32Array()
	far_d.resize(nf)
	far_i.resize(nf)
	far_i.fill(-1)
	var worst := 0.0
	var fn := h.fn
	var fd := h.fd
	var fa := h.fa
	var fb := h.fb
	var fc := h.fc
	for i in pts.size():
		if jb.inside[i] != 0:
			continue
		var p := pts[i]
		var md := -INF
		var mt := -1
		for f in nf:
			var v := fn[f].dot(p) - fd[f]
			if v > md:
				md = v
				mt = f
		if md <= SEE_EPS:
			jb.inside[i] = 1
			continue
		# outside: the exact distance (the nearest point of the hull is on a face it is in front of)
		var best := INF
		for f in nf:
			if fn[f].dot(p) - fd[f] > 0.0:
				var q := closest_on_triangle(p, pts[fa[f]], pts[fb[f]], pts[fc[f]])
				var d2 := p.distance_squared_to(q)
				if d2 < best:
					best = d2
		var dist := sqrt(best) if is_finite(best) else md
		if dist > worst:
			worst = dist
		if dist > far_d[mt]:
			far_d[mt] = dist
			far_i[mt] = i
	var add := PackedInt32Array()
	for f in nf:
		if far_i[f] >= 0 and far_d[f] > jb.tol and not add.has(far_i[f]):
			add.append(far_i[f])
	jb.err = worst
	return add

## (any thread: plain data) The whole reduction of one job.
static func _run(jb: Job) -> void:
	var t0 := Time.get_ticks_usec()
	var pts := jb.pts
	jb.inside = PackedByteArray()
	jb.inside.resize(pts.size())
	var first := PackedInt32Array()
	for d in _dirs26():
		var best := -1
		var bv := -INF
		for i in pts.size():
			var v := pts[i].dot(d)
			if v > bv:
				bv = v
				best = i
		if best >= 0 and not first.has(best):
			first.append(best)
	var h := Hull.new()
	h.pts = pts
	jb.hull = h
	if not h.start(first):
		jb.flat = true
		jb.done = true
		jb.us = Time.get_ticks_usec() - t0
		return
	for i in first:
		h.add(i)
	while true:
		jb.rounds += 1
		var add := _scan(jb)
		if add.is_empty() or jb.rounds >= MAX_ROUNDS:
			break
		for i in add:
			h.add(i)   # (one that an earlier one of the round covered is not taken)
	var out := PackedVector3Array()
	for i in h.corners():
		out.append(pts[i])
	jb.out = out
	jb.us = Time.get_ticks_usec() - t0
	jb.done = true

## The reduction in one call: {"points", "err" (m), "rounds", "from"}. Fewer than 5 points, a flat set, or the bound
## not reached: the points as they are (err 0).
static func reduce_sync(pts: PackedVector3Array, p_tol: float = -1.0) -> Dictionary:
	var tl := p_tol if p_tol > 0.0 else VehicleHull.tol()
	if pts.size() < 5:
		return {"points": pts, "err": 0.0, "rounds": 0, "from": pts.size()}
	var jb := _new_job("", pts, tl)
	_run(jb)
	if jb.flat or jb.err > tl or jb.out.size() >= pts.size():
		return {"points": pts, "err": 0.0, "rounds": jb.rounds, "from": pts.size()}
	return {"points": jb.out, "err": jb.err, "rounds": jb.rounds, "from": pts.size()}

## Asks for `shape` (now holding `pts`) to be given the reduced points when they are found. Nothing with
## QC_OLD_HULL_FULL=1.
static func request(key: String, pts: PackedVector3Array, shape: ConvexPolygonShape3D) -> void:
	if OLD_HULL_FULL or pts.size() < 5 or report.has(key):
		return
	report[key] = [pts.size(), pts.size(), 0.0, 0, 0]
	var jb := _new_job(key, pts, tol())
	jb.shape = shape
	jb.task = WorkerThreadPool.add_task(_run.bind(jb), false, "vehicle hull")
	_jobs.append(jb)
	if _node == null:
		_node = VehicleHull.new()
		_node.name = "VehicleHull"
		var ml := Engine.get_main_loop() as SceneTree
		if ml != null:
			ml.root.add_child.call_deferred(_node)
	else:
		_node.set_process(true)

func _process(_dt: float) -> void:
	pump()
	if _jobs.is_empty():
		set_process(false)

## (main thread, once a frame) The finished jobs' shapes swapped, one a call (a swap rebuilds the shape in the
## physics server: `veh.hull_swap`).
static func pump() -> void:
	for k in _jobs.size():
		var jb: Job = _jobs[k]
		if not WorkerThreadPool.is_task_completed(jb.task):
			continue
		WorkerThreadPool.wait_for_task_completion(jb.task)
		_jobs.remove_at(k)
		_finish(jb)
		return

static func _finish(jb: Job) -> void:
	if jb.flat or jb.err > jb.tol or jb.out.size() >= jb.pts.size():
		return   # (flat, or MAX_ROUNDS without getting there: the full points stay)
	report[jb.key] = [jb.pts.size(), jb.out.size(), jb.err, jb.rounds, jb.us]
	if jb.shape != null:
		var t0 := Time.get_ticks_usec()
		jb.shape.points = jb.out
		FrameProbe.add("veh.hull_swap", Time.get_ticks_usec() - t0)

## Every job waited for and swapped now (captures and tests that measure with the reduced hulls from the start).
static func finish_all() -> void:
	while not _jobs.is_empty():
		var jb: Job = _jobs.pop_front()
		WorkerThreadPool.wait_for_task_completion(jb.task)
		_finish(jb)

func _exit_tree() -> void:
	for jb in _jobs:
		WorkerThreadPool.wait_for_task_completion((jb as Job).task)
	_jobs.clear()
	if _node == self:
		_node = null
