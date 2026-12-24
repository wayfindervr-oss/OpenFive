extends RefCounted
## BUILTIN / SYSTEM / SCRIPT natives: waiting, timers, maths, the script
## program lifecycle. None of these depend on the game world.
##
## Script lifecycle: REQUEST_SCRIPT* loads the program (YscVm.loader, the
## QSC files); HAS_SCRIPT*_LOADED is true from the frame after the request
## (the game streams scripts in asynchronously, so callers always poll at
## least once). START_NEW_SCRIPT* only starts a loaded program, like the game.

static func install(vm: YscVm, _host) -> void:
	var loaded := {}  # lower-case name -> frame it became available
	vm.register("WAIT", func(v: YscVm, t, a: Array) -> Variant:
		v.wait(t, v.as_int(a[0]))
		return null)
	vm.register("GET_GAME_TIMER", func(v: YscVm, _t, _a: Array) -> Variant: return YscVm.wrap32(v.time_ms))
	vm.register("GET_FRAME_COUNT", func(v: YscVm, _t, _a: Array) -> Variant: return YscVm.wrap32(v.frame))
	vm.register("GET_FRAME_TIME", func(v: YscVm, _t, _a: Array) -> Variant: return v.f32(v.frame_ms / 1000.0))
	vm.register("TIMESTEP", func(v: YscVm, _t, _a: Array) -> Variant: return v.f32(v.frame_ms / 1000.0))
	vm.register("SETTIMERA", func(v: YscVm, t, a: Array) -> Variant:
		t.timer_a = v.time_ms - v.as_int(a[0])
		return null)
	vm.register("SETTIMERB", func(v: YscVm, t, a: Array) -> Variant:
		t.timer_b = v.time_ms - v.as_int(a[0])
		return null)
	vm.register("TIMERA", func(v: YscVm, t, _a: Array) -> Variant: return YscVm.wrap32(v.time_ms - t.timer_a))
	vm.register("TIMERB", func(v: YscVm, t, _a: Array) -> Variant: return YscVm.wrap32(v.time_ms - t.timer_b))

	# maths (degrees, like the game)
	vm.register("SIN", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(sin(deg_to_rad(v.as_float(a[0])))))
	vm.register("COS", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(cos(deg_to_rad(v.as_float(a[0])))))
	vm.register("TAN", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(tan(deg_to_rad(v.as_float(a[0])))))
	vm.register("ASIN", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(rad_to_deg(asin(clampf(v.as_float(a[0]), -1.0, 1.0)))))
	vm.register("ACOS", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(rad_to_deg(acos(clampf(v.as_float(a[0]), -1.0, 1.0)))))
	vm.register("ATAN", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(rad_to_deg(atan(v.as_float(a[0])))))
	vm.register("ATAN2", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(rad_to_deg(atan2(v.as_float(a[0]), v.as_float(a[1])))))
	vm.register("SQRT", func(v: YscVm, _t, a: Array) -> Variant:
		var x := v.as_float(a[0])
		return v.f32(sqrt(x)) if x >= 0.0 else 0.0)
	vm.register("POW", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(pow(v.as_float(a[0]), v.as_float(a[1]))))
	vm.register("LOG10", func(v: YscVm, _t, a: Array) -> Variant:
		var x := v.as_float(a[0])
		return v.f32(log(x) / log(10.0)) if x > 0.0 else 0.0)
	vm.register("ABSF", func(v: YscVm, _t, a: Array) -> Variant: return absf(v.as_float(a[0])))
	vm.register("ABSI", func(v: YscVm, _t, a: Array) -> Variant: return YscVm.wrap32(absi(v.as_int(a[0]))))
	vm.register("FLOOR", func(v: YscVm, _t, a: Array) -> Variant: return YscVm.wrap32(int(floor(v.as_float(a[0])))))
	vm.register("CEIL", func(v: YscVm, _t, a: Array) -> Variant: return YscVm.wrap32(int(ceil(v.as_float(a[0])))))
	vm.register("ROUND", func(v: YscVm, _t, a: Array) -> Variant: return YscVm.wrap32(int(floor(v.as_float(a[0]) + 0.5))))
	vm.register("TO_FLOAT", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(float(v.as_int(a[0]))))
	vm.register("SHIFT_LEFT", func(v: YscVm, _t, a: Array) -> Variant: return YscVm.wrap32(v.as_int(a[0]) << (v.as_int(a[1]) & 31)))
	vm.register("SHIFT_RIGHT", func(v: YscVm, _t, a: Array) -> Variant: return YscVm.wrap32((v.as_int(a[0]) & 0xFFFFFFFF) >> (v.as_int(a[1]) & 31)))
	vm.register("VMAG", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(_vec(v, a, 0).length()))
	vm.register("VMAG2", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(_vec(v, a, 0).length_squared()))
	vm.register("VDIST", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(_vec(v, a, 0).distance_to(_vec(v, a, 3))))
	vm.register("VDIST2", func(v: YscVm, _t, a: Array) -> Variant: return v.f32(_vec(v, a, 0).distance_squared_to(_vec(v, a, 3))))

	# script programs and threads
	var request := func(v: YscVm, script_name: String) -> void:
		var key := script_name.to_lower()
		if not loaded.has(key) and v.load_program(key) >= 0:
			loaded[key] = v.frame
	var is_loaded := func(v: YscVm, script_name: String) -> bool:
		var key := script_name.to_lower()
		return loaded.has(key) and loaded[key] < v.frame
	var by_hash := func(v: YscVm, h: int) -> String:
		return _script_by_hash(v, h & 0xFFFFFFFF)
	vm.register("REQUEST_SCRIPT", func(v: YscVm, t, a: Array) -> Variant:
		request.call(v, v.read_string(t, a[0]))
		return null)
	vm.register("REQUEST_SCRIPT_WITH_NAME_HASH", func(v: YscVm, _t, a: Array) -> Variant:
		var n: String = by_hash.call(v, v.as_int(a[0]))
		if n != "":
			request.call(v, n)
		return null)
	vm.register("HAS_SCRIPT_LOADED", func(v: YscVm, t, a: Array) -> Variant:
		return 1 if is_loaded.call(v, v.read_string(t, a[0])) else 0)
	vm.register("HAS_SCRIPT_WITH_NAME_HASH_LOADED", func(v: YscVm, _t, a: Array) -> Variant:
		var n: String = by_hash.call(v, v.as_int(a[0]))
		return 1 if n != "" and is_loaded.call(v, n) else 0)
	vm.register("DOES_SCRIPT_EXIST", func(v: YscVm, t, a: Array) -> Variant:
		return 1 if _script_exists(v, v.read_string(t, a[0])) else 0)
	vm.register("DOES_SCRIPT_WITH_NAME_HASH_EXIST", func(v: YscVm, _t, a: Array) -> Variant:
		return 1 if by_hash.call(v, v.as_int(a[0])) != "" else 0)
	vm.register("SET_SCRIPT_AS_NO_LONGER_NEEDED", func(_v: YscVm, _t, _a: Array) -> Variant: return null)
	vm.register("SET_SCRIPT_WITH_NAME_HASH_AS_NO_LONGER_NEEDED", func(_v: YscVm, _t, _a: Array) -> Variant: return null)
	var start := func(v: YscVm, script_name: String, args: Array) -> int:
		var key := script_name.to_lower()
		if not loaded.has(key):  # the game refuses to start an unrequested script
			push_warning("[ScriptVM] START_NEW_SCRIPT(%s) before REQUEST_SCRIPT" % script_name)
			request.call(v, key)
		return v.start_thread(key, args)
	vm.register("START_NEW_SCRIPT", func(v: YscVm, t, a: Array) -> Variant:
		return start.call(v, v.read_string(t, a[0]), []))
	vm.register("START_NEW_SCRIPT_WITH_ARGS", func(v: YscVm, t, a: Array) -> Variant:
		return start.call(v, v.read_string(t, a[0]), _read_args(v, t, a[1], v.as_int(a[2]))))
	vm.register("START_NEW_SCRIPT_WITH_NAME_HASH", func(v: YscVm, _t, a: Array) -> Variant:
		var n: String = by_hash.call(v, v.as_int(a[0]))
		return start.call(v, n, []) if n != "" else 0)
	vm.register("START_NEW_SCRIPT_WITH_NAME_HASH_AND_ARGS", func(v: YscVm, t, a: Array) -> Variant:
		var n: String = by_hash.call(v, v.as_int(a[0]))
		return start.call(v, n, _read_args(v, t, a[1], v.as_int(a[2]))) if n != "" else 0)
	vm.register("TERMINATE_THIS_THREAD", func(_v: YscVm, t, _a: Array) -> Variant:
		t.state = YscVm.KILLED
		return null)
	vm.register("TERMINATE_THREAD", func(v: YscVm, _t, a: Array) -> Variant:
		v.kill(v.as_int(a[0]))
		return null)
	vm.register("IS_THREAD_ACTIVE", func(v: YscVm, _t, a: Array) -> Variant: return 1 if v.is_alive(v.as_int(a[0])) else 0)
	vm.register("GET_ID_OF_THIS_THREAD", func(_v: YscVm, t, _a: Array) -> Variant: return t.tid)
	vm.register("GET_THIS_SCRIPT_NAME", func(v: YscVm, t, _a: Array) -> Variant: return v.string_ptr(t.name))
	vm.register("GET_HASH_OF_THIS_SCRIPT_NAME", func(_v: YscVm, t, _a: Array) -> Variant: return YscVm.wrap32(YscVm.joaat(t.name)))
	vm.register("GET_NUMBER_OF_THREADS_RUNNING_THE_SCRIPT_WITH_THIS_HASH", func(v: YscVm, _t, a: Array) -> Variant:
		var h := v.as_int(a[0]) & 0xFFFFFFFF
		var n := 0
		for th in v.threads.values():
			if YscVm.joaat(th.name) == h and th.state in [YscVm.RUNNING, YscVm.WAITING]:
				n += 1
		return n)

static func _vec(v: YscVm, a: Array, at: int) -> Vector3:
	return Vector3(v.as_float(a[at]), v.as_float(a[at + 1]), v.as_float(a[at + 2]))

static func _read_args(v: YscVm, t, ptr: Variant, n: int) -> Array:
	var r := v.resolve(t, ptr)
	if r.is_empty():
		return []
	var mem: Array = r[0]
	return mem.slice(r[1], r[1] + n)

## Script names the loader knows (YscVm.script_names, set by the host).
static func _script_exists(v: YscVm, script_name: String) -> bool:
	return v.get_meta("script_names", {}).has(script_name.to_lower())

static func _script_by_hash(v: YscVm, h: int) -> String:
	var by_hash: Dictionary = v.get_meta("script_hashes", {})
	return by_hash.get(h, "")
