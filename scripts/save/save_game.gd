class_name SaveGame
extends RefCounted
## Story saves in our own format (not Rockstar's savegame files): one JSON file per slot in user://saves
## (`autosave` and `1` .. `15`, as the game's 15 manual slots and its autosave slot), written atomically.
##
## What a save holds:
##  * globals: every field the story scripts register to save (SaveRegistry: g_114963's 38,594-slot block, the flow's
##    strands and mission flags, the characters' saved state with their weapons, ammo and outfits as the scripts
##    store them, owned vehicles, ...), as runs of global slots and their raw values (zstd + base64);
##  * what the game keeps outside the scripts: the stats (money is SPn_TOTAL_CASH), the clock and date, the weather,
##    the player's character, place, heading, health, armour and weapons, and SET_FADE_IN_AFTER_LOAD;
##  * meta: format version, the scripts' fingerprint (a save is only loaded into the scripts it was made with: the
##    globals' layout is theirs), the time of saving, the last mission passed (the slot's title).
##
## Loading (`--load=<slot>` / `--continue`, the start picker's Continue and Load Game): SaveGame.begin_load before the
## host is added (the character), SaveGame.finish_load after (clock, weather, stats, the player's state and place),
## then host.boot(): the scripts boot as on any launch and get their globals back at STOP_SAVE_DATA (SaveRegistry),
## before startup -> main read them, so the flow continues where the save was made.

const FORMAT := 1
const DIR := "user://saves"
const EXT := ".qcsave"
const AUTOSAVE := "autosave"
const MANUAL_SLOTS := 15
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
## flow globals (build 1.0.3889.0; FORMATS "Story flow round 1"): the last passed mission's flow index, the flow
## mission table (count, then 34 fields per mission: 0..3 the script name, 8 the mission's text key)
const G_LAST_PASSED := 80602
const G_FLOW_MISSIONS := 93249
const FLOW_FIELDS := 34
## scripts whose layout the saved globals follow (their fingerprint is part of a save)
const FINGERPRINT_SCRIPTS := ["startup", "standard_global_reg", "flow_controller", "main"]

static var dir_override := ""

## `--save-dir=<path>` (checks: a scratch folder) or dir_override (tests) instead of user://saves
static func dir() -> String:
	if dir_override == "":
		for a in OS.get_cmdline_user_args():
			if a.begins_with("--save-dir="):
				dir_override = a.trim_prefix("--save-dir=")
	return dir_override if dir_override != "" else DIR

static func slot_path(slot: String) -> String:
	return "%s/%s%s" % [dir(), slot, EXT]

static func slots() -> PackedStringArray:
	var out := PackedStringArray([AUTOSAVE])
	for i in MANUAL_SLOTS:
		out.append(str(i + 1))
	return out

# -- launch arguments -----------------------------------------------------------------------------------------------

## The slot `--load=<slot>` names, the latest save's for `--continue` ("" when neither, or no save to continue).
static func requested(args: PackedStringArray) -> String:
	for a in args:
		if a.begins_with("--load="):
			return a.trim_prefix("--load=").strip_edges()
		if a == "--continue":
			return latest()
	return ""

## The save the arguments ask to load, {} for none. A slot that is missing or cannot be loaded is logged as an error and
## the story starts as a new game.
static func load_requested(args: PackedStringArray) -> Dictionary:
	var asked := false
	for a in args:
		asked = asked or a.begins_with("--load=") or a == "--continue"
	var slot := requested(args)
	if slot == "":
		if asked:
			push_error("[save] no save to load (%s): a new game" % dir())
		return {}
	var s := read(slot)
	if s.is_empty() or s.has("error"):
		push_error("[save] slot %s cannot be loaded (%s): a new game" % [slot, s.get("error", "no such save")])
		return {}
	return s

# -- files ------------------------------------------------------------------------------------------------------------

## Atomic write: the new file is written and flushed beside the old one, the old one moved aside, the new one moved in,
## then the old one removed. A crash leaves the old save (or its .bak, which read() falls back on), never half a file.
static func write_file(slot: String, data: Dictionary) -> Error:
	DirAccess.make_dir_recursive_absolute(dir())
	var path := slot_path(slot)
	var tmp := path + ".tmp"
	var bak := path + ".bak"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(data))
	f.flush()
	var err := f.get_error()
	f.close()
	if err != OK:
		DirAccess.remove_absolute(tmp)
		return err
	if FileAccess.file_exists(path):
		if FileAccess.file_exists(bak):
			DirAccess.remove_absolute(bak)
		err = DirAccess.rename_absolute(path, bak)
		if err != OK:
			return err
	err = DirAccess.rename_absolute(tmp, path)
	if err != OK:
		DirAccess.rename_absolute(bak, path)
		return err
	if FileAccess.file_exists(bak):
		DirAccess.remove_absolute(bak)
	return OK

## A slot's save, {} when there is none or it cannot be read; {"error": ...} with the meta when it exists but cannot be
## loaded (another format or other scripts).
static func read(slot: String, check := true) -> Dictionary:
	var path := slot_path(slot)
	if not FileAccess.file_exists(path):
		if FileAccess.file_exists(path + ".bak"):
			path += ".bak"  # a write interrupted after moving the old save aside
		else:
			return {}
	var j := JSON.new()  # (not JSON.parse_string: a corrupt slot is reported by read(), not logged as an engine error)
	var d: Variant = j.data if j.parse(FileAccess.get_file_as_string(path)) == OK else null
	if not d is Dictionary or not (d as Dictionary).has("format"):
		return {"slot": slot, "error": "unreadable save file"}
	var s: Dictionary = d
	s["slot"] = slot
	if check:
		var why := incompatible(s)
		if why != "":
			s["error"] = why
	return s

static func delete(slot: String) -> void:
	for p in [slot_path(slot), slot_path(slot) + ".bak", slot_path(slot) + ".tmp"]:
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)

## Why a save cannot be loaded here ("" when it can).
static func incompatible(s: Dictionary) -> String:
	var fmt := int(s.get("format", 0))
	if fmt != FORMAT:
		return "save format %d, this build reads %d" % [fmt, FORMAT]
	var fp := fingerprint()
	if fp != "" and str(s.get("scripts", "")) != fp:
		return "made with other story scripts"
	return ""

static var _fp := ""
## The story scripts' fingerprint: the sizes and MD5s of the scripts whose globals a save follows.
static func fingerprint() -> String:
	if _fp != "":
		return _fp
	var parts := PackedStringArray()
	for n in FINGERPRINT_SCRIPTS:
		var p := "%s/%s.qsc" % [ScriptHost.SCRIPT_DIR, n]
		if not FileAccess.file_exists(p):
			return ""
		parts.append("%s:%s" % [n, FileAccess.get_md5(p)])
	_fp = "|".join(parts).md5_text()
	return _fp

## Every slot's meta, newest first: [{slot, saved_at, title, error?}].
static func list() -> Array:
	var out: Array = []
	for slot in slots():
		var s := read(slot)
		if s.is_empty():
			continue
		var m: Dictionary = s.get("meta", {}).duplicate()
		m["slot"] = slot
		if s.has("error"):
			m["error"] = s["error"]
		out.append(m)
	out.sort_custom(func(a, b): return int(a.get("saved_at", 0)) > int(b.get("saved_at", 0)))
	return out

## the game's texts, known by hash: "Autosave", "Empty Slot" (INFERRED which of the build's strings the menus use)
const TXT_AUTOSAVE := "54f18f9a"
const TXT_EMPTY_SLOT := "01c45cde"

static func _text_hash(h: String, fallback: String) -> String:
	var t := GfxText._table("global")
	return str(t.get_text(h, fallback)) if t.has(h) else fallback

## A slot's name in the menus: "Autosave" or its number.
static func slot_name(slot: String) -> String:
	return _text_hash(TXT_AUTOSAVE, "Autosave") if slot == AUTOSAVE else slot

## When a save was made, as the menus show it (local time, MM/DD/YY HH:MM:SS; INFERRED format).
static func saved_on(meta: Dictionary) -> String:
	var at := int(meta.get("saved_at", 0))
	if at <= 0:
		return ""
	var d := Time.get_datetime_dict_from_unix_time(at + int(Time.get_time_zone_from_system().get("bias", 0)) * 60)
	return "%02d/%02d/%02d %02d:%02d:%02d" % [d.month, d.day, d.year % 100, d.hour, d.minute, d.second]

## A slot's row in the save menu / Load Game list: [left "<slot> - <last mission>", right the time of saving]; an empty
## slot "<n> - Empty Slot" (INFERRED wording).
static func row_texts(slot: String, meta: Dictionary, empty := false) -> Array:
	if empty:
		return ["%s - %s" % [slot_name(slot), _text_hash(TXT_EMPTY_SLOT, "Empty Slot")], ""]
	var title := str(meta.get("title", ""))
	return ["%s - %s" % [slot_name(slot), title] if title != "" else slot_name(slot), saved_on(meta)]

## The newest loadable save's slot ("" = none).
static func latest() -> String:
	for m in list():
		if not m.has("error"):
			return str(m["slot"])
	return ""

# -- capture ----------------------------------------------------------------------------------------------------------

## Hooks the host's registry to write saves (DO_AUTO_SAVE, the save menu).
static func attach(host: Node) -> void:
	var reg := SaveRegistry.of(host)
	if reg == null:
		return
	reg.writer = func(kind: String, slot: String) -> bool:
		var err := save(host, slot, kind)
		if err != OK:
			push_error("[save] writing slot %s failed (%d)" % [slot, err])
		return err == OK

## Writes the host's state to a slot.
static func save(host: ScriptHost, slot: String, kind := "manual") -> Error:
	var t0 := Time.get_ticks_usec()
	var data := capture(host, kind)
	var err := write_file(slot, data)
	print("[save] slot %s (%s): %s, %d slots of globals, %.1f ms" % [slot, kind, "ok" if err == OK else "error %d" % err,
		int(data.get("meta", {}).get("global_slots", 0)), (Time.get_ticks_usec() - t0) / 1000.0])
	return err

static func capture(host: ScriptHost, kind := "manual") -> Dictionary:
	var reg := SaveRegistry.of(host)
	var globals := {}
	var nslots := 0
	if reg != null:
		for base in reg.blocks:
			var runs := reg.runs(base)
			var values := PackedInt64Array()
			for r in runs:
				values.append_array(_globals(host, int(r[0]), int(r[1])))
			nslots += values.size()
			globals[str(base)] = {"size": int(reg.blocks[base]["size"]), "runs": runs, "data": _pack(values)}
	var stats := {}
	for k in host.stats:
		stats[str(k)] = host.stats[k]
	var p := {"model": host.player_model}
	var pl: Node3D = host.player
	if pl != null:
		p["pos"] = NativesWorld.to_gta(NativesWorld.gpos(pl))
		p["yaw"] = NativesWorld.gyaw(pl)
	var st: Dictionary = host.entity_state(host.player_handle()) if pl != null else {}
	for k in ["health", "max_health", "armour", "weapon"]:
		if st.has(k):
			p[k] = st[k]
	var weapons := {}
	for w in st.get("weapons", {}):
		weapons[str(w)] = st["weapons"][w]
	p["weapons"] = weapons
	var weather := {}
	var w = host.weather
	if w != null:
		weather = {"cur": w.cur, "nxt": w.nxt, "blend": w.blend, "forced": w.forced}
	var last := last_mission(host)
	return {
		"format": FORMAT,
		"scripts": fingerprint(),
		"meta": {"saved_at": int(Time.get_unix_time_from_system()), "kind": kind, "title": last.get("title", ""),
			"mission": last.get("script", ""), "character": host.player_model, "global_slots": nslots,
			"clock": "%02d:%02d" % [int(host.clock_minutes() / 60.0) % 24, int(host.clock_minutes()) % 60],
			"date": host.clock_date.duplicate()},
		"globals": globals,
		"stats": stats,
		"clock": {"minutes": host.clock_minutes(), "day": host.clock_day, "date": host.clock_date.duplicate()},
		"weather": weather,
		"player": p,
		"fade_in_after_load": reg.fade_in_after_load if reg != null else true,
	}

static func _globals(host: ScriptHost, from: int, count: int) -> PackedInt64Array:
	if host.native_vm:
		return host.vm.globals_range(from, count)
	# GDScript VM (tests only: the game runs the native VM): ints as they are, floats as their f32 bits (a load into the
	# GDScript VM gets those bits back as ints)
	var out := PackedInt64Array()
	for i in count:
		var x: Variant = host.vm.globals[from + i] if from + i < host.vm.globals.size() else 0
		out.append(PackedFloat32Array([x]).to_byte_array().decode_u32(0) if x is float else int(x))
	return out

static func _pack(values: PackedInt64Array) -> String:
	var raw := values.to_byte_array()
	return "%d:%s" % [raw.size(), Marshalls.raw_to_base64(raw.compress(FileAccess.COMPRESSION_ZSTD))]

static func _unpack(s: String) -> PackedInt64Array:
	var n := int(s.get_slice(":", 0))
	var raw := Marshalls.base64_to_raw(s.get_slice(":", 1)).decompress(n, FileAccess.COMPRESSION_ZSTD)
	return raw.to_int64_array()

## The last mission the flow booked as passed (g80602, its flow index): its script and its title (the game's M_<key>).
static func last_mission(host: ScriptHost) -> Dictionary:
	if not host.native_vm:
		return {}
	var gv := func(i: int) -> int: return host.vm.as_int(host.vm.global_raw(i))
	var idx: int = gv.call(G_LAST_PASSED)
	if idx < 0 or idx >= gv.call(G_FLOW_MISSIONS):
		return {}
	var base := G_FLOW_MISSIONS + 1 + idx * FLOW_FIELDS
	var script := _label(PackedInt64Array([gv.call(base), gv.call(base + 1), gv.call(base + 2), gv.call(base + 3)]))
	var key := _label(PackedInt64Array([gv.call(base + 8)]))
	var title := GfxText.raw("M_" + key) if key != "" else ""
	return {"script": script, "key": key, "title": title if title != "" else script}

static func _label(words: PackedInt64Array) -> String:
	var b := words.to_byte_array()
	var end := b.find(0)
	return (b.slice(0, end) if end >= 0 else b).get_string_from_ascii()

# -- load -----------------------------------------------------------------------------------------------------------

## Before the host is added to the tree (the player's ped registers with the saved character): the character, and the
## globals the registry puts back at STOP_SAVE_DATA.
static func begin_load(host: ScriptHost, s: Dictionary) -> void:
	host.player_model = str(s.get("player", {}).get("model", host.player_model))
	var reg := SaveRegistry.attach(host)
	var pend := {}
	var g: Dictionary = s.get("globals", {})
	for base in g:
		pend[base] = {"runs": g[base].get("runs", []), "values": _unpack(str(g[base].get("data", "0:")))}
	reg.pending = pend
	reg.booted_from_save = true
	reg.fade_in_after_load = bool(s.get("fade_in_after_load", true))
	var pl: Dictionary = s.get("player", {})
	var pos: Array = pl.get("pos", [])
	if pos.size() == 3:
		reg.load_pos = Vector3(float(pos[0]), float(pos[1]), float(pos[2]))
	reg.load_heading = fposmod(rad_to_deg(float(pl.get("yaw", 0.0))), 360.0)
	print("[save] loading slot %s (%s, %s): %d blocks" % [s.get("slot", "?"), s.get("meta", {}).get("title", ""),
		Time.get_datetime_string_from_unix_time(int(s.get("meta", {}).get("saved_at", 0))), pend.size()])

## After the host is in the tree (natives installed, the player registered), before host.boot(): what the game keeps
## outside the scripts.
static func finish_load(host: ScriptHost, s: Dictionary) -> void:
	for k in s.get("stats", {}):
		host.stats[int(k)] = int(s["stats"][k])
	var c: Dictionary = s.get("clock", {})
	if not c.is_empty():
		var m := float(c.get("minutes", 12.0 * 60.0))
		host.set_clock(int(m / 60.0), int(m) % 60, int(fmod(m, 1.0) * 60.0))
		host.clock_day = int(c.get("day", 0))
		var date: Array = c.get("date", host.clock_date)
		host.clock_date = [int(date[0]), int(date[1]), int(date[2])] if date.size() == 3 else host.clock_date
	var w = host.weather
	var ws: Dictionary = s.get("weather", {})
	if w != null and not ws.is_empty():
		if str(ws.get("forced", "")) != "":
			w.set_weather(str(ws["forced"]), 0.0)
		else:
			w.cur = str(ws.get("cur", w.cur))
			w.nxt = str(ws.get("nxt", w.nxt))
			w.blend = float(ws.get("blend", 0.0))
	var p: Dictionary = s.get("player", {})
	if host.player != null:
		var st := host.entity_state(host.player_handle())
		for k in ["health", "max_health", "armour", "weapon"]:
			if p.has(k):
				st[k] = int(p[k])
		var weapons := {}
		for k in p.get("weapons", {}):
			weapons[int(k)] = int(p["weapons"][k])
		if not weapons.is_empty():
			st["weapons"] = weapons
		var pos: Array = p.get("pos", [])
		if pos.size() == 3:
			var at := NativesWorld.to_godot(float(pos[0]), float(pos[1]), float(pos[2]))
			var wd = host.world
			if wd != null and wd.has_method("teleport_to"):
				wd.teleport_to(at, rad_to_deg(float(p.get("yaw", 0.0))))
			else:
				NativesWorld.set_gpos(host.player, at)
				NativesWorld.set_gyaw(host.player, float(p.get("yaw", 0.0)))
	# SET_FADE_IN_AFTER_LOAD(false): the scripts fade in themselves
	host.fade_level = 0.0 if bool(s.get("fade_in_after_load", true)) else 1.0
