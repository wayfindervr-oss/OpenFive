extends Node
## Shadow-caster diagnostics (desktop, env var driven; round 6d: the shadow
## band over the vehicle street's right pavement).
##   QC_CAST_PROBE="x0,z0,x1,z1"  Godot ground rectangle: every 2 s, for a 1 m
##       grid of points on the floor in it, a ray towards the sun (40 m, the
##       shadow range) is tested against the AABB of every streamer unit that
##       casts; prints the units hit, most points first, with their AABB and
##       kind, plus the share of points whose ray hits nothing.
##   QC_CAST_OFF="name,name,..." / "kind:hd_core,..." / "all"  those units
##       (streamer node names, or by kind) stop casting, re-applied every frame.

var world: Node
var _t := 0.0
var _rect := Rect2()
var _off: PackedStringArray = []

func _ready() -> void:
	var r := OS.get_environment("QC_CAST_PROBE")
	if not r.is_empty():
		var v := r.split(",")
		_rect = Rect2(float(v[0]), float(v[1]), float(v[2]) - float(v[0]), float(v[3]) - float(v[1]))
	_off = OS.get_environment("QC_CAST_OFF").split(",", false)

func _kind(n: String) -> String:
	if n.begins_with("c"):
		return "lod_cell"
	if n.begins_with("w"):
		return "water"
	var tail := n.substr(n.find("c") if n.ends_with("c") else 0)
	if n.ends_with("c"):
		return "hd_core"
	if n.contains("d"):
		return "hd_delta"
	if n.contains("t"):
		return "timed"
	if n.contains("e"):
		return "entity_set"
	return "other:" + tail

func _units() -> Array:
	var st = world.get("streamer") if world else null
	if st == null:
		return []
	var out := []
	for c in st.get_children():
		if c is MeshInstance3D:
			out.append(c)
	return out

func _process(delta: float) -> void:
	if world == null:
		return
	if not _off.is_empty():
		for mi: MeshInstance3D in _units():
			var hit := false
			for o in _off:
				if o == "all" or o == String(mi.name) or (o.begins_with("kind:") and _kind(String(mi.name)) == o.substr(5)):
					hit = true
			if hit:
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_t += delta
	if _rect.size == Vector2.ZERO or _t < 2.0:
		return
	_t = 0.0
	var env = world.get("env")
	if env == null:
		return
	var ld: Vector3 = env.light_direction().normalized()
	var space := (world as Node3D).get_world_3d().direct_space_state
	var counts := {}
	var boxes := {}
	var n := 0
	var free := 0
	var x := _rect.position.x
	while x <= _rect.end.x:
		var z := _rect.position.y
		while z <= _rect.end.y:
			var q := PhysicsRayQueryParameters3D.create(Vector3(x, 200, z), Vector3(x, -100, z))
			var h := space.intersect_ray(q)
			if not h.is_empty():
				var p: Vector3 = h["position"] + Vector3(0, 0.05, 0)
				n += 1
				var any := false
				for mi: MeshInstance3D in _units():
					if not mi.visible or mi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
						continue
					var bb: AABB = mi.global_transform * mi.get_aabb()
					if bb.intersects_segment(p, p + ld * 40.0):
						counts[mi.name] = int(counts.get(mi.name, 0)) + 1
						boxes[mi.name] = bb
						any = true
				if not any:
					free += 1
			z += 1.0
		x += 1.0
	var names := counts.keys()
	names.sort_custom(func(a, b): return counts[a] > counts[b])
	print("[cast_probe] sun %s, %d floor points, %d with no caster box on the ray" % [ld, n, free])
	for k in names.slice(0, 12):
		var bb: AABB = boxes[k]
		print("[cast_probe]   %s (%s): %d points, aabb %s .. %s" % [k, _kind(String(k)), counts[k], bb.position, bb.end])
