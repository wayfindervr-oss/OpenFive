class_name GfxScriptBridge
extends CanvasLayer
## The story scripts' UI calls (ScriptHost.ui_called, scripts/script_vm/UI_CALL_SURFACE.md) played
## on our Scaleform player, and the answers the natives ask back (ScriptHost.ui_responder ->
## ui_query).
##  * Screen (GfxScreen: desktop canvas / VR panel held before the eyes): printed objectives and
##    conversation subtitles (hud.gfx HUD_SUBTITLE_TEXT), help text (HUD_HELP_TEXT), and the script
##    movies (OPENING_CREDITS, MIDSIZED_MESSAGE / MP_BIG_MESSAGE_FREEMODE shards, instructional
##    buttons ...) shown on the frames the script draws them (DRAW_SCALEFORM_MOVIE*).
##  * Phone (GameUi, in the left hand): the cellphone scripts' movie (cellphone_ifruit / _badger /
##    _facade / _prologue, whichever they request) gets their calls; while it is out the phone is
##    in the hand; an incoming call (the call view, DISPLAY_VIEW 4, before its conversation starts)
##    rings in the hand (haptics) and is answered by raising the phone to the face (VR) or with
##    the game's own CELLPHONE_SELECT (A / Enter).
##  * Blips (radar on the HUD panel and the pause map), DISPLAY_HUD / DISPLAY_RADAR, fog of war,
##    the pause menu, the player's health / armour / cash.
##
##   var bridge := GfxScriptBridge.new()
##   bridge.game_ui = game_ui          # optional: radar / pause map / phone
##   add_child(bridge)
##   bridge.attach(script_host)

## SET_BLIP_COLOUR indices -> HUD colour: the game's table is native code, not data we have
## found yet, so blips keep their sprite colours until it is located (BLIP_COLOURS stays empty).
const BLIP_COLOURS := {}
const INPUT_CELLPHONE_SELECT := 176
## SET_BLIP_DISPLAY: where a blip shows (nativedb's documented values; 2 is the default)
const DISPLAY_RADAR := [2, 5, 6, 8, 9]
const DISPLAY_MAP := [2, 3, 4, 6, 8]
## Ringing haptics (the game vibrates the pad with the ringtone): a pulse per ring
const RING_PERIOD := 1.6
const RING_PULSE := 0.35
## Raise to answer: the left controller within this distance of the eyes, not below the chin
const RAISE_DIST := 0.32
const RAISE_BELOW := 0.28

var host: Node
var game_ui: Node
var movies: Dictionary = {}       # handle (int) -> {name, player, drawn, how, shared}
var by_name: Dictionary = {}      # movie name (lower) -> handle
var returns: Dictionary = {}      # ret_id -> value
var blips: Dictionary = {}        # handle -> {pos: Vector3, sprite, colour, scale, alpha, display, name, entity, short, route}
var pause_active := false
var help_text := ""               # the help on screen (GTA text), "" none
var _help_left := 0.0             # seconds the help stays (game time), 0 = until cleared
## conversations (ScriptHost "conversation" events, script_conversation.gd)
var in_call := false              # a phone call is ongoing (start .. end with phone = true)
var conversation_active := false
var subtitle := ""                # the line on screen
var subtitles: GfxSubtitles
var help: GfxHelpText
## the feed (game_stream.gfx: the scripts' THEFEED tickers, "Cheat activated: ..."), and the scripts' notification
## ids -> the feed's (THEFEED_REMOVE_ITEM)
var feed: GfxFeed
var feed_ids := {}
var feed_log: Array = []   ## the tickers posted (text), newest last (tests, captures)
var screen: GfxScreen
## the phone
var phone_movie := ""             # the cellphone movie the scripts hold ("" none: phone put away)
var phone_view := -1              # its last DISPLAY_VIEW
var ringing := false              # an incoming call waits to be answered
var _ring_t := 0.0
var _answer_frames := 0           # frames CELLPHONE_SELECT is held for the raise gesture
var _raised := false
## the scripts' DISPLAY_HUD / DISPLAY_RADAR (both on until a script turns them off)
var hud_on := true
var radar_on := true
var extra_tables: PackedStringArray = []   # text tables searched after the loaded ones (replay tool)
var _frame := 0
var _blips_dirty := false
var _screen_sig := ""
static var _blip_names: PackedStringArray = []
## Script movies kept off the screen by name (lower case) while drawn (their calls still land): DeathFlow holds
## respawn_controller's MP_BIG_MESSAGE_FREEMODE while its own WASTED / BUSTED shard runs (12-01: shown twice).
static var held: Dictionary = {}

static func hold_movie(movie: String, on: bool) -> void:
	if on:
		held[movie.to_lower()] = true
	else:
		held.erase(movie.to_lower())

func attach(h: Node) -> void:
	host = h
	if host.has_signal("ui_called"):
		host.ui_called.connect(_on_ui)
	if "ui_responder" in host:
		host.set("ui_responder", self)

func _ready() -> void:
	_ensure_screen()

func _vr() -> bool:
	return get_viewport() != null and get_viewport().use_xr

func _rig() -> Node3D:
	var p: Variant = game_ui.get("player") if game_ui != null else null
	return p as Node3D if p is Node3D else null

func _ensure_screen() -> void:
	if screen != null:
		return
	screen = GfxScreen.make(self, _vr(), _rig())
	subtitles = GfxSubtitles.new()
	subtitles.name = "Subtitles"
	screen.add_child(subtitles)
	help = GfxHelpText.new()
	help.name = "Help"
	screen.add_child(help)
	if GfxLibrary.has_movie("game_stream"):
		feed = GfxFeed.new()
		feed.name = "Feed"
		screen.add_child(feed)
	screen.refresh(false)

## Linkage of blip sprite `id` in minimap.gfx: the movie's own table,
## com.rockstargames.gtav.constants.Blips.getListOfBlips() (index = BLIP_SPRITE enum).
static func blip_linkage(id: int) -> String:
	if _blip_names.is_empty():
		var p := GfxPlayer.new()
		if p.load_movie("minimap"):
			var vm := p.vm
			var cls: Variant = vm.global
			for part in ["com", "rockstargames", "gtav", "constants", "Blips"]:
				cls = vm.get_member(cls, part) if cls is AsObject else null
			if cls is AsFunction:
				var proto: Variant = (cls as AsFunction).get_member(vm, "prototype")
				var fn: Variant = (proto as AsObject).get_member(vm, "getListOfBlips") if proto is AsObject else null
				if fn is AsFunction:
					var arr: Variant = vm.call_function(fn, proto, [], null)
					if arr is AsArray:
						for v in (arr as AsArray).items:
							_blip_names.append(str(v))
		p.free()
	return _blip_names[id] if id >= 0 and id < _blip_names.size() else ""

# -- per frame -----------------------------------------------------------------------------

func _process(d: float) -> void:
	_frame += 1
	# DRAW_SCALEFORM_MOVIE* is called every frame the movie is shown
	var sig := ""
	for h in movies.keys():
		var m: Dictionary = movies[h]
		if not m.get("shared", false):
			var on := _frame - int(m["drawn"]) <= 1 and not held.has(str(m["name"]))
			(m["player"] as GfxPlayer).visible = on
			if on:
				sig += str(h) + ","
	if help != null and not help_text.is_empty() and _help_left > 0.0:
		_help_left -= d
		if _help_left <= 0.0:
			_clear_help(false)
	if subtitles != null and not subtitles.showing:
		subtitle = ""
	sig += "s" if subtitle != "" else ""
	sig += "h" if help_text != "" else ""
	if sig != _screen_sig and screen != null:
		_screen_sig = sig
		screen.refresh(sig != "")
	if _frame % 6 == 0:
		_follow_entity_blips()
	if _blips_dirty:
		_blips_dirty = false
		_push_blips()
	_phone_tick(d)
	if _frame % 30 == 0:
		_route_tick()
	if _frame % 15 == 0 and host != null and host.has_method("player_stats"):
		_push_stats(host.player_stats())

## Health / armour to the radar bars (GTA peds die at 100: the bar shows health above that),
## cash to the pause header's third line.
func _push_stats(st: Dictionary) -> void:
	if game_ui == null:
		return
	var rd: Variant = game_ui.get("radar")
	# the player's own health (PlayerHealth, scripts/combat: the guns' damage and the scripts' SET_ENTITY_HEALTH act on
	# it) drives the bars itself; the host's record only stands in without one (headless runs). (PlayerHealth.GROUP by
	# its value: the UI compiles without scripts/combat)
	if rd != null and is_inside_tree() and get_tree().get_first_node_in_group(&"qc_player_health") != null:
		rd = null
	if rd != null:
		var hp := float(st.get("health", 200.0))
		var mx := maxf(float(st.get("max_health", 200.0)), 101.0)
		var r: GfxRadar = rd
		var h := clampf((hp - 100.0) / (mx - 100.0) * 100.0, 0.0, 100.0)
		var a := clampf(float(st.get("armour", 0.0)), 0.0, 100.0)
		r.health = h   # (the radar redraws its bars when they change)
		r.armour = a
	var pm: Variant = game_ui.get("pause")
	if pm != null and st.has("cash"):
		var hd: PackedStringArray = (pm as GfxPauseMap).heading_details
		if hd.size() == 3:
			hd[2] = "$" + _thousands(int(st["cash"]))
			var p: GfxPauseMap = pm
			if hd != p.heading_details:
				p.heading_details = hd
				if p.header != null:
					p.header.call_method("SET_HEADING_DETAILS", [hd[0], hd[1], hd[2], true])

static func _thousands(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return ("-" if n < 0 else "") + s + out

# -- calls ---------------------------------------------------------------------------------

func _movie_for(data: Dictionary) -> Dictionary:
	var hv: Variant = data.get("handle")
	if hv != null and movies.has(int(hv)):
		return movies[int(hv)]
	var mv: Variant = data.get("movie")
	if typeof(mv) == TYPE_INT and movies.has(mv):
		return movies[mv]
	var key := str(mv).to_lower()
	if by_name.has(key):
		return movies[by_name[key]]
	return {}

## The game's text tables in use: global, the blocks the scripts loaded (REQUEST_ADDITIONAL_TEXT),
## then extra_tables.
func _tables() -> PackedStringArray:
	var t := PackedStringArray(["global"])
	var conv: Variant = host.get("conversation") if host != null else null
	if conv != null and conv.get("text_blocks") is Dictionary:
		for slot in conv.text_blocks:
			t.push_back(String(conv.text_blocks[slot]))
	t.append_array(extra_tables)
	return t

## A text command's resolved string (GTA tokens kept: the movies' own text paths convert them).
func text_of(label: String, parts: Array) -> String:
	return GfxText.compose(label, parts, _tables())

## Method arguments as the movie receives them: numbers as AS numbers, scaleform strings resolved.
func _method_args(raw: Array) -> Array:
	var args: Array = []
	for a in raw:
		if typeof(a) == TYPE_INT:
			args.append(float(a))
		elif a is Dictionary and (a as Dictionary).has("gxt"):
			args.append(GfxText.to_scaleform(text_of(str(a["gxt"]), a.get("parts", []))))
		else:
			args.append(a)
	return args

func _on_ui(kind: String, data: Dictionary) -> void:
	match kind:
		"movie_request":
			_request_movie(str(data.get("movie", "")), int(data.get("handle", 0)))
		"movie_release":
			var m := _movie_for(data)
			if not m.is_empty():
				if m.get("shared", false):
					if str(m["name"]).begins_with("cellphone_") and m["player"] != null:
						_phone_away()
				else:
					(m["player"] as GfxPlayer).queue_free()
				movies.erase(by_name.get(m["name"], -1))
				movies.erase(int(data.get("handle", -1)))
				by_name.erase(m["name"])
		"movie_method":
			var m := _movie_for(data)
			var meth := str(data.get("method", ""))
			if m.is_empty() or m["player"] == null:
				return
			var args := _method_args(data.get("args", []))
			var r: Variant = (m["player"] as GfxPlayer).call_method(meth, args)
			if data.has("ret_id"):
				returns[int(data["ret_id"])] = r
			if str(m["name"]).begins_with("cellphone_"):
				_phone_method(meth, args)
		"movie_draw":
			var m := _movie_for(data)
			if not m.is_empty():
				m["drawn"] = _frame
				m["how"] = str(data.get("how", ""))
		"blip_add":
			var h := int(data.get("handle", 0))
			var pos := Vector3.ZERO
			if data.has("pos"):
				var p3: Array = data["pos"]
				pos = Vector3(float(p3[0]), float(p3[1]), float(p3[2]))
			blips[h] = {"pos": pos, "sprite": 1, "colour": 0, "scale": 1.0, "alpha": 255, "display": 2, "name": "",
				"entity": int(data.get("entity", 0)), "short": false, "route": false}
			_blips_dirty = true
		"blip_remove":
			blips.erase(int(data.get("handle", 0)))
			_blips_dirty = true
		"blip_set":
			_blip_set(data)
		"hud":
			_on_hud(str(data.get("call", "")), data.get("args", []))
		"text":
			_on_text(data)
		"feed_remove":
			if feed != null and feed_ids.has(int(data.get("id", -1))):
				feed.remove(int(feed_ids[int(data["id"])]))
				feed_ids.erase(int(data["id"]))
		"conversation":
			match str(data.get("call", "")):
				"start":
					conversation_active = true
					if bool(data.get("phone", false)):
						in_call = true
						ringing = false   # answered: the call's conversation plays
						if game_ui != null and game_ui.has_method("set_phone_up"):
							game_ui.set_phone_up(true)
				"end":
					conversation_active = false
					show_subtitle("", 0)
					if in_call:
						in_call = false
						# the phone stays out while the cellphone scripts hold it (their movie); else it goes
						if phone_movie.is_empty() and game_ui != null and game_ui.has_method("set_phone_up"):
							game_ui.set_phone_up(false)

func _request_movie(movie: String, h: int) -> void:
	var nm := movie.to_lower()
	# the phone's movies are the one in the player's hand (GameUi), so the cellphone scripts' calls
	# (home screen, call screen) land on it
	if nm.begins_with("cellphone_") and game_ui != null and game_ui.has_method("set_phone_movie"):
		var gp: Variant = game_ui.set_phone_movie(nm)
		if gp is GfxPlayer:
			movies[h] = {"name": nm, "player": gp, "drawn": -10, "how": "", "shared": true}
			by_name[nm] = h
			phone_movie = nm
			phone_view = -1
			game_ui.set_phone_up(true)
			return
	var gp2: Variant = game_ui.get("phone") if game_ui != null else null
	if gp2 is GfxPlayer and (gp2 as GfxPlayer).movie_def != null and (gp2 as GfxPlayer).movie_def.name == nm:
		movies[h] = {"name": nm, "player": gp2, "drawn": -10, "how": "", "shared": true}
		by_name[nm] = h
		return
	_ensure_screen()
	var p := GfxPlayer.new()
	p.visible = false
	screen.add_child(p)
	if not p.load_movie(nm):
		# not exported: the script still gets its "loaded" (it would wait on it forever), calls go nowhere
		p.queue_free()
		push_warning("GfxScriptBridge: movie '%s' not exported (gamedata/ui/movies)" % nm)
		movies[h] = {"name": nm, "player": null, "drawn": -10, "how": "", "shared": true}
		by_name[nm] = h
		return
	p.scale = GfxScreen.SIZE / p.stage_size()
	movies[h] = {"name": nm, "player": p, "drawn": -10, "how": ""}
	by_name[nm] = h

func _blip_set(data: Dictionary) -> void:
	var b: Variant = blips.get(int(data.get("handle", 0)))
	if b == null:
		return
	var a: Array = data.get("args", [])
	if a.is_empty():
		return
	match str(data.get("call", "")):
		"SET_BLIP_SPRITE":
			b["sprite"] = int(a[0])
		"SET_BLIP_COLOUR":
			b["colour"] = int(a[0])
		"SET_BLIP_SCALE":
			b["scale"] = float(a[0])
		"SET_BLIP_COORDS":
			if a.size() >= 3:
				b["pos"] = Vector3(float(a[0]), float(a[1]), float(a[2]))
		"SET_BLIP_ALPHA":
			b["alpha"] = int(a[0])
		"SET_BLIP_DISPLAY":
			b["display"] = int(a[0])
		"SET_BLIP_AS_SHORT_RANGE":
			b["short"] = bool(a[0])
		"SET_BLIP_ROUTE":
			b["route"] = bool(a[0])
		_:
			return
	_blips_dirty = true

func _on_text(data: Dictionary) -> void:
	var ty := str(data.get("type", data.get("kind", "")))
	var label := str(data.get("label", ""))
	var parts: Array = data.get("parts", [])
	var a: Array = data.get("args", [])
	match ty:
		"help":
			# END_TEXT_COMMAND_DISPLAY_HELP(shape, loop, beep, duration): looped help stays until
			# cleared or replaced; else its duration (-1: the default 7.5 s)
			var t := text_of(label, parts)
			var loop := a.size() > 1 and typeof(a[1]) == TYPE_INT and int(a[1]) != 0
			var dur := int(a[3]) if a.size() > 3 and typeof(a[3]) == TYPE_INT else -1
			show_help(t, 0 if loop else (dur if dur > 0 else 7500))
		"subtitle":
			# printed objectives (END_TEXT_COMMAND_PRINT(ms, immediately)) and conversation lines
			var t := str(data.get("text", ""))
			if t.is_empty():
				t = text_of(label, parts)
			var ms := int(data.get("ms", 0))
			if ms <= 0 and a.size() > 0 and typeof(a[0]) == TYPE_INT:
				ms = int(a[0])
			show_subtitle(t, ms)
		"feed":
			# END_TEXT_COMMAND_THEFEED_POST_TICKER(blink, ...): the label with its substrings ("CHEAT_ACTIVATED" + the
			# cheat's name), on the feed
			var t := text_of(label, parts)
			feed_log.push_back(t)
			_ensure_screen()
			if feed != null:
				var fid := feed.post_ticker(t, a.size() > 0 and typeof(a[0]) == TYPE_INT and int(a[0]) != 0)
				if data.has("id"):
					feed_ids[int(data["id"])] = fid
				screen.refresh(false)
		"blip_name":
			if a.size() > 0 and typeof(a[0]) == TYPE_INT and blips.has(int(a[0])):
				blips[int(a[0])]["name"] = text_of(label, parts)
				_blips_dirty = true

func _on_hud(call: String, a: Array) -> void:
	var pm: Variant = game_ui.get("pause") if game_ui != null else null
	match call:
		"CLEAR_HELP", "CLEAR_ALL_HELP_MESSAGES":
			_clear_help(a.size() > 0 and typeof(a[0]) != TYPE_NIL and not bool(a[0]))
		"CLEAR_PRINTS", "CLEAR_SMALL_PRINTS":
			if not conversation_active:
				show_subtitle("", 0)
		"DISPLAY_HUD", "DISPLAY_RADAR":
			var on := a.size() == 0 or bool(a[0])
			if call == "DISPLAY_HUD":
				hud_on = on
			else:
				radar_on = on
			if game_ui != null and game_ui.has_method("set_script_hud"):
				game_ui.set_script_hud(hud_on, radar_on)
		"SET_MINIMAP_FOW_REVEAL_COORDINATE":
			if pm != null and a.size() >= 2:
				(pm as GfxPauseMap).reveal(Vector2(float(a[0]), float(a[1])), 150.0)
		"SET_MINIMAP_HIDE_FOW":
			if pm != null and a.size() >= 1 and bool(a[0]):
				(pm as GfxPauseMap).fow = null
		"ACTIVATE_FRONTEND_MENU":
			pause_active = true
			if game_ui != null and game_ui.has_method("show_pause"):
				game_ui.show_pause(true)
		"SET_FRONTEND_ACTIVE":
			pause_active = a.size() > 0 and bool(a[0])
			if game_ui != null and game_ui.has_method("show_pause"):
				game_ui.show_pause(pause_active)

# -- text on the screen --------------------------------------------------------------------

## Subtitle line (empty clears): hud.gfx's HUD_SUBTITLE_TEXT, on the screen (VR: the panel).
func show_subtitle(text: String, ms: int) -> void:
	# Display > Subtitles Off (pause menu, QuestPrefs): the lines are not shown
	if not text.is_empty() and QuestPrefs.get_prefs().get_value("PREF_SUBTITLES") == 0:
		text = ""
	_ensure_screen()
	subtitle = text
	if text.is_empty():
		subtitles.clear()
	else:
		subtitles.show_text(GfxText.strip_buttons(text), ms)

## Help text (empty clears): hud.gfx's HUD_HELP_TEXT; `ms` 0 = until cleared.
func show_help(text: String, ms: int) -> void:
	_ensure_screen()
	if text.is_empty():
		_clear_help(false)
		return
	help_text = text
	_help_left = ms / 1000.0 if ms > 0 else 0.0
	help.show_text(text)

func _clear_help(now: bool) -> void:
	help_text = ""
	_help_left = 0.0
	if help != null:
		help.clear(now)

# -- the phone -----------------------------------------------------------------------------

func _phone_method(meth: String, args: Array) -> void:
	match meth:
		"DISPLAY_VIEW":
			var v := int(args[0]) if args.size() > 0 else -1
			# the call screen coming up with no call conversation yet: an incoming call ringing
			if v == 4 and phone_view != 4 and not in_call:
				ringing = true
				_ring_t = 0.0
			elif v != 4:
				ringing = false
			phone_view = v
		"SHUTDOWN_MOVIE":
			_phone_away()

func _phone_away() -> void:
	phone_movie = ""
	phone_view = -1
	ringing = false
	if not in_call and game_ui != null and game_ui.has_method("set_phone_up"):
		game_ui.set_phone_up(false)

## 11-01 evening (the phone stuck out while driving; the session log had no phone line at all): the phone's comings and
## goings are logged ([phone] out / away, seated or on foot, by the scripts' movie or a call), and a cancel press
## (INPUT_CELLPHONE_CANCEL) that leaves it out PHONE_STUCK_S later on the home screen, with what the scripts had
## disabled. At most PHONE_LOG_MAX lines a session.
const INPUT_CELLPHONE_CANCEL := 177
const PHONE_STUCK_S := 1.5
const PHONE_LOG_MAX := 60
var _phone_was := false
var _phone_out_t := 0.0
var _cancel_wait := -1.0
var _phone_lines := 0

func _phone_say(msg: String) -> void:
	if _phone_lines < PHONE_LOG_MAX:
		_phone_lines += 1
		print("[phone] " + msg)

func _phone_seated() -> bool:
	if host == null or not host.has_method("ped_vehicle") or not host.has_method("player_handle"):
		return false
	return int(host.ped_vehicle(host.player_handle())) != 0

func _phone_log(d: float) -> void:
	var up: bool = game_ui != null and bool(game_ui.get("phone_up"))
	if up != _phone_was:
		_phone_was = up
		if up:
			_phone_out_t = 0.0
			_phone_say("out (%s; %s)" % ["seated" if _phone_seated() else "on foot", "a call" if in_call and phone_movie.is_empty() else phone_movie])
		else:
			_phone_say("away after %.1f s (%s)" % [_phone_out_t, "seated" if _phone_seated() else "on foot"])
			_cancel_wait = -1.0
	if not up:
		return
	_phone_out_t += d
	if host != null and host.has_method("control_state") and bool(host.control_state(INPUT_CELLPHONE_CANCEL, 1)):
		_cancel_wait = 0.0
	elif _cancel_wait >= 0.0:
		_cancel_wait += d
		if _cancel_wait >= PHONE_STUCK_S:
			_cancel_wait = -1.0
			var dis: Variant = host.get("disabled_controls") if host != null else null
			_phone_say("cancel pressed, still out %.1f s later (%s, view %d, movie '%s', in call %s, ringing %s, disabled %s)" % [
				PHONE_STUCK_S, "seated" if _phone_seated() else "on foot", phone_view, phone_movie, in_call, ringing,
				str((dis as Dictionary).keys()) if dis is Dictionary else "?"])

## Ringing: a haptic ring in the phone hand; raising the phone to the face answers (the game's
## CELLPHONE_SELECT held for a few frames, as a press of A would).
func _phone_tick(d: float) -> void:
	_phone_log(d)
	if host != null and "ui_held" in host:
		var held: Dictionary = host.get("ui_held")
		if _answer_frames > 0:
			_answer_frames -= 1
			held[INPUT_CELLPHONE_SELECT] = true
		elif held.has(INPUT_CELLPHONE_SELECT):
			held.erase(INPUT_CELLPHONE_SELECT)
	if not ringing:
		_raised = false
		return
	_ring_t -= d
	if _ring_t <= 0.0:
		_ring_t = RING_PERIOD
		if game_ui != null and game_ui.has_method("haptic"):
			game_ui.haptic("left_hand", 0.5, RING_PULSE)
	var up := game_ui != null and game_ui.has_method("phone_raised") and bool(game_ui.phone_raised(RAISE_DIST, RAISE_BELOW))
	if up and not _raised:
		_answer_frames = 3
	_raised = up

# -- blips ---------------------------------------------------------------------------------

## Entity blips follow their entity (the host's node for the script handle).
func _follow_entity_blips() -> void:
	if host == null or not host.has_method("entity"):
		return
	for h in blips:
		var b: Dictionary = blips[h]
		var e := int(b.get("entity", 0))
		if e == 0:
			continue
		var n: Variant = host.entity(e)
		if n is Node3D and (n as Node3D).is_inside_tree():
			var g := (n as Node3D).global_position
			var p := Vector3(g.x, -g.z, g.y)   # Godot -> GTA
			if p.distance_squared_to(b["pos"]) > 0.25:
				b["pos"] = p
				_blips_dirty = true

## Blips to the radar and the pause map: sprite linkage, world x/y, colour.
func _push_blips() -> void:
	var map_list: Array = []
	var radar_list: Array = []
	for h in blips.keys():
		var b: Dictionary = blips[h]
		if int(b["alpha"]) == 0:
			continue
		var lk := blip_linkage(int(b["sprite"]))
		if lk.is_empty():
			continue
		var e := [lk, Vector2(b["pos"].x, b["pos"].y), BLIP_COLOURS.get(int(b["colour"]), ""), bool(b["short"]), float(b["scale"])]
		if int(b["display"]) in DISPLAY_MAP:
			map_list.append(e)
		if int(b["display"]) in DISPLAY_RADAR:
			radar_list.append(e)
	var pm: Variant = game_ui.get("pause") if game_ui != null else null
	if pm != null:
		(pm as GfxPauseMap).set_blips(map_list.map(func(x: Array) -> Array: return x.slice(0, 3)))
	var rd: Variant = game_ui.get("radar") if game_ui != null else null
	if rd != null and (rd as GfxRadar).has_method("set_blips"):
		(rd as GfxRadar).set_blips(radar_list)

# -- GPS route ------------------------------------------------------------------------------

## SET_BLIP_ROUTE colour: INFERRED yellow (the story's objective blips and their routes are yellow;
## the blip colour table that would give it is native code, see BLIP_COLOURS)
const ROUTE_COLOUR := "HUD_COLOUR_YELLOW"
const ROUTE_REDO_M := 40.0       # recompute once the player is this far from where the route began
var _route_target := Vector2.INF
var _route_from := Vector2.INF
var _route_task := -1
var _route_result: PackedVector2Array = PackedVector2Array()

func _player_gta() -> Vector2:
	var p: Variant = host.get("player") if host != null else null
	if not (p is Node3D):
		p = _rig()
	if p is Node3D and (p as Node3D).is_inside_tree():
		var g := (p as Node3D).global_position
		return Vector2(g.x, -g.z)
	return Vector2.INF

## The routed blip (the first with SET_BLIP_ROUTE on): its route computed off the main thread, redone
## as the player moves on; none: the radar's route cleared.
func _route_tick() -> void:
	var rd: Variant = game_ui.get("radar") if game_ui != null else null
	if rd == null:
		return
	if _route_task >= 0:
		if not WorkerThreadPool.is_task_completed(_route_task):
			return
		FrameProbe.wait_task(_route_task, "gfx_script_bridge")
		_route_task = -1
		(rd as GfxRadar).set_route(_route_result, GfxGameServices.hud_colour(ROUTE_COLOUR))
	var target := Vector2.INF
	for h in blips:
		if bool(blips[h].get("route", false)):
			target = Vector2(blips[h]["pos"].x, blips[h]["pos"].y)
			break
	if target == Vector2.INF:
		if _route_target != Vector2.INF:
			_route_target = Vector2.INF
			(rd as GfxRadar).set_route(PackedVector2Array(), Color.WHITE)
		return
	var from := _player_gta()
	if from == Vector2.INF:
		return
	if target.distance_to(_route_target) < 1.0 and from.distance_to(_route_from) < ROUTE_REDO_M:
		return
	_route_target = target
	_route_from = from
	_route_task = LoaderWatch.add_task(func() -> void: _route_result = GfxGps.route(from, target), false, "gps route")

func _exit_tree() -> void:
	if _route_task >= 0:
		FrameProbe.wait_task(_route_task, "gfx_script_bridge")
		_route_task = -1

# -- answers -------------------------------------------------------------------------------

## Native answers (ScriptHost.ui_responder). null keeps the VM's stub.
func ui_query(name: String, args: Array) -> Variant:
	match name:
		"HAS_SCALEFORM_MOVIE_LOADED":
			var h: int = int(args[0]) if args.size() > 0 else -1
			if movies.has(h):
				return true
			if args.size() > 1:
				return by_name.has(str(args[1]).to_lower())
			return false
		"IS_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_READY":
			return returns.has(int(args[0])) if args.size() > 0 else false
		"GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_INT":
			return int(Avm1.to_number(returns.get(int(args[0]), 0))) if args.size() > 0 else 0
		"GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_BOOL":
			return bool(returns.get(int(args[0]), false)) if args.size() > 0 else false
		"GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_STRING":
			return str(returns.get(int(args[0]), "")) if args.size() > 0 else ""
		"IS_PAUSE_MENU_ACTIVE":
			return pause_active
		"IS_HELP_MESSAGE_BEING_DISPLAYED", "IS_HELP_MESSAGE_ON_SCREEN":
			return not help_text.is_empty()
		"IS_THIS_HELP_MESSAGE_BEING_DISPLAYED":
			if help_text.is_empty() or args.is_empty():
				return false
			return text_of(str(args[0]), args[1] if args.size() > 1 and args[1] is Array else []) == help_text
		"DOES_TEXT_LABEL_EXIST":
			return null if args.is_empty() else not GfxText.raw(str(args[0]), _tables()).is_empty()
	return null
