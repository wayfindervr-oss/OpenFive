class_name GfxGameServices
extends RefCounted
## The game's side of the movies' ExternalInterface calls that are pure UI
## plumbing (no gameplay): HUD colours from hudcolor.dat, texture-dictionary
## requests, streamed sub-movies. Gameplay calls are forwarded to `forward`
## (the step 9 script interpreter will own those).

static var _hud: Dictionary = {}

var player: GfxPlayer
var forward: Callable
var pending: Array = []      # deferred callbacks [method, args]
## Dictionaries the game's scripts have streamed (REQUEST_STREAMED_TEXTURE_DICT). ADD_TXD_REF
## only succeeds for these: in the flat ui_pause_header reference, where no script streamed
## CHAR_MICHAEL, the header shows no headshot.
var streamed: Dictionary = {}
## Safe-zone margin per side, as a fraction of the screen (the player's "Safezone Size"
## display setting). 0.0153 is measured from the in-context references (the pause menu's
## instructional buttons end 27 px from the right and 15 px from the bottom at 1760x990).
static var safe_margin := 0.0153

func _init(p: GfxPlayer) -> void:
	player = p

static func hud_colours() -> Dictionary:
	if _hud.is_empty():
		var p := GfxLibrary.root + "/hudcolours.json"
		if FileAccess.file_exists(p):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
			if d is Dictionary:
				_hud = d
		if _hud.is_empty():
			if not GfxLibrary.data_present():
				# before the UI pack is mounted (the start picker on the headset): not cached, or every HUD colour
				# stayed white for the session (the 10-20 playtest's white radar bars)
				return {"names": [], "rgba": []}
			_hud = {"names": [], "rgba": []}
	return _hud

## HUD colour by enum index or by name ("HUD_COLOUR_RED").
static func hud_colour(which: Variant) -> Color:
	var h := hud_colours()
	var idx := -1
	if typeof(which) == TYPE_STRING:
		idx = (h["names"] as Array).find(which)
	else:
		idx = int(which)
	var rgba: Array = h["rgba"]
	if idx < 0 or idx >= rgba.size():
		return Color.WHITE
	var c: Array = rgba[idx]
	return Color8(int(c[0]), int(c[1]), int(c[2]), int(c[3]))

## Runs the game's deferred answers (next frame), like the real streaming callbacks.
func flush() -> void:
	if pending.is_empty():
		return
	var p := pending
	pending = []
	for e in p:
		player.call_method(e[0], e[1])

func handle(name: String, args: Array) -> Variant:
	var vm := player.vm
	match name:
		"GET_HUD_COLOUR":
			# (type, enum, colour object): the game writes r, g, b (0..255) and a (0..100)
			if args.size() >= 3 and args[2] is AsObject:
				var c := hud_colour(int(Avm1.to_number(args[1])))
				var o: AsObject = args[2]
				o.set_member(vm, "r", float(c.r8))
				o.set_member(vm, "g", float(c.g8))
				o.set_member(vm, "b", float(c.b8))
				o.set_member(vm, "a", roundf(c.a * 100.0))
			return null
		"SET_FORMATTED_TEXT_WITH_ICONS":
			# ui.utils.Text.setTextWithIcons asks the game to fill a field:
			# (type, text, clipForIcons, textField, fontStyle, pointSize, leading, centerAligned, translate).
			# The game writes the text (tokens -> HTML) in the given face / size / leading; input-button
			# icons (~INPUT_*~) go to the clip and are not drawn yet.
			if args.size() >= 4 and args[3] is AsObject:
				var tf: AsObject = args[3]
				var txt := GfxText.to_scaleform(vm.to_str(args[1]))
				var face := vm.to_str(args[4]) if args.size() > 4 and args[4] != null and not Avm1.is_null(args[4]) else "$Font2"
				var sz := Avm1.to_number(args[5]) if args.size() > 5 else 0.0
				var lead := Avm1.to_number(args[6]) if args.size() > 6 else 0.0
				var centre := args.size() > 7 and Avm1.to_bool(args[7])
				var html := "<TEXTFORMAT LEADING=\"%d\"><P ALIGN=\"%s\"><FONT FACE=\"%s\"%s>%s</FONT></P></TEXTFORMAT>" % [
					int(lead) if not is_nan(lead) else 0, "CENTER" if centre else "LEFT", face,
					(" SIZE=\"%d\"" % int(sz)) if sz > 0.0 else "", txt]
				tf.set_member(vm, "html", true)
				tf.set_member(vm, "htmlText", html)
			return null
		"SET_DISPLAY_CONFIG":
			# (type, DisplayConfig): the game fills the movie's screen and safe-zone fields
			if args.size() >= 2 and args[1] is AsObject:
				var o: AsObject = args[1]
				for kv in [["screenWidth", 1280.0], ["screenHeight", 720.0], ["actualWidth", 1280.0], ["actualHeight", 720.0],
						["safeLeft", safe_margin], ["safeTop", safe_margin],
						["safeRight", 1.0 - safe_margin], ["safeBottom", 1.0 - safe_margin],
						["isWideScreen", true], ["isHiDef", true], ["isCircleAccept", false], ["isAsian", false]]:
					o.set_member(vm, kv[0], kv[1])
			return null
		"SET_GLOBAL_ACTIONSCRIPT_FLAG", "FORCE_GARBAGE_COLLECTION", "PLAY_SOUND", "SET_FOCUS_LOCK":
			return null
		"REQUEST_TXD_AND_ADD_REF":
			# (type, movie, txd, unique id, add ref): the game streams the dictionary, then
			# calls back TXD_HAS_LOADED(txd, success, unique id)
			if args.size() >= 4:
				var txd := vm.to_str(args[2])
				var ok := not GfxLibrary.tex_index(txd).is_empty()
				if not ok:
					player.missing_textures[txd] = true
				pending.append(["TXD_HAS_LOADED", [txd, ok, args[3]]])
			return null
		"ADD_TXD_REF":
			# (type, movie, txd, unique id): a dictionary the scripts already streamed gets a
			# reference; answered with ADD_TXD_REF_RESPONSE(txd, unique id, success)
			if args.size() >= 4:
				var txd3 := vm.to_str(args[2])
				var ok3 := streamed.has(txd3.to_lower()) and not GfxLibrary.tex_index(txd3).is_empty()
				if not ok3:
					player.missing_textures[txd3] = true
				pending.append(["ADD_TXD_REF_RESPONSE", [txd3, args[3], ok3]])
			return null
		"REQUEST_TXD":
			if args.size() >= 3:
				var txd2 := vm.to_str(args[args.size() - 2])
				var ok2 := not GfxLibrary.tex_index(txd2).is_empty()
				pending.append(["TXD_HAS_LOADED", [txd2, ok2, args[args.size() - 1]]])
			return null
		"REQUEST_GFX_STREAM":
			# (type, uid, file, owner movie): streamed sub-movie (phone apps); answered when exported
			if args.size() >= 3:
				var file := vm.to_str(args[2])
				if GfxLibrary.has_movie(file):
					pending.append(["STREAM_RESPONSE", [args[1], file]])
				else:
					player.missing_textures[file + ".gfx"] = true
					pending.append(["STREAM_RESPONSE_FAILED", [args[1]]])
			return null
	if forward.is_valid():
		return forward.call(name, args)
	return null
