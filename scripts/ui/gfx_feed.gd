class_name GfxFeed
extends Node2D
## The feed as the game draws it (frontend.xml "the feed (GameStream)"): game_stream.gfx's GAME_STREAM on the left of
## the screen, items stacked up from the baseline over the minimap (alignX L, alignY B, sizeX 0.15 of the screen,
## the movie's own 191 x 720 stage). The scripts' tickers (BEGIN_TEXT_COMMAND_THEFEED_POST ...
## END_TEXT_COMMAND_THEFEED_POST_TICKER: "Cheat activated: Invincibility") are FEED_TICKER components (the movie's
## GAME_STREAM_ENUMS.TICKER = 2): SET_STREAM_COMPONENT(id, body, important, has tokens, icon flashes, 2) (the movie reads
## its first argument as the id and its last as the type: createStreamComponent(type, id)), removed
## with REMOVE_STREAM_COMPONENT(id, 2) after SHOW_S; the movie animates them in, stacks and shuffles them itself.
## What the game's code does around the movie (the timing, the order of the calls, the minimap state) is not
## public: INFERRED (FORMATS "Cheats round"). Placed on GfxScreen (VR: the screen held before the eyes).
##
##   var feed := GfxFeed.new(); screen.add_child(feed)
##   var id := feed.post_ticker("Cheat activated: ~a~")

const SCREEN := Vector2(1280, 720)
const TICKER := 2           ## GAME_STREAM_ENUMS.TICKER
## s a ticker stays (INFERRED: the game's feed timer is code)
const SHOW_S := 7.0
## the minimap's state for the baseline: DISPLAY_STATE_MAP_SMALL (the radar shown)
const MAP_SMALL := "DISPLAY_STATE_MAP_SMALL"

var player: GfxPlayer
var _ok := false
var _next_id := 1
var _items := {}   ## id -> seconds left
var _pending: Array = []

func _ready() -> void:
	player = GfxPlayer.new()
	player.clip_to_stage = false
	add_child(player)
	if not player.load_movie("game_stream"):
		return
	var root := player.root_clip()
	var o := root.as_object()
	var vm := player.vm
	# the timeline's class instance (GAME_STREAM: the root's frame script makes it); INITIALISE(the timeline)
	var tl: Variant = o.get_member(vm, "TIMELINE")
	if not (tl is AsObject) or (tl as AsObject).get_member(vm, "CONTENT") == null:
		vm.call_method_on(o, "INITIALISE", [o])
	var safe := GfxGameServices.safe_margin
	player.call_method("SET_DISPLAY_CONFIG", [SCREEN.x, SCREEN.y, safe, 1.0 - safe, safe, 1.0 - safe, true, false])
	# frontend.xml places the GameStream inside the safe zone (alignX L / alignY B at 0, 0): the movie's stage at the
	# zone's left, its bottom on the zone's bottom (the movie lays its items out from its own baseline)
	position = Vector2(safe * SCREEN.x, -safe * SCREEN.y)
	var state: Variant = _member(MAP_SMALL)
	if state != null:
		player.call_method("SET_MINIMAP_VISIBLE_STATE", [state])
	player.call_method("SHOW", [])
	player.call_method("SHOW_CONTENT", [])
	player.run_queue()
	_ok = true
	for p in _pending:
		_post(p[0], p[1], p[2])
	_pending.clear()

func _member(nm: String) -> Variant:
	var vm := player.vm
	var o := player.root_clip().as_object()
	var tl: Variant = o.get_member(vm, "TIMELINE")
	var src: AsObject = tl if tl is AsObject else o
	return src.get_member(vm, nm)

## A ticker (GTA text with tokens; the text tables resolve before this); returns its feed id.
func post_ticker(text: String, important := false) -> int:
	var id := _next_id
	_next_id += 1
	if not _ok:
		_pending.push_back([id, text, important])
		return id
	_post(id, text, important)
	return id

func _post(id: int, text: String, important: bool) -> void:
	var body := GfxText.to_scaleform(GfxText.strip_buttons(text))
	player.call_method("SET_STREAM_COMPONENT", [id, body, important, false, 0, TICKER])
	_items[id] = SHOW_S
	player.dirty = true

## Takes an item off now (THEFEED_REMOVE_ITEM).
func remove(id: int) -> void:
	if not _items.has(id):
		return
	_items.erase(id)
	if _ok:
		player.call_method("REMOVE_STREAM_COMPONENT", [id, TICKER])
		player.dirty = true

func count() -> int:
	return _items.size()

func _process(delta: float) -> void:
	if _items.is_empty():
		return
	for id in _items.keys():
		_items[id] = float(_items[id]) - delta
		if float(_items[id]) <= 0.0:
			remove(int(id))
