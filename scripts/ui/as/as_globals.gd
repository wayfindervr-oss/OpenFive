class_name AsGlobals
extends RefCounted
## The AS2 built-in library our VM provides: Object, Function, Array,
## String, Number, Boolean, Math, Date, global functions, timers,
## flash.geom.*, Color, TextFormat, ExternalInterface, MovieClipLoader, Stage,
## Key/Mouse/Selection stubs. Behaviour follows Adobe's public ActionScript 2.0
## Language Reference. MovieClip / TextField methods live in gfx_as_display.gd.

static func defn(vm: Avm1, obj: AsObject, name: String, fn: Callable, nargs := 0) -> AsFunction:
	var f := vm.make_native(name, fn, nargs)
	if name == "onEnterFrame":
		vm.enter_epoch += 1
	obj.props[name] = f
	obj.dont_enum[name] = true
	return f

static func accessor(vm: Avm1, obj: AsObject, name: String, getter: Callable, setter: Callable) -> void:
	var g := vm.make_native("get " + name, getter)
	var st: Variant = vm.make_native("set " + name, setter) if setter.is_valid() else null
	if name == "onEnterFrame":
		vm.enter_noindex = true
	obj.accessors[name] = [g, st]
	obj.dont_enum[name] = true

static func make_class(vm: Avm1, name: String, ctor: Callable, native_ctor: Callable = Callable()) -> AsFunction:
	var f := vm.make_native(name, ctor)
	var p := AsObject.new(vm.object_proto)
	p.cls = name
	p.props["constructor"] = f
	p.dont_enum["constructor"] = true
	f.props["prototype"] = p
	f.dont_enum["prototype"] = true
	if native_ctor.is_valid():
		f.native_ctor = native_ctor
	return f

static func arg(a: Array, i: int) -> Variant:
	return a[i] if i < a.size() else null

static func num(a: Array, i: int, def := NAN) -> float:
	if i >= a.size() or a[i] == null:
		return def
	return Avm1.to_number(a[i])

static func install(vm: Avm1) -> void:
	vm.object_proto = AsObject.new(null)
	vm.function_proto = AsObject.new(vm.object_proto)
	vm.function_proto.cls = "Function"
	var G := AsObject.new(vm.object_proto)
	G.cls = "Global"
	vm.global = G
	_object(vm, G)
	_function(vm, G)
	_array(vm, G)
	_string(vm, G)
	_number_boolean(vm, G)
	_math(vm, G)
	_functions(vm, G)
	_date(vm, G)
	_geom(vm, G)
	_misc(vm, G)
	GfxAsDisplay.install(vm, G)

# ---------------------------------------------------------------------------

static func _object(vm: Avm1, G: AsObject) -> void:
	var op := vm.object_proto
	var ctor := vm.make_native("Object", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		if a.size() > 0 and a[0] != null and not Avm1.is_null(a[0]):
			return v.to_object(a[0])
		return v.new_object())
	ctor.native_ctor = func(v: Avm1, a: Array) -> Variant:
		if a.size() > 0 and a[0] != null and not Avm1.is_null(a[0]):
			return v.to_object(a[0])
		return v.new_object()
	ctor.props["prototype"] = op
	op.props["constructor"] = ctor
	op.dont_enum["constructor"] = true
	G.props["Object"] = ctor
	defn(vm, ctor, "registerClass", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		var nm := v.to_str(arg(a, 0))
		if a.size() > 1 and a[1] is AsFunction:
			v.classes[nm] = a[1]
		else:
			v.classes.erase(nm)
		return true)
	defn(vm, op, "addProperty", func(v: Avm1, t: Variant, a: Array) -> Variant:
		if not (t is AsObject) or a.size() < 2:
			return false
		var nm := v.to_str(a[0])
		var g: Variant = a[1]
		var s: Variant = arg(a, 2)
		if not (g is AsFunction):
			return false
		if nm == "onEnterFrame":
			v.enter_noindex = true   # (perf round 72 (8): a getter runs on every lookup: the frame walk visits every clip)
			v.enter_epoch += 1
		(t as AsObject).accessors[nm] = [g, s if s is AsFunction else null]
		(t as AsObject).props.erase(nm)
		return true)
	defn(vm, op, "hasOwnProperty", func(v: Avm1, t: Variant, a: Array) -> Variant:
		if not (t is AsObject):
			return false
		var nm := v.to_str(arg(a, 0))
		var o: AsObject = t
		if o is AsArray:
			return (o as AsArray).has_property(nm) and (AsArray.index_of_name(nm) >= 0 or o.props.has(nm))
		return o.props.has(nm) or o.accessors.has(nm))
	defn(vm, op, "isPropertyEnumerable", func(v: Avm1, t: Variant, a: Array) -> Variant:
		if not (t is AsObject):
			return false
		var nm := v.to_str(arg(a, 0))
		return (t as AsObject).props.has(nm) and not (t as AsObject).dont_enum.has(nm))
	defn(vm, op, "isPrototypeOf", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var o: Variant = arg(a, 0)
		if not (o is AsObject):
			return false
		var p: AsObject = (o as AsObject).proto
		while p != null:
			if p == t:
				return true
			p = p.proto
		return false)
	defn(vm, op, "toString", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		if t is AsFunction:
			return "[type Function]"
		if t is AsObject and (t as AsObject).display() != null:
			return (t as AsObject).display().target_path()
		return "[object Object]")
	defn(vm, op, "valueOf", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		return t)
	defn(vm, op, "watch", func(_v: Avm1, _t: Variant, _a: Array) -> Variant:
		return false)
	defn(vm, op, "unwatch", func(_v: Avm1, _t: Variant, _a: Array) -> Variant:
		return false)

static func _function(vm: Avm1, G: AsObject) -> void:
	var fp := vm.function_proto
	var ctor := vm.make_native("Function", func(_v: Avm1, _t: Variant, _a: Array) -> Variant:
		return null)
	ctor.props["prototype"] = fp
	fp.props["constructor"] = ctor
	fp.dont_enum["constructor"] = true
	G.props["Function"] = ctor
	defn(vm, fp, "apply", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var args: Array = []
		var lst: Variant = arg(a, 1)
		if lst is AsArray:
			args = (lst as AsArray).items.duplicate()
		elif lst is AsObject:
			var n := int(Avm1.to_number(v.get_member(lst, "length")))
			for i in n:
				args.append(v.get_member(lst, str(i)))
		var th: Variant = arg(a, 0)
		return v.call_function(t, null if Avm1.is_null(th) else th, args))
	defn(vm, fp, "call", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var th: Variant = arg(a, 0)
		return v.call_function(t, null if Avm1.is_null(th) else th, a.slice(1)))

# ---------------------------------------------------------------------------

static func _array(vm: Avm1, G: AsObject) -> void:
	var call_f := func(v: Avm1, _t: Variant, a: Array) -> Variant:
		return _new_array(v, a)
	var new_f := func(v: Avm1, a: Array) -> Variant:
		return _new_array(v, a)
	var cls := make_class(vm, "Array", call_f, new_f)
	vm.array_proto = cls.props["prototype"]
	vm.array_proto.cls = "Array"
	G.props["Array"] = cls
	cls.props["CASEINSENSITIVE"] = 1.0
	cls.props["DESCENDING"] = 2.0
	cls.props["UNIQUESORT"] = 4.0
	cls.props["RETURNINDEXEDARRAY"] = 8.0
	cls.props["NUMERIC"] = 16.0
	var ap := vm.array_proto
	defn(vm, ap, "push", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsArray:
			(t as AsArray).items.append_array(a)
			return float((t as AsArray).items.size())
		return null)
	defn(vm, ap, "pop", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		if t is AsArray and not (t as AsArray).items.is_empty():
			return (t as AsArray).items.pop_back()
		return null)
	defn(vm, ap, "shift", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		if t is AsArray and not (t as AsArray).items.is_empty():
			return (t as AsArray).items.pop_front()
		return null)
	defn(vm, ap, "unshift", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsArray:
			var it: Array = (t as AsArray).items
			for i in range(a.size() - 1, -1, -1):
				it.push_front(a[i])
			return float(it.size())
		return null)
	defn(vm, ap, "splice", func(v: Avm1, t: Variant, a: Array) -> Variant:
		if not (t is AsArray):
			return null
		var it: Array = (t as AsArray).items
		var n := it.size()
		var s := int(num(a, 0, 0.0))
		if s < 0:
			s = max(n + s, 0)
		s = min(s, n)
		var cnt := n - s if a.size() < 2 else clampi(int(num(a, 1, 0.0)), 0, n - s)
		var removed := it.slice(s, s + cnt)
		var tail := it.slice(s + cnt)
		it.resize(s)
		it.append_array(a.slice(2))
		it.append_array(tail)
		return v.new_array(removed))
	defn(vm, ap, "slice", func(v: Avm1, t: Variant, a: Array) -> Variant:
		if not (t is AsArray):
			return null
		var it: Array = (t as AsArray).items
		var n := it.size()
		var s := int(num(a, 0, 0.0))
		var e := n if a.size() < 2 or a[1] == null else int(num(a, 1, float(n)))
		if s < 0:
			s = max(n + s, 0)
		if e < 0:
			e = max(n + e, 0)
		return v.new_array(it.slice(min(s, n), min(e, n))))
	defn(vm, ap, "concat", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var out: Array = (t as AsArray).items.duplicate() if t is AsArray else []
		for x in a:
			if x is AsArray:
				out.append_array((x as AsArray).items)
			else:
				out.append(x)
		return v.new_array(out))
	defn(vm, ap, "join", func(v: Avm1, t: Variant, a: Array) -> Variant:
		if not (t is AsArray):
			return ""
		var sep := "," if a.is_empty() or a[0] == null else v.to_str(a[0])
		var parts: PackedStringArray = []
		for x in (t as AsArray).items:
			parts.append("" if x == null else v.to_str(x))
		return sep.join(parts))
	defn(vm, ap, "toString", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		if not (t is AsArray):
			return ""
		var parts: PackedStringArray = []
		for x in (t as AsArray).items:
			parts.append("" if x == null else v.to_str(x))
		return ",".join(parts))
	defn(vm, ap, "reverse", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		if t is AsArray:
			(t as AsArray).items.reverse()
		return t)
	defn(vm, ap, "sort", func(v: Avm1, t: Variant, a: Array) -> Variant:
		return _sort(v, t, a, null))
	defn(vm, ap, "sortOn", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var fields: Array = []
		var f0: Variant = arg(a, 0)
		if f0 is AsArray:
			for x in (f0 as AsArray).items:
				fields.append(v.to_str(x))
		else:
			fields.append(v.to_str(f0))
		return _sort(v, t, a.slice(1), fields))

static func _new_array(v: Avm1, a: Array) -> AsArray:
	if a.size() == 1 and (typeof(a[0]) == TYPE_FLOAT or typeof(a[0]) == TYPE_INT):
		var arr := v.new_array()
		arr.items.resize(int(a[0]))
		return arr
	return v.new_array(a.duplicate())

static func _sort(v: Avm1, t: Variant, a: Array, fields: Variant) -> Variant:
	if not (t is AsArray):
		return t
	var arr: AsArray = t
	var cmp: Variant = null
	var opts := 0
	if a.size() > 0 and a[0] is AsFunction:
		cmp = a[0]
		opts = int(num(a, 1, 0.0))
	elif a.size() > 0:
		opts = int(num(a, 0, 0.0))
	var keyed: Array = []
	for i in arr.items.size():
		keyed.append([arr.items[i], i])
	var cmpf := func(x: Array, y: Array) -> bool:
		var r := 0.0
		if cmp != null:
			r = Avm1.to_number(v.call_function(cmp, null, [x[0], y[0]]))
		else:
			var fl: Array = fields if fields is Array else [null]
			for f in fl:
				var xv: Variant = x[0] if f == null else v.get_member(x[0], f)
				var yv: Variant = y[0] if f == null else v.get_member(y[0], f)
				if opts & 16:
					var xn := Avm1.to_number(xv)
					var yn := Avm1.to_number(yv)
					r = -1.0 if xn < yn else (1.0 if xn > yn else 0.0)
				else:
					var xs := v.to_str(xv)
					var ys := v.to_str(yv)
					if opts & 1:
						xs = xs.to_lower()
						ys = ys.to_lower()
					r = -1.0 if xs < ys else (1.0 if xs > ys else 0.0)
				if r != 0.0:
					break
		if opts & 2:
			r = -r
		if r == 0.0:
			return x[1] < y[1]
		return r < 0.0
	keyed.sort_custom(cmpf)
	if opts & 8:
		var idx: Array = []
		for k in keyed:
			idx.append(float(k[1]))
		return v.new_array(idx)
	for i in keyed.size():
		arr.items[i] = keyed[i][0]
	return arr

# ---------------------------------------------------------------------------

static func _this_str(v: Avm1, t: Variant) -> String:
	if typeof(t) == TYPE_STRING:
		return t
	return v.to_str(t)

static func _string(vm: Avm1, G: AsObject) -> void:
	var call_f := func(v: Avm1, t: Variant, a: Array) -> Variant:
		var s := "" if a.is_empty() else v.to_str(a[0])
		if t is AsObject and (t as AsObject).cls == "String":
			(t as AsObject).native = s
		return s
	var new_f := func(v: Avm1, a: Array) -> Variant:
		var o := AsObject.new(v.string_proto)
		o.cls = "String"
		o.native = "" if a.is_empty() else v.to_str(a[0])
		return o
	var cls := make_class(vm, "String", call_f, new_f)
	vm.string_proto = cls.props["prototype"]
	G.props["String"] = cls
	var sp := vm.string_proto
	defn(vm, cls, "fromCharCode", func(_v: Avm1, _t: Variant, a: Array) -> Variant:
		var s := ""
		for x in a:
			s += String.chr(int(Avm1.to_number(x)))
		return s)
	defn(vm, sp, "toString", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		return _this_str(v, t))
	defn(vm, sp, "valueOf", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		return _this_str(v, t))
	defn(vm, sp, "charAt", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var s := _this_str(v, t)
		var i := int(num(a, 0, 0.0))
		return s.substr(i, 1) if i >= 0 and i < s.length() else "")
	defn(vm, sp, "charCodeAt", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var s := _this_str(v, t)
		var i := int(num(a, 0, 0.0))
		return float(s.unicode_at(i)) if i >= 0 and i < s.length() else NAN)
	defn(vm, sp, "indexOf", func(v: Avm1, t: Variant, a: Array) -> Variant:
		return float(_this_str(v, t).find(v.to_str(arg(a, 0)), max(int(num(a, 1, 0.0)), 0))))
	defn(vm, sp, "lastIndexOf", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var s := _this_str(v, t)
		var from := s.length() if a.size() < 2 else int(num(a, 1, float(s.length())))
		return float(s.rfind(v.to_str(arg(a, 0)), from)))
	defn(vm, sp, "substr", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var s := _this_str(v, t)
		var st := int(num(a, 0, 0.0))
		if st < 0:
			st = max(s.length() + st, 0)
		var ln := s.length() - st if a.size() < 2 or a[1] == null else int(num(a, 1, 0.0))
		return s.substr(st, max(ln, 0)))
	defn(vm, sp, "substring", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var s := _this_str(v, t)
		var st := clampi(int(num(a, 0, 0.0)), 0, s.length())
		var en := s.length() if a.size() < 2 or a[1] == null else clampi(int(num(a, 1, 0.0)), 0, s.length())
		if st > en:
			var tmp := st
			st = en
			en = tmp
		return s.substr(st, en - st))
	defn(vm, sp, "slice", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var s := _this_str(v, t)
		var n := s.length()
		var st := int(num(a, 0, 0.0))
		var en := n if a.size() < 2 or a[1] == null else int(num(a, 1, float(n)))
		if st < 0:
			st = max(n + st, 0)
		if en < 0:
			en = max(n + en, 0)
		return s.substr(min(st, n), max(min(en, n) - st, 0)))
	defn(vm, sp, "split", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var s := _this_str(v, t)
		var out: Array = []
		if a.is_empty() or a[0] == null:
			out.append(s)
		else:
			var d := v.to_str(a[0])
			if d.is_empty():
				for c in s:
					out.append(c)
			else:
				for part in s.split(d):
					out.append(part)
		if a.size() > 1 and a[1] != null:
			out = out.slice(0, int(num(a, 1, 0.0)))
		return v.new_array(out))
	defn(vm, sp, "toUpperCase", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		return _this_str(v, t).to_upper())
	defn(vm, sp, "toLowerCase", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		return _this_str(v, t).to_lower())
	defn(vm, sp, "concat", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var s := _this_str(v, t)
		for x in a:
			s += v.to_str(x)
		return s)

static func _number_boolean(vm: Avm1, G: AsObject) -> void:
	var ncall := func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var n := 0.0 if a.is_empty() else Avm1.to_number(a[0])
		if t is AsObject and (t as AsObject).cls == "Number":
			(t as AsObject).native = n
		return n
	var nnew := func(v: Avm1, a: Array) -> Variant:
		var o := AsObject.new(v.number_proto)
		o.cls = "Number"
		o.native = 0.0 if a.is_empty() else Avm1.to_number(a[0])
		return o
	var ncls := make_class(vm, "Number", ncall, nnew)
	vm.number_proto = ncls.props["prototype"]
	G.props["Number"] = ncls
	ncls.props["MAX_VALUE"] = 1.79769313486231e+308
	ncls.props["MIN_VALUE"] = 4.9406564584124654e-324
	ncls.props["NaN"] = NAN
	ncls.props["POSITIVE_INFINITY"] = INF
	ncls.props["NEGATIVE_INFINITY"] = -INF
	defn(vm, vm.number_proto, "toString", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var n := Avm1.to_number(t)
		var radix := int(num(a, 0, 10.0))
		if radix == 10 or radix < 2 or radix > 36 or is_nan(n):
			return Avm1.num_to_str(n)
		var i := int(n)
		var neg := i < 0
		i = absi(i)
		var digits := "0123456789abcdefghijklmnopqrstuvwxyz"
		var s := ""
		if i == 0:
			s = "0"
		while i > 0:
			s = digits[i % radix] + s
			i /= radix
		return ("-" + s) if neg else s)
	defn(vm, vm.number_proto, "valueOf", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		return Avm1.to_number(t))
	var bcall := func(_v: Avm1, _t: Variant, a: Array) -> Variant:
		return false if a.is_empty() else Avm1.to_bool(a[0])
	var bnew := func(v: Avm1, a: Array) -> Variant:
		var o := AsObject.new(v.boolean_proto)
		o.cls = "Boolean"
		o.native = false if a.is_empty() else Avm1.to_bool(a[0])
		return o
	var bcls := make_class(vm, "Boolean", bcall, bnew)
	vm.boolean_proto = bcls.props["prototype"]
	G.props["Boolean"] = bcls
	defn(vm, vm.boolean_proto, "toString", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		var b: Variant = (t as AsObject).native if t is AsObject else t
		return "true" if Avm1.to_bool(b) else "false")
	defn(vm, vm.boolean_proto, "valueOf", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		return Avm1.to_bool((t as AsObject).native if t is AsObject else t))

static func _math(vm: Avm1, G: AsObject) -> void:
	var M := vm.new_object()
	M.cls = "Math"
	G.props["Math"] = M
	M.props["PI"] = PI
	M.props["E"] = exp(1.0)
	M.props["LN2"] = log(2.0)
	M.props["LN10"] = log(10.0)
	M.props["LOG2E"] = 1.0 / log(2.0)
	M.props["LOG10E"] = 1.0 / log(10.0)
	M.props["SQRT2"] = sqrt(2.0)
	M.props["SQRT1_2"] = sqrt(0.5)
	defn(vm, M, "abs", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return absf(num(a, 0)))
	defn(vm, M, "floor", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return floor(num(a, 0)))
	defn(vm, M, "ceil", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return ceil(num(a, 0)))
	defn(vm, M, "round", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return floor(num(a, 0) + 0.5))
	defn(vm, M, "sqrt", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return sqrt(num(a, 0)))
	defn(vm, M, "sin", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return sin(num(a, 0)))
	defn(vm, M, "cos", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return cos(num(a, 0)))
	defn(vm, M, "tan", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return tan(num(a, 0)))
	defn(vm, M, "asin", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return asin(num(a, 0)))
	defn(vm, M, "acos", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return acos(num(a, 0)))
	defn(vm, M, "atan", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return atan(num(a, 0)))
	defn(vm, M, "atan2", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return atan2(num(a, 0), num(a, 1)))
	defn(vm, M, "exp", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return exp(num(a, 0)))
	defn(vm, M, "log", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return log(num(a, 0)))
	defn(vm, M, "pow", func(_v: Avm1, _t: Variant, a: Array) -> Variant: return pow(num(a, 0), num(a, 1)))
	defn(vm, M, "random", func(v: Avm1, _t: Variant, _a: Array) -> Variant: return v.rng.randf())
	defn(vm, M, "min", func(_v: Avm1, _t: Variant, a: Array) -> Variant:
		var r := INF
		for x in a:
			var n := Avm1.to_number(x)
			if is_nan(n):
				return NAN
			r = minf(r, n)
		return r)
	defn(vm, M, "max", func(_v: Avm1, _t: Variant, a: Array) -> Variant:
		var r := -INF
		for x in a:
			var n := Avm1.to_number(x)
			if is_nan(n):
				return NAN
			r = maxf(r, n)
		return r)

static func _functions(vm: Avm1, G: AsObject) -> void:
	G.props["NaN"] = NAN
	G.props["Infinity"] = INF
	defn(vm, G, "parseInt", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		var s := v.to_str(arg(a, 0)).strip_edges()
		var radix := int(num(a, 1, 0.0))
		var neg := false
		if s.begins_with("-"):
			neg = true
			s = s.substr(1)
		elif s.begins_with("+"):
			s = s.substr(1)
		if (radix == 0 or radix == 16) and (s.begins_with("0x") or s.begins_with("0X")):
			s = s.substr(2)
			radix = 16
		if radix == 0:
			radix = 10
		var digits := "0123456789abcdefghijklmnopqrstuvwxyz"
		var r := 0.0
		var any := false
		for c in s.to_lower():
			var d := digits.find(c)
			if d < 0 or d >= radix:
				break
			r = r * radix + d
			any = true
		if not any:
			return NAN
		return -r if neg else r)
	defn(vm, G, "parseFloat", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		var s := v.to_str(arg(a, 0)).strip_edges()
		var j := 0
		var seen_dot := false
		var seen_e := false
		while j < s.length():
			var c := s[j]
			if c >= "0" and c <= "9":
				j += 1
			elif (c == "-" or c == "+") and (j == 0 or s[j - 1] == "e" or s[j - 1] == "E"):
				j += 1
			elif c == "." and not seen_dot and not seen_e:
				seen_dot = true
				j += 1
			elif (c == "e" or c == "E") and not seen_e and j > 0:
				seen_e = true
				j += 1
			else:
				break
		var t := s.substr(0, j)
		return t.to_float() if t.is_valid_float() else NAN)
	defn(vm, G, "isNaN", func(_v: Avm1, _t: Variant, a: Array) -> Variant:
		return is_nan(num(a, 0)))
	defn(vm, G, "isFinite", func(_v: Avm1, _t: Variant, a: Array) -> Variant:
		var n := num(a, 0)
		return not (is_nan(n) or is_inf(n)))
	defn(vm, G, "escape", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		return v.to_str(arg(a, 0)).uri_encode())
	defn(vm, G, "unescape", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		return v.to_str(arg(a, 0)).uri_decode())
	defn(vm, G, "getTimer", func(v: Avm1, _t: Variant, _a: Array) -> Variant:
		return float(v.now_msec()))
	defn(vm, G, "trace", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		v.trace_log.append(v.to_str(arg(a, 0)))
		return null)
	defn(vm, G, "updateAfterEvent", func(_v: Avm1, _t: Variant, _a: Array) -> Variant:
		return null)
	defn(vm, G, "getVersion", func(_v: Avm1, _t: Variant, _a: Array) -> Variant:
		return "WIN 8,0,0,0")
	defn(vm, G, "ASSetPropFlags", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		var o: Variant = arg(a, 0)
		if not (o is AsObject):
			return null
		var obj: AsObject = o
		var names: Array = []
		var p: Variant = arg(a, 1)
		if p == null or Avm1.is_null(p):
			names = obj.props.keys()
		elif p is AsArray:
			for x in (p as AsArray).items:
				names.append(v.to_str(x))
		else:
			names = Array(v.to_str(p).split(","))
		var set_f := int(num(a, 2, 0.0))
		var clr_f := int(num(a, 3, 0.0))
		for nm in names:
			if set_f & 1:
				obj.dont_enum[nm] = true
			if clr_f & 1:
				obj.dont_enum.erase(nm)
			if set_f & 4:
				obj.read_only[nm] = true
			if clr_f & 4:
				obj.read_only.erase(nm)
		return null)
	# timers
	var make_timer := func(v: Avm1, a: Array, repeat: bool) -> Variant:
		if a.is_empty():
			return null
		var target: Variant = null
		var fn: Variant = null
		var ms := 0.0
		var rest: Array = []
		if a[0] is AsFunction:
			fn = a[0]
			ms = num(a, 1, 0.0)
			rest = a.slice(2)
		elif a[0] is AsObject and a.size() >= 3:
			target = a[0]
			fn = v.to_str(a[1])
			ms = num(a, 2, 0.0)
			rest = a.slice(3)
		else:
			return null
		return float(v.add_timer(target, fn, ms, rest, repeat))
	defn(vm, G, "setInterval", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		return make_timer.call(v, a, true))
	defn(vm, G, "setTimeout", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		return make_timer.call(v, a, false))
	defn(vm, G, "clearInterval", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		v.clear_timer(int(num(a, 0, -1.0)))
		return null)
	defn(vm, G, "clearTimeout", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		v.clear_timer(int(num(a, 0, -1.0)))
		return null)

# ---------------------------------------------------------------------------

static func _date(vm: Avm1, G: AsObject) -> void:
	var make := func(v: Avm1, a: Array) -> Variant:
		var o := AsObject.new(null)
		o.cls = "Date"
		var ms := Time.get_unix_time_from_system() * 1000.0
		if a.size() == 1:
			ms = Avm1.to_number(a[0])
		elif a.size() >= 2:
			var d := {"year": int(num(a, 0)), "month": int(num(a, 1)) + 1, "day": int(num(a, 2, 1.0)),
				"hour": int(num(a, 3, 0.0)), "minute": int(num(a, 4, 0.0)), "second": int(num(a, 5, 0.0))}
			ms = Time.get_unix_time_from_datetime_dict(d) * 1000.0 + num(a, 6, 0.0)
		o.native = ms
		return o
	var dcall := func(_v: Avm1, _t: Variant, _a: Array) -> Variant:
		return Time.get_datetime_string_from_system()
	var dnew := func(v: Avm1, a: Array) -> Variant:
		var o: AsObject = make.call(v, a)
		o.proto = v.global.props["Date"].props["prototype"]
		return o
	var cls := make_class(vm, "Date", dcall, dnew)
	G.props["Date"] = cls
	var dp: AsObject = cls.props["prototype"]
	var field := func(key: String) -> Callable:
		return func(_v: Avm1, t: Variant, _a: Array) -> Variant:
			if not (t is AsObject):
				return NAN
			var ms: float = (t as AsObject).native if (t as AsObject).native is float else 0.0
			var d := Time.get_datetime_dict_from_unix_time(int(ms / 1000.0))
			match key:
				"ms":
					return fmod(ms, 1000.0)
				"month":
					return float(d["month"] - 1)
				"weekday":
					return float(d["weekday"])
			return float(d[key])
	for pair in [["getFullYear", "year"], ["getMonth", "month"], ["getDate", "day"], ["getDay", "weekday"],
			["getHours", "hour"], ["getMinutes", "minute"], ["getSeconds", "second"], ["getMilliseconds", "ms"]]:
		defn(vm, dp, pair[0], field.call(pair[1]))
	defn(vm, dp, "getTime", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		return (t as AsObject).native if t is AsObject else NAN)
	defn(vm, dp, "valueOf", func(_v: Avm1, t: Variant, _a: Array) -> Variant:
		return (t as AsObject).native if t is AsObject else NAN)
	defn(vm, dp, "setTime", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject:
			(t as AsObject).native = num(a, 0, 0.0)
		return num(a, 0, 0.0))

# ---------------------------------------------------------------------------

static func _pkg(vm: Avm1, G: AsObject, path: String) -> AsObject:
	var cur := G
	for p in path.split("."):
		var nxt: Variant = cur.props.get(p)
		if not (nxt is AsObject):
			nxt = vm.new_object()
			cur.props[p] = nxt
		cur = nxt
	return cur

static func _geom(vm: Avm1, G: AsObject) -> void:
	var geom := _pkg(vm, G, "flash.geom")
	# Point
	var point := make_class(vm, "Point", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject:
			(t as AsObject).props["x"] = num(a, 0, 0.0)
			(t as AsObject).props["y"] = num(a, 1, 0.0)
		return null)
	geom.props["Point"] = point
	# Rectangle
	var rect := make_class(vm, "Rectangle", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject:
			var o: AsObject = t
			o.props["x"] = num(a, 0, 0.0)
			o.props["y"] = num(a, 1, 0.0)
			o.props["width"] = num(a, 2, 0.0)
			o.props["height"] = num(a, 3, 0.0)
		return null)
	geom.props["Rectangle"] = rect
	# Matrix
	var matrix := make_class(vm, "Matrix", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject:
			var o: AsObject = t
			o.props["a"] = num(a, 0, 1.0)
			o.props["b"] = num(a, 1, 0.0)
			o.props["c"] = num(a, 2, 0.0)
			o.props["d"] = num(a, 3, 1.0)
			o.props["tx"] = num(a, 4, 0.0)
			o.props["ty"] = num(a, 5, 0.0)
		return null)
	geom.props["Matrix"] = matrix
	var mp: AsObject = matrix.props["prototype"]
	defn(vm, mp, "identity", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		set_matrix(v, t, Transform2D.IDENTITY)
		return null)
	defn(vm, mp, "translate", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var m := get_matrix(v, t)
		m.origin += Vector2(num(a, 0, 0.0), num(a, 1, 0.0))
		set_matrix(v, t, m)
		return null)
	defn(vm, mp, "scale", func(v: Avm1, t: Variant, a: Array) -> Variant:
		set_matrix(v, t, Transform2D.IDENTITY.scaled(Vector2(num(a, 0, 1.0), num(a, 1, 1.0))) * get_matrix(v, t))
		return null)
	defn(vm, mp, "rotate", func(v: Avm1, t: Variant, a: Array) -> Variant:
		set_matrix(v, t, Transform2D(num(a, 0, 0.0), Vector2.ZERO) * get_matrix(v, t))
		return null)
	defn(vm, mp, "concat", func(v: Avm1, t: Variant, a: Array) -> Variant:
		set_matrix(v, t, get_matrix(v, arg(a, 0)) * get_matrix(v, t))
		return null)
	defn(vm, mp, "invert", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		set_matrix(v, t, get_matrix(v, t).affine_inverse())
		return null)
	defn(vm, mp, "clone", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		var o: Variant = v.construct(matrix, [])
		set_matrix(v, o, get_matrix(v, t))
		return o)
	defn(vm, mp, "createBox", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var m := Transform2D(num(a, 2, 0.0), Vector2(num(a, 3, 0.0), num(a, 4, 0.0)))
		m = m.scaled_local(Vector2(num(a, 0, 1.0), num(a, 1, 1.0)))
		set_matrix(v, t, m)
		return null)
	defn(vm, mp, "createGradientBox", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var w := num(a, 0, 0.0)
		var h := num(a, 1, 0.0)
		var m := Transform2D(num(a, 2, 0.0), Vector2(num(a, 3, 0.0) + w * 0.5, num(a, 4, 0.0) + h * 0.5))
		m = m.scaled_local(Vector2(w / 1638.4, h / 1638.4))
		set_matrix(v, t, m)
		return null)
	defn(vm, mp, "transformPoint", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var p: Variant = arg(a, 0)
		var q := get_matrix(v, t) * Vector2(Avm1.to_number(v.get_member(p, "x")), Avm1.to_number(v.get_member(p, "y")))
		return v.construct(point, [q.x, q.y]))
	# ColorTransform
	var ct := make_class(vm, "ColorTransform", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject:
			var o: AsObject = t
			var keys := ["redMultiplier", "greenMultiplier", "blueMultiplier", "alphaMultiplier",
				"redOffset", "greenOffset", "blueOffset", "alphaOffset"]
			for i in 8:
				o.props[keys[i]] = num(a, i, 1.0 if i < 4 else 0.0)
		return null)
	geom.props["ColorTransform"] = ct
	var ctp: AsObject = ct.props["prototype"]
	var rgb_get := func(v: Avm1, t: Variant, _a: Array) -> Variant:
		var r := int(Avm1.to_number(v.get_member(t, "redOffset")))
		var g := int(Avm1.to_number(v.get_member(t, "greenOffset")))
		var b := int(Avm1.to_number(v.get_member(t, "blueOffset")))
		return float((r << 16) | (g << 8) | b)
	var rgb_set := func(_v: Avm1, t: Variant, a: Array) -> Variant:
		var c := Avm1.to_uint32(arg(a, 0))
		if t is AsObject:
			var o: AsObject = t
			o.props["redMultiplier"] = 0.0
			o.props["greenMultiplier"] = 0.0
			o.props["blueMultiplier"] = 0.0
			o.props["redOffset"] = float((c >> 16) & 255)
			o.props["greenOffset"] = float((c >> 8) & 255)
			o.props["blueOffset"] = float(c & 255)
		return null
	accessor(vm, ctp, "rgb", rgb_get, rgb_set)
	defn(vm, ctp, "concat", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var x := cxform_from(v, t)
		var y := cxform_from(v, arg(a, 0))
		cxform_to(v, t, GfxCxform.concat(x, y))
		return null)
	# Transform (wraps a movie clip)
	var tr := make_class(vm, "Transform", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject:
			(t as AsObject).native = arg(a, 0)
		return null)
	geom.props["Transform"] = tr
	var trp: AsObject = tr.props["prototype"]
	var ct_get := func(v: Avm1, t: Variant, _a: Array) -> Variant:
		var clip: Variant = _transform_clip(t)
		var o: Variant = v.construct(ct, [])
		if clip != null:
			cxform_to(v, o, clip.cxform)
		return o
	var ct_set := func(v: Avm1, t: Variant, a: Array) -> Variant:
		var clip: Variant = _transform_clip(t)
		if clip != null:
			clip.cxform = cxform_from(v, arg(a, 0))
			clip.mark_dirty()
		return null
	accessor(vm, trp, "colorTransform", ct_get, ct_set)
	var m_get := func(v: Avm1, t: Variant, _a: Array) -> Variant:
		var clip: Variant = _transform_clip(t)
		var o: Variant = v.construct(matrix, [])
		if clip != null:
			set_matrix(v, o, clip.get_matrix())
		return o
	var m_set := func(v: Avm1, t: Variant, a: Array) -> Variant:
		var clip: Variant = _transform_clip(t)
		if clip != null:
			clip.set_matrix(get_matrix(v, arg(a, 0)))
		return null
	accessor(vm, trp, "matrix", m_get, m_set)
	var cm_get := func(v: Avm1, t: Variant, _a: Array) -> Variant:
		var clip: Variant = _transform_clip(t)
		var o: Variant = v.construct(matrix, [])
		if clip != null:
			set_matrix(v, o, clip.world_matrix())
		return o
	accessor(vm, trp, "concatenatedMatrix", cm_get, Callable())

static func _transform_clip(t: Variant) -> Variant:
	if t is AsObject:
		var c: Variant = (t as AsObject).native
		if c is AsObject:
			return (c as AsObject).display()
	return null

static func get_matrix(v: Avm1, o: Variant) -> Transform2D:
	if not (o is AsObject):
		return Transform2D.IDENTITY
	var a := Avm1.to_number(v.get_member(o, "a"))
	var b := Avm1.to_number(v.get_member(o, "b"))
	var c := Avm1.to_number(v.get_member(o, "c"))
	var d := Avm1.to_number(v.get_member(o, "d"))
	var tx := Avm1.to_number(v.get_member(o, "tx"))
	var ty := Avm1.to_number(v.get_member(o, "ty"))
	return Transform2D(Vector2(a, b), Vector2(c, d), Vector2(tx, ty))

static func set_matrix(v: Avm1, o: Variant, m: Transform2D) -> void:
	if not (o is AsObject):
		return
	v.set_member(o, "a", m.x.x)
	v.set_member(o, "b", m.x.y)
	v.set_member(o, "c", m.y.x)
	v.set_member(o, "d", m.y.y)
	v.set_member(o, "tx", m.origin.x)
	v.set_member(o, "ty", m.origin.y)

static func cxform_from(v: Avm1, o: Variant) -> GfxCxform:
	var c := GfxCxform.new()
	if not (o is AsObject):
		return c
	c.mul = Color(Avm1.to_number(v.get_member(o, "redMultiplier")), Avm1.to_number(v.get_member(o, "greenMultiplier")),
		Avm1.to_number(v.get_member(o, "blueMultiplier")), Avm1.to_number(v.get_member(o, "alphaMultiplier")))
	c.add = Color(Avm1.to_number(v.get_member(o, "redOffset")) / 255.0, Avm1.to_number(v.get_member(o, "greenOffset")) / 255.0,
		Avm1.to_number(v.get_member(o, "blueOffset")) / 255.0, Avm1.to_number(v.get_member(o, "alphaOffset")) / 255.0)
	return c

static func cxform_to(v: Avm1, o: Variant, c: GfxCxform) -> void:
	if not (o is AsObject):
		return
	v.set_member(o, "redMultiplier", c.mul.r)
	v.set_member(o, "greenMultiplier", c.mul.g)
	v.set_member(o, "blueMultiplier", c.mul.b)
	v.set_member(o, "alphaMultiplier", c.mul.a)
	v.set_member(o, "redOffset", c.add.r * 255.0)
	v.set_member(o, "greenOffset", c.add.g * 255.0)
	v.set_member(o, "blueOffset", c.add.b * 255.0)
	v.set_member(o, "alphaOffset", c.add.a * 255.0)

# ---------------------------------------------------------------------------

static func _misc(vm: Avm1, G: AsObject) -> void:
	# Color (deprecated AS1 class, used throughout GTA's movies)
	var color := make_class(vm, "Color", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject:
			(t as AsObject).native = arg(a, 0)
		return null)
	G.props["Color"] = color
	var cp: AsObject = color.props["prototype"]
	var clip_of := func(v: Avm1, t: Variant) -> Variant:
		if not (t is AsObject):
			return null
		var tg: Variant = (t as AsObject).native
		if tg is AsObject:
			return (tg as AsObject).display()
		if typeof(tg) == TYPE_STRING and v.host != null:
			return null
		return null
	defn(vm, cp, "setRGB", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var clip: Variant = clip_of.call(v, t)
		if clip != null:
			var c := Avm1.to_uint32(arg(a, 0))
			var cx := GfxCxform.new()
			cx.mul = Color(0, 0, 0, clip.cxform.mul.a)
			cx.add = Color(((c >> 16) & 255) / 255.0, ((c >> 8) & 255) / 255.0, (c & 255) / 255.0, clip.cxform.add.a)
			clip.cxform = cx
			clip.mark_dirty()
		return null)
	defn(vm, cp, "getRGB", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		var clip: Variant = clip_of.call(v, t)
		if clip == null:
			return 0.0
		var ad: Color = clip.cxform.add
		return float((int(ad.r * 255) << 16) | (int(ad.g * 255) << 8) | int(ad.b * 255)))
	defn(vm, cp, "setTransform", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var clip: Variant = clip_of.call(v, t)
		var o: Variant = arg(a, 0)
		if clip != null and o is AsObject:
			var cx: GfxCxform = clip.cxform.copy()
			var keys := [["ra", "rb"], ["ga", "gb"], ["ba", "bb"], ["aa", "ab"]]
			for i in 4:
				var pm: Variant = v.get_member(o, keys[i][0])
				var pa: Variant = v.get_member(o, keys[i][1])
				if pm != null:
					cx.mul[i] = Avm1.to_number(pm) / 100.0
				if pa != null:
					cx.add[i] = Avm1.to_number(pa) / 255.0
			clip.cxform = cx
			clip.mark_dirty()
		return null)
	defn(vm, cp, "getTransform", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		var clip: Variant = clip_of.call(v, t)
		var o := v.new_object()
		var cx: GfxCxform = clip.cxform if clip != null else GfxCxform.new()
		var keys := [["ra", "rb"], ["ga", "gb"], ["ba", "bb"], ["aa", "ab"]]
		for i in 4:
			o.props[keys[i][0]] = cx.mul[i] * 100.0
			o.props[keys[i][1]] = cx.add[i] * 255.0
		return o)
	# TextFormat
	var tf := make_class(vm, "TextFormat", func(v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject:
			var o: AsObject = t
			var keys := ["font", "size", "color", "bold", "italic", "underline", "url", "target", "align",
				"leftMargin", "rightMargin", "indent", "leading"]
			for k in keys:
				o.props[k] = Avm1.NULL
			for i in min(a.size(), keys.size()):
				o.props[keys[i]] = a[i]
			for k in ["blockIndent", "bullet", "tabStops", "letterSpacing", "kerning"]:
				o.props[k] = Avm1.NULL
		return null)
	G.props["TextFormat"] = tf
	vm.textformat_ctor = tf
	# ExternalInterface: calls into the game (GfxPlayer.external_call)
	var ext := _pkg(vm, G, "flash.external")
	var ei := vm.new_object()
	ext.props["ExternalInterface"] = ei
	ei.props["available"] = true
	defn(vm, ei, "call", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		if v.host != null and a.size() > 0:
			return v.host.external_call(v.to_str(a[0]), a.slice(1))
		return null)
	defn(vm, ei, "addCallback", func(_v: Avm1, _t: Variant, _a: Array) -> Variant:
		return true)
	# MovieClipLoader
	var mcl := make_class(vm, "MovieClipLoader", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		if t is AsObject:
			(t as AsObject).native = {"listeners": [t]}
		return null)
	G.props["MovieClipLoader"] = mcl
	var mclp: AsObject = mcl.props["prototype"]
	defn(vm, mclp, "addListener", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject and (t as AsObject).native is Dictionary and a.size() > 0:
			(t as AsObject).native["listeners"].append(a[0])
		return true)
	defn(vm, mclp, "removeListener", func(_v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject and (t as AsObject).native is Dictionary and a.size() > 0:
			(t as AsObject).native["listeners"].erase(a[0])
		return true)
	defn(vm, mclp, "loadClip", func(v: Avm1, t: Variant, a: Array) -> Variant:
		var url := v.to_str(arg(a, 0))
		var tgt: Variant = arg(a, 1)
		var clip: Variant = null
		if tgt is AsObject:
			clip = (tgt as AsObject).display()
		if clip == null or v.host == null:
			return false
		v.host.load_clip(url, clip, t)
		return true)
	defn(vm, mclp, "unloadClip", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		var tgt: Variant = arg(a, 0)
		if tgt is AsObject and (tgt as AsObject).display() != null:
			(tgt as AsObject).display().unload_content()
		return true)
	defn(vm, mclp, "getProgress", func(v: Avm1, _t: Variant, _a: Array) -> Variant:
		var o := v.new_object()
		o.props["bytesLoaded"] = 1.0
		o.props["bytesTotal"] = 1.0
		return o)
	# Stage
	var stage := vm.new_object()
	G.props["Stage"] = stage
	var sw := func(v: Avm1, _t: Variant, _a: Array) -> Variant:
		return v.host.stage_size().x if v.host != null else 1280.0
	var sh := func(v: Avm1, _t: Variant, _a: Array) -> Variant:
		return v.host.stage_size().y if v.host != null else 720.0
	accessor(vm, stage, "width", sw, Callable())
	accessor(vm, stage, "height", sh, Callable())
	stage.props["scaleMode"] = "noScale"
	stage.props["align"] = ""
	stage.props["showMenu"] = false
	for o in [stage]:
		defn(vm, o, "addListener", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return true)
		defn(vm, o, "removeListener", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return true)
	# Key / Mouse / Selection (no keyboard or pointer focus in VR; the game drives the movies)
	var key := vm.new_object()
	G.props["Key"] = key
	for kc in [["BACKSPACE", 8], ["CAPSLOCK", 20], ["CONTROL", 17], ["DELETEKEY", 46], ["DOWN", 40], ["END", 35],
			["ENTER", 13], ["ESCAPE", 27], ["HOME", 36], ["INSERT", 45], ["LEFT", 37], ["PGDN", 34], ["PGUP", 33],
			["RIGHT", 39], ["SHIFT", 16], ["SPACE", 32], ["TAB", 9], ["UP", 38]]:
		key.props[kc[0]] = float(kc[1])
	defn(vm, key, "isDown", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return false)
	defn(vm, key, "getCode", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return 0.0)
	defn(vm, key, "getAscii", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return 0.0)
	defn(vm, key, "addListener", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return true)
	defn(vm, key, "removeListener", func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return true)
	var mouse := vm.new_object()
	G.props["Mouse"] = mouse
	for nm in ["addListener", "removeListener", "show", "hide"]:
		defn(vm, mouse, nm, func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return true)
	var sel := vm.new_object()
	G.props["Selection"] = sel
	for nm in ["setFocus", "getFocus", "setSelection", "addListener", "removeListener"]:
		defn(vm, sel, nm, func(_v: Avm1, _t: Variant, _a: Array) -> Variant: return null)
	var sys := vm.new_object()
	G.props["System"] = sys
	var caps := vm.new_object()
	sys.props["capabilities"] = caps
	caps.props["os"] = "Windows"
	caps.props["version"] = "WIN 8,0,0,0"
	caps.props["screenResolutionX"] = 1920.0
	caps.props["screenResolutionY"] = 1080.0
	caps.props["language"] = "en"
	# Error
	var err := make_class(vm, "Error", func(v: Avm1, t: Variant, a: Array) -> Variant:
		if t is AsObject:
			(t as AsObject).props["message"] = v.to_str(arg(a, 0)) if a.size() > 0 else "Error"
		return null)
	G.props["Error"] = err
	(err.props["prototype"] as AsObject).props["name"] = "Error"
	defn(vm, err.props["prototype"], "toString", func(v: Avm1, t: Variant, _a: Array) -> Variant:
		return v.to_str(v.get_member(t, "message")))
	# AsBroadcaster
	var asb := vm.new_object()
	G.props["AsBroadcaster"] = asb
	defn(vm, asb, "initialize", func(v: Avm1, _t: Variant, a: Array) -> Variant:
		var o: Variant = arg(a, 0)
		if not (o is AsObject):
			return null
		var obj: AsObject = o
		obj.props["_listeners"] = v.new_array()
		obj.dont_enum["_listeners"] = true
		defn(v, obj, "addListener", func(v2: Avm1, t: Variant, a2: Array) -> Variant:
			var l: Variant = v2.get_member(t, "_listeners")
			if l is AsArray and a2.size() > 0:
				(l as AsArray).items.erase(a2[0])
				(l as AsArray).items.append(a2[0])
			return true)
		defn(v, obj, "removeListener", func(v2: Avm1, t: Variant, a2: Array) -> Variant:
			var l: Variant = v2.get_member(t, "_listeners")
			if l is AsArray and a2.size() > 0:
				(l as AsArray).items.erase(a2[0])
			return true)
		defn(v, obj, "broadcastMessage", func(v2: Avm1, t: Variant, a2: Array) -> Variant:
			var l: Variant = v2.get_member(t, "_listeners")
			if l is AsArray and a2.size() > 0:
				var ev := v2.to_str(a2[0])
				for lst in (l as AsArray).items.duplicate():
					v2.call_method_on(lst, ev, a2.slice(1))
			return true)
		return null)
