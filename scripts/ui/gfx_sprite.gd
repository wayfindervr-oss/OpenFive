class_name GfxSprite
extends GfxDisplayObject
## A movie clip: a timeline of display-list commands and frame actions, its
## children (sorted by depth), the drawing API and dynamically created clips.
## Timeline semantics follow the SWF spec ("The display list", PlaceObject2/
## RemoveObject2, ShowFrame) plus Flash's documented AS2 goto behaviour.

var sprite: Dictionary = {}
var frames: Array = []
var labels: Dictionary = {}
var total := 1
## (main-thread round 5, 11-11: `cur` and `playing` tell the player when a write changes whether this clip's timeline
## advances: GfxPlayer.adv_epoch)
var cur := -1:
	set(v):
		if (v >= 0) != (cur >= 0):
			_adv_touch()
		cur = v
var playing := true:
	set(v):
		if v != playing:
			playing = v
			_adv_touch()
var children: Array = []
var level := 0
var level_root := false
var graphics: GfxGraphics = null
var enabled := true
var class_ctor: AsFunction = null
var constructed := false
var lock_root := false
var hit_area: GfxDisplayObject = null
## Engine-side content drawn under the clip's children (the game's radar map
## layer): func(renderer: GfxRenderer, world: Transform2D, cxform: GfxCxform).
var custom_draw: Callable
## Perf round 72 on High (8): bumped on every change of the display list in this clip's subtree (a child added, removed
## or moved, here or below): the onEnterFrame index (Avm1Native) re-checks a subtree only when it moved.
var sub_gen := 0

func _adv_touch() -> void:
	if player is GfxPlayer:
		(player as GfxPlayer).adv_epoch += 1

func _tree_changed() -> void:
	_adv_touch()
	var s: GfxSprite = self
	while s != null:
		s.sub_gen += 1
		s = s.parent

func is_level_root() -> bool:
	return level_root

func setup(p_player: Variant, p_def: GfxMovieDef, p_sprite: Dictionary) -> void:
	player = p_player
	def = p_def
	sprite = p_sprite
	frames = sprite.get("frames", [])
	labels = sprite.get("labels", {})
	total = max(int(sprite.get("n", 1)), 1)
	_adv_touch()

func _make_as_object() -> AsObject:
	var o := AsClip.new(player.vm.movieclip_proto)
	o.target = self
	o.cls = "MovieClip"
	return o

# ---------------------------------------------------------------------------
# children

func child_at(d: int) -> GfxDisplayObject:
	var i := _find_depth(d)
	if i < children.size() and (children[i] as GfxDisplayObject).depth == d:
		return children[i]
	return null

func _find_depth(d: int) -> int:
	var lo := 0
	var hi := children.size()
	while lo < hi:
		var mid := (lo + hi) >> 1
		if (children[mid] as GfxDisplayObject).depth < d:
			lo = mid + 1
		else:
			hi = mid
	return lo

func add_child_at(o: GfxDisplayObject, d: int) -> void:
	var old := child_at(d)
	if old != null:
		remove_child(old)
	o.depth = d
	o.parent = self
	children.insert(_find_depth(d), o)
	_tree_changed()
	mark_content()

func remove_child(o: GfxDisplayObject) -> void:
	var i := children.find(o)
	if i >= 0:
		children.remove_at(i)
	o.parent = null
	_removed_tree(o)
	_tree_changed()
	mark_content()

func _removed_tree(o: GfxDisplayObject) -> void:
	if o is GfxSprite:
		for c in (o as GfxSprite).children:
			_removed_tree(c)
	if o.is_mask_of != null and player != null:
		player.dirty = true   # (a setMask mask leaves: what it masked draws unmasked, wherever that is)
	o.on_removed()
	# stability round 18: the removed subtree's child -> parent links closed a cycle with the parent's `children`
	# (RefCounted: never freed); the subtree stays reachable from its removed root
	if o is GfxSprite:
		for c in (o as GfxSprite).children:
			(c as GfxDisplayObject).parent = null

func child_by_name(nm: String) -> GfxDisplayObject:
	for c in children:
		if (c as GfxDisplayObject).name == nm:
			return c
	return null

func next_highest_depth() -> int:
	var mx := DEPTH_OFFSET - 1
	for c in children:
		mx = max(mx, (c as GfxDisplayObject).depth)
	return mx + 1

# ---------------------------------------------------------------------------
# timeline

## Builds frame 1 (children first, then the class constructor) and queues
## the frame's actions. Called once when the clip enters the display list.
func init_timeline() -> void:
	if cur >= 0:
		return
	_enter_frame_forward(0)
	cur = 0
	construct_class()

## Object.registerClass: the clip's __proto__ becomes the class prototype as soon as it exists
## (before attachMovie's init object is copied and before the constructor runs).
func apply_class_proto() -> void:
	if class_ctor == null and player != null and def != null and char_id >= 0:
		class_ctor = player.class_for(def, char_id)
	if class_ctor != null:
		var o := as_object()
		var p: Variant = class_ctor.get_member(player.vm, "prototype")
		if p is AsObject:
			o.proto = p
			player.vm.enter_epoch += 1   # (perf round 72 (8): the onEnterFrame index)
		o.props["__constructor__"] = class_ctor
		o.dont_enum["__constructor__"] = true

func construct_class() -> void:
	if constructed:
		return
	constructed = true
	apply_class_proto()
	var o := as_object()
	if class_ctor != null:
		var p: Variant = class_ctor.get_member(player.vm, "prototype")
		player.vm.call_function(class_ctor, o, [], p if p is AsObject else null)
	player.queue_event(self, "onLoad")

func _queue_frame_actions(fi: int) -> void:
	if fi < 0 or fi >= frames.size():
		return
	var f: Dictionary = frames[fi]
	if f.has("a"):
		for b in f["a"]:
			player.queue_actions(self, def, int(b))

func _enter_frame_forward(fi: int) -> void:
	_queue_frame_actions(fi)
	if fi < frames.size():
		for cmd in (frames[fi] as Dictionary).get("c", []):
			_apply_cmd(cmd, fi)

func _apply_cmd(cmd: Dictionary, fi: int) -> void:
	var d := int(cmd["d"])
	if cmd.has("rm"):
		var ex := child_at(d)
		if ex != null:
			remove_child(ex)
		return
	var existing := child_at(d)
	var has_id := cmd.has("id")
	if cmd.has("mv"):
		if existing == null:
			if not has_id:
				return
			existing = _create_timeline_child(cmd, fi)
			if existing == null:
				return
		elif has_id and existing.char_id != int(cmd["id"]):
			var keep_m := existing.matrix
			var keep_cx := existing.cxform
			var keep_name := existing.name
			var keep_born := existing.born_frame
			var n := _create_timeline_child(cmd, keep_born)
			if n == null:
				return
			n.matrix = keep_m
			n.cxform = keep_cx
			if not cmd.has("nm"):
				n.name = keep_name
			existing = n
		_apply_props(existing, cmd)
		return
	if not has_id:
		return
	var o := _create_timeline_child(cmd, fi)
	if o != null:
		_apply_props(o, cmd)

func _create_timeline_child(cmd: Dictionary, fi: int) -> GfxDisplayObject:
	var o: GfxDisplayObject = player.create_instance(def, int(cmd["id"]))
	if o == null:
		return null
	o.from_timeline = true
	o.born_frame = fi
	if cmd.has("nm"):
		o.name = cmd["nm"]
	else:
		o.name = player.auto_name()
	add_child_at(o, int(cmd["d"]))
	_apply_props(o, cmd)
	if cmd.has("ca"):
		player.attach_clip_actions(o, def, cmd["ca"])
	if o is GfxSprite:
		(o as GfxSprite).init_timeline()
	elif o is GfxTextField:
		(o as GfxTextField).bind_variable()
	return o

func _apply_props(o: GfxDisplayObject, cmd: Dictionary) -> void:
	if not o.script_locked:
		if cmd.has("mx"):
			o.matrix = cmd["mx"]
			o._decomp = false
		if cmd.has("cxf"):
			o.cxform = (cmd["cxf"] as GfxCxform).copy()
	if cmd.has("r"):
		o.ratio = int(cmd["r"])
	if cmd.has("nm"):
		o.name = cmd["nm"]
	if cmd.has("cd"):
		o.clip_depth = int(cmd["cd"])
	if cmd.has("bm"):
		o.blend_mode = int(cmd["bm"])
	if cmd.has("fl"):
		o.filters = cmd["fl"]
	if cmd.has("vis"):
		o.visible = int(cmd["vis"]) != 0
	o.mark_dirty()

## State of the timeline at frame fi: depth -> merged command (+ "born").
func _state_at(fi: int) -> Dictionary:
	var st := {}
	for i in range(0, min(fi + 1, frames.size())):
		for cmd in (frames[i] as Dictionary).get("c", []):
			var c: Dictionary = cmd
			var d := int(c["d"])
			if c.has("rm"):
				st.erase(d)
				continue
			if c.has("mv"):
				if not st.has(d):
					if c.has("id"):
						var n := c.duplicate()
						n["born"] = i
						st[d] = n
					continue
				var e: Dictionary = st[d]
				if c.has("id") and int(c["id"]) != int(e.get("id", -1)):
					e["id"] = c["id"]
					e["born"] = e.get("born", i)
				for k in c.keys():
					if k != "mv" and k != "d":
						e[k] = c[k]
			elif c.has("id"):
				var n2 := c.duplicate()
				n2["born"] = i
				st[d] = n2
	return st

func _seek(target: int) -> void:
	if target == cur:
		return
	if target > cur and cur >= 0:
		for i in range(cur + 1, target + 1):
			if i == target:
				_enter_frame_forward(i)
			elif i < frames.size():
				for cmd in (frames[i] as Dictionary).get("c", []):
					_apply_cmd(cmd, i)
		cur = target
		return
	# backwards: reconcile with the state at the target frame
	var st := _state_at(target)
	for c in children.duplicate():
		var o: GfxDisplayObject = c
		if not o.from_timeline or o.depth >= DEPTH_OFFSET:
			continue
		var want: Variant = st.get(o.depth)
		if want == null or int(want.get("id", -1)) != o.char_id or int(want.get("born", -1)) != o.born_frame:
			remove_child(o)
	_queue_frame_actions(target)
	for d in st.keys():
		var want: Dictionary = st[d]
		var o := child_at(int(d))
		if o == null:
			var cmd := want.duplicate()
			cmd.erase("mv")
			var n := _create_timeline_child(cmd, int(want["born"]))
			if n != null:
				_apply_props(n, want)
		elif o.from_timeline:
			_apply_props(o, want)
	cur = target

func goto_frame(f1: int, play_it: bool) -> void:
	playing = play_it
	var t := clampi(f1 - 1, 0, total - 1)
	if cur < 0:
		init_timeline()
	_seek(t)
	if GfxPlayer.calls_dirty:
		mark_dirty()   # (perf round 72 (8): the frame's display-list commands mark; QC_GFX_CALL_DIRTY=1: always)

func goto_label(lbl: String, play_it: bool) -> void:
	if labels.has(lbl):
		goto_frame(int(labels[lbl]) + 1, play_it)
	elif lbl.is_valid_int():
		goto_frame(lbl.to_int(), play_it)
	else:
		playing = play_it

func call_frame(f: Variant) -> void:
	var fi := -1
	if typeof(f) == TYPE_STRING and labels.has(f):
		fi = int(labels[f])
	else:
		fi = int(Avm1.to_number(f)) - 1
	if fi >= 0 and fi < frames.size():
		var fr: Dictionary = frames[fi]
		for b in fr.get("a", []):
			player.vm.run_timeline(def.block(int(b)), self, def)

func play() -> void:
	playing = true

func stop() -> void:
	playing = false

func next_frame() -> void:
	goto_frame(cur + 2, false)

func prev_frame() -> void:
	goto_frame(cur, false)

func advance_frame() -> void:
	if playing and total > 1 and cur >= 0:
		var nxt := cur + 1
		if nxt >= total:
			nxt = 0
		_seek(nxt)
		if GfxPlayer.calls_dirty:
			mark_dirty()

# ---------------------------------------------------------------------------
# bounds

func local_bounds() -> Rect2:
	var r := Rect2()
	var first := true
	for c in children:
		var o: GfxDisplayObject = c
		if not o.visible and false:
			continue
		var b := o.bounds_in(Transform2D.IDENTITY)
		if b.size == Vector2.ZERO and not (o is GfxSprite):
			continue
		if o is GfxSprite and (o as GfxSprite).children.is_empty() and (o as GfxSprite).graphics == null:
			continue
		if first:
			r = b
			first = false
		else:
			r = r.merge(b)
	if graphics != null:
		var gb := graphics.bounds()
		if gb.size != Vector2.ZERO:
			r = gb if first else r.merge(gb)
	return r

# ---------------------------------------------------------------------------
# dynamic clips

func attach_movie(linkage: String, nm: String, d: int, init: Variant) -> GfxSprite:
	var id: int = def.export_id(linkage)
	var mdef := def
	if id < 0:
		# exports of imported movies (e.g. MINIMAP.swf symbols) are resolved by the player
		var r: Array = player.resolve_linkage(def, linkage)
		if r.is_empty():
			player.vm.error("attachMovie: no symbol " + linkage)
			return null
		mdef = r[0]
		id = r[1]
	var o: GfxDisplayObject = player.create_instance(mdef, id)
	if not (o is GfxSprite):
		return null
	var s: GfxSprite = o
	s.name = nm
	add_child_at(s, d)
	s.apply_class_proto()
	# Flash order: frame 1's display list is placed, then the init object is copied
	# (so _width/_height in it scale real content), then the class constructor runs.
	s._enter_frame_forward(0)
	s.cur = 0
	if init is AsObject:
		var so := s.as_object()
		for k in (init as AsObject).enum_names():
			so.set_member(player.vm, k, (init as AsObject).get_member(player.vm, k))
	s.construct_class()
	return s

func create_empty(nm: String, d: int) -> GfxSprite:
	var s := GfxSprite.new()
	s.setup(player, def, {"n": 1, "frames": [], "labels": {}})
	s.name = nm
	add_child_at(s, d)
	s.cur = 0
	s.constructed = true
	return s

func duplicate_clip(nm: String, as_depth: int) -> GfxSprite:
	if parent == null:
		return null
	var s: GfxDisplayObject = player.create_instance(def, char_id)
	if not (s is GfxSprite):
		return null
	var c: GfxSprite = s
	c.name = nm
	c.matrix = matrix
	c.cxform = cxform.copy()
	parent.add_child_at(c, as_depth + DEPTH_OFFSET)
	c.init_timeline()
	return c

func remove_clip() -> void:
	if parent != null and depth >= DEPTH_OFFSET:
		parent.remove_child(self)

func unload_content() -> void:
	for c in children.duplicate():
		remove_child(c)
	graphics = null
	mark_content()

func swap_depths(target: Variant) -> void:
	if parent == null:
		return
	var p := parent
	var d2 := 0
	var other: GfxDisplayObject = null
	if target is GfxDisplayObject:
		other = target
		d2 = other.depth
	else:
		d2 = int(Avm1.to_number(target)) + DEPTH_OFFSET
		other = p.child_at(d2)
	var d1 := depth
	p.children.erase(self)
	if other != null:
		p.children.erase(other)
		other.depth = d1
		p.children.insert(p._find_depth(d1), other)
	depth = d2
	p.children.insert(p._find_depth(d2), self)
	p._tree_changed()
	from_timeline = false
	mark_dirty()
