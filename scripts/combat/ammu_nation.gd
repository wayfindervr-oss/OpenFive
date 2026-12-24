class_name AmmuNation
extends Node2D
## Ammu-Nation (combat d3): the game's gun shop in story mode. Prices are the gun shop script's own
## (gunclub_shop.ysc, story-mode branch; converter/weapon_shop.py -> gamedata/weapons/shop.json), the stores
## are the map's Ammu-Nation interiors (v_gun / v_gun2), the texts the game's (gun_mnu and global text:
## GS_TITLE_0 "WEAPONS", the category names, GS_TITLE_1 "~a~ UPGRADES", GS_BUY_A "~a~ x ~1~", GS_BUY_AF
## "Full ammo", GS_COST "$~1~", GSM_* messages), the sprites the game's (ShopUI_Title_GunClub banner,
## CommonMenu shop_tick_icon / shop_arrows_upanddown).
##
## The menu is drawn here on the HUD stage (1280 x 720). The game's script draws it with DRAW_RECT /
## DRAW_SPRITE / text natives whose names the script tools have not resolved, so the layout below (position,
## widths, row height, colours, text size) is INFERRED from the game's shop menus as seen in play, and the
## category order and grouping (weapon groups -> the gun_mnu category names) are INFERRED too: to fit against
## the bar captures (FORMATS.md "Ammu-Nation").
##
## Pages: WEAPONS (categories) -> a category (its weapons: name, price or the owned tick) -> a weapon's
## UPGRADES (ammo: "Rounds x <clip>" at the script's ammo price per clip (INFERRED quantity), "Full ammo",
## then its components with their prices; owned ones ticked, the equipped one marked).
## Buying spends PlayerWeapons.cash (-1: not tracked yet, everything is free: FORMATS "Open").

signal closed

const PATH := "res://gamedata/weapons/shop.json"
const TEX := "res://gamedata/weapons/tex"
## layout (stage pixels), FITTED on the bar capture combat2_shop_pillbox (1760 x 990, x 0.7273 to the stage): the
## menu spans x 27..423 px, the banner y 15..113, the subtitle 113..148, rows every 34.4 px
const X0 := 19.6
const Y0 := 10.9
const W := 288.0
const BANNER_H := 71.3
const ROW_H := 25.0
const MAX_ROWS := 10
const TEXT_PX := 14.0   ## FITTED: "Extended Clip" spans 121 x 17 px on the 1760-wide capture (ours at 17: 148 x 21)
const BG := Color(0, 0, 0, 0.63)
const SEL := Color(0.94, 0.94, 0.94, 1.0)
## categories: (gun_mnu text keys of the page title and the row name -- the table's hashed keys: these labels are
## not among the script's strings --, weapon groups) in the order shown (INFERRED order and grouping)
const CATEGORIES := [["8c77040b", "12278a58", ["GROUP_MELEE"]], ["0c898432", "20c5a794", ["GROUP_PISTOL", "GROUP_STUNGUN"]],
	["3f1ae954", "2e7f4307", ["GROUP_SMG", "GROUP_MG"]], ["d5ba9695", "fa765b26", ["GROUP_SHOTGUN"]],
	["e3eb32f6", "ec0bbe51", ["GROUP_RIFLE"]], ["7a4bdfb5", "0598716a", ["GROUP_SNIPER"]],
	["1bf722f1", "96db13f1", ["GROUP_HEAVY"]], ["1c2472d1", "2e588ef3", ["GROUP_THROWN"]]]
const TEXT_DIR := "res://gamedata/ui/text"
## stats panel (FITTED on the capture: labels at the row's left, bars at x 217..386 px = X0 + 138 .. + 261 stage)
const STAT_KEYS := [["PM_DAMAGE", "HudDamage"], ["PM_FIRERATE", "HudSpeed"], ["PM_ACCURACY", "HudAccuracy"], ["PM_RANGE", "HudRange"]]
const BAR_X := 138.0
const BAR_W := 123.0
const BAR_SEGS := 5
const PANEL_BG := Color(0, 0, 0, 0.8)

static var _doc: Dictionary = {}
var weapons: PlayerWeapons
var open := false
var stack: Array = []       ## pages: {kind, title, rows: [{label, right, tick, action, ...}], sel, top}
var message := ""
var _font: GfxFont
var _tex: Dictionary = {}

static func data() -> Dictionary:
	if _doc.is_empty() and FileAccess.file_exists(PATH):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
		if d is Dictionary:
			_doc = d
	return _doc

static func exists() -> bool:
	return FileAccess.file_exists(PATH)

## The store the point (Godot world) is in, or {}.
## Headset round 11-02: the store's box is its main room's world AABB, axis-aligned, so a store turned 45 deg (Paleto
## Bay's v_gun2#6) reached ~4 m out into the street and the menu opened at the shut front door. Inside now means
## inside a room of the shop's MLO (its local box) and behind every portal to the outside (the room's door and window
## planes), from the pack's interiors index (ScriptHost.streamed_interiors); the AABB stays the test for a store the
## index lacks.
static func store_at(p: Vector3) -> Dictionary:
	for s in data().get("stores", []):
		var bb: Array = s.get("aabb", [])
		if bb.size() == 2:
			var lo := Vector3(bb[0][0], bb[0][1], bb[0][2])
			var hi := Vector3(bb[1][0], bb[1][1], bb[1][2])
			if p.x >= lo.x and p.x <= hi.x and p.y >= lo.y - 1.0 and p.y <= hi.y and p.z >= lo.z and p.z <= hi.z:
				var e := _interior(str(s.get("id", "")))
				if e.is_empty() or inside_rooms(e, p):
					return s
	return {}

static var _interiors_by_id: Dictionary = {}
static func _interior(id: String) -> Dictionary:
	if _interiors_by_id.is_empty():
		for e in ScriptHost.streamed_interiors():
			if e is Dictionary:
				_interiors_by_id[str(e.get("id", ""))] = e
		_interiors_by_id["_"] = {}   # (loaded once, even when the index is absent)
	return _interiors_by_id.get(id, {})

## Whether a Godot world point is inside an interior entry's rooms (a non-limbo room's local box, 1 m of slack below
## for the player's floor) and on the inner side of each vertical portal that leads out (to the limbo room 0).
static func inside_rooms(e: Dictionary, p: Vector3) -> bool:
	var x: Array = e.get("xf", [])
	if x.size() != 12:
		return true
	var xf := Transform3D(Vector3(x[0], x[1], x[2]), Vector3(x[3], x[4], x[5]), Vector3(x[6], x[7], x[8]), Vector3(x[9], x[10], x[11]))
	var lg := xf.affine_inverse() * p
	var l := Vector3(lg.x, -lg.z, lg.y)   # the MLO's own (GTA) axes, as its room boxes and portals
	var room_in := false
	var room_i := -1
	var centre := Vector3.ZERO
	var rooms: Array = e.get("rooms", [])
	for ri in rooms.size():
		var r: Dictionary = rooms[ri]
		if bool(r.get("limbo", false)):
			continue
		var b: Array = r.get("box", [])
		if b.size() != 2:
			continue
		var lo := Vector3(b[0][0], b[0][1], b[0][2])
		var hi := Vector3(b[1][0], b[1][1], b[1][2])
		if l.x >= lo.x and l.x <= hi.x and l.y >= lo.y and l.y <= hi.y and l.z >= lo.z - 1.0 and l.z <= hi.z:
			room_in = true
			room_i = ri
			centre = (lo + hi) * 0.5
			break
	if not room_in:
		return false
	for pt in e.get("portal_list", []):
		var pf := int(pt.get("from", -1))
		var pto := int(pt.get("to", -1))
		if not ((pf == room_i and pto == 0) or (pto == room_i and pf == 0)):
			continue   # only this room's portals to the outside
		var cs: Array = pt.get("corners", [])
		if cs.size() < 3:
			continue
		var a := Vector3(cs[0][0], cs[0][1], cs[0][2])
		var b2 := Vector3(cs[1][0], cs[1][1], cs[1][2])
		var c := Vector3(cs[2][0], cs[2][1], cs[2][2])
		var n := (b2 - a).cross(c - a)
		if n.length() < 1e-4 or absf(n.normalized().z) > 0.5:
			continue   # a floor / ceiling portal (or degenerate): no side to stand on
		n = n.normalized()
		var inside_sign := signf(n.dot(centre - a))
		if inside_sign != 0.0 and signf(n.dot(l - a)) != inside_sign:
			return false
	return true

## The revolver round: a weapon delta's DLC weapon (WeaponDeltas) has no row in the story script's price table; its
## price is the DLC pack's shop_weapon.meta item (cost, ammoCost, its components' costs: WeaponData.shop_delta). The
## item's content lock (lockHash, CU_WEP_REVOLVER) is not read, as the story's own per-weapon unlock flags are not
## (`unlocked` below): every priced weapon is sold.
static func price(weapon: String) -> int:
	if mission_gift(weapon):
		return 0
	var r: Dictionary = data().get("weapons", {}).get(weapon, {})
	if r.is_empty():
		r = WeaponData.shop_delta().get(weapon, {})
	return int(r.get("price", -1))

## Missions round 30: the story's mission gifts, as gunclub_shop's story branch prices them. While trevor2 (Nervous
## Ron, "a corporate gift of a rifle, a high powered scope and a suppressor") runs, WEAPON_SNIPERRIFLE is free
## (func 0x0BFE4A) and so are its two components the mission waits on, hashes 3159677559 and 2805810788 (func 0x0AC769;
## trevor2's HAS_PED_GOT_WEAPON_COMPONENT asks for the same two). The running scripts: ScriptHost.live.
## QC_OLD_SHOP_GIFTS=1: no gifts (every item at its price, as before round 30).
const GIFT_COMPONENTS := [3159677559, 2805810788]
static func mission_gift(weapon: String, comp: String = "") -> bool:
	if weapon != "WEAPON_SNIPERRIFLE" or OS.get_environment("QC_OLD_SHOP_GIFTS") == "1":
		return false
	if comp != "" and not (YscVm.joaat(comp.to_lower()) & 0xFFFFFFFF) in GIFT_COMPONENTS:
		return false
	var h: ScriptHost = ScriptHost.live
	return h != null and is_instance_valid(h) and h.script_running("trevor2")

static func ammo_price(weapon: String) -> int:
	var r: Dictionary = data().get("weapons", {}).get(weapon, {})
	if r.is_empty():
		r = WeaponData.shop_delta().get(weapon, {})
	return int(r.get("ammo_price", -1))

## The script's constant x its story-mode multiplier (shop.json component_multiplier: 2.5), rounded half up
## (clip_02 155 -> $388 as the bar capture shows). A delta weapon's components: the shop_weapon.meta cost as it is.
static func component_price(weapon: String, comp: String) -> int:
	if mission_gift(weapon, comp):
		return 0
	if not (data().get("weapons", {}) as Dictionary).has(weapon):
		var dc: Dictionary = (WeaponData.shop_delta().get(weapon, {}) as Dictionary).get("components", {})
		if dc.has(comp):
			return int(dc[comp])
	var p := int((data().get("components", {}).get(weapon, {}) as Dictionary).get(comp, -1))
	return p if p <= 0 else int(floor(p * float(data().get("component_multiplier", 1.0)) + 0.5))

## The story tint rows (gunclub_shop's story table: shop.json "tints", the cheaper table, $100 .. $1,500 --
## converter/weapon_shop.py tint_tables): [{"label" (WM_TINT*), "price", "tint" (the palette row)}] in the menu's
## order. The rows of tint 8 (WM_TINT8: no text in the tables) are left out. Weapons without a palette shader take
## none (melee, thrown).
static func tint_rows() -> Array:
	var t: Array = data().get("tints", [])
	var out: Array = []
	for r in ((t[0] as Array) if not t.is_empty() else []):
		if GfxText.raw(str(r["label"])) != "":
			out.append(r)
	return out

## Rounds bought per ammo row: the bar capture's pistol row reads "Rounds x 24" for its 12-round clip and adds 24
## rounds (FITTED: two clips; the script's quantity is unread). Thrown weapons: one.
static func ammo_quantity(info: Dictionary) -> int:
	return 1 if WeaponData.is_thrown(info) else maxi(1, WeaponData.clip_size(info)) * 2

func _ready() -> void:
	_font = GfxLibrary.font("$Font2")

func _texture(txd: String, name: String) -> Texture2D:
	var k := txd + "/" + name
	if not _tex.has(k):
		var p := TEX.path_join(txd).path_join(name + ".png")
		var img := Image.load_from_file(ProjectSettings.globalize_path(p)) if FileAccess.file_exists(p) else null
		_tex[k] = ImageTexture.create_from_image(img) if img != null else null
	return _tex[k]

func t(label: String) -> String:
	var s := GfxText.raw(label, ["gun_mnu", "global"])
	return s if s != "" else label

# -- pages --------------------------------------------------------------------------------------------------------

func show_shop() -> void:
	open = true
	message = ""
	stack = [_page_root()]
	queue_redraw()

func close_shop() -> void:
	open = false
	stack.clear()
	queue_redraw()
	closed.emit()

## The weapons the story has unlocked in the shop ([] = all). The story's unlock flags are the scripts' (unread):
## a capture of a given save sets them (combat_bar: the 10-14 save's store listed the Pistol alone).
var unlocked: Array = []

func _sellable(w: String) -> bool:
	return price(w) >= 0 and WeaponData.get_info(w).has("glb") and (w in weapons.all_weapons) 		and (unlocked.is_empty() or w in unlocked)

func _page_root() -> Dictionary:
	var rows: Array = []
	# one category unlocked: the game lists its weapons on the WEAPONS page itself (the 10-14 capture: "WEAPONS",
	# the Pistol row; INFERRED rule for when the categories show)
	var cats: Array = []
	for c in CATEGORIES:
		for w in weapons.all_weapons:
			if _sellable(w) and str(WeaponData.get_info(w).get("group", "")) in c[2] and not c in cats:
				cats.append(c)
	if cats.size() == 1:
		var pg := _page_category(cats[0])
		pg["title"] = t("GS_TITLE_0")
		return pg
	for c in CATEGORIES:
		var any := false
		for w in weapons.all_weapons:
			if _sellable(w) and str(WeaponData.get_info(w).get("group", "")) in c[2]:
				any = true
		if any:
			rows.append({"label": t_key(c[1]), "action": "category", "cat": c})
	return {"title": t("GS_TITLE_0"), "rows": rows, "sel": 0, "top": 0}

static var _gun_mnu: Dictionary = {}
## A gun_mnu text by its hashed key (the category names).
func t_key(key: String) -> String:
	if _gun_mnu.is_empty():
		var p := TEXT_DIR.path_join(GfxText.language).path_join("gun_mnu.json")
		if FileAccess.file_exists(p):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
			if d is Dictionary:
				_gun_mnu = d
	return str(_gun_mnu.get(key, key))

func _page_category(c: Array) -> Dictionary:
	var rows: Array = []
	for w in weapons.all_weapons:
		if not _sellable(w) or not str(WeaponData.get_info(w).get("group", "")) in c[2]:
			continue
		var owned: bool = weapons.owns(w)
		rows.append({"label": WeaponData.display_name(w), "right": "" if owned else _cost(price(w)), "tick": owned,
			"action": "weapon", "weapon": w,
			"desc": GfxText.raw(str(WeaponData.get_info(w).get("human_name", "")) + "_DESC")})
	return {"title": t_key(c[0]), "rows": rows, "sel": 0, "top": 0, "cat": c}

func _page_upgrades(w: String) -> Dictionary:
	var rows: Array = []
	var info := WeaponData.get_info(w)
	var thrown := WeaponData.is_thrown(info)
	var qty := ammo_quantity(info)
	var unit := t("GSA_TYPE_G") if thrown else t("GSA_TYPE_R")
	# the bar capture's upgrades page: the ammo row, then the components in the weapon's order -- the default clip
	# owned (the gun icon, no price), the others with the new-item star and the price -- (no "Full ammo" row)
	if ammo_price(w) > 0:
		rows.append({"label": t("GS_BUY_A").replace("~a~", unit).replace("~1~", str(qty)), "right": _cost(ammo_price(w)),
			"action": "ammo", "weapon": w, "qty": qty})
	for c in info.get("components", []):
		var cn := str(c["name"])
		var p := component_price(w, cn)
		var ci := WeaponData.component(cn)
		var dflt := bool(c.get("default", false))
		# listed even without an exported model (the luxury finishes: VARMOD_* are not exported yet), as the game lists them
		if p < 0 or ci.is_empty():
			continue
		var owned: bool = dflt or cn in weapons.owned.get(w, [])
		var label := GfxText.raw(str(ci.get("LocName", cn)))
		if label == "":
			# the luxury finishes' LocName is WCT_INVALID; the game's row text ("Yusuf Amir Luxury Finish") is in no
			# table exported yet: left out rather than shown blank
			continue
		rows.append({"label": label, "right": "" if owned else _cost(p), "tick": owned,
			"star": not owned, "action": "component", "weapon": w, "component": cn, "default": dflt})
	# the tints (the game lists them after the components; the current one ticked, the rest priced)
	if not thrown and not Melee.is_melee(w):
		var cur := int(weapons.tints.get(w, 0))
		for tr in tint_rows():
			var label := GfxText.raw(str(tr["label"]))
			if label == "":
				continue
			var have := int(tr["tint"]) == cur
			rows.append({"label": label, "right": "" if have else _cost(int(tr["price"])), "tick": have,
				"star": false, "action": "tint", "weapon": w, "tint": int(tr["tint"]), "price": int(tr["price"])})
	return {"title": t("GS_TITLE_1").replace("~a~", WeaponData.display_name(w).to_upper()), "rows": rows, "sel": 0, "top": 0}

func _cost(p: int) -> String:
	return t("GS_FREE") if p == 0 else t("GS_COST").replace("~1~", _thousands(p))

static func _thousands(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return ("-" if n < 0 else "") + s + out

func _full_cost(w: String, qty: int) -> int:
	var info := WeaponData.get_info(w)
	var have := int(weapons.ammo.get(str(info.get("ammo", w)), 0))
	var room := maxi(0, int(info.get("ammo_max", 0)) - WeaponData.clip_size(info) - have)
	return ceili(float(room) / float(qty)) * ammo_price(w)

# -- input ----------------------------------------------------------------------------------------------------------

## up / down / accept / back
func input(action: String) -> void:
	if not open or stack.is_empty():
		return
	var pg: Dictionary = stack[-1]
	var n: int = (pg["rows"] as Array).size()
	match action:
		"up":
			if n > 0:
				pg["sel"] = posmod(int(pg["sel"]) - 1, n)
				_sound("NAV_UP_DOWN")
		"down":
			if n > 0:
				pg["sel"] = posmod(int(pg["sel"]) + 1, n)
				_sound("NAV_UP_DOWN")
		"back":
			_sound("BACK")
			stack.pop_back()
			if stack.is_empty():
				close_shop()
				return
			_refresh()
		"accept":
			if n > 0:
				_accept(pg["rows"][int(pg["sel"])])
	var s := int(pg["sel"])
	pg["top"] = clampi(int(pg["top"]), s - MAX_ROWS + 1, s)
	queue_redraw()

func _sound(n: String) -> void:
	WeaponAudio.play_frontend(self, n, "HUD_FRONTEND_DEFAULT_SOUNDSET")

func _spend(p: int) -> bool:
	if weapons.cash >= 0 and weapons.cash < p:
		message = t("GSM_AFFORD")
		_sound("ERROR")
		return false
	if weapons.cash >= 0:
		weapons.cash -= p
	return true

func _accept(r: Dictionary) -> void:
	match str(r.get("action", "")):
		"category":
			_sound("SELECT")
			stack.append(_page_category(r["cat"]))
		"weapon":
			var w := str(r["weapon"])
			if weapons.owns(w):
				_sound("SELECT")
				stack.append(_page_upgrades(w))
			elif _spend(price(w)):
				weapons.give_weapon(w)
				weapons.select(weapons.weapons.find(w))
				message = t("GSM_PURCHASE")
				_sound("SELECT")
				_refresh()
		"ammo", "ammo_full":
			var w := str(r["weapon"])
			var info := WeaponData.get_info(w)
			var key := str(info.get("ammo", w))
			var have := int(weapons.ammo.get(key, 0))
			var mx := int(info.get("ammo_max", 0)) - WeaponData.clip_size(info)   # the total includes the clip
			if have >= mx:
				message = t("GSM_FULL")
				_sound("ERROR")
				return
			var add := int(r["qty"]) if r["action"] == "ammo" else mx - have
			var cost := ammo_price(w) if r["action"] == "ammo" else _full_cost(w, int(r["qty"]))
			if _spend(cost):
				weapons.ammo[key] = mini(mx, have + add)
				weapons._show_ammo()
				message = t("GSM_PURCHASE")
				_sound("SELECT")
				_refresh()
		"tint":
			var w := str(r["weapon"])
			if int(weapons.tints.get(w, 0)) == int(r["tint"]):
				message = t("GSM_HAVE")
				_sound("ERROR")
			elif _spend(int(r["price"])):
				weapons.set_tint(w, int(r["tint"]))
				message = t("GSM_PURCHASE")
				_sound("SELECT")
				_refresh()
		"component":
			var w := str(r["weapon"])
			var cn := str(r["component"])
			if cn in weapons.owned.get(w, []):
				message = t("GSM_HAVE")
				_sound("ERROR")
			elif _spend(component_price(w, cn)):
				weapons.give_component(w, cn)
				message = t("GSM_PURCHASE")
				_sound("SELECT")
				_refresh()

## Rebuilds the top page (owned ticks, prices) keeping the selection.
func _refresh() -> void:
	var pg: Dictionary = stack[-1]
	var fresh: Dictionary
	if stack.size() == 1:
		fresh = _page_root()
	elif str(pg["rows"][0].get("action", "")) in ["ammo", "ammo_full", "component", "tint"] if not (pg["rows"] as Array).is_empty() else false:
		fresh = _page_upgrades(str(pg["rows"][0]["weapon"]))
	else:
		fresh = _page_category(pg["cat"]) if pg.has("cat") else pg
	fresh["sel"] = mini(int(pg["sel"]), maxi(0, (fresh["rows"] as Array).size() - 1))
	fresh["top"] = pg["top"]
	stack[-1] = fresh
	queue_redraw()

# -- drawing --------------------------------------------------------------------------------------------------------

func _draw() -> void:
	if not open or stack.is_empty():
		return
	var pg: Dictionary = stack[-1]
	var y := Y0
	var banner := _texture("shopui_title_gunclub", "shopui_title_gunclub")
	if banner != null:
		draw_texture_rect(banner, Rect2(X0, y, W, BANNER_H), false)
	y += BANNER_H
	# subtitle bar: the page title, the row counter (white, "1 / 14", shown from two rows: as captured)
	draw_rect(Rect2(X0, y, W, ROW_H), Color(0, 0, 0, 1))
	var rows: Array = pg["rows"]
	_text(Vector2(X0 + 7, y + ROW_H * 0.72), str(pg["title"]), Color(1, 1, 1), 0)
	if rows.size() > 1:
		_text(Vector2(X0 + W - 8, y + ROW_H * 0.72), "%d / %d" % [int(pg["sel"]) + 1, rows.size()], Color(1, 1, 1), 2)
	y += ROW_H
	var top := int(pg["top"])
	for i in range(top, mini(rows.size(), top + MAX_ROWS)):
		var r: Dictionary = rows[i]
		var sel := i == int(pg["sel"])
		if sel:
			# the selected row: a grey gradient, 240 at the left to 173 at the right (sampled on the capture)
			var c0 := Color8(240, 240, 240)
			var c1 := Color8(173, 173, 172)
			draw_polygon(PackedVector2Array([Vector2(X0, y), Vector2(X0 + W, y), Vector2(X0 + W, y + ROW_H), Vector2(X0, y + ROW_H)]),
				PackedColorArray([c0, c1, c1, c0]))
		else:
			draw_rect(Rect2(X0, y, W, ROW_H), BG)
		var col := Color(0, 0, 0) if sel else Color(1, 1, 1)
		var tx := X0 + 7
		if bool(r.get("star", false)):
			# not bought yet: CommonMenu shop_new_star before the name
			# measured on the capture: the star's drawn texture 26.8 stage px, at X0 - 0.4; the name from X0 + 27
			var star := _texture("commonmenu", "shop_new_star")
			if star != null:
				var ss := 26.8
				draw_texture_rect(star, Rect2(X0 - 0.4, y + (ROW_H - ss) * 0.5, ss, ss), false)
			tx = X0 + 27.0
		_text(Vector2(tx, y + ROW_H * 0.72), str(r["label"]), col, 0)
		if bool(r.get("tick", false)):
			# owned: the gun shop's icon (CommonMenu shop_gunclub_icon_a; _b on the selected row: INFERRED pairing)
			var ic := _texture("commonmenu", "shop_gunclub_icon_b" if sel else "shop_gunclub_icon_a")
			if ic == null:
				ic = _texture("commonmenu", "shop_tick_icon")
			if ic != null:
				# measured: the icon's drawn texture 32 stage px, its right edge at X0 + W - 2.8
				var s := 32.0
				draw_texture_rect(ic, Rect2(X0 + W - 2.8 - s, y + (ROW_H - s) * 0.5, s, s), false)
		elif str(r.get("right", "")) != "":
			_text(Vector2(X0 + W - 8, y + ROW_H * 0.72), str(r["right"]), col, 2)
		y += ROW_H
	if rows.size() > MAX_ROWS:
		draw_rect(Rect2(X0, y, W, ROW_H), BG)
		var arr := _texture("commonmenu", "shop_arrows_upanddown")
		if arr != null:
			draw_texture_rect(arr, Rect2(X0 + W * 0.5 - ROW_H * 0.5, y, ROW_H, ROW_H), false)
		y += ROW_H
	# the description box: the message (a purchase's result) or the selected weapon's description (<name>_DESC)
	var desc := message
	if desc == "" and not rows.is_empty():
		desc = str((rows[int(pg["sel"])] as Dictionary).get("desc", ""))
	if desc != "":
		y += 3.0
		var lines := _wrap(desc, W - 16)
		var lh := TEXT_PX * 1.08
		var hh := lh * lines.size() + 12.0
		draw_rect(Rect2(X0, y, W, hh), BG)
		for i in lines.size():
			_text(Vector2(X0 + 7, y + 6.0 + lh * (i + 0.8)), lines[i], Color(1, 1, 1), 0)
		y += hh
	# the stats panel (as captured: Damage, Fire Rate, Accuracy, Range): the selected weapon's Hud* values as
	# five-segment bars
	var sw := str((rows[int(pg["sel"])] as Dictionary).get("weapon", "")) if not rows.is_empty() else ""
	if sw != "":
		var hudv: Dictionary = WeaponData.get_info(sw).get("hud", {})
		y += 5.0
		draw_rect(Rect2(X0, y, W, ROW_H * STAT_KEYS.size() + 4.0), PANEL_BG)
		for k in STAT_KEYS.size():
			var ry := y + 2.0 + ROW_H * k
			_text(Vector2(X0 + 7, ry + ROW_H * 0.72), t(str(STAT_KEYS[k][0])), Color(1, 1, 1), 0)
			var v := clampf(float(hudv.get(STAT_KEYS[k][1], 0.0)) / 100.0, 0.0, 1.0)
			var seg := BAR_W / BAR_SEGS
			for sgi in BAR_SEGS:
				var bar := Rect2(X0 + BAR_X + seg * sgi, ry + ROW_H * 0.42, seg - 2.0, ROW_H * 0.22)
				draw_rect(bar, Color(0.35, 0.35, 0.35, 1.0))
				var f := clampf(v * BAR_SEGS - sgi, 0.0, 1.0)
				if f > 0.0:
					draw_rect(Rect2(bar.position, Vector2(bar.size.x * f, bar.size.y)), Color(1, 1, 1))

func _width(s: String) -> float:
	var w := 0.0
	if _font != null:
		for ch in s:
			w += _font.advance(ch.unicode_at(0)) * TEXT_PX / _font.em
	return w

func _wrap(s: String, max_w: float) -> PackedStringArray:
	var out := PackedStringArray()
	var cur := ""
	for word in s.split(" ", false):
		var cand := word if cur == "" else cur + " " + word
		if cur != "" and _width(cand) > max_w:
			out.append(cur)
			cur = word
		else:
			cur = cand
	if cur != "":
		out.append(cur)
	return out

## Text in the game's $Font2 (Chalet London) at TEXT_PX; align 0 left, 2 right (x is the right edge).
func _text(pos: Vector2, s: String, col: Color, align: int, max_w := 1e9) -> void:
	if _font == null or s.is_empty():
		return
	var k := TEXT_PX / _font.em
	var w := 0.0
	for ch in s:
		w += _font.advance(ch.unicode_at(0)) * k
	var x := pos.x - (w if align == 2 else 0.0)
	var pts := PackedVector2Array()
	for ch in s:
		var c := ch.unicode_at(0)
		if x - pos.x > max_w:
			break
		if _font.glyphs.has(c):
			for v in (_font.glyphs[c][1] as PackedVector2Array):
				pts.append(Vector2(x + v.x * k, pos.y + v.y * k))
		x += _font.advance(c) * k
	if pts.size() >= 3:
		var cols := PackedColorArray()
		cols.resize(pts.size())
		cols.fill(col)
		var idx := PackedInt32Array()
		idx.resize(pts.size())
		for i in pts.size():
			idx[i] = i
		RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), idx, pts, cols)
