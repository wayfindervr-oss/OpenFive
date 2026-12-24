extends SceneTree
## Measures how the game's weapon clips hold a weapon (headless, no rendering): a protagonist posed at frame 0 of
## each clip; prints PH_R_Hand in SKEL_R_Hand's frame, the barrel (+X of PH_R_Hand) against the ped's facing, the
## palm's distance to the weapon's Gun_GripR under the two attachment readings (weapon origin on PH_R_Hand, or
## Gun_GripR on it), and the left hand against the weapon's Gun_GripL.
##   Godot --headless --path . --script res://scripts/combat/tools/grip_probe.gd -- [ped] [weapon]

const CLIPS := [
	["weapons@pistol@", "aim_med_loop"],
	["weapons@first_person@aim_rng@generic@pistol@shared@core", "aim_med_loop"],
	["weapons@first_person@aim_rng@generic@assault_rifle@shared@core", "aim_med_loop"],
	["weapons@first_person@aim_rng@generic@projectile@shared@core", "aim_med_loop"],
	["weapons@first_person@aim_idle@generic@projectile@shared@core", "aim_med_loop"],
	["weapons@first_person@aim_idle@generic@projectile@misc@stickybomb@", "aim_med_loop"],
	["weapons@first_person@aim_idle@generic@projectile@misc@shared@core", "aim_med_loop"],
	["weapons@first_person@aim_rng@generic@submachine_gun@shared@core", "aim_med_loop"],
	["weapons@first_person@aim_rng@generic@shotgun@shared@core", "aim_med_loop"],
	["weapons@first_person@aim_rng@generic@submachine_gun@shared@core", "grip_med"],
	["weapons@first_person@aim_rng@generic@shotgun@shared@core", "grip_med"],
	["weapons@first_person@aim_rng@generic@sniper_rifle@shared@core", "grip_med"],
	["weapons@first_person@aim_rng@generic@light_machine_gun@shared@core", "grip_med"],
]
## grip-only layers (grip_med: the left hand) are posed over this aim clip
const BASE := ["weapons@first_person@aim_rng@generic@assault_rifle@shared@core", "aim_med_loop"]
const GROUP_WEAPON := {"pistol": "WEAPON_PISTOL", "projectile": "WEAPON_GRENADE", "submachine_gun": "WEAPON_SMG",
	"shotgun": "WEAPON_PUMPSHOTGUN", "sniper_rifle": "WEAPON_SNIPERRIFLE", "light_machine_gun": "WEAPON_MG"}

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var ped := args[0] if args.size() > 0 else "player_two"
	var av := PedAvatar.new()
	get_root().add_child(av)
	if not av.load_ped(ped):
		quit(1)
		return
	var sk := av.skeleton
	for c in CLIPS:
		var weapon := "WEAPON_CARBINERIFLE"
		for k in GROUP_WEAPON:
			if ("@%s@" % k) in c[0]:
				weapon = GROUP_WEAPON[k]
		if args.size() > 1:
			weapon = args[1]
		var lib := CombatClips.library(c[0])
		if not lib.has_animation(c[1]):
			print("[grip] missing ", c[0], "/", c[1])
			continue
		sk.reset_bone_poses()
		var a := lib.get_animation(c[1])
		if c[1] == "grip_med":
			_pose(sk, CombatClips.library(BASE[0]).get_animation(BASE[1]))
		for ti in a.get_track_count():
			var bn := str(a.track_get_path(ti).get_concatenated_subnames())
			var bi := sk.find_bone(bn)
			if bi < 0:
				continue
			match a.track_get_type(ti):
				Animation.TYPE_POSITION_3D:
					sk.set_bone_pose_position(bi, a.position_track_interpolate(ti, 0.0))
				Animation.TYPE_ROTATION_3D:
					sk.set_bone_pose_rotation(bi, a.rotation_track_interpolate(ti, 0.0))
		var g := func(n: String) -> Transform3D:
			var bi := sk.find_bone(n)
			var t := Transform3D()
			while bi >= 0:
				t = sk.get_bone_pose(bi) * t
				bi = sk.get_bone_parent(bi)
			return t
		var ph: Transform3D = g.call("PH_R_Hand")
		var hand: Transform3D = g.call("SKEL_R_Hand")
		var loc := hand.affine_inverse() * ph
		var info := WeaponData.get_info(weapon)
		var gr: Vector3 = WeaponData.bone(info, "Gun_GripR").get("pos", Vector3.ZERO)
		var gl: Variant = WeaponData.bone(info, "Gun_GripL").get("pos", null)
		var palm: Vector3 = (hand.origin + (g.call("SKEL_R_Finger10") as Transform3D).origin + (g.call("SKEL_R_Finger20") as Transform3D).origin
			+ (g.call("SKEL_R_Finger40") as Transform3D).origin) * 0.25
		var root: Transform3D = g.call("SKEL_ROOT")
		print("[grip] %s/%s (%s)" % [c[0], c[1], weapon])
		print("  PH_R_Hand in SKEL_R_Hand: pos %s  euler(deg) %s" % [loc.origin, loc.basis.get_euler() * 180.0 / PI])
		print("  barrel (PH +X) skel %s  up (PH +Y) %s  root fwd(+Y of root) %s" % [ph.basis.x.normalized(), ph.basis.y.normalized(), root.basis.y.normalized()])
		print("  palm -> grip: origin-on-PH %.3f m, GripR-on-PH %.3f m" % [palm.distance_to(ph * gr), palm.distance_to(ph.origin)])
		var lh: Transform3D = g.call("SKEL_L_Hand")
		var lpalm: Vector3 = (lh.origin + (g.call("SKEL_L_Finger10") as Transform3D).origin + (g.call("SKEL_L_Finger20") as Transform3D).origin
			+ (g.call("SKEL_L_Finger40") as Transform3D).origin) * 0.25
		var lph: Transform3D = g.call("PH_L_Hand")
		var ik_l: Transform3D = g.call("IK_L_Hand")
		print("  left palm in weapon frame (origin-on-PH): %s  (GripR-on-PH): %s" % [ph.affine_inverse() * lpalm, ph.affine_inverse() * lpalm + gr])
		print("  PH_L_Hand in weapon frame (origin-on-PH): %s ; IK_L_Hand: %s" % [ph.affine_inverse() * lph.origin, ph.affine_inverse() * ik_l.origin])
		if gl != null:
			print("  Gun_GripL %s Gun_GripR %s" % [gl, gr])
		var lrel := ph.affine_inverse() * lh
		print("  SKEL_L_Hand in PH_R frame: pos %s euler %s" % [lrel.origin, lrel.basis.get_euler() * 180.0 / PI])
		var ikl := ph.affine_inverse() * ik_l
		print("  IK_L_Hand in PH_R frame: pos %s euler %s ; parent %s" % [ikl.origin, ikl.basis.get_euler() * 180.0 / PI,
			sk.get_bone_name(sk.get_bone_parent(sk.find_bone("IK_L_Hand")))])
	quit(0)

static func _pose(sk: Skeleton3D, a: Animation) -> void:
	for ti in a.get_track_count():
		var bi := sk.find_bone(str(a.track_get_path(ti).get_concatenated_subnames()))
		if bi < 0:
			continue
		match a.track_get_type(ti):
			Animation.TYPE_POSITION_3D:
				sk.set_bone_pose_position(bi, a.position_track_interpolate(ti, 0.0))
			Animation.TYPE_ROTATION_3D:
				sk.set_bone_pose_rotation(bi, a.rotation_track_interpolate(ti, 0.0))
