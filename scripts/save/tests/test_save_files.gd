extends SceneTree
## SaveGame's files, headless and without game data (synthetic saves):
##
##     Godot --headless --path . --script res://scripts/save/tests/test_save_files.gd
##
## Slots (autosave + 15), the atomic write (no .tmp left, the old file kept as .bak until the new one is in, a save
## interrupted after moving the old file aside still reads from its .bak), format / script mismatches refused with a
## reason, Continue = the newest loadable save, the globals' packing round trip, the registry's runs.

var failures: PackedStringArray = []

func _check(ok: bool, what: String) -> void:
	print("[test_save_files] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		failures.append(what)

func _save(at: int, title: String) -> Dictionary:
	return {"format": SaveGame.FORMAT, "scripts": SaveGame.fingerprint(), "meta": {"saved_at": at, "title": title},
		"globals": {}, "stats": {}, "player": {}}

func _initialize() -> void:
	SaveGame.dir_override = "user://test_save_files"
	for s in SaveGame.slots():
		SaveGame.delete(s)
	_check(SaveGame.slots().size() == 16 and SaveGame.slots()[0] == SaveGame.AUTOSAVE, "autosave + 15 manual slots")
	_check(SaveGame.list().is_empty() and SaveGame.latest() == "", "no saves: nothing to continue")
	# write / read
	_check(SaveGame.write_file("3", _save(1000, "three")) == OK, "slot 3 written")
	_check(SaveGame.read("3").get("meta", {}).get("title", "") == "three", "slot 3 reads back")
	_check(not FileAccess.file_exists(SaveGame.slot_path("3") + ".tmp") and not FileAccess.file_exists(SaveGame.slot_path("3") + ".bak"),
		"no .tmp / .bak left after a write")
	_check(SaveGame.write_file("3", _save(1001, "three again")) == OK and SaveGame.read("3")["meta"]["title"] == "three again",
		"overwriting a slot replaces it")
	# an interrupted write: the old file moved aside (.bak), the new one never moved in
	DirAccess.rename_absolute(SaveGame.slot_path("3"), SaveGame.slot_path("3") + ".bak")
	var f := FileAccess.open(SaveGame.slot_path("3") + ".tmp", FileAccess.WRITE)
	f.store_string("{\"format\": 1, \"meta\"")   # half a file
	f.close()
	_check(SaveGame.read("3").get("meta", {}).get("title", "") == "three again", "an interrupted save still reads from its .bak")
	_check(SaveGame.write_file("3", _save(1002, "three, third")) == OK and SaveGame.read("3")["meta"]["title"] == "three, third"
		and not FileAccess.file_exists(SaveGame.slot_path("3") + ".bak"), "the next write recovers the slot")
	# a corrupt file
	f = FileAccess.open(SaveGame.slot_path("5"), FileAccess.WRITE)
	f.store_string("not json")
	f.close()
	_check(SaveGame.read("5").has("error"), "a corrupt slot is reported, not loaded")
	# format and scripts mismatches
	var old := _save(2000, "old format")
	old["format"] = SaveGame.FORMAT + 1
	SaveGame.write_file("7", old)
	_check(str(SaveGame.read("7").get("error", "")).begins_with("save format"), "another save format is refused (%s)" % SaveGame.read("7").get("error", ""))
	var other := _save(3000, "other scripts")
	other["scripts"] = "0123456789abcdef"
	SaveGame.write_file("8", other)
	var e8 := str(SaveGame.read("8").get("error", ""))
	_check(e8 != "" or SaveGame.fingerprint() == "", "a save made with other story scripts is refused (%s)" % e8)
	# Continue: the newest loadable one (slot 8 and 7 are newer but cannot load)
	SaveGame.write_file(SaveGame.AUTOSAVE, _save(1500, "auto"))
	var l := SaveGame.list()
	_check(l.size() == 5 and int(l[0].get("saved_at", 0)) >= int(l[-1].get("saved_at", 0)), "the slot list, newest first (%d)" % l.size())
	_check(SaveGame.latest() == SaveGame.AUTOSAVE, "Continue = the newest loadable save (autosave, %s)" % SaveGame.latest())
	_check(SaveGame.requested(PackedStringArray(["--continue"])) == SaveGame.AUTOSAVE and SaveGame.requested(PackedStringArray(["--load=3"])) == "3"
		and SaveGame.requested(PackedStringArray(["--scripts"])) == "", "--continue / --load=<slot>")
	# globals packing
	var vals := PackedInt64Array([0, 1, -1, 0x3FD9999A, 0x7FFFFFFFFFFFFFFF, -0x8000000000000000])
	for i in 5000:
		vals.append(i % 7)
	var back := SaveGame._unpack(SaveGame._pack(vals))
	_check(back == vals, "globals pack / unpack round trip (%d slots)" % vals.size())
	# the registry's runs (a 2-slot text label overlapping the next field merges)
	var reg := SaveRegistry.new()
	var gp := func(i: int) -> int: return (YscVm.GLOBALS << YscVm.SHIFT) | (i * 8)
	reg.start_data(gp.call(100), 50, true)
	for i in [100, 101, 102, 110]:
		reg.leaf(gp.call(i), 1, "int", "f%d" % i)
	reg.leaf(gp.call(111), 2, "text_label", "tl")
	reg.leaf(gp.call(105), 1, "int", "x")
	reg.leaf((YscVm.STATICS << YscVm.SHIFT) | 8, 1, "int", "a static")   # not a global: ignored
	reg._open = -1
	_check(str(reg.runs(100)) == str([[100, 3], [105, 1], [110, 3]]), "registered runs %s" % str(reg.runs(100)))
	for s in SaveGame.slots():
		SaveGame.delete(s)
	print("[test_save_files] %s" % ("PASS" if failures.is_empty() else "FAIL: " + "; ".join(failures)))
	quit(0 if failures.is_empty() else 1)
