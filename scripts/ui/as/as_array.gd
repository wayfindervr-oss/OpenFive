class_name AsArray
extends AsObject
## AS2 Array: dense items plus ordinary properties. Numeric member names map
## onto `items`; "length" reads/resizes.

var items: Array = []

func _init(p: AsObject = null, from: Array = []) -> void:
	if AsObject.leak_tracking:
		AsObject.leak_track.append(weakref(self))
	proto = p
	cls = "Array"
	items = from

static func index_of_name(name: String) -> int:
	if name.is_empty() or name.length() > 9:
		return -1
	var c := name.unicode_at(0)
	if c < 48 or c > 57:
		return -1
	if not name.is_valid_int():
		return -1
	if name.length() > 1 and c == 48:
		return -1
	return name.to_int()

func get_member(vm: Avm1, name: String, this_obj: Variant = null) -> Variant:
	if name == "length":
		return float(items.size())
	var i := index_of_name(name)
	if i >= 0:
		return items[i] if i < items.size() else null
	return super.get_member(vm, name, this_obj)

func set_member(vm: Avm1, name: String, value: Variant) -> void:
	if name == "length":
		var n := int(Avm1.to_number(value))
		if n >= 0 and n < 10000000:
			items.resize(n)
		return
	var i := index_of_name(name)
	if i >= 0:
		if i >= items.size():
			items.resize(i + 1)
		items[i] = value
		return
	super.set_member(vm, name, value)

func has_property(name: String) -> bool:
	if name == "length":
		return true
	var i := index_of_name(name)
	if i >= 0:
		return i < items.size()
	return super.has_property(name)

func delete_member(name: String) -> bool:
	var i := index_of_name(name)
	if i >= 0 and i < items.size():
		items[i] = null
		return true
	return super.delete_member(name)

func enum_names() -> Array:
	var out: Array = []
	for i in items.size():
		out.append(str(i))
	out.append_array(super.enum_names())
	return out
