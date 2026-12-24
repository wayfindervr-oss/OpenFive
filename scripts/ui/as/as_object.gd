class_name AsObject
extends RefCounted
## An ActionScript 2 object (AVM1). Values in our VM are Godot Variants:
## undefined = null (TYPE_NIL), AS null = Avm1.NULL (a sentinel object),
## numbers = float, strings = String, booleans = bool, objects = AsObject.
##
## Property lookup follows the __proto__ chain; addProperty() accessors are
## [getter, setter] pairs. Display-backed objects (movie clips, text fields)
## extend this and override get_member()/set_member().

var props: Dictionary = {}
var proto: AsObject = null
var accessors: Dictionary = {}
var dont_enum: Dictionary = {}
var read_only: Dictionary = {}
var cls: String = "Object"
## for objects created by `new C`: C (instanceof, constructor checks)
var constructed_by: AsObject = null
## Native payload for built-in classes (Date, Color, TextFormat ...).
var native: Variant = null

## Memory round 2 (10-31), diagnostic (probe_memleak): with leak_tracking on, every AS object and display object made
## is listed weakly in leak_track (what a freed movie left behind, by class)
static var leak_tracking := false
static var leak_track: Array = []

func _init(p: AsObject = null) -> void:
	if leak_tracking:
		leak_track.append(weakref(self))
	proto = p

## Finds where `name` lives along the chain: returns the owning object or null.
func find_owner(name: String) -> AsObject:
	var o: AsObject = self
	var guard := 0
	while o != null and guard < 64:
		if o.props.has(name) or o.accessors.has(name):
			return o
		o = o.proto
		guard += 1
	return null

func has_property(name: String) -> bool:
	if name == "__proto__":
		return proto != null
	return find_owner(name) != null

## `this_obj` receives accessor calls (the original receiver of the lookup).
func get_member(vm: Avm1, name: String, this_obj: Variant = null) -> Variant:
	if name == "__proto__":
		return proto
	var o: AsObject = self
	var guard := 0
	while o != null and guard < 64:
		if o.props.has(name):
			return o.props[name]
		if o.accessors.has(name):
			var acc: Array = o.accessors[name]
			if acc[0] is AsFunction:
				return vm.call_function(acc[0], self if this_obj == null else this_obj, [])
			return null
		o = o.proto
		guard += 1
	return null

func set_member(vm: Avm1, name: String, value: Variant) -> void:
	if (name == "onEnterFrame" or name == "__proto__") and vm != null:
		vm.enter_epoch += 1   # (perf round 72 (8): the onEnterFrame index)
	if name == "__proto__":
		proto = value if value is AsObject else null
		return
	if read_only.has(name):
		return
	# an accessor anywhere on the chain intercepts the write
	if not props.has(name):
		var o: AsObject = self
		var guard := 0
		while o != null and guard < 64:
			if o.accessors.has(name):
				var acc: Array = o.accessors[name]
				if acc[1] is AsFunction:
					vm.call_function(acc[1], self, [value])
				return
			if o.props.has(name):
				break
			o = o.proto
			guard += 1
	props[name] = value

func delete_member(name: String) -> bool:
	if props.has(name):
		props.erase(name)
		return true
	if accessors.has(name):
		accessors.erase(name)
		return true
	return false

## Enumerable names (for..in): own first, then the chain, without duplicates.
func enum_names() -> Array:
	var out: Array = []
	var seen := {}
	var o: AsObject = self
	var guard := 0
	while o != null and guard < 64:
		for k in o.props.keys():
			if not seen.has(k) and not o.dont_enum.has(k):
				seen[k] = true
				out.append(k)
		for k in o.accessors.keys():
			if not seen.has(k) and not o.dont_enum.has(k):
				seen[k] = true
				out.append(k)
		o = o.proto
		guard += 1
	return out

func is_instance_of(ctor: AsObject, vm: Avm1) -> bool:
	if ctor == null:
		return false
	var p: Variant = ctor.get_member(vm, "prototype")
	if not (p is AsObject):
		return false
	var o: AsObject = proto
	var guard := 0
	while o != null and guard < 64:
		if o == p:
			return true
		# implemented interfaces (ImplementsOp)
		if o.native is Dictionary and (o.native as Dictionary).has("__implements"):
			for itf in o.native["__implements"]:
				if itf == ctor:
					return true
		o = o.proto
		guard += 1
	return false

## Display-backed objects return their clip/text field; plain objects null.
func display() -> Variant:
	return null

func type_name() -> String:
	return "object"
