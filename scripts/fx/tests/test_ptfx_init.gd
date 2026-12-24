extends SceneTree
## PtfxManager from SceneTree._init (headless story harnesses run the script VM there, before the main
## loop exists): of() must return a usable, unparented manager and start() a handle.
## Run: Godot --headless --path . --script res://scripts/fx/tests/test_ptfx_init.gd

func _init() -> void:
	var m := PtfxManager.of(Node.new())
	var ok := m != null
	var h := m.start("cut_armenian1", "cs_ped_foot_dusty", Transform3D.IDENTITY) if ok else 0
	ok = ok and (h != 0 or not PtfxLibrary.exists()) and PtfxManager.of(null) == m
	if ok and h != 0:
		var inst: PtfxInstance = m.instances[h]
		ok = inst.get_child_count() == 0  # outside a tree: handle and clock only, no emitter nodes
	m.stop(h)
	m.remove(h)
	print("[test_ptfx_init] %s (handle %d)" % ["PASS" if ok else "FAIL", h])
	quit(0 if ok else 1)
