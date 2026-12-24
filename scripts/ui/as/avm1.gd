class_name Avm1
extends RefCounted
## ActionScript 1/2 virtual machine (AVM1), clean-room from Adobe's public
## "SWF File Format Specification" (v19, chapter 5 "Actions") and ECMA-262
## 3rd edition for the value conversions. One VM per top-level Scaleform
## movie: it owns `_global`, the built-in classes and the timers.
##
## Op lists come from converter/gta5/gfx_export.py (byte offsets already
## resolved to op indices). See as_object.gd for the value representation.

const MAX_STEPS := 4000000
const MAX_DEPTH := 200

static var NULL: RefCounted = RefCounted.new()

var global: AsObject
var object_proto: AsObject
var function_proto: AsObject
var array_proto: AsObject
var string_proto: AsObject
var number_proto: AsObject
var boolean_proto: AsObject
var movieclip_proto: AsObject
var textfield_proto: AsObject
var textformat_ctor: AsFunction
var classes: Dictionary = {}       # registerClass: linkage name -> AsFunction
var host: Variant = null           # GfxPlayer: roots, levels, external calls, textures
var throwing := false
var thrown: Variant = null
var steps := 0
var depth := 0
var errors: PackedStringArray = []
var trace_log: PackedStringArray = []
var start_msec := Time.get_ticks_msec()
var rng := RandomNumberGenerator.new()
var cur_movie: Variant = null      # GfxMovieDef of the running code
var _timers: Dictionary = {}       # id -> [target, fn (AsFunction or method name), ms, args, repeat, due]
## Perf round 72 on High (8): the onEnterFrame index's epoch (Avm1Native's indexed frame walk keeps, per clip, whether
## its subtree has a handler; it trusts that only while this is unchanged). Bumped by everything that can change what an
## onEnterFrame lookup finds anywhere in this VM: a set / delete of a member named onEnterFrame on any object, any
## __proto__ change or class prototype (registerClass), a clip's AS object made, a display object named onEnterFrame
## (named or renamed), clip events attached or forgotten. Tree changes are the clips' own `sub_gen` (GfxSprite).
var enter_epoch := 0
## an addProperty accessor named onEnterFrame exists (its getter runs on every lookup): no index in this VM
var enter_noindex := false
var _next_timer := 1

class Frame:
	var scope: Array = []          # outermost first
	var regs: Array = []
	var pool: Array = []
	var this_obj: Variant = null
	var target: Variant = null     # GfxSprite the code runs on (tell target)
	var orig_target: Variant = null
	var fn: AsFunction = null
	var args: Array = []
	var home: AsObject = null      # prototype the running method was found on (super)
	var returned := false
	var ret: Variant = null
	var movie: Variant = null

func _init(p_host: Variant = null) -> void:
	host = p_host
	AsGlobals.install(self)
	if use_native():
		_native = ClassDB.instantiate("Avm1Native")
		_native.setup(self, {"NULL": NULL, "AsObject": AsObject, "AsArray": AsArray, "AsFunction": AsFunction,
			"AsSuper": AsSuper, "AsClip": AsClip, "GfxSprite": GfxSprite, "GfxTextField": GfxTextField,
			"GfxDisplayObject": GfxDisplayObject})

## The interpreter core as a GDExtension (scripts/ui/as/native, Avm1Native): the same semantics as run() below, which
## stays the reference and the fallback (QC_NATIVE_AVM1=0, or no library for the platform). Every entry point
## (run_timeline, call_function, construct, call_method_on) hands over to it; objects stay these GDScript classes.
var _native: Variant = null
static var _use_native: int = -1

static func use_native() -> bool:
	if _use_native < 0:
		_use_native = 1 if OS.get_environment("QC_NATIVE_AVM1") != "0" and ClassDB.class_exists("Avm1Native") else 0
		if _use_native == 0 and OS.get_environment("QC_NATIVE_AVM1") != "0":
			print("[avm1] GDScript interpreter (no Avm1Native library for %s: scripts/ui/as/native/build.ps1)" % OS.get_name())
	return _use_native == 1

func reset_steps() -> void:
	steps = 0
	if _native != null:
		_native.reset_steps()

## (the native core's error / trace sinks: the same lists as error() and Trace)
func _native_error(msg: String) -> void:
	if errors.size() < 200:
		errors.append(msg)
	if print_errors:
		print("[avm1] ", msg)

func _native_trace(s: String) -> void:
	trace_log.append(s)
	if trace_log.size() > 2000:
		trace_log = trace_log.slice(1000)

# ---------------------------------------------------------------------------
# value helpers

static func is_null(v: Variant) -> bool:
	return typeof(v) == TYPE_OBJECT and v == NULL

static func is_nullish(v: Variant) -> bool:
	return v == null or (typeof(v) == TYPE_OBJECT and v == NULL)

static func to_number(v: Variant) -> float:
	match typeof(v):
		TYPE_FLOAT:
			return v
		TYPE_INT:
			return float(v)
		TYPE_BOOL:
			return 1.0 if v else 0.0
		TYPE_NIL:
			return NAN
		TYPE_STRING:
			return str_to_num(v)
		TYPE_OBJECT:
			if v == NULL:
				return 0.0
			if v is AsObject:
				var o: AsObject = v
				if o.native is float:
					return o.native
				if o.native is bool:
					return 1.0 if o.native else 0.0
				if o.native is String:
					return str_to_num(o.native)
				if o.cls == "Date" and o.native is float:
					return o.native
			return NAN
	return NAN

static func str_to_num(s: String) -> float:
	var t := s.strip_edges()
	if t.is_empty():
		return NAN
	if t.begins_with("0x") or t.begins_with("0X"):
		if t.substr(2).is_valid_hex_number(false):
			return float(t.substr(2).hex_to_int())
		return NAN
	if t.is_valid_float():
		return t.to_float()
	if t == "Infinity":
		return INF
	if t == "-Infinity":
		return -INF
	return NAN

static func num_to_str(n: float) -> String:
	if is_nan(n):
		return "NaN"
	if is_inf(n):
		return "Infinity" if n > 0 else "-Infinity"
	if n == floor(n) and absf(n) < 1e15:
		return str(int(n))
	var s := String.num(n, 15 - int(max(0.0, floor(log(absf(n)) / log(10.0)) + 1)))
	if s.contains("."):
		s = s.rstrip("0").rstrip(".")
	return s

func to_str(v: Variant) -> String:
	match typeof(v):
		TYPE_STRING:
			return v
		TYPE_FLOAT:
			return num_to_str(v)
		TYPE_INT:
			return str(v)
		TYPE_BOOL:
			return "true" if v else "false"
		TYPE_NIL:
			return "undefined"
		TYPE_OBJECT:
			if v == NULL:
				return "null"
			if v is AsObject:
				var o: AsObject = v
				if o.native is String:
					return o.native
				if o.native is float:
					return num_to_str(o.native)
				var ts: Variant = o.get_member(self, "toString")
				if ts is AsFunction:
					var r: Variant = call_function(ts, o, [])
					if typeof(r) == TYPE_STRING:
						return r
					if not (r is AsObject):
						return to_str(r)
				if o is AsFunction:
					return "[type Function]"
				return "[object Object]"
	return str(v)

static func to_bool(v: Variant) -> bool:
	match typeof(v):
		TYPE_BOOL:
			return v
		TYPE_FLOAT:
			return v != 0.0 and not is_nan(v)
		TYPE_INT:
			return v != 0
		TYPE_STRING:
			return not (v as String).is_empty()
		TYPE_NIL:
			return false
		TYPE_OBJECT:
			return v != NULL
	return false

static func to_int32(v: Variant) -> int:
	var n := to_number(v)
	if is_nan(n) or is_inf(n):
		return 0
	var i := int(fmod(floor(absf(n)) * signf(n), 4294967296.0))
	i = i & 0xFFFFFFFF
	if i >= 0x80000000:
		i -= 0x100000000
	return i

static func to_uint32(v: Variant) -> int:
	return to_int32(v) & 0xFFFFFFFF

func type_of(v: Variant) -> String:
	match typeof(v):
		TYPE_STRING:
			return "string"
		TYPE_FLOAT, TYPE_INT:
			return "number"
		TYPE_BOOL:
			return "boolean"
		TYPE_NIL:
			return "undefined"
		TYPE_OBJECT:
			if v == NULL:
				return "null"
			if v is AsObject:
				return (v as AsObject).type_name()
	return "object"

func to_primitive(v: Variant, hint_string := false) -> Variant:
	if not (v is AsObject):
		return v
	var o: AsObject = v
	if o.native is float or o.native is String or o.native is bool:
		return o.native
	if hint_string or o.cls == "Date":
		return to_str(o)
	var vo: Variant = o.get_member(self, "valueOf")
	if vo is AsFunction:
		var r: Variant = call_function(vo, o, [])
		if not (r is AsObject):
			return r
	return to_str(o)

func to_object(v: Variant) -> AsObject:
	if v is AsObject:
		return v
	match typeof(v):
		TYPE_STRING:
			var o := AsObject.new(string_proto)
			o.cls = "String"
			o.native = v
			return o
		TYPE_FLOAT, TYPE_INT:
			var o := AsObject.new(number_proto)
			o.cls = "Number"
			o.native = float(v)
			return o
		TYPE_BOOL:
			var o := AsObject.new(boolean_proto)
			o.cls = "Boolean"
			o.native = v
			return o
	return null

## Abstract equality (ECMA-262 11.9.3, AVM1 flavour).
func equals(a: Variant, b: Variant) -> bool:
	var ta := typeof(a)
	var tb := typeof(b)
	if is_nullish(a) and is_nullish(b):
		return true
	if is_nullish(a) or is_nullish(b):
		return false
	var a_num := ta == TYPE_FLOAT or ta == TYPE_INT
	var b_num := tb == TYPE_FLOAT or tb == TYPE_INT
	if a_num and b_num:
		return float(a) == float(b)
	if ta == TYPE_STRING and tb == TYPE_STRING:
		return a == b
	if ta == TYPE_BOOL and tb == TYPE_BOOL:
		return a == b
	if ta == TYPE_OBJECT and tb == TYPE_OBJECT:
		return a == b
	if ta == TYPE_BOOL:
		return equals(1.0 if a else 0.0, b)
	if tb == TYPE_BOOL:
		return equals(a, 1.0 if b else 0.0)
	if a_num and tb == TYPE_STRING:
		return float(a) == str_to_num(b)
	if ta == TYPE_STRING and b_num:
		return str_to_num(a) == float(b)
	if ta == TYPE_OBJECT:
		var pa: Variant = to_primitive(a)
		if pa is AsObject:
			return false
		return equals(pa, b)
	if tb == TYPE_OBJECT:
		var pb: Variant = to_primitive(b)
		if pb is AsObject:
			return false
		return equals(a, pb)
	return false

func strict_equals(a: Variant, b: Variant) -> bool:
	var ta := typeof(a)
	var tb := typeof(b)
	var a_num := ta == TYPE_FLOAT or ta == TYPE_INT
	var b_num := tb == TYPE_FLOAT or tb == TYPE_INT
	if a_num and b_num:
		return float(a) == float(b)
	if ta != tb:
		return false
	if ta == TYPE_NIL:
		return true
	return a == b

## Returns 1 (true), 0 (false), -1 (undefined: NaN involved)
func less_than(a: Variant, b: Variant) -> int:
	var pa: Variant = to_primitive(a)
	var pb: Variant = to_primitive(b)
	if typeof(pa) == TYPE_STRING and typeof(pb) == TYPE_STRING:
		return 1 if (pa as String) < (pb as String) else 0
	var na := to_number(pa)
	var nb := to_number(pb)
	if is_nan(na) or is_nan(nb):
		return -1
	return 1 if na < nb else 0

func add(a: Variant, b: Variant) -> Variant:
	var pa: Variant = to_primitive(a)
	var pb: Variant = to_primitive(b)
	if typeof(pa) == TYPE_STRING or typeof(pb) == TYPE_STRING:
		return to_str(pa) + to_str(pb)
	return to_number(pa) + to_number(pb)

func key_of(v: Variant) -> String:
	if typeof(v) == TYPE_STRING:
		return v
	return to_str(v)

# ---------------------------------------------------------------------------
# objects and members

func new_object() -> AsObject:
	return AsObject.new(object_proto)

func new_array(items: Array = []) -> AsArray:
	return AsArray.new(array_proto, items)

func make_native(name: String, fn: Callable, nargs := 0) -> AsFunction:
	var f := AsFunction.new(function_proto)
	f.fname = name
	f.native_fn = fn
	f.cls = "Function"
	f.props["length"] = float(nargs)
	f.dont_enum["length"] = true
	return f

## Member read on any value (primitives use their prototype).
func get_member(obj: Variant, name: String) -> Variant:
	if obj is AsObject:
		return (obj as AsObject).get_member(self, name)
	match typeof(obj):
		TYPE_STRING:
			if name == "length":
				return float((obj as String).length())
			return string_proto.get_member(self, name, obj)
		TYPE_FLOAT, TYPE_INT:
			return number_proto.get_member(self, name, obj)
		TYPE_BOOL:
			return boolean_proto.get_member(self, name, obj)
	return null

func set_member(obj: Variant, name: String, value: Variant) -> void:
	if obj is AsObject:
		(obj as AsObject).set_member(self, name, value)

# ---------------------------------------------------------------------------
# calls

## Diagnostic (scripts/ui/tools/pause_fill_bench.gd --profile): a Dictionary turns on per-function inclusive
## times, name -> [calls, usec]; null (the default) costs one check a call.
static var profile: Variant = null

func call_function(fn: Variant, this_obj: Variant, args: Array, home: AsObject = null) -> Variant:
	if _native != null:
		return _native.call_function(fn, this_obj, args, home)
	if profile != null and fn is AsFunction:
		var t0 := Time.get_ticks_usec()
		var r: Variant = _call_function(fn, this_obj, args, home)
		var fname := (fn as AsFunction).fname
		if fname.is_empty() and not _ctx.is_empty():
			fname = "." + _ctx[_ctx.size() - 1]
		var key: String = ("native " if (fn as AsFunction).is_native() else "") + fname
		var e: Array = profile.get(key, [0, 0])
		profile[key] = [int(e[0]) + 1, int(e[1]) + Time.get_ticks_usec() - t0]
		return r
	return _call_function(fn, this_obj, args, home)

func _call_function(fn: Variant, this_obj: Variant, args: Array, home: AsObject = null) -> Variant:
	if not (fn is AsFunction):
		return null
	var f: AsFunction = fn
	if f.is_native():
		return f.native_fn.call(self, this_obj, args)
	if depth >= MAX_DEPTH:
		error("call depth exceeded in " + f.fname)
		return null
	var fr := Frame.new()
	fr.fn = f
	fr.args = args
	fr.pool = f.pool
	fr.movie = f.movie
	fr.this_obj = this_obj
	fr.home = home
	if home == null and this_obj is AsObject:
		fr.home = (this_obj as AsObject).proto
	fr.target = f.target
	if this_obj is AsObject and (this_obj as AsObject).display() != null:
		var d: Variant = (this_obj as AsObject).display()
		if d is GfxSprite:
			fr.target = d
	fr.orig_target = fr.target
	var act := AsObject.new(null)
	act.cls = "Activation"
	fr.scope = f.scope.duplicate()
	fr.scope.append(act)
	if f.v2:
		fr.regs.resize(max(f.reg_count, 1) + 1)
		var r := 1
		var fl := f.flags
		if fl & 0x0001:   # preload this
			fr.regs[r] = this_obj
			r += 1
		if not (fl & 0x0002):
			act.props["this"] = this_obj
		var arguments: AsArray = null
		if fl & 0x0004 or not (fl & 0x0008):
			arguments = _arguments(args, f)
		if fl & 0x0004:
			fr.regs[r] = arguments
			r += 1
		elif not (fl & 0x0008):
			act.props["arguments"] = arguments
		if fl & 0x0010:   # preload super
			fr.regs[r] = _make_super(fr)
			r += 1
		elif not (fl & 0x0020):
			act.props["super"] = _make_super(fr)
		if fl & 0x0040:   # _root
			fr.regs[r] = _root_obj(fr)
			r += 1
		if fl & 0x0080:   # _parent
			fr.regs[r] = _parent_obj(fr)
			r += 1
		if fl & 0x0100:   # _global
			fr.regs[r] = global
			r += 1
		for i in f.params.size():
			var p: Array = f.params[i]
			var v: Variant = args[i] if i < args.size() else null
			var reg: int = int(p[0])
			if reg > 0:
				if reg < fr.regs.size():
					fr.regs[reg] = v
			else:
				act.props[p[1]] = v
	else:
		fr.regs.resize(5)
		act.props["this"] = this_obj
		act.props["arguments"] = _arguments(args, f)
		act.props["super"] = _make_super(fr)
		for i in f.params.size():
			act.props[f.params[i]] = args[i] if i < args.size() else null
	depth += 1
	var saved_movie: Variant = cur_movie
	if f.movie != null:
		cur_movie = f.movie
	run(f.ops, f.start, f.end, fr)
	cur_movie = saved_movie
	depth -= 1
	return fr.ret

func _arguments(args: Array, f: AsFunction) -> AsArray:
	var a := new_array(args.duplicate())
	a.props["callee"] = f
	a.dont_enum["callee"] = true
	return a

func _make_super(fr: Frame) -> AsObject:
	var s := AsSuper.new(fr.this_obj, fr.home)
	return s

func construct(ctor: Variant, args: Array) -> Variant:
	if _native != null:
		return _native.construct(ctor, args)
	if not (ctor is AsFunction):
		error("new on a non-function")
		return null
	var f: AsFunction = ctor
	if f.native_ctor.is_valid():
		return f.native_ctor.call(self, args)
	var proto_v: Variant = f.get_member(self, "prototype")
	var obj := AsObject.new(proto_v if proto_v is AsObject else object_proto)
	obj.constructed_by = f
	obj.props["__constructor__"] = f
	obj.dont_enum["__constructor__"] = true
	obj.props["constructor"] = f
	obj.dont_enum["constructor"] = true
	if f.is_native():
		var r: Variant = f.native_fn.call(self, obj, args)
		if r is AsObject:
			return r
		return obj
	var r2: Variant = call_function(f, obj, args, proto_v if proto_v is AsObject else null)
	if r2 is AsObject and not (r2 is AsSuper):
		return r2
	return obj

var print_errors := false
var _ctx: PackedStringArray = []

func error(msg: String) -> void:
	if not _ctx.is_empty():
		msg += " [" + " > ".join(_ctx.slice(max(0, _ctx.size() - 4))) + "]"
	if errors.size() < 200:
		errors.append(msg)
	if print_errors:
		print("[avm1] ", msg)

# ---------------------------------------------------------------------------
# variables and targets

func _root_obj(fr: Frame) -> Variant:
	if fr.target != null and fr.target.has_method("root_clip"):
		var r: Variant = fr.target.root_clip()
		return r.as_object() if r != null else null
	return null

func _parent_obj(fr: Frame) -> Variant:
	if fr.target != null and fr.target.parent != null:
		return fr.target.parent.as_object()
	return null

## Stability round 15: names that are neither paths nor the special names below (most of the lookups: locals,
## globals, class names), classified once per name: they go straight to the scope chain
static var _plain_names: Dictionary = {}

static func _is_plain_name(name: String) -> bool:
	var v: Variant = _plain_names.get(name)
	if v != null:
		return v
	var plain := not (name.contains(":") or name.contains("/") or name.contains(".")) \
		and not name in ["this", "_global", "_root", "_parent", "_level0"] \
		and not (name.begins_with("_level") and name.substr(6).is_valid_int())
	if _plain_names.size() < 20000:
		_plain_names[name] = plain
	return plain

func get_variable(fr: Frame, name: String) -> Variant:
	if _is_plain_name(name):
		for i in range(fr.scope.size() - 1, -1, -1):
			var s: AsObject = fr.scope[i]
			if s.has_property(name):
				return s.get_member(self, name)
		return null
	# paths: "a.b.c", "/a/b:var", "_root.x"
	if name.contains(":") or (name.contains("/") and not name.begins_with("/")) or name.begins_with("/"):
		return _get_path_var(fr, name)
	match name:
		"this":
			for i in range(fr.scope.size() - 1, -1, -1):
				var s: AsObject = fr.scope[i]
				if s.cls == "Activation" and s.props.has("this"):
					return s.props["this"]
			return fr.this_obj if fr.this_obj != null else (fr.target.as_object() if fr.target != null else null)
		"_global":
			return global
		"_root":
			return _root_obj(fr)
		"_parent":
			return _parent_obj(fr)
		"_level0":
			if host != null:
				return host.level_object(0)
	if name.begins_with("_level") and name.substr(6).is_valid_int() and host != null:
		return host.level_object(name.substr(6).to_int())
	if name.contains("."):
		var parts := name.split(".")
		var v: Variant = get_variable(fr, parts[0])
		for i in range(1, parts.size()):
			v = get_member(v, parts[i])
		return v
	for i in range(fr.scope.size() - 1, -1, -1):
		var s: AsObject = fr.scope[i]
		if s.has_property(name):
			return s.get_member(self, name)
	return null

func _get_path_var(fr: Frame, path: String) -> Variant:
	var var_name := ""
	var clip_path := path
	var c := path.rfind(":")
	if c >= 0:
		var_name = path.substr(c + 1)
		clip_path = path.substr(0, c)
	var clip: Variant = resolve_target(fr, clip_path)
	if clip == null:
		return null
	if var_name.is_empty():
		return clip.as_object()
	return clip.as_object().get_member(self, var_name)

func set_variable(fr: Frame, name: String, value: Variant) -> void:
	if name.contains(":") or name.begins_with("/"):
		var c := name.rfind(":")
		var var_name := name.substr(c + 1) if c >= 0 else name
		var clip: Variant = resolve_target(fr, name.substr(0, c) if c >= 0 else "")
		if clip != null:
			clip.as_object().set_member(self, var_name, value)
		return
	if name.contains("."):
		var parts := name.split(".")
		var o: Variant = get_variable(fr, ".".join(parts.slice(0, parts.size() - 1)))
		set_member(o, parts[parts.size() - 1], value)
		return
	for i in range(fr.scope.size() - 1, -1, -1):
		var s: AsObject = fr.scope[i]
		if s == global:
			break
		if s.has_property(name):
			s.set_member(self, name, value)
			return
	if fr.target != null:
		fr.target.as_object().set_member(self, name, value)
	elif fr.scope.size() > 0:
		(fr.scope[fr.scope.size() - 1] as AsObject).set_member(self, name, value)

## Resolves a target path ("_root.a.b", "/a/b", "../x", "this", an instance name).
func resolve_target(fr: Frame, path: Variant) -> Variant:
	if path is AsObject:
		return (path as AsObject).display()
	var p := to_str(path)
	var base: Variant = fr.target
	if p.is_empty() or p == "this":
		return base
	if p.begins_with("/"):
		base = base.root_clip() if base != null else null
		p = p.substr(1)
	elif p.begins_with("_root"):
		base = base.root_clip() if base != null else null
		p = p.substr(5)
		if p.begins_with(".") or p.begins_with("/"):
			p = p.substr(1)
	elif p.begins_with("_level"):
		var rest := p.substr(6)
		var j := 0
		while j < rest.length() and rest[j] >= "0" and rest[j] <= "9":
			j += 1
		base = host.level_clip(rest.substr(0, j).to_int()) if host != null else null
		p = rest.substr(j)
		if p.begins_with(".") or p.begins_with("/"):
			p = p.substr(1)
	if p.is_empty():
		return base
	var parts: PackedStringArray = p.replace("/", ".").split(".", false)
	var cur: Variant = base
	for part in parts:
		if cur == null:
			return null
		if part == "..":
			cur = cur.parent
		elif part == "_parent":
			cur = cur.parent
		elif part == "this":
			pass
		else:
			var v: Variant = cur.as_object().get_member(self, part)
			if v is AsObject and (v as AsObject).display() != null:
				cur = (v as AsObject).display()
			else:
				return null
	return cur

# ---------------------------------------------------------------------------
# the interpreter

func run_timeline(ops: Array, target: Variant, movie: Variant) -> void:
	if _native != null:
		_native.run_timeline(ops, target, movie)
		return
	var fr := Frame.new()
	fr.target = target
	fr.orig_target = target
	fr.movie = movie
	fr.this_obj = target.as_object() if target != null else null
	fr.scope = [global, target.as_object()] if target != null else [global]
	fr.regs.resize(5)
	steps = 0
	var saved_movie: Variant = cur_movie
	cur_movie = movie
	run(ops, 0, ops.size(), fr)
	cur_movie = saved_movie
	if throwing:
		error("uncaught exception: " + to_str(thrown))
		throwing = false
		thrown = null

## (the interpreter pops with Array.pop_back() inline: it returns null on an empty stack, without an error, as
## this did; stability round 15: one GDScript call less per pop)
func _pop(st: Array) -> Variant:
	return st.pop_back()

func _push_value(v: Variant, fr: Frame) -> Variant:
	if typeof(v) == TYPE_DICTIONARY:
		var d: Dictionary = v
		if d.has("c"):
			var i := int(d["c"])
			return fr.pool[i] if i < fr.pool.size() else null
		if d.has("r"):
			var r := int(d["r"])
			return fr.regs[r] if r < fr.regs.size() else null
		if d.has("u"):
			return null
		if d.has("n"):
			match d["n"]:
				"nan":
					return NAN
				"inf":
					return INF
				"-inf":
					return -INF
		return null
	if v == null:
		return NULL
	return v

func run(ops: Array, pc: int, end: int, fr: Frame) -> void:
	var st: Array = []
	while pc < end:
		if fr.returned or throwing:
			return
		steps += 1
		if steps > MAX_STEPS:
			error("step limit exceeded")
			fr.returned = true
			return
		var op: Array = ops[pc]
		var code: int = int(op[0])
		pc += 1
		match code:
			0x96:   # Push
				# (stability round 15: literals pushed inline; the tagged values through _push_value)
				for v in op[1]:
					if typeof(v) == TYPE_DICTIONARY:
						st.push_back(_push_value(v, fr))
					elif v == null:
						st.push_back(NULL)
					else:
						st.push_back(v)
			0x4E:   # GetMember
				var nm: Variant = st.pop_back()
				var o: Variant = st.pop_back()
				if o is AsArray and (typeof(nm) == TYPE_FLOAT or typeof(nm) == TYPE_INT):
					var idx := int(nm)
					var items: Array = (o as AsArray).items
					st.push_back(items[idx] if idx >= 0 and idx < items.size() and float(idx) == float(nm) else get_member(o, key_of(nm)))
				elif o is AsObject:
					# (stability round 15: the common case without the generic get_member's dispatch)
					st.push_back((o as AsObject).get_member(self, nm if typeof(nm) == TYPE_STRING else to_str(nm)))
				else:
					st.push_back(get_member(o, key_of(nm)))
			0x17:   # Pop
				st.pop_back()
			0x4F:   # SetMember
				var val: Variant = st.pop_back()
				var nm: Variant = st.pop_back()
				var o: Variant = st.pop_back()
				if o is AsArray and (typeof(nm) == TYPE_FLOAT or typeof(nm) == TYPE_INT) and float(int(nm)) == float(nm) and int(nm) >= 0:
					var arr: AsArray = o
					var idx := int(nm)
					if idx >= arr.items.size():
						arr.items.resize(idx + 1)
					arr.items[idx] = val
				else:
					set_member(o, key_of(nm), val)
			0x1C:   # GetVariable
				st.push_back(get_variable(fr, key_of(st.pop_back())))
			0x52:   # CallMethod
				var nmv: Variant = st.pop_back()
				var o: Variant = st.pop_back()
				var n := int(to_number(st.pop_back()))
				var args: Array = []
				for i in range(n):
					args.append(st.pop_back())
				st.push_back(_call_method(fr, o, nmv, args))
			0x12:   # Not
				st.push_back(not to_bool(st.pop_back()))
			0x9D:   # If
				if to_bool(st.pop_back()):
					pc = int(op[1])
			0x87:   # StoreRegister
				var r := int(op[1])
				if r >= fr.regs.size():
					fr.regs.resize(r + 1)
				fr.regs[r] = st.back() if not st.is_empty() else null
			0x49:   # Equals2
				var b: Variant = st.pop_back()
				st.push_back(equals(st.pop_back(), b))
			0x3E:   # Return
				fr.ret = st.pop_back()
				fr.returned = true
				return
			0x0B:   # Subtract
				var b: Variant = st.pop_back()
				st.push_back(to_number(st.pop_back()) - to_number(b))
			0x47:   # Add2
				var b: Variant = st.pop_back()
				var a: Variant = st.pop_back()
				if typeof(a) == TYPE_FLOAT and typeof(b) == TYPE_FLOAT:
					st.push_back(a + b)
				else:
					st.push_back(add(a, b))
			0x0C:   # Multiply
				var b: Variant = st.pop_back()
				st.push_back(to_number(st.pop_back()) * to_number(b))
			0x53:   # NewMethod
				var nmv: Variant = st.pop_back()
				var o: Variant = st.pop_back()
				var n := int(to_number(st.pop_back()))
				var args: Array = []
				for i in range(n):
					args.append(st.pop_back())
				var ctor: Variant = o
				if not (nmv == null or (typeof(nmv) == TYPE_STRING and (nmv as String).is_empty())):
					ctor = get_member(o, key_of(nmv))
				if ctor is AsFunction:
					st.push_back(construct(ctor, args))
				else:
					error("new of unknown method " + to_str(nmv))
					st.push_back(null)
			0x99:   # Jump
				pc = int(op[1])
			0x48:   # Less2
				var b: Variant = st.pop_back()
				var a: Variant = st.pop_back()
				var r := less_than(a, b)
				st.push_back(null if r < 0 else r == 1)
			0x4C:   # PushDuplicate
				st.push_back(st.back() if not st.is_empty() else null)
			0x50:   # Increment
				st.push_back(to_number(st.pop_back()) + 1.0)
			0x66:   # StrictEquals
				var b: Variant = st.pop_back()
				st.push_back(strict_equals(st.pop_back(), b))
			0x3C:   # DefineLocal
				var val: Variant = st.pop_back()
				var nm := key_of(st.pop_back())
				_local_scope(fr).set_member(self, nm, val)
			0x67:   # Greater
				var b: Variant = st.pop_back()
				var a: Variant = st.pop_back()
				var r := less_than(b, a)
				st.push_back(null if r < 0 else r == 1)
			0x9B, 0x8E:   # DefineFunction / DefineFunction2
				var d: Dictionary = op[1]
				var f := AsFunction.new(function_proto)
				f.cls = "Function"
				f.fname = d["name"]
				f.ops = ops
				f.start = pc
				f.end = int(d["end"])
				f.v2 = code == 0x8E
				f.params = d["params"]
				if f.v2:
					f.flags = int(d["flags"])
					f.reg_count = int(d["regs"])
				f.scope = fr.scope.duplicate()
				f.pool = fr.pool
				f.movie = fr.movie
				f.target = fr.target
				# (the prototype is made on first use: AsFunction.lazy_proto_base, stability round 18)
				f.lazy_proto_base = object_proto
				pc = f.end
				if f.fname.is_empty():
					st.push_back(f)
				else:
					set_variable(fr, f.fname, f)
			0x2B:   # CastOp
				var o: Variant = st.pop_back()
				var ctor: Variant = st.pop_back()
				if o is AsObject and (o as AsObject).is_instance_of(ctor if ctor is AsObject else null, self):
					st.push_back(o)
				else:
					st.push_back(NULL)
			0x0D:   # Divide
				var b := to_number(st.pop_back())
				var a := to_number(st.pop_back())
				if b == 0.0:
					st.push_back(NAN if (a == 0.0 or is_nan(a)) else (INF if a > 0 else -INF))
				else:
					st.push_back(a / b)
			0x1D:   # SetVariable
				var val: Variant = st.pop_back()
				set_variable(fr, key_of(st.pop_back()), val)
			0x40:   # NewObject
				var nm := key_of(st.pop_back())
				var n := int(to_number(st.pop_back()))
				var args: Array = []
				for i in range(n):
					args.append(st.pop_back())
				var ctor: Variant = get_variable(fr, nm)
				if ctor is AsFunction:
					st.push_back(construct(ctor, args))
				else:
					error("new of unknown class " + nm)
					st.push_back(null)
			0x3A:   # Delete
				var nm := key_of(st.pop_back())
				var o: Variant = st.pop_back()
				if nm == "onEnterFrame":
					enter_epoch += 1
				st.push_back(o.delete_member(nm) if o is AsObject else false)
			0x42:   # InitArray
				var n := int(to_number(st.pop_back()))
				var items: Array = []
				for i in range(n):
					items.append(st.pop_back())
				st.push_back(new_array(items))
			0x00:
				return
			0x07:
				if fr.target != null:
					fr.target.stop()
			0x4A:   # ToNumber
				st.push_back(to_number(st.pop_back()))
			0x44:   # TypeOf
				var v: Variant = st.pop_back()
				if v is AsObject and (v as AsObject).display() is GfxSprite:
					st.push_back("movieclip")
				else:
					st.push_back(type_of(v))
			0x46, 0x55:   # Enumerate / Enumerate2
				var o: Variant = st.pop_back()
				if code == 0x46:
					o = get_variable(fr, key_of(o))
				st.push_back(NULL)
				if o is AsObject:
					var names: Array = (o as AsObject).enum_names()
					for i in range(names.size() - 1, -1, -1):
						st.push_back(names[i])
			0x88:   # ConstantPool
				fr.pool = op[1]
			0x34:   # GetTime
				st.push_back(float(Time.get_ticks_msec() - start_msec))
			0x43:   # InitObject
				var n := int(to_number(st.pop_back()))
				var o := new_object()
				for i in range(n):
					var val: Variant = st.pop_back()
					var nm := key_of(st.pop_back())
					o.props[nm] = val
				st.push_back(o)
			0x3D:   # CallFunction
				var nm := key_of(st.pop_back())
				var n := int(to_number(st.pop_back()))
				var args: Array = []
				for i in range(n):
					args.append(st.pop_back())
				var fnv: Variant = get_variable(fr, nm)
				if fnv is AsFunction:
					var this_v: Variant = null
					st.push_back(call_function(fnv, this_v, args))
				else:
					if nm != "":
						error("call of undefined function " + nm)
					st.push_back(null)
			0x69:   # Extends
				var sup: Variant = st.pop_back()
				var sub: Variant = st.pop_back()
				if sub is AsObject and sup is AsObject:
					var sp: Variant = (sup as AsObject).get_member(self, "prototype")
					var p := AsObject.new(sp if sp is AsObject else object_proto)
					p.props["__constructor__"] = sup
					p.dont_enum["__constructor__"] = true
					(sub as AsObject).props["prototype"] = p
			0x06:
				if fr.target != null:
					fr.target.play()
			0x3F:   # Modulo
				var b := to_number(st.pop_back())
				var a := to_number(st.pop_back())
				st.push_back(NAN if b == 0.0 else fmod(a, b))
			0x4B:   # ToString
				st.push_back(to_str(st.pop_back()))
			0x2C:   # ImplementsOp
				var ctor: Variant = st.pop_back()
				var n := int(to_number(st.pop_back()))
				var itfs: Array = []
				for i in range(n):
					itfs.append(st.pop_back())
				if ctor is AsObject:
					var p: Variant = (ctor as AsObject).get_member(self, "prototype")
					if p is AsObject:
						var po: AsObject = p
						if not (po.native is Dictionary):
							po.native = {}
						po.native["__implements"] = itfs
			0x4D:   # StackSwap
				var a: Variant = st.pop_back()
				var b: Variant = st.pop_back()
				st.push_back(a)
				st.push_back(b)
			0x0A:   # Add
				var b: Variant = st.pop_back()
				st.push_back(to_number(st.pop_back()) + to_number(b))
			0x0E:   # Equals (legacy numeric)
				var b := to_number(st.pop_back())
				st.push_back(to_number(st.pop_back()) == b)
			0x0F:   # Less (legacy)
				var b := to_number(st.pop_back())
				st.push_back(to_number(st.pop_back()) < b)
			0x10:   # And
				var b: Variant = st.pop_back()
				var a: Variant = st.pop_back()
				st.push_back(to_bool(a) and to_bool(b))
			0x11:   # Or
				var b: Variant = st.pop_back()
				var a: Variant = st.pop_back()
				st.push_back(to_bool(a) or to_bool(b))
			0x51:   # Decrement
				st.push_back(to_number(st.pop_back()) - 1.0)
			0x18:   # ToInteger
				var n := to_number(st.pop_back())
				st.push_back(0.0 if is_nan(n) else (floor(n) if n >= 0 else ceil(n)))
			0x41:   # DefineLocal2
				var nm := key_of(st.pop_back())
				var sc := _local_scope(fr)
				if not sc.props.has(nm):
					if nm == "onEnterFrame":
						enter_epoch += 1
					sc.props[nm] = null
			0x3B:   # Delete2
				var nm := key_of(st.pop_back())
				var done := false
				for i in range(fr.scope.size() - 1, -1, -1):
					var s: AsObject = fr.scope[i]
					if s.has_property(nm):
						done = s.delete_member(nm)
						break
				st.push_back(done)
			0x54:   # InstanceOf
				var ctor: Variant = st.pop_back()
				var o: Variant = st.pop_back()
				st.push_back(o is AsObject and (o as AsObject).is_instance_of(ctor if ctor is AsObject else null, self))
			0x94:   # With
				var o: Variant = st.pop_back()
				var wend := int(op[1])
				if o is AsObject:
					var saved: Array = fr.scope
					fr.scope = saved.duplicate()
					fr.scope.append(o)
					run(ops, pc, wend, fr)
					fr.scope = saved
				pc = wend
			0x8F:   # Try
				var d: Dictionary = op[1]
				var try_end := int(d["try_end"])
				var catch_end := int(d["catch_end"])
				var all_end := int(d["end"])
				run(ops, pc, try_end, fr)
				if throwing and int(d["catch"]) >= 0 and not fr.returned:
					var exc: Variant = thrown
					throwing = false
					thrown = null
					var nmv: Variant = d["name"]
					if typeof(nmv) == TYPE_STRING:
						_local_scope(fr).set_member(self, nmv, exc)
					else:
						var r := int(nmv)
						if r >= fr.regs.size():
							fr.regs.resize(r + 1)
						fr.regs[r] = exc
					run(ops, try_end, catch_end, fr)
				if int(d["finally"]) >= 0:
					var was_throwing := throwing
					var exc2: Variant = thrown
					var was_ret := fr.returned
					var ret_v: Variant = fr.ret
					throwing = false
					fr.returned = false
					run(ops, catch_end, all_end, fr)
					if not fr.returned and not throwing:
						throwing = was_throwing
						thrown = exc2
						fr.returned = was_ret
						fr.ret = ret_v
				pc = all_end
			0x2A:   # Throw
				thrown = st.pop_back()
				throwing = true
				return
			0x21:   # StringAdd
				var b: Variant = st.pop_back()
				st.push_back(to_str(st.pop_back()) + to_str(b))
			0x13:   # StringEquals
				var b: Variant = st.pop_back()
				st.push_back(to_str(st.pop_back()) == to_str(b))
			0x29:   # StringLess
				var b: Variant = st.pop_back()
				st.push_back(to_str(st.pop_back()) < to_str(b))
			0x68:   # StringGreater
				var b: Variant = st.pop_back()
				st.push_back(to_str(st.pop_back()) > to_str(b))
			0x14, 0x31:   # StringLength / MBStringLength
				st.push_back(float(to_str(st.pop_back()).length()))
			0x15, 0x35:   # StringExtract
				var cnt := int(to_number(st.pop_back()))
				var idx := int(to_number(st.pop_back()))
				var s := to_str(st.pop_back())
				st.push_back(s.substr(max(idx - 1, 0), max(cnt, 0)))
			0x32, 0x36:   # CharToAscii
				var s := to_str(st.pop_back())
				st.push_back(float(s.unicode_at(0)) if not s.is_empty() else 0.0)
			0x33, 0x37:   # AsciiToChar
				st.push_back(String.chr(int(to_number(st.pop_back()))))
			0x60:
				var b := to_int32(st.pop_back())
				st.push_back(float(_i32(to_int32(st.pop_back()) & b)))
			0x61:
				var b := to_int32(st.pop_back())
				st.push_back(float(_i32(to_int32(st.pop_back()) | b)))
			0x62:
				var b := to_int32(st.pop_back())
				st.push_back(float(_i32(to_int32(st.pop_back()) ^ b)))
			0x63:
				var b := to_int32(st.pop_back()) & 31
				st.push_back(float(_i32(to_int32(st.pop_back()) << b)))
			0x64:
				var b := to_int32(st.pop_back()) & 31
				st.push_back(float(to_int32(st.pop_back()) >> b))
			0x65:
				var b := to_int32(st.pop_back()) & 31
				st.push_back(float(to_uint32(st.pop_back()) >> b))
			0x30:   # RandomNumber
				var mx := int(to_number(st.pop_back()))
				st.push_back(float(rng.randi_range(0, max(mx - 1, 0))))
			0x26:   # Trace
				var s := to_str(st.pop_back())
				trace_log.append(s)
				if trace_log.size() > 2000:
					trace_log = trace_log.slice(1000)
			0x45:   # TargetPath
				var o: Variant = st.pop_back()
				if o is AsObject and (o as AsObject).display() != null:
					st.push_back((o as AsObject).display().target_path())
				else:
					st.push_back(null)
			0x22:   # GetProperty
				var idx := int(to_number(st.pop_back()))
				var clip: Variant = resolve_target(fr, st.pop_back())
				st.push_back(clip.as_object().get_member(self, PROP_NAMES[idx]) if clip != null and idx < PROP_NAMES.size() else null)
			0x23:   # SetProperty
				var val: Variant = st.pop_back()
				var idx := int(to_number(st.pop_back()))
				var clip: Variant = resolve_target(fr, st.pop_back())
				if clip != null and idx < PROP_NAMES.size():
					clip.as_object().set_member(self, PROP_NAMES[idx], val)
			0x8B:   # SetTarget
				var t: String = op[1]
				fr.target = fr.orig_target if t.is_empty() else resolve_target(Frame.new() if fr.orig_target == null else _frame_at(fr.orig_target), t)
				if fr.target == null:
					fr.target = fr.orig_target
			0x20:   # SetTarget2
				var t: Variant = st.pop_back()
				var tgt: Variant = resolve_target(_frame_at(fr.orig_target), t)
				fr.target = tgt if tgt != null else fr.orig_target
			0x04:
				if fr.target != null:
					fr.target.next_frame()
			0x05:
				if fr.target != null:
					fr.target.prev_frame()
			0x81:   # GotoFrame
				if fr.target != null:
					fr.target.goto_frame(int(op[1]) + 1, false)
			0x8C:   # GoToLabel
				if fr.target != null:
					fr.target.goto_label(op[1], false)
			0x9F:   # GotoFrame2
				var d: Dictionary = op[1]
				var f: Variant = st.pop_back()
				if fr.target != null:
					_goto(fr, f, bool(d["play"]), int(d["bias"]))
			0x8A:   # WaitForFrame (frames are always loaded)
				pass
			0x8D:   # WaitForFrame2
				st.pop_back()
			0x24:   # CloneSprite
				var dep := int(to_number(st.pop_back()))
				var nm := to_str(st.pop_back())
				var src: Variant = resolve_target(fr, st.pop_back())
				if src != null:
					src.duplicate_clip(nm, dep - 16384)
			0x25:   # RemoveSprite
				var clip: Variant = resolve_target(fr, st.pop_back())
				if clip != null:
					clip.remove_clip()
			0x27:   # StartDrag (no pointer drags in VR)
				st.pop_back()
				st.pop_back()
				if to_bool(st.pop_back()):
					for i in 4:
						st.pop_back()
			0x28:
				pass
			0x83:   # GetURL
				if host != null:
					host.get_url(op[1][0], op[1][1])
			0x9A:   # GetURL2
				var tgt: Variant = st.pop_back()
				var url: Variant = st.pop_back()
				if host != null:
					host.get_url(to_str(url), to_str(tgt))
			0x9E:   # Call (frame actions by label/number)
				var f: Variant = st.pop_back()
				if fr.target != null:
					fr.target.call_frame(f)
			0x08, 0x09:
				pass
			_:
				error("unknown action 0x%02x" % code)

const PROP_NAMES := ["_x", "_y", "_xscale", "_yscale", "_currentframe", "_totalframes", "_alpha",
	"_visible", "_width", "_height", "_rotation", "_target", "_framesloaded", "_name", "_droptarget",
	"_url", "_highquality", "_focusrect", "_soundbuftime", "_quality", "_xmouse", "_ymouse"]

static func _i32(v: int) -> int:
	v = v & 0xFFFFFFFF
	return v - 0x100000000 if v >= 0x80000000 else v

func _frame_at(clip: Variant) -> Frame:
	var f := Frame.new()
	f.target = clip
	f.orig_target = clip
	return f

func _local_scope(fr: Frame) -> AsObject:
	for i in range(fr.scope.size() - 1, -1, -1):
		var s: AsObject = fr.scope[i]
		if s.cls == "Activation":
			return s
	if fr.target != null:
		return fr.target.as_object()
	return global

func _goto(fr: Frame, f: Variant, play_it: bool, bias: int) -> void:
	var clip: Variant = fr.target
	if typeof(f) == TYPE_STRING:
		var s: String = f
		var c := s.rfind(":")
		if c >= 0:
			clip = resolve_target(fr, s.substr(0, c))
			s = s.substr(c + 1)
		if clip == null:
			return
		if s.is_valid_int():
			clip.goto_frame(s.to_int() + bias, play_it)
		else:
			clip.goto_label(s, play_it)
	else:
		clip.goto_frame(int(to_number(f)) + bias, play_it)

func _call_method(fr: Frame, o: Variant, nmv: Variant, args: Array) -> Variant:
	var empty_name := nmv == null or (typeof(nmv) == TYPE_STRING and (nmv as String).is_empty())
	if empty_name:
		# calling the object itself (super(...) or a function value)
		if o is AsSuper:
			var s: AsSuper = o
			var ctor: Variant = s.super_constructor(self)
			if ctor is AsFunction:
				var lvl: AsObject = s.level.proto if s.level != null else null
				return call_function(ctor, s.this_obj, args, lvl)
			return null
		if o is AsFunction:
			return call_function(o, fr.this_obj, args)
		return null
	var nm := key_of(nmv)
	if o is AsSuper:
		var s: AsSuper = o
		var found := s.find(self, nm)
		if found[0] is AsFunction:
			return call_function(found[0], s.this_obj, args, found[1])
		error("super method %s not found" % nm)
		return null
	if o is AsObject:
		var obj: AsObject = o
		var owner := obj.find_owner(nm)
		var fnv: Variant = obj.get_member(self, nm)
		if fnv is AsFunction:
			_ctx.append(nm)
			var rv: Variant = call_function(fnv, obj, args, owner if owner != null and owner != obj else obj.proto)
			_ctx.resize(_ctx.size() - 1)
			return rv
		# AS2 setters end with `return this.__get__x()` even when there is no getter: silent in Flash
		if fnv == null and not nm.begins_with("__get__"):
			error("method %s not found on %s (in %s)" % [nm, _describe(obj), fr.fn.fname if fr.fn != null else "timeline"])
		return null
	if o == null or is_null(o):
		error("method %s called on %s (in %s)" % [nm, to_str(o), fr.fn.fname if fr.fn != null else "timeline"])
		return null
	# primitive receiver
	var fnp: Variant = get_member(o, nm)
	if fnp is AsFunction:
		return call_function(fnp, o, args)
	error("method %s not found on primitive %s" % [nm, to_str(o)])
	return null

func _describe(o: AsObject) -> String:
	if o.display() != null:
		return o.display().target_path()
	if o.constructed_by != null:
		return "instance of " + o.constructed_by.fname
	return o.cls

## Calls `name` on an object from native code (engine side).
func call_method_on(obj: Variant, name: String, args: Array) -> Variant:
	if _native != null:
		return _native.call_method_on(obj, name, args)
	steps = 0
	var r: Variant = _call_method(Frame.new(), obj, name, args)
	if throwing:
		error("uncaught exception in %s: %s" % [name, to_str(thrown)])
		throwing = false
		thrown = null
	return r

# ---------------------------------------------------------------------------
# timers (setInterval / setTimeout), driven by the host's clock

func now_msec() -> float:
	if host != null:
		return host.now_msec()
	return float(Time.get_ticks_msec() - start_msec)

func add_timer(target: Variant, fn: Variant, ms: float, args: Array, repeat: bool) -> int:
	var id := _next_timer
	_next_timer += 1
	ms = maxf(ms, 1.0) if not is_nan(ms) else 1.0
	_timers[id] = [target, fn, ms, args, repeat, now_msec() + ms]
	return id

func clear_timer(id: int) -> void:
	_timers.erase(id)

func tick_timers(now: float) -> void:
	if _timers.is_empty():
		return
	for id in _timers.keys():
		if not _timers.has(id):
			continue
		var t: Array = _timers[id]
		var guard := 0
		while _timers.has(id) and now >= float(t[5]) and guard < 8:
			guard += 1
			if t[4]:
				t[5] = float(t[5]) + float(t[2])
			else:
				_timers.erase(id)
			reset_steps()
			if t[1] is AsFunction:
				call_function(t[1], t[0], t[3])
			elif t[0] is AsObject:
				call_method_on(t[0], to_str(t[1]), t[3])
			if host != null and GfxPlayer.calls_dirty:   # (perf round 72 (8): the timer's display writes mark)
				host.dirty = true
		if _timers.has(id) and now >= float(t[5]):
			t[5] = now + float(t[2])

## Memory round 2 (10-31): lets go of this VM's object graph. AS objects are RefCounted and their graph is full of cycles
## (a class's prototype.constructor and the class, a function's captured scope holding the function, a clip and its
## display object), and the native core held this VM (Avm1Native -> its Vm -> this Avm1 -> _native): a freed GfxPlayer
## left all of it behind (probe_memleak: +450-640 objects and +1.3-1.7 MB of static memory per script movie loaded and
## released, every REQUEST_SCALEFORM_MOVIE / _AS_NO_LONGER_NEEDED pair; the native VM was never freed). GfxPlayer calls
## this when it is deleted: every AS object reachable from the VM's roots and `extra` (the display objects' AS objects)
## drops its references, so the cycles fall apart. Shared values are replaced, never cleared in place (op lists, pools
## and movie data are GfxLibrary's definitions; an Array's items may be its creator's).
func teardown(extra: Array = []) -> void:
	var stack: Array = [global, object_proto, function_proto, array_proto, string_proto, number_proto, boolean_proto,
		movieclip_proto, textfield_proto, textformat_ctor, thrown]
	stack.append_array(classes.values())
	stack.append_array(extra)
	for t: Variant in _timers.values():
		if t is Array:
			stack.append_array(t)
	var seen := {}
	while not stack.is_empty():
		var v: Variant = stack.pop_back()
		if not v is AsObject:
			continue
		var id := (v as Object).get_instance_id()
		if seen.has(id):
			continue
		seen[id] = v
		var o: AsObject = v
		stack.append_array(o.props.values())
		for a: Variant in o.accessors.values():
			if a is Array:
				stack.append_array(a)
		stack.append(o.proto)
		stack.append(o.constructed_by)
		stack.append(o.native)
		if o is AsFunction:
			stack.append_array((o as AsFunction).scope)
			stack.append((o as AsFunction).lazy_proto_base)
		elif o is AsArray:
			stack.append_array((o as AsArray).items)
		elif o is AsSuper:
			stack.append((o as AsSuper).this_obj)
			stack.append((o as AsSuper).level)
	for v: Variant in seen.values():
		var o: AsObject = v
		# (cleared in place: each object's own dictionaries, which the native core caches by instance id)
		o.props.clear()
		o.accessors.clear()
		o.dont_enum.clear()
		o.read_only.clear()
		o.proto = null
		o.constructed_by = null
		o.native = null
		if o is AsFunction:
			var f := o as AsFunction
			f.scope = []
			f.lazy_proto_base = null
			f.native_data = null
			f.native_fn = Callable()
			f.native_ctor = Callable()
			f.ops = []
			f.pool = []
			f.movie = null
			f.target = null
		elif o is AsArray:
			(o as AsArray).items = []
		elif o is AsSuper:
			(o as AsSuper).this_obj = null
			(o as AsSuper).level = null
		elif o is AsClip:
			(o as AsClip).target = null
	seen.clear()
	global = null
	object_proto = null
	function_proto = null
	array_proto = null
	string_proto = null
	number_proto = null
	boolean_proto = null
	movieclip_proto = null
	textfield_proto = null
	textformat_ctor = null
	thrown = null
	cur_movie = null
	classes = {}
	_timers = {}
	_native = null
	# the native core's per-object field cache holds the dictionaries / item lists of objects it read (by instance id,
	# 8k slots): let go of this VM's now, not when their slots are reused
	if ClassDB.class_has_method("Avm1Native", "flush_object_cache"):
		ClassDB.class_call_static("Avm1Native", "flush_object_cache")
