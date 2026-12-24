extends SceneTree
## Headless checks of the story-state map layers (scripts/world/map_state.gd, story_layers.gd, story_composite.gd;
## user OK 2026-10-29):
##  * MapState: a new game's state before any script, the scripts' REQUEST / REMOVE, a new host starts a session,
##    free roam holds the story's own progress (the building controller's new-game requests do not move it), the
##    story's state written for free roam, IS_IPL_ACTIVE;
##  * the layer rule: any IPL on shows a layer; a rayfire composite animating hides its start and end layers, once
##    ended shows its end;
##  * the streamer's gates: GATE_WARM units are requested (loaded) but never shown, GATE_OFF ones never requested;
##  * with the pack built (gamedata/quest_story): a new game shows the intact stilt house, not the pulled-down one,
##    and the swap re-gates the units at once.
## Run: Godot --headless --path . --script res://scripts/tests/test_story_layers.gd

const Streamer := preload("res://scripts/world/streamer.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

class FakeHost:
	extends Node
	var free_roam := false
	var ipls := {}

func _init() -> void:
	_run.call_deferred()

func _synthetic(dir: String) -> String:
	var p := dir.path_join("story_layers.json")
	var f := FileAccess.open(p, FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "new_game": ["house_start", "bill_old"], "layers": [
		{"name": "house_start", "ipls": ["house_start"], "members": ["house_start", "house_start_lod"], "units": [], "subs": []},
		{"name": "house_end", "ipls": ["house_end"], "members": ["house_end"], "units": [], "subs": []},
		{"name": "bill_new+bill_old", "ipls": ["bill_new", "bill_old"], "members": ["bill_lod"], "units": [], "subs": []}],
		"composites": {"des_house": {"start": "house_start", "end": "house_end", "anims": []}}}))
	f.close()
	return p

func _run() -> void:
	var tmp := OS.get_user_data_dir().path_join("test_story_layers")
	DirAccess.make_dir_recursive_absolute(tmp)
	MapState.layers_json = _synthetic(tmp)
	MapState.state_file = tmp.path_join("story_map.json")
	DirAccess.remove_absolute(MapState.state_file)
	MapState.log_changes = false
	MapState.forget()
	MapState.reset()
	# a new game's state before any script
	check(MapState.is_ipl_active("house_start") and not MapState.is_ipl_active("house_end"), "new game: the intact house, not the destroyed one")
	check(MapState.layer_on(["bill_new", "bill_old"]), "a shared layer is on while either IPL is")
	# the story's scripts
	var story := FakeHost.new()
	MapState.set_ipl("HOUSE_END", true, story)
	MapState.set_ipl("house_start", false, story)
	check(MapState.is_ipl_active("house_end") and not MapState.is_ipl_active("house_start"), "the scripts swap the house (names case-blind)")
	story.ipls["house_end"] = true
	check(MapState.ipl_active_for(story, "house_end") and not MapState.ipl_active_for(story, "house_start"), "IS_IPL_ACTIVE follows the shown state")
	# written for free roam (the story's progress), a moment after the last change
	MapState._dirty_at = 1
	var headless_skip := DisplayServer.get_name() == "headless"
	OS.set_environment("QC_MAP_STATE_PERSIST", "1")
	MapState.tick()
	check(FileAccess.file_exists(MapState.state_file), "the story's map state is written (%s)" % ("headless, forced" if headless_skip else "display"))
	check(bool(MapState.read_story_file().get("house_end", false)), "  with the destroyed house on")
	# a free-roam host: a new session, the story's progress held against its building controller's new-game requests
	var fr := FakeHost.new()
	fr.free_roam = true
	MapState.set_ipl("house_start", true, fr)
	MapState.set_ipl("house_end", false, fr)
	check(MapState.source == "free_roam", "a new host starts a session (free roam)")
	check(MapState.is_ipl_active("house_end") and not MapState.is_ipl_active("house_start"), "free roam keeps the story's own progress")
	check(MapState.ipl_active_for(fr, "house_start") == false, "  and IS_IPL_ACTIVE answers the held state")
	# a story host again: back to a new game, then its scripts
	var story2 := FakeHost.new()
	MapState.set_ipl("bill_new", true, story2)
	check(MapState.source == "scripts" and not MapState.is_ipl_active("house_start") and not MapState.is_ipl_active("house_end") and MapState.is_ipl_active("bill_new"), "a new story session starts with nothing on: only its scripts' requests show")
	# the layer rule with a rayfire composite (from a new game's state)
	MapState.reset()
	var sl := StoryLayers.new()
	sl.layers = (JSON.parse_string(FileAccess.get_file_as_string(MapState.layers_json)) as Dictionary)["layers"]
	sl.composites = (JSON.parse_string(FileAccess.get_file_as_string(MapState.layers_json)) as Dictionary)["composites"]
	for k in sl.layers.size():
		for m in sl.layers[k]["members"]:
			sl._layer_by_member[m] = k
	var on: PackedByteArray = sl._layer_states({})
	check(on[0] == 1 and on[1] == 0, "IPLs decide while the composite is not animating")
	on = sl._layer_states({"des_house": {"state": 7}})
	check(on[0] == 0 and on[1] == 0, "animating: start and end layers hidden (the animated models play)")
	on = sl._layer_states({"des_house": {"state": 12}})
	check(on[0] == 0 and on[1] == 0, "paused between pulls: still hidden")
	on = sl._layer_states({"des_house": {"state": 10}})
	check(on[0] == 0 and on[1] == 1, "ended: the end layer shows before the scripts request it")
	sl.free()
	# the streamer's gates
	var s := Streamer.new()
	s.u_gate = PackedByteArray([0, Streamer.GATE_WARM, Streamer.GATE_OFF])
	for u in 3:
		s._want(u, 10.0)
	check(s._want_list.has(0) and s._want_list.has(1) and not s._want_list.has(2), "warm units load, off units are never requested")
	check(s._is_ready(1) and s._is_ready(2), "gated units count as loaded-and-empty for the cell tree")
	s.free()
	story.free()
	story2.free()
	fr.free()
	OS.set_environment("QC_MAP_STATE_PERSIST", "")
	_interiors(tmp)
	_with_pack()
	print("test_story_layers: %s (%d failures)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)

## With the real pack (gamedata/quest_story): the canyon in a new game, then family3's swap.
func _with_pack() -> void:
	if not FileAccess.file_exists(StoryLayers.ROOT + "/story_layers.json"):
		print("skip pack checks: %s/story_layers.json not built" % StoryLayers.ROOT)
		return
	MapState.layers_json = StoryLayers.ROOT + "/story_layers.json"
	MapState.forget()
	MapState.reset()
	var n := StoryLayers.new()
	get_root().add_child(n)   # _ready: the index, the units' layers, the gates
	check(n.streamer != null, "the story pack's index loads")
	if n.streamer == null:
		n.queue_free()
		return
	var ks := -1
	var ke := -1
	for k in n.layers.size():
		if n.layers[k]["name"] == "des_stilthouse_imapstart":
			ks = k
		elif n.layers[k]["name"] == "des_stilthouse_imapend":
			ke = k
	check(ks >= 0 and ke >= 0, "the stilt house's start and end are layers")
	check(n.shown_names.has("des_stilthouse_imapstart") and not n.shown_names.has("des_stilthouse_imapend"), "a new game: the intact stilt house")
	check(n.shown_names.has("trailerparka_grp1") and not n.shown_names.has("trailerparka_grp2"), "a new game: the trailer park before Trevor")
	var us := _units_of(n, ks)
	var ue := _units_of(n, ke)
	check(not us.is_empty() and not ue.is_empty(), "both have units (%d / %d)" % [us.size(), ue.size()])
	check(us.all(func(u): return n.streamer.u_gate[u] == 0) and ue.all(func(u): return n.streamer.u_gate[u] == Streamer.GATE_WARM), "start shown, end warm")
	var host := FakeHost.new()
	MapState.set_ipl("des_stilthouse_imapstart", false, host)
	MapState.set_ipl("des_stilthouse_imapend", true, host)
	n._refresh()
	check(us.all(func(u): return n.streamer.u_gate[u] == Streamer.GATE_WARM) and ue.all(func(u): return n.streamer.u_gate[u] == 0), "after family3's swap: end shown, start warm (same frame)")
	var cols_on := 0
	for si in n.layers[ke]["subs"]:
		if n.streamer.s_gate[int(si)] == 0:
			cols_on += 1
	check(cols_on == (n.layers[ke]["subs"] as Array).size(), "the end's collision on (%d sub-chunks)" % cols_on)
	host.free()
	# the collapse's animated models (composite des_stilthouse: 8 rigged models, posed by phase)
	var c: Dictionary = n.composites.get("des_stilthouse", {})
	var comp := StoryComposite.make("des_stilthouse", c, Vector3(-1020.499, 663.41, 154.747)) if not c.is_empty() else null
	check(comp != null and comp.models.size() == 8, "the stilt house's 8 animated models load (%d)" % (comp.models.size() if comp else 0))
	if comp != null:
		var posed: int = comp.models.reduce(func(s, m): return s + (m["bones"] as Array).size(), 0)
		check(posed > 100, "their bones are posed by the clips' tracks (%d tracks bound)" % posed)
		var sk: Skeleton3D = comp.models[0]["skel"]
		comp.set_phase(0.05)
		var before := []
		for b in sk.get_bone_count():
			before.append(sk.get_bone_pose(b))
		comp.set_phase(0.9)
		var moved := 0
		for b in sk.get_bone_count():
			if not sk.get_bone_pose(b).is_equal_approx(before[b]):
				moved += 1
		check(moved > 10, "bones move over the collapse (%d of %d bones)" % [moved, sk.get_bone_count()])
		var surfaces := 0
		for m in comp.models:
			surfaces += ((m["skel"] as Skeleton3D).get_node("Pieces") as MeshInstance3D).mesh.get_surface_count()
		check(surfaces < 120, "one skinned mesh per model, opaque + cut-out surfaces (%d surfaces: the draws)" % surfaces)
		check(comp.position.distance_to(Vector3(-1020.499, 154.747, -663.41)) < 0.01, "placed at the composite (Godot axes)")
		comp.free()
	_pack_interiors(n)
	n.queue_free()

## Story-state interiors in the pack (10-30): Trevor's trailer's three states, each its layer's interior with rooms,
## entity sets and collision; a new game shows the plain trailer; the trashed one after the swap, the same frame.
func _pack_interiors(n: StoryLayers) -> void:
	var lt := -1
	var lx := -1
	for k in n.layers.size():
		if n.layers[k]["name"] == "trevorstrailer":
			lt = k
		elif n.layers[k]["name"] == "trevorstrailertrash":
			lx = k
	if lt < 0 or (n.layers[lt].get("interiors", []) as Array).is_empty():
		print("skip pack interior checks: %s has no story interiors (built before 10-30)" % StoryLayers.ROOT)
		return
	MapState.forget()
	MapState.reset()
	n._refresh(true)
	var ids := n.shown_interiors.map(func(e): return String(e["id"]))
	check(ids.has("v_trailer#s0") and not ids.has("v_trailertrash#s0") and not ids.has("v_trailertidy#s0"), "pack: a new game shows Trevor's plain trailer, not the trashed one (%d story interiors on)" % ids.size())
	var rooms := 0
	var riid: Dictionary = n.streamer.get("_room_iid")
	for k in riid:
		if String(riid[k]) == "v_trailer#s0":
			rooms += 1
	check(rooms > 0, "pack: the trailer's rooms are units of their own (%d room keys)" % rooms)
	var sets := 0
	for k in n.streamer.es_keys:
		if String(k).begins_with("v_trailer:"):
			sets += 1
	check(sets == 3, "pack: the trailer's 3 entity sets (Michael_Stay, Trevor_Helmet, Trevor_Briefcase) are units (%d)" % sets)
	var cols := 0
	for si in n.layers[lt]["subs"]:
		if n.streamer.s_col[int(si)] != 0:
			cols += 1
	check(cols > 0, "pack: the trailer's layer carries its interior's collision (%d sub-chunks)" % cols)
	var host := FakeHost.new()
	MapState.set_ipl("trevorstrailer", false, host)
	MapState.set_ipl("trevorstrailertrash", true, host)
	n._refresh()
	ids = n.shown_interiors.map(func(e): return String(e["id"]))
	check(ids.has("v_trailertrash#s0") and not ids.has("v_trailer#s0"), "pack: the trashed trailer once its IPL is on (same frame)")
	var ut := _units_of(n, lt)
	var ux := _units_of(n, lx)
	check(ut.all(func(u): return n.streamer.u_gate[u] == Streamer.GATE_WARM) and ux.all(func(u): return n.streamer.u_gate[u] == 0), "pack: the plain trailer warm (loaded, hidden), the trashed one shown")
	host.free()
	MapState.forget()

## Story-state interiors (10-30), synthetic: two states of one trailer (trevorstrailer / trevorstrailertrash) at
## the same place, each an interior of its layer with an entity set.
func _int_entry(id: String, ymap: String) -> Dictionary:
	return {"name": id.get_slice("#", 0), "id": id, "ymap": ymap, "streamed": true, "gta_position": [100.0, 200.0, 30.0],
		"xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 100.0, 30.0, -200.0], "aabb": [[95.0, 30.0, -205.0], [105.0, 33.0, -195.0]],
		"centre": [100.0, 31.5, -200.0], "radius": 32.0, "portal_list": [],
		"rooms": [{"name": "limbo", "limbo": true, "box": [[0, 0, 0], [0, 0, 0]]},
			{"name": "main", "box": [[-5.0, -5.0, 0.0], [5.0, 5.0, 3.0]]}], "entity_sets": [], "lights": []}

func _interiors(tmp: String) -> void:
	var dir := tmp.path_join("story_int")
	DirAccess.make_dir_recursive_absolute(dir)
	var ints := [_int_entry("v_trailer#s0", "trevorstrailer"), _int_entry("v_trailertrash#s0", "trevorstrailertrash")]
	var f := FileAccess.open(dir.path_join("interiors.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "interiors": ints}))
	f.close()
	var stair := "v_trailer:%08x" % Streamer.hash_name("v_26_michael_stay1")
	var strash := "v_trailertrash:%08x" % Streamer.hash_name("v_26_michael_stay3")
	f = FileAccess.open(dir.path_join("story_layers.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "new_game": ["trevorstrailer"], "new_game_sets": [stair], "layers": [
		{"name": "trevorstrailer", "ipls": ["trevorstrailer"], "members": ["trevorstrailer"], "units": [], "subs": [], "interiors": ["v_trailer#s0"]},
		{"name": "trevorstrailertrash", "ipls": ["trevorstrailertrash"], "members": ["trevorstrailertrash"], "units": [], "subs": [], "interiors": ["v_trailertrash#s0"]}],
		"composites": {}}))
	f.close()
	var root0 := StoryLayers.ROOT
	StoryLayers.ROOT = dir
	StoryLayers.forget_script_index()
	MapState.layers_json = dir.path_join("story_layers.json")
	MapState.state_file = tmp.path_join("story_map_int.json")
	DirAccess.remove_absolute(MapState.state_file)
	MapState.forget()
	MapState.reset()
	# a new game's entity sets before any script; a story session starts with none, its boot's calls record them
	check(MapState.shown_sets().get(stair, false) and not MapState.shown_sets().has(strash), "interiors: a new game's entity sets before any script")
	var story := FakeHost.new()
	MapState.set_ipl("trevorstrailer", false, story)
	MapState.set_ipl("trevorstrailertrash", true, story)
	check(MapState.shown_sets().is_empty(), "interiors: a story session starts with no sets on")
	check(MapState.entity_set("V_TRAILERTRASH", "V_26_Michael_Stay3", true) and MapState.shown_sets().get(strash, false), "interiors: the scripts' set call is recorded (names case-blind)")
	MapState._dirty_at = 1
	OS.set_environment("QC_MAP_STATE_PERSIST", "1")
	MapState.tick()
	OS.set_environment("QC_MAP_STATE_PERSIST", "")
	check(bool(MapState.read_story_sets().get(strash, false)), "interiors: the story's sets are written for free roam")
	# free roam: the story's trashed trailer and its set held against the boot's new-game calls
	var fr := FakeHost.new()
	fr.free_roam = true
	MapState.set_ipl("trevorstrailer", true, fr)
	check(MapState.is_ipl_active("trevorstrailertrash") and not MapState.is_ipl_active("trevorstrailer"), "interiors: free roam keeps the trashed trailer")
	check(MapState.entity_set("v_trailertrash", "v_26_michael_stay3", false) == true, "interiors: a held set keeps its state")
	# the island streamer links the story streamer: set calls reach it (also the ones made before the link)
	var main := Streamer.new()
	main.root = tmp   # (no interiors.json: the island's own index stays out of the synthetic checks)
	var st := Streamer.new()
	st.es_keys = PackedStringArray([stair, strash])
	st.root = dir
	main.set_entity_set("v_trailer", "V_26_Michael_Stay1", true)   # before the link
	main.link_story(st)
	check(bool(st.es_active.get(stair, false)), "interiors: a set call before the link is replayed to the story streamer")
	check(main.is_entity_set_active("v_trailer", "v_26_michael_stay1"), "interiors: IS_INTERIOR_ENTITY_SET_ACTIVE answers from the story streamer")
	check(main.set_entity_set("v_trailer", "v_26_michael_stay1", false) and not st.es_active[stair], "interiors: a set call after the link reaches it")
	check(not main.set_entity_set("v_trailer", "no_such_set", true), "interiors: an unknown set is still a gap")
	# the interior queries see the story interiors shown now (StoryLayers._publish_interiors)
	var p := Vector3(100.0, 31.0, -200.0)
	check(main.interior_entry_at(p).is_empty(), "interiors: none shown, none answered")
	main.set_extra_interiors([st.interiors()[1]])
	check(String(main.interior_entry_at(p).get("id", "")) == "v_trailertrash#s0", "interiors: the shown layer's interior answers GET_INTERIOR_AT_COORDS")
	check(String(main.interior_tracked(p).get("id", "")) == "v_trailertrash#s0", "interiors: the tracked room (room lights, occlusion)")
	main.set_extra_interiors([st.interiors()[0]])
	check(String(main.interior_tracked(p).get("id", "")) == "v_trailer#s0", "interiors: a swap re-answers the tracked room at once")
	check(main.pack_interior_names().has("v_trailertrash") and main.pack_interior_names().has("v_trailer"), "interiors: no prototype copy of a story interior (on or off)")
	# StoryLayers' own publication, by layer
	var sl := StoryLayers.new()
	sl.layers = (JSON.parse_string(FileAccess.get_file_as_string(MapState.layers_json)) as Dictionary)["layers"]
	for k in sl.layers.size():
		for m in sl.layers[k]["members"]:
			sl._layer_by_member[m] = k
	sl.streamer = st
	sl.main_streamer = main
	sl._index_interiors()
	sl._publish_interiors(PackedByteArray([0, 1]))
	check(sl.shown_interiors.size() == 1 and String(sl.shown_interiors[0]["id"]) == "v_trailertrash#s0", "interiors: the layer on publishes its interior only")
	sl._publish_interiors(PackedByteArray())
	check(main.extra_interiors.is_empty(), "interiors: off the island (North Yankton), none")
	# StoryLayers applies MapState's sets (held ones included) to its streamer
	sl._apply_sets()
	check(bool(st.es_active.get(strash, false)) and not bool(st.es_active.get(stair, false)), "interiors: the story streamer shows MapState's sets")
	sl.streamer = null
	sl.main_streamer = null
	sl.free()
	# the script host's candidates: the old island's stale trash state left out, the story pack's on one added
	MapState.forget()
	MapState.reset()
	var base := [{"name": "v_trailertrash", "id": "v_trailertrash#0", "ymap": "trevorstrailertrash"}, {"name": "v_michael", "id": "v_michael#0", "ymap": "v_michael_ymap"}]
	var cands := StoryLayers.interior_candidates(base, null)
	var ids := cands.map(func(e): return String(e["id"]))
	check(ids == ["v_michael#0", "v_trailer#s0"], "interiors: script lookups see the new game's trailer, not the stale bake (%s)" % str(ids))
	MapState.hold({"trevorstrailer": false, "trevorstrailertrash": true})
	ids = StoryLayers.interior_candidates(base, null).map(func(e): return String(e["id"]))
	check(ids == ["v_michael#0", "v_trailertrash#s0"], "interiors: and the trashed one once its IPL is on (%s)" % str(ids))
	main.free()
	st.free()
	story.free()
	fr.free()
	StoryLayers.ROOT = root0
	StoryLayers.forget_script_index()
	MapState.layers_json = MapState.LAYERS_JSON
	MapState.forget()

func _units_of(n: StoryLayers, k: int) -> Array:
	var out := []
	for u in n._u_layer.size():
		if n._u_layer[u] == k:
			out.append(u)
	return out
