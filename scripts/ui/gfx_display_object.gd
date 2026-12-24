class_name GfxDisplayObject
extends RefCounted
## Base of everything on a Scaleform display list (SWF display model):
## a character instance at a depth inside a parent sprite, with a matrix,
## a colour transform, a name and an ActionScript object.

const DEPTH_OFFSET := 16384     # AS depth = SWF depth - 16384

var player: Variant = null       # GfxPlayer

func _init() -> void:
	if AsObject.leak_tracking:
		AsObject.leak_track.append(weakref(self))
var def: GfxMovieDef = null
var char_id := -1
var parent: GfxSprite = null
var depth := 0
var name := "":
	set(v):
		# (perf round 72 (8): a child named onEnterFrame is what its parent's onEnterFrame lookup finds first)
		if (v == "onEnterFrame" or name == "onEnterFrame") and v != name and player is GfxPlayer:
			(player as GfxPlayer).vm.enter_epoch += 1
		name = v
var matrix := Transform2D.IDENTITY
var cxform := GfxCxform.new()
var visible := true
var clip_depth := 0
var ratio := 0
var from_timeline := false
var born_frame := -1
var script_locked := false
var as_obj: AsObject = null
var mask_clip: GfxDisplayObject = null     # setMask
var is_mask_of: GfxDisplayObject = null
var removed := false
var blend_mode := 0
var filters: Array = []
var scale9: Variant = null                 # Rect2 when a scaling grid applies
# AS2 keeps rotation/scale separately so repeated sets do not drift
var _rot := 0.0
var _sx := 1.0
var _sy := 1.0
var _skew := 0.0
var _decomp := false

func as_object() -> AsObject:
	if as_obj == null:
		as_obj = _make_as_object()
		if player is GfxPlayer:
			(player as GfxPlayer).vm.enter_epoch += 1   # (a clip without one is never looked up: perf round 72 (8))
	return as_obj

func _make_as_object() -> AsObject:
	var o := AsClip.new(player.vm.object_proto if player else null)
	o.target = self
	return o

func root_clip() -> GfxSprite:
	var o: GfxDisplayObject = self
	while o.parent != null and not o.is_level_root():
		o = o.parent
	return o as GfxSprite

func is_level_root() -> bool:
	return false

func target_path() -> String:
	if parent == null or is_level_root():
		return "_level%d" % (self.level if "level" in self else 0)
	return parent.target_path() + "." + name

func world_matrix() -> Transform2D:
	var m := matrix
	var p := parent
	while p != null:
		m = p.matrix * m
		p = p.parent
	return m

func get_matrix() -> Transform2D:
	return matrix

func set_matrix(m: Transform2D) -> void:
	var was := matrix
	matrix = m
	_decomp = false
	script_locked = true
	if not skip_same or m != was:
		mark_dirty()

## One of this object's own display properties changed (matrix, colour transform, visibility, blend mode, mask, ...):
## the movie is dirty unless the change cannot show (perf round 72 (8): below a hidden clip, or not on the display list).
func mark_dirty() -> void:
	if player != null and not player.dirty and (not hidden_skip or _shows(self, false)):
		player.dirty = true
		if trace_marks:
			player.mark_log.append([target_path(), "own"])

## What this object draws itself changed (its children, drawing, text, frame): as mark_dirty, and the object itself
## has to be visible too.
func mark_content() -> void:
	if player != null and not player.dirty and (not hidden_skip or _shows(self, true)):
		player.dirty = true
		if trace_marks:
			player.mark_log.append([target_path(), "content"])

## Perf round 72 on High (8): a display property set to the value it already holds changes nothing drawn and leaves the
## movie clean (the radar's ability-bar glow sets its _alpha every movie frame, mostly to the same value). The state
## written is the same either way. QC_GFX_SKIP_SAME=0: every set marks, as before (the native core reads it too).
static var skip_same := OS.get_environment("QC_GFX_SKIP_SAME") != "0"

## (checks) every mark that dirtied a clean movie goes to its player's mark_log: [clip path, "own" | "content"]
static var trace_marks := false

## Perf round 72 on High (8): a change below a hidden clip draws nothing, so it does not dirty the movie (the minimap's
## hidden playing airBarRed / wantedOverlaySP, the weapon HUD's hidden wheel). Conservative where the renderer reads
## past visibility: a mask's geometry (setMask masks and timeline clip-depth masks draw their whole subtree whatever its
## visibility; an ancestor of a setMask mask moves it). QC_GFX_HIDDEN_MARK=1: every mark dirties the movie, as before.
static var hidden_skip := OS.get_environment("QC_GFX_HIDDEN_MARK") != "1"

## Whether a change at `o` can change the movie's render: `o_vis`, whether o's own visibility counts (a change to its
## own properties shows when its parent chain shows, even while it is hidden: its visibility may be what changed).
static func _shows(o: GfxDisplayObject, o_vis: bool) -> bool:
	var start := o
	var hidden := o_vis and not o.visible
	while true:
		if o.is_mask_of != null:
			return true          # a setMask mask: its geometry counts, visible or not
		if o.clip_depth > 0:
			# a timeline mask draws its subtree's geometry whatever that subtree's visibility (if it is visible itself)
			hidden = (o_vis or o != start) and not o.visible
		var p := o.parent
		if p == null:
			if not o.is_level_root():
				return false     # not on the display list (attaching it marks its new parent)
			break
		o = p
		if not o.visible:
			hidden = true
	if not hidden:
		return true
	# hidden: still counts when it is an ancestor of a setMask mask (the mask's world matrix reads its parent chain)
	var masks: Array = start.player.mask_objs if start.player is GfxPlayer else []
	for m in masks:
		var q: GfxDisplayObject = (m as GfxDisplayObject).parent
		while q != null:
			if q == start:
				return true
			q = q.parent
	return false

func local_bounds() -> Rect2:
	return Rect2()

## Bounds in the parent's space (transformed local bounds).
func bounds_in(space: Transform2D) -> Rect2:
	var b := local_bounds()
	if b.size == Vector2.ZERO and b.position == Vector2.ZERO:
		return Rect2(space * matrix.origin, Vector2.ZERO)
	var m := space * matrix
	var p0 := m * b.position
	var r := Rect2(p0, Vector2.ZERO)
	r = r.expand(m * Vector2(b.end.x, b.position.y))
	r = r.expand(m * Vector2(b.position.x, b.end.y))
	r = r.expand(m * b.end)
	return r

func _ensure_decomp() -> void:
	if _decomp:
		return
	_sx = Vector2(matrix.x.x, matrix.x.y).length()
	_sy = Vector2(matrix.y.x, matrix.y.y).length()
	if matrix.determinant() < 0.0:
		_sy = -_sy
	_rot = atan2(matrix.x.y, matrix.x.x)
	var yang := atan2(-matrix.y.x, matrix.y.y) if _sy >= 0 else atan2(matrix.y.x, -matrix.y.y)
	_skew = yang - _rot
	_decomp = true

func _recompose() -> void:
	var was := matrix
	var o := matrix.origin
	matrix = Transform2D(Vector2(_sx * cos(_rot), _sx * sin(_rot)),
		Vector2(-_sy * sin(_rot + _skew), _sy * cos(_rot + _skew)), o)
	if not skip_same or matrix != was:
		mark_dirty()

func get_xscale() -> float:
	_ensure_decomp()
	return _sx * 100.0

func get_yscale() -> float:
	_ensure_decomp()
	return _sy * 100.0

func get_rotation() -> float:
	_ensure_decomp()
	var d := rad_to_deg(_rot)
	d = fmod(d + 180.0, 360.0)
	if d < 0:
		d += 360.0
	return d - 180.0

func set_xscale(v: float) -> void:
	_ensure_decomp()
	_sx = v / 100.0
	script_locked = true
	_recompose()

func set_yscale(v: float) -> void:
	_ensure_decomp()
	_sy = v / 100.0
	script_locked = true
	_recompose()

func set_rotation(deg: float) -> void:
	_ensure_decomp()
	_rot = deg_to_rad(deg)
	script_locked = true
	_recompose()

func get_x() -> float:
	return matrix.origin.x

func get_y() -> float:
	return matrix.origin.y

func set_x(v: float) -> void:
	if is_nan(v):
		return
	var was := matrix.origin.x
	matrix.origin.x = v
	script_locked = true
	if not skip_same or matrix.origin.x != was:
		mark_dirty()

func set_y(v: float) -> void:
	if is_nan(v):
		return
	var was := matrix.origin.y
	matrix.origin.y = v
	script_locked = true
	if not skip_same or matrix.origin.y != was:
		mark_dirty()

func get_width() -> float:
	return bounds_in(Transform2D.IDENTITY).size.x

func get_height() -> float:
	return bounds_in(Transform2D.IDENTITY).size.y

func set_width(v: float) -> void:
	var b := local_bounds()
	if b.size.x <= 0.0:
		return
	_ensure_decomp()
	var cur := get_width()
	if cur <= 0.0:
		_sx = v / b.size.x
	else:
		_sx = _sx * v / cur
	script_locked = true
	_recompose()

func set_height(v: float) -> void:
	var b := local_bounds()
	if b.size.y <= 0.0:
		return
	_ensure_decomp()
	var cur := get_height()
	if cur <= 0.0:
		_sy = v / b.size.y
	else:
		_sy = _sy * v / cur
	script_locked = true
	_recompose()

## Called when the object leaves the display list.
func on_removed() -> void:
	removed = true
	if as_obj != null and player != null:
		var f: Variant = as_obj.get_member(player.vm, "onUnload")
		if f is AsFunction:
			player.vm.call_function(f, as_obj, [])
	_release_refs()

## Stability round 18: display objects are RefCounted, and a removed one sat in reference cycles that kept it (its
## AS object, its subtree, its shapes and cxforms) alive for good: the AS object's `target` <-> `as_obj`, a mask's
## `mask_clip` <-> `is_mask_of`, the player's clip-event table. Every timeline loop that removes and re-places a child
## (the radar's main_map components, minimap's airBarRed / wantedOverlaySP) leaked them: the headset's Player/HudRadar
## +75 objects/s. A removed object never comes back (nothing clears `removed`), so its outgoing links go: an AS
## reference that outlives it keeps the AsClip, whose `target` still answers with the removed clip.
func _release_refs() -> void:
	# (only this object's own links: a live partner keeps its field, which the renderer already ignores while
	# `removed`, so nothing drawn changes; the cycle is broken from this side)
	# AS2 holds clips by target path: a removed clip's dynamic properties are gone (`mc.foo` reads undefined after
	# removeMovieClip). Clearing them breaks the AS-side cycles through the clip (minimap.gfx's tween <->
	# TSLContainerMC.tweenStarUpdateRef: two per bar update)
	if as_obj != null:
		as_obj.props.clear()
	as_obj = null
	mask_clip = null
	is_mask_of = null
	if player is GfxPlayer:
		(player as GfxPlayer).forget_clip(self)

func advance_frame() -> void:
	pass
