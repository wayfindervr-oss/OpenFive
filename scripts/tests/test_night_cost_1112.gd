extends SceneTree
## Headless check (synthetic, no game data), night frame cost (11-12): quest_lights' black anchor lights reach
## ANCHOR_NEAR m by default (QC_OLD_ANCHOR_REACH=1: ANCHOR_RANGE, 3 km; a QC_TUNE ANCHOR_REACH still wins), stay black
## (nothing added to the image), and the light sprites' material clips the points that draw nothing (cull_dim on;
## QC_OLD_SPRITE_CULL=1: off). The shader's bound itself is checked here on the CPU against the fragment's formula.
## Run: Godot --headless --path . --script res://scripts/tests/test_night_cost_1112.gd

const QL := preload("res://scripts/world/quest_lights.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

## the sprite fragment's output for one pixel (quest_light_sprite fragment(), distant-light or corona branch), the
## textures replaced by their value t in 0..1
static func frag(rgb: Vector3, a: float, corona: bool, t: float, ha: float, hh_shape: float, white: float) -> float:
	var c := Vector3.ZERO
	if corona:
		var k := minf(a * 0.05, 6.0)
		var mx := maxf(rgb.x, maxf(rgb.y, rgb.z))
		var cc := rgb.lerp(Vector3(mx, mx, mx), clampf(t * k * white, 0.0, 1.0))
		c = cc * t * k
	else:
		var k := minf(a * 0.05, 4.0)
		c = rgb * t * t * k
	var hh := ha * hh_shape
	var hn := rgb / maxf(maxf(rgb.x, maxf(rgb.y, rgb.z)), 1e-3)
	c += hn.lerp(Vector3.ONE, clampf(hh * white * 0.5, 0.0, 1.0)) * hh
	return maxf(c.x, maxf(c.y, c.z))

## the vertex stage's bound (quest_light_sprite, the end of vertex())
static func peak(rgb: Vector3, a: float, corona: bool, core: float, ha: float) -> float:
	var kmax := minf(a * 0.05, 6.0) if corona else minf(a * 0.05, 4.0)
	return (maxf(rgb.x, maxf(rgb.y, rgb.z)) * kmax if core > 0.0 else 0.0) + maxf(ha, 0.0)

func _initialize() -> void:
	await process_frame
	var ql = QL.new()   # not in the tree: no _ready (no lights.bin)
	check(ql._anchor_reach() == QL.ANCHOR_NEAR and QL.ANCHOR_NEAR < QL.ANCHOR_RANGE, "anchors reach %.0f m by default (was %.0f)" % [ql._anchor_reach(), QL.ANCHOR_RANGE])
	ql.ANCHOR_REACH = 500.0
	check(ql._anchor_reach() == 500.0, "a QC_TUNE ANCHOR_REACH wins")
	ql.ANCHOR_REACH = 0.0
	QL.OLD_ANCHOR_REACH = true
	check(ql._anchor_reach() == QL.ANCHOR_RANGE, "QC_OLD_ANCHOR_REACH=1: 3 km as before")
	QL.OLD_ANCHOR_REACH = false
	ql._build_anchors()
	var anchors: Array = ql.get("_anchors")
	var ok := anchors.size() == 2
	for l in anchors:
		var r: float = (l as OmniLight3D).omni_range if l is OmniLight3D else (l as SpotLight3D).spot_range
		ok = ok and is_equal_approx(r, QL.ANCHOR_NEAR) and (l as Light3D).light_color == Color.BLACK and (l as Light3D).light_specular == 0.0
	check(ok, "two black anchors at the near reach")
	ql._build_sprites()
	var sm: ShaderMaterial = ql.get("_sprite_mat")
	check(sm != null and sm.get_shader_parameter("cull_dim") == true, "sprite material: cull_dim on")
	# the bound: over random lights and pixels, a point the vertex stage clips never has a pixel at or over 0.002
	var rng := RandomNumberGenerator.new()
	rng.seed = 1112
	var clipped := 0
	var bad := 0
	for i in 20000:
		var rgb := Vector3(rng.randf(), rng.randf(), rng.randf()) * pow(10.0, rng.randf_range(-4.0, 0.0))
		var a := pow(10.0, rng.randf_range(-4.0, 2.0))
		var corona := rng.randf() < 0.5
		var core := 0.0 if rng.randf() < 0.2 else 5.0
		var ha := 0.0 if rng.randf() < 0.5 else pow(10.0, rng.randf_range(-5.0, -1.0))
		if peak(rgb, a, corona, core, ha) >= 0.002:
			continue
		clipped += 1
		for j in 8:
			var t := rng.randf() if core > 0.0 else 0.0
			if frag(rgb, a, corona, t, ha, rng.randf(), 0.5) >= 0.002:
				bad += 1
	check(clipped > 1000 and bad == 0, "clipped points draw nothing (%d clipped, %d pixels over the threshold)" % [clipped, bad])
	ql.free()
	print("DONE fails=%d" % fails)
	quit(1 if fails > 0 else 0)
