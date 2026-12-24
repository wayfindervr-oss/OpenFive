extends SceneTree
## Memory round (10-31), synthetic (no game files):
##  * ScriptEntityCull (scripts/script_vm/entity_cull.gd): a script entity let go (SET_*_AS_NO_LONGER_NEEDED) goes once
##    beyond its range and out of view; mission entities, near ones, ones in view, attached ones and the player's car
##    stay;
##  * GtaAudioBank.trim_lru: a stream a player still holds is not evicted (it freed nothing and the next ask decoded a
##    second copy), one nobody holds is;
##  * (missions round 25) ScriptPed.prefetch_textures: a texture whose streamed load failed is absent, not re-requested.
## Run: Godot --headless --path . --script res://scripts/tests/test_memory_round.gd

const EntityCull := preload("res://scripts/script_vm/entity_cull.gd")

var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_memory_round] %s %s" % ["ok  " if ok else "FAIL", what])

## The host methods the cull uses.
class StubHost extends Node:
	var player: Node3D
	var ents := {}
	var states := {}
	var kinds := {}
	var deleted: Array = []
	var player_car := 0
	func player_handle() -> int:
		return 1
	func ped_vehicle(h: int) -> int:
		return player_car if h == 1 else 0
	func entity_handles() -> Array:
		return ents.keys()
	func entity_state(h: int) -> Dictionary:
		return states.get_or_add(h, {})
	func entity(h: int) -> Node3D:
		return ents.get(h)
	func entity_kind(h: int) -> String:
		return kinds.get(h, "")
	func delete_entity(h: int) -> void:
		deleted.append(h)
		(ents[h] as Node).queue_free()
		ents.erase(h)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i(320, 240)
	root.add_child(vp)
	var host := StubHost.new()
	vp.add_child(host)
	var player := Node3D.new()
	vp.add_child(player)
	host.player = player
	var cam := Camera3D.new()
	vp.add_child(cam)
	cam.current = true
	cam.look_at_from_position(Vector3(0, 1.6, 0), Vector3(0, 1.6, -10))   # looking down -Z
	# handle -> [position, kind, mission, attached]
	var cases := {
		10: [Vector3(0, 0, 400), "ped", false, false],       # released, far, behind: goes
		11: [Vector3(0, 0, 400), "ped", true, false],        # mission: stays
		12: [Vector3(0, 0, 50), "ped", false, false],        # released, near: stays
		13: [Vector3(0, 0, -400), "ped", false, false],      # released, far, in view: stays
		14: [Vector3(0, 0, 400), "object", false, true],     # attached: stays
		15: [Vector3(200, 0, 200), "vehicle", false, false], # released car at 283 m behind: goes
		16: [Vector3(0, 0, 200), "vehicle", false, false],   # released car at 200 m: within a car's range, stays
		17: [Vector3(300, 0, 300), "vehicle", false, false], # the player's car: stays
	}
	for h in cases:
		var n := Node3D.new()
		vp.add_child(n)
		n.global_position = cases[h][0]
		host.ents[h] = n
		host.kinds[h] = cases[h][1]
		host.entity_state(h)["mission"] = cases[h][2]
		if cases[h][3]:
			host.entity_state(h)["attached_to"] = 11
	host.player_car = 17
	await process_frame
	var st := {}
	EntityCull.tick(host, 10.0, st)
	host.deleted.sort()
	check(host.deleted == [10, 15], "released entities out of range and view go, the rest stay (deleted %s)" % [host.deleted])
	EntityCull.tick(host, 0.5, st)
	check(host.deleted.size() == 2, "checked every %.0f s, not every frame" % EntityCull.CHECK_S)

	# -- the audio cache keeps a stream a player holds
	var f_held := "test/memory_round_held.wav"
	var f_idle := "test/memory_round_idle.wav"
	if GtaAudioBank._lock == null:
		GtaAudioBank._lock = Mutex.new()   # (--script runs: a class first compiled in the failed autoload pass keeps null statics)
	GtaAudioBank._lock.lock()
	GtaAudioBank._streams[f_held] = AudioStreamWAV.new()
	GtaAudioBank._streams[f_idle] = AudioStreamWAV.new()
	for f in [f_held, f_idle]:
		GtaAudioBank._used[f] = Time.get_ticks_msec() - 100000
		GtaAudioBank._sizes[f] = 1024
	GtaAudioBank._lock.unlock()
	var player_holds: AudioStream = GtaAudioBank._streams[f_held]
	var n_ev := GtaAudioBank.trim_lru(1000, GtaAudioBank.CAP_BYTES)
	check(GtaAudioBank._streams.has(f_held) and GtaAudioBank._streams[f_held] == player_holds, "a stream a player holds stays cached (the same object)")
	check(not GtaAudioBank._streams.has(f_idle) and n_ev >= 1, "an idle stream nobody holds goes (%d evicted)" % n_ev)
	player_holds = null
	GtaAudioBank.trim_lru(1000, GtaAudioBank.CAP_BYTES)
	GtaAudioBank.trim_lru(1000, GtaAudioBank.CAP_BYTES)
	check(GtaAudioBank._streams.has(f_held), "let go by its player, it counts as just used (kept until idle again)")
	GtaAudioBank._lock.lock()
	GtaAudioBank._used[f_held] = Time.get_ticks_msec() - 100000
	GtaAudioBank._lock.unlock()
	GtaAudioBank.trim_lru(1000, GtaAudioBank.CAP_BYTES)
	check(not GtaAudioBank._streams.has(f_held), "then idle, it goes")

	# -- missions round 25: a ped texture whose streamed load failed counts as absent (HAS_MODEL_LOADED turns true);
	# before, it was requested again on every poll, failed again, and the model never loaded (drf1's ig_drfriedlander)
	var bad := "res://test/memory_round_failed_tex.png"
	ClipFeed._done[bad] = null   # (as ClipFeed.pump leaves a request the loader failed)
	var first := ScriptPed.prefetch_textures(PackedStringArray([bad]))
	check(ScriptPed._tex_absent.has(bad), "the failed one is marked absent at once (an imported file that fails to load "
		+ "would otherwise be requested again: ResourceLoader.exists says yes)")
	var again := ScriptPed.prefetch_textures(PackedStringArray([bad]))
	check(first and again and ClipFeed.state(bad) == ClipFeed.NONE and not ClipFeed.pending(bad),
		"a failed texture load counts as absent: in at once, not requested again (in %s / %s)" % [first, again])
	ScriptPed._tex_absent.erase(bad)
	vp.queue_free()
	await process_frame
	print("[test_memory_round] %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	quit(0 if fails == 0 else 1)
