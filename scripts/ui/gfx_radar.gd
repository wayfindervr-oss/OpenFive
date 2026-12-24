class_name GfxRadar
extends Node2D
## The radar (minimap) assembled from the game's two movies the way the game's
## code drives them: minimap_main_map.gfx (map container, sea, mask) with the
## vector map drawn in its map layer, and minimap.gfx on top (health / armour /
## ability bars, blips). The game's minimap code is native, not ActionScript, so
## this assembly is ours: symbols are attached and registered through the
## movies' own methods; positions follow the movies' authored layout (map mask
## 6..185 x 8..123, bars at y 126 of the 191 x 136 stage).
## Calibration still open (needs the "+ui:hud" reference rows): map units per
## metre and the on-foot zoom; see FORMATS.md "UI".

## Map-space units per world metre inside the map layer (the raster pages' scale:
## 1 page pixel = 1 map unit, 0.1133 px per metre, see converter/gta5/gfx_map.py).
const MAP_UNITS_PER_M := 0.11327
## Radar mask rectangle in the 191 x 136 stage (mapMaskSquare as authored).
const MASK := Rect2(6.0, 8.0, 179.0, 115.0)

var world_pos := Vector2.ZERO        # GTA world x, y (metres)
var heading := 0.0                   # degrees, GTA convention (0 = north, counter-clockwise)
## Calibrated on the ui_ctx_hud_legion reference (on foot, Legion Square, 1760 x 990):
## 1.15 screen px per metre with the mask 248 px wide = 0.830 stage units per metre,
## i.e. 138.5 m across the mask's 115-unit height; the player sits at 50 % / 78 % of
## the mask; the map layer is drawn at 45 % opacity over the world (road / block
## contrast 0.45 of the vector colours'). No perspective tilt on foot.
var metres_visible := 138.5
var anchor := Vector2(0.5, 0.78)
var map_alpha := 0.45
## blip size on the radar: radar_centre is ~16 stage units tall as authored, ~9 in the game
const BLIP_SCALE := 0.56
## false: only the minimap movie (bars, frame) - the flat ui_minimap_bars reference row
var show_map := true
## The bars (percent): setting one redraws the bars through the movie's own SET_PLAYER_HEALTH / SET_PLAYER_ARMOUR /
## SET_ABILITY_BAR on the next frame. (Until the 10-20 playtest PlayerHealth set these fields and nothing called the
## movie: the bars never moved; the bridge then saw no change to push.)
var health := 100.0:
	set(v):
		if v != health:
			health = v
			_bars_dirty = true
var armour := 0.0:
	set(v):
		if v != armour:
			armour = v
			_bars_dirty = true
var ability := 100.0:
	set(v):
		if v != ability:
			ability = v
			_bars_dirty = true
## The breath under water (percent; PlayerSwim): the movie's own SET_AIR_BAR(newAirValue) while >= 0, HIDE_AIR_BAR
## when it goes back to < 0 (water round 10-27; the movie draws it in its AIR_BAR_MC)
var air := -1.0:
	set(v):
		if v != air:
			air = v
			_air_dirty = true
var _bars_dirty := false
var _air_dirty := false
var main: GfxPlayer
var fg: GfxPlayer
var map_clip: GfxSprite
var blip_container: GfxSprite
var player_blip: GfxSprite
var north_blip: GfxSprite
var player_heading := 0.0            # degrees, the ped's heading (the arrow turns by player - camera)
var _map := GfxMapData.get_map()

## the radar's group (PlayerHealth finds it there)
const GROUP := &"qc_radar"

func _ready() -> void:
	add_to_group(GROUP)
	main = GfxPlayer.new()
	main.name = "MainMap"
	add_child(main)
	main.load_movie("minimap_main_map")
	main.visible = show_map
	main.renderer.view_rect = Rect2(Vector2.ZERO, main.stage_size())
	fg = GfxPlayer.new()
	fg.name = "Minimap"
	add_child(fg)
	fg.load_movie("minimap")
	_assemble()

func _attach(p: GfxPlayer, linkage: String, nm: String) -> GfxSprite:
	var root := p.root_clip()
	return root.attach_movie(linkage, nm, root.next_highest_depth(), null)

func _assemble() -> void:
	var vm := main.vm
	var container := _attach(main, "mapContainer", "mapContainer")
	var mask := _attach(main, "mapMaskSquare", "mapMask")
	if container != null and mask != null:
		vm.call_method_on(container.as_object(), "setMask", [mask.as_object()])

		# the movie's sea rectangle is not shown on the radar (ui_ctx_hud_legion): water
		# comes from the vector map's own sea layer
		var sea: Variant = container.as_object().get_member(vm, "sea")
		if sea is AsObject:
			(sea as AsObject).display().visible = false
		var m: Variant = container.as_object().get_member(vm, "map")
		if m is AsObject:
			map_clip = (m as AsObject).display()
		var layer: Variant = main.get_value_path("mapContainer.map.main_map.map_layer")
		if layer is AsObject:
			var ls: GfxSprite = (layer as AsObject).display()
			ls.custom_draw = _draw_map
			_layer_sprite = ls
		main.call_method("REGISTER_MAP_LAYER", [m])
	# foreground: mask the movie expects, the health container it registers, then INITIALISE
	_attach(fg, "mapMaskSquare", "mapMask")
	var hc := fg.root_clip().create_empty("healthContainer", fg.root_clip().next_highest_depth())
	fg.call_method("REGISTER_HEALTH_ARMOUR", [hc.as_object()])
	fg.call_method("INITIALISE", [])
	fg.call_method("SETUP_HEALTH_ARMOUR", [1.0])
	update_bars()
	# blips live in map space (blipLayer spans the same 1728 x 2880 units as the map's sea)
	blip_container = _attach(fg, "blipContainer", "blipContainer")
	if blip_container != null:
		var layer: Variant = blip_container.as_object().get_member(fg.vm, "blipLayer")
		if layer is AsObject:
			var bl: GfxSprite = (layer as AsObject).display()
			player_blip = bl.attach_movie("radar_centre", "player", bl.next_highest_depth(), null)
	north_blip = _attach(fg, "radar_north", "north")
	if keep_fg and blip_container != null:
		fg.place_from = blip_container

## The wanted flash (combat round 2): minimap.gfx's own FLASH_WANTED_OVERLAY / STOP_FLASHING_WANTED_OVERLAY (its
## wantedOverlaySP clip over the map: the red / blue flashing of the radar while the police chase the player; the game
## calls them from code). Wanted sets it: on while the police see a wanted player, off when hidden or cleared.
var wanted_flash := false:
	set(v):
		if v == wanted_flash:
			return
		wanted_flash = v
		if fg != null:
			fg.call_method("FLASH_WANTED_OVERLAY" if v else "STOP_FLASHING_WANTED_OVERLAY", [])
			fg.dirty = true

## Script blips (GfxScriptBridge): [linkage, GTA world x/y, HUD colour name or "", short range, scale].
## Drawn in the radar's frame at their constant size; a blip outside the radar sits on its edge in
## its direction, as the game keeps mission blips in view; short-range blips only show inside it.
var blip_list: Array = []
var _blip_sprites: Array = []
var _blips_rebuild := false

## Main-thread round (11-10): every call threw away and re-attached every blip's sprite, and the script bridge calls it
## whenever a blip moves (an entity's blip follows its entity: while one drives, every frame): the real drive's
## Player/HudRadar frames of 30-46 ms in bursts (`radar.blips` 27-38 ms each; the play log's HudRadar 16-24 ms and
## gfx.render.minimap 33 ms in the car). The sprites are made again only when the set changed (another count, or a
## blip's sprite or colour); a list with the same sprites in the same order only moves them (_place_blips reads
## blip_list every frame). The same clips at the same places; a blip's own timeline is no longer restarted by another
## blip's move. QC_OLD_BLIP_REBUILD=1: re-attached at every call, as before.
static var OLD_BLIP_REBUILD := OS.get_environment("QC_OLD_BLIP_REBUILD") == "1"
var blip_rebuilds := 0   ## (checks) times the sprites were made again
var blip_moves := 0      ## (checks) lists taken without making them again

## True when `b` needs other sprites than `a` (count, linkage or colour); positions, the short flag and the scale do not.
static func blips_differ(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return true
	for i in a.size():
		if a[i][0] != b[i][0] or a[i][2] != b[i][2]:
			return true
	return false

func set_blips(list: Array) -> void:
	var same := not OLD_BLIP_REBUILD and not _blips_rebuild and _blip_sprites.size() == blip_list.size() \
		and not blips_differ(blip_list, list)
	blip_list = list.duplicate()
	if same:
		blip_moves += 1
		return
	blip_rebuilds += 1
	_blips_rebuild = true

## Main-thread round 2 (11-10): a changed set made every blip's sprite again (radar.blips 46-53 ms on the headset at
## each change, 11-13 frames a run: a mission blip coming or going, a blip changing colour). The sprites of the blips
## that stay are kept: each entry of the new list takes the first unused sprite of its kind (sprite and colour), the
## rest of the old ones are removed, the new ones attached. Only when that leaves the draw order the list's own: the
## kept sprites in the list's order are in their depth order and every new blip comes after them in the list (new
## sprites go on top); any other change (a blip put in before a kept one, two swapped) makes them all again, as
## before. The same clips, colours and order; a kept blip's own timeline is not restarted by another blip's change.
## QC_OLD_BLIP_INCR=1: every sprite made again at every changed set, as before.
static var OLD_BLIP_INCR := OS.get_environment("QC_OLD_BLIP_INCR") == "1"
var _blip_keys: Array = []        ## per sprite: [linkage, colour]
var _blip_serial := 0
var blip_attaches := 0            ## (checks) sprites attached
var blip_full_rebuilds := 0       ## (checks) changed sets that made every sprite again

func _blip_attach(root: GfxSprite, b: Array) -> GfxSprite:
	_blip_serial += 1
	blip_attaches += 1
	var s := root.attach_movie(b[0], "sb%d" % _blip_serial, root.next_highest_depth(), null)
	if s != null and (b[2] as String) != "":
		var col := GfxGameServices.hud_colour(b[2])
		s.cxform = GfxCxform.from_array([col.r, col.g, col.b, 1.0, 0, 0, 0, 0])
	return s

## The sprites for blip_list out of the ones there are; false (nothing changed) when the draw order would not be the
## list's.
func _blips_keep(root: GfxSprite) -> bool:
	if _blip_keys.size() != _blip_sprites.size():
		return false
	var used := PackedByteArray()
	used.resize(_blip_sprites.size())
	var take := PackedInt32Array()   # per new entry: the old sprite's index, -1 a new one
	var last_depth := -1
	var seen_new := false
	var ordered := true
	for b in blip_list:
		var got := -1
		for k in _blip_sprites.size():
			if used[k] == 0 and _blip_sprites[k] != null and _blip_keys[k][0] == b[0] and _blip_keys[k][1] == b[2]:
				got = k
				break
		if got < 0:
			seen_new = true
		else:
			var d: int = (_blip_sprites[got] as GfxSprite).depth
			if seen_new or d <= last_depth:
				if OLD_BLIP_ORDER:
					return false
				ordered = false   # (play-session hitches 11-10 night: the kept sprites take the list's order below)
			last_depth = d
			used[got] = 1
		take.append(got)
	var sprites: Array = []
	var keys: Array = []
	for k in _blip_sprites.size():
		if used[k] == 0 and _blip_sprites[k] != null:
			(_blip_sprites[k] as GfxSprite).remove_clip()
	for i in blip_list.size():
		var b: Array = blip_list[i]
		sprites.append(_blip_sprites[take[i]] if take[i] >= 0 else _blip_attach(root, b))
		keys.append([b[0], b[2]])
	_blip_sprites = sprites
	_blip_keys = keys
	if not ordered:
		_blips_reorder(root, sprites)
	return true

## Play-session hitches (11-10 night): a changed set whose kept blips are no longer in the list's order (a blip put in
## before a kept one, two swapped: an entity blip coming into range ahead of the fixed ones) made every sprite again
## (the perf log's radar.blips 339 ms frame near the airport, 11-10 21:57; 46-53 ms a rebuild measured on the headset
## in round 2). The kept and the new sprites now take the depths they hold between them in the list's order (as
## MovieClip.swapDepths moves a clip): the same sprites, the draw order a rebuild would give, no timeline restarted,
## only the new blips attached. QC_OLD_BLIP_ORDER=1: such a set makes them all again, as before.
static var OLD_BLIP_ORDER := OS.get_environment("QC_OLD_BLIP_ORDER") == "1"
var blip_reorders := 0   ## (checks) changed sets put in order by depth

func _blips_reorder(root: GfxSprite, sprites: Array) -> void:
	var ds := PackedInt32Array()
	for s in sprites:
		if s != null:
			ds.append((s as GfxSprite).depth)
	ds.sort()
	for s in sprites:
		if s != null:
			root.children.erase(s)
	var k := 0
	for s in sprites:
		if s == null:
			continue
		var sp: GfxSprite = s
		sp.depth = ds[k]
		k += 1
		root.children.insert(root._find_depth(sp.depth), sp)
	root._tree_changed()
	root.mark_content()
	blip_reorders += 1

func _place_blips(m: Transform2D, c: Vector2) -> void:
	if fg == null or fg.root_clip() == null:
		return
	var root := fg.root_clip()
	if _blips_rebuild:
		_blips_rebuild = false
		if OLD_BLIP_INCR or not _blips_keep(root):
			blip_full_rebuilds += 1
			for s in _blip_sprites:
				if s != null:
					(s as GfxSprite).remove_clip()
			_blip_sprites.clear()
			_blip_keys.clear()
			for b in blip_list:
				_blip_sprites.append(_blip_attach(root, b))
				_blip_keys.append([b[0], b[2]])
	var inner := MASK.grow(-5.0)
	for i in _blip_sprites.size():
		var s: GfxSprite = _blip_sprites[i]
		if s == null:
			continue
		var b: Array = blip_list[i]
		var w: Vector2 = b[1]
		var pt := m * (Vector2(w.x, -w.y) * MAP_UNITS_PER_M)
		var on := true
		if not inner.has_point(pt):
			if bool(b[3]):
				on = false
			else:
				# along the ray from the player to the blip, to the mask's inner edge
				var dv := pt - c
				var t := INF
				if dv.x > 1e-4:
					t = minf(t, (inner.end.x - c.x) / dv.x)
				elif dv.x < -1e-4:
					t = minf(t, (inner.position.x - c.x) / dv.x)
				if dv.y > 1e-4:
					t = minf(t, (inner.end.y - c.y) / dv.y)
				elif dv.y < -1e-4:
					t = minf(t, (inner.position.y - c.y) / dv.y)
				pt = c + dv * clampf(t, 0.0, 1.0)
		s.visible = on
		var k := BLIP_SCALE * float(b[4]) if b.size() > 4 else BLIP_SCALE
		s.matrix = Transform2D(0.0, Vector2(k, k), 0.0, pt)

func update_bars() -> void:
	_bars_dirty = false
	if fg == null:
		return
	fg.call_method("SET_PLAYER_HEALTH", [health, false, 100.0, false])
	fg.call_method("SET_PLAYER_ARMOUR", [armour, false, 100.0])
	fg.call_method("SET_ABILITY_BAR", [ability, false, 100.0])
	update_air()
	fg.dirty = true
	bars_updates += 1

var _air_was_set := false

## The air bar alone (it changes every few frames under water: the other bars are not re-sent).
func update_air() -> void:
	_air_dirty = false
	if fg == null:
		return
	if air >= 0.0:
		fg.call_method("SET_AIR_BAR", [air])
		_air_was_set = true
	elif _air_hide_pending():
		fg.call_method("HIDE_AIR_BAR", [])
	fg.dirty = true
	air_updates += 1

## How many times the air bar was sent (checks).
var air_updates := 0

## HIDE_AIR_BAR once after the bar was shown.
func _air_hide_pending() -> bool:
	var was := _air_was_set
	_air_was_set = false
	return was

## How many times the bars were sent to the movie (checks).
var bars_updates := 0

func _process(_delta: float) -> void:
	# perf round 72 (3): behind the opaque loading screen (its void is drawn over the HUD panel) the radar's two movies
	# neither tick nor draw (the headset's 4-7 ms of gfx.render.minimap_main_map a frame through the whole load);
	# they go on where they were on the first frame of the fade
	var hold := skip_behind_loading and bool(Engine.get_meta(&"qc_loading_opaque", false))
	if main != null and fg != null and hold != main.paused:
		main.paused = hold
		fg.paused = hold
	if hold:
		return
	var tr0 := Time.get_ticks_usec()
	if _bars_dirty:
		update_bars()
	elif _air_dirty:
		update_air()
	var tr1 := Time.get_ticks_usec()
	if tr1 - tr0 > 300:
		FrameProbe.add("radar.bars", tr1 - tr0)
	if map_clip == null:
		return
	# main-thread round 11-10 (a proposal, off: QC_BUDGET_RADAR=1 turns it on): in a frame over the budget the map and
	# blips keep their place for one frame (never two in a row): the radar turns at half the frame rate under pressure
	if BUDGET_RADAR and not FrameBudget.allow(&"hud.radar", FrameBudget.HIGH, 1):
		return
	# the player at the mask centre, map rotated so the camera heading points up
	var px_per_unit := MASK.size.y / (metres_visible * MAP_UNITS_PER_M)
	_px_per_m = px_per_unit * MAP_UNITS_PER_M
	var c := MASK.position + MASK.size * anchor
	var p := Vector2(world_pos.x, -world_pos.y) * MAP_UNITS_PER_M
	var rot := deg_to_rad(heading)
	var m := Transform2D(rot, Vector2.ZERO).scaled(Vector2(px_per_unit, px_per_unit))
	m.origin = c - m.basis_xform(p)
	# map_clip lives in mapContainer (identity at the root): set its matrix directly
	map_clip.matrix = m
	map_clip._decomp = false
	if kept and _layer_sprite != null:
		# the map's triangles are kept in their own canvas items: only their transform follows (the movie itself
		# redraws when its own content changes)
		_ret_place(_layer_sprite.world_matrix())
	else:
		main.dirty = true
	if blip_container != null:
		blip_container.matrix = m
		blip_container._decomp = false
	if player_blip != null:
		# constant pixel size; on screen the arrow turns by (camera - player) heading
		var inv := BLIP_SCALE / px_per_unit
		player_blip.matrix = Transform2D(deg_to_rad(heading - player_heading) - rot, Vector2(inv, inv), 0.0, p)
	if north_blip != null:
		# where the ray from the player towards north leaves the mask (inset by the blip radius)
		var n := Vector2(0, -1).rotated(rot)
		var inner := MASK.grow(-7.0)
		var t := INF
		if n.x > 1e-4:
			t = minf(t, (inner.end.x - c.x) / n.x)
		elif n.x < -1e-4:
			t = minf(t, (inner.position.x - c.x) / n.x)
		if n.y > 1e-4:
			t = minf(t, (inner.end.y - c.y) / n.y)
		elif n.y < -1e-4:
			t = minf(t, (inner.position.y - c.y) / n.y)
		north_blip.matrix = Transform2D(0.0, c + n * t)   # the north blip keeps its authored size
	var tr2 := Time.get_ticks_usec()
	if tr2 - tr1 > 300:
		FrameProbe.add("radar.place", tr2 - tr1)
	if not blip_list.is_empty() or not _blip_sprites.is_empty():
		_place_blips(m, c)
		if Time.get_ticks_usec() - tr2 > 300:
			FrameProbe.add("radar.blips", Time.get_ticks_usec() - tr2)
	if fg.place_from != null:
		fg.place_dirty = true   # only the blips moved: the movie's own part stays (perf round 72 (7))
	else:
		fg.dirty = true
	if BUDGET_RADAR:
		FrameBudget.done(&"hud.radar")

static var BUDGET_RADAR := OS.get_environment("QC_BUDGET_RADAR") == "1"

## Map layer content: world metres -> map-layer units (x, -y) * MAP_UNITS_PER_M.
func _draw_map(r: GfxRenderer, world: Transform2D, cx: GfxCxform) -> void:
	if not show_map:
		return
	if kept and r == main.renderer:
		# the movie drew its map layer: the kept items show at this place (and this group alpha) until the next
		# render of the movie, moved by _process in between
		_ret_seen = r.render_count
		_ret_alpha = map_alpha * cx.mul.a
		_ret_place(world)
		return
	var w2l := Transform2D(Vector2(MAP_UNITS_PER_M, 0), Vector2(0, -MAP_UNITS_PER_M), Vector2.ZERO)
	r.group(map_alpha * cx.mul.a, func() -> void: _map.draw(r, world * w2l, r.view_rect))
	if route.size() >= 2:
		_draw_route(r, world * w2l)

## GPS route (GfxGps, GTA world x / y points) over the map, ROUTE_WIDTH stage units wide.
var route := PackedVector2Array()
var route_colour := Color(1, 1, 1)
const ROUTE_WIDTH := 2.4
var _px_per_m := 1.0

func set_route(pts: PackedVector2Array, colour: Color) -> void:
	route = pts
	route_colour = colour
	if main != null:
		main.dirty = true

func _draw_route(r: GfxRenderer, w2t: Transform2D) -> void:
	var verts := _route_verts(w2t)
	if verts.is_empty():
		return
	var cols := PackedColorArray()
	cols.resize(verts.size())
	cols.fill(route_colour)
	r.emit_vertex_colored(verts, cols)

func _route_verts(w2t: Transform2D) -> PackedVector2Array:
	var hw := 0.5 * ROUTE_WIDTH / maxf(_px_per_m, 1e-4)   # half width in metres
	var verts := PackedVector2Array()
	for i in route.size() - 1:
		var a := route[i]
		var b := route[i + 1]
		var dv := b - a
		if dv.length_squared() < 1e-4:
			continue
		var n := Vector2(-dv.y, dv.x).normalized() * hw
		var e := dv.normalized() * hw   # overlap the joins
		var q := [w2t * (a - e + n), w2t * (b + e + n), w2t * (b + e - n), w2t * (a - e - n)]
		verts.append_array(PackedVector2Array([q[0], q[1], q[2], q[0], q[2], q[3]]))
	return verts

# ---------------------------------------------------------------------------
# Perf round 72 on High (3): the kept map. The map layer's triangles (GfxMapData's runs: one per draw layer and tile,
# in world metres, the game's colours) go into canvas items once, in the order the movie draws them (layer by layer,
# tile by tile), under one canvas group (the same TRANSPARENT group at map_alpha the render made) on the main movie's
# canvas item (clipped to its stage as before). A frame then only sets that group's child transform (the map layer's
# world matrix x metres -> map units) and which tiles meet the view, instead of the movie's whole render (the headset's
# gfx.render.minimap_main_map: 4-7 ms a frame, the map's triangles transformed, culled and re-sent every frame).
# The same triangles, colours, order, group and clip: only the transform is applied by the canvas instead of on the
# CPU. QC_RADAR_RETAINED=0: the movie redraws the map every frame (before).
static var retained := OS.get_environment("QC_RADAR_RETAINED") != "0"
## this radar keeps its map (set before it enters the tree; checks compare both on one machine)
var kept := retained
## Perf round 72 on High (7): the foreground movie's own part (bars, frame, wanted overlay) is kept between its own
## renders; only the blips (blipContainer, the north blip, script blips: the root's children from blipContainer on) are
## re-rendered when the map turns (GfxPlayer.place_from). QC_RADAR_FG_KEPT=0: the whole movie renders every frame (before).
static var fg_kept := OS.get_environment("QC_RADAR_FG_KEPT") != "0"
## this radar keeps its foreground's own part (set before it enters the tree)
var keep_fg := fg_kept
## QC_RADAR_LOADING=1: the radar updates behind the opaque loading screen too (before)
static var skip_behind_loading := OS.get_environment("QC_RADAR_LOADING") != "1"
var _layer_sprite: GfxSprite = null
var _ret_root := RID()         ## child of main's canvas item, under the movie's own items: the group, then the route
var _ret_group := RID()        ## canvas group (TRANSPARENT, modulate a = _ret_alpha)
var _ret_rxf := RID()          ## the route's transform (the route is drawn after the group, at full alpha, as _draw_map)
var _ret_xf := RID()           ## its child: transform map layer world x w2l (renderer space <- world metres)
var _ret_tiles: Array = []     ## per GfxMapData tile: [rect (world), built, shown, [RID per layer run]]
var _ret_route := RID()        ## the GPS route's triangles (world metres)
var _ret_route_key := ""
var _ret_seen := -1            ## main.renderer.render_count of the last render that drew the map layer
var _ret_alpha := 0.45
var _ret_xform := Transform2D()
var _ret_vis := false
var _ret_alpha_set := -1.0
## kept-map updates that changed what is shown (GfxPanel3D redraws its viewport on them)
var ret_changes := 0
## (checks) items made, tiles shown
var ret_items := 0

func _ret_ensure() -> bool:
	if _ret_root.is_valid():
		return true
	if main == null or not main.is_inside_tree() or _map.tiles.is_empty():
		return false
	if _map._runs.is_empty():
		_map._build_runs()
	var rs := RenderingServer
	_ret_root = rs.canvas_item_create()
	rs.canvas_item_set_parent(_ret_root, main.get_canvas_item())
	# under the movie's own items (draw index 0 up): the map layer is the movie's first drawn content (mapContainer
	# is attached first; its sea is hidden; the mask draws nothing)
	rs.canvas_item_set_draw_index(_ret_root, -1)
	_ret_group = rs.canvas_item_create()
	rs.canvas_item_set_parent(_ret_group, _ret_root)
	rs.canvas_item_set_draw_index(_ret_group, 0)
	_ret_rxf = rs.canvas_item_create()
	rs.canvas_item_set_parent(_ret_rxf, _ret_root)
	rs.canvas_item_set_draw_index(_ret_rxf, 1)
	rs.canvas_item_set_canvas_group_mode(_ret_group, RenderingServer.CANVAS_GROUP_MODE_TRANSPARENT)
	rs.canvas_item_set_modulate(_ret_group, Color(1, 1, 1, _ret_alpha))
	_ret_alpha_set = _ret_alpha
	_ret_xf = rs.canvas_item_create()
	rs.canvas_item_set_parent(_ret_xf, _ret_group)
	rs.canvas_item_set_visible(_ret_root, false)
	_ret_vis = false
	_ret_tiles.clear()
	for t in _map.tiles:
		_ret_tiles.append([t["rect"], false, true, []])
	return true

## The tile's runs as canvas items (once), one per layer, at their place in the movie's draw order.
func _ret_build_tile(ti: int) -> void:
	var e: Array = _ret_tiles[ti]
	e[1] = true
	var rect: Rect2 = e[0]
	var nt := _ret_tiles.size()
	var rs := RenderingServer
	for li in _map._runs.size():
		for run in _map._runs[li]:
			# runs keep tile order; find this tile's run of the layer by its rect
			if (run[0] as Rect2) != rect:
				continue
			var pts: PackedVector2Array = run[1]
			var cols: PackedColorArray = run[2]
			var it := rs.canvas_item_create()
			rs.canvas_item_set_parent(it, _ret_xf)
			rs.canvas_item_set_draw_index(it, li * nt + ti)
			var idx: PackedInt32Array
			if OLD_TILES:
				idx = PackedInt32Array()
				idx.resize(pts.size())
				for i in pts.size():
					idx[i] = i
			else:
				idx = PackedInt32Array(range(pts.size()))   # (0 .. n-1 made natively: the same indices)
			rs.canvas_item_add_triangle_array(it, idx, pts, cols)
			(e[3] as Array).append(it)
			ret_items += 1
			break

## Main-thread round (11-10): a tile's canvas items were made in the frame the view first met it (its triangles' index
## array filled in a script loop, a canvas item per layer): the real drive's Player/HudRadar frames of 30-46 ms, one
## every few seconds along the freeway (the play log's gfx.render.minimap 33 ms, HudRadar 16 ms, in the car). Now the
## tiles within PREBUILD_GROW x the view's size around the view are made ahead, hidden, one a frame, in a frame the
## frame budget has room in (FrameBudget, at most 3 frames' wait); the view meeting a tile only shows it. The same
## items, shown at the same moment. A tile the view meets before its turn is made at once, as before (`tiles_late`).
## QC_OLD_RADAR_TILES=1: at first sight, as before.
static var OLD_TILES := OS.get_environment("QC_OLD_RADAR_TILES") == "1"
const PREBUILD_GROW := 0.75
var tiles_ahead := 0   ## (checks) tiles made ahead of the view
var tiles_late := 0    ## (checks) tiles made in the frame the view met them

## The first tile not yet made that meets the view rect `wv` grown by `grow` x its larger side (-1: none).
## `tiles`: [[rect, built, shown, items], ...]
static func tile_to_prebuild(tiles: Array, wv: Rect2, grow: float) -> int:
	var ring := wv.grow(maxf(wv.size.x, wv.size.y) * grow)
	for ti in tiles.size():
		var e: Array = tiles[ti]
		if not bool(e[1]) and (e[0] as Rect2).intersects(ring):
			return ti
	return -1

## Shows the kept map at `world` (the map layer's matrix in the movie's renderer space).
func _ret_place(world: Transform2D) -> void:
	if not _ret_ensure():
		main.dirty = true
		return
	var rs := RenderingServer
	var vis := show_map and _ret_seen >= 0 and _ret_seen == main.renderer.render_count
	if vis != _ret_vis:
		_ret_vis = vis
		rs.canvas_item_set_visible(_ret_root, vis)
		ret_changes += 1
	if _ret_alpha != _ret_alpha_set:
		_ret_alpha_set = _ret_alpha
		rs.canvas_item_set_modulate(_ret_group, Color(1, 1, 1, _ret_alpha))
		ret_changes += 1
	if not vis:
		return
	var w2l := Transform2D(Vector2(MAP_UNITS_PER_M, 0), Vector2(0, -MAP_UNITS_PER_M), Vector2.ZERO)
	var xf := world * w2l
	var route_key := "%d:%s:%s" % [route.size(), _px_per_m, route_colour] if route.size() >= 2 else ""
	if xf == _ret_xform and route_key == _ret_route_key:
		return
	_ret_xform = xf
	ret_changes += 1
	rs.canvas_item_set_transform(_ret_xf, xf)
	rs.canvas_item_set_transform(_ret_rxf, xf)
	# the tiles meeting the view (GfxMapData.draw's culling: the view rect back in world space)
	var view := main.renderer.view_rect
	var inv := xf.affine_inverse()
	var wv := Rect2(inv * view.position, Vector2.ZERO).expand(inv * Vector2(view.end.x, view.position.y)) \
		.expand(inv * view.end).expand(inv * Vector2(view.position.x, view.end.y))
	var tb := Time.get_ticks_usec()
	var late := 0
	for ti in _ret_tiles.size():
		var e: Array = _ret_tiles[ti]
		var on := (e[0] as Rect2).intersects(wv)
		if on and not bool(e[1]):
			_ret_build_tile(ti)
			late += 1
		if on != bool(e[2]):
			e[2] = on
			for it in e[3]:
				rs.canvas_item_set_visible(it, on)
	if late > 0:
		tiles_late += late
		FrameProbe.add("radar.tiles_late", Time.get_ticks_usec() - tb)
	# main-thread round 11-10: the tiles the view will reach next are made ahead, one a frame, in a frame with room
	# (see PREBUILD_GROW); made hidden, shown by the loop above when the view meets them
	if not OLD_TILES:
		var pi := tile_to_prebuild(_ret_tiles, wv, PREBUILD_GROW)
		if pi >= 0 and FrameBudget.allow(&"radar.tile", FrameBudget.LOW, 3):
			var tp := Time.get_ticks_usec()
			_ret_build_tile(pi)
			var pe: Array = _ret_tiles[pi]
			pe[2] = false
			for it in pe[3]:
				rs.canvas_item_set_visible(it, false)
			tiles_ahead += 1
			FrameProbe.add("radar.tile_ahead", Time.get_ticks_usec() - tp)
			FrameBudget.done(&"radar.tile")
	if route_key != _ret_route_key:
		_ret_route_key = route_key
		_ret_build_route()

## The GPS route as _draw_route makes it, in world metres (the map's transform places it), after the map's group.
func _ret_build_route() -> void:
	var rs := RenderingServer
	if _ret_route.is_valid():
		rs.free_rid(_ret_route)
		_ret_route = RID()
	if route.size() < 2:
		return
	var verts := _route_verts(Transform2D.IDENTITY)
	if verts.is_empty():
		return
	_ret_route = rs.canvas_item_create()
	rs.canvas_item_set_parent(_ret_route, _ret_rxf)
	var cols := PackedColorArray()
	cols.resize(verts.size())
	cols.fill(route_colour)
	var idx := PackedInt32Array()
	idx.resize(verts.size())
	for i in verts.size():
		idx[i] = i
	rs.canvas_item_add_triangle_array(_ret_route, idx, verts, cols)

func _ret_free() -> void:
	var rs := RenderingServer
	for e in _ret_tiles:
		for it in e[3]:
			rs.free_rid(it)
	_ret_tiles.clear()
	if _ret_route.is_valid():
		rs.free_rid(_ret_route)
	if _ret_xf.is_valid():
		rs.free_rid(_ret_xf)
	for r in [_ret_rxf, _ret_group, _ret_root]:
		if (r as RID).is_valid():
			rs.free_rid(r)
	_ret_route = RID()
	_ret_xf = RID()
	_ret_rxf = RID()
	_ret_group = RID()
	_ret_root = RID()
	_ret_route_key = ""
	_ret_xform = Transform2D()

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_ret_free()
