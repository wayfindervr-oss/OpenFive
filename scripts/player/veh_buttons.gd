extends RefCounted
## Vehicle buttons (controls round 12-01, the user's request: "instead of having both X and A be enter/exit vehicle,
## lets make B. And while inside the vehicle, I want A to be the emergency brake. The X button in the vehicle can be
## the button to bring up the weapon. We should be able to also select different weapons inside a vehicle with the
## wheel selector, but only choose between pistols and SMGS"). A VR control-scheme change the user asked for (FORMATS
## "Vehicle buttons 12-01"). On the Touch controllers:
##   right B                  get in / get out (on foot and seated; Player.interacted). Not while B belongs to something
##                            already up: the phone (its back), the weapon wheel (paging), Ammu-Nation's menu (back)
##   right A (seated)         the handbrake (VehicleDriver: GtaVehicle.handbrake, the scripts' INPUT_VEH_HANDBRAKE);
##                            in the submersible its descend, as before
##   left X (seated)          the drive-by gun up / down (PlayerWeapons.toggle_driveby); in a seat with weapons of its
##                            own it fires them (held), in the submersible it ascends (the pad's own X)
##   right grip held (seated, off the steering wheel's rim, in a seat with a drive-by)   the weapon wheel, the seat's
##                            drive-by weapons only (vehiclelayouts.meta: a car's driver the pistols and the one-handed
##                            SMGs); the rest show unselectable
## Before (QC_OLD_VEH_BUTTONS=1): right A or left X got in / out, the right grip was the handbrake, right B drew the
## drive-by gun (fired an armed seat's weapons, ascended the submersible), no weapon wheel seated.
## Desktop: unchanged (E in / out, Space handbrake, Q drive-by).

static var old: bool = OS.get_environment("QC_OLD_VEH_BUTTONS") not in ["", "0"]

## Whether a Touch button press gets in / out (`left`: the left controller's).
static func is_interact(button: String, left: bool) -> bool:
	if old:
		return button == "ax_button"
	return button == "by_button" and not left

## Whether something already up owns the right B (the press is its, not a get in / out): the rig's PlayerWeapons
## (its wheel open, Ammu-Nation's menu open, the phone out).
static func b_taken(rig: Node) -> bool:
	if old or rig == null:
		return false
	var w: Node = rig.get_node_or_null("Weapons")
	return w != null and w.has_method("b_owned") and bool(w.call("b_owned"))
