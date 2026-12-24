extends RefCounted
## test_perf72_high12's parts that need the Game autoload (StoryLayers, MapState, AmbientPed): loaded at run time.

const Streamer := preload("res://scripts/world/streamer.gd")
var t: SceneTree

func _init(tree: SceneTree) -> void:
	t = tree

func check(ok: bool, what: String) -> void:
	t.check(ok, what)

func warm_native() -> void:
	if not ClassDB.class_exists("StreamerTree"):
		print("[test_perf72_high12] skip native warm check: no StreamerTree (AVM1 library not built)")
		return
	if not FileAccess.file_exists(StoryLayers.ROOT + "/story_layers.json"):
		print("[test_perf72_high12] skip native warm check: %s/story_layers.json not built" % StoryLayers.ROOT)
		return
	MapState.layers_json = StoryLayers.ROOT + "/story_layers.json"
	MapState.forget()
	MapState.reset()
	var n := StoryLayers.new()
	t.get_root().add_child(n)
	var s = n.streamer
	if s == null or s._tree == null:
		check(false, "the story streamer with the native pass")
		n.queue_free()
		return
	check(s.warm_wants, "warm wants on by default (QC_NATIVE_WARM=0: off)")
	s.warm_wants = true
	var ke := -1
	for k in n.layers.size():
		if n.layers[k]["name"] == "des_stilthouse_imapend":
			ke = k
	var warm := []
	for u in s.u_id.size():
		if s.u_gate[u] == Streamer.GATE_WARM:
			warm.append(u)
	check(not warm.is_empty() and ke >= 0, "a new game has warm units (%d)" % warm.size())
	# the stilt house (GTA -1020.5, 663.4, 154.7 -> Godot x, z, -y), and the canyon above it
	var bad0: int = Streamer.tree_dual_stats["mismatches"]
	var wanted_warm := 0
	for cam in [Vector3(-1020.5, 160.0, -663.4), Vector3(-1000.0, 170.0, -640.0), Vector3(-1060.0, 150.0, -700.0)]:
		for pred in [false, true]:
			s._want_list.clear()
			s._predicting = pred
			s._pred_extra = 30.0
			var out := []
			s._tree_dual(cam, out)
			s._predicting = false
			for u in warm:
				if s._want_list.has(u):
					wanted_warm += 1
	check(Streamer.tree_dual_stats["mismatches"] == bad0, "native and GDScript passes agree with warm units about (%d mismatches)" % (Streamer.tree_dual_stats["mismatches"] - bad0))
	check(wanted_warm > 0, "the native pass wants the warm units near the camera (%d wants)" % wanted_warm)
	n.queue_free()

## Every node of a and b: class, name, children, and every stored property's value.
func _same_tree(a: Node, b: Node, where: String, diffs: Array) -> void:
	if a.get_class() != b.get_class() or a.name != b.name or a.get_child_count() != b.get_child_count():
		diffs.append("%s: %s %s / %s %s, %d / %d children" % [where, a.get_class(), a.name, b.get_class(), b.name, a.get_child_count(), b.get_child_count()])
		return
	if (a.get_script() != b.get_script()):
		diffs.append("%s: script" % where)
	var names := {}
	for p in a.get_property_list():
		if int(p["usage"]) & PROPERTY_USAGE_STORAGE:
			names[p["name"]] = true
	for p in b.get_property_list():
		if int(p["usage"]) & PROPERTY_USAGE_STORAGE:
			if not names.has(p["name"]):
				diffs.append("%s: %s only in the clone" % [where, p["name"]])
			names.erase(p["name"])
	for k in names:
		diffs.append("%s: %s only in duplicate()" % [where, k])
	for p in a.get_property_list():
		if not (int(p["usage"]) & PROPERTY_USAGE_STORAGE):
			continue
		var va: Variant = a.get(p["name"])
		var vb: Variant = b.get(p["name"])
		if typeof(va) != typeof(vb) or va != vb:
			# a Resource is the same object (both share the template's), or both null
			diffs.append("%s: %s %s / %s" % [where, p["name"], str(va).left(80), str(vb).left(80)])
	for i in a.get_child_count():
		_same_tree(a.get_child(i), b.get_child(i), where + "/" + str(a.get_child(i).name), diffs)

func ped_clone() -> void:
	var dir := DirAccess.open(AmbientPed.ROOT.path_join("peds"))
	if dir == null:
		print("[test_perf72_high12] skip ped clone check: no gamedata/population/peds")
		return
	var models := []
	for m in dir.get_directories():
		if m.begins_with("a_m_") or m.begins_with("a_f_"):
			models.append(m)
		if models.size() >= 3:
			break
	var checked := 0
	for m in models:
		var od := "peds/%s/0" % m
		var tp: Dictionary = AmbientPed._template(od, m)
		if tp.is_empty():
			continue
		var tpl: Node3D = tp["scene"]
		var dup := tpl.duplicate() as Node3D
		var cl := AmbientPed.clone_of(tpl)
		var cl2 := AmbientPed.clone_of(tpl)
		var diffs := []
		_same_tree(dup, cl, m, diffs)
		_same_tree(dup, cl2, m, diffs)
		check(diffs.is_empty(), "%s: the packed clone equals duplicate() (%d meshes; %s)" % [m, cl.find_children("*", "MeshInstance3D", true, false).size(), diffs.slice(0, 4)])
		checked += 1
		dup.free()
		cl.free()
		cl2.free()
	check(checked > 0, "ped outfits checked (%d)" % checked)
	# a hand prop (the ped's attach_prop)
	var pd := DirAccess.open(AmbientPed.ROOT.path_join("props"))
	if pd != null:
		for f in pd.get_files():
			if f.ends_with(".glb"):
				var doc := GLTFDocument.new()
				var st := GLTFState.new()
				if doc.append_from_file(ProjectSettings.globalize_path(AmbientPed.ROOT.path_join("props").path_join(f)), st) != OK:
					continue
				var ptpl := doc.generate_scene(st) as Node3D
				var dup := ptpl.duplicate() as Node3D
				var cl := AmbientPed.clone_of(ptpl)
				var diffs := []
				_same_tree(dup, cl, f, diffs)
				check(diffs.is_empty(), "prop %s: the packed clone equals duplicate() (%s)" % [f, diffs.slice(0, 4)])
				dup.free()
				cl.free()
				ptpl.free()
				break


func landed() -> void:
	var s = Streamer.new()
	var cam := Vector3.ZERO
	s._last_cam = cam
	s._now = 10.0
	s._last_update = 9.95
	s._dirty = false
	s._landed = false
	check(not s._update_due(cam), "nothing changed: no update")
	s._landed = true
	check(not s._update_due(cam), "a landed load 0.05 s after the last update: waits")
	s._now = 10.05
	check(s._update_due(cam), "a landed load: picked up at update_interval")
	s._now = 10.0
	s._dirty = true
	check(s._update_due(cam), "_dirty (gates, entity sets, fast travel) still brings the update forward")
	s._dirty = false
	s._landed = false
	s._update_inner(cam)
	check(not s._landed and not s._dirty, "an update clears _landed")
	s.free()

func predict() -> void:
	var s = Streamer.new()
	s._tree = null   # (no roots: the pass itself is empty; the turn-taking is what is checked)
	s._vel = Vector3(30.0, 0.0, 0.0)
	var slots := []
	var ran := []
	for i in 6:
		var sk0: int = s.pred_skipped_n
		s._update_b(Vector3.ZERO)
		ran.append(s.pred_skipped_n == sk0)
		slots.append(s._pred_slot)
	check(ran == [false, true, false, true, false, true], "30 m/s: the predicted pass on every other update (%s)" % [ran])
	check(slots == [0, 1, 1, 2, 2, 0], "its points still in turn (%s)" % [slots])
	s._vel = Vector3(8.0, 0.0, 0.0)
	var sk1: int = s.pred_skipped_n
	for i in 4:
		s._update_b(Vector3.ZERO)
	check(s.pred_skipped_n == sk1, "8 m/s: every update")
	var saved: int = Streamer.predict_every
	Streamer.predict_every = 1
	s._vel = Vector3(30.0, 0.0, 0.0)
	for i in 4:
		s._update_b(Vector3.ZERO)
	check(s.pred_skipped_n == sk1, "QC_STREAM_PREDICT_EVERY=1: every update at speed")
	Streamer.predict_every = saved
	s.free()

