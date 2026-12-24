class_name AsFunction
extends AsObject
## A callable AS2 value: either native (a Godot Callable taking
## (vm: Avm1, this: Variant, args: Array) -> Variant) or AVM1 bytecode
## (DefineFunction / DefineFunction2 body inside a movie's action block).

var fname: String = ""
var native_fn: Callable
var ops: Array = []            # the block's op list
var start: int = 0             # first op of the body
var end: int = 0               # one past the last op
var params: Array = []         # v1: [name...]; v2: [[register, name]...]
var v2 := false
var flags := 0
var reg_count := 4
var scope: Array = []          # captured scope chain (AsObjects)
var pool: Array = []           # constant pool at definition time
var movie: Variant = null      # GfxMovie the code belongs to
var target: Variant = null     # timeline (GfxSprite) the function was defined on
## A constructor of a native class creates instances through this (optional).
var native_ctor: Callable
## The native AVM1 core's half of a bytecode function (Avm1FnData: block, scope chain, pool), when it made it
var native_data: Variant = null

func is_native() -> bool:
	return native_fn.is_valid()

func type_name() -> String:
	return "function"

## Stability round 18: a DefineFunction's `prototype` object is made on first use. Made up front, prototype.constructor
## -> function -> prototype was a reference cycle (RefCounted: never freed) that also held the function's scope chain
## (its activation, the locals and whatever they referenced): every function expression evaluated at run time leaked
## (minimap.gfx's tweens, two per bar update: ~21 objects a frame while the health bar moved). The base is the VM's
## Object.prototype; null once made (or once a script set `prototype` itself).
var lazy_proto_base: AsObject = null

func _materialize_proto() -> void:
	var base := lazy_proto_base
	lazy_proto_base = null
	if props.has("prototype"):
		return
	var p := AsObject.new(base)
	p.props["constructor"] = self
	p.dont_enum["constructor"] = true
	props["prototype"] = p
	dont_enum["prototype"] = true

func get_member(vm: Avm1, name: String, this_obj: Variant = null) -> Variant:
	if lazy_proto_base != null and name == "prototype":
		_materialize_proto()
	return super(vm, name, this_obj)

func find_owner(name: String) -> AsObject:
	if lazy_proto_base != null and name == "prototype":
		_materialize_proto()
	return super(name)

func set_member(vm: Avm1, name: String, value: Variant) -> void:
	if lazy_proto_base != null and name == "prototype":
		lazy_proto_base = null
	super(vm, name, value)

func delete_member(name: String) -> bool:
	if lazy_proto_base != null and name == "prototype":
		_materialize_proto()
	return super(name)
