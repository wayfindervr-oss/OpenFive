extends SceneTree
## Headless check: quest_world.delta_older_than_base (full rebuild 10-25): a delta / collision pack older than the
## base pack (left from the previous base) is not mounted; a newer one is.
## Run: Godot --headless --path . --script res://scripts/tests/test_delta_age.gd

const QW := preload("res://scripts/world/quest_world.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _write(p: String) -> void:
	var f := FileAccess.open(p, FileAccess.WRITE)
	f.store_string("x")
	f.close()

func _initialize() -> void:
	var old_delta := "user://test_delta_age_old.pck"
	var base := "user://test_delta_age_base.pck"
	var new_delta := "user://test_delta_age_new.pck"
	_write(old_delta)
	await create_timer(1.2).timeout
	_write(base)
	await create_timer(1.2).timeout
	_write(new_delta)
	check(QW.delta_older_than_base(old_delta, base), "a delta from before the base is refused")
	check(not QW.delta_older_than_base(new_delta, base), "a delta pushed after the base is mounted")
	check(not QW.delta_older_than_base("user://test_delta_age_missing.pck", base), "a missing file is not judged")
	for p in [old_delta, base, new_delta]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(p))
	print("test_delta_age: %d failures" % fails)
	quit(1 if fails > 0 else 0)
