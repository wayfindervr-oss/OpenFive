class_name DeathFlow
extends Node
## WASTED and BUSTED (combat round 2, checkpoint 3): the story's death / arrest flow as respawn_controller.ysc runs
## it (converter/respawn_data.py -> gamedata/weapons/respawn.json; FORMATS "WASTED and BUSTED").
##   0 ms      the character's DeathFail<Name>In anim postfx, the DEATH_SCENE / BUSTED_SCENE audio scene, the sound set's
##             ScreenFlash, then its Bed (once the OFFMISSION_WASTED bank is in, at most 300 ms on)
##   400 ms    (TIMERA > 2000 x 0.2) DeathFailOut, the time scale to 0.2, the shard: MP_BIG_MESSAGE_FREEMODE's
##             SHOW_SHARD_WASTED_MP_MESSAGE with RESPAWN_W ("~r~WASTED~s~") / RESPAWN_B ("~b~BUSTED~s~") and TextHit
##   +300 ms   (TIMERB > 4000 x 0.075) the screen fades out over 2500 ms
##   then      the player stands at the nearest respawn site of the kind (hospital: wasted, police station: busted),
##             where the site's exit clip ends (respawn_point: outside the doors), facing its heading; health
##             restored, wanted cleared, time scale 1, fade in
##   respawn   Respawn<Name> anim postfx and RESPAWN_SOUNDSET's Whoosh as the respawn scene starts (the game's camera
##             swoops down onto the site under it: combat2_wasted_08, sepia, 4 s), Hit as it lands (INFERRED: after the
##             1 s fade in)
## Timers run on game time (the script's TIMERA / TIMERB), the fades and the anim postfx on real time (INFERRED).
## The anim postfx come from the player's animpostfx.ymt and timecycle modifiers (DeathPostFx; the look of the parts
## the game's colour chain does not document is MEASURED on the references). Desktop: a screen-space pass (grade,
## vignette, grain, edge blur, bloom, lens). VR: a head-locked sphere grading the eye's frame (grade, vignette, grain;
## no blur, bloom or lens distortion: forced, the Quest's budget), with the HUD panels drawn over it as the game draws
## its HUD over the postfx. The fade in after the respawn (1 s) is INFERRED; the death camera (third person, rising
## over the body), the site's exit animation and camera (RESPAWN@HOSPITAL@<site>, <site>_CAM) and the respawn swoop
## are not played (VR-forced: the view stays the player's own head).
## Busted (INFERRED rule: the game's arrest decision is code): one star, the player holding no firearm, an officer
## within ARREST_M who sees the player for ARREST_S.
## One shard (12-01, "wasted displayed twice"): the game's own respawn_controller.ysc also runs on our script VM at the
## death and requests / draws MP_BIG_MESSAGE_FREEMODE's WASTED / BUSTED on the script screen (VR: its composition
## layer), over this flow's shard on the weapon HUD stage. The flow owns the shard: the script's copy of that movie is
## held off the screen (GfxScriptBridge.hold_movie) from the death until SCRIPT_HOLD_AFTER_S after the respawn's fade
## in. QC_OLD_WASTED=1: not held (both copies, as before).

signal respawned(kind: String, site: Dictionary)

const PATH := "res://gamedata/weapons/respawn.json"
## (preloaded, not by class name: usable before an import has listed the class)
const DeathCam := preload("res://scripts/combat/death_camera.gd")
const ARREST_M := 2.5
const ARREST_S := 2.0
const FADE_IN_S := 1.0

static var _doc: Dictionary = {}
var weapons: Node        ## PlayerWeapons
var player: Node3D
var active := ""         ## "", "wasted", "busted"
var _t := 0.0            ## game-time ms since the start
var _stage := 0
var _fade := 0.0
var _fade_from := 0.0
var _fade_to := 0.0
var _fade_t0 := 0
var _fade_ms := 0.0
var _arrest_t := 0.0
var _shard: GfxPlayer
var _overlay: CanvasLayer
var _desat: ColorRect
var _black: ColorRect
var _vr_fade: MeshInstance3D
var postfx: DeathPostFx
var _grade: MeshInstance3D       ## VR: the head-locked grading sphere
var _grade_warm := 0             ## VR: frames left of the start-up draw (its pipeline compiled under the loading)
var _panels: Dictionary = {}     ## VR: GfxPanel3D quad material -> its render priority before the flow raised it
var _hit_at := -1                ## real ms of the respawn's Hit (RESPAWN_SOUNDSET)
## the 11-07 death camera: control off, the view over the falling body (DeathCamera; QC_OLD_DEATH=1: off)
var camera = DeathCam.new()
## the shard's shows (this flow's SHOW_SHARD_WASTED_MP_MESSAGE calls; logged, tests)
var shard_shows := 0
const SCRIPT_HOLD_AFTER_S := 5.0
var _script_hold := ""           ## the script movie held off the screen ("" none)
var _script_hold_until := -1     ## real ms it is let go (-1: held until the respawn fades in)

static func old_wasted() -> bool:
	return OS.get_environment("QC_OLD_WASTED") == "1"

## The script's copy of the shard movie held off the screen (on) or let go.
func _hold_script_shard(on: bool) -> void:
	if on:
		if old_wasted():
			return
		_script_hold = str(_flow().get("movie", "MP_BIG_MESSAGE_FREEMODE"))
		_script_hold_until = -1
		GfxScriptBridge.hold_movie(_script_hold, true)
	elif _script_hold != "":
		GfxScriptBridge.hold_movie(_script_hold, false)
		_script_hold = ""
		_script_hold_until = -1

func _exit_tree() -> void:
	_hold_script_shard(false)
	GfxPanel3D.set_fade(&"death", 0.0)

static func data() -> Dictionary:
	if _doc.is_empty() and FileAccess.file_exists(PATH):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
		if d is Dictionary:
			_doc = d
	return _doc

static func exists() -> bool:
	return FileAccess.file_exists(PATH)

## The nearest site of a kind ("hospital" / "police") to a Godot position, or {}.
static func nearest_site(kind: String, p: Vector3) -> Dictionary:
	var best: Dictionary = {}
	var bd := INF
	for s in data().get("sites", []):
		if str(s.get("kind", "")) != kind:
			continue
		var q: Array = s["pos"]
		var d := Vector2(float(q[0]) - p.x, float(q[1]) + p.z).length()
		if d < bd:
			bd = d
			best = s
	return best

func _ready() -> void:
	_overlay = CanvasLayer.new()
	_overlay.layer = 90
	add_child(_overlay)
	# the desaturation reads the screen below it: under the HUD layers (the weapon HUD is 40), over the world
	var desat_layer := CanvasLayer.new()
	desat_layer.layer = 1
	add_child(desat_layer)
	_desat = ColorRect.new()
	_desat.set_anchors_preset(Control.PRESET_FULL_RECT)
	_desat.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sh := Shader.new()
	sh.code = DESKTOP_SHADER
	var m := ShaderMaterial.new()
	m.shader = sh
	_desat.material = m
	_desat.visible = false
	desat_layer.add_child(_desat)
	postfx = DeathPostFx.new(data().get("postfx", {}))
	if _xr() and not postfx.effects.is_empty():
		_grade_warm = 10
	_black = ColorRect.new()
	_black.set_anchors_preset(Control.PRESET_FULL_RECT)
	_black.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_black.color = Color(0, 0, 0, 0)
	_overlay.add_child(_black)

## The player died (PlayerHealth.died).
func wasted() -> void:
	_start("wasted")

func busted() -> void:
	_start("busted")

func _flow() -> Dictionary:
	return data().get("flow", {})

func _start(kind: String) -> void:
	if active != "":
		return
	active = kind
	_t = 0.0
	_stage = 0
	_hold_script_shard(true)
	camera.player = player
	camera.start(kind)
	var f := _flow()
	var k: Dictionary = f.get(kind, {})
	_sound(str(k.get("sounds", "")), "ScreenFlash")
	postfx.stop_all()
	postfx.play(_char_fx(str(f.get("postfx_in", "DeathFail{char}In"))), Time.get_ticks_msec())
	_raise_panels(true)
	print("[death] %s" % kind)

func _process(delta: float) -> void:
	if camera.active():
		camera.tick()
	_update_fade()
	_update_postfx()
	_settle(delta)
	_fade_in_when_loaded(delta)
	if _hit_at >= 0 and Time.get_ticks_msec() >= _hit_at:
		_hit_at = -1
		_sound(str(_flow().get("respawn_sounds", "")), "Hit")
	if _script_hold_until >= 0 and active == "" and Time.get_ticks_msec() >= _script_hold_until:
		_hold_script_shard(false)
	if active == "":
		_check_arrest(delta)
		return
	_t += delta * 1000.0
	var f := _flow()
	var k: Dictionary = f.get(active, {})
	match _stage:
		0:
			if _t >= 300.0:
				_sound(str(k.get("sounds", "")), "Bed")
				_stage = 1
		1:
			if _t >= float(f.get("out_after_ms", 400.0)):
				Engine.time_scale = float(f.get("time_scale", 0.2))
				postfx.stop_all()
				postfx.play(str(f.get("postfx_out", "DeathFailOut")), Time.get_ticks_msec())
				_show_shard(str(k.get("label", "")))
				_sound(str(k.get("sounds", "")), "TextHit")
				_t = 0.0
				_stage = 2
		2:
			if _t >= float(f.get("fade_after_ms", 300.0)):
				_fade_to_black(1.0, float(f.get("fade_ms", 2500.0)))
				_stage = 3
		3:
			if _fade_ms <= 0.0 and _fade >= 1.0:
				_respawn()

func _respawn() -> void:
	var kind := active
	camera.stop()   # (behind the black: the body back under the head, the rig free before the travel)
	var site := nearest_site("hospital" if kind == "wasted" else "police", player.global_position if player else Vector3.ZERO)
	Engine.time_scale = 1.0
	_hide_shard()
	postfx.stop_all()
	if weapons != null:
		var h: Variant = weapons.get("health")
		if h != null:
			h.set("health", PlayerHealth.MAX)
			h.set("armour", 0.0)
		var w: Variant = weapons.get("wanted")
		if w != null:
			w.call("set_level", 0)
	# dead at the wheel: out of the vehicle first (the driver would keep the rig in its seat, held by the car)
	var drv := get_tree().root.find_child("VehicleDriver", true, false)
	if drv != null and drv.get("current") != null and drv.has_method("exit_vehicle"):
		drv.call("exit_vehicle", true)
	if not site.is_empty() and player != null:
		_place(site)
	active = ""
	_stage = 0
	# stability round 19 (the 10-24 headset session: the world seen streaming in after a respawn): the screen stays
	# black until the Quest world reports the place resident (its fast travel's `loaded`, the rig no longer held),
	# as the game keeps its fade until the respawn scene is loaded; then the fade in, the postfx and the whoosh
	_in_kind = kind
	_in_site = site
	_in_wait = RESPAWN_WAIT_S
	respawned.emit(kind, site)
	print("[death] respawned (%s) at %s" % [kind, site.get("name", "?")])

## The respawn's fade in, once the world is in (or after RESPAWN_WAIT_S at the most).
const RESPAWN_WAIT_S := 60.0
var _in_wait := 0.0
var _in_kind := ""
var _in_site: Dictionary = {}

func _fade_in_when_loaded(delta: float) -> void:
	if _in_wait <= 0.0:
		return
	_in_wait -= delta
	var world := get_tree().root.find_child("QuestWorld", true, false)
	if _in_wait > 0.0 and world != null and "loaded" in world:
		if not bool(world.get("loaded")) or (world.has_method("holding") and bool(world.call("holding"))):
			return
	if _in_wait <= 0.0:
		push_warning("[death] the world did not report the respawn point loaded in %.0f s: fading in anyway" % RESPAWN_WAIT_S)
	_in_wait = 0.0
	DeathCam.release_control()   # (the player's again as the respawn fades in)
	_fade_to_black(0.0, FADE_IN_S * 1000.0)
	# the respawn scene's postfx and its whoosh; Hit as it lands
	postfx.play(_char_fx(str(_flow().get("respawn_postfx", "Respawn{char}"))), Time.get_ticks_msec())
	_sound(str(_flow().get("respawn_sounds", "")), "Whoosh")
	_hit_at = Time.get_ticks_msec() + int(FADE_IN_S * 1000.0)
	if _script_hold != "":
		_script_hold_until = Time.get_ticks_msec() + int(SCRIPT_HOLD_AFTER_S * 1000.0)
	print("[death] fade in (%s at %s): the world is in" % [_in_kind, _in_site.get("name", "?")])

## Where the player stands after the respawn (GTA x, y, feet z, heading): the end of the site's exit clip (respawn.json
## "exit", converter respawn_data.site_exits: the game plays RESPAWN@<kind>@<site> from the scene origin, walking the
## player out of the hospital doors or down the station steps; the clip is third person and not played here, VR-forced),
## else the scene origin (an older weapons pack: the 10-20 playtest's respawn inside the Sandy Shores hospital's door
## area, walled in by its planters).
static func respawn_point(site: Dictionary) -> Array:
	if site.has("exit") and (site["exit"] as Array).size() >= 4:
		return site["exit"]
	var q: Array = site.get("pos", [0, 0, 0])
	return [float(q[0]), float(q[1]), float(q[2]), float((site.get("rot", [0, 0, 0]) as Array)[2])]

## The respawn point moved out of any interior's rooms (Streamer.interior_entry_at): along the exit's heading in
## OUT_STEP_M steps, up to OUT_MAX_M (the station's clip can end in its doorway, inside the lobby's room box; the player
## is always given back outside, as the game's camera cut does). `streamer` null: unchanged.
const OUT_STEP_M := 0.25
const OUT_MAX_M := 4.0

static func outside_point(streamer: Object, q: Array) -> Array:
	if streamer == null or not streamer.has_method("interior_entry_at"):
		return q
	var p := Vector3(float(q[0]), float(q[2]), -float(q[1]))
	var dir := Basis(Vector3.UP, deg_to_rad(float(q[3]))) * Vector3.FORWARD
	var d := 0.0
	while d <= OUT_MAX_M:
		var at := p + dir * d
		if (streamer.call("interior_entry_at", at + Vector3.UP * 1.0) as Dictionary).is_empty():
			return [at.x, -at.z, float(q[2]), float(q[3])]
		d += OUT_STEP_M
	return q

## After a respawn: once the place has streamed in, a respawn point with no floor under it in the pack (the hospitals'
## forecourts and floors are not all there: the floor guard held the rig over the void and sent it back every tick)
## moves to the world's nearest standable spot (QuestWorld._safe_spot, out to 40 m) through its fast travel.
const SETTLE_S := 20.0
var _settle_left := 0.0

func _settle(delta: float) -> void:
	if _settle_left <= 0.0 or player == null:
		return
	_settle_left -= delta
	var world := get_tree().root.find_child("QuestWorld", true, false)
	if world == null or not world.has_method("ground_y") or not bool(world.get("loaded")):
		return
	if world.has_method("holding") and bool(world.call("holding")):
		return
	_settle_left = 0.0
	var at := player.global_position
	if safe_enabled():
		var bad := respawn_trouble(world, at, _view_point())
		if bad == "":
			return
		var off := _view_point() - at
		off.y = 0.0
		var want := _placed_view if _placed_view != Vector3.INF else at + off
		var fix := safe_respawn(world, want, off)
		if fix == Vector3.INF:
			push_warning("[death] the respawn %s (%s): no safe spot near the site's point %s" % [at, bad, want])
			return
		print("[death] the respawn %s (%s): moved to %s (%.1f m from the site's point)" % [at, bad, fix, Vector2(fix.x - want.x, fix.z - want.z).length()])
		world.call("teleport_to", fix, rad_to_deg(player.rotation.y))
		return
	if not is_nan(float(world.call("ground_y", at))):
		return
	var spot: Vector3 = world.call("_safe_spot", at) if world.has_method("_safe_spot") else Vector3.INF
	if spot == Vector3.INF or not world.has_method("teleport_to"):
		push_warning("[death] no floor at the respawn point %s and no standable spot near it" % at)
		return
	print("[death] no floor at the respawn point %s: the nearest standable spot %s" % [at, spot])
	world.call("teleport_to", spot, rad_to_deg(player.rotation.y))

## The player to the site: through the Quest world's fast travel when there is one (it streams the place in, and
## stands the rig on the floor there).
func _place(site: Dictionary) -> void:
	_settle_left = SETTLE_S
	var world := get_tree().root.find_child("QuestWorld", true, false)
	var q: Array = outside_point(world.get("streamer") if world != null else null, respawn_point(site))
	var heading := float(q[3])
	# the view (the tracked head), not the rig's origin, over the site's point: the head's room-scale offset from the rig
	# carried into the site's heading (as VehicleDriver's exit; the 11-07 evening playtest's respawn inside a hospital wall)
	var gp := Vector3(float(q[0]), float(q[2]), -float(q[1]))
	_placed_view = gp
	var off := Basis(Vector3.UP, deg_to_rad(heading)) * _head_local() if safe_enabled() else Vector3.ZERO
	gp -= off
	if world != null and world.has_method("teleport") and "streamer" in world:
		var lm := {"name": "qc_respawn", "pos": [gp.x, gp.y, gp.z], "yaw": heading}
		var lms: Array = world.streamer.man.get("landmarks", [])
		for i in range(lms.size() - 1, -1, -1):
			if lms[i].get("name", "") == "qc_respawn":
				lms.remove_at(i)
		lms.append(lm)
		world.streamer.man["landmarks"] = lms
		world.teleport("qc_respawn")
	else:
		player.global_position = gp
		player.rotation.y = deg_to_rad(heading)

# -- the respawn's safety net (11-07 evening) -------------------------------------------------------------------------
## The 11-07 evening playtest (build 14c8ab81): "I respawned inside the void space of a hospital wall after getting
## wasted and couldn't get out". Once the place is in, the respawn is checked: the rig's capsule on walkable ground
## (QuestWorld._standable: a floor, head room, the capsule free), out of every interior's rooms, and the view (the
## tracked head) on the capsule's side of every wall with a floor under it. When any fails, the player is moved to the
## nearest spot that passes: the game's own ped paths (the population's walk nodes: its sidewalks and paths, from the
## tiles round the site) nearest the site's point first, then rings of 2 m round it out to SAFE_SEARCH_M.
## QC_OLD_RESPAWN_SAFE=1: the rig's origin at the site's point and only the no-floor check (before).
const SAFE_SEARCH_M := 40.0
const VIEW_Y := 1.5
var _placed_view := Vector3.INF

static func safe_enabled() -> bool:
	return OS.get_environment("QC_OLD_RESPAWN_SAFE") != "1"

## The head's offset from the rig in the rig's own frame, level (zero without a head).
func _head_local() -> Vector3:
	var h: Node3D = player.get("head") as Node3D if player != null else null
	if h == null:
		return Vector3.ZERO
	var rel := player.global_basis.orthonormalized().inverse() * (h.global_position - player.global_position)
	return Vector3(rel.x, 0.0, rel.z)

func _view_point() -> Vector3:
	var h: Node3D = player.get("head") as Node3D if player != null else null
	var v := h.global_position if h != null else player.global_position
	return Vector3(v.x, player.global_position.y, v.z)

## "" when the rig at `cap` with its view at `view` (level with the feet) is a good place to stand, else what is wrong.
static func respawn_trouble(world: Node, cap: Vector3, view: Vector3) -> String:
	if world == null or not world.has_method("_standable"):
		return ""
	if is_nan(float(world.call("_standable", cap))):
		return "no walkable floor under the rig" if is_nan(float(world.call("ground_y", cap))) else "the rig inside collision"
	var streamer: Variant = world.get("streamer")
	if streamer != null and (streamer as Object).has_method("interior_entry_at"):
		if not (streamer.interior_entry_at(cap + Vector3.UP) as Dictionary).is_empty():
			return "the rig in an interior's rooms"
		if not (streamer.interior_entry_at(view + Vector3.UP) as Dictionary).is_empty():
			return "the view in an interior's rooms"
	var flat := Vector2(view.x - cap.x, view.z - cap.z).length()
	if flat > 0.05:
		var q := PhysicsRayQueryParameters3D.create(cap + Vector3.UP * VIEW_Y, Vector3(view.x, cap.y + VIEW_Y, view.z))
		q.hit_back_faces = true
		var pl: Variant = world.get("player")
		if pl is CollisionObject3D:
			q.exclude = [(pl as CollisionObject3D).get_rid()]
		if not (world as Node3D).get_world_3d().direct_space_state.intersect_ray(q).is_empty():
			return "the view through a wall"
		var vy := float(world.call("ground_y", Vector3(view.x, cap.y, view.z)))
		if is_nan(vy) or absf(vy - cap.y) > 1.0:
			return "no floor under the view"
	return ""

## The nearest good place for the view near `want` (the site's point), the rig `off` behind it (the head's level
## offset), or the rig itself there; returns the rig's position (on its floor) or Vector3.INF.
static func safe_respawn(world: Node, want: Vector3, off: Vector3) -> Vector3:
	var cands: Array = []
	if PopData.tiles_exist():
		var pd := PopData.new().with_tiles(PopData.tiles_near(want, SAFE_SEARCH_M + 20.0))
		var near: Array = []
		for i in pd.walk_near(want, SAFE_SEARCH_M):
			near.append(pd.walk_pos[i])
		near.sort_custom(func(a: Vector3, b: Vector3) -> bool: return a.distance_to(want) < b.distance_to(want))
		cands.append_array(near)
	var r := 2.0
	while r <= SAFE_SEARCH_M:
		for k in 12:
			var a := TAU * k / 12.0
			cands.append(want + Vector3(cos(a) * r, 0.0, sin(a) * r))
		r += 2.0
	for c in cands:
		var v := c as Vector3
		for cap in [v - off, v]:
			var p := cap as Vector3
			var gy := float(world.call("_standable", p))
			if is_nan(gy):
				continue
			var f := Vector3(p.x, gy, p.z)
			var view := f + off   # (the head stays where it is on the rig)
			if respawn_trouble(world, f, Vector3(view.x, gy, view.z)) == "":
				return f
	return Vector3.INF

# -- arrest ---------------------------------------------------------------------------------------------------------

func _check_arrest(delta: float) -> void:
	var w: Variant = weapons.get("wanted") if weapons != null else null
	if w == null or int(w.get("level")) != 1 or not unarmed_for_arrest():
		_arrest_t = 0.0
		return
	var near := false
	for o in get_tree().get_nodes_in_group("qc_police"):
		var n := o as Node3D
		if n != null and n.visible and not n.get_meta("qc_dead", false) and n.global_position.distance_to(player.global_position) < ARREST_M:
			near = true
	_arrest_t = _arrest_t + delta if near else 0.0
	if _arrest_t >= ARREST_S:
		_arrest_t = 0.0
		busted()

## No firearm in hand (unarmed, a melee weapon): the officers come to arrest instead of firing (INFERRED).
func unarmed_for_arrest() -> bool:
	var held: Variant = weapons.get("held") if weapons != null else null
	if held == null:
		return true
	var info: Dictionary = held.get("info")
	return str(info.get("group", "")) == "GROUP_MELEE"

# -- presentation ----------------------------------------------------------------------------------------------------

func _sound(sound_set: String, name: String) -> void:
	if sound_set != "":
		WeaponAudio.play_frontend(self, name, sound_set)

func _show_shard(label: String) -> void:
	var hud: Variant = weapons.get("hud") if weapons != null else null
	if hud == null:
		return
	if _shard == null:
		_shard = GfxPlayer.new()
		_shard.name = "Shard"
		(hud as Node).add_child(_shard)
		if not _shard.load_movie(str(_flow().get("movie", "MP_BIG_MESSAGE_FREEMODE")).to_lower()):
			_shard.queue_free()
			_shard = null
			return
	_shard.visible = true
	_shard.call_method(str(_flow().get("method", "SHOW_SHARD_WASTED_MP_MESSAGE")), [GfxText.to_scaleform(GfxText.raw(label))])
	hud.set("overlay_showing", true)
	shard_shows += 1
	print("[death] shard %s shown (%d; the script's copy %s)" % [label, shard_shows, "held" if _script_hold != "" else "not held"])

func _hide_shard() -> void:
	if _shard != null:
		_shard.visible = false
	var hud: Variant = weapons.get("hud") if weapons != null else null
	if hud != null:
		hud.set("overlay_showing", false)

## The character's effect name ("DeathFail{char}In" -> DeathFailTrevorIn), from the HUD's character.
func _char_fx(pattern: String) -> String:
	var hud: Variant = weapons.get("hud") if weapons != null else null
	var who := str(hud.get("character")) if hud != null and hud.get("character") != null else "michael"
	return pattern.replace("{char}", who.capitalize())

## The anim postfx's look on the desktop pass or the VR sphere, every frame while one plays.
func _update_postfx() -> void:
	if postfx == null:
		return
	var on := postfx.is_playing()
	var u := DeathPostFx.uniforms(postfx.look(Time.get_ticks_msec())) if on else {}
	if not _xr():
		if _desat != null:
			_desat.visible = on
			if on:
				var m := _desat.material as ShaderMaterial
				for k in u:
					m.set_shader_parameter(k, u[k])
				var vs := get_viewport().get_visible_rect().size
				m.set_shader_parameter("aspect", vs.x / maxf(vs.y, 1.0))
				m.set_shader_parameter("seed", float(Time.get_ticks_msec() % 997))
		return
	if not on and _grade_warm <= 0:
		if _grade != null:
			_grade.visible = false
		if not _panels.is_empty() and active == "":
			_raise_panels(false)
		return
	if not _make_grade():
		return
	var gm := _grade.material_override as ShaderMaterial
	if on:
		for k in u:
			gm.set_shader_parameter(k, u[k])
		gm.set_shader_parameter("seed", float(Time.get_ticks_msec() % 997))
		var env := _env()
		gm.set_shader_parameter("pivot", 0.18 / maxf(env.tonemap_exposure if env != null else 1.0, 0.001))
	else:
		# the start-up draws: the identity grade (the frame unchanged), so the pipeline is compiled before play
		_grade_warm -= 1
		var n := DeathPostFx.uniforms(DeathPostFx.NEUTRAL)
		for k in n:
			gm.set_shader_parameter(k, n[k])
	_grade.visible = true

func _env() -> Environment:
	var vp := get_viewport()
	if vp != null and vp.world_3d != null and vp.world_3d.environment != null:
		return vp.world_3d.environment
	for n in get_tree().root.find_children("*", "WorldEnvironment", true, false):
		return (n as WorldEnvironment).environment
	return null

## VR: the grading sphere around the head (the eye's frame through the screen texture, drawn over the world and under
## the HUD panels).
func _make_grade() -> bool:
	if _grade != null:
		return true
	var head: Variant = player.get("head") if player != null else null
	if head == null:
		return false
	_grade = MeshInstance3D.new()
	_grade.name = "DeathGrade"
	var sm := SphereMesh.new()
	sm.radius = 0.25
	sm.height = 0.5
	sm.radial_segments = 24
	sm.rings = 12
	sm.flip_faces = true
	_grade.mesh = sm
	var mat := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = VR_SHADER
	mat.shader = sh
	mat.render_priority = GRADE_PRIORITY
	_grade.material_override = mat
	_grade.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_grade.extra_cull_margin = 16.0
	(head as Node3D).add_child(_grade)
	return true

## VR: the HUD panels (GfxPanel3D) drawn over the grading sphere while the flow runs (the game's HUD and shard are
## not graded), back to their own priority after.
func _raise_panels(on: bool) -> void:
	if not _xr():
		return
	if on:
		for n in get_tree().root.find_children("*", "Node3D", true, false):
			if n is GfxPanel3D and (n as GfxPanel3D).quad != null:
				var m := (n as GfxPanel3D).quad.material_override as BaseMaterial3D
				if m != null and not _panels.has(m):
					_panels[m] = m.render_priority
					m.render_priority = PANEL_PRIORITY
		return
	for m in _panels:
		if is_instance_valid(m):
			(m as BaseMaterial3D).render_priority = int(_panels[m])
	_panels.clear()

const GRADE_PRIORITY := 120
const PANEL_PRIORITY := 125

## Desktop: the death screens' pass over the 3D frame (display space). Edge blur and bloom from the frame's mips.
const DESKTOP_SHADER := """shader_type canvas_item;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform float desat = 0.0;
uniform vec3 tint = vec3(1.0);
uniform float contrast = 1.0;
uniform float vig_i = 0.0;
uniform float gain = 1.0;
uniform float vig_r0 = 0.3;
uniform float vig_r1 = 1.5;
uniform float grain = 0.0;
uniform float blur = 0.0;
uniform float bloom = 0.0;
uniform float lens = 0.0;
uniform float aspect = 1.7778;
uniform float seed = 0.0;
void fragment() {
	vec2 d = (SCREEN_UV - 0.5) * vec2(aspect, 1.0) * 2.0;
	float r = length(d);
	vec2 uv = 0.5 + (SCREEN_UV - 0.5) * (1.0 + lens * 0.25 * r * r);
	float edge = smoothstep(0.7, 1.8, r);
	vec3 c = textureLod(screen_tex, uv, blur * (1.5 + 2.5 * edge)).rgb;
	c += textureLod(screen_tex, uv, 4.0).rgb * bloom * 1.5;
	float g = dot(c, vec3(0.299, 0.587, 0.114));
	c = mix(c, vec3(g), desat) * tint * gain;
	c = (c - 0.5) * contrast + 0.5;
	c *= 1.0 - vig_i * smoothstep(vig_r0, vig_r1, length((SCREEN_UV - 0.5) * 2.0));
	float n = fract(sin(dot(SCREEN_UV * 1000.0 + seed, vec2(12.9898, 78.233))) * 43758.5453);
	c *= 1.0 + grain * (n - 0.5) * 2.0;
	COLOR = vec4(clamp(c, 0.0, 1.0), 1.0);
}
"""

## VR: the same grade on the eye's linear frame (before the tone map: the tint and vignette in light, the contrast
## about the frame's mid grey `pivot`); the vignette by the angle off the view axis, elliptical as the game's is on
## the screen (fov_tan: the Quest 3's half fields, tan 45 / 48 deg).
const VR_SHADER := """shader_type spatial;
render_mode unshaded, depth_test_disabled, depth_draw_never, fog_disabled, shadows_disabled;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear;
uniform float desat = 0.0;
uniform vec3 tint = vec3(1.0);
uniform float contrast = 1.0;
uniform float pivot = 0.18;
uniform float vig_i = 0.0;
uniform float gain = 1.0;
uniform float vig_r0 = 0.3;
uniform float vig_r1 = 1.5;
uniform float grain = 0.0;
uniform float blur = 0.0;
uniform float bloom = 0.0;
uniform float lens = 0.0;
uniform float seed = 0.0;
uniform vec2 fov_tan = vec2(1.0, 1.11);
void fragment() {
	vec3 c = texture(screen_tex, SCREEN_UV).rgb;
	float g = dot(c, vec3(0.2126, 0.7152, 0.0722));
	c = mix(c, vec3(g), desat) * pow(tint * gain, vec3(2.2));
	c = pivot * pow(max(c, vec3(0.0)) / pivot, vec3(contrast));
	vec3 dir = normalize(VERTEX);
	float r = length(dir.xy / max(-dir.z, 0.05) / fov_tan);
	c *= pow(max(1.0 - vig_i * smoothstep(vig_r0, vig_r1, r), 0.0), 2.2);
	float n = fract(sin(dot(FRAGCOORD.xy + seed, vec2(12.9898, 78.233))) * 43758.5453);
	c *= 1.0 + grain * (n - 0.5) * 2.0;
	ALBEDO = c;
}
"""

func _fade_to_black(to: float, ms: float) -> void:
	_fade_from = _fade
	_fade_to = to
	_fade_ms = ms
	_fade_t0 = Time.get_ticks_msec()

func _update_fade() -> void:
	if _fade_ms > 0.0:
		var k := clampf((Time.get_ticks_msec() - _fade_t0) / _fade_ms, 0.0, 1.0)
		_fade = lerpf(_fade_from, _fade_to, k)
		if k >= 1.0:
			_fade_ms = 0.0
	var a := maxf(_fade, camera.alpha)
	# (text layers round 12-01: the layered panels drop to the eye buffer under the fade, GfxPanel3D.set_fade)
	GfxPanel3D.set_fade(&"death", a if _xr() else 0.0)
	if _black != null:
		_black.color.a = a
	if _xr():
		_vr_fade_alpha(a)

## VR: a black sphere around the head (unshaded, drawn over everything) carries the fade.
func _vr_fade_alpha(a: float) -> void:
	var head: Variant = player.get("head") if player != null else null
	if head == null:
		return
	if _vr_fade == null:
		_vr_fade = MeshInstance3D.new()
		var sm := SphereMesh.new()
		sm.radius = 0.3
		sm.height = 0.6
		sm.flip_faces = true
		_vr_fade.mesh = sm
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.no_depth_test = true
		mat.render_priority = 127
		mat.albedo_color = Color(0, 0, 0, 0)
		_vr_fade.material_override = mat
		_vr_fade.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		(head as Node3D).add_child(_vr_fade)
	(_vr_fade.material_override as StandardMaterial3D).albedo_color.a = a
	_vr_fade.visible = a > 0.001

## The Game autoload's XR flag (absent in the headless tests: desktop).
func _xr() -> bool:
	var g := get_tree().root.get_node_or_null("Game") if is_inside_tree() else null
	return g != null and bool(g.get("is_xr"))
