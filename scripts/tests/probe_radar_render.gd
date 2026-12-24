extends SceneTree
## Frontload round probe: what the radar's map render costs (the headset's Player/HudRadar subtree, 7.8 ms a frame;
## desktop gfx.render.minimap_main_map 3.3 ms). Builds the radar as the HUD does, moves it along a street at walking
## speed and times its parts over N frames. Skips without gamedata/ui.
## Run: Godot --headless --path . --script res://scripts/tests/probe_radar_render.gd

const N := 300

var _radar: GfxRadar
var _f := 0
var _t := {"render": 0, "map": 0, "verts": 0}
var _map_us := 0

func _init() -> void:
	if not GfxLibrary.has_movie("minimap_main_map"):
		print("[probe_radar] skip: no gamedata/ui")
		quit(0)
		return
	var vp := SubViewport.new()
	vp.size = Vector2i(764, 544)
	root.add_child(vp)
	_radar = GfxRadar.new()
	_radar.scale = Vector2(4, 4)
	vp.add_child(_radar)
	_wrap.call_deferred()

func _wrap() -> void:
	var layer: Variant = _radar.main.get_value_path("mapContainer.map.main_map.map_layer")
	var ls: GfxSprite = (layer as AsObject).display()
	var orig: Callable = ls.custom_draw
	ls.custom_draw = func(rr: GfxRenderer, w: Transform2D, cx: GfxCxform) -> void:
		var a := Time.get_ticks_usec()
		orig.call(rr, w, cx)
		_map_us += Time.get_ticks_usec() - a

func _process(_d: float) -> bool:
	_f += 1
	if _radar == null:
		return true
	_radar.world_pos = Vector2(195.0 + _f * 0.03, -934.0 + _f * 0.01)
	_radar.heading = _f * 0.2
	_radar._process(0.014)
	var r := _radar.main.renderer
	var t0 := Time.get_ticks_usec()
	_map_us = 0
	r.render(_radar.main)
	var t1 := Time.get_ticks_usec()
	_t["verts"] += int(r.stats.get("tris", 0)) * 3
	if _f > 20:
		_t["render"] += t1 - t0
		_t["map"] += _map_us
	if _f == 100 or _f == 140 or _f == 180 or _f == 220:
		var k: String = ["nomask", "nocpuclip", "nomap", "nofg"][(_f - 100) / 40]
		var tt := Time.get_ticks_usec()
		if k == "nomask":
			GfxRenderer.masks_enabled = false
		elif k == "nocpuclip":
			GfxRenderer.masks_enabled = true
			GfxRenderer.cpu_clip = false
		elif k == "nomap":
			GfxRenderer.cpu_clip = true
			_radar.show_map = false
		for i in 20:
			r.render(_radar.main)
		print("[probe_radar] %s: %.2f ms" % [k, (Time.get_ticks_usec() - tt) / 20000.0])
		_radar.show_map = true
	if _f >= N + 20:
		print("[probe_radar] %d frames: movie render %.2f ms, map alone %.2f ms, %d vertices a frame (all), %d render items" % [N,
			_t["render"] / 1000.0 / N, _t["map"] / 1000.0 / N, _t["verts"] / (N + 20), r.stats.get("items", 0)])
		quit(0)
	return false
