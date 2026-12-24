class_name WeaponHud
extends Node2D
## The game's weapon HUD from the player's hud.gfx, run in our Scaleform player (scripts/ui/), on the
## 1280 x 720 HUD stage:
##  * the weapon wheel: hud.gfx's HUD_WEAPON_WHEEL component (linkage "HUD_WEAPON_WHEEL", class
##    com.rockstargames.gtav.hud.hudComponents.HUD_WEAPON_WHEEL), with HUD_WEAPON_WHEEL_STATS beside it;
##  * the ammo display: HUD_WEAPON_ICON (ammo / clip counters, top right).
## Placement from frontend.xml (<component name=...> alignX / alignY / posX / posY / sizeX / sizeY of the screen):
##   HUD_WEAPON_WHEEL        C C  0.0 -0.09   0.4688 x 0.7639
##   HUD_WEAPON_WHEEL_STATS  R T  0.0  0.045  0.1156 x 0.171
##   HUD_WEAPON_ICON         R T  0.0  0.0    0.2    x 0.03701  (inside the safe zone)
##
## The components' methods, as their ActionScript defines them (each takes one array argument, the way the hud
## container forwards a method's parameters):
##   wheel: INITIALISE, SET_PLAYER_WEAPON_WHEEL([segment, index in segment, weapon hash, selected, ammo, clip,
##          clip size, selectable, name text, equipped, ammo tint]) once per weapon, SHOW (draws the segments'
##          selected weapons), SET_POINTER([segment, true]) (highlight, name label, paging arrows),
##          SET_INPUT_EVENT([DPADLEFT / DPADRIGHT]) (pages within the segment), CLEAR_PLAYER_WEAPON_WHEEL,
##          UNLOAD_WEAPON_WHEEL; it calls back the hud (_HUD.SET_WEAPON_WHEEL_ACTIVE,
##          SET_CURRENT_WEAPON_WHEEL_HASH) and the game (PLAY_SOUND DPAD_WEAPON_SCROLL, VIBRATE_PAD).
##   icon:  SET_PLAYER_WEAPON([hash, state]) (state 7 = ONSCREEN), SET_AMMO_COUNT([ammo, clip, clip size, ammo
##          icon]) (shows itself, then fades after its ON_SCREEN_DURATION), SET_WEAPONS_AND_AMMO_FOREVER([aiming]).
##   stats: SET_STATS_LABELS_AND_VALUES([...]) (the data's HudDamage / HudSpeed / HudCapacity / HudAccuracy /
##          HudRange), SET_STATS_VISIBILITY([bool]).
## In VR this node is drawn on head-locked panels (WeaponHud.panels()); the layout is the movie's.

signal vibrate(intensity: float, seconds: float)
signal sound(name: String, sound_set: String)
## the wheel's current weapon (its segment's selected weapon while the pointer is on it)
signal wheel_hash(hash: int)
## the wheel asks for a weapon's attachment list (UPDATE_WEAPON_ATTACHMENT_FROM_SLOT): answer with
## set_attachment_labels()
signal attachments_wanted(hash: int)

const STAGE := Vector2(1280, 720)
const WHEEL_POS_Y := -0.09
const WHEEL_SIZE := Vector2(0.4688, 0.7639)
const ICON_SIZE := Vector2(0.2, 0.03701)
const STATS_POS_Y := 0.040   ## frontend.xml posY 0.045; FITTED 0.040: the labels sat 5 px low against the bar's combat2_wheel_*
const STATS_SIZE := Vector2(0.1156, 0.171)
const DPADLEFT := 10   ## com.rockstargames.ui.game.GamePadConstants
const DPADRIGHT := 11
const ONSCREEN := 7    ## HUD_WEAPON_ICON.ONSCREEN

var player: GfxPlayer
var wheel: Variant = null       ## AsObject of the wheel component
var icon: Variant = null
var stats: Variant = null
var stars: Variant = null       ## HUD_WANTED_STARS
var wanted_level := 0
var wanted_flashing := false
var hud: AsObject               ## the stand-in for the hud container the components call back
var wheel_open := false
var current_hash := 0           ## the wheel's SET_CURRENT_WEAPON_WHEEL_HASH
var character := "michael"

func _ready() -> void:
	player = GfxPlayer.new()
	player.name = "Hud"
	player.clip_to_stage = false
	add_child(player)
	player.probe_tag = "weapons"
	if not player.load_movie("hud"):
		push_error("weapon hud: hud.gfx not exported")
		player = null
		return
	player.external_handler = _external
	var vm := player.vm
	hud = vm.new_object()
	hud.set_member(vm, "isWideScreen", true)
	hud.set_member(vm, "charColourEnum", float(_hud_colour_index("HUD_COLOUR_" + character.to_upper())))
	AsGlobals.defn(vm, hud, "SET_WEAPON_WHEEL_ACTIVE", func(_v: Avm1, _t: Variant, a: Array) -> Variant:
		wheel_open = a.size() > 0 and Avm1.to_bool(a[0])
		return null)
	AsGlobals.defn(vm, hud, "SET_CURRENT_WEAPON_WHEEL_HASH", func(_v: Avm1, _t: Variant, a: Array) -> Variant:
		current_hash = int(Avm1.to_number(a[0])) if a.size() > 0 else 0
		wheel_hash.emit(current_hash)
		return null)
	AsGlobals.defn(vm, hud, "GET_CURRENT_WEAPON_WHEEL_HASH", func(_v: Avm1, _t: Variant, _a: Array) -> Variant:
		return float(current_hash))
	var root := player.root_clip()
	wheel = _attach(root, "HUD_WEAPON_WHEEL", "weaponWheel", 290)
	stats = _attach(root, "HUD_WEAPON_WHEEL_STATS", "weaponWheelStats", 300)
	icon = _attach(root, "HUD_WEAPON_ICON", "weaponIcon", 130)
	stars = _attach(root, "HUD_WANTED_STARS", "wantedStars", 120)
	var safe := GfxGameServices.safe_margin
	# centred box (posY moves it up), origin at the box's top left like the other components (the wheel's
	# content centres itself in the box: first render with the origin at the centre drew it 300, 285 px off)
	_setp(wheel, "_x", STAGE.x * (1.0 - WHEEL_SIZE.x) * 0.5)
	_setp(wheel, "_y", STAGE.y * ((1.0 - WHEEL_SIZE.y) * 0.5 + WHEEL_POS_Y))
	# right / top aligned boxes inside the safe zone, origin at the box's top left
	_setp(icon, "_x", STAGE.x * (1.0 - safe - ICON_SIZE.x))
	_setp(icon, "_y", STAGE.y * safe)
	_setp(stats, "_x", STAGE.x * (1.0 - safe - STATS_SIZE.x))
	_setp(stats, "_y", STAGE.y * (safe + STATS_POS_Y))
	_call(wheel, "INITIALISE", [wheel])
	_call(stats, "INITIALISE", [stats])
	_call(icon, "INITIALISE", [icon])
	_call(icon, "READY", [0])
	_call(stars, "INITIALISE", [stars])
	_call(stars, "READY", [0])
	# frontend.xml HUD_WANTED_STARS: R T, posX 0.00115, size 0.075 x 0.0264 (the list's first: on top)
	# posX moves a right-aligned box right: with it subtracted the stars sat 4 px left of the bar's (combat2_wanted_*)
	_setp(stars, "_x", STAGE.x * (1.0 - safe + 0.00115 - 0.075))
	_setp(stars, "_y", STAGE.y * safe)
	_setp(stars, "_visible", false)   # the component is off screen until there is a wanted level (its empty
	                                  # background stars would show otherwise)
	_setp(wheel, "_visible", false)
	_setp(stats, "_visible", false)
	# money round 10-27: the cash and its change (HUD_CASH / HUD_CASH_CHANGE) in the same list (scripts/money)
	var mh: Node2D = (load("res://scripts/money/money_hud.gd") as GDScript).new()
	mh.name = "MoneyHud"
	add_child(mh)

## Main-thread round 5 (11-11): the movie sleeps while nothing of it shows. hud.gfx ticked every frame of the session
## (the headset's gfx.tick.hud@weapons 0.30 ms a frame in the car, 0.24 on foot, with the HUD panel hidden): its frame
## walk over 137 clips and the two onEnterFrame handlers of the hidden weapon wheel's labels. After SLEEP_FRAMES movie
## frames (1 s) in a row in which nothing of this stage showed (is_showing) and the movie was at rest (GfxPlayer.at_rest:
## no timeline playing, no timer, queued action or load, drawn as it is) with no handler run on a shown clip, the player
## sleeps (GfxPlayer.asleep: no tick, no render). Every call into the movie marks it dirty, which wakes it in its own
## next _process, where it would have ticked anyway: nothing shows a frame later than before. What stops meanwhile is
## the hidden wheel labels' handlers and the movie's clock (its timers are on that clock: none is pending when it
## sleeps). As the dashboards' dials sleep with their viewport (VehicleDials). QC_OLD_HUD_SLEEP=1: ticks every frame.
static var OLD_HUD_SLEEP := OS.get_environment("QC_OLD_HUD_SLEEP") == "1"
const SLEEP_FRAMES := 30
var sleep_on := true       ## (tests: one HUD kept awake beside one that sleeps)
var sleeps := 0            ## (tests, measurement) times the movie went to sleep
var _rest_frames := 0
var _frames_at := -1
var _calls_at := 0

func _process(_delta: float) -> void:
	if OLD_HUD_SLEEP or not sleep_on or player == null or player.asleep or player.paused or player.movie_frames == _frames_at:
		return
	# (once per movie frame the player ran; this node is the player's parent: it runs before the player's own _process)
	var calls := player.shown_calls - _calls_at
	_frames_at = player.movie_frames
	_calls_at = player.shown_calls
	if calls != 0 or not player.at_rest() or is_showing():
		_rest_frames = 0
		return
	_rest_frames += 1
	if _rest_frames >= SLEEP_FRAMES:
		_rest_frames = 0
		player.asleep = true
		sleeps += 1

## Weapon wheel round (11-30; headset play: "the weapon wheel slows down the game when it's opened"; the user asked for
## the help text's treatment). On the headset this stage is an OpenXR composition layer drawn from a copy of its
## antialiased viewport (GfxPanel3D.layer_copy, as the script screen since 11-11), an overlay over the whole eye buffer
## as the game's HUD is over the whole view: the panel's quad no longer depth-tested (it was the one HUD panel a gun or a
## hand nearer than 1.2 m covered; the radar and the script screen were already drawn over everything), sort order
## 1000 + PANEL_PRIORITY (over the radar's 80, under the script screen's 90; under the pause backdrop back in the eye
## buffer like them). The eye-buffer quad (desktop, --hud-in-eye, paused) draws with the same order.
## QC_OLD_WHEEL=1: before (the panel in the eye buffer, depth-tested, priority 0).
const PANEL_PRIORITY := 85
static var _old_wheel := -1

static func old_wheel() -> bool:
	if _old_wheel < 0:
		_old_wheel = 1 if OS.get_environment("QC_OLD_WHEEL") == "1" else 0
	return _old_wheel == 1

## The wheel's weapon icon atlases (hud.gfx's bitmaps in the weapons_* textures, 1024 x 1024) decoded on workers while
## the grip is held (the WHEEL_HOLD_S before the wheel opens: PlayerWeapons) instead of on the main thread inside the
## render that first shows them (GfxLibrary.preload_texture). The same textures, read once.
func prepare_wheel() -> void:
	if old_wheel() or player == null or player.movie_def == null:
		return
	for c in player.movie_def.chars.values():
		if (c as Dictionary).get("t", "") == "img" and str(c.get("tex", "")).begins_with("weapons_"):
			GfxLibrary.preload_texture(str(c.get("txd", "")), str(c["tex"]))

## The VR panel's settings (PlayerWeapons._build_hud).
static func configure_panel(p: GfxPanel3D) -> void:
	if old_wheel():
		p.layer_ok = false
		return
	p.layer_ok = true
	p.layer_copy = true
	p.skip_viewports = true
	var m := p.quad.material_override as StandardMaterial3D
	m.no_depth_test = true
	m.render_priority = PANEL_PRIORITY

func _attach(root: GfxSprite, linkage: String, nm: String, depth: int) -> Variant:
	var s := root.attach_movie(linkage, nm, depth, null)
	if s == null:
		push_error("weapon hud: %s did not attach" % linkage)
		return null
	var o := s.as_object()
	o.set_member(player.vm, "_HUD", hud)
	return o

static func _hud_colour_index(n: String) -> int:
	var p := "res://gamedata/ui/hudcolours.json"
	if not FileAccess.file_exists(p):
		return 0
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
	return maxi(0, (d.get("names", []) as Array).find(n)) if d is Dictionary else 0

## GameInterface calls from the components: the frontend sound and the pad rumble go out as signals; the rest
## to the shared game services.
func _external(name: String, args: Array) -> Variant:
	if name == "VIBRATE_PAD" and args.size() >= 3:
		vibrate.emit(float(Avm1.to_number(args[1])), float(Avm1.to_number(args[2])) / 1000.0 if float(Avm1.to_number(args[2])) > 10.0 else float(Avm1.to_number(args[2])))
		return null
	if name == "UPDATE_WEAPON_ATTACHMENT_FROM_SLOT" and args.size() >= 2:
		attachments_wanted.emit(int(Avm1.to_number(args[1])))
		return null
	if name == "PLAY_SOUND" and args.size() >= 3:
		sound.emit(player.vm.to_str(args[1]), player.vm.to_str(args[2]))
		return null
	return player.services.handle(name, args)

func _setp(obj: Variant, prop: String, v: Variant) -> void:
	if player != null and obj != null:
		player.asleep = false   # (main-thread round 5: a write wakes a sleeping movie, as a call's dirty mark does)
		player.vm.set_member(obj, prop, v)

func _call(obj: Variant, method: String, args: Array) -> Variant:
	if player == null or obj == null:
		return null
	var r: Variant = player.vm.call_method_on(obj, method, args)
	player.run_queue()
	player.dirty = true
	return r

func _arr(a: Array) -> Variant:
	return player.vm.new_array(a)

# -- the wheel --------------------------------------------------------------------------------------------------

## The player's weapons on the wheel: entries {name, ammo, clip, clip_size, selected (the segment's current one),
## equipped (in hand)}, grouped by segment in SlotNavigateOrder.
func set_wheel(entries: Array) -> void:
	if wheel == null:
		return
	_call(wheel, "CLEAR_PLAYER_WEAPON_WHEEL", [_arr([])])
	for args in wheel_calls(entries):
		send_wheel_call(args)

## The SET_PLAYER_WEAPON_WHEEL arguments set_wheel sends after its CLEAR, in order (weapon wheel round 11-30: the
## calls can go out over the frames the grip is held, PlayerWeapons).
func wheel_calls(entries: Array) -> Array:
	var out: Array = []
	var per: Dictionary = {}
	for e in entries:
		var seg := WeaponData.wheel_index(str(e["name"]))
		if seg < 0:
			continue
		if not per.has(seg):
			per[seg] = []
		(per[seg] as Array).append(e)
	for seg in per:
		var list: Array = per[seg]
		list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return WeaponData.navigate_rank(str(a["name"])) < WeaponData.navigate_rank(str(b["name"])))
		for i in list.size():
			var e: Dictionary = list[i]
			var n := str(e["name"])
			out.append([seg, i, WeaponData.weapon_hash(n), bool(e.get("selected", false)), int(e.get("ammo", -1)),
				int(e.get("clip", -1)), int(e.get("clip_size", 0)), bool(e.get("selectable", true)), WeaponData.display_name(n),
				bool(e.get("equipped", false)), 0])
	return out

func clear_wheel_data() -> void:
	_call(wheel, "CLEAR_PLAYER_WEAPON_WHEEL", [_arr([])])

func send_wheel_call(args: Array) -> void:
	_call(wheel, "SET_PLAYER_WEAPON_WHEEL", [_arr(args)])

## Opens the wheel on `segment` (SHOW, SET_POINTER).
func open_wheel(segment: int) -> void:
	if wheel == null:
		return
	_setp(wheel, "_visible", true)
	_call(wheel, "SHOW", [])
	point(segment)

## Moves the wheel's pointer to a segment (0 top, clockwise).
func point(segment: int) -> void:
	_call(wheel, "SET_POINTER", [_arr([segment, true])])

## Pages within the pointed segment (the game's d-pad left / right).
func page(dir: int) -> void:
	_call(wheel, "SET_INPUT_EVENT", [_arr([DPADRIGHT if dir > 0 else DPADLEFT])])

func close_wheel() -> void:
	if wheel == null:
		return
	_call(wheel, "UNLOAD_WEAPON_WHEEL", [])
	_setp(wheel, "_visible", false)
	_setp(stats, "_visible", false)
	wheel_open = false

## Segment index for a stick direction (x right, y up): segment 0 is at the top, the rest clockwise, each
## 45 degrees wide; -1 inside the dead zone.
static func segment_for_direction(v: Vector2, dead := 0.5) -> int:
	if v.length() < dead:
		return -1
	var a := atan2(v.x, v.y)   # 0 = up, clockwise positive
	return posmod(int(round(a / (TAU / 8.0))), 8)

## The attachments listed under the weapon's name on the wheel (SET_ATTACHMENT_LABELS: one html text; the
## names on separate lines: INFERRED layout).
func set_attachment_labels(names: Array) -> void:
	if names.is_empty() or (names.size() == 1 and str(names[0]) == ""):
		names = [""]
	_call(wheel, "SET_ATTACHMENT_LABELS", [_arr(["<br>".join(PackedStringArray(names))])])
	# The method sets CONTENT.wheelMC.attachmentMC.attachmentsTF / attachmentsTFOutline to _alpha 0 and tweens them
	# to 100 with TweenStarLite, whose MovieClip cast gives null on a TextField in our VM, so the text stayed at
	# alpha 0; the game shows it (bar combat2_wheel_pistol: "Suppressor" under "Pistol < 1 / 6 >"). Set the end
	# state of the tween (0.2 s QUADRATIC_OUT) here.
	if player != null and wheel != null:
		var vm := player.vm
		var mc: Variant = wheel
		for k in ["CONTENT", "wheelMC", "attachmentMC"]:
			mc = vm.get_member(mc, k) if mc != null else null
		if mc != null:
			for tf in ["attachmentsTF", "attachmentsTFOutline"]:
				var o: Variant = vm.get_member(mc, tf)
				if o != null:
					vm.set_member(o, "_alpha", 100.0)

## The weapon stats panel beside the wheel: the data's Hud* values (0..100) with the game's labels; `extra`:
## the attachments' summed Hud* (the second, blue bar).
func set_stats(info: Dictionary, extra: Dictionary = {}) -> void:
	if stats == null:
		return
	var h: Dictionary = info.get("hud", {})
	if h.is_empty():
		_setp(stats, "_visible", false)
		return
	_setp(stats, "_visible", true)
	# [label x 4, base value x 4, attachment value x 4] (DoBar: the attachment part is a second, blue bar;
	# no attachments yet: 0)
	_call(stats, "SET_STATS_LABELS_AND_VALUES", [_arr([GfxText.raw("PM_DAMAGE"), GfxText.raw("PM_FIRERATE"),
		GfxText.raw("PM_ACCURACY"), GfxText.raw("PM_RANGE"), float(h.get("HudDamage", 0)), float(h.get("HudSpeed", 0)),
		float(h.get("HudAccuracy", 0)), float(h.get("HudRange", 0)), float(extra.get("HudDamage", 0.0)),
		float(extra.get("HudSpeed", 0.0)), float(extra.get("HudAccuracy", 0.0)), float(extra.get("HudRange", 0.0))])])

# -- the ammo display -------------------------------------------------------------------------------------------

## The weapon in hand (SET_PLAYER_WEAPON): its icon and counters fade in.
func set_weapon(name: String) -> void:
	_call(icon, "SET_PLAYER_WEAPON", [_arr([WeaponData.weapon_hash(name), 0])])
	# unarmed: the game shows no ammo display (bar combat2_wanted_*), where ours kept the last weapon's counters
	_setp(icon, "_visible", name != WeaponData.UNARMED)

## The counters: `reserve` rounds outside the clip, `clip` in it (INFERRED split: the game's left number is the
## ammo not in the clip). Shows the display; it fades out after the component's own on-screen time.
func set_ammo(reserve: int, clip: int, clip_size: int) -> void:
	_call(icon, "SET_AMMO_COUNT", [_arr([reserve, clip, clip_size, 0])])

## While aiming the game keeps the display up (SET_WEAPONS_AND_AMMO_FOREVER).
func set_aiming(on: bool) -> void:
	_call(icon, "SET_WEAPONS_AND_AMMO_FOREVER", [_arr([on])])

## Anything on the stage: the wheel, or the ammo display not yet faded out (its CONTENT's alpha).
## Another movie drawn on this stage (DeathFlow's WASTED / BUSTED shard) keeps the panel up.
var overlay_showing := false

func is_showing() -> bool:
	if wanted_level > 0 or overlay_showing:
		return true
	var shop := get_node_or_null("AmmuNation")
	if shop != null and bool(shop.get("open")):
		return true
	var money := get_node_or_null("MoneyHud")
	if money != null and money.has_method("is_showing") and bool(money.call("is_showing")):
		return true
	if wheel_open or (wheel != null and Avm1.to_bool(player.vm.get_member(wheel, "_visible"))):
		return true
	if icon == null:
		return false
	var c: Variant = player.vm.get_member(icon, "CONTENT")
	return c != null and Avm1.to_number(player.vm.get_member(c, "_alpha")) > 0.0

# -- the wanted stars (HUD_WANTED_STARS) ---------------------------------------------------------------------------

## The stars (SET_PLAYER_WANTED_LEVEL); 0 hides them (STAY_OFF_SCREEN).
func set_wanted(level: int) -> void:
	wanted_level = level
	if stars == null:
		return
	_setp(stars, "_visible", level > 0)
	_call(stars, "SET_PLAYER_WANTED_LEVEL", [_arr([level])])
	_call(stars, "STAY_ON_SCREEN" if level > 0 else "STAY_OFF_SCREEN", [])
	_stack()

## The stars flash while the police have lost sight of the player (FLASH_WANTED_STARS [forever, evasion time ms]:
## the movie quickens the blink as the time runs out).
func flash_wanted(evasion_ms: int) -> void:
	wanted_flashing = true
	_call(stars, "FLASH_WANTED_STARS", [_arr([false, evasion_ms, false])])

func stop_flash_wanted() -> void:
	wanted_flashing = false
	_call(stars, "STOP_FLASHING_WANTED_STARS", [])

## The top-right list (NEW_HUD.reorderList for listId 1): the first shown component at the safe top, the next
## below it at its _y + BOUNDING_BOX._height + 8 (+ the components' getBottomCompOffset / getTopCompOffset:
## HUD_WEAPON_ICON's top offset is -2). Order by listPriority: wanted stars (1), weapon icon (6).
func _stack() -> void:
	if stars == null or icon == null:
		return
	var safe_top := STAGE.y * GfxGameServices.safe_margin
	var y := safe_top
	if wanted_level > 0:
		var bb: Variant = player.vm.get_member(stars, "BOUNDING_BOX")
		var h := Avm1.to_number(player.vm.get_member(bb, "_height")) if bb != null else 20.0
		y += h + 8.0
	# the cash (4) and its change (5) between the stars and the weapon icon while they show (scripts/money)
	var money := get_node_or_null("MoneyHud")
	if money != null and money.has_method("place"):
		y = float(money.call("place", y))
	_setp(icon, "_y", y - 2.0 if y > safe_top else safe_top)
