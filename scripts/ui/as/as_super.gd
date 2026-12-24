class_name AsSuper
extends AsObject
## The `super` value inside a method: member lookups start one prototype
## above the prototype the running method was found on (`level`); calling it
## runs that level's __constructor__ (set by the Extends action) on `this`.

var this_obj: Variant
var level: AsObject

func _init(p_this: Variant = null, p_level: AsObject = null) -> void:
	if AsObject.leak_tracking:
		AsObject.leak_track.append(weakref(self))
	this_obj = p_this
	level = p_level
	cls = "Super"

func super_constructor(vm: Avm1) -> Variant:
	if level == null:
		return null
	return level.get_member(vm, "__constructor__")

## [function or value, owner prototype]
func find(vm: Avm1, name: String) -> Array:
	if level == null:
		return [null, null]
	var o: AsObject = level.proto
	var guard := 0
	while o != null and guard < 64:
		if o.props.has(name):
			return [o.props[name], o]
		if o.accessors.has(name):
			var acc: Array = o.accessors[name]
			return [vm.call_function(acc[0], this_obj, []) if acc[0] is AsFunction else null, o]
		o = o.proto
		guard += 1
	return [null, null]

func get_member(vm: Avm1, name: String, _this_obj: Variant = null) -> Variant:
	return find(vm, name)[0]

func set_member(vm: Avm1, name: String, value: Variant) -> void:
	if this_obj is AsObject:
		(this_obj as AsObject).set_member(vm, name, value)

func has_property(name: String) -> bool:
	return level != null and level.proto != null and level.proto.has_property(name)
