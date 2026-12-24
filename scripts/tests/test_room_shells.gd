extends SceneTree
## Release 0.1 (12-23): from inside an interior the sub-chunks holding its units take their HD variant by the pack's
## own distances, not shortened by the preset's hd_scale (streamer._room_sub_boxes): the shell is in those variants.
## Synthetic, laid out as the prologue's bank: the sub-chunk's position box is a point 75 m from the room; another
## sub-chunk there holds no interior. QC_OLD_ROOM_SHELLS=1: as before.
## Run: Godot --headless --path . --script res://scripts/tests/test_room_shells.gd
const Streamer := preload("res://scripts/world/streamer.gd")
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _vi(s, si: int, cam: Vector3) -> int:
	return s._variant_for(si, Streamer._dist(cam, s.s_lbox, si))

func _init() -> void:
	# (a --script run does not evaluate the static initialisers: set here, as test_room_cells does)
	Streamer.OLD_ROOM_SHELLS = OS.get_environment("QC_OLD_ROOM_SHELLS") == "1"
	var s = Streamer.new()
	s.variants = [0.0, 20.0, 60.0, 90.0, 100.0, 120.0, 150.0, 250.0]
	s.hd_scale = 0.3
	s.es_keys = PackedStringArray(["@bank#0:1", "@bank#0:2", "tree"])
	s._room_iid = {"@bank#0:1": "bank#0", "@bank#0:2": "bank#0"}
	s.s_es_off = PackedInt32Array([0, 2, 3])
	s.s_es_k = PackedInt32Array([0, 1, 2])
	var far := PackedFloat32Array([75, 0, 0, 75, 0, 0, 75, 0, 0, 75, 0, 0])
	s.s_aabb = PackedFloat32Array([-20, 0, -20, 75, 9, 20, -20, 0, -20, 75, 9, 20])
	s.s_pbox = far.duplicate()
	s.s_lbox = far.duplicate()
	var cam := Vector3(0, 0, 0)
	s._room_sub_boxes(cam)
	check(s.s_lbox == far and _vi(s, 0, cam) == 7, "no room on: the pack's box, the 250 m variant (no walls)")
	s._rooms_on = {"@bank#0:2": true}
	s._room_sub_boxes(cam)
	if Streamer.OLD_ROOM_SHELLS:
		check(s.s_lbox == far, "QC_OLD_ROOM_SHELLS=1: the pack's box")
	else:
		check(_vi(s, 0, cam) == 2, "in the room: the variant of its real 75 m (60 m)")
		check(_vi(s, 1, cam) == 7, "the sub-chunk without the interior: as before")
		s._room_sub_boxes(Vector3(60, 0, 0))
		check(_vi(s, 0, Vector3(60, 0, 0)) == 0, "15 m from the box: the nearest variant (the move is from the pack's box, not added up)")
		s.hd_scale = 1.0
		s._room_sub_boxes(cam)
		check(s.s_lbox == far, "hd_scale 1: the pack's box")
		s.hd_scale = 0.3
		s._room_sub_boxes(cam)
		# the shell in a sub-chunk of its own, named by interiors.json
		s._interiors = [{"id": "bank#0", "shell_subs": [0, 1, 99]}, {"id": "shop#0", "shell_subs": [1]}]
		s._iid_subs_n = -1
		s._room_sub_boxes(cam)
		check(_vi(s, 1, cam) == 2 and s.room_subs_full == 2, "shell_subs: the sub-chunk with only the shell too (an unknown one is passed over)")
	s._rooms_on = {}
	s._room_sub_boxes(cam)
	check(s.s_lbox == far and s._sbox_base.is_empty(), "outside again: the pack's boxes, to the bit")
	check(s.s_pbox == far, "the pack's position boxes were never written")
	s.free()
	print("test_room_shells: ", "PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(1 if fails > 0 else 0)
