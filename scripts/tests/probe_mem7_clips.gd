extends SceneTree
## Memory round 7 (11-02) probe (desktop, game files): Godot's static memory an animation clip holds once loaded
## (text .tres or the binary remap's .qcb.res: the same Animation), per key, and how many keys repeat both neighbours
## (a run of equal values: removable without changing what linear / nearest interpolation gives).
## Run: Godot --headless --path . --script res://scripts/tests/probe_mem7_clips.gd [-- --n=40 --dir=res://gamedata/population/anims]

func _initialize() -> void:
	var n := 40
	var dir := "res://gamedata/population/anims"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--n="):
			n = int(a.substr(4))
		elif a.begins_with("--dir="):
			dir = a.substr(6)
	var paths: Array = []
	for sub in DirAccess.get_directories_at(dir):
		for f in DirAccess.get_files_at(dir.path_join(sub)):
			if f.ends_with(".tres"):
				paths.append(dir.path_join(sub).path_join(f))
		if paths.size() >= n:
			break
	var held: Array = []
	var s0 := OS.get_static_memory_usage()
	var keys := 0
	var tracks := 0
	var length := 0.0
	var runs := 0
	var by_type := {}
	for p: String in paths:
		var a := load(p) as Animation
		if a == null:
			continue
		held.append(a)
		tracks += a.get_track_count()
		length += a.length
		for t in a.get_track_count():
			var k := a.track_get_key_count(t)
			keys += k
			var ty := a.track_get_type(t)
			var e: Array = by_type.get(ty, [0, 0, 0])
			e[0] += 1
			e[1] += k
			for i in range(1, k - 1):
				if a.track_get_key_value(t, i) == a.track_get_key_value(t, i - 1) and a.track_get_key_value(t, i) == a.track_get_key_value(t, i + 1):
					runs += 1
					e[2] += 1
			by_type[ty] = e
	var s1 := OS.get_static_memory_usage()
	print("[probe_mem7_clips] %d clips (%s): %.2f MB static (%.0f KB a clip), %d tracks, %d keys (%.1f B a key), %.0f s of animation; keys equal to both neighbours %d (%.0f %%); by track type [tracks, keys, run keys]: %s" % [
		held.size(), dir, (s1 - s0) / 1048576.0, (s1 - s0) / 1024.0 / maxi(held.size(), 1), tracks, keys,
		float(s1 - s0) / maxi(keys, 1), length, runs, 100.0 * runs / maxi(keys, 1), by_type])
	quit(0)
