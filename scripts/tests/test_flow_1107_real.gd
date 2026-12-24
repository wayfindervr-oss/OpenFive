extends SceneTree
## The 11-07 fixes on the game's data (skipped without it): the death camera on a real body (player_zero: held where
## it fell, the game's fall clip playing on it and the body falling, the view above it, given back at the respawn);
## the hit indicator's values read from the exported visualsettings (not our defaults).
## Run: Godot --headless --path . --script res://scripts/tests/test_flow_1107_real.gd

const DeathCam := preload("res://scripts/combat/death_camera.gd")
const Overlay := preload("res://scripts/combat/damage_overlay.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

class FakeRig extends Node3D:
	var head: Node3D
	var body = null
	var frozen := false

func _init() -> void:
	_run.call_deferred()

func _head_y(body: VrBody) -> float:
	var sk := body.avatar.skeleton
	var hi := sk.find_bone("SKEL_Head")
	return (sk.global_transform * sk.get_bone_global_pose(hi)).origin.y

func _run() -> void:
	# --- the hit indicator's values
	if FileAccess.file_exists(Overlay.ENV_PATH):
		var ov := Overlay.new()
		root.add_child(ov)
		ov._read_params()
		var differs := 0
		for k in Overlay.DEFAULTS:
			if absf(float(ov.params[k]) - float(Overlay.DEFAULTS[k])) > 1e-4:
				differs += 1
		check(ov.has_meta("read") and differs >= 5, "the hit indicator's values read from visualsettings (%d of %d differ from our defaults)" % [differs, Overlay.DEFAULTS.size()])
		check(float(ov.params["RampUpDuration"]) + float(ov.params["HoldDuration"]) + float(ov.params["RampDownDuration"]) < 2000.0
			and float(ov.params["SpriteLength"]) > 0.0 and float(ov.params["SpriteLength"]) <= 1.0, "and they are sane (a short flash, a sprite within the screen)")
		ov.queue_free()
	else:
		print("skip  the hit indicator's values (no gamedata/env)")
	# --- the death camera on a real body
	if not FileAccess.file_exists("res://gamedata/chars/player_zero/ped.json"):
		print("skip  the death camera on a body (no gamedata/chars)")
	else:
		var rig := FakeRig.new()
		rig.head = Node3D.new()
		rig.add_child(rig.head)
		root.add_child(rig)
		rig.head.position = Vector3(0, 1.65, 0)
		var body := VrBody.new()
		rig.add_child(body)
		rig.body = body
		if not body.setup("player_zero", rig.head, rig.head, rig.head):
			check(false, "player_zero's body loads")
		else:
			for i in 3:
				await process_frame
			# the fall's dictionaries in (warmed as the game warms them at the first kill)
			var t0 := Time.get_ticks_msec()
			while not (CombatClips.ready("dam_ko@shot") or CombatClips.ready("dam_ko")) and Time.get_ticks_msec() - t0 < 15000:
				await process_frame
			var y0 := _head_y(body)
			var at := body.global_position
			var cam := DeathCam.new()
			cam.player = rig
			cam.start("wasted")
			cam._at_black()
			check(body.death_hold and body.top_level, "the body held where it stood (top level, off the head)")
			check(cam._anim != null and cam._anim.is_playing(), "the game's fall clip plays on it (%s)" % (cam._anim.current_animation if cam._anim != null else "none"))
			for i in 90:
				await process_frame
			var t1 := Time.get_ticks_msec()
			while Time.get_ticks_msec() - t1 < 1500:
				await process_frame
			var y1 := _head_y(body)
			check(y1 < y0 - 0.5, "the body falls (its head %.2f -> %.2f m)" % [y0, y1])
			check(body.global_position.distance_to(at) < 0.01, "the body stays where it fell while the view moves")
			check(rig.head.global_position.y > y0 + 2.0, "the view over it (%.2f m up)" % rig.head.global_position.y)
			cam.stop()
			DeathCam.release_control()
			await process_frame
			check(not body.death_hold and not body.top_level and not rig.frozen, "the respawn: the body the player's again")
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
