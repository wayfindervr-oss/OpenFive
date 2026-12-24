extends Node2D
## The cash on the HUD as the game shows it (money round, 10-27): hud.gfx's HUD_CASH component (linkage "HUD_CASH",
## the character's total, white, in the $gtaCash font) and HUD_CASH_CHANGE (linkage "HUD_CASH_CHANGED", the same
## class: "+$" in green 102 / 152 / 104 or "-$" in red 194 / 80 / 80 under it), both placed by frontend.xml in the
## top-right list (listId 1: wanted stars 1, cash 4, cash change 5, weapon icon 6; R T, posX 0.00115, 0.2 x 0.0428).
## They are attached to WeaponHud's hud movie (one movie, one panel: WeaponHud stacks the list and keeps the panel up
## while they show). The component's own methods do the rest: SET_PLAYER_CASH([text]) sets "$" + text,
## SET_PLAYER_CASH_CHANGE([amount, positive]) sets "+$" / "-$" + amount and its colour, SHOW() fades in and the
## component fades itself out after its ON_SCREEN_DURATION.
##
## When the cash changes (a pickup, a purchase, a robbery's take: any write of SP<n>_TOTAL_CASH) the total and the
## change show, as the game shows them in single player. INFERRED: the total's text is grouped with commas (the
## code's formatting is not data); polled each frame (the game's code reacts to the money change itself).

const Wallet := preload("res://scripts/money/wallet.gd")
const STAGE := Vector2(1280, 720)
const SIZE := Vector2(0.2, 0.0428)
const POS_X := 0.00115
const CASH_ID := 3          ## frontend.xml's component list: HUD 0, WANTED_STARS 1, WEAPON_ICON 2, CASH 3, ...
const CASH_CHANGE_ID := 13
const LIST_GAP := 8.0       ## NEW_HUD.reorderList's gap (as WeaponHud._stack)

var weapon_hud: Node        ## the WeaponHud (parent)
var gfx: GfxPlayer
var cash: Variant = null
var change: Variant = null
var last_cash := 0
var _primed := false
var _was_showing := false
var shows := 0              ## (tests) times the cash was shown
var _on := [false, false]   ## cash, change: shown (from SHOW until faded out again)
var _seen := [false, false] ## its alpha has been above 0 since
var _shown_ms := [0, 0]

func _ready() -> void:
	weapon_hud = get_parent()
	gfx = weapon_hud.get("player") if weapon_hud != null else null
	if gfx == null:
		return
	var root := gfx.root_clip()
	var hud: Variant = weapon_hud.get("hud")
	cash = _attach(root, "HUD_CASH", "cash", 140, hud)
	change = _attach(root, "HUD_CASH_CHANGED", "cashChange", 240, hud)
	_call(cash, "INITIALISE", [cash])
	_call(cash, "READY", [CASH_ID])
	_call(change, "INITIALISE", [change])
	_call(change, "READY", [CASH_CHANGE_ID])
	var safe := GfxGameServices.safe_margin
	for c in [cash, change]:
		_setp(c, "_x", STAGE.x * (1.0 - safe + POS_X - SIZE.x))
		_setp(c, "_y", STAGE.y * safe)

func _attach(root: GfxSprite, linkage: String, nm: String, depth: int, hud: Variant) -> Variant:
	var s := root.attach_movie(linkage, nm, depth, null)
	if s == null:
		push_error("money hud: %s did not attach" % linkage)
		return null
	var o := s.as_object()
	if hud != null:
		o.set_member(gfx.vm, "_HUD", hud)
	return o

func _setp(obj: Variant, prop: String, v: Variant) -> void:
	if gfx != null and obj != null:
		gfx.asleep = false   # (main-thread round 5: a write wakes a sleeping movie, as a call's dirty mark does)
		gfx.vm.set_member(obj, prop, v)

func _call(obj: Variant, method: String, args: Array) -> Variant:
	if gfx == null or obj == null:
		return null
	var r: Variant = gfx.vm.call_method_on(obj, method, args)
	gfx.run_queue()
	gfx.dirty = true
	return r

func _process(_dt: float) -> void:
	if gfx == null or cash == null:
		return
	var now := Wallet.cash(get_tree())
	if not _primed:
		_primed = true
		last_cash = now
	elif now != last_cash:
		show_change(now, now - last_cash)
		last_cash = now
	# a component is on from its SHOW until it has faded in and out again
	for k in [0, 1]:
		var a := _content_alpha(cash if k == 0 else change)
		if a > 0.0:
			_seen[k] = true
		elif _on[k] and (_seen[k] or Time.get_ticks_msec() - int(_shown_ms[k]) > 2000):
			_on[k] = false
			_seen[k] = false
	var s := is_showing()
	if s != _was_showing:
		_was_showing = s
		if weapon_hud != null and weapon_hud.has_method("_stack"):
			weapon_hud.call("_stack")

## Shows the total and the change (the component fades both out by itself).
func show_change(total: int, delta: int) -> void:
	_call(cash, "SET_PLAYER_CASH", [gfx.vm.new_array([group(total)])])
	_call(cash, "SHOW", [])
	_on[0] = true
	_shown_ms[0] = Time.get_ticks_msec()
	if delta != 0:
		_call(change, "SET_PLAYER_CASH_CHANGE", [gfx.vm.new_array([group(absi(delta)), delta > 0])])
		_on[1] = true
		_shown_ms[1] = Time.get_ticks_msec()
	shows += 1
	if weapon_hud != null and weapon_hud.has_method("_stack"):
		weapon_hud.call("_stack")

static func group(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return ("-" if n < 0 else "") + s + out

func _content_alpha(o: Variant) -> float:
	if o == null:
		return 0.0
	var c: Variant = gfx.vm.get_member(o, "CONTENT")
	return Avm1.to_number(gfx.vm.get_member(c, "_alpha")) if c != null else 0.0

func cash_showing() -> bool:
	return bool(_on[0])

func change_showing() -> bool:
	return bool(_on[1])

func is_showing() -> bool:
	return gfx != null and (cash_showing() or change_showing())

## The list placement from `y` (the stage y under the components above): the cash, then the change; returns the y
## under them (WeaponHud._stack).
func place(y: float) -> float:
	for pair in [[cash, cash_showing()], [change, change_showing()]]:
		if not bool(pair[1]):
			continue
		_setp(pair[0], "_y", y)
		var bb: Variant = gfx.vm.get_member(pair[0], "BOUNDING_BOX")
		var h := Avm1.to_number(gfx.vm.get_member(bb, "_height")) if bb != null else STAGE.y * SIZE.y
		y += h + LIST_GAP
	return y
