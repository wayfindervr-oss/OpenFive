extends RefCounted
## Shared by test_streamer_slices_1116.gd and bench_streamer_slices.gd: one streamer update's two tree passes (the
## view's, as _update_inner runs it, then _update_b's look-ahead) in a chosen mode, the state they leave, and a
## snapshot / restore of that state so the modes can be run from the same start.
##   mode "fast": StreamerTree.tree_pass_fast (the default); "old": QC_OLD_TREE_PASS (StreamerTree.tree_pass, the
##   look-ahead's state copied and restored in GDScript); "gd": the GDScript pass (QC_NATIVE_STREAMER=0).

## (streamer.gd is loaded at run time: it needs the Game autoload, which a --script entry's preloads come before)
static func streamer_script() -> GDScript:
	return load("res://scripts/world/streamer.gd")

static func snapshot(s) -> Dictionary:
	return {"st": s._st.duplicate(true), "want": s._want_list.duplicate(), "open": s._open.duplicate(),
		"wait": s._open_wait.duplicate(), "vi": s._sub_vi.duplicate(), "stalls": s.open_stalls.duplicate(),
		"skip": s._pred_skip, "slot": s._pred_slot, "skipped": s.pred_skipped_n}

static func restore(s, snap: Dictionary) -> void:
	s._st = (snap["st"] as Dictionary).duplicate(true)
	s._want_list = (snap["want"] as Dictionary).duplicate()
	s._open = (snap["open"] as Dictionary).duplicate()
	s._open_wait = (snap["wait"] as Dictionary).duplicate()
	s._sub_vi = (snap["vi"] as Dictionary).duplicate()
	s.open_stalls = (snap["stalls"] as Array).duplicate()
	s._pred_skip = snap["skip"]
	s._pred_slot = snap["slot"]
	s.pred_skipped_n = snap["skipped"]

## Runs one update's passes in `mode`; returns [view pass us, look-ahead pass us, shown list].
## `pre`: [unit, distance] wants made before the view's pass (as the rooms' and timed layers' updates may).
static func update(s, mode: String, cam: Vector3, pre: Array = []) -> Array:
	var tree_saved = s._tree
	var Streamer := streamer_script()
	var old_saved: bool = Streamer.old_tree_pass
	if mode == "gd":
		s._tree = null
	Streamer.old_tree_pass = mode == "old"
	s._want_list.clear()
	for p in pre:
		s._want(int(p[0]), float(p[1]))
	var out := []
	var t0 := Time.get_ticks_usec()
	s._tree_pass(cam, out)
	var t1 := Time.get_ticks_usec()
	s._slice_now = true   # (_update_b stops after the look-ahead pass: collision, requests and unloads are not run)
	s._update_b(cam)
	var t2 := Time.get_ticks_usec()
	s._slice_now = false
	s._b2_pending = false
	s._tree = tree_saved
	Streamer.old_tree_pass = old_saved
	return [t1 - t0, t2 - t1, out]

## Everything the passes leave, in order (dictionary keys in their order, with their values).
static func result(s, out: Array) -> Array:
	var used_k := []
	var used_v := []
	for u in s._st:
		used_k.append(u)
		used_v.append(s._st[u].get("used"))
	return [out.duplicate(), s._want_list.keys(), s._want_list.values(), s._open.keys(), s._open_wait.keys(),
		s._open_wait.values(), s._sub_vi.keys(), s._sub_vi.values(), s.open_stalls.duplicate(), used_k, used_v,
		s._pred_skip, s._pred_slot]

const NAMES := ["shown", "want keys", "want values", "open", "waiting", "waiting since", "variant keys", "variants",
	"stalls", "st keys", "used", "skip", "slot"]

## "" when equal, else the first part that differs.
static func diff(a: Array, b: Array) -> String:
	for i in a.size():
		if typeof(a[i]) != typeof(b[i]) or a[i] != b[i]:
			return NAMES[i]
		if a[i] is Array:
			for k in (a[i] as Array).size():
				if typeof(a[i][k]) != typeof(b[i][k]):
					return NAMES[i] + " (types)"
	return ""

## The made-up loader: a wanted unit not loaded starts loading; a loading one is ready `delay` s after its first want
## (or failed, every 37th); one nothing wants goes `keep` s after it was last used.
static func load_step(s, born: Dictionary, t: float, delay: float, keep: float) -> void:
	var Streamer := streamer_script()
	for u in s._want_list:
		if not s._st.has(u):
			s._st[u] = {"state": Streamer.LOADING, "node": null, "used": t}
			born[u] = t
	for u in s._st.keys():
		var st: Dictionary = s._st[u]
		if st["state"] == Streamer.LOADING and t - float(born.get(u, t)) >= delay:
			st["state"] = Streamer.FAILED if int(u) % 37 == 0 else Streamer.READY
		elif not s._want_list.has(u) and t - float(st["used"]) > keep:
			s._st.erase(u)
			born.erase(u)
