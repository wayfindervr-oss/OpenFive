extends SceneTree
## Renders the game's radio wheel (GtaRadioWheel: hud.gfx HUD_RADIO_STATIONS_WHEEL) to PNG.
## Needs a real renderer (window parked off-screen):
##   Godot --path . --position -30000,-30000 --resolution 720x720 --script res://scripts/audio/tools/radio_wheel_shot.gd -- \
##       --mode=select|quick --index=3 --out=captures/audio_r5/radio_wheel.png
##   Self Radio: -- --user-music=<dir with >= 3 MP3s> --index=-1 --playing (its entry, the first track's tags)

const Wheel := preload("res://scripts/audio/radio_wheel.gd")
const Audio := preload("res://scripts/audio/gta_audio.gd")
var wheel: Wheel
var _frames := 0
var _args := {}

func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		_args[kv[0]] = kv[1] if kv.size() > 1 else "1"
	root.size = Vector2i(720, 720)
	var bg := ColorRect.new()
	bg.color = Color(0.18, 0.2, 0.22)
	bg.size = Vector2(720, 720)
	root.add_child(bg)
	wheel = Wheel.new()
	root.add_child(wheel)

func _process(_d: float) -> bool:
	_frames += 1
	if _frames == 2:
		if _args.has("user-music"):   # Self Radio on the wheel: scan that folder first (--index=-1: its entry)
			Audio.UserMusic.CACHE_OVERRIDE = "user://radio_wheel_shot_library.json"
			Audio.UserMusic.get_library().scan_now(false)
		var names := Audio.wheel_station_names()
		wheel.set_stations(names)
		var i := int(_args.get("index", "3"))
		if i < 0:
			i = names.size() + i
		if _args.get("mode", "select") == "quick":
			wheel.quick(i)
		else:
			wheel.select(i)
		if _args.has("text_id"):   # now playing: the game's trackid text (e.g. 1088: Simple Minds)
			var id := int(_args["text_id"])
			wheel.set_playing(GfxText.raw("%dA" % id, ["trackid"]), GfxText.raw("%dS" % id, ["trackid"]))
		if _args.has("user-music") and _args.has("playing"):
			var lib := Audio.UserMusic.get_library()
			if not lib.tracks.is_empty():
				var np: Array = Audio.UserMusic.display(lib.tracks[0])
				wheel.set_playing(str(np[0]), str(np[1]))
	if _frames < 12:
		return false
	var img := root.get_texture().get_image()
	var out: String = _args.get("out", "captures/audio_r5/radio_wheel.png")
	var path := out if out.contains(":") else ProjectSettings.globalize_path("res://" + out)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	img.save_png(path)
	print("radio_wheel_shot: ext=", wheel.player.external_log.slice(0, 12))
	print("radio_wheel_shot: ", path, " errors=", wheel.player.vm.errors.slice(0, 10), " missing=",
		wheel.player.missing_textures.keys().slice(0, 10))
	quit(0)
	return true
