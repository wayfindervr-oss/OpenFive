class_name GfxPauseMap
extends Node2D
## Story-mode pause menu, MAP tab, on a 1280 x 720 virtual screen (the pause
## movies' authoring resolution; pausemenu.xml / frontend.xml give the
## placements as screen fractions):
##  * pause_menu_header.gfx at PAUSE_MENU_HEADER (0.162, 0.078) + (0.6782, 0.145),
##    tabs from MENU_UNIQUE_ID_HEADER, MAP highlighted;
##  * the map full screen (frontend.xml "pausemap" (0, 0) + (1, 1)) - the map movie's
##    sea colour and the game's vector map, centred on the player, with the player
##    arrow from minimap.gfx - darkened outside "pausemap_mask" (0.1615, 0.222) +
##    (0.679, 0.598) by HUD_COLOUR_PAUSEMAP_TINT (0, 0, 0, 215) from hudcolor.dat.
## The game assembles this page natively (CPauseMenu + CMiniMap); the zoom and the
## legend column (pause_menu_pages_map.gfx) are not reproduced yet.

const SCREEN := Vector2(1280, 720)
const HEADER_POS := Vector2(0.162, 0.078)
const HEADER_SIZE := Vector2(0.6782, 0.145)
const MAP_MASK_POS := Vector2(0.1615, 0.222)
const MAP_MASK_SIZE := Vector2(0.679, 0.598)
const SEA := Color8(56, 74, 80)   # minimap_main_map.gfx sea shape colour

var world_pos := Vector2.ZERO
var player_heading := 0.0
## Calibrated on ui_ctx_pause_legion (1760 x 990): 0.195 screen px per metre, i.e. 3036 m
## across the mask's height, with the player 100 m north of the mask centre (the map opens
## centred 100 m south of the player): road-mask correlation, peak at 0.195 / (0, -100) m.
var metres_visible := 3036.0
var centre_offset_m := Vector2(0.0, -100.0)
var header: GfxPlayer
var blips: GfxPlayer
var buttons: GfxPlayer
## PC mouse pointer (mouse_pointer.gfx "mousePointer", frame 1 = arrow, origin = hotspot) at the
## mouse position in 1280 x 720 screen units; null hides it (pad / VR). Default: where the
## pointer sat in ui_ctx_pause_legion (tip at 881, 479 of 1760 x 990) - input state, not layout.
var cursor_pos: Variant = Vector2(881.0, 479.0) / 1.375
var cursor: GfxPlayer
## the header picture is a live render of this ped (GfxPedHeadshot) when it is exported
## (gamedata/chars or gamedata/peds); otherwise the CHAR_* contact picture stands in
var headshot_ped := ""
var headshot: GfxPedHeadshot
## Instructional buttons: pausemenu.xml DefaultButtonList for the MAP tab (HUD_INPUT1C bumpers,
## IB_SOCIALCLUB_UI, IB_HIDEMENU, IB_BACK, IB_SELECT), slot 0 drawn rightmost, with the
## keyboard glyphs the PC build maps those inputs to (b_<n> = button_<n> of font_lib_efigs_pc,
## t_<k> = key text in a box). [slot, [glyphs...], label]
var button_slots: Array = [
	[0, ["b_1003"], "IB_SELECT"],
	[1, ["t_Esc"], "IB_BACK"],
	[2, ["b_1002"], "IB_HIDEMENU"],
	[3, ["b_1012"], "IB_SOCIALCLUB_UI"],
	[4, ["t_E", "t_Q"], "HUD_INPUT1C"],
]
var _clip: Control
var _map_node: Node2D
## the tab bar's arrows (left, right) and their alpha when the next press does not scroll the bar
## (frontend.xml PauseMenu/Arrows: shownAlpha 255, hiddenAlpha 50; round 4's 0.3 was measured over the
## backdrop and read as too opaque and flat by the critic)
var _arrows: Array = []
const ARROW_DIM := 50.0 / 255.0
var _renderer := GfxRenderer.new()
var _map := GfxMapData.get_map()
var _dirty := true
var tabs: PackedStringArray = ["PM_SCR_MAP", "PM_SCR_BRF", "PM_SCR_STA", "PM_SCR_SET", "PM_SCR_GAM",
	"PM_SCR_MIS", "PM_SCR_FRI", "PM_SCR_GAL", "CMRC_GOTOSTORE", "PM_SCR_RPL"]
## the header's title: the menu version's MenuHeader (pause menu PM_PAUSE_HDR, the save menu PM_SG_PAUSE "Save Game")
var title_label := "PM_PAUSE_HDR"
var heading_details: PackedStringArray = ["MICHAEL", "MONDAY 12:45", "$350"]
var char_txd := "CHAR_MICHAEL"
## the character's HUD colour (HUD_COLOUR_MICHAEL / _FRANKLIN / _TREVOR): the bar over the
## selected tab (ui_ctx_pause_legion: Trevor's orange)
var char_colour := "HUD_COLOUR_MICHAEL"
## inside pausemap_mask the game darkens what is behind by 14.6 % (measured on
## ui_ctx_pause_legion: 0.853 / 0.852 / 0.855 per channel across the mask edge)
const MASK_SHADE := Color(0, 0, 0, 0.146)
## sea bands (z -12) are not drawn on the pause map: the blurred world shows through
const PAUSE_MIN_Z := -1.0
## Darken the map outside pausemap_mask with HUD_COLOUR_PAUSEMAP_TINT. Off: round-1 critics
## (from memory) read the boxed look as wrong; the +ui:pause reference row decides.
var tint_outside_mask := false  # unused: the mask clips the map (ui_ctx_pause_legion)

## Fog of war: story mode reveals the pause map only where the player has been (save state).
## `fow` is a world-aligned L8 mask (FOW_RECT at FOW_M_PER_PX); 255 = revealed. null = all shown.
## pause-map blip size: a 16-unit blip cell is ~24 px wide at 1760 x 990 (clothes-store
## blip measured on ui_ctx_pause_legion), i.e. 1.2 x authored size on the 1280 x 720 screen
const BLIP_SCALE := 1.2
## the player arrow is 16 px tall there (radar_centre authored ~16 units): 0.9 x
const ARROW_SCALE := 0.9
const FOW_RECT := Rect2(-4500, -4500, 9000, 13500)
const FOW_M_PER_PX := 8.0
var fow: Image = null
var _fow_tex: ImageTexture
var _group: CanvasGroup
const FOW_SHADER := """
shader_type canvas_item;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear;
uniform sampler2D fow_tex : filter_linear;
uniform vec2 vp_size;
uniform vec3 row_x;   // screen px -> fow uv
uniform vec3 row_y;
void fragment() {
	vec4 c = textureLod(screen_tex, SCREEN_UV, 0.0);
	vec2 p = SCREEN_UV * vp_size;
	vec2 uv = vec2(dot(row_x, vec3(p, 1.0)), dot(row_y, vec3(p, 1.0)));
	float a = texture(fow_tex, uv).r;
	if (c.a > 0.0001) c.rgb /= c.a;
	COLOR = vec4(c.rgb, c.a * a);
}
"""

## Marks a disc of the world as explored (feathered edge), as the game does around the player.
func reveal(pos: Vector2, radius_m: float, feather_m := 120.0) -> void:
	if fow == null:
		fow = Image.create(int(FOW_RECT.size.x / FOW_M_PER_PX), int(FOW_RECT.size.y / FOW_M_PER_PX), false, Image.FORMAT_L8)
		fow.fill(Color(0, 0, 0))
	var c := (pos - FOW_RECT.position) / FOW_M_PER_PX
	c.y = fow.get_height() - c.y
	var r := (radius_m + feather_m) / FOW_M_PER_PX
	for y in range(maxi(0, int(c.y - r)), mini(fow.get_height(), int(c.y + r) + 1)):
		for x in range(maxi(0, int(c.x - r)), mini(fow.get_width(), int(c.x + r) + 1)):
			var d := Vector2(x, y).distance_to(c) * FOW_M_PER_PX
			var v := clampf(1.0 - (d - radius_m) / feather_m, 0.0, 1.0)
			if v > fow.get_pixel(x, y).r:
				fow.set_pixel(x, y, Color(v, v, v))
	_fow_tex = null
	_dirty = true

## Blips over the map (minimap.gfx symbols by linkage, e.g. "radar_clothes_store"): the
## step-9 script interpreter supplies them (ADD_BLIP_FOR_COORD + SET_BLIP_SPRITE).
var blip_list: Array = []    # [linkage, world pos, hud colour name or ""]
## Replaces every blip (the script bridge's current blip set).
func set_blips(list: Array) -> void:
	blip_list = list.duplicate()
	_dirty = true

func add_blip(linkage: String, pos: Vector2, colour := "") -> void:
	blip_list.append([linkage, pos, colour])
	_dirty = true

## Story character shown in the header: "michael" / "franklin" / "trevor".
func set_character(who: String, line2: String, line3: String) -> void:
	heading_details = [who.to_upper(), line2, line3]
	char_txd = "CHAR_" + who.to_upper()
	char_colour = "HUD_COLOUR_" + who.to_upper()
	headshot_ped = {"michael": "player_zero", "franklin": "player_one", "trevor": "player_two"}.get(who.to_lower(), "")

func _ready() -> void:
	_clip = Control.new()
	_clip.clip_contents = true
	_clip.position = MAP_MASK_POS * SCREEN
	_clip.size = MAP_MASK_SIZE * SCREEN
	_clip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_clip)
	var shade := ColorRect.new()
	shade.color = MASK_SHADE
	shade.size = _clip.size
	shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_clip.add_child(shade)
	_group = CanvasGroup.new()
	var mat := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = FOW_SHADER
	mat.shader = sh
	_group.material = mat
	_group.use_parent_material = false
	_clip.add_child(_group)
	_map_node = Node2D.new()
	_group.add_child(_map_node)
	_renderer.attach(_map_node)
	_renderer.view_rect = Rect2(Vector2.ZERO, _clip.size)
	# the player arrow (minimap.gfx radar_centre), drawn over the map
	blips = GfxPlayer.new()
	blips.clip_to_stage = false
	_clip.add_child(blips)
	if blips.load_movie("minimap"):
		var root := blips.root_clip()
		var arrow := root.attach_movie("radar_centre", "player", root.next_highest_depth(), null)
		if arrow != null:
			var ppm0 := MAP_MASK_SIZE.y * SCREEN.y / metres_visible
			arrow.matrix = Transform2D(deg_to_rad(-player_heading), Vector2(ARROW_SCALE, ARROW_SCALE), 0.0,
				MAP_MASK_SIZE * SCREEN * 0.5 + Vector2(-centre_offset_m.x, centre_offset_m.y) * ppm0)
			# on the pause map the player arrow carries the character's colour (Trevor orange
			# in ui_ctx_pause_legion)
			var cc := GfxGameServices.hud_colour(char_colour)
			arrow.cxform = GfxCxform.from_array([cc.r, cc.g, cc.b, 1.0, 0, 0, 0, 0])
	buttons = GfxPlayer.new()
	add_child(buttons)
	if buttons.load_movie("pause_menu_instructional_buttons"):
		buttons.scale = SCREEN / buttons.stage_size()
		set_buttons(button_slots)
	# The tab bar's scroll arrows: the header only reports SET_HEADER_ARROW_VISIBLE(scrollable,
	# left, right) and the game draws pausemenu_gfx arrow_left itself (mirrored on the right),
	# beside the bar. Measured on ui_ctx_pause_legion / ui_pause_tabs_*: glyph centres (270, 182.5)
	# and (1491.2, 182.5) of 1760 x 990, 18.3 px tall; an arrow is drawn full white when the next
	# LB / RB scrolls the bar (the header's flags: the highlighted tab is the first / last one shown)
	# and at ARROW_DIM alpha otherwise (MAP: left bright; ONLINE: right bright; between: both dim).
	var atex := GfxLibrary.texture("pausemenu_gfx", "arrow_left")
	if atex != null:
		# the glyph's centre sits 11.5 texels right of the 64 x 64 texture's centre
		for a in [[Vector2(266.5, 183.0), 1.0], [Vector2(1494.7, 183.0), -1.0]]:
			var tr := Sprite2D.new()
			tr.texture = atex
			tr.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
			tr.position = (a[0] as Vector2) * SCREEN.x / 1760.0
			var k := (18.3 / 59.0) * 64.0 * SCREEN.x / 1760.0 / float(atex.get_width())
			tr.scale = Vector2(k * float(a[1]), k)
			tr.modulate.a = ARROW_DIM
			add_child(tr)
			_arrows.append(tr)
	if not headshot_ped.is_empty() and GfxPedHeadshot.available(headshot_ped):
		headshot = GfxPedHeadshot.new()
		headshot.ped_name = headshot_ped
		add_child(headshot)
		headshot.register(char_txd)
	header = GfxPlayer.new()
	header.external_handler = _on_header_external
	add_child(header)
	header.position = HEADER_POS * SCREEN
	if header.load_movie("pause_menu_header"):
		var hs := header.stage_size()
		header.scale = HEADER_SIZE * SCREEN / hs
		_build_header()
	if cursor_pos != null:
		cursor = GfxPlayer.new()
		cursor.clip_to_stage = false
		add_child(cursor)
		if cursor.load_movie("mouse_pointer"):
			var root := cursor.root_clip()
			var ptr := root.attach_movie("mousePointer", "pointer", root.next_highest_depth(), null)
			if ptr != null:
				ptr.goto_frame(1, false)
				ptr.matrix = Transform2D(0.0, cursor_pos)

func _on_header_external(name: String, args: Array) -> Variant:
	if name == "SET_HEADER_ARROW_VISIBLE":
		# (type, scrollable, left at the edge, right at the edge)
		for i in mini(_arrows.size(), 2):
			var on := args.size() > 2 + i and Avm1.to_bool(args[2 + i])
			(_arrows[i] as Sprite2D).modulate.a = 1.0 if on else ARROW_DIM
		return null
	return header.services.handle(name, args)

## Instructional buttons: [slot, [glyphs...], text label (or text already resolved), clickable?].
## The PC menu runs the movie with mouse buttons on (TOGGLE_MOUSE_BUTTONS): each slot then ends
## with (clickable, input id) and a clickable prompt gets the movie's invisible 2-unit hit /
## rollover margins, which is what spaces the prompts on the references (ui_pause_tabs_02: 25 px
## after "Caps", "Tab", "Esc", 20 px after the bumpers' "Browse Q E", which is not clickable).
## The input id only comes back with a mouse click; ours are the slot numbers.
## Stability round 14: the same prompts are not drawn again (each draw is ~20 ms of the movie's ActionScript on the
## desktop; a tab change asked for the unchanged MAP prompts twice: the 10-21 headset's 300-900 ms menu frames).
var _shown_slots: Variant = null

func set_buttons(slots: Array) -> void:
	if buttons == null or buttons.movie_def == null:
		return
	if _shown_slots is Array and _shown_slots == slots:
		return
	_shown_slots = slots.duplicate(true)
	buttons.call_method("TOGGLE_MOUSE_BUTTONS", [true])
	buttons.call_method("SET_DATA_SLOT_EMPTY", [])
	for b in slots:
		var args: Array = [float(b[0])]
		# glyphs: "b_<n>" / "t_<key>" keyboard caps, or the pad icon numbers (VR) as AS numbers
		args.append_array((b[1] as Array).map(func(x: Variant) -> Variant: return float(x) if x is int else x))
		var t := GfxText.raw(b[2])
		args.append(GfxText.to_scaleform(t) if not t.is_empty() else str(b[2]))
		var clickable: bool = b[3] if b.size() > 3 else str(b[2]) != "HUD_INPUT1C"
		args.append(clickable)
		args.append(float(b[0]) if clickable else -1.0)
		buttons.call_method("SET_DATA_SLOT", args)
	buttons.call_method("DRAW_INSTRUCTIONAL_BUTTONS", [0.0])

## The map itself (MAP tab) or not (the other tabs show the content movie there).
func show_map(on: bool) -> void:
	map_visible = on
	if _clip != null:
		_clip.visible = on
	if cursor != null:
		cursor.visible = on

var map_visible := true

## Highlights header tab i (the game's HIGHLIGHT_MENU) and keeps the character colour strip.
func set_tab(i: int) -> void:
	if header != null and header.movie_def != null:
		header.call_method("HIGHLIGHT_MENU", [float(i)])

func _build_header() -> void:
	header.call_method("SET_HEADER_TITLE", [GfxText.raw(title_label), false, "", false])
	header.call_method("SET_HEADING_DETAILS", [heading_details[0], heading_details[1], heading_details[2], true])
	var ids: Array = []
	for i in tabs.size():
		ids.append(float(i))
	header.call_method("BUILD_MENU", ids)
	for i in tabs.size():
		header.call_method("SET_MENU_HEADER_TEXT_BY_INDEX", [float(i), GfxText.raw(tabs[i]), 1.0])
	header.call_method("HIGHLIGHT_MENU", [0.0])
	header.call_method("SHOW_HEADING_DETAILS", [true])
	header.call_method("SHOW_MENU", [true])
	header.services.streamed[char_txd.to_lower()] = true   # the pause menu streams the headshot
	header.call_method("SET_CHAR_IMG", [char_txd, char_txd, true])
	var names: Array = GfxGameServices.hud_colours()["names"]
	# SET_ALL_HIGHLIGHTS(hOn, colour) would paint every tab background in the colour
	# (bespokeColour); in story mode only the selected tab's top strip (tabMC) carries
	# the character colour, which is the per-item SET_MENU_ITEM_COLOUR.
	var col := float(names.find(char_colour))
	for i in tabs.size():
		header.call_method("SET_MENU_ITEM_COLOUR", [float(i), col])

## The menu this map is in is open (GameUi.show_pause). Closed, a changed map only stays marked and is drawn when the menu
## opens: every blip that moved drew the whole map again behind the closed menu (12-24, headset: 45 ms a frame through
## the re_chasethieves event, 50 -> 14 fps; twice a second in re_atmrobbery). QC_OLD_PAUSE_MAP_CLOSED=1: before.
static var OLD_CLOSED := OS.get_environment("QC_OLD_PAUSE_MAP_CLOSED") == "1"
var shown := true

func _process(_d: float) -> void:
	if _dirty and (shown or OLD_CLOSED):
		_dirty = false
		_render_map()

func _render_map() -> void:
	var size := _clip.size
	var ppm := size.y / metres_visible
	# world (x, y up) -> mask pixels, the player at the centre of the mask
	var centre := world_pos + centre_offset_m
	var w2v := Transform2D(Vector2(ppm, 0), Vector2(0, -ppm), size * 0.5 - Vector2(centre.x * ppm, -centre.y * ppm))
	_renderer.render_custom(func(r: GfxRenderer) -> void:
		_map.draw(r, w2v, Rect2(Vector2.ZERO, size), 1.0, PAUSE_MIN_Z))
	_update_fow(w2v)
	_place_blips(w2v)

func _update_fow(w2v: Transform2D) -> void:
	var mat := _group.material as ShaderMaterial
	if fow == null:
		_group.material = null
		return
	if _fow_tex == null:
		_fow_tex = ImageTexture.create_from_image(fow)
	# screen px -> clip-local px -> world -> fow uv
	var vp := get_viewport()
	var s2l := (_clip.get_global_transform_with_canvas()).affine_inverse()
	var l2w := w2v.affine_inverse()
	var fw := float(fow.get_width())
	var fh := float(fow.get_height())
	var w2uv := Transform2D(Vector2(1.0 / FOW_RECT.size.x, 0), Vector2(0, -1.0 / FOW_RECT.size.y),
		Vector2(-FOW_RECT.position.x / FOW_RECT.size.x, 1.0 + FOW_RECT.position.y / FOW_RECT.size.y))
	var t := w2uv * l2w * s2l
	mat.set_shader_parameter("fow_tex", _fow_tex)
	mat.set_shader_parameter("vp_size", vp.get_visible_rect().size)
	mat.set_shader_parameter("row_x", Vector3(t.x.x, t.y.x, t.origin.x))
	mat.set_shader_parameter("row_y", Vector3(t.x.y, t.y.y, t.origin.y))
	var _unused := fw + fh

var _blip_nodes: Array = []
func _place_blips(w2v: Transform2D) -> void:
	if blips == null or blips.root_clip() == null:
		return
	var root := blips.root_clip()
	for b in _blip_nodes:
		(b as GfxSprite).remove_clip()
	_blip_nodes.clear()
	for b in blip_list:
		var s := root.attach_movie(b[0], "b%d" % _blip_nodes.size(), root.next_highest_depth(), null)
		if s == null:
			continue
		s.matrix = Transform2D(0.0, Vector2(BLIP_SCALE, BLIP_SCALE), 0.0, w2v * (b[1] as Vector2))
		if (b[2] as String) != "":
			var c := GfxGameServices.hud_colour(b[2])
			s.cxform = GfxCxform.from_array([c.r, c.g, c.b, 1.0, 0, 0, 0, 0])
		_blip_nodes.append(s)
	blips.dirty = true

static func _quad(rc: Rect2) -> PackedVector2Array:
	return PackedVector2Array([rc.position, Vector2(rc.end.x, rc.position.y), rc.end, rc.position, rc.end, Vector2(rc.position.x, rc.end.y)])

static func _cols(c: Color) -> PackedColorArray:
	return PackedColorArray([c, c, c, c, c, c])
