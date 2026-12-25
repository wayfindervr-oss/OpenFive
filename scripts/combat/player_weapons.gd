class_name PlayerWeapons
extends Node3D
## The player's weapons (combat round 1): a HeldWeapon in the right hand; the arsenal is every firearm in the
## exported game data (WeaponData.firearms(): pistols, SMGs, rifles, MGs, shotguns, snipers, the minigun, in
## the weapon wheel's group order), unarmed first. Reserve ammo is pooled per CAmmoInfo (as the game does) and
## each weapon keeps its clip when put away.
##
## Bindings (on foot; seated in a vehicle only the drive-by's, below -- the right trigger is the throttle there):
##   right trigger            fire (the game's TimeBetweenShots; held fires on for Automatic weapons)
##   right grip (hold)        the game's weapon wheel (WeaponHud: hud.gfx HUD_WEAPON_WHEEL): the right stick
##                            points at a segment, right A / B page within it (the pad's d-pad right / left),
##                            letting go equips the pointed weapon; turning pauses while it is open
##   right grip click (tap)   next weapon (unarmed -> each firearm in turn -> unarmed; VR quick switch)
##   right thumbstick click   reload (the scripts read it as INPUT_RELOAD too; the left click is the jump, Player)
##   left trigger (hold)     support hand: the left hand holds the weapon (Gun_GripL; see SUPPORT_STEER_M)
##   desktop: left mouse fire, Q next weapon, R reload, hold Tab for the wheel (mouse points, wheel pages)
## Thrown weapons (grenade, sticky bomb, smoke grenade, molotov: ThrownProjectile):
##   right trigger            press: take the weapon up and pull the pin (a fused grenade starts cooking: it
##                            goes off in the hand at its LifeTime); release: throw with the hand's velocity
##                            (VR-forced: the game throws at LaunchSpeed along the aim; here the release velocity
##                            x LaunchSpeed / ThrowRelease.FULL_THROW_HAND_SPEED, capped)
##   right thumbstick click   with a thrown weapon (nothing to reload) in hand: detonate the sticky bombs (the game's
##                            detonate input); desktop: G
##   desktop: left mouse press / release; the throw goes along the view raised by VerticalLaunchAdjustment at
##   the speed that lands it at WeaponRange (INFERRED: the data gives the range, not the aim solution)
## The ammo display (HUD_WEAPON_ICON, top right) shows on a weapon change, every shot and reload, and stays up
## while the trigger is held (the game keeps it while aiming); the movie fades it out after its own time.
## VR: the HUD stage (1280 x 720) on a head-locked panel HUD_DIST ahead (the game draws it on the screen).
## Pause menu open: nothing here (the menu owns the buttons). Weapon pack on the headset: build/questcity_weapons.pck
## (converter/godot/pack_dir.gd over res://gamedata/weapons), pushed to the app's files folder; mounted here.
##
##   var w := PlayerWeapons.attach(player)

const PACK_CANDIDATES := ["user://questcity_weapons.pck", "/sdcard/Android/data/com.questcity.game/files/questcity_weapons.pck"]
## Support hand: while held (VR: the left trigger, the game's INPUT_AIM, which raises a weapon into the two-handed
## aim; the left grip is sprint), the body's left hand takes the game's support grip on the weapon (WeaponGrip: the
## first-person aim clip's left hand, on Gun_GripL for two-handed weapons, cupping the right hand on pistols);
## released, it follows the controller again. A two-handed weapon also turns about the right grip towards the left
## hand while the left controller is within SUPPORT_STEER_M of its Gun_GripL. Desktop: always on for two-handed
## weapons (the game's first-person hold).
const SUPPORT_STEER_M := 0.35
## the desktop proxy's weapon offset from the eye, FITTED on the bar's first-person frames (combat2_ammo_pistol: the
## game's pistol muzzle at 57 % across, 57 % down, its grip below the frame; was 0.16, -0.2, -0.38)
const DESKTOP_OFFSET := Vector3(0.16, -0.27, -0.34)
## and aimed at a point this far ahead on the view's axis (the game's first-person weapon converges on the
## centre from the lower right), canted by DESKTOP_ROLL (the pistol's top leans left in the frame): FITTED
const DESKTOP_AIM_M := 8.0
const DESKTOP_ROLL := deg_to_rad(-12.0)

var player: Node3D
var held: HeldWeapon
var index := -1  ## -1 = unarmed
var weapons: Array = []
var ammo: Dictionary = {}   ## CAmmoInfo name -> rounds outside the drawn clip (the total when none of its weapons is drawn; see _ammo_total)
var clips: Dictionary = {}  ## weapon -> rounds left in its clip when put away
var tints: Dictionary = {}  ## weapon -> its tint (the palette row: Ammu-Nation's tint rows; 0 the default)
var _trigger_was := false
var hud: WeaponHud
var hud_panel: GfxPanel3D
var _hud_layer: CanvasLayer
## the wheel: segment -> the weapon chosen in it (the game remembers each segment's pick)
var seg_pick: Dictionary = {}
var wheel_open := false
var _grip_down := false
var _grip_t := 0.0
var _wheel_seg := 0
var _mouse_ptr := Vector2.ZERO
var _turn_saved: Array = []   ## [turn_mode, turn_speed_scale] while the wheel holds the right stick
const REARM_S := 0.6           ## FITTED: the next thrown weapon appears in the hand this long after a throw
const HAND_SAMPLES := 16
var _aim_t := 0.0
## the components the player owns per weapon (weaponcomponents.meta names; Ammu-Nation adds to it), put on
## whenever the weapon is drawn. Tests: -- --weapon-components=WEAPON_PISTOL:COMPONENT_AT_PI_SUPP_02+COMPONENT_AT_PI_FLSH
var owned: Dictionary = {}
## every weapon the data offers the player (firearms + thrown); `weapons` is what the player carries.
## -- --arsenal=none starts empty-handed (Ammu-Nation sells the rest); the default carries everything.
var all_weapons: Array = []
## the player's money for Ammu-Nation (-1: not tracked -- story money comes from the scripts' stats, not wired
## yet -- so purchases are free); -- --cash=N sets it
var cash := -1
var shop: AmmuNation
## Physical reloading (an optional mode, on by default: PhysicalReload / PhysicalReloadRig). With it on (VR, a pistol,
## SMG or rifle in hand) the right thumbstick click releases the magazine instead of the game's timed reload; the
## left hand loads a fresh one from the chest and racks the slide / charging handle.
var reload_rig: PhysicalReloadRig
## Hand pickup (an optional mode, on by default: HandPickup). A right grip press that takes a prop is not the weapon
## wheel's / quick switch's; a hand holding a prop strikes no melee and gives no support grip.
var hand_pickup: HandPickup
var wanted: Wanted
var health: PlayerHealth
var dispatch: PoliceDispatch
var melee: Melee
var death: DeathFlow
var _click_was := false
var _store: Dictionary = {}
var _shop_stick_held := false
var _shop_in_store := false   ## the menu was opened in a store (it closes when the player leaves it)

func _open_shop() -> void:
	_shop_in_store = true
	shop.show_shop()
var _cooking := false
var _cook_t := 0.0
var _rearm := 0.0
var _hand_hist: Array = []     ## [[time s, global position], ...] of the held weapon, newest last
const WHEEL_HOLD_S := 0.25    ## grip held this long opens the wheel (shorter: quick switch); FITTED, VR input
const HUD_DIST := 1.2
const HUD_SIZE_M := Vector2(1.0, 0.5625)

## The weapons' _process runs after the seated rig's placement (VehicleDriver, priority 0) and before VrBody (100).
const PROCESS_AFTER_RIG := 10

static func attach(p: Node3D) -> PlayerWeapons:
	var w := PlayerWeapons.new()
	w.name = "Weapons"
	w.player = p
	w.add_to_group("qc_player_weapons")   # PedCombat finds the player through it
	p.add_child(w)
	return w

static func mount_pack() -> void:
	if FileAccess.file_exists("res://gamedata/weapons/weapons.json") and not OS.has_feature("template"):
		return
	for p in PACK_CANDIDATES:
		if FileAccess.file_exists(p):
			print("[weapons] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p)])
			return

func _ready() -> void:
	mount_pack()
	WeaponAudio.load_async()   # the weapon / world SFX tables parse on a worker thread
	top_level = true
	# 11-01 evening headset (drive-by: "the aim jumps all over the place"): the gun is posed in world space (top level)
	# from the rig's pose, and the seated rig is placed for the frame by VehicleDriver._process at the car's
	# interpolated pose; the player's subtree processed first, so the gun was posed (and fired) at the rig's last
	# physics-tick placement, 0-1 tick of the car's motion off the drawn hand and view (driveby_aim_probe at 25 fps,
	# 15 m/s: 0.09 m mean / 0.18 m p95 at the muzzle, up to 1.5 deg), a different amount every frame. After the
	# driver (0) and the vehicles (-10), before the body (VrBody, 100: the arms follow the gun)
	process_priority = PROCESS_AFTER_RIG
	all_weapons = WeaponData.melee() + WeaponData.firearms() + WeaponData.thrown()
	weapons = all_weapons.duplicate()
	for a in OS.get_cmdline_user_args():
		if a == "--arsenal=none":
			weapons = []
		elif a.begins_with("--cash="):
			cash = int(a.trim_prefix("--cash="))
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--weapon-components="):
			for spec in a.trim_prefix("--weapon-components=").split(","):
				var kv := spec.split(":")
				if kv.size() == 2:
					for c in kv[1].split("+"):
						give_component(kv[0], c)
	print("[weapons] arsenal %s" % [weapons])
	# weapon models parsed on a worker ahead of use (HeldWeapon.load_glb's cache): the officers' and the gangs'
	# pistol (PoliceDispatch / PedCombat arm peds with it as they spawn), then the wheel's picks as it opens
	HeldWeapon.preload_models(HeldWeapon.models_of(PoliceDispatch.OFFICER_WEAPON) + HeldWeapon.models_of("WEAPON_CARBINERIFLE"))   # (+ the NOOSE / army loadouts' carbine: 10-27)
	startup_warm(all_weapons)
	_preload_first_use()
	_build_hud()
	PhysicalReload.init_from_args(OS.get_cmdline_user_args() + preload("res://scripts/world/quest_world.gd").extra_args(), Game.capture_name)
	reload_rig = PhysicalReloadRig.new()
	reload_rig.weapons = self
	add_child(reload_rig)
	# Hand pickup (an optional mode, on by default: scripts/physics/hand_pickup.gd)
	HandPickup.init_from_args(OS.get_cmdline_user_args() + preload("res://scripts/world/quest_world.gd").extra_args(), Game.capture_name)
	hand_pickup = HandPickup.attach(self)
	var rh = player.get("right_hand") if player else null
	if rh is XRController3D:
		(rh as XRController3D).button_pressed.connect(_on_button.bind(true))
		(rh as XRController3D).button_released.connect(_on_release.bind(true))
	var lh = player.get("left_hand") if player else null
	if lh is XRController3D:
		(lh as XRController3D).button_pressed.connect(_on_button.bind(false))

## The clip warm-ups at start (also the loader-jam test's: scripts/tests/test_loader_jam.gd).
static var _startup_dicts: Array = []
static func startup_warm(arsenal: Array) -> void:
	# stability round 7: the death / writhe / officer clip dictionaries on a worker (the first kill loaded them
	# inside the shot's frame)
	CombatClips.warm()
	ScriptCombat._shot_cls()   # (the mission characters' shot rules and body: not compiled in the first shot's frame)
	CombatDeath.Motion.warm()   # (round 3: and the ways the dying clips go, their other export)
	# combat round 6: the ped reactions' document and cower clips on a worker (the first gun aimed at a ped loaded
	# them in the frame: 8 s on the headset)
	PedReactions.warm()
	# and every weapon's first-person hold dictionaries (WeaponGrip: `weapons.grip` 586 ms on the headset)
	var hold_dicts: Array = []
	for n in arsenal:
		for d in WeaponGrip.dicts_for(WeaponData.get_info(str(n))):
			if not hold_dicts.has(d):
				hold_dicts.append(d)
	CombatClips.warm(hold_dicts)
	_startup_dicts = CombatClips.WARM + hold_dicts

## What startup_warm queued (test print).
static func startup_warm_jobs() -> String:
	return "%d clip dictionaries + the ped reactions" % _startup_dicts.size()

## startup_warm's work all in (the caches filled: CombatClips.warm_tick / PedReactions.ready ran since).
static func startup_warm_done() -> bool:
	if not PedReactions.ready():
		return false
	for d in _startup_dicts:
		if CombatClips.loading(str(d)):
			return false
	return true

## Combat round 5: what a weapon's first draw, shot or throw did once on the main thread in play (6-45 ms each on the
## desktop: the classes' first compile, wanted.json, the effects index, the scope reticle movie) done here, under
## the loading screen.
func _preload_first_use() -> void:
	var t0 := Time.get_ticks_usec()
	Wanted.data()
	var _touch := [CombatHits._basis_y(Vector3.UP), VehicleHits.exists(), ShellEject.exists(), CombatExplosion.GROUND_PROBE,
		CombatFire.EFFECTS.size(), ThrownProjectile.MASS, Melee.exists(), PtfxLibrary.index().size()]
	for n in all_weapons:
		for c in WeaponData.get_info(str(n)).get("components", []):
			var ci := WeaponData.component(str(c.get("name", "")))
			if str(ci.get("ReticuleHash", "")) != "":
				WeaponScope.reticle(str(ci["ReticuleHash"]))
	print("[weapons] first-use preload %.0f ms" % ((Time.get_ticks_usec() - t0) / 1000.0))

func _seated() -> bool:
	return player != null and bool(player.get("seated"))

# -- drive-by (combat round 10-27) ------------------------------------------------------------------------------------
## The player's drive-by from the driver's seat, as GTA V's: a one-handed gun the seat's drive-by info allows
## (DriveBy: vehiclelayouts.meta, driveby.json), aimed with the gun hand (VR: the right controller; the left hand keeps
## the wheel or the grips: VrWheelGrip lets go of a hand holding a weapon), fired with that hand's trigger, within the
## seat's first-person aim sweep. VR-forced controls (FORMATS 10-27, controls round 12-01): left X raises / lowers the
## gun (the user's 12-01 binding; QC_OLD_VEH_BUTTONS=1: right B, as before); while it is out the throttle moves from
## the right trigger to the left stick pushed forward (VehicleDriver.driveby; the left trigger stays the brake, the
## right A the handbrake, a bike's lean is off). The right grip held off the steering wheel's rim opens the weapon
## wheel with the seat's drive-by weapons only (the game's in-vehicle wheel: the rest unselectable); a pick there is
## the drive-by gun. Desktop: Q raises / lowers, the left mouse fires, Tab the wheel.
const DriveBy := preload("res://scripts/combat/drive_by.gd")
const VehButtons := preload("res://scripts/player/veh_buttons.gd")
const DmgOverlay := preload("res://scripts/combat/damage_overlay.gd")
var driveby := false
var _db_info := ""
var _driver_ref: WeakRef

func _driver() -> Node:
	var d: Node = _driver_ref.get_ref() as Node if _driver_ref != null else null
	if d == null and is_inside_tree():
		d = get_tree().root.find_child("VehicleDriver", true, false)
		_driver_ref = weakref(d) if d != null else null
	return d

var _ui_ref: WeakRef
## The phone is out in the hand (GameUi.phone_up: the cellphone scripts' phone or a call).
func _phone_out() -> bool:
	var ui: Node = _ui_ref.get_ref() as Node if _ui_ref != null else null
	if ui == null and is_inside_tree():
		ui = get_tree().root.find_child("GameUi", true, false)
		_ui_ref = weakref(ui) if ui != null else null
	return ui != null and bool(ui.get("phone_up"))

func _db_vehicle() -> GtaVehicle:
	var d := _driver()
	return d.get("current") as GtaVehicle if d != null else null

## Seated with the weapons put away (everything on foot stays off).
func _hidden_seated() -> bool:
	return _seated() and not driveby

## Draws the drive-by gun (the held one when the seat allows it, else the first carried one it allows) or puts it
## away. False when the seat allows none of the player's guns.
func toggle_driveby() -> bool:
	var v := _db_vehicle()
	if driveby or v == null or not _seated():
		_set_driveby(false)
		return false
	_db_info = DriveBy.seat_info(v.model_name, 0)
	var w := DriveBy.pick(_db_info, weapons, held.weapon_name if held != null else "")
	if w == "":
		return false
	if held == null or held.weapon_name != w:
		select(weapons.find(w))
	_set_driveby(true)
	return true

func _set_driveby(on: bool) -> void:
	driveby = on
	var d := _driver()
	if d != null and "driveby" in d:
		d.set("driveby", on)
	if not on:
		_update_grip()

## Controls round 12-01: the right B is something else's while one of these is up (VehButtons.b_taken: no get in / out
## on that press): the wheel (its page), Ammu-Nation's menu (back), the phone (its back / put away).
func b_owned() -> bool:
	return wheel_open or (shop != null and shop.open) or _phone_out()

## The weapon wheel seated (12-01): in a seat with a drive-by (not an armed seat, an aircraft's, the submersible's).
func _veh_wheel_ok() -> bool:
	if VehButtons.old or not _seated():
		return false
	var v := _db_vehicle()
	if v == null or v.kind in ["heli", "plane", "sub"]:
		return false
	var d := _driver()
	if d != null and d.has_method("armed_seat") and bool(d.call("armed_seat")):
		return false
	return DriveBy.seat_info(v.model_name, 0) != ""

## The seat's drive-by info for the wheel's selectable weapons ("" none).
func _veh_wheel_info() -> String:
	var v := _db_vehicle()
	return DriveBy.seat_info(v.model_name, 0) if v != null and _veh_wheel_ok() else ""

func _on_button(button: String, right: bool) -> void:
	if _seated() and not VehButtons.old and not get_tree().paused and not FrontendState.gameplay_input_blocked():
		_on_button_seated(button, right)
		return
	if _seated() and right and button == "by_button" and VehButtons.old and not get_tree().paused and not FrontendState.gameplay_input_blocked():
		# 11-01 evening: with the phone out, B is the phone's back / put away (INPUT_CELLPHONE_CANCEL, as on foot and as
		# the pad's B in a car), not the drive-by's draw: the press went to both and drew the gun instead
		# (vehicle weapons round 11-07: in an armed seat B fires the vehicle's weapons, VehicleDriver._weapon_inputs)
		var d := _driver()
		if not _phone_out() and not (d != null and d.has_method("armed_seat") and bool(d.call("armed_seat"))):
			toggle_driveby()
		return
	if get_tree().paused or _seated() or FrontendState.gameplay_input_blocked():
		return   # (the pause menu has the pad: its grips change tabs, they do not switch weapons)
	if shop != null and shop.open:
		if right and button == "ax_button":
			shop.input("accept")
		elif right and button == "by_button":
			shop.input("back")
		return
	if not right and button == "ax_button" and not _store.is_empty() and shop != null:
		_open_shop()   # the context button inside an Ammu-Nation
		return
	if right and button == "grip_click" and not wheel_open and hand_pickup != null and hand_pickup.press(1):
		return   # (the hand took a prop: not the wheel, not a quick switch)
	if right and button == "grip_click":
		_grip_down = true
		_grip_t = 0.0
		if hud != null and not wheel_open:
			hud.prepare_wheel()   # (weapon wheel round 11-30: the icon atlases decoded while the grip is held)
	elif right and wheel_open and button in ["ax_button", "by_button"]:
		hud.page(1 if button == "ax_button" else -1)
	elif right and button == "primary_click" and not wheel_open:
		# the right stick click (the 10-20 playtest: the left one jumps, Player): reload a gun; with nothing to
		# reload in hand (a thrown weapon, melee, unarmed) it sets off the placed sticky bombs (INPUT_DETONATE: on the
		# pad's d-pad, which the Touch controllers lack; VR-forced)
		if reload_rig != null and reload_rig.active():
			reload_rig.release_button()   # physical reloading: the magazine release
		elif held != null and not WeaponData.is_thrown(held.info) and held.has_method("start_reload") \
				and str(held.info.get("group", "")) not in ["GROUP_MELEE", "GROUP_UNARMED"]:
			held.start_reload()
		else:
			ThrownProjectile.detonate_all(get_tree())

## Seated (controls round 12-01, VehButtons): left X raises / lowers the drive-by gun (with the phone out it is the
## phone's X, in an armed seat the vehicle's weapons' fire: VehicleDriver); the right grip held off the rim opens the
## drive-by wheel; right A / B page the open wheel.
func _on_button_seated(button: String, right: bool) -> void:
	if right and wheel_open and button in ["ax_button", "by_button"]:
		hud.page(1 if button == "ax_button" else -1)
	elif not right and button == "ax_button" and not wheel_open:
		var d := _driver()
		if not _phone_out() and not (d != null and d.has_method("armed_seat") and bool(d.call("armed_seat"))):
			toggle_driveby()
	elif right and button == "grip_click" and not wheel_open and _veh_wheel_ok():
		var d2 := _driver()
		if d2 != null and d2.has_method("hand_on_wheel") and bool(d2.call("hand_on_wheel", player.get("right_hand"))):
			return   # (the grip holds the steering wheel's rim)
		_grip_down = true
		_grip_t = 0.0
		if hud != null:
			hud.prepare_wheel()

func _on_release(button: String, right: bool) -> void:
	if not right or button != "grip_click" or not _grip_down:
		return
	_grip_down = false
	if wheel_open:
		close_wheel(true)
		return
	_prep_cancel()
	if not get_tree().paused and not _seated() and not FrontendState.gameplay_input_blocked():
		next_weapon()

func _unhandled_input(event: InputEvent) -> void:
	if not Game.is_xr and _seated() and event is InputEventKey and event.pressed and not event.echo \
			and (event as InputEventKey).keycode == KEY_Q and not FrontendState.gameplay_input_blocked():
		toggle_driveby()
		return
	if Game.is_xr or (_seated() and not _veh_wheel_ok() and not wheel_open) or FrontendState.gameplay_input_blocked():
		pass
	elif event is InputEventKey and (event as InputEventKey).keycode == KEY_TAB and not event.echo:
		if event.pressed and not wheel_open:
			open_wheel()
		elif not event.pressed and wheel_open:
			close_wheel(true)
		return
	elif wheel_open and event is InputEventMouseMotion:
		_mouse_ptr = (_mouse_ptr + (event as InputEventMouseMotion).relative * Vector2(1, -1) * 0.02).limit_length(1.0)
		return
	elif wheel_open and event is InputEventMouseButton and event.pressed:
		match (event as InputEventMouseButton).button_index:
			MOUSE_BUTTON_WHEEL_UP:
				hud.page(1)
			MOUSE_BUTTON_WHEEL_DOWN:
				hud.page(-1)
		return
	if shop != null and shop.open and event is InputEventKey and event.pressed:
		match (event as InputEventKey).keycode:
			KEY_UP:
				shop.input("up")
			KEY_DOWN:
				shop.input("down")
			KEY_ENTER, KEY_KP_ENTER:
				shop.input("accept")
			KEY_BACKSPACE, KEY_ESCAPE:
				shop.input("back")
		get_viewport().set_input_as_handled()
		return
	if event is InputEventKey and event.pressed and not event.echo and not _seated() and (event as InputEventKey).keycode == KEY_E \
			and not _store.is_empty() and shop != null:
		_open_shop()
		return
	if event is InputEventKey and event.pressed and not event.echo and not _seated():
		match (event as InputEventKey).keycode:
			KEY_Q:
				next_weapon()
			KEY_R:
				if held:
					held.start_reload()
			KEY_G:
				ThrownProjectile.detonate_all(get_tree())
			KEY_E:
				# the flashlight (desktop; in VR it is on while the weapon is out: there is no aim mode to tie it to)
				if held and held.has_flashlight():
					held.set_flashlight(not held.flashlight_on)

func next_weapon() -> void:
	var from := _pending_sel if _pending_sel != -2 else index
	select((from + 2) % (weapons.size() + 1) - 1)

## Ammo (the game's model: GET_AMMO_IN_PED_WEAPON is one total per ammo type, the equipped weapon's clip
## included; the wheel shows each weapon's total less its own clip: bar combat2_wheel_smg 220 / 30 where the micro
## SMG of the same AMMO_SMG reads 234 / 16): `ammo[key]` is the type's total while no weapon of it is drawn, and
## the rounds outside the drawn weapon's clip while one is. Drawing a weapon loads its clip from the total;
## putting it away returns the clip.
func _ammo_total(key: String) -> int:
	var t := int(ammo.get(key, 0))
	if held != null and held.ammo_key == key and not WeaponData.is_thrown(held.info):
		t += held.ammo_in_clip
	return t

## Combat round 5: a weapon whose model is not parsed yet is drawn once the worker has it (HeldWeapon.models_ready),
## the current one stays meanwhile; a parse on the main thread was 100s of ms on the headset. Only in the game
## (FrameProbe installed): tests and captures stepping select() get the weapon at once as before.
var _pending_sel := -2
## captures draw at once unless they ask (their scripts read `held` right after select())
var defer_loads := Game.capture_name.is_empty()

func _models_for(weapon: String) -> Array:
	var rels := HeldWeapon.models_of(weapon)
	for c in owned.get(weapon, []):
		var ci := WeaponData.component(str(c))
		if ci.has("glb"):
			rels.append(str(ci["glb"]))
	return rels

func _defer_select(i: int) -> bool:
	_pending_sel = -2
	if not FrameProbe.installed or not defer_loads or i < 0 or i >= weapons.size():
		return false
	var rels := _models_for(str(weapons[i]))
	if HeldWeapon.models_ready(rels):
		return false
	HeldWeapon.preload_models(rels)
	_pending_sel = i
	return true

func _pending_select_tick() -> void:
	if _pending_sel == -2:
		return
	if _pending_sel >= weapons.size():
		_pending_sel = -2
	elif HeldWeapon.models_ready(_models_for(str(weapons[_pending_sel]))):
		var i := _pending_sel
		_pending_sel = -2
		select(i)

func select(i: int) -> void:
	if _defer_select(i):
		return
	if reload_rig != null:
		reload_rig.detach()   # (a magazine in the left hand back to the pool first)
	if held:
		clips[held.weapon_name] = held.ammo_in_clip
		if not WeaponData.is_thrown(held.info):
			ammo[held.ammo_key] = int(ammo.get(held.ammo_key, 0)) + held.ammo_in_clip
		held.queue_free()
		held = null
	index = i
	_cooking = false
	_rearm = 0.0
	if i < 0 or i >= weapons.size():
		index = -1
		seg_pick[WeaponData.wheel_index(WeaponData.UNARMED)] = WeaponData.UNARMED
		_show_weapon()
		return
	held = HeldWeapon.new()
	held.name = "Held"
	held.pool = ammo
	add_child(held)
	# the ammo cheats (explosive / flaming bullets: CheatAmmo)
	held.fired_shot.connect(func(hit: Dictionary) -> void: CheatAmmo.shot(self, hit))
	if not held.setup(weapons[i]):
		held.queue_free()
		held = null
		index = -1
		return
	for c in owned.get(weapons[i], []):
		held.equip_component(str(c))
	if clips.has(weapons[i]):
		held.ammo_in_clip = mini(int(clips[weapons[i]]), held.clip_size())
	if not WeaponData.is_thrown(held.info):
		var total := int(ammo.get(held.ammo_key, 0))
		held.ammo_in_clip = mini(held.ammo_in_clip, total)
		ammo[held.ammo_key] = total - held.ammo_in_clip
	held.set_tint(int(tints.get(weapons[i], 0)))
	held.ammo_changed.connect(_show_ammo)
	if reload_rig != null:
		reload_rig.attach(held)
	seg_pick[WeaponData.wheel_index(weapons[i])] = weapons[i]
	_show_weapon()
	# the quick switch's next weapon parsed ahead on the worker
	if i + 1 < weapons.size():
		HeldWeapon.preload_models(_models_for(str(weapons[i + 1])))
	print("[weapons] %s: clip %d, %.3f s between shots" % [weapons[i], held.ammo_in_clip, float(held.info.get("time_between_shots", 0))])

func _exit_tree() -> void:
	HeldWeapon.stop_preload()

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_lap_t = t0
	_process_body(delta)
	_lap("rest")
	FrameProbe.add("weapons", Time.get_ticks_usec() - t0)

## Combat round 5 (the 10-18 perf log: `weapons` the top main-thread section in 21 of 78 rows): the weapons step in
## named parts (weapons.<part>) so a device log or the desktop probe shows which one costs.
var _lap_t := 0
func _lap(part: String) -> void:
	var now := Time.get_ticks_usec()
	FrameProbe.add("weapons." + part, now - _lap_t)
	_lap_t = now

func _process_body(delta: float) -> void:
	HeldWeapon.tick()
	CombatClips.warm_tick()
	_push_ammo()
	WeaponAudio.tick()
	_pending_select_tick()
	_lap("tick")
	_shop_update()
	_lap("shop")
	if not FrontendState.gameplay_input_blocked():
		_wheel_input(delta)
	_lap("wheel")
	_place_hud()
	_lap("hud")
	# desktop melee: a left click strikes ahead when unarmed or holding a melee weapon
	if not Game.is_xr and melee != null and not wheel_open and not (shop != null and shop.open) and not FrontendState.gameplay_input_blocked():
		var click := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
		if click and not _click_was and Melee.is_melee(held.weapon_name if held else WeaponData.UNARMED) and not _seated():
			melee.strike_ahead()
		_click_was = click
	if driveby and (not _seated() or _db_vehicle() == null):
		_set_driveby(false)   # (out of the vehicle: the drive-by ends)
	if held == null or _hidden_seated():
		_update_grip()   # (clears the hands' hold)
	if held == null:
		return
	# (the death camera: the view is over the body, the hands with it: no gun floating in the air)
	held.visible = not _hidden_seated() and not (death != null and death.camera.placed)
	if _hidden_seated():
		return
	_support = _support_held() and not driveby   # (driving: the left hand stays on the wheel; its trigger is the brake)
	if (reload_rig != null and reload_rig.left_busy()) or HandPickup.busy_left:
		_support = false   # (the left hand holds a magazine, the action or a prop)
	var xf = _hand_transform()
	if xf is Transform3D:
		held.global_transform = xf
	_update_grip()
	if reload_rig != null:
		# (a drive-by keeps the game's reload: the left hand is on the wheel)
		reload_rig.update(delta, wheel_open or (shop != null and shop.open) or FrontendState.gameplay_input_blocked(), not _seated())
		reload_rig.pose_left_hand(player.get("body"))
	_lap("grip")
	_hand_hist.append([Time.get_ticks_usec() / 1e6, held.global_position])
	if _hand_hist.size() > HAND_SAMPLES:
		_hand_hist.pop_front()
	# trigger
	var pressed := false
	var rh = player.get("right_hand")
	if rh is XRController3D and (rh as XRController3D).get_has_tracking_data():
		pressed = (rh as XRController3D).get_float("trigger") > 0.6
		held.trigger_input = (rh as XRController3D).get_float("trigger")   # the trigger bone under the finger
	elif not Game.is_xr:
		pressed = Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
		held.trigger_input = 1.0 if pressed else 0.0
	if wheel_open or (shop != null and shop.open) or FrontendState.gameplay_input_blocked():
		pressed = false
	if pressed != _trigger_was and hud != null:
		hud.set_aiming(pressed)
	# what the gun points at, a few times a second: peds react (PedReactions: EVENT_GUN_AIMED_AT), aiming at an
	# officer is a crime (Wanted: CRIME_TARGET_COP)
	_aim_t -= delta
	if _aim_t <= 0.0 and not WeaponData.is_thrown(held.info):
		_aim_t = 0.2
		var from := held.muzzle_global().origin
		if PedReactions.exists():
			PedReactions.of(self).aim(from, -held.global_basis.z)
		if wanted != null:
			wanted.aim_check(from, -held.global_basis.z)
	_lap("aim")
	if Melee.is_melee(held.weapon_name):
		_trigger_was = pressed
		return   # melee weapons strike by the hand's swing (Melee), not the trigger
	if WeaponData.is_thrown(held.info):
		_thrown_trigger(pressed, delta)
		_trigger_was = pressed
		_lap("throw")
		return
	if driveby and pressed:
		var v := _db_vehicle()
		if v != null and not DriveBy.in_sweep(_db_info, v.global_basis, -held.global_basis.z):
			pressed = false   # (outside the seat's aim sweep)
	if pressed and (not _trigger_was or held.is_automatic()):
		if held.fire(_exclude()) and rh is XRController3D:
			(rh as XRController3D).trigger_haptic_pulse("haptic", 0.0, 0.6, 0.06, 0.0)
		_lap("fire")
	_trigger_was = pressed

func _exclude() -> Array:
	var out: Array = []
	if player is CollisionObject3D:
		out.append((player as CollisionObject3D).get_rid())
	# a drive-by's shots leave the player's own vehicle (INFERRED / VR-forced: the game smashes the window glass first,
	# smash_window; here the shot passes the body it is fired from)
	var v := _db_vehicle() if driveby else null
	if v != null:
		out.append(v.get_rid())
	return out

## The weapon's frame: barrel along -Z, top along +Y, origin at the right grip.
func _hand_transform() -> Variant:
	var rh = player.get("right_hand")
	if rh is XRController3D:
		var body = player.get("body")
		var g: Variant = null
		if body != null and body.has_method("grip_pose"):
			g = body.grip_pose(rh)
		if not (g is Transform3D):
			g = _grip_from_tracker(rh)
		if g is Transform3D:
			var gp: Transform3D = g
			var cur: Transform3D
			# combat round 4 (the 10-18 headset playtest: "where the weapon sits in the hand is still not right"):
			# the weapon sits in the hand the way the player's own hand holds the controller. The hand bone goes
			# where the arm IK puts it for the controller's grip pose with nothing held (VrBody.hand_world: the fist
			# round the controller's handle, the index finger at the trigger), and the weapon in that hand as the
			# game's first-person clip holds it (WeaponGrip r_loc: PH_R_Hand in SKEL_R_Hand, the weapon's Gun_GripR
			# on PH_R_Hand): the gun's handle runs along the controller's handle, its trigger under the index
			# finger, per weapon group (each group's own clip set), and the barrel points where a real gun in that
			# hand would. Round 3 put the barrel on the controller's aim ray with Gun_GripR at the grip pose and
			# then bent the body's hand onto the gun: the drawn hand left the real one (the wrist turned by the
			# aim ray's angle to the handle) and, with no clip loaded, the gun floated above an open hand
			var rec := _grip_record()
			var hw: Variant = body.hand_world(rh, false) if not rec.is_empty() and body != null and body.has_method("hand_world") else null
			if hw is Transform3D:
				var ph := (hw as Transform3D) * (rec["r_loc"] as Transform3D)
				cur = Transform3D(ph.basis.orthonormalized() * WeaponGrip.model_in_ph() * Basis(Vector3.UP, PI * 0.5).inverse(), ph.origin)
			else:
				# no first-person grip for this weapon (melee, an old pack): round 3's hold, the barrel along the
				# controller's pointing ray (the aim pose: the node's own pose; -Z forward, +Y up), the grip in the
				# fist (the grip pose's origin), the fingers closed on it (_update_grip). OpenXR grip: -Z up through
				# the fist, -Y forward along the knuckles, +X right. Proxies (captures): meta "aim_pose" (a world
				# Transform3D); a grip-pose proxy without it keeps the grip
				var barrel := -gp.basis.y.normalized()
				var up := -gp.basis.z.normalized()
				var ab: Variant = null
				if rh.has_meta("aim_pose"):
					ab = (rh.get_meta("aim_pose") as Transform3D).basis
				elif not rh.has_meta("grip_pose"):
					ab = (rh as Node3D).global_basis
				if ab is Basis:
					barrel = -(ab as Basis).z.normalized()
					up = (ab as Basis).y.normalized()
				cur = Transform3D(_frame(barrel, up), gp.origin)
			var lh = player.get("left_hand")
			if _support and held.is_two_handed() and lh is XRController3D and (lh as XRController3D).get_has_tracking_data():
				# two hands: the weapon turns about the right grip so its Gun_GripL lies towards the left hand
				var sp: Variant = held.support_point()
				var lg: Variant = body.grip_pose(lh) if body != null and body.has_method("grip_pose") else null
				var lp: Vector3 = (lg as Transform3D).origin if lg is Transform3D else (lh as XRController3D).global_position
				if sp is Vector3 and (cur * (sp as Vector3)).distance_to(lp) < SUPPORT_STEER_M:
					var have := (cur.basis * (sp as Vector3)).normalized()
					var want := (lp - gp.origin).normalized()
					if (lp - gp.origin).length() > 0.08 and have.dot(want) > 0.0:
						cur.basis = (Basis(Quaternion(have, want)) * cur.basis).orthonormalized()
			return cur
		return null
	var head = player.get("head")
	if head is Node3D:
		var h := head as Node3D
		var pos := h.global_transform * DESKTOP_OFFSET
		var aim := h.global_position - h.global_basis.z * DESKTOP_AIM_M
		var b := Basis.looking_at(aim - pos, h.global_basis.y)
		return Transform3D(b.rotated(b.z.normalized(), DESKTOP_ROLL).orthonormalized(), pos)
	return null

var _support := false
var _grip: Dictionary = {}       ## WeaponGrip record of the held weapon on the body's skeleton
var _grip_for := ""
var _grip_wait := false   ## the hold's clips were still loading when it was asked for: asked again
var _posed_body: Object = null

## -1: the support hand by the input (VR: the left trigger; desktop: two-handed weapons); 0 / 1: forced off / on
## (captures: the game's hip-fire frames have the left hand off the weapon)
var support_override := -1

func _support_held() -> bool:
	if held == null:
		return false
	if support_override >= 0:
		return support_override == 1 and held.is_two_handed()
	if not Game.is_xr:
		return held.is_two_handed()
	var lh = player.get("left_hand")
	return lh is XRController3D and (lh as XRController3D).get_has_tracking_data() and (lh as XRController3D).get_float("trigger") > 0.6

## The body's hands on the held weapon (VrBody.hand_override, from the game's first-person grip: WeaponGrip): the
## right hand where its PH_R_Hand carries the weapon's Gun_GripR, the left on the support grip while it is held.
func _update_grip() -> void:
	var body = player.get("body")
	if body == null or not ("hand_override" in body):
		return
	var ho: Dictionary = body.hand_override
	if held == null or _hidden_seated() or not held.visible or held.model == null or body.get("avatar") == null:
		ho.erase("R")
		ho.erase("L")
		_grip_for = ""
		return
	_grip_record()
	if _posed_body != body and body.has_signal("arms_posed"):
		_posed_body = body
		body.arms_posed.connect(_on_arms_posed)
	if _grip.is_empty():
		# no first-person grip (melee weapons, an old weapons pack): the hand stays on its controller, its fingers
		# closed on the handle (the 10-18 playtest's pistol floated above an open hand)
		var trig := 0.0
		var rh = player.get("right_hand")
		if rh is XRController3D:
			trig = (rh as XRController3D).get_float("trigger")
		ho["R"] = {"curl": Vector2(1.0, maxf(trig, 0.5))}
		ho.erase("L")
		return
	var mb := WeaponGrip.model_in_ph()
	var ph := Transform3D(held.model.global_basis.orthonormalized() * held.grip_turn.inverse() * mb.inverse(), held.global_position)
	ho["R"] = {"ph": ph, "loc": _grip["r_loc"], "fingers": _grip["r_fingers"]}
	if _support and bool(_grip.get("support", false)):
		ho["L"] = {"ph": ph * Transform3D(Basis(), mb * (_grip["l_shift"] as Vector3)), "loc": (_grip["l_rel"] as Transform3D).affine_inverse(),
			"fingers": _grip["l_fingers"], "optional": true}
	else:
		ho.erase("L")

## The held weapon's first-person grip on the body's skeleton (WeaponGrip.for_weapon), cached per weapon; {} for
## none (no body, no clip set for the weapon).
func _grip_record() -> Dictionary:
	var body = player.get("body") if player != null else null
	if held == null or body == null or body.get("avatar") == null:
		return {}
	if _grip_for != held.weapon_name or (_grip.is_empty() and _grip_wait):
		_grip_wait = WeaponGrip.dicts_for(held.info).any(func(d) -> bool: return CombatClips.loading(str(d)))
		_grip_for = held.weapon_name
		_grip = WeaponGrip.for_weapon(held.info, body.avatar.skeleton)
	return _grip

## After the arm IK (VR): the weapon's grip goes where the hand actually is (an arm shorter than the player's, at full
## stretch, left the hand short of the controller and the weapon floating ahead of it: the 10-14 headset video); its
## aim stays the controller's.
func _on_arms_posed(skel: Skeleton3D) -> void:
	if (not Game.is_xr and OS.get_environment("QC_DEBUG_GRIP") != "1") or held == null or _grip.is_empty() or _hidden_seated():
		return
	var body = player.get("body")
	if body == null or not (body.hand_override as Dictionary).has("R"):
		return
	var hi := skel.find_bone("SKEL_R_Hand")
	if hi < 0:
		return
	var hand := skel.global_transform * skel.get_bone_global_pose(hi)
	if OS.get_environment("QC_DEBUG_GRIP") == "1" and Engine.get_process_frames() % 60 == 0:
		var want: Transform3D = (body.hand_override["R"]["ph"] as Transform3D) * (_grip["r_loc"] as Transform3D).affine_inverse()
		var q0 := hand.basis.orthonormalized().get_rotation_quaternion()
		var q1 := want.basis.orthonormalized().get_rotation_quaternion()
		print("[gripdbg] hand %s want %s angle %.1f deg, dist %.3f, fingers %d" % [hand.origin, want.origin,
			rad_to_deg(q0.angle_to(q1)), hand.origin.distance_to(want.origin), (_grip["r_fingers"] as Dictionary).size()])
	held.global_position = hand * (_grip["r_loc"] as Transform3D).origin

static func _frame(barrel: Vector3, up: Vector3) -> Basis:
	var z := -barrel.normalized()
	var x := up.cross(z).normalized()
	if x.length_squared() < 1e-6:
		x = Vector3.RIGHT
	var y := z.cross(x).normalized()
	return Basis(x, y, z)

static func _grip_from_tracker(c: XRController3D) -> Variant:
	var tr := XRServer.get_tracker(c.tracker) as XRPositionalTracker
	if tr == null:
		return null
	var p := tr.get_pose(&"grip")
	if p == null or not p.has_tracking_data:
		return null
	var origin := c.get_parent() as Node3D
	return (origin.global_transform if origin else Transform3D.IDENTITY) * p.get_adjusted_transform()

# -- the HUD and the weapon wheel ---------------------------------------------------------------------------------

func _build_hud() -> void:
	hud = WeaponHud.new()
	hud.name = "WeaponHud"
	# the wheel's highlight is the protagonist's colour (hud.gfx charColourEnum: HUD_COLOUR_MICHAEL / FRANKLIN /
	# TREVOR); the player's ped as Player reads it (--ped=player_zero / one / two)
	for a in OS.get_cmdline_user_args() + preload("res://scripts/world/quest_world.gd").extra_args():
		if a.begins_with("--ped="):
			hud.character = {"player_zero": "michael", "player_one": "franklin", "player_two": "trevor"}.get(a.trim_prefix("--ped="), "michael")
	hud.vibrate.connect(func(intensity: float, seconds: float) -> void:
		var hand: Variant = player.get("right_hand") if player != null else null
		if hand is XRController3D:
			(hand as XRController3D).trigger_haptic_pulse("haptic", 0.0, clampf(intensity / 255.0, 0.05, 1.0), seconds, 0.0))
	if Wanted.exists():
		wanted = Wanted.new()
		wanted.name = "Wanted"
		wanted.player = player
		wanted.hud = hud
		add_child(wanted)
		health = PlayerHealth.new()
		health.name = "PlayerHealth"
		health.wanted = wanted
		add_child(health)
		# the hit indicator (visualsettings misc.DamageOverlay.FP.*; the 11-07 playtest)
		var ov = DmgOverlay.new()
		ov.player = player
		add_child(ov)
		health.hit.connect(ov.on_hit)
		# WASTED / BUSTED and the respawn (respawn.json, converter/respawn_data.py)
		if DeathFlow.exists():
			death = DeathFlow.new()
			death.name = "DeathFlow"
			death.weapons = self
			death.player = player
			add_child(death)
			health.flow_handles = true
			health.died.connect(death.wasted)
			death.respawned.connect(func(_k: String, _s: Dictionary) -> void: health.dead = false)
		dispatch = PoliceDispatch.new()
		dispatch.name = "PoliceDispatch"
		dispatch.player = player
		dispatch.wanted = wanted
		dispatch.health = health
		add_child(dispatch)
	if Melee.exists():
		melee = Melee.new()
		melee.name = "Melee"
		melee.weapons = self
		add_child(melee)
	if AmmuNation.exists():
		shop = AmmuNation.new()
		shop.name = "AmmuNation"
		shop.weapons = self
		hud.add_child(shop)
		shop.closed.connect(func() -> void:
			_shop_in_store = false
			_turn_hold(false))
	hud.attachments_wanted.connect(func(h: int) -> void:
		var n := _name_for_hash(h)
		var labels: Array = []
		# the fitted components (the defaults whose attach bone no owned one took, then the owned ones) that
		# weaponcomponents.meta marks bShownOnWheel: the bar's sniper reads "Scope / Suppressor" (its default
		# scope listed), the pistol "Suppressor" (its default clip not)
		var own: Array = owned.get(n, [])
		var taken := {}
		for c in own:
			for e in WeaponData.get_info(n).get("components", []):
				if str(e.get("name", "")) == str(c):
					taken[str(e.get("attach_bone", ""))] = true
		var fitted: Array = []
		for e in WeaponData.get_info(n).get("components", []) if n != "" and n != WeaponData.UNARMED else []:
			if bool(e.get("default", false)) and not taken.has(str(e.get("attach_bone", ""))):
				fitted.append(str(e["name"]))
		fitted.append_array(own)
		for c in fitted:
			var ci := WeaponData.component(str(c))
			if not bool(ci.get("bShownOnWheel", true)):
				continue
			var t := GfxText.raw(str(ci.get("LocName", "")))
			if t != "":
				labels.append(t)
		# a weapon that takes wheel-shown attachments but has none fitted: "No Attachments" (the bar's SMG, rifle,
		# shotgun); melee, thrown and the RPG (none to take) show nothing. The text is the global table's entry
		# 66a15f08 (its label name is not known: looked up by hash)
		if labels.is_empty() and n != "" and n != WeaponData.UNARMED:
			for e in WeaponData.get_info(n).get("components", []):
				if bool(WeaponData.component(str(e.get("name", ""))).get("bShownOnWheel", false)):
					labels.append(str(GfxText._table("global").get_text("66a15f08", "")))
					break
		# answered after the movie's SET_POINTER finishes (it hides the list right after asking, as the game's
		# reply comes from code later)
		hud.set_attachment_labels.call_deferred(labels))
	hud.sound.connect(func(n: String, sound_set: String) -> void: WeaponAudio.play_frontend(self, n, sound_set))
	if Game.is_xr:
		hud_panel = GfxPanel3D.make(hud, Vector2i(int(WeaponHud.STAGE.x), int(WeaponHud.STAGE.y)), HUD_SIZE_M)
		hud_panel.name = "WeaponHudPanel"
		WeaponHud.configure_panel(hud_panel)   # (weapon wheel round 11-30: a composition layer from a copy)
		hud_panel.top_level = true
		add_child(hud_panel)
	else:
		_hud_layer = CanvasLayer.new()
		_hud_layer.layer = 40
		add_child(_hud_layer)
		_hud_layer.add_child(hud)
		_build_wheel_backdrop()

## The HUD stage over the view: desktop scaled to the window; VR on its panel HUD_DIST ahead of the eyes, shown
## only while something is on it (an empty transparent quad still costs fill on the Quest).
func _place_hud() -> void:
	if hud == null:
		return
	if _hud_layer != null:
		var vs := get_viewport().get_visible_rect().size
		var k := minf(vs.x / WeaponHud.STAGE.x, vs.y / WeaponHud.STAGE.y)
		hud.scale = Vector2(k, k)
		hud.position = (vs - WeaponHud.STAGE * k) * 0.5
		return
	if hud_panel == null:
		return
	hud_panel.visible = hud.is_showing()
	var cam := get_viewport().get_camera_3d()
	if cam == null or not hud_panel.visible:
		return
	var t := cam.global_transform
	hud_panel.global_transform = Transform3D(t.basis, t.origin + t.basis * Vector3(0.0, 0.0, -HUD_DIST))

func _show_weapon() -> void:
	if hud == null:
		return
	hud.set_weapon(held.weapon_name if held else WeaponData.UNARMED)
	_show_ammo()

## Stability round 7: the ammo display's movie call (5 ms on the desktop proxy: the AVM1 SET_AMMO_COUNT) is made
## in the frame after the change, not inside the shot's frame (held.fire emits ammo_changed every shot).
var _ammo_dirty := -1

func _show_ammo() -> void:
	_ammo_dirty = Engine.get_process_frames()

func _push_ammo() -> void:
	if _ammo_dirty < 0 or Engine.get_process_frames() <= _ammo_dirty:
		return
	_ammo_dirty = -1
	if hud == null or held == null:
		return
	if WeaponData.is_thrown(held.info):
		hud.set_ammo(held.ammo_reserve, 0, 1)   # a count only (clip size 1: the movie leaves the clip blank)
		return
	hud.set_ammo(held.ammo_reserve, held.ammo_in_clip, held.clip_size())

## The weapons the player carries on the wheel (unarmed and the arsenal), each segment's pick selected.
func _wheel_entries() -> Array:
	var cur := held.weapon_name if held else WeaponData.UNARMED
	var out: Array = []
	for n in [WeaponData.UNARMED] + weapons:
		var e := {"name": n, "equipped": n == cur, "ammo": -1, "clip": -1, "clip_size": 0}
		if n != WeaponData.UNARMED:
			var info := WeaponData.get_info(n)
			var cs := WeaponData.clip_size(info)
			var key := str(info.get("ammo", n))
			if held and n == cur:
				e["ammo"] = held.ammo_reserve
				e["clip"] = held.ammo_in_clip
			elif WeaponData.is_thrown(info):
				e["ammo"] = int(ammo.get(key, int(info.get("ammo_max", 0))))
				e["clip"] = int(clips.get(n, cs))
			else:
				var total := _ammo_total(key) if ammo.has(key) else int(info.get("ammo_max", 0))
				var c := mini(int(clips.get(n, cs)), total)
				e["ammo"] = maxi(0, total - c)
				e["clip"] = c
			e["clip_size"] = cs
		out.append(e)
	# seated (controls round 12-01): the seat's drive-by weapons only (DriveBy: vehiclelayouts.meta; a car's driver the
	# pistols and the one-handed SMGs), the rest unselectable (the movie's SET_PLAYER_WEAPON_WHEEL `selectable`, as the
	# game's wheel in a car); unarmed stays (it puts the gun away)
	var seated := _seated() and not VehButtons.old
	var info_db := _veh_wheel_info() if seated else ""
	for e in out:
		e["selectable"] = not seated or str(e["name"]) == WeaponData.UNARMED or DriveBy.allows(info_db, str(e["name"]))
	# each segment: its remembered pick, else its first weapon in the game's navigate order (seated: a selectable one
	# before the rest)
	var first: Dictionary = {}
	for e in out:
		var seg := WeaponData.wheel_index(str(e["name"]))
		if not first.has(seg) or _seg_before(e, first[seg] as Dictionary):
			first[seg] = e
	for e in out:
		var seg := WeaponData.wheel_index(str(e["name"]))
		var pick: String = str(seg_pick.get(seg, ""))
		var fe: Dictionary = first[seg]
		if pick == "" or (seated and bool(fe["selectable"]) and not _entry_selectable(out, pick)):
			pick = str(fe["name"])
		e["selected"] = e["name"] == pick
	return out

## The wheel's segment order: selectable before not, then the game's navigate order.
func _seg_before(a: Dictionary, b: Dictionary) -> bool:
	if bool(a["selectable"]) != bool(b["selectable"]):
		return bool(a["selectable"])
	return WeaponData.navigate_rank(str(a["name"])) < WeaponData.navigate_rank(str(b["name"]))

func _entry_selectable(entries: Array, n: String) -> bool:
	for e in entries:
		if str(e["name"]) == n:
			return bool(e["selectable"])
	return false

## The world behind the open wheel, desktop: blurred, desaturated and darkened as the game shows it (bar
## combat2_wheel_*). environment.json's candidates are hud_def_blur (screen blur 1) and hud_def_desat_<character>
## (desaturation 0.423 with a shift towards the character's colour); which ones the game's code applies is
## INFERRED, and the strengths here are FITTED by eye. VR: none (forced; no full-screen pass in the Quest budget).
var _wheel_backdrop: ColorRect

func _build_wheel_backdrop() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 39
	add_child(layer)
	_wheel_backdrop = ColorRect.new()
	_wheel_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	_wheel_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sh := Shader.new()
	sh.code = """shader_type canvas_item;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform float blur_lod = 2.6;
uniform float desat = 0.423;
uniform float dim = 0.8;
void fragment() {
	vec3 c = textureLod(screen_tex, SCREEN_UV, blur_lod).rgb;
	float g = dot(c, vec3(0.299, 0.587, 0.114));
	COLOR = vec4(mix(c, vec3(g), desat) * dim, 1.0);
}
"""
	var m := ShaderMaterial.new()
	m.shader = sh
	_wheel_backdrop.material = m
	_wheel_backdrop.visible = false
	layer.add_child(_wheel_backdrop)

func open_wheel() -> void:
	if hud == null or wheel_open:
		return
	wheel_open = true
	if _wheel_backdrop != null:
		_wheel_backdrop.visible = true
	# (weapon wheel round 11-30: the opening's parts as sections, wheel.open.*)
	var t0 := Time.get_ticks_usec()
	var entries := _wheel_entries()
	var t1 := Time.get_ticks_usec()
	if _prep_sent >= 0 and entries == _prep_entries:
		# (sent while the grip was held: the rest of the calls, if any)
		for i in range(_prep_sent, _prep_calls.size()):
			hud.send_wheel_call(_prep_calls[i])
	else:
		hud.set_wheel(entries)
	_prep_reset()
	var t2 := Time.get_ticks_usec()
	# every segment's current pick: parsed on the worker while the wheel is open, ready when it closes
	var pre: Array = []
	for e in entries:
		if bool(e.get("selected", false)) and str(e["name"]) != WeaponData.UNARMED:
			pre.append_array(HeldWeapon.models_of(str(e["name"])))
	HeldWeapon.preload_models(pre)
	var t3 := Time.get_ticks_usec()
	_wheel_seg = WeaponData.wheel_index(held.weapon_name if held else WeaponData.UNARMED)
	_mouse_ptr = Vector2.ZERO
	hud.open_wheel(_wheel_seg)
	var t4 := Time.get_ticks_usec()
	_stats_for_pointer()
	var t5 := Time.get_ticks_usec()
	FrameProbe.add("wheel.open.entries", t1 - t0)
	FrameProbe.add("wheel.open.set", t2 - t1)
	FrameProbe.add("wheel.open.models", t3 - t2)
	FrameProbe.add("wheel.open.show", t4 - t3)
	FrameProbe.add("wheel.open.stats", t5 - t4)
	# the right stick points on the wheel: no turning meanwhile
	if player != null and "turn_speed_scale" in player:
		_turn_saved = [player.get("turn_mode"), player.get("turn_speed_scale")]
		player.set("turn_mode", 0)
		player.set("turn_speed_scale", 0.0)

## Closes the wheel; `equip`: takes the weapon the wheel points at (its segment's current pick).
func close_wheel(equip: bool) -> void:
	if not wheel_open:
		return
	wheel_open = false
	if _wheel_backdrop != null:
		_wheel_backdrop.visible = false
	var h := hud.current_hash
	hud.close_wheel()
	if _turn_saved.size() == 2 and player != null:
		player.set("turn_mode", _turn_saved[0])
		player.set("turn_speed_scale", _turn_saved[1])
	_turn_saved = []
	if not equip or h == 0:
		return
	var n := _name_for_hash(h)
	if n == "":
		return
	if _seated() and not VehButtons.old:
		# (12-01: in a vehicle only the seat's drive-by weapons are taken; unarmed puts the drive-by gun away)
		if n != WeaponData.UNARMED and not DriveBy.allows(_veh_wheel_info(), n):
			return
		if n == WeaponData.UNARMED and driveby:
			_set_driveby(false)
	seg_pick[WeaponData.wheel_index(n)] = n
	var cur := held.weapon_name if held else WeaponData.UNARMED
	if n != cur:
		select(weapons.find(n))

func _name_for_hash(h: int) -> String:
	for n in [WeaponData.UNARMED] + weapons:
		if WeaponData.weapon_hash(n) == h:
			return n
	return ""

func _stats_for_pointer() -> void:
	var n := _name_for_hash(hud.current_hash)
	var extra := {}
	for c in owned.get(n, []):
		var ci := WeaponData.component(str(c))
		for k in ["HudDamage", "HudSpeed", "HudAccuracy", "HudRange"]:
			extra[k] = float(extra.get(k, 0.0)) + float(ci.get(k, 0.0))
	# melee weapons show no stats panel (bar combat2_wheel_melee; thrown and heavy weapons do)
	var melee := n == "" or n == WeaponData.UNARMED or str(WeaponData.get_info(n).get("group", "")) == "GROUP_MELEE"
	hud.set_stats({} if melee else WeaponData.get_info(n), extra)

## A component for a weapon (the player bought it): owned from now on, put on at once when the weapon is out.
## False when the weapon does not take it.
func owns(weapon: String) -> bool:
	return weapon in weapons

## A weapon for the player (bought): carried from now on, loaded (one clip) with nothing in reserve when its
## ammo type is new (INFERRED: how much ammo comes with a purchase is the script's, unread); ammo is bought apart.
## A weapon's tint (the shop): kept per weapon, shown at once when it is drawn.
func set_tint(weapon: String, tint: int) -> void:
	tints[weapon] = tint
	if held != null and held.weapon_name == weapon:
		held.set_tint(tint)

func give_weapon(weapon: String) -> void:
	if weapon in weapons or not weapon in all_weapons:
		return
	weapons.append(weapon)
	weapons.sort_custom(func(a, b): return all_weapons.find(a) < all_weapons.find(b))
	var info := WeaponData.get_info(weapon)
	var key := str(info.get("ammo", weapon))
	if not ammo.has(key):
		ammo[key] = WeaponData.clip_size(info)   # the one clip it comes loaded with (the type's total)
	if held != null:
		index = weapons.find(held.weapon_name)

## Rounds for a weapon's ammo type (a script's GIVE_WEAPON_TO_PED / the weapons cheat), on top of what is carried;
## capped at the ammo type's maximum when the data has one.
func add_ammo(weapon: String, rounds: int) -> void:
	if rounds <= 0:
		return
	var info := WeaponData.get_info(weapon)
	var key := str(info.get("ammo", weapon))
	var total := int(ammo.get(key, 0)) + rounds
	var cap := int(info.get("ammo_max", 0))
	ammo[key] = mini(total, cap) if cap > 0 else total
	if held != null:
		held.ammo_changed.emit()

## The store the player stands in (the shop's menu opens with the context button there), the stick for its menu.
func _shop_update() -> void:
	if shop == null or player == null:
		return
	_store = AmmuNation.store_at(player.global_position) if not _seated() else {}
	if shop.open:
		if _store.is_empty() and _shop_in_store:
			shop.close_shop()   # walked out
			return
		_turn_hold(true)
		var rh = player.get("right_hand")
		if rh is XRController3D:
			var y: float = (rh as XRController3D).get_vector2("primary").y
			if absf(y) > 0.6 and not _shop_stick_held:
				_shop_stick_held = true
				shop.input("up" if y > 0.0 else "down")
			elif absf(y) < 0.3:
				_shop_stick_held = false

## The right stick drives a menu: no turning meanwhile (as the wheel).
func _turn_hold(on: bool) -> void:
	if player == null or not "turn_speed_scale" in player:
		return
	if on and _turn_saved.is_empty():
		_turn_saved = [player.get("turn_mode"), player.get("turn_speed_scale")]
		player.set("turn_mode", 0)
		player.set("turn_speed_scale", 0.0)
	elif not on and _turn_saved.size() == 2 and not wheel_open:
		player.set("turn_mode", _turn_saved[0])
		player.set("turn_speed_scale", _turn_saved[1])
		_turn_saved = []

func give_component(weapon: String, cname: String) -> bool:
	var takes := false
	for c in WeaponData.get_info(weapon).get("components", []):
		takes = takes or str(c["name"]) == cname
	if not takes:
		return false
	var list: Array = owned.get(weapon, [])
	# one component per attach bone: a new clip / muzzle device replaces the owned one on that bone
	var bone := ""
	for c in WeaponData.get_info(weapon).get("components", []):
		if str(c["name"]) == cname:
			bone = str(c.get("attach_bone", ""))
	for o in list.duplicate():
		for c in WeaponData.get_info(weapon).get("components", []):
			if str(c["name"]) == str(o) and str(c.get("attach_bone", "")) == bone:
				list.erase(o)
	list.append(cname)
	owned[weapon] = list
	if held and held.weapon_name == weapon:
		held.equip_component(cname)
		_show_ammo()
	return true

func take_component(weapon: String, cname: String) -> void:
	(owned.get(weapon, []) as Array).erase(cname)
	if held and held.weapon_name == weapon:
		held.remove_component(cname)
		_show_ammo()

## Weapon wheel round (11-30): the wheel's weapons sent while the grip is held. The WHEEL_HOLD_S before the wheel opens
## (17 frames at 72 fps, 11 at 45) were idle and the opening frame sent the movie every weapon (CLEAR and one
## SET_PLAYER_WEAPON_WHEEL each: WeaponHud.set_wheel) besides SHOW and the stats (`weapons.wheel` 35.5 ms at the open on
## the headset, 11-30). Now the CLEAR and the calls go out during the hold, PREP_PER_FRAME a frame from PREP_AFTER_S on
## (a quick tap to switch weapons is shorter and sends nothing), the same calls in the same order; the wheel stays hidden
## meanwhile (SHOW makes it visible). At the opening the weapons are read again: the same list goes out no more (only the
## calls not yet sent), a changed one (a shot, a purchase in between) is sent whole as before. The "wheel active" flag the
## calls set (WeaponHud.wheel_open) is taken back after each step: during the hold the stage stays as it was. Desktop
## (Tab opens at once): no hold, all at the opening. QC_OLD_WHEEL=1: all at the opening.
const PREP_AFTER_S := 0.08
const PREP_PER_FRAME := 6
var _prep_entries: Array = []
var _prep_calls: Array = []
var _prep_sent := -1           ## calls sent during the hold; -1: none (no CLEAR sent either)

## QC_OLD_WHEEL_PREP=1: the calls all at the opening (the rest of the round stays)
static var OLD_PREP := OS.get_environment("QC_OLD_WHEEL_PREP") == "1"

func _prep_step() -> void:
	if WeaponHud.old_wheel() or OLD_PREP or hud == null or _grip_t < PREP_AFTER_S:
		return
	if _prep_sent < 0:
		_prep_entries = _wheel_entries()
		_prep_calls = hud.wheel_calls(_prep_entries)
		hud.clear_wheel_data()
		_prep_sent = 0
		return
	var n := mini(_prep_sent + PREP_PER_FRAME, _prep_calls.size())
	var was_open := hud.wheel_open
	for i in range(_prep_sent, n):
		hud.send_wheel_call(_prep_calls[i])
	_prep_sent = n
	# (11-30 follow-up) the calls set the stage's "wheel active" flag (SET_WEAPON_WHEEL_ACTIVE), which alone put the HUD
	# stage up (WeaponHud.is_showing) with nothing on it for the rest of the hold: a composition layer shown, its
	# swapchain made, and hidden again on a quick switch. Taken back at once; the opening's SHOW shows the wheel (its
	# _visible keeps the stage up from then on, as the flag did)
	hud.wheel_open = was_open

func _prep_reset() -> void:
	_prep_sent = -1
	_prep_entries = []
	_prep_calls = []

## The grip let go before the wheel opened.
func _prep_cancel() -> void:
	if _prep_sent >= 0 and hud != null:
		hud.wheel_open = false
	_prep_reset()

func _wheel_input(delta: float) -> void:
	if _grip_down and not wheel_open:
		_grip_t += delta
		_prep_step()
		if _seated() and not VehButtons.old:
			# (the grip went onto the steering wheel's rim meanwhile: the driver's, not the wheel's)
			var d := _driver()
			if d != null and d.has_method("hand_on_wheel") and bool(d.call("hand_on_wheel", player.get("right_hand"))):
				_grip_down = false
				_prep_cancel()
				return
		if _grip_t >= WHEEL_HOLD_S and not get_tree().paused and (not _seated() or _veh_wheel_ok()):
			open_wheel()
	if not wheel_open:
		return
	if get_tree().paused or (_seated() and not _veh_wheel_ok()):
		close_wheel(false)
		return
	var v := _mouse_ptr
	var rh = player.get("right_hand") if player else null
	if rh is XRController3D:
		v = (rh as XRController3D).get_vector2("primary")
	var seg := WeaponHud.segment_for_direction(v)
	if seg >= 0 and seg != _wheel_seg:
		_wheel_seg = seg
		hud.point(seg)
		_stats_for_pointer()

# -- thrown weapons -----------------------------------------------------------------------------------------------

func _thrown_trigger(pressed: bool, delta: float) -> void:
	var t: Dictionary = held.info.get("thrown", {})
	if _rearm > 0.0:
		_rearm -= delta
		held.visible = _rearm <= 0.0 and held.ammo_reserve > 0
		if _rearm > 0.0:
			return
	if pressed and not _trigger_was and not _cooking and held.ammo_reserve > 0:
		_cooking = true
		_cook_t = 0.0
	if not _cooking:
		return
	_cook_t += delta
	var pin := not ("NoPullPin" in (t.get("projectile_flags", []) as Array))
	var lt := float(t.get("life_time", -1.0))
	if pin and lt > 0.0 and _cook_t >= lt:
		# cooked too long: it goes off in the hand
		_release_projectile(Vector3.ZERO, true)
		return
	if not pressed and _trigger_was:
		_release_projectile(_throw_velocity(t), false)

## The throw: VR the hand's release velocity scaled so a natural overarm throw leaves at the game's LaunchSpeed
## (ThrowRelease); desktop along the view raised by VerticalLaunchAdjustment at the speed that lands at WeaponRange on flat
## ground.
func _throw_velocity(t: Dictionary) -> Vector3:
	var cap := maxf(1.0, float(t.get("launch_speed", 25.0)))
	if Game.is_xr and _hand_hist.size() >= 2:
		return ThrowRelease.launch(_hand_hist, cap)
	var cam := get_viewport().get_camera_3d()
	var fwd := -cam.global_basis.z if cam else -held.global_basis.z
	var dir := (fwd + Vector3.UP * float(t.get("vertical_launch_adjustment", 0.0))).normalized()
	var theta := asin(clampf(dir.y, -0.99, 0.99))
	var g := float(ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)) * float(t.get("gravity_factor", 1.0))
	var s2 := sin(2.0 * theta)
	var v := sqrt(float(held.info.get("range", 30.0)) * g / s2) if s2 > 0.05 else cap
	return dir * minf(v, cap)

func _release_projectile(vel: Vector3, in_hand: bool) -> void:
	var t: Dictionary = held.info.get("thrown", {})
	var pin := not ("NoPullPin" in (t.get("projectile_flags", []) as Array))
	var p := ThrownProjectile.new()
	if not p.setup(held.weapon_name, _cook_t if pin else 0.0):
		_cooking = false
		return
	p.name = "Thrown_%s" % held.weapon_name
	p.thrower_rids = _exclude()
	var scene := get_tree().current_scene if get_tree().current_scene else get_tree().root
	scene.add_child(p)
	p.global_transform = held.global_transform
	if player is PhysicsBody3D:
		p.add_collision_exception_with(player as PhysicsBody3D)
	p.linear_velocity = vel
	p.angular_velocity = Vector3(randf_range(-6, 6), randf_range(-6, 6), randf_range(-6, 6)) if vel.length() > 1.0 else Vector3.ZERO
	_cooking = false
	held.ammo_reserve = held.ammo_reserve - 1
	_show_ammo()
	if in_hand:
		p.explode()
	if held.ammo_reserve <= 0:
		select(-1)
		return
	_rearm = REARM_S
	held.visible = false
