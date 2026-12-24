extends SceneTree
## Perf round 72 on High (12) (converter/FORMATS.md "Perf round 72 on High (12)"):
##  (1) Landed loads in play wait for the next regular streamer update (QC_STREAM_LANDED_WAIT=0: they bring it forward):
##      Streamer._update_due with _landed set is false before update_interval and true at it; _dirty still brings it
##      forward; behind a loading screen a landed load still sets _dirty.
##  (2) At speed the predicted pass runs on every other update (QC_STREAM_PREDICT_EVERY=1: every update): the predicted
##      points still come in turn; below 12 m/s every update.
##  (3) The native tree pass wants warm-gated units (story layers' GATE_WARM) as the GDScript pass does: with the story
##      pack, at the stilt house, the GDScript and native passes from the same state leave the same wants, open cells,
##      variants and used stamps (Streamer._tree_dual), and the warm end layer's units are wanted. Needs the AVM1
##      library and gamedata/quest_story (skips without).
##  (4) A ped made from its template's PackedScene (AmbientPed.clone_of; QC_PED_PACKED=0: duplicate()) has the same
##      nodes (class, name, order, owner-relative path) and the same stored properties as duplicate() made, for an
##      ambient ped outfit (its LODs and merged surfaces) and a hand prop. Needs gamedata/population (skips without).
##      (1) to (4) run from test_perf72_high12_parts.gd, loaded at run time (their scripts need the Game autoload).
##  (5) ViewportPool hands out the viewports made ahead, then makes them as before.
## Run: Godot --headless --path . --script res://scripts/tests/test_perf72_high12.gd

const ViewportPool := preload("res://scripts/core/viewport_pool.gd")

var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_perf72_high12] %s %s" % ["ok  " if ok else "FAIL", what])

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	var part: RefCounted = load("res://scripts/tests/test_perf72_high12_parts.gd").new(self)
	part.landed()
	part.predict()
	part.warm_native()
	part.ped_clone()
	_viewport_pool()
	var src := FileAccess.get_file_as_string("res://scripts/world/streamer.gd")
	check(src.contains("OS.get_environment(\"QC_STREAM_LANDED_WAIT\") != \"0\""), "QC_STREAM_LANDED_WAIT=0 switches item 1 off")
	check(src.contains("QC_STREAM_PREDICT_EVERY"), "QC_STREAM_PREDICT_EVERY=1 switches item 2 off")
	check(src.contains("OS.get_environment(\"QC_NATIVE_WARM\") != \"0\"") and FileAccess.get_file_as_string("res://scripts/ui/as/native/src/streamer_tree.cpp").contains("warm_wants"), "QC_NATIVE_WARM=0 switches the native warm wants off")
	check(FileAccess.get_file_as_string("res://scripts/world/quest_world.gd").contains("OS.get_environment(\"QC_STORY_WAIT\") != \"0\""), "QC_STORY_WAIT=0 switches the loading screen's wait for the story streamer off")
	check(FileAccess.get_file_as_string("res://scripts/population/ambient_ped.gd").contains("OS.get_environment(\"QC_PED_PACKED\") != \"0\""), "QC_PED_PACKED=0 switches the ped clone off")
	check(FileAccess.get_file_as_string("res://scripts/core/viewport_pool.gd").contains("OS.get_environment(\"QC_VP_POOL\") != \"0\""), "QC_VP_POOL=0 switches the viewport pool off")
	print("[test_perf72_high12] %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _viewport_pool() -> void:
	ViewportPool.clear()
	ViewportPool.fill(3)
	check(ViewportPool.size() == 3, "fill makes the viewports ahead")
	var t0 := ViewportPool.taken
	var m0 := ViewportPool.made_late
	var got := []
	for i in 4:
		got.append(ViewportPool.take())
	check(ViewportPool.taken - t0 == 3 and ViewportPool.made_late - m0 == 1, "three from the pool, then made as before")
	check(got.all(func(v): return v is SubViewport and not v.is_inside_tree() and v.size == Vector2i(512, 512)), "fresh SubViewports")
	for v in got:
		v.free()
	ViewportPool.clear()
