class_name YscVm
extends RefCounted
## The script VM: runs Rockstar's story scripts (pre-decoded YscPrograms) as
## threads sharing one globals space. One `tick()` = one game frame: every
## thread whose WAIT has expired runs until its next WAIT (or until its
## per-frame instruction budget runs out, then it resumes next frame).
##
## Semantics mirror converter/gta5/ysc_vm.py (the reference interpreter);
## scripts/script_vm/tests/test_script_vm.gd checks both against the same
## synthetic fixtures. Value model:
##  * slots are Variants holding int or float; integer opcodes use signed
##    32-bit arithmetic, float opcodes float32; a slot written as one kind and
##    read as the other is reinterpreted bit for bit;
##  * pointers are ints >= 2^32: (space << 32) | byte offset, 8 bytes a slot.
##    Spaces: GLOBALS, STATICS | tid, STACK | tid, STRINGS | program id.
##
## Natives are bound by name ("NAMESPACE::NAME" from the QSC native table)
## through `register(name, callable)`; unbound natives go to `unknown_native`
## (logs and returns zeros). See natives/*.gd.

const GLOBALS := 1
const STATICS := 0x1000
const STACK := 0x2000
const STRINGS := 0x3000
const SHIFT := 32
const PTR_MIN := 1 << 32
const RET_ROOT := -1

enum { RUNNING, WAITING, KILLED, ERRORED }

class YscThread:
	extends RefCounted
	var tid := 0
	var prog: YscProgram
	var pid := 0
	var name := ""
	var statics: Array = []
	var stack: Array = []
	var pc := 0  # instruction index
	var fp := 0
	var state := RUNNING
	var wake_at := 0
	var error := ""
	var insns := 0
	var catches: Array = []
	var natives: Array = []  # per native-table index: Callable or null (resolved lazily)
	var timer_a := 0
	var timer_b := 0

var globals: Array = []
var threads := {}  # tid -> YscThread
var programs: Array = [null]  # pid -> YscProgram
var program_ids := {}  # lower-case name -> pid
var loader: Callable = Callable()  # func(name: String) -> YscProgram
var natives := {}  # "NAME" (namespace stripped) -> Callable(vm, thread, args: Array) -> Variant
var unknown_native: Callable = Callable()  # func(vm, thread, index: int, args: Array) -> Variant
var log_natives := false
var native_log: Array = []  # [frame, thread name, native name]
var frame := 0
var time_ms := 0
var frame_ms := 33
var slice_budget := 2_000_000  # instructions per thread per frame
var next_tid := 1
## debugging: byte pcs executed by threads of this script (and the stack top after each)
var trace_name := ""
var trace := PackedInt64Array()
var trace_limit := 2_000_000
var _f32 := PackedFloat32Array([0.0])
var _bytes := PackedByteArray()

func _init() -> void:
	_bytes.resize(8)

# -- numeric helpers ---------------------------------------------------------
static func wrap32(v: int) -> int:
	return ((v + 0x80000000) & 0xFFFFFFFF) - 0x80000000

func f32(x: float) -> float:
	_f32[0] = x
	return _f32[0]

func as_int(v: Variant) -> int:
	if v is float:
		_bytes.encode_float(0, v)
		return _bytes.decode_s32(0)
	var i: int = v
	if i >= PTR_MIN:
		return i
	return wrap32(i)

## A slot's raw 64 bits (floats as their float32 bits), for logs and comparisons.
func raw_bits(v: Variant) -> int:
	if v is float:
		_bytes.encode_float(0, v)
		return _bytes.decode_u32(0)
	if v is bool:
		return 1 if v else 0
	return v

func as_float(v: Variant) -> float:
	if v is float:
		return v
	var i: int = v
	_bytes.encode_s32(0, wrap32(i & 0xFFFFFFFF))
	return _bytes.decode_float(0)

func _iarith(x: Variant, y: Variant, kind: int) -> int:
	var p := as_int(x)
	var q := as_int(y)
	var r := 0
	match kind:
		0: r = p + q
		1: r = p - q
		2: r = p * q
		3: r = p & q
		4: r = p | q
		5: r = p ^ q
	if p >= PTR_MIN or q >= PTR_MIN:
		return r
	return wrap32(r)

# -- programs and threads ----------------------------------------------------
func add_program(prog: YscProgram) -> int:
	var key := prog.name.to_lower()
	if program_ids.has(key):
		return program_ids[key]
	var pid := programs.size()
	programs.push_back(prog)
	program_ids[key] = pid
	if prog.globals.size() > 0:
		var base := prog.global_block << 18
		var need := base + prog.globals.size()
		if globals.size() < need:
			var old := globals.size()
			globals.resize(need)
			for i in range(old, need):
				globals[i] = 0
		for i in prog.globals.size():
			globals[base + i] = wrap32(prog.globals[i])
	return pid

func load_program(script_name: String) -> int:
	var key := script_name.to_lower()
	if program_ids.has(key):
		return program_ids[key]
	if not loader.is_valid():
		return -1
	var prog: YscProgram = loader.call(key)
	return add_program(prog) if prog != null else -1

func has_program(script_name: String) -> bool:
	return program_ids.has(script_name.to_lower())

func start_thread(script_name: String, args: Array = []) -> int:
	var pid := load_program(script_name)
	if pid < 0:
		return 0
	var prog: YscProgram = programs[pid]
	var t := YscThread.new()
	t.tid = next_tid
	next_tid += 1
	t.prog = prog
	t.pid = pid
	t.name = prog.name
	t.statics.resize(prog.statics.size())
	for i in prog.statics.size():
		t.statics[i] = wrap32(prog.statics[i])
	var base := prog.statics.size() - prog.arg_count
	for i in mini(args.size(), prog.arg_count):
		t.statics[base + i] = args[i]
	t.natives.resize(prog.native_hashes.size())
	t.stack = [RET_ROOT]
	t.pc = 0
	t.timer_a = time_ms
	t.timer_b = time_ms
	threads[t.tid] = t
	return t.tid

func kill(tid: int) -> void:
	if threads.has(tid):
		threads[tid].state = KILLED

func is_alive(tid: int) -> bool:
	return threads.has(tid) and threads[tid].state in [RUNNING, WAITING]

func register(native_name: String, fn: Callable) -> void:
	var rebind := natives.has(native_name)
	natives[native_name] = fn
	if rebind:  # a binding replaced while scripts run (PLAYER_PED_ID after a player switch): drop the threads' cached ones
		for tid in threads:
			var t: YscThread = threads[tid]
			t.natives.fill(null)

## A native this build leaves unnamed ("0x%016X") bound to the host's implementation of the name it was pinned as.
var aliases := {}
func register_alias(hash_key: String, native_name: String) -> void:
	aliases[hash_key] = native_name

func terminate(t: YscThread) -> void:
	t.state = KILLED

func wait(t: YscThread, ms: int) -> void:
	t.state = WAITING
	t.wake_at = time_ms + maxi(ms, 0)

# -- scheduling ---------------------------------------------------------------
func tick() -> void:
	for tid in threads.keys():
		var t: YscThread = threads[tid]
		if t.state == WAITING and time_ms >= t.wake_at:
			t.state = RUNNING
		if t.state == RUNNING:
			run(t)
	for tid in threads.keys():
		if threads[tid].state == KILLED:
			threads.erase(tid)
	frame += 1
	time_ms += frame_ms

# -- memory -------------------------------------------------------------------
## [Array, index] for a slot pointer, or [] when it does not resolve.
func resolve(t: YscThread, ptr: int) -> Array:
	if ptr < PTR_MIN or (ptr & 7) != 0:
		return []
	var sp := ptr >> SHIFT
	var idx := (ptr & 0xFFFFFFFF) >> 3
	if sp == GLOBALS:
		if idx >= globals.size():
			var old := globals.size()
			globals.resize(idx + 1)
			for i in range(old, idx + 1):
				globals[i] = 0
		return [globals, idx]
	var kind := sp & 0xF000
	var th: YscThread = t if t != null and t.tid == (sp & 0xFFF) else threads.get(sp & 0xFFF)
	if th == null:
		return []
	if kind == STATICS:
		return [th.statics, idx]
	if kind == STACK:
		return [th.stack, idx]
	return []

func load_ptr(t: YscThread, ptr: int) -> Variant:
	var r := resolve(t, ptr)
	if r.is_empty() or r[1] >= r[0].size():
		_fail(t, "bad read at 0x%X" % ptr)
		return 0
	return r[0][r[1]]

func store_ptr(t: YscThread, ptr: int, v: Variant) -> void:
	var r := resolve(t, ptr)
	if r.is_empty() or r[1] >= r[0].size():
		_fail(t, "bad write at 0x%X" % ptr)
		return
	r[0][r[1]] = v

func _slot_bytes(v: Variant) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(8)
	if v is float:
		out.encode_float(0, v)
	else:
		out.encode_s64(0, v)
	return out

## A C-string argument: string-heap pointer or a text label held in slots.
func read_string(t: YscThread, ptr: Variant) -> String:
	if not (ptr is int) or ptr < PTR_MIN:
		return ""
	var p: int = ptr
	var sp := p >> SHIFT
	var off := p & 0xFFFFFFFF
	if (sp & 0xF000) == STRINGS:
		var prog: YscProgram = programs[sp & 0xFFF]
		return prog.string_at(off)
	var r := resolve(t, p & ~7)
	if r.is_empty():
		return ""
	var mem: Array = r[0]
	var i: int = r[1]
	var out := PackedByteArray()
	var bo := off & 7
	while i < mem.size():
		var bs := _slot_bytes(mem[i])
		for k in range(bo, 8):
			if bs[k] == 0:
				return out.get_string_from_ascii()
			out.push_back(bs[k])
		bo = 0
		i += 1
	return out.get_string_from_ascii()

func is_null_string(ptr: Variant) -> bool:
	return not (ptr is int) or ptr == 0

func write_label(t: YscThread, ptr: int, text: PackedByteArray, size: int) -> void:
	var r := resolve(t, ptr)
	if r.is_empty():
		_fail(t, "bad text label at 0x%X" % ptr)
		return
	var mem: Array = r[0]
	var i: int = r[1]
	var data := text.slice(0, maxi(size - 1, 0))
	data.push_back(0)
	while data.size() % 8 != 0:
		data.push_back(0)
	var nslots := maxi(1, (size + 7) / 8)
	for k in nslots:
		if i + k >= mem.size():
			break
		mem[i + k] = data.decode_s64(8 * k) if 8 * k < data.size() else 0

var _pool_pid := -1
var _pool_offsets := {}  # text -> offset in the pool

## A pointer to a VM-owned string (natives returning const char*).
func string_ptr(text: String) -> int:
	if _pool_pid < 0:
		var pool := YscProgram.new()
		pool.name = "__strings__"
		_pool_pid = add_program(pool)
	var prog: YscProgram = programs[_pool_pid]
	if not _pool_offsets.has(text):
		_pool_offsets[text] = prog.strings.size()
		prog.strings.append_array(text.to_ascii_buffer())
		prog.strings.push_back(0)
	return ((STRINGS | _pool_pid) << SHIFT) | int(_pool_offsets[text])

func _fail(t: YscThread, msg: String) -> void:
	if t != null and t.state != ERRORED:
		t.state = ERRORED
		t.error = "%s@0x%X: %s" % [t.name, t.prog.pc_of[t.pc] if t.pc < t.prog.pc_of.size() else -1, msg]
		push_warning("[ScriptVM] " + t.error)

# -- natives -------------------------------------------------------------------
func _call_native(t: YscThread, argc: int, retc: int, idx: int) -> void:
	var st := t.stack
	var args: Array = []
	if argc > 0:
		args = st.slice(st.size() - argc)
		st.resize(st.size() - argc)
	var fn: Variant = t.natives[idx]
	if fn == null:
		var full: String = t.prog.native_names[idx]
		var short := full.get_slice("::", 1) if full.contains("::") else full
		fn = natives.get(short, false)
		if short == "" and fn is bool:  # unnamed in this build: a binding by its hash (as the native VM)
			fn = natives.get(hex64(t.prog.native_hashes[idx]), false)
			if fn is bool and aliases.has(hex64(t.prog.native_hashes[idx])):
				fn = natives.get(aliases[hex64(t.prog.native_hashes[idx])], false)
		t.natives[idx] = fn
	var res: Variant = null
	if fn is Callable:
		res = (fn as Callable).call(self, t, args)
	elif unknown_native.is_valid():
		res = unknown_native.call(self, t, idx, args)
	if log_natives:
		var nm: String = t.prog.native_names[idx]
		native_log.push_back([frame, t.name, nm if nm != "" else hex64(t.prog.native_hashes[idx]), args.map(raw_bits),
			raw_bits(res[0] if res is Array and res.size() > 0 else (0 if res == null else res))])
	if retc > 0:
		if res is Array:
			var arr: Array = res
			for k in retc:
				st.push_back(arr[k] if k < arr.size() else 0)
		elif res == null:
			for k in retc:
				st.push_back(0)
		else:
			st.push_back(res)
			for k in retc - 1:
				st.push_back(0)

# -- interpreter ---------------------------------------------------------------
func run(t: YscThread) -> void:
	var prog := t.prog
	var ops := prog.op
	var A := prog.a
	var B := prog.b
	var C := prog.c
	var K := prog.konst
	var st := t.stack
	var pc := t.pc
	var budget := slice_budget
	var stack_base := (STACK | t.tid) << SHIFT
	var static_base := (STATICS | t.tid) << SHIFT
	var statics := t.statics
	var g := globals
	var tracing := trace_name != "" and t.name == trace_name
	while t.state == RUNNING:
		if tracing and trace.size() < trace_limit:
			trace.push_back(prog.pc_of[pc])
		budget -= 1
		if budget < 0:
			t.pc = pc
			return  # resume next frame
		var o := ops[pc]
		t.insns += 1
		match o:
			YscProgram.OP_PUSH:
				st.push_back(K[pc])
				pc += 1
			YscProgram.OP_LOCAL_LOAD:
				st.push_back(st[t.fp + A[pc]])
				pc += 1
			YscProgram.OP_J:
				pc = A[pc]
			YscProgram.OP_LEAVE:
				var argc := A[pc]
				var retc := B[pc]
				var rets: Array = st.slice(st.size() - retc) if retc > 0 else []
				var fp := t.fp
				var ret: int = st[fp + argc]
				var old_fp: int = st[fp + argc + 1]
				st.resize(fp)
				st.append_array(rets)
				t.fp = old_fp
				if ret == RET_ROOT:
					t.state = KILLED
					t.pc = pc
					return
				pc = ret
			YscProgram.OP_LOCAL_STORE:
				st[t.fp + A[pc]] = st.pop_back()
				pc += 1
			YscProgram.OP_JZ:
				if as_int(st.pop_back()) == 0:
					pc = A[pc]
				else:
					pc += 1
			YscProgram.OP_NATIVE:
				t.pc = pc
				_call_native(t, A[pc], B[pc], C[pc])
				pc += 1
				g = globals
				if t.state != RUNNING:
					t.pc = pc
					return
			YscProgram.OP_CALL:
				st.push_back(pc + 1)
				pc = A[pc]
			YscProgram.OP_LOCAL_ADDR:
				st.push_back(stack_base | ((t.fp + A[pc]) * 8))
				pc += 1
			YscProgram.OP_OFFSET_ADDR:
				st.push_back(st.pop_back() + A[pc])
				pc += 1
			YscProgram.OP_STORE_N:
				var p: int = st.pop_back()
				var n := as_int(st.pop_back())
				var r := resolve(t, p)
				if r.is_empty():
					_fail(t, "STORE_N to 0x%X" % p)
					break
				var mem: Array = r[0]
				var base: int = r[1]
				var from := st.size() - n
				for k in n:
					mem[base + k] = st[from + k]
				st.resize(from)
				pc += 1
			YscProgram.OP_STRING:
				st.push_back(((STRINGS | t.pid) << SHIFT) | as_int(st.pop_back()))
				pc += 1
			YscProgram.OP_STORE:
				var p: int = st.pop_back()
				store_ptr(t, p, st.pop_back())
				pc += 1
			YscProgram.OP_DUP:
				st.push_back(st.back())
				pc += 1
			YscProgram.OP_INOT:
				st.push_back(1 if as_int(st.pop_back()) == 0 else 0)
				pc += 1
			YscProgram.OP_GLOBAL_ADDR:
				st.push_back((GLOBALS << SHIFT) | (A[pc] * 8))
				pc += 1
			YscProgram.OP_OFFSET_LOAD:
				st.push_back(load_ptr(t, st.pop_back() + A[pc]))
				pc += 1
			YscProgram.OP_OFFSET_STORE:
				var p: int = st.pop_back()
				store_ptr(t, p + A[pc], st.pop_back())
				pc += 1
			YscProgram.OP_IEQ_JZ, YscProgram.OP_INE_JZ, YscProgram.OP_IGT_JZ, YscProgram.OP_IGE_JZ, YscProgram.OP_ILT_JZ, YscProgram.OP_ILE_JZ:
				var y := as_int(st.pop_back())
				var x := as_int(st.pop_back())
				var ok := false
				match o:
					YscProgram.OP_IEQ_JZ: ok = x == y
					YscProgram.OP_INE_JZ: ok = x != y
					YscProgram.OP_IGT_JZ: ok = x > y
					YscProgram.OP_IGE_JZ: ok = x >= y
					YscProgram.OP_ILT_JZ: ok = x < y
					_: ok = x <= y
				pc = pc + 1 if ok else A[pc]
			YscProgram.OP_ARRAY_ADDR, YscProgram.OP_ARRAY_LOAD, YscProgram.OP_ARRAY_STORE:
				var p: int = st.pop_back()
				var i := as_int(st.pop_back())
				var n := as_int(load_ptr(t, p))
				if i < 0 or i >= n:
					_fail(t, "array index %d out of range %d" % [i, n])
					break
				var ep := p + 8 + i * A[pc]
				if o == YscProgram.OP_ARRAY_ADDR:
					st.push_back(ep)
				elif o == YscProgram.OP_ARRAY_LOAD:
					st.push_back(load_ptr(t, ep))
				else:
					store_ptr(t, ep, st.pop_back())
				pc += 1
			YscProgram.OP_STATIC_ADDR:
				st.push_back(static_base | (A[pc] * 8))
				pc += 1
			YscProgram.OP_STATIC_LOAD:
				st.push_back(statics[A[pc]])
				pc += 1
			YscProgram.OP_STATIC_STORE:
				statics[A[pc]] = st.pop_back()
				pc += 1
			YscProgram.OP_GLOBAL_LOAD:
				var gi := A[pc]
				if gi >= g.size():
					resolve(t, (GLOBALS << SHIFT) | (gi * 8))
					g = globals
				st.push_back(g[gi])
				pc += 1
			YscProgram.OP_GLOBAL_STORE:
				var gi := A[pc]
				if gi >= g.size():
					resolve(t, (GLOBALS << SHIFT) | (gi * 8))
					g = globals
				g[gi] = st.pop_back()
				pc += 1
			YscProgram.OP_IAND, YscProgram.OP_IOR, YscProgram.OP_IADD, YscProgram.OP_ISUB, YscProgram.OP_IMUL, YscProgram.OP_IXOR:
				var y: Variant = st.pop_back()
				var x: Variant = st.pop_back()
				var kind := 0
				match o:
					YscProgram.OP_IADD: kind = 0
					YscProgram.OP_ISUB: kind = 1
					YscProgram.OP_IMUL: kind = 2
					YscProgram.OP_IAND: kind = 3
					YscProgram.OP_IOR: kind = 4
					_: kind = 5
				st.push_back(_iarith(x, y, kind))
				pc += 1
			YscProgram.OP_IEQ, YscProgram.OP_INE, YscProgram.OP_IGT, YscProgram.OP_IGE, YscProgram.OP_ILT, YscProgram.OP_ILE:
				var y := as_int(st.pop_back())
				var x := as_int(st.pop_back())
				var r := false
				match o:
					YscProgram.OP_IEQ: r = x == y
					YscProgram.OP_INE: r = x != y
					YscProgram.OP_IGT: r = x > y
					YscProgram.OP_IGE: r = x >= y
					YscProgram.OP_ILT: r = x < y
					_: r = x <= y
				st.push_back(1 if r else 0)
				pc += 1
			YscProgram.OP_IDIV, YscProgram.OP_IMOD:
				var y := as_int(st.pop_back())
				var x := as_int(st.pop_back())
				var r := 0
				if y != 0:
					var q := absi(x) / absi(y)
					if o == YscProgram.OP_IDIV:
						r = q if (x >= 0) == (y >= 0) else -q
					else:
						var m := absi(x) % absi(y)
						r = m if x >= 0 else -m
				st.push_back(wrap32(r))
				pc += 1
			YscProgram.OP_INEG:
				st.push_back(wrap32(-as_int(st.pop_back())))
				pc += 1
			YscProgram.OP_IADD_K:
				st.push_back(_iarith(st.pop_back(), A[pc], 0))
				pc += 1
			YscProgram.OP_IMUL_K:
				st.push_back(_iarith(st.pop_back(), A[pc], 2))
				pc += 1
			YscProgram.OP_ENTER:
				var argc := A[pc]
				var frame_size := B[pc]
				st.push_back(t.fp)
				t.fp = st.size() - argc - 2
				var need := t.fp + frame_size
				if st.size() < need:
					var old := st.size()
					st.resize(need)
					for k in range(old, need):
						st[k] = 0
				pc += 1
			YscProgram.OP_SWITCH:
				var v := as_int(st.pop_back())
				var cases: Dictionary = prog.switches[A[pc]]
				pc = cases.get(v, pc + 1)
			YscProgram.OP_LOAD:
				st.push_back(load_ptr(t, st.pop_back()))
				pc += 1
			YscProgram.OP_STORE_REV:
				var v: Variant = st.pop_back()
				store_ptr(t, st.back(), v)
				pc += 1
			YscProgram.OP_LOAD_N:
				var p: int = st.pop_back()
				var n := as_int(st.pop_back())
				var r := resolve(t, p)
				if r.is_empty():
					_fail(t, "LOAD_N from 0x%X" % p)
					break
				var mem: Array = r[0]
				for k in n:
					st.push_back(mem[r[1] + k])
				pc += 1
			YscProgram.OP_DROP:
				st.pop_back()
				pc += 1
			YscProgram.OP_IS_BIT_SET:
				var bit := as_int(st.pop_back())
				var v := as_int(st.pop_back())
				st.push_back((v >> (bit & 31)) & 1)
				pc += 1
			YscProgram.OP_FADD, YscProgram.OP_FSUB, YscProgram.OP_FMUL, YscProgram.OP_FDIV, YscProgram.OP_FMOD:
				var y := as_float(st.pop_back())
				var x := as_float(st.pop_back())
				var r := 0.0
				match o:
					YscProgram.OP_FADD: r = x + y
					YscProgram.OP_FSUB: r = x - y
					YscProgram.OP_FMUL: r = x * y
					YscProgram.OP_FDIV:
						if y == 0.0:
							r = INF * signf(x) if x != 0.0 else NAN
						else:
							r = x / y
					_: r = fmod(x, y) if y != 0.0 else 0.0
				st.push_back(f32(r))
				pc += 1
			YscProgram.OP_FNEG:
				st.push_back(-as_float(st.pop_back()))
				pc += 1
			YscProgram.OP_FEQ, YscProgram.OP_FNE, YscProgram.OP_FGT, YscProgram.OP_FGE, YscProgram.OP_FLT, YscProgram.OP_FLE:
				var y := as_float(st.pop_back())
				var x := as_float(st.pop_back())
				var r := false
				match o:
					YscProgram.OP_FEQ: r = x == y
					YscProgram.OP_FNE: r = x != y
					YscProgram.OP_FGT: r = x > y
					YscProgram.OP_FGE: r = x >= y
					YscProgram.OP_FLT: r = x < y
					_: r = x <= y
				st.push_back(1 if r else 0)
				pc += 1
			YscProgram.OP_I2F:
				st.push_back(f32(float(as_int(st.pop_back()))))
				pc += 1
			YscProgram.OP_F2I:
				var fv := as_float(st.pop_back())
				st.push_back(wrap32(int(fv)) if is_finite(fv) else 0)
				pc += 1
			YscProgram.OP_F2V:
				var fv: Variant = st.pop_back()
				st.push_back(fv)
				st.push_back(fv)
				st.push_back(fv)
				pc += 1
			YscProgram.OP_VADD, YscProgram.OP_VSUB, YscProgram.OP_VMUL, YscProgram.OP_VDIV:
				var n := st.size()
				var y0 := as_float(st[n - 3])
				var y1 := as_float(st[n - 2])
				var y2 := as_float(st[n - 1])
				var x0 := as_float(st[n - 6])
				var x1 := as_float(st[n - 5])
				var x2 := as_float(st[n - 4])
				st.resize(n - 6)
				match o:
					YscProgram.OP_VADD:
						st.append_array([f32(x0 + y0), f32(x1 + y1), f32(x2 + y2)])
					YscProgram.OP_VSUB:
						st.append_array([f32(x0 - y0), f32(x1 - y1), f32(x2 - y2)])
					YscProgram.OP_VMUL:
						st.append_array([f32(x0 * y0), f32(x1 * y1), f32(x2 * y2)])
					_:
						st.append_array([f32(x0 / y0) if y0 != 0.0 else 0.0, f32(x1 / y1) if y1 != 0.0 else 0.0, f32(x2 / y2) if y2 != 0.0 else 0.0])
				pc += 1
			YscProgram.OP_VNEG:
				var n := st.size()
				for k in range(n - 3, n):
					st[k] = -as_float(st[k])
				pc += 1
			YscProgram.OP_IOFFSET:
				var off := as_int(st.pop_back())
				var p: int = st.pop_back()
				st.push_back(p + off * 8)
				pc += 1
			YscProgram.OP_STRINGHASH:
				var s := read_string(t, st.pop_back())
				st.push_back(wrap32(joaat(s)) if s != "" else 0)
				pc += 1
			YscProgram.OP_TL_ASSIGN_STR, YscProgram.OP_TL_ASSIGN_INT, YscProgram.OP_TL_APPEND_STR, YscProgram.OP_TL_APPEND_INT:
				var dst: int = st.pop_back()
				var src: Variant = st.pop_back()
				var cur := PackedByteArray()
				if o == YscProgram.OP_TL_APPEND_STR or o == YscProgram.OP_TL_APPEND_INT:
					cur = read_string(t, dst).to_ascii_buffer()
				if o == YscProgram.OP_TL_ASSIGN_STR or o == YscProgram.OP_TL_APPEND_STR:
					cur.append_array(read_string(t, src).to_ascii_buffer())
				else:
					cur.append_array(str(as_int(src)).to_ascii_buffer())
				write_label(t, dst, cur, A[pc])
				pc += 1
			YscProgram.OP_TL_COPY:
				var dst: int = st.pop_back()
				var dst_n := as_int(st.pop_back())
				var src_n := as_int(st.pop_back())
				var vals: Array = st.slice(st.size() - src_n) if src_n > 0 else []
				st.resize(st.size() - src_n)
				var r := resolve(t, dst)
				if r.is_empty():
					_fail(t, "TEXT_LABEL_COPY to 0x%X" % dst)
					break
				var mem: Array = r[0]
				var n := mini(dst_n, src_n)
				for k in n:
					mem[r[1] + k] = vals[k]
				if n == dst_n and n > 0:  # the last byte stays a terminator (raw slot bits)
					var last: Variant = mem[r[1] + n - 1]
					if last is float:
						_bytes.encode_float(0, last)
						last = _bytes.decode_u32(0)
					mem[r[1] + n - 1] = (last as int) & 0x00FFFFFFFFFFFFFF
				pc += 1
			YscProgram.OP_CATCH:
				t.catches.push_back([pc + 1, st.size(), t.fp])
				st.push_back(-1)
				pc += 1
			YscProgram.OP_THROW:
				var v: Variant = st.pop_back()
				if t.catches.is_empty():
					_fail(t, "THROW without CATCH")
					break
				var cframe: Array = t.catches.pop_back()
				st.resize(cframe[1])
				t.fp = cframe[2]
				st.push_back(v)
				pc = cframe[0]
			YscProgram.OP_CALLINDIRECT:
				var target := prog.indirect_target(as_int(st.pop_back()))
				if target < 0:
					_fail(t, "CALLINDIRECT to a non-function")
					break
				st.push_back(pc + 1)
				pc = target
			YscProgram.OP_NOP:
				pc += 1
			YscProgram.OP_PUSH2:
				st.push_back(A[pc])
				st.push_back(B[pc])
				pc += 1
			YscProgram.OP_PUSH3:
				st.push_back(A[pc])
				st.push_back(B[pc])
				st.push_back(C[pc])
				pc += 1
			_:
				_fail(t, "internal opcode %d" % o)
				break
	t.pc = pc

## A 64-bit hash as 0x + 16 upper-case hex digits (unsigned).
static func hex64(h: int) -> String:
	return "0x" + String.num_uint64(h, 16, true).lpad(16, "0")

## Jenkins one-at-a-time over the lower-cased string (RAGE's joaat).
static func joaat(s: String) -> int:
	var h := 0
	for byte in s.to_lower().to_utf8_buffer():
		h = (h + byte) & 0xFFFFFFFF
		h = (h + (h << 10)) & 0xFFFFFFFF
		h ^= h >> 6
	h = (h + (h << 3)) & 0xFFFFFFFF
	h ^= h >> 11
	h = (h + (h << 15)) & 0xFFFFFFFF
	return h
