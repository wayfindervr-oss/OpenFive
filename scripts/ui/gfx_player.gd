class_name GfxPlayer
extends Node2D
## A Scaleform movie running in Godot: owns the AVM1 VM, the display list
## (levels), the frame loop and the renderer. The game-facing API mirrors
## GTA V's script interface to Scaleform:
##
##   var m := GfxPlayer.new(); add_child(m); m.load_movie("cellphone_ifruit")
##   m.call_method("SET_THEME", [2.0])      # BEGIN_SCALEFORM_MOVIE_METHOD + params + END
##
## Values passed to call_method are AS values (float, String, bool, null).
## Movies talk back through ExternalInterface.call -> `external` signal /
## `external_handler`.

signal external(name: String, args: Array)

var vm: Avm1
var movie_def: GfxMovieDef
var levels: Dictionary = {}
var dirty := true
## Perf round 72 on High (8): a movie is dirty only when something it draws changed. Every display write marks it
## (GfxDisplayObject.mark_dirty / mark_content: the display list, matrices, colour transforms, visibility, text, the
## drawing API, masks, blend modes, morph ratios), so the handler calls, frame actions and timers that used to dirty
## the movie whatever they did (hud.gfx and minimap at 30 Hz) no longer do, nor does a timeline frame change by itself
## (its display-list commands mark). QC_GFX_CALL_DIRTY=1: every call / frame dirties the movie, as before.
static var calls_dirty := OS.get_environment("QC_GFX_CALL_DIRTY") == "1"
## (checks) GfxDisplayObject.trace_marks: the marks that dirtied this movie
var mark_log: Array = []
## setMask masks in use (GfxDisplayObject._shows: a hidden ancestor of one still moves it)
var mask_objs: Array = []

func note_mask(m: GfxDisplayObject) -> void:
	var keep: Array = []
	for o in mask_objs:
		if (o as GfxDisplayObject).is_mask_of != null and not (o as GfxDisplayObject).removed and o != m:
			keep.append(o)
	keep.append(m)
	mask_objs = keep
## Perf round 72 on High (6): a paused player (its _process returned at once: the idle dashboards' dials, the radar
## behind the loading screen, the radio wheel) is taken off the process list until it is resumed: no empty script call
## a frame. QC_GFX_PAUSE_PROCESS=1: it stays on the list, as before.
static var PAUSE_KEEPS_PROCESS := OS.get_environment("QC_GFX_PAUSE_PROCESS") == "1"
var paused := false:
	set(v):
		paused = v
		if not PAUSE_KEEPS_PROCESS:
			set_process(not v)
var fps := 30.0
var external_handler: Callable
var services: GfxGameServices
var renderer: GfxRenderer
var view_size := Vector2.ZERO          # render the movie stage scaled into this size (zero = 1:1)
var clip_to_stage := true               # Scaleform shows only the stage rectangle
var missing_textures: Dictionary = {}
var external_log: Array = []
var _queue: Array = []
var _acc := 0.0
var _auto := 0
var _imported_defs: Dictionary = {}    # movie name -> true (init actions run)
var _clip_events: Dictionary = {}      # GfxDisplayObject -> [[events, def, block]]
var _time_ms := 0.0
var _pending_loads: Array = []

func _init() -> void:
	live_ids[get_instance_id()] = true
	vm = Avm1.new(self)
	renderer = GfxRenderer.new()
	services = GfxGameServices.new(self)

func _ready() -> void:
	renderer.attach(self)
	if paused and not PAUSE_KEEPS_PROCESS:
		set_process(false)   # (paused before it entered the tree: the engine turned processing on at ready)

func _exit_tree() -> void:
	renderer.free_items()
	_place_free()

## Memory round 2 (10-31): a deleted player takes its movie with it. The display objects (RefCounted: a sprite and its
## children point at each other, a clip and its AS object too) and the VM's AS objects formed cycles that outlived the
## node (Avm1.teardown); every script movie loaded and released stayed in memory for the session. Nothing changes for a
## player still alive.
## QC_GFX_TEARDOWN=0: not torn down (before). `torn_down` counts the players torn down (memory prints).
static var teardown_on := OS.get_environment("QC_GFX_TEARDOWN") != "0"
static var torn_down := 0

## (diagnostic: the players alive, by instance id; LeakTrace names their movies)
static var live_ids: Dictionary = {}

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		live_ids.erase(get_instance_id())
		if teardown_on:
			teardown()

func teardown() -> void:
	if vm == null:
		return
	var as_roots: Array = []
	var seen := {}
	var stack: Array = levels.values() + _clip_events.keys() + mask_objs + [place_from]
	while not stack.is_empty():
		var d: Variant = stack.pop_back()
		if not d is GfxDisplayObject:
			continue
		var id := (d as Object).get_instance_id()
		if seen.has(id):
			continue
		seen[id] = d
		var o: GfxDisplayObject = d
		as_roots.append(o.as_obj)
		stack.append(o.parent)
		stack.append(o.mask_clip)
		stack.append(o.is_mask_of)
		if o is GfxSprite:
			var s := o as GfxSprite
			stack.append_array(s.children)
			stack.append(s.hit_area)
			as_roots.append(s.class_ctor)
	vm.teardown(as_roots)
	for d: Variant in seen.values():
		var o: GfxDisplayObject = d
		o.parent = null
		o.as_obj = null
		o.mask_clip = null
		o.is_mask_of = null
		if o is GfxSprite:
			var s := o as GfxSprite
			s.children = []
			s.hit_area = null
			s.class_ctor = null
			s.custom_draw = Callable()
	seen.clear()
	levels = {}
	_clip_events = {}
	mask_objs = []
	place_from = null
	_queue = []
	_pending_loads = []
	vm = null
	torn_down += 1

## Pause menu pages are child movies of pause_menu_sp_content (which defines their base
## class PauseMenuBasePage) and need the shared components (pausemenu.xml MovieSettings
## RequiredMovies) in the same VM: these load first.
const PAUSE_PAGE_BASE := ["pause_menu_shared_components", "pause_menu_sp_content"]
const PAUSE_PAGE_DEPENDENCIES := {
	"pause_menu_pages_map": PAUSE_PAGE_BASE + ["pause_menu_shared_components_03"],
	"pause_menu_pages_settings": PAUSE_PAGE_BASE + ["pause_menu_shared_components_02"],
	"pause_menu_pages_keymap": PAUSE_PAGE_BASE + ["pause_menu_shared_components_02"],
	"pause_menu_pages_save": PAUSE_PAGE_BASE + ["pause_menu_shared_components_02"],
	"pause_menu_pages_game": PAUSE_PAGE_BASE + ["pause_menu_shared_components_02"],
	"pause_menu_pages_gallery": PAUSE_PAGE_BASE + ["pause_menu_shared_components_02", "pause_menu_shared_components_03"],
}

## Runs another movie's class definitions (DoInitAction) in this VM, as when the
## game loads a parent movie first and its child pages share _global.
func preload_classes(name: String) -> bool:
	var d := GfxLibrary.movie(name)
	if d == null:
		return false
	if not levels.has(0):
		var tmp := GfxSprite.new()
		tmp.setup(self, d, d.root)
		tmp.level_root = true
		levels[0] = tmp
		_run_init_actions(d)
		levels.erase(0)
	else:
		_run_init_actions(d)
	return true

## Loads gamedata/ui/movies/<name>.json into _level0 and runs frame 1.
func load_movie(name: String) -> bool:
	movie_def = GfxLibrary.movie(name)
	if movie_def == null:
		push_error("gfx: movie not exported: " + name)
		return false
	fps = maxf(movie_def.fps, 1.0)
	var root := GfxSprite.new()
	root.setup(self, movie_def, movie_def.root)
	root.level_root = true
	root.level = 0
	root.name = "_level0"
	levels[0] = root
	_run_init_actions(movie_def)
	root.init_timeline()
	root.constructed = true
	run_queue()
	dirty = true
	return true

func _run_init_actions(def: GfxMovieDef) -> void:
	if _imported_defs.has(def.name):
		return
	_imported_defs[def.name] = true
	var lvl: GfxSprite = levels.get(0)
	for ib in def.init_blocks:
		vm.run_timeline(def.block(int(ib[1])), lvl, def)

func root_clip() -> GfxSprite:
	return levels.get(0)

func level_clip(n: int) -> GfxSprite:
	return levels.get(n)

func level_object(n: int) -> Variant:
	var l: GfxSprite = levels.get(n)
	return l.as_object() if l != null else null

func stage_size() -> Vector2:
	return Vector2(movie_def.width, movie_def.height) if movie_def != null else Vector2(1280, 720)

func auto_name() -> String:
	_auto += 1
	return "instance%d" % _auto

# ---------------------------------------------------------------------------
# game -> movie

## Invokes a movie method the way GTA V's scripts do (the method lives on the
## root timeline object, usually forwarded to the TIMELINE class instance).
func call_method(method: String, args: Array = []) -> Variant:
	var root: GfxSprite = levels.get(0)
	if root == null:
		return null
	var ro := root.as_object()
	var r: Variant = null
	var fn: Variant = ro.get_member(vm, method)
	if fn is AsFunction:
		r = vm.call_method_on(ro, method, args)
	else:
		var tl: Variant = ro.get_member(vm, "TIMELINE")
		if tl is AsObject and (tl as AsObject).get_member(vm, method) is AsFunction:
			r = vm.call_method_on(tl, method, args)
		else:
			vm.error("movie method not found: " + method)
	run_queue()
	dirty = true
	return r

## Reads a variable/path on the root (debugging, tests).
func get_value_path(path: String) -> Variant:
	var cur: Variant = level_object(0)
	for part in path.split("."):
		cur = vm.get_member(cur, part)
	return cur

# ---------------------------------------------------------------------------
# movie -> game

func external_call(name: String, args: Array) -> Variant:
	if external_log.size() < 500:
		external_log.append([name, args])
	external.emit(name, args)
	if external_handler.is_valid():
		return external_handler.call(name, args)
	return services.handle(name, args)

func get_url(url: String, target: String) -> void:
	if url.to_lower().begins_with("fscommand:"):
		external_call(url.substr(10), [target])

# ---------------------------------------------------------------------------
# frame loop

func _process(delta: float) -> void:
	if paused:
		return
	if asleep:
		if not dirty and not place_dirty:
			return
		asleep = false   # (something was called or written: the movie goes on from where it was)
	var t0 := Time.get_ticks_usec()
	tick(delta)
	var t1 := Time.get_ticks_usec()
	FrameProbe.add("gfx.tick." + _probe_name(), t1 - t0)
	if place_from != null:
		if _render_placed():
			FrameProbe.add("gfx.render." + _probe_name(), Time.get_ticks_usec() - t1)
		elif Time.get_ticks_usec() - t1 > 300:
			# (main-thread round 11-10: a placed pass that reported nothing drawn and still took time)
			FrameProbe.add("gfx.placed." + _probe_name(), Time.get_ticks_usec() - t1)
		return
	if _place_split:
		_place_free()
	if dirty:
		dirty = false
		renderer.pixel_xform = get_global_transform_with_canvas()
		renderer.render(self)
		FrameProbe.add("gfx.render." + _probe_name(), Time.get_ticks_usec() - t1)

# ---------------------------------------------------------------------------
# Perf round 72 on High (7): a placed suffix. Game code that moves some of the root's last children every frame (the
# radar's blips: the map, and so the blip layer, turns with the head) sets `place_from` (the first of them) and
# `place_dirty` instead of `dirty`. The root's children from place_from on are drawn by a second renderer into canvas
# items after the movie's own (a container under the movie's canvas item, so the stage clip still applies), the
# children before it by the movie's renderer: each pass is the movie's ordinary render with the other part's children
# hidden for that pass (their `visible` set false and restored), so every triangle is the one the whole render makes, in
# the same order; only the batch is cut in two at that child. The movie's own part renders when the movie is dirty (its
# content changed) or its pixel transform moved; the placed part when either is dirty. Falls back to the whole render
# (and frees the placed items) whenever the cut is not clean: another level, the root's own drawing, or a timeline mask
# before the cut that reaches past it. GfxPanel3D sees both renders through renderer.render_count.
var place_from: GfxDisplayObject = null
var place_dirty := false
var place_renders := 0          ## (checks) renders of the placed part alone
var _place_renderer: GfxRenderer = null
var _place_root := RID()
var _place_xform := Transform2D()
var _place_view := Vector2.ZERO
var _place_split := false        ## the last render was split (the placed items exist)

## The index of place_from among the root's children when the cut is clean, else -1.
func _place_cut() -> int:
	if levels.size() != 1 or not levels.has(0) or place_from == null or place_from.removed:
		return -1
	var root: GfxSprite = levels[0]
	if root.graphics != null or root.custom_draw.is_valid() or root.scale9 != null:
		return -1
	var ch := root.children
	var s := ch.find(place_from)
	if s < 0:
		return -1
	var d0 := (ch[s] as GfxDisplayObject).depth
	for i in s:
		var c: GfxDisplayObject = ch[i]
		if c.clip_depth > 0 and c.clip_depth >= d0:
			return -1
	return s

func _place_ensure() -> void:
	if _place_renderer != null:
		return
	_place_renderer = GfxRenderer.new()
	_place_root = RenderingServer.canvas_item_create()
	RenderingServer.canvas_item_set_parent(_place_root, get_canvas_item())
	RenderingServer.canvas_item_set_draw_index(_place_root, 1 << 24)   # after every item of the movie's renderer
	_place_renderer.parent_item = _place_root

## One pass of the ordinary render with the root's children [a, b) hidden.
func _render_hiding(r: GfxRenderer, a: int, b: int) -> void:
	var ch: Array = (levels[0] as GfxSprite).children.duplicate()
	var was := PackedByteArray()
	was.resize(b - a)
	for i in range(a, b):
		var c: GfxDisplayObject = ch[i]
		was[i - a] = 1 if c.visible else 0
		c.visible = false
	r.pixel_xform = renderer.pixel_xform
	r.view_rect = renderer.view_rect
	r.render(self)
	for i in range(a, b):
		(ch[i] as GfxDisplayObject).visible = was[i - a] == 1

## Returns whether anything rendered.
func _render_placed() -> bool:
	var s := _place_cut()
	if s < 0:
		if _place_split:
			_place_split = false
			_place_renderer.free_items()
		if dirty or place_dirty:
			dirty = false
			place_dirty = false
			renderer.pixel_xform = get_global_transform_with_canvas()
			renderer.render(self)
			return true
		return false
	var px := get_global_transform_with_canvas()
	var own := dirty or not _place_split or px != _place_xform or view_size != _place_view
	if not own and not place_dirty:
		return false
	_place_ensure()
	var n := (levels[0] as GfxSprite).children.size()
	renderer.pixel_xform = px
	# (cleared before the render, as the whole render clears `dirty`: a change made while drawing, e.g. a text field's
	# layout, renders again next frame)
	dirty = false
	place_dirty = false
	if own:
		_render_hiding(renderer, s, n)
		_place_xform = px
		_place_view = view_size
	else:
		renderer.render_count += 1   # (GfxPanel3D redraws its viewport on it)
		place_renders += 1
	_render_hiding(_place_renderer, 0, s)
	_place_split = true
	return true

func _place_free() -> void:
	if _place_renderer != null:
		_place_renderer.free_items()
		_place_renderer = null
	if _place_root.is_valid():
		RenderingServer.free_rid(_place_root)
		_place_root = RID()
	_place_split = false

var _probe := ""
## perf round 72 on High (3): which user of a shared movie this player is (hud.gfx runs in five: the weapon HUD, help
## text, subtitles, the radio wheel, the cash): its sections read gfx.tick.<movie>@<tag> (set before the first frame)
var probe_tag := ""
## (frontload round: the movies' tick and render as FrameProbe sections, gfx.tick.<movie> / gfx.render.<movie>)
func _probe_name() -> String:
	if _probe == "":
		_probe = movie_def.name if movie_def != null else "?"
		if probe_tag != "":
			_probe += "@" + probe_tag
	return _probe

func tick(delta: float) -> void:
	_time_ms += delta * 1000.0
	vm.tick_timers(_time_ms)
	run_queue()
	services.flush()
	_process_loads()
	var step := 1.0 / fps
	if _phase_k < 0:
		_phase_assign(step)
	_acc += delta
	var n := 0
	while _acc >= step and n < 4:
		_acc -= step
		n += 1
		_frame()
	if n == 4:
		_acc = step * _phase_k / PHASES if _phase_k > 0 else 0.0

func now_msec() -> float:
	return _time_ms

## Main-thread round 5 (11-11): the movies' frames out of step with each other. Every movie runs its frames at its own
## 30 a second from the frame time it is handed; the players made in the same frame (the radar's two movies, the HUD's)
## got the same time, so at 45 frames a second all of them ran a movie frame in the same two display frames of every
## three and none in the third (the headset's gfx ticks: ~1 ms in those frames, ~0.1 in the third). Each player now
## starts 0, 1/3 or 2/3 of a movie frame into its count, in turn (in the game only: FrameProbe.installed; the tests'
## players stay in step), and goes back to that after a long frame's catch-up: at 45 fps each display frame carries two
## thirds of the movies' frames. A movie's own frames are as they were (the same count, the same order, up to 22 ms
## earlier at its start). QC_OLD_GFX_PHASE=1: all in step, as before.
static var OLD_PHASE := OS.get_environment("QC_OLD_GFX_PHASE") == "1"
const PHASES := 3
static var _phase_next := 0
var _phase_k := -1

func _phase_assign(step: float) -> void:
	_phase_k = 0
	if OLD_PHASE or not FrameProbe.installed:
		return
	_phase_k = _phase_next % PHASES
	_phase_next += 1
	_acc += step * _phase_k / PHASES

## CPU round (10-26): the onEnterFrame walk in the native AVM1 core (Avm1Native.enter_frame_walk: the same walk and
## lookups as _enter_frame; the calls come back to _enter_call / _enter_events). QC_NATIVE_ENTER=0: _enter_frame.
static var native_enter := OS.get_environment("QC_NATIVE_ENTER") != "0"
## Perf round 72 on High (7): the timelines' advance walk in the native core too (Avm1Native.advance_walk_levels: the
## same walk; advance_frame called only where its own test passes, i.e. where it does something). The native onEnterFrame
## walk's member lookup no longer calls child_by_name in GDScript (QC_ENTER_FAST=0: as before, read by the library).
## QC_ADVANCE_NATIVE=0: _advance here.
static var native_advance := OS.get_environment("QC_ADVANCE_NATIVE") != "0"
var _adv_native := -1

func _frame() -> void:
	# 1. onEnterFrame handlers, 2. timelines advance, 3. queued frame actions
	movie_frames += 1
	if native_enter and vm._native != null:
		vm._native.enter_frame_walk(levels.values(), self, _clip_events)
	else:
		for l in levels.values():
			_enter_frame(l)
	_advance_levels()
	run_queue()

## Main-thread round 5 (11-11): the advance walk of a movie in which nothing plays. The walk visits every clip of every
## movie frame to call advance_frame where a timeline plays (playing, more than one frame, started); the weapon HUD's
## hud.gfx has 137 clips and, at rest, none that plays (scripts/tests/probe_hud_tick.gd), and the walk was half of its
## tick. Whether any clip advances can only change with the display list (a clip added, removed or reordered:
## GfxSprite._tree_changed), a clip's `playing`, the sign of its `cur` or its `total`: each bumps `adv_epoch`. When the
## epoch has not moved since the last walk ended, one scan (the walk's own reach: the levels, their sprite children,
## removed clips left out) tells whether any clip would advance; while it found none and the epoch and the levels stay
## as they were, the walk is left out: it would have called nothing. QC_OLD_GFX_ADV_IDLE=1: walked every movie frame.
static var OLD_ADV_IDLE := OS.get_environment("QC_OLD_GFX_ADV_IDLE") == "1"
static var adv_skips := 0      ## (tests, measurement) advance walks left out
static var adv_scans := 0      ## scans made
static var adv_check := false  ## (tests) every walk left out is checked against a fresh scan ...
static var adv_wrong := 0      ## ... that found a clip to advance (never)
var adv_epoch := 0
var _adv_seen_epoch := -1      ## adv_epoch when the last walk ended
var _adv_scan_epoch := -1      ## adv_epoch the last scan was made at
var _adv_none := false         ## that scan found no clip to advance
var _adv_roots: Array = []     ## the levels it was made over

func _advance_levels() -> void:
	var roots := levels.values()
	if not OLD_ADV_IDLE and _adv_none and _adv_scan_epoch == adv_epoch and roots == _adv_roots:
		adv_skips += 1
		if adv_check and _adv_any(roots):
			adv_wrong += 1
		return
	if _adv_native < 0:
		_adv_native = 1 if native_advance and vm._native != null and vm._native.has_method(&"advance_walk_levels") else 0
	if _adv_native == 1:
		vm._native.advance_walk_levels(roots)
	else:
		for l in roots:
			_advance(l)
	if OLD_ADV_IDLE:
		return
	if adv_epoch == _adv_seen_epoch and _adv_scan_epoch != adv_epoch:
		adv_scans += 1
		_adv_scan_epoch = adv_epoch
		_adv_roots = roots
		_adv_none = not _adv_any(roots)
	_adv_seen_epoch = adv_epoch

## Whether the advance walk over `list` (levels, or a clip's children) would call advance_frame on any clip.
func _adv_any(list: Array) -> bool:
	for c in list:
		if c is GfxSprite:
			var s: GfxSprite = c
			if s.removed:
				continue
			if (s.playing and s.total > 1 and s.cur >= 0) or _adv_any(s.children):
				return true
	return false

## Main-thread round 5 (11-11): a movie at rest sleeps (its owner's call: WeaponHud). `asleep`: no tick, no render,
## until something marks the movie dirty (every call into it does), from where it goes on as it was. at_rest(): nothing
## in the movie can change what it shows by itself: no timeline plays (the scan above), no timer, queued action, load or
## service call is pending, it is drawn as it is, and no onEnterFrame handler or clip event ran on a clip that is shown
## (shown_calls: a handler under a hidden clip, as the weapon wheel's two label handlers, is all a sleeping movie stops).
var asleep := false
var movie_frames := 0          ## movie frames run
var shown_calls := 0           ## onEnterFrame / clip-event calls made on clips that are visible up to their level

func at_rest() -> bool:
	return _adv_none and _adv_scan_epoch == adv_epoch and not dirty and not place_dirty and _queue.is_empty() 		and _pending_loads.is_empty() and (services == null or services.pending.is_empty()) and vm != null and vm._timers.is_empty()

func _note_call(c: GfxDisplayObject) -> void:
	var o := c
	while o != null:
		if not o.visible:
			return
		o = o.parent
	shown_calls += 1

## (checks, perf round 72 (7)) the walk's calls in order: [clip path, "f" | "e"]
var log_walk := false
var walk_log: Array = []

func _enter_call(c: GfxSprite, f: AsFunction) -> void:
	if log_walk:
		walk_log.append([c.target_path(), "f", str(f.get("fname"))])
	_note_call(c)
	vm.reset_steps()
	vm.call_function(f, c.as_obj, [])
	if calls_dirty:
		dirty = true

func _enter_events(c: GfxSprite) -> void:
	if log_walk:
		walk_log.append([c.target_path(), "e"])
	_note_call(c)
	for ev in _clip_events[c]:
		if int(ev[0]) & 2:
			vm.run_timeline((ev[1] as GfxMovieDef).block(int(ev[2])), c, ev[1])

func _enter_frame(c: GfxSprite) -> void:
	if c.removed:
		return
	if c.as_obj != null:
		var f: Variant = c.as_obj.get_member(vm, "onEnterFrame")
		if f is AsFunction:
			_note_call(c)
			vm.reset_steps()
			vm.call_function(f, c.as_obj, [])
			if calls_dirty:
				dirty = true
	if _clip_events.has(c):
		_note_call(c)
		for ev in _clip_events[c]:
			if int(ev[0]) & 2:
				vm.run_timeline((ev[1] as GfxMovieDef).block(int(ev[2])), c, ev[1])
	for ch in c.children.duplicate():
		if ch is GfxSprite and not (ch as GfxSprite).removed:
			_enter_frame(ch)

func _advance(c: GfxSprite) -> void:
	if c.removed:
		return
	c.advance_frame()
	for ch in c.children.duplicate():
		if ch is GfxSprite:
			_advance(ch)

func track_enter_frame(_c: GfxDisplayObject) -> void:
	pass

func queue_actions(clip: GfxSprite, def: GfxMovieDef, block: int) -> void:
	_queue.append([clip, def, block])

func queue_event(clip: GfxDisplayObject, ev: String) -> void:
	_queue.append([clip, null, ev])

func run_queue() -> void:
	var guard := 0
	while not _queue.is_empty() and guard < 100000:
		guard += 1
		var e: Array = _queue.pop_front()
		var clip: GfxDisplayObject = e[0]
		if clip.removed:
			continue
		if e[1] == null:
			if clip.as_obj != null:
				var f: Variant = clip.as_obj.get_member(vm, e[2])
				if f is AsFunction:
					vm.reset_steps()
					vm.call_function(f, clip.as_obj, [])
			if e[2] == "onLoad" and _clip_events.has(clip):
				for ev in _clip_events[clip]:
					if int(ev[0]) & 1:
						vm.run_timeline((ev[1] as GfxMovieDef).block(int(ev[2])), clip, ev[1])
			continue
		vm.run_timeline((e[1] as GfxMovieDef).block(int(e[2])), clip, e[1])
		if calls_dirty:
			dirty = true

## A removed display object's clip events go (stability round 18: the table held every removed clip for good).
func forget_clip(o: GfxDisplayObject) -> void:
	if _clip_events.erase(o):
		vm.enter_epoch += 1

func attach_clip_actions(o: GfxDisplayObject, def: GfxMovieDef, ca: Array) -> void:
	var lst: Array = []
	for c in ca:
		lst.append([int(c[0]), def, int(c[2])])
		# Initialize / Construct run immediately
		if int(c[0]) & ((1 << 9) | (1 << 18)):
			vm.run_timeline(def.block(int(c[2])), o if o is GfxSprite else o.parent, def)
	_clip_events[o] = lst
	vm.enter_epoch += 1

# ---------------------------------------------------------------------------
# characters

func create_instance(def: GfxMovieDef, id: int) -> GfxDisplayObject:
	var c: Variant = def.chars.get(id)
	if c == null:
		if def.import_by_id.has(id):
			var imp: Array = def.import_by_id[id]
			var other := _import_def(imp[0])
			if other != null and other.export_id(imp[1]) >= 0:
				return create_instance(other, other.export_id(imp[1]))
		return null
	var o: GfxDisplayObject = null
	match (c as Dictionary).get("t", ""):
		"sprite":
			var s := GfxSprite.new()
			s.setup(self, def, c)
			o = s
		"shape", "morph":
			var sh := GfxShapeInst.new()
			sh.setup_shape(self, def, c)
			o = sh
		"text":
			var st := GfxShapeInst.new()
			st.setup_static_text(self, def, c)
			o = st
		"edit":
			var tf := GfxTextField.new()
			tf.setup_text(self, def, c)
			o = tf
		"img":
			var bi := GfxShapeInst.new()
			bi.setup_bitmap(self, char_texture(def, id), float(c.get("w", 0)), float(c.get("h", 0)))
			o = bi
		_:
			return null
	o.char_id = id
	o.def = def
	if def.grids.has(id):
		o.scale9 = def.grids[id]
	return o

func _import_def(url: String) -> GfxMovieDef:
	var nm := url.get_file().get_basename().to_lower()
	if nm == "gfxfontlib":
		return null
	# The PC build loads the platform variant of the shared libraries (font_lib_efigs_pc
	# carries the keyboard button icons, button_995.. button_1058, the console one lacks).
	var d := GfxLibrary.movie(nm + "_pc")
	if d == null:
		d = GfxLibrary.movie(nm)
	if d != null:
		_run_init_actions(d)
	return d

func resolve_linkage(def: GfxMovieDef, linkage: String) -> Array:
	for imp in def.imports:
		if (imp[2] as String).to_lower() == linkage.to_lower():
			var other := _import_def(imp[0])
			if other != null and other.export_id(linkage) >= 0:
				return [other, other.export_id(linkage)]
	# every export of an imported library is reachable once the library is loaded
	# (GFx keeps the imported movie resident; instructional_buttons attaches button_<n>
	# icons it never imports by name)
	var seen := {}
	for imp in def.imports:
		var url: String = imp[0]
		if seen.has(url):
			continue
		seen[url] = true
		var other := _import_def(url)
		if other != null and other.export_id(linkage) >= 0:
			return [other, other.export_id(linkage)]
	# runtime shared libraries: movies already loaded into this view (the pause menu's
	# shared components serve the pages loaded into it)
	for nm in _imported_defs.keys():
		var d := GfxLibrary.movie(nm)
		if d != null and d != def and d.export_id(linkage) >= 0:
			return [d, d.export_id(linkage)]
	return []

## Object.registerClass(linkage, ctor) for a character (linkage names are case-insensitive).
func class_for(def: GfxMovieDef, id: int) -> AsFunction:
	for nm in def.exports.keys():
		if int(def.exports[nm]) != id:
			continue
		if vm.classes.has(nm):
			return vm.classes[nm]
		for k in vm.classes.keys():
			if (k as String).to_lower() == (nm as String).to_lower():
				return vm.classes[k]
	return null

## Texture of an external-image character (the movie's texture dictionary).
func char_texture(def: GfxMovieDef, id: int) -> Texture2D:
	var c: Variant = def.chars.get(id)
	if c == null or (c as Dictionary).get("t", "") != "img":
		return null
	var tex := GfxLibrary.texture(c["txd"], c["tex"])
	if tex == null:
		missing_textures["%s/%s" % [c["txd"], c["tex"]]] = true
	return tex

func resolve_draw_texture(def: GfxMovieDef, d: GfxDraw) -> Texture2D:
	if d.resolved:
		return d.texture
	d.resolved = true
	if d.kind == GfxDraw.Kind.BITMAP:
		d.texture = char_texture(def, d.img_id)
	elif d.kind == GfxDraw.Kind.GRADIENT:
		d.texture = GfxLibrary.file_texture(d.tex_rel)
	return d.texture

## <img src> in text and BitmapData.loadBitmap: "img://txd/tex", or a symbol
## exported by this movie or the font library (button icons).
func image_texture(def: GfxMovieDef, src: String) -> Texture2D:
	if src.begins_with("img://"):
		var p := src.substr(6).split("/")
		if p.size() >= 2:
			var t := GfxLibrary.texture(p[0], p[1])
			if t == null:
				missing_textures[src] = true
			return t
		return null
	if def != null and def.export_id(src) >= 0:
		return char_texture(def, def.export_id(src))
	for lib in GfxLibrary.font_libs:
		var ld := GfxLibrary.movie(lib)
		if ld != null and ld.export_id(src) >= 0:
			return char_texture(ld, ld.export_id(src))
	missing_textures[src] = true
	return null

func load_bitmap(linkage: String) -> Dictionary:
	var defs: Array = []
	if vm.cur_movie != null:
		defs.append(vm.cur_movie)
	defs.append(movie_def)
	for d in defs:
		var def: GfxMovieDef = d
		if def.export_id(linkage) >= 0:
			var id := def.export_id(linkage)
			var c: Dictionary = def.chars.get(id, {})
			if c.get("t", "") == "img":
				return {"tex": char_texture(def, id), "w": c.get("w", 0), "h": c.get("h", 0)}
	return {}

# ---------------------------------------------------------------------------
# MovieClipLoader / loadMovie

func load_clip(url: String, clip: GfxSprite, loader: Variant) -> void:
	_pending_loads.append([url, clip, loader])

func _process_loads() -> void:
	if _pending_loads.is_empty():
		return
	var loads := _pending_loads
	_pending_loads = []
	for l in loads:
		var url: String = l[0]
		var clip: GfxSprite = l[1]
		var loader: Variant = l[2]
		if clip.removed:
			continue
		var ok := false
		if url.begins_with("img://"):
			var tex := image_texture(clip.def, url)
			clip.unload_content()
			if tex != null:
				var s := GfxShapeInst.new()
				s.setup_bitmap(self, tex, float(tex.get_width()), float(tex.get_height()))
				s.name = "image"
				clip.add_child_at(s, 1)
				ok = true
		else:
			var d := GfxLibrary.movie(url.get_file().get_basename())
			if d != null:
				clip.unload_content()
				clip.setup(self, d, d.root)
				clip.def = d
				clip.cur = -1
				clip.constructed = false
				_run_init_actions(d)
				clip.init_timeline()
				# Flash's onLoadInit comes after the loaded movie's first frame ran: its frame script has made its
				# TIMELINE (the phone's streamed apps, app_numberpad: the iFruit reads applayer[app].TIMELINE there)
				run_queue()
				ok = true
			else:
				missing_textures[url] = true
		_notify_loader(loader, clip, ok)
		dirty = true
	run_queue()

func _notify_loader(loader: Variant, clip: GfxSprite, ok: bool) -> void:
	if not (loader is AsObject):
		return
	var nd: Variant = (loader as AsObject).native
	var listeners: Array = nd["listeners"] if nd is Dictionary and (nd as Dictionary).has("listeners") else [loader]
	var co := clip.as_object()
	for lst in listeners.duplicate():
		if ok:
			for ev in ["onLoadStart", "onLoadProgress", "onLoadComplete", "onLoadInit"]:
				if vm.get_member(lst, ev) is AsFunction:
					vm.call_method_on(lst, ev, [co, 1.0, 1.0] if ev == "onLoadProgress" else [co])
		else:
			if vm.get_member(lst, "onLoadError") is AsFunction:
				vm.call_method_on(lst, "onLoadError", [co, "URLNotFound"])
