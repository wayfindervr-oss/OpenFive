extends SceneTree
## Renders the game's weapon HUD (WeaponHud: hud.gfx HUD_WEAPON_WHEEL / _STATS / HUD_WEAPON_ICON) to PNG on the
## 1280 x 720 HUD stage. Needs a real renderer (window parked off-screen):
##   Godot --path . --position -30000,-30000 --resolution 1280x720 --script res://scripts/combat/tools/weapon_hud_shot.gd -- \
##       [--segment=0] [--page=0] [--weapon=WEAPON_PISTOL] [--ammo=120,9,12] [--no-wheel] [--bg=0.18] --out=captures/combat_hud/wheel.png

const Hud := preload("res://scripts/combat/weapon_hud.gd")
var hud: Hud
var _frames := 0
var _args := {}

func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		_args[kv[0]] = kv[1] if kv.size() > 1 else "1"
	root.size = Vector2i(1280, 720)
	var bg := ColorRect.new()
	var g := float(_args.get("bg", "0.18"))
	bg.color = Color(g, g * 1.1, g * 1.2)
	bg.size = Vector2(1280, 720)
	root.add_child(bg)
	hud = Hud.new()
	root.add_child(hud)

func _process(_d: float) -> bool:
	_frames += 1
	if _frames == 2:
		var held := str(_args.get("weapon", "WEAPON_PISTOL"))
		var entries: Array = [{"name": WeaponData.UNARMED, "selected": held == WeaponData.UNARMED, "ammo": -1, "clip": -1}]
		var seen := {}
		for n in WeaponData.firearms():
			var info := WeaponData.get_info(n)
			var seg := WeaponData.wheel_index(n)
			var first := not seen.has(seg)
			seen[seg] = true
			entries.append({"name": n, "ammo": int(info.get("ammo_max", 0)), "clip": WeaponData.clip_size(info),
				"clip_size": WeaponData.clip_size(info), "selected": n == held or (first and WeaponData.wheel_index(held) != seg),
				"equipped": n == held})
		hud.set_wheel(entries)
		if not _args.has("no-wheel"):
			var seg := int(_args.get("segment", str(WeaponData.wheel_index(held))))
			hud.open_wheel(seg)
			for i in int(_args.get("page", "0")):
				hud.page(1)
		hud.set_stats(WeaponData.get_info(held))
		hud.set_weapon(held)
		var am: PackedStringArray = str(_args.get("ammo", "120,9,12")).split(",")
		hud.set_ammo(int(am[0]), int(am[1]), int(am[2]))
	if _frames < int(_args.get("frames", "40")):
		return false
	var img := root.get_texture().get_image()
	var out: String = _args.get("out", "captures/combat_hud/wheel.png")
	var path := out if out.contains(":") else ProjectSettings.globalize_path("res://" + out)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	img.save_png(path)
	print("weapon_hud_shot: ext=", hud.player.external_log.slice(0, 16))
	print("weapon_hud_shot: ", path, " hash=", hud.current_hash, " errors=", hud.player.vm.errors.slice(0, 12),
		" missing=", hud.player.missing_textures.keys().slice(0, 10))
	quit(0)
	return true
