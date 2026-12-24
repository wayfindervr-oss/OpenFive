extends RefCounted
## HUD / GRAPHICS (Scaleform) / CAM / AUDIO natives: the UI call surface.
##
## The Scaleform builder owns the movies (HUD, minimap, phone, help text,
## subtitles, mission-passed screens). Until it lands, these natives keep the
## state the scripts poll (movie handles that "load", help/subtitle queues)
## and record every call in `host.ui_calls` so the builder sees exactly what
## the story scripts drive. The surface is documented in
## scripts/script_vm/UI_CALL_SURFACE.md.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const BLIP_HANDLE_BASE := 1 << 20
## missions round 31: each blip's alpha as SET_BLIP_ALPHA last set it (GET_BLIP_ALPHA; 255 when never set).
## QC_OLD_BLIP_ALPHA=1: GET_BLIP_ALPHA unbound (0, as before)
static var blip_alpha := {}
static var OLD_BLIP_ALPHA := OS.get_environment("QC_OLD_BLIP_ALPHA") == "1"

static func install(vm, host) -> void:
	var movies := {}  # handle -> movie name
	var next_movie := [1]
	var method := {"movie": 0, "name": "", "args": []}
	var text_cmd := {"kind": "", "label": "", "parts": []}

	var rec := func(kind: String, data: Dictionary) -> void:
		if host != null:
			host.ui_call(kind, data)
	# the UI's answer (host.ui_responder), else the stub's value; BOOL answers become 1 / 0
	var ask := func(native_name: String, args: Array, stub: Variant) -> Variant:
		var r = host.ui_query(native_name, args) if host != null else null
		if r == null:
			return stub
		if r is bool:
			return 1 if r else 0
		return r
	var next_ret := [1]  # ids handed out by END_SCALEFORM_MOVIE_METHOD_RETURN_VALUE

	# -- Scaleform movies
	var request_movie := func(v, t, a: Array) -> Variant:
		var n: String = v.read_string(t, a[0])
		var h: int = next_movie[0]
		next_movie[0] += 1
		movies[h] = n
		rec.call("movie_request", {"movie": n, "handle": h})
		return h
	for n in ["REQUEST_SCALEFORM_MOVIE", "REQUEST_SCALEFORM_MOVIE_INSTANCE", "REQUEST_SCALEFORM_MOVIE_SKIP_RENDER_WHILE_PAUSED",
			"REQUEST_SCALEFORM_MOVIE_WITH_IGNORE_SUPER_WIDESCREEN"]:
		vm.register(n, request_movie)
	vm.register("HAS_SCALEFORM_MOVIE_LOADED", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		return ask.call("HAS_SCALEFORM_MOVIE_LOADED", [h, movies.get(h, "")], 1 if movies.has(h) else 0))
	vm.register("HAS_SCALEFORM_MOVIE_FILENAME_LOADED", func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("SET_SCALEFORM_MOVIE_AS_NO_LONGER_NEEDED", func(v, t, a: Array) -> Variant:
		var h: int = v.as_int(v.load_ptr(t, a[0]))
		rec.call("movie_release", {"movie": movies.get(h, ""), "handle": h})
		movies.erase(h)
		v.store_ptr(t, a[0], 0)
		return null)
	# NOTE: GDScript lambdas capture locals by value: `method = {...}` inside one would only rebind that lambda's
	# copy (every method went out nameless, args piling up in the first dict). The shared dicts are filled in place.
	var begin_method := func(fields: Dictionary) -> void:
		method.clear()
		method.merge(fields)
	vm.register("BEGIN_SCALEFORM_MOVIE_METHOD", func(v, t, a: Array) -> Variant:
		begin_method.call({"movie": v.as_int(a[0]), "name": v.read_string(t, a[1]), "args": []})
		return 1)
	for n in ["BEGIN_SCALEFORM_MOVIE_METHOD_ON_FRONTEND", "BEGIN_SCALEFORM_MOVIE_METHOD_ON_FRONTEND_HEADER", "BEGIN_SCALEFORM_SCRIPT_HUD_MOVIE_METHOD"]:
		var tag: String = n
		vm.register(n, func(v, t, a: Array) -> Variant:
			var target: String = tag.trim_prefix("BEGIN_SCALEFORM_")
			if tag == "BEGIN_SCALEFORM_SCRIPT_HUD_MOVIE_METHOD":
				begin_method.call({"movie": -v.as_int(a[0]), "name": v.read_string(t, a[1]), "args": [], "target": target})
			else:
				begin_method.call({"movie": 0, "name": v.read_string(t, a[0]), "args": [], "target": target})
			return 1)
	vm.register("SCALEFORM_MOVIE_METHOD_ADD_PARAM_INT", func(v, _t, a: Array) -> Variant:
		method.args.push_back(v.as_int(a[0]))
		return null)
	vm.register("SCALEFORM_MOVIE_METHOD_ADD_PARAM_FLOAT", func(v, _t, a: Array) -> Variant:
		method.args.push_back(v.as_float(a[0]))
		return null)
	vm.register("SCALEFORM_MOVIE_METHOD_ADD_PARAM_BOOL", func(v, _t, a: Array) -> Variant:
		method.args.push_back(v.as_int(a[0]) != 0)
		return null)
	for n in ["SCALEFORM_MOVIE_METHOD_ADD_PARAM_TEXTURE_NAME_STRING", "SCALEFORM_MOVIE_METHOD_ADD_PARAM_LITERAL_STRING",
			"SCALEFORM_MOVIE_METHOD_ADD_PARAM_PLAYER_NAME_STRING"]:
		vm.register(n, func(v, t, a: Array) -> Variant:
			method.args.push_back(v.read_string(t, a[0]))
			return null)
	vm.register("END_SCALEFORM_MOVIE_METHOD", func(_v, _t, _a: Array) -> Variant:
		rec.call("movie_method", {"movie": movies.get(method.movie, str(method.movie)), "handle": method.movie, "method": method.name,
			"args": method.args.duplicate(), "target": method.get("target", "")})
		return null)
	vm.register("END_SCALEFORM_MOVIE_METHOD_RETURN_VALUE", func(_v, _t, _a: Array) -> Variant:
		var id: int = next_ret[0]
		next_ret[0] += 1
		rec.call("movie_method", {"movie": movies.get(method.movie, str(method.movie)), "handle": method.movie, "method": method.name,
			"args": method.args.duplicate(), "target": method.get("target", ""), "returns": true, "ret_id": id})
		return id)
	# a return value is read once (missions round 23, INFERRED from the scripts' pattern): after a GET_..._RETURN_VALUE_*
	# its id is no longer ready. lester1's computer polls "if not READY(id) and the click: id = SET_INPUT_EVENT(16)
	# with a return value; else read it" (0x1E670): a value that stayed ready was re-read every frame and no second click
	# was ever asked of the movie, so the first popup never closed.
	var read_ret := {}
	vm.register("IS_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_READY", func(v, _t, a: Array) -> Variant:
		var rid: int = v.as_int(a[0])
		if read_ret.has(rid):
			return 0
		return ask.call("IS_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_READY", [rid], 1))
	vm.register("GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_INT", func(v, _t, a: Array) -> Variant:
		read_ret[v.as_int(a[0])] = true
		return ask.call("GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_INT", [v.as_int(a[0])], 0))
	vm.register("GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_BOOL", func(v, _t, a: Array) -> Variant:
		read_ret[v.as_int(a[0])] = true
		return ask.call("GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_BOOL", [v.as_int(a[0])], 0))
	vm.register("GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_STRING", func(v, _t, a: Array) -> Variant:
		read_ret[v.as_int(a[0])] = true
		return v.string_ptr(str(ask.call("GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_STRING", [v.as_int(a[0])], ""))))
	for n in ["DRAW_SCALEFORM_MOVIE", "DRAW_SCALEFORM_MOVIE_FULLSCREEN", "DRAW_SCALEFORM_MOVIE_FULLSCREEN_MASKED",
			"DRAW_SCALEFORM_MOVIE_3D", "DRAW_SCALEFORM_MOVIE_3D_SOLID"]:
		var kind: String = n
		vm.register(n, func(v, _t, a: Array) -> Variant:
			rec.call("movie_draw", {"movie": movies.get(v.as_int(a[0]), ""), "how": kind})
			return null)

	# -- text commands (help, subtitles, notifications, on-screen text)
	var begin_text := func(kind: String) -> Callable:
		return func(v, t, a: Array) -> Variant:
			text_cmd.clear()  # in place (see begin_method)
			text_cmd.merge({"kind": kind, "label": v.read_string(t, a[0]) if a.size() > 0 else "", "parts": []})
			return null
	for pair in [["BEGIN_TEXT_COMMAND_DISPLAY_HELP", "help"], ["BEGIN_TEXT_COMMAND_PRINT", "subtitle"],
			["BEGIN_TEXT_COMMAND_THEFEED_POST", "feed"], ["BEGIN_TEXT_COMMAND_DISPLAY_TEXT", "text"],
			["BEGIN_TEXT_COMMAND_IS_THIS_HELP_MESSAGE_BEING_DISPLAYED", "help_query"],
			["BEGIN_TEXT_COMMAND_SCALEFORM_STRING", "scaleform_string"], ["BEGIN_TEXT_COMMAND_GET_SCREEN_WIDTH_OF_DISPLAY_TEXT", "width"],
			["BEGIN_TEXT_COMMAND_SET_BLIP_NAME", "blip_name"], ["BEGIN_TEXT_COMMAND_IS_MESSAGE_DISPLAYED", "message_query"],
			["BEGIN_TEXT_COMMAND_GET_NUMBER_OF_LINES_FOR_STRING", "lines"]]:
		vm.register(pair[0], begin_text.call(pair[1]))
	for n in ["ADD_TEXT_COMPONENT_SUBSTRING_TEXT_LABEL", "ADD_TEXT_COMPONENT_SUBSTRING_PLAYER_NAME",
			"ADD_TEXT_COMPONENT_SUBSTRING_KEYBOARD_DISPLAY", "ADD_TEXT_COMPONENT_SUBSTRING_TEXT_LABEL_HASH_KEY"]:
		# label components as {label} / {hash} (the UI looks them up), player names and keyboard text as plain strings
		var nn: String = n
		vm.register(n, func(v, t, a: Array) -> Variant:
			if nn.ends_with("HASH_KEY"):
				text_cmd.parts.push_back({"hash": v.as_int(a[0])})
			elif nn.ends_with("TEXT_LABEL"):
				text_cmd.parts.push_back({"label": v.read_string(t, a[0])})
			else:
				text_cmd.parts.push_back(v.read_string(t, a[0]))
			return null)
	vm.register("ADD_TEXT_COMPONENT_INTEGER", func(v, _t, a: Array) -> Variant:
		text_cmd.parts.push_back(v.as_int(a[0]))
		return null)
	vm.register("ADD_TEXT_COMPONENT_FLOAT", func(v, _t, a: Array) -> Variant:
		text_cmd.parts.push_back(v.as_float(a[0]))
		return null)
	var end_text := func(v, _t, a: Array) -> Variant:
		rec.call("text", {"kind": text_cmd.kind, "label": text_cmd.label, "parts": text_cmd.parts.duplicate(),
			"args": a.map(func(x): return x if not (x is int) or x < YscVm.PTR_MIN else "ptr")})
		return 0
	# a text command ended into a Scaleform method: the method gets the text as its next argument, a {gxt, parts}
	# dictionary the UI resolves through the game's text tables (scripts/ui/gfx_text.gd)
	vm.register("END_TEXT_COMMAND_SCALEFORM_STRING", func(v, t, a: Array) -> Variant:
		method.args.push_back({"gxt": text_cmd.label, "parts": text_cmd.parts.duplicate()})
		return end_text.call(v, t, a))
	# a query, not a display: answered by the UI (the help text on screen), no event (main and taxi ask every frame)
	vm.register("END_TEXT_COMMAND_IS_THIS_HELP_MESSAGE_BEING_DISPLAYED", func(_v, _t, _a: Array) -> Variant:
		return ask.call("IS_THIS_HELP_MESSAGE_BEING_DISPLAYED", [text_cmd.label, text_cmd.parts.duplicate()], 0))
	for n in ["END_TEXT_COMMAND_DISPLAY_HELP", "END_TEXT_COMMAND_DISPLAY_TEXT", "END_TEXT_COMMAND_SET_BLIP_NAME"]:
		vm.register(n, end_text)
	# a feed post answers its notification id (the scripts keep it for THEFEED_REMOVE_ITEM; cheat_controller's ring)
	var feed_next := [1]
	var end_feed := func(v, _t, a: Array) -> Variant:
		var id: int = feed_next[0]
		feed_next[0] += 1
		rec.call("text", {"kind": text_cmd.kind, "label": text_cmd.label, "parts": text_cmd.parts.duplicate(), "id": id,
			"args": a.map(func(x): return x if not (x is int) or x < YscVm.PTR_MIN else "ptr")})
		return id
	for n in ["END_TEXT_COMMAND_THEFEED_POST_TICKER", "END_TEXT_COMMAND_THEFEED_POST_MESSAGETEXT"]:
		vm.register(n, end_feed)
	# printed messages (objectives, subtitles): the host keeps each label until its duration runs out, so
	# scripts asking whether their objective is on screen get an answer without a UI (armenian2 waits for
	# "Search the garages" to show before it moves on); the UI's own answer wins when there is one
	var printed := {}  # label -> game time (ms) it shows until
	vm.register("END_TEXT_COMMAND_PRINT", func(v, t, a: Array) -> Variant:
		if a.size() > 1 and v.as_int(a[1]) != 0:
			printed.clear()  # printed immediately: it replaces what was showing
		printed[text_cmd.label] = int(v.time_ms) + maxi(v.as_int(a[0]) if a.size() > 0 else 0, 0)
		return end_text.call(v, t, a))
	var shown := func(v, label: String) -> bool:
		return printed.has(label) and int(printed[label]) > int(v.time_ms)
	vm.register("END_TEXT_COMMAND_IS_MESSAGE_DISPLAYED", func(v, _t, _a: Array) -> Variant:
		return ask.call("IS_THIS_MESSAGE_DISPLAYED", [text_cmd.label], 1 if shown.call(v, text_cmd.label) else 0))
	vm.register("CLEAR_THIS_PRINT", func(v, t, a: Array) -> Variant:
		printed.erase(v.read_string(t, a[0]))
		return null)
	# the text's measures with the current SET_TEXT_* state and the game's fonts (ScriptDraw.measure: the shop menus
	# size their boxes and right-align their counts by them); 0.1 / one line without ScriptDraw
	vm.register("END_TEXT_COMMAND_GET_SCREEN_WIDTH_OF_DISPLAY_TEXT", func(v, _t, _a: Array) -> Variant:
		var sd = ScriptDraw.of(host)
		return v.f32(float(sd.measure("width", text_cmd.label, text_cmd.parts.duplicate())) if sd != null else 0.1))
	vm.register("END_TEXT_COMMAND_GET_NUMBER_OF_LINES_FOR_STRING", func(v, _t, a: Array) -> Variant:
		var sd = ScriptDraw.of(host)
		return int(sd.measure("lines", text_cmd.label, text_cmd.parts.duplicate(), v.as_float(a[0]))) if sd != null else 1)
	vm.register("DOES_TEXT_LABEL_EXIST", func(v, t, a: Array) -> Variant:
		var label: String = v.read_string(t, a[0])
		# the host knows the blocks scripts loaded (REQUEST_ADDITIONAL_TEXT: a phone call's lines are in its own block);
		# the UI's answer (GfxScriptBridge) reads the global table only, so it only adds to a "no"
		if host != null and host.has_text_label(label):
			return 1
		return ask.call("DOES_TEXT_LABEL_EXIST", [label], 0))
	vm.register("IS_MESSAGE_BEING_DISPLAYED", func(v, _t, _a: Array) -> Variant:
		var any := false
		for l in printed:
			any = any or shown.call(v, l)
		return ask.call("IS_MESSAGE_BEING_DISPLAYED", [], 1 if any else 0))
	for n in ["IS_HELP_MESSAGE_BEING_DISPLAYED", "IS_HELP_MESSAGE_ON_SCREEN", "IS_PAUSE_MENU_ACTIVE"]:
		var q: String = n
		vm.register(n, func(_v, _t, _a: Array) -> Variant: return ask.call(q, [], 0))
	vm.register("IS_SUBTITLE_PREFERENCE_SWITCHED_ON", func(_v, _t, _a: Array) -> Variant: return 0)

	# -- minimap fog of war and the pause menu (the frontend owns them)
	for spec in [["SET_MINIMAP_HIDE_FOW", "b"], ["SET_MINIMAP_FOW_DO_NOT_UPDATE", "b"], ["SET_MINIMAP_FOW_REVEAL_COORDINATE", "fff"],
			["CLEAR_MINIMAP_FOW", ""], ["ACTIVATE_FRONTEND_MENU", "ibi"], ["SET_FRONTEND_ACTIVE", "b"]]:
		var kind: String = spec[0]
		var types: String = spec[1]
		vm.register(kind, func(v, _t, a: Array) -> Variant:
			rec.call("hud", {"call": kind, "args": _typed(v, a, types)})
			return null)
	for n in ["CLEAR_HELP", "CLEAR_ALL_HELP_MESSAGES", "CLEAR_PRINTS", "CLEAR_SMALL_PRINTS", "HIDE_HUD_AND_RADAR_THIS_FRAME",
			"DISPLAY_HUD", "DISPLAY_RADAR", "HIDE_HELP_TEXT_THIS_FRAME", "THEFEED_HIDE_THIS_FRAME"]:
		var kind: String = n
		vm.register(n, func(v, _t, a: Array) -> Variant:
			if kind == "CLEAR_PRINTS" or kind == "CLEAR_SMALL_PRINTS":
				printed.clear()
			if not kind.ends_with("THIS_FRAME"):
				rec.call("hud", {"call": kind, "args": a.map(func(x): return v.as_int(x) if x is int and x < YscVm.PTR_MIN else x)})
			return null)

	# -- blips
	# blip handles live in their own range (entities start at 0x100): a native misnamed as an entity one can then
	# never hit an entity through a blip slot (prologue1's hostages were deleted that way)
	var next_blip := [BLIP_HANDLE_BASE]
	for n in ["ADD_BLIP_FOR_COORD", "ADD_BLIP_FOR_ENTITY", "ADD_BLIP_FOR_RADIUS", "ADD_BLIP_FOR_PICKUP"]:
		var kind: String = n
		vm.register(n, func(v, t, a: Array) -> Variant:
			var h: int = next_blip[0]
			next_blip[0] += 1
			var data := {"call": kind, "handle": h, "args": a.map(func(x): return x)}
			# which script made it (diagnostics: missions round 24's blip leak)
			if t != null:
				data["script"] = String(v.thread_name(t)) if t is int and v.has_method("thread_name") else String(t.name)
			if kind == "ADD_BLIP_FOR_COORD" or kind == "ADD_BLIP_FOR_RADIUS":
				# float arguments arrive as raw slots: decoded here (the UI read them as huge ints)
				data["pos"] = [v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])]
				if kind == "ADD_BLIP_FOR_RADIUS" and a.size() > 3:
					data["radius"] = v.as_float(a[3])
			elif kind == "ADD_BLIP_FOR_ENTITY" and host != null:
				data["entity"] = v.as_int(a[0])   # the UI follows the entity
				var ent: Node3D = host.entity(v.as_int(a[0]))
				if ent != null:
					data["pos"] = NativesWorld.to_gta(NativesWorld.gpos(ent))
			rec.call("blip_add", data)
			# the blip's place (GET_BLIP_COORDS): a coordinate blip's point, an entity blip's entity (followed)
			if kind == "ADD_BLIP_FOR_ENTITY":
				host.blips[h] = v.as_int(a[0])
			elif data.has("pos"):
				host.blips[h] = Vector3(float(data.pos[0]), float(data.pos[1]), float(data.pos[2]))
			else:
				host.blips[h] = true
			return h)
	# blip setters: {handle, call, args (after the handle)}; types per argument (i int, f float, b bool)
	for spec in [["SET_BLIP_SPRITE", "i"], ["SET_BLIP_COLOUR", "i"], ["SET_BLIP_SCALE", "f"], ["SET_BLIP_COORDS", "fff"],
			["SET_BLIP_ROTATION", "i"], ["SET_BLIP_DISPLAY", "i"], ["SET_BLIP_AS_SHORT_RANGE", "b"], ["SET_BLIP_PRIORITY", "i"],
			["SET_BLIP_ALPHA", "i"], ["SHOW_HEADING_INDICATOR_ON_BLIP", "b"], ["SET_BLIP_ROUTE", "b"], ["SET_BLIP_ROUTE_COLOUR", "i"],
			["SET_BLIP_FLASHES", "b"], ["SET_BLIP_AS_FRIENDLY", "b"], ["SET_BLIP_CATEGORY", "i"], ["SET_BLIP_HIGH_DETAIL", "b"]]:
		var kind: String = spec[0]
		var types: String = spec[1]
		vm.register(kind, func(v, _t, a: Array) -> Variant:
			var bh: int = v.as_int(a[0])
			if kind == "SET_BLIP_ALPHA":
				blip_alpha[bh] = v.as_int(a[1])
			if kind == "SET_BLIP_COORDS" and host.blips.has(bh):
				host.blips[bh] = Vector3(v.as_float(a[1]), v.as_float(a[2]), v.as_float(a[3]))
			rec.call("blip_set", {"call": kind, "handle": bh, "args": _typed(v, a.slice(1), types)})
			return null)
	# GET_BLIP_COORDS (blip) -> vector: where the blip is (missions round 24). Unbound (the scripts call it by the
	# unnamed hash 0x3CF9D442F2C902BD, pinned in natives_pins) it read (0, 0, 0): vehicle_gen_controller 0x8EF compares it
	# with the point it blipped (the player's last vehicle by Michael's house, g79127.f_584) within 0.5 m, so it removed
	# and re-added that blip every frame (0xA3C / 0xC04)
	vm.register("GET_BLIP_COORDS", func(v, _t, a: Array) -> Variant:
		var b = host.blips.get(v.as_int(a[0]))
		var g := Vector3.ZERO
		if b is Vector3:
			g = b
		elif b is int and host.entity(b) != null:
			var e = NativesWorld.to_gta(NativesWorld.gpos(host.entity(b)))
			g = Vector3(e[0], e[1], e[2])
		return [v.f32(g.x), v.f32(g.y), v.f32(g.z)])
	vm.register("DOES_BLIP_EXIST", func(v, _t, a: Array) -> Variant: return 1 if host.blips.has(v.as_int(a[0])) else 0)
	# (blip) -> int: its alpha (missions round 31: chinese2's petrol trail hides each point's blip as it is poured,
	# SET_BLIP_ALPHA 0, and counts a point poured only while its blip still shows, GET_BLIP_ALPHA > 0, 0x103F1)
	if not OLD_BLIP_ALPHA:
		vm.register("GET_BLIP_ALPHA", func(v, _t, a: Array) -> Variant:
			var bh: int = v.as_int(a[0])
			return int(blip_alpha.get(bh, 255)) if host.blips.has(bh) else 0)
	vm.register("REMOVE_BLIP", func(v, t, a: Array) -> Variant:
		var h: int = v.as_int(v.load_ptr(t, a[0]))
		host.blips.erase(h)
		blip_alpha.erase(h)
		rec.call("blip_remove", {"handle": h})
		v.store_ptr(t, a[0], 0)
		return null)

	# -- screen fades and loading screen (the frontend owns them)
	# faded in / out only while no fade the other way has started (DO_SCREEN_FADE_OUT ends "faded in" at once: carmod_shop
	# fades out and, in the same frame once the car is in the garage, back in only while the screen no longer reads faded
	# in, 0x1EB824 / 0x1EBEEF; the screen stayed black through the rest of family1)
	vm.register("IS_SCREEN_FADED_OUT", func(_v, _t, _a: Array) -> Variant: return 1 if host.fade_level >= 1.0 and host.fading() >= 0 else 0)
	vm.register("IS_SCREEN_FADED_IN", func(_v, _t, _a: Array) -> Variant: return 1 if host.fade_level <= 0.0 and host.fading() <= 0 else 0)
	# a timed fade is under way until it reaches its level (DO_SCREEN_FADE_* with a duration; 0 ms jumps at once)
	vm.register("IS_SCREEN_FADING_OUT", func(_v, _t, _a: Array) -> Variant: return 1 if host.fading() > 0 else 0)
	vm.register("IS_SCREEN_FADING_IN", func(_v, _t, _a: Array) -> Variant: return 1 if host.fading() < 0 else 0)
	vm.register("DO_SCREEN_FADE_OUT", func(v, _t, a: Array) -> Variant:
		host.fade_to(1.0, v.as_int(a[0]))
		return null)
	vm.register("DO_SCREEN_FADE_IN", func(v, _t, a: Array) -> Variant:
		host.fade_to(0.0, v.as_int(a[0]))
		return null)
	vm.register("SHUTDOWN_LOADING_SCREEN", func(_v, _t, _a: Array) -> Variant:
		rec.call("frontend", {"call": "SHUTDOWN_LOADING_SCREEN"})
		return null)
	vm.register("GET_IS_LOADING_SCREEN_ACTIVE", func(_v, _t, _a: Array) -> Variant: return 0)

## Arguments decoded by a type string (i int, f float, b bool); extra arguments stay ints.
static func _typed(v, a: Array, types: String) -> Array:
	var out := []
	for k in a.size():
		var ty := types[k] if k < types.length() else "i"
		match ty:
			"f": out.push_back(v.as_float(a[k]))
			"b": out.push_back(v.as_int(a[k]) != 0)
			_: out.push_back(v.as_int(a[k]))
	return out
