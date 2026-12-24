extends RefCounted
## MISC natives: strings, bits, hashes, random numbers, distances, and the
## weather commands (bound to scripts/world/quest_weather.gd when present).
##
## Random numbers: the game's generator is not public, so sequences differ
## from the real game; scripts only see values in the requested range.
## Seeded for reproducible runs (ScriptHost.seed).

## free script stacks of any one size (GET_NUMBER_OF_FREE_STACKS_OF_THIS_SIZE; INFERRED)
const STACK_POOL := 8
## the story controllers that start scripts on free stacks (shop scripts, wardrobes)
const STACK_CALLERS := ["shop_controller", "main"]

static func install(vm, host) -> void:
	# (stack size) -> int: script stacks of that size still free. shop_controller starts a shop's script only while
	# this is at least the number it is about to start of that size (0x7B79: the 2324 / 3750 sizes its own table
	# passes START_NEW_SCRIPT_WITH_ARGS); unbound (0), no shop script ever started (family1's LSC). The game's pool
	# sizes are not known here and threads do not keep their stack size: a fixed count (INFERRED).
	# Story mode only (CLAUDE.md): the same query gates the online paths, which stay parked as they did unbound:
	# selector 0x78AE (the switch to GTA Online starts MainTransition) and social_controller 0x43484 (starts
	# tuneables_processing, the cloud tuneables: run here without them it zeroes the tuneable multipliers, and
	# prologue1 set Michael's max health from one to 0 at its start). Only the story controllers get stacks.
	vm.register("GET_NUMBER_OF_FREE_STACKS_OF_THIS_SIZE", func(v, t, _a: Array) -> Variant:
		var caller: String = "" if t == null else (String(v.thread_name(t)) if t is int else String(t.name)).to_lower()
		return STACK_POOL if STACK_CALLERS.has(caller) else 0)
	var rng := RandomNumberGenerator.new()
	rng.seed = host.seed if host != null and "seed" in host else 0
	# story mode: the network's mission-entity budget never refuses (carmod_shop asks CAN_REGISTER_MISSION_DOORS(1)
	# before it adds its garage door to the door system and ends itself when refused, 0x1F4E2B)
	for nm in ["CAN_REGISTER_MISSION_OBJECTS", "CAN_REGISTER_MISSION_PEDS", "CAN_REGISTER_MISSION_VEHICLES",
			"CAN_REGISTER_MISSION_PICKUPS", "CAN_REGISTER_MISSION_DOORS", "CAN_REGISTER_MISSION_ENTITIES"]:
		vm.register(nm, func(_v, _t, _a: Array) -> Variant: return 1)
	vm.register("GET_HASH_KEY", func(v, t, a: Array) -> Variant: return YscVm.wrap32(YscVm.joaat(v.read_string(t, a[0]))))
	vm.register("ARE_STRINGS_EQUAL", func(v, t, a: Array) -> Variant:
		return 1 if v.read_string(t, a[0]) == v.read_string(t, a[1]) else 0)
	vm.register("COMPARE_STRINGS", func(v, t, a: Array) -> Variant:
		var x: String = v.read_string(t, a[0])
		var y: String = v.read_string(t, a[1])
		if v.as_int(a[2]) == 0:
			x = x.to_lower()
			y = y.to_lower()
		var n: int = v.as_int(a[3])
		if n > 0:
			x = x.left(n)
			y = y.left(n)
		return 0 if x == y else (1 if x > y else -1))
	vm.register("IS_STRING_NULL", func(v, _t, a: Array) -> Variant: return 1 if v.is_null_string(a[0]) else 0)
	vm.register("IS_STRING_NULL_OR_EMPTY", func(v, t, a: Array) -> Variant:
		return 1 if v.is_null_string(a[0]) or v.read_string(t, a[0]) == "" else 0)
	vm.register("GET_LENGTH_OF_LITERAL_STRING", func(v, t, a: Array) -> Variant: return v.read_string(t, a[0]).length())
	vm.register("GET_LENGTH_OF_LITERAL_STRING_IN_BYTES", func(v, t, a: Array) -> Variant:
		return v.read_string(t, a[0]).to_utf8_buffer().size())
	vm.register("STRING_TO_INT", func(v, t, a: Array) -> Variant:
		var s: String = v.read_string(t, a[0])
		if not s.is_valid_int():
			return 0
		v.store_ptr(t, a[1], YscVm.wrap32(s.to_int()))
		return 1)
	vm.register("SET_BIT", func(v, t, a: Array) -> Variant:
		v.store_ptr(t, a[0], YscVm.wrap32(v.as_int(v.load_ptr(t, a[0])) | (1 << (v.as_int(a[1]) & 31))))
		return null)
	vm.register("CLEAR_BIT", func(v, t, a: Array) -> Variant:
		v.store_ptr(t, a[0], YscVm.wrap32(v.as_int(v.load_ptr(t, a[0])) & ~(1 << (v.as_int(a[1]) & 31))))
		return null)
	vm.register("IS_BIT_SET", func(v, _t, a: Array) -> Variant: return (v.as_int(a[0]) >> (v.as_int(a[1]) & 31)) & 1)
	vm.register("SET_BITS_IN_RANGE", func(v, t, a: Array) -> Variant:
		var lo: int = v.as_int(a[1])
		var hi: int = v.as_int(a[2])
		var mask: int = ((1 << (hi - lo + 1)) - 1) << lo
		var cur: int = v.as_int(v.load_ptr(t, a[0]))
		v.store_ptr(t, a[0], YscVm.wrap32((cur & ~mask) | ((v.as_int(a[3]) << lo) & mask)))
		return null)
	vm.register("GET_BITS_IN_RANGE", func(v, _t, a: Array) -> Variant:
		var lo: int = v.as_int(a[1])
		var hi: int = v.as_int(a[2])
		return YscVm.wrap32((v.as_int(a[0]) >> lo) & ((1 << (hi - lo + 1)) - 1)))
	vm.register("GET_RANDOM_INT_IN_RANGE", func(v, _t, a: Array) -> Variant:
		var lo: int = v.as_int(a[0])
		var hi: int = v.as_int(a[1])
		return lo if hi <= lo else rng.randi_range(lo, hi - 1))  # upper bound exclusive
	vm.register("GET_RANDOM_MWC_INT_IN_RANGE", func(v, _t, a: Array) -> Variant:
		var lo: int = v.as_int(a[0])
		var hi: int = v.as_int(a[1])
		return lo if hi <= lo else rng.randi_range(lo, hi - 1))
	vm.register("GET_RANDOM_FLOAT_IN_RANGE", func(v, _t, a: Array) -> Variant:
		return v.f32(rng.randf_range(v.as_float(a[0]), v.as_float(a[1]))))
	vm.register("SET_RANDOM_SEED", func(v, _t, a: Array) -> Variant:
		rng.seed = v.as_int(a[0])
		return null)
	vm.register("GET_DISTANCE_BETWEEN_COORDS", func(v, _t, a: Array) -> Variant:
		var p: Vector3 = Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var q: Vector3 = Vector3(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5]))
		if v.as_int(a[6]) == 0:
			p.z = 0.0
			q.z = 0.0
		return v.f32(p.distance_to(q)))
	vm.register("GET_HEADING_FROM_VECTOR_2D", func(v, _t, a: Array) -> Variant:
		return v.f32(fposmod(rad_to_deg(atan2(-v.as_float(a[0]), v.as_float(a[1]))), 360.0)))
	# (point, line start, line end, clamp) -> Vector3, missions round 21: the point of the line nearest the point, held
	# between the ends when clamp is set (nativedb). Unbound it answered (0, 0, 0): family2's "closest time on Jimmy's
	# recording" (0x29262) read the pier's end and the race failed at once as "abandoned"
	vm.register("GET_CLOSEST_POINT_ON_LINE", func(v, _t, a: Array) -> Variant:
		var p := Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var s := Vector3(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5]))
		var e := Vector3(v.as_float(a[6]), v.as_float(a[7]), v.as_float(a[8]))
		var d := e - s
		var t := 0.0 if d.length_squared() < 1e-12 else (p - s).dot(d) / d.length_squared()
		if v.as_int(a[9]) != 0:
			t = clampf(t, 0.0, 1.0)
		var q := s + d * t
		return [v.f32(q.x), v.f32(q.y), v.f32(q.z)])
	# (point, line start, line end, clamp) -> float, missions round 22: where along the line its nearest point lies
	# (0 at the start, 1 at the end; held in 0..1 when clamp is set; nativedb). family2's canal chase (0x23E02) turns
	# it into a time on the riders' route (the segment's ratio x the recording's time per point)
	vm.register("GET_RATIO_OF_CLOSEST_POINT_ON_LINE", func(v, _t, a: Array) -> Variant:
		var p := Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2]))
		var s := Vector3(v.as_float(a[3]), v.as_float(a[4]), v.as_float(a[5]))
		var e := Vector3(v.as_float(a[6]), v.as_float(a[7]), v.as_float(a[8]))
		var d := e - s
		var t := 0.0 if d.length_squared() < 1e-12 else (p - s).dot(d) / d.length_squared()
		if v.as_int(a[9]) != 0:
			t = clampf(t, 0.0, 1.0)
		return v.f32(t))

	# platform / build queries: this is the PC build in story mode
	for n in ["IS_XBOX360_VERSION", "IS_PS3_VERSION", "IS_DURANGO_VERSION", "IS_ORBIS_VERSION", "IS_PROSPERO_VERSION",
			"IS_SCARLETT_VERSION", "IS_STEAM_VERSION", "IS_AUSSIE_VERSION", "IS_JAPANESE_VERSION", "IS_IN_POWER_SAVING_MODE",
			"NETWORK_IS_GAME_IN_PROGRESS", "NETWORK_IS_SESSION_STARTED", "NETWORK_IS_SIGNED_ONLINE", "NETWORK_IS_SIGNED_IN",
			"NETWORK_IS_CLOUD_AVAILABLE", "NETWORK_HAS_VALID_ROS_CREDENTIALS", "IS_COMMANDLINE_END_USER_BENCHMARK",
			"LANDING_SCREEN_STARTED_END_USER_BENCHMARK", "IS_GAME_IN_CONTROL_OF_MUSIC"]:
		_const(vm, n, 0)
	_const(vm, "IS_PC_VERSION", 1)
	_const(vm, "GET_CURRENT_LANGUAGE", 0)  # English

	# weather (MISC namespace in the game)
	var weather = host.weather if host != null and "weather" in host else null
	var wname := func(v, t, p: Variant) -> String: return v.read_string(t, p).to_upper()
	var set_now := func(v, t, a: Array) -> Variant:
		if weather != null:
			weather.set_weather(wname.call(v, t, a[0]), 0.0)
		return null
	for n in ["SET_WEATHER_TYPE_NOW", "SET_WEATHER_TYPE_NOW_PERSIST", "SET_WEATHER_TYPE_PERSIST", "SET_OVERRIDE_WEATHER",
			"SET_OVERRIDE_WEATHEREX"]:
		vm.register(n, set_now)
	vm.register("SET_WEATHER_TYPE_OVERTIME_PERSIST", func(v, t, a: Array) -> Variant:
		if weather != null:
			# the game's time argument is real seconds; quest_weather blends in game minutes
			weather.set_weather(wname.call(v, t, a[0]), v.as_float(a[1]) * weather.minutes_per_second)
		return null)
	for n in ["CLEAR_OVERRIDE_WEATHER", "CLEAR_WEATHER_TYPE_PERSIST", "CLEAR_WEATHER_TYPE_NOW_PERSIST_NETWORK"]:
		vm.register(n, func(_v, _t, _a: Array) -> Variant:
			if weather != null:
				weather.use_cycle()
			return null)
	vm.register("GET_PREV_WEATHER_TYPE_HASH_NAME", func(_v, _t, _a: Array) -> Variant:
		return YscVm.wrap32(YscVm.joaat(weather.cur if weather != null else "CLEAR")))
	vm.register("GET_NEXT_WEATHER_TYPE_HASH_NAME", func(_v, _t, _a: Array) -> Variant:
		return YscVm.wrap32(YscVm.joaat(weather.nxt if weather != null else "CLEAR")))
	vm.register("IS_PREV_WEATHER_TYPE", func(v, t, a: Array) -> Variant:
		return 1 if weather != null and weather.cur == wname.call(v, t, a[0]) else 0)
	vm.register("IS_NEXT_WEATHER_TYPE", func(v, t, a: Array) -> Variant:
		return 1 if weather != null and weather.nxt == wname.call(v, t, a[0]) else 0)
	vm.register("GET_RAIN_LEVEL", func(v, _t, _a: Array) -> Variant: return v.f32(weather.rain if weather != null else 0.0))
	vm.register("GET_SNOW_LEVEL", func(v, _t, _a: Array) -> Variant: return v.f32(weather.snow if weather != null else 0.0))

## A native that always returns `value`: the C++ VM answers it without calling
## into GDScript (register_const); the GDScript VM gets a callable.
static func _const(vm, native_name: String, value: Variant) -> void:
	if vm.has_method("register_const"):
		vm.register_const(native_name, value)
	else:
		vm.register(native_name, func(_v, _t, _a: Array) -> Variant: return value)
