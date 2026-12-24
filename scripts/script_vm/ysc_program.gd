class_name YscProgram
extends RefCounted
## One script program, loaded from a QSC container (converter/gta5/ysc_export.py)
## and pre-decoded into flat instruction arrays for YscVm.
##
## Decoding happens once at load: every YSC instruction becomes one entry in
## `op` (an internal opcode, see the OP_* constants) with its operands in
## `a`, `b`, `c`. Jump, call and switch targets are resolved to instruction
## indices, so the interpreter never touches bytes. Byte addresses only
## survive for CALLINDIRECT, through `func_at_pc`.

# Internal opcodes, roughly in order of how often story scripts execute them
# (the interpreter's `match` tests them in this order).
enum {
	OP_PUSH, OP_LOCAL_LOAD, OP_J, OP_LEAVE, OP_LOCAL_STORE, OP_JZ, OP_NATIVE, OP_CALL, OP_LOCAL_ADDR,
	OP_OFFSET_ADDR, OP_STORE_N, OP_STRING, OP_STORE, OP_DUP, OP_INOT, OP_GLOBAL_ADDR, OP_OFFSET_LOAD,
	OP_OFFSET_STORE, OP_IEQ_JZ, OP_INE_JZ, OP_IGT_JZ, OP_IGE_JZ, OP_ILT_JZ, OP_ILE_JZ, OP_ARRAY_ADDR,
	OP_ARRAY_LOAD, OP_ARRAY_STORE, OP_STATIC_ADDR, OP_STATIC_LOAD, OP_STATIC_STORE, OP_GLOBAL_LOAD,
	OP_GLOBAL_STORE, OP_IAND, OP_IOR, OP_IEQ, OP_INE, OP_IGT, OP_IGE, OP_ILT, OP_ILE, OP_IADD, OP_ISUB,
	OP_IMUL, OP_IDIV, OP_IMOD, OP_IXOR, OP_INEG, OP_IADD_K, OP_IMUL_K, OP_ENTER, OP_SWITCH, OP_LOAD,
	OP_STORE_REV, OP_LOAD_N, OP_DROP, OP_IS_BIT_SET, OP_FADD, OP_FSUB, OP_FMUL, OP_FDIV, OP_FMOD, OP_FNEG,
	OP_FEQ, OP_FNE, OP_FGT, OP_FGE, OP_FLT, OP_FLE, OP_I2F, OP_F2I, OP_F2V, OP_VADD, OP_VSUB, OP_VMUL,
	OP_VDIV, OP_VNEG, OP_IOFFSET, OP_STRINGHASH, OP_TL_ASSIGN_STR, OP_TL_ASSIGN_INT, OP_TL_APPEND_STR,
	OP_TL_APPEND_INT, OP_TL_COPY, OP_CATCH, OP_THROW, OP_CALLINDIRECT, OP_NOP, OP_PUSH2, OP_PUSH3,
}

# YSC opcode numbering of this build (b2802+ layout: STATIC_U24 group after CALL).
# Index = YSC opcode; value = [name, operand kind].
const YSC := [
	["NOP", ""], ["IADD", ""], ["ISUB", ""], ["IMUL", ""], ["IDIV", ""], ["IMOD", ""], ["INOT", ""], ["INEG", ""],
	["IEQ", ""], ["INE", ""], ["IGT", ""], ["IGE", ""], ["ILT", ""], ["ILE", ""],
	["FADD", ""], ["FSUB", ""], ["FMUL", ""], ["FDIV", ""], ["FMOD", ""], ["FNEG", ""],
	["FEQ", ""], ["FNE", ""], ["FGT", ""], ["FGE", ""], ["FLT", ""], ["FLE", ""],
	["VADD", ""], ["VSUB", ""], ["VMUL", ""], ["VDIV", ""], ["VNEG", ""],
	["IAND", ""], ["IOR", ""], ["IXOR", ""], ["I2F", ""], ["F2I", ""], ["F2V", ""],
	["PUSH_CONST_U8", "u8"], ["PUSH_CONST_U8_U8", "u8u8"], ["PUSH_CONST_U8_U8_U8", "u8u8u8"],
	["PUSH_CONST_U32", "u32"], ["PUSH_CONST_F", "f32"], ["DUP", ""], ["DROP", ""],
	["NATIVE", "native"], ["ENTER", "enter"], ["LEAVE", "u8u8"],
	["LOAD", ""], ["STORE", ""], ["STORE_REV", ""], ["LOAD_N", ""], ["STORE_N", ""],
	["ARRAY_U8", "u8"], ["ARRAY_U8_LOAD", "u8"], ["ARRAY_U8_STORE", "u8"],
	["LOCAL_U8", "u8"], ["LOCAL_U8_LOAD", "u8"], ["LOCAL_U8_STORE", "u8"],
	["STATIC_U8", "u8"], ["STATIC_U8_LOAD", "u8"], ["STATIC_U8_STORE", "u8"],
	["IADD_U8", "u8"], ["IMUL_U8", "u8"], ["IOFFSET", ""],
	["IOFFSET_U8", "u8"], ["IOFFSET_U8_LOAD", "u8"], ["IOFFSET_U8_STORE", "u8"],
	["PUSH_CONST_S16", "s16"], ["IADD_S16", "s16"], ["IMUL_S16", "s16"],
	["IOFFSET_S16", "s16"], ["IOFFSET_S16_LOAD", "s16"], ["IOFFSET_S16_STORE", "s16"],
	["ARRAY_U16", "u16"], ["ARRAY_U16_LOAD", "u16"], ["ARRAY_U16_STORE", "u16"],
	["LOCAL_U16", "u16"], ["LOCAL_U16_LOAD", "u16"], ["LOCAL_U16_STORE", "u16"],
	["STATIC_U16", "u16"], ["STATIC_U16_LOAD", "u16"], ["STATIC_U16_STORE", "u16"],
	["GLOBAL_U16", "u16"], ["GLOBAL_U16_LOAD", "u16"], ["GLOBAL_U16_STORE", "u16"],
	["J", "rel"], ["JZ", "rel"], ["IEQ_JZ", "rel"], ["INE_JZ", "rel"], ["IGT_JZ", "rel"], ["IGE_JZ", "rel"],
	["ILT_JZ", "rel"], ["ILE_JZ", "rel"],
	["CALL", "u24"], ["STATIC_U24", "u24"], ["STATIC_U24_LOAD", "u24"], ["STATIC_U24_STORE", "u24"],
	["GLOBAL_U24", "u24"], ["GLOBAL_U24_LOAD", "u24"], ["GLOBAL_U24_STORE", "u24"],
	["PUSH_CONST_U24", "u24"], ["SWITCH", "switch"], ["STRING", ""], ["STRINGHASH", ""],
	["TEXT_LABEL_ASSIGN_STRING", "u8"], ["TEXT_LABEL_ASSIGN_INT", "u8"],
	["TEXT_LABEL_APPEND_STRING", "u8"], ["TEXT_LABEL_APPEND_INT", "u8"], ["TEXT_LABEL_COPY", ""],
	["CATCH", ""], ["THROW", ""], ["CALLINDIRECT", ""],
	["PUSH_CONST_M1", ""], ["PUSH_CONST_0", ""], ["PUSH_CONST_1", ""], ["PUSH_CONST_2", ""], ["PUSH_CONST_3", ""],
	["PUSH_CONST_4", ""], ["PUSH_CONST_5", ""], ["PUSH_CONST_6", ""], ["PUSH_CONST_7", ""],
	["PUSH_CONST_FM1", ""], ["PUSH_CONST_F0", ""], ["PUSH_CONST_F1", ""], ["PUSH_CONST_F2", ""], ["PUSH_CONST_F3", ""],
	["PUSH_CONST_F4", ""], ["PUSH_CONST_F5", ""], ["PUSH_CONST_F6", ""], ["PUSH_CONST_F7", ""],
	["IS_BIT_SET", ""],
]

const PAGE := 0x4000

var name := ""
var arg_count := 0
var statics := PackedInt64Array()  # raw values from the file
var global_block := 0
var globals := PackedInt64Array()
var native_hashes := PackedInt64Array()
var native_names := PackedStringArray()
var strings := PackedByteArray()
var code := PackedByteArray()

# decoded
var op := PackedInt32Array()
var a := PackedInt64Array()
var b := PackedInt32Array()
var c := PackedInt32Array()
var konst: Array = []  # OP_PUSH value per instruction (int or float), null elsewhere
var switches: Array = []  # OP_SWITCH: a = index here; each entry a Dictionary value -> target index
var pc_of := PackedInt32Array()  # instruction index -> byte address (for diagnostics)
var func_at_pc := {}  # byte address of an ENTER (or of the padding before it) -> instruction index
var error := ""

static func load_file(path: String) -> YscProgram:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	var p := YscProgram.new()
	if not p.read(f):
		push_error("YscProgram %s: %s" % [path, p.error])
		return null
	return p

func read(f: FileAccess) -> bool:
	if f.get_buffer(4).get_string_from_ascii() != "QSC1":
		error = "not a QSC container"
		return false
	var ver := f.get_32()
	if ver != 1:
		error = "QSC version %d" % ver
		return false
	name = f.get_buffer(f.get_32()).get_string_from_ascii()
	arg_count = f.get_32()
	var n := f.get_32()
	statics.resize(n)
	for i in n:
		statics[i] = f.get_64()
	global_block = f.get_32()
	n = f.get_32()
	globals.resize(n)
	for i in n:
		globals[i] = f.get_64()
	n = f.get_32()
	native_hashes.resize(n)
	native_names.resize(n)
	for i in n:
		native_hashes[i] = f.get_64()
		native_names[i] = f.get_buffer(f.get_16()).get_string_from_ascii()
	strings = f.get_buffer(f.get_32())
	code = f.get_buffer(f.get_32())
	return decode()

## The NUL-terminated string at a heap offset.
func string_at(offset: int) -> String:
	if offset < 0 or offset >= strings.size():
		return ""
	var end := offset
	while end < strings.size() and strings[end] != 0:
		end += 1
	return strings.slice(offset, end).get_string_from_ascii()

func _u16(p: int) -> int:
	return code[p] | (code[p + 1] << 8)

func _s16(p: int) -> int:
	var v := _u16(p)
	return v - 0x10000 if v >= 0x8000 else v

func _u24(p: int) -> int:
	return code[p] | (code[p + 1] << 8) | (code[p + 2] << 16)

func _size_at(p: int) -> int:
	var o: int = code[p]
	if o >= YSC.size():
		return -1
	match YSC[o][1]:
		"":
			return 1
		"u8":
			return 2
		"u8u8", "s16", "u16", "rel":
			return 3
		"u8u8u8", "native", "u24":
			return 4
		"u32", "f32":
			return 5
		"enter":
			return 5 + code[p + 4]
		"switch":
			return 2 + 6 * code[p + 1]
	return -1

## The instruction a CALL target reaches through page padding (NOPs / J).
func _call_entry(target_pc: int, index_of: Dictionary) -> int:
	var p := target_pc
	for _i in PAGE + 2:
		if p < 0 or p >= code.size():
			return -1
		var o: int = code[p]
		if YSC[o][0] == "ENTER":
			return index_of.get(p, -1)
		if YSC[o][0] == "NOP":
			p += 1
		elif YSC[o][0] == "J":
			p = p + 3 + _s16(p + 1)
		else:
			return -1
	return -1

func decode() -> bool:
	var index_of := {}  # byte pc -> instruction index
	var pcs := PackedInt32Array()
	var p := 0
	while p < code.size():
		var s := _size_at(p)
		if s <= 0 or p + s > code.size():
			error = "bad instruction at 0x%X" % p
			return false
		index_of[p] = pcs.size()
		pcs.push_back(p)
		p += s
	var n := pcs.size()
	index_of[code.size()] = n  # jumps to the end of the program
	op.resize(n + 1)
	a.resize(n + 1)
	b.resize(n + 1)
	c.resize(n + 1)
	konst.resize(n + 1)
	pc_of = pcs
	pc_of.push_back(code.size())
	op[n] = OP_LEAVE  # falling off the end behaves like returning from the root
	a[n] = 0
	b[n] = 0
	for i in n:
		p = pcs[i]
		var o: int = code[p]
		var nm: String = YSC[o][0]
		var q := p + 1
		var internal := OP_NOP
		match nm:
			"NOP":
				internal = OP_NOP
			"PUSH_CONST_U8":
				internal = OP_PUSH
				konst[i] = code[q]
			"PUSH_CONST_U8_U8":
				internal = OP_PUSH2
				a[i] = code[q]
				b[i] = code[q + 1]
			"PUSH_CONST_U8_U8_U8":
				internal = OP_PUSH3
				a[i] = code[q]
				b[i] = code[q + 1]
				c[i] = code[q + 2]
			"PUSH_CONST_U32":
				internal = OP_PUSH
				konst[i] = YscVm.wrap32(code.decode_u32(q))
			"PUSH_CONST_F":
				internal = OP_PUSH
				konst[i] = code.decode_float(q)
			"PUSH_CONST_S16":
				internal = OP_PUSH
				konst[i] = _s16(q)
			"PUSH_CONST_U24":
				internal = OP_PUSH
				konst[i] = _u24(q)
			"PUSH_CONST_M1":
				internal = OP_PUSH
				konst[i] = -1
			"PUSH_CONST_FM1":
				internal = OP_PUSH
				konst[i] = -1.0
			"NATIVE":
				internal = OP_NATIVE
				a[i] = code[q] >> 2
				b[i] = code[q] & 3
				c[i] = (code[q + 1] << 8) | code[q + 2]
			"ENTER":
				internal = OP_ENTER
				a[i] = code[q]
				b[i] = _u16(q + 1)
				func_at_pc[p] = i
			"LEAVE":
				internal = OP_LEAVE
				a[i] = code[q]
				b[i] = code[q + 1]
			"J", "JZ", "IEQ_JZ", "INE_JZ", "IGT_JZ", "IGE_JZ", "ILT_JZ", "ILE_JZ":
				internal = {"J": OP_J, "JZ": OP_JZ, "IEQ_JZ": OP_IEQ_JZ, "INE_JZ": OP_INE_JZ, "IGT_JZ": OP_IGT_JZ,
					"IGE_JZ": OP_IGE_JZ, "ILT_JZ": OP_ILT_JZ, "ILE_JZ": OP_ILE_JZ}[nm]
				var t := p + 3 + _s16(q)
				if not index_of.has(t):
					error = "jump at 0x%X into the middle of an instruction" % p
					return false
				a[i] = index_of[t]
			"CALL":
				internal = OP_CALL
				a[i] = -1 - _u24(q)  # resolved below, once every ENTER is known
			"SWITCH":
				internal = OP_SWITCH
				var cases := {}
				var cp := q + 1
				for _k in code[q]:
					var v := YscVm.wrap32(code.decode_u32(cp))
					var t := cp + 6 + _s16(cp + 4)
					cp += 6
					if not cases.has(v):
						cases[v] = index_of.get(t, n)
				a[i] = switches.size()
				switches.push_back(cases)
			"STRING":
				internal = OP_STRING
			"STRINGHASH":
				internal = OP_STRINGHASH
			"TEXT_LABEL_ASSIGN_STRING", "TEXT_LABEL_ASSIGN_INT", "TEXT_LABEL_APPEND_STRING", "TEXT_LABEL_APPEND_INT":
				internal = {"TEXT_LABEL_ASSIGN_STRING": OP_TL_ASSIGN_STR, "TEXT_LABEL_ASSIGN_INT": OP_TL_ASSIGN_INT,
					"TEXT_LABEL_APPEND_STRING": OP_TL_APPEND_STR, "TEXT_LABEL_APPEND_INT": OP_TL_APPEND_INT}[nm]
				a[i] = code[q]
			"TEXT_LABEL_COPY":
				internal = OP_TL_COPY
			"IADD_U8", "IADD_S16":
				internal = OP_IADD_K
				a[i] = code[q] if nm == "IADD_U8" else _s16(q)
			"IMUL_U8", "IMUL_S16":
				internal = OP_IMUL_K
				a[i] = code[q] if nm == "IMUL_U8" else _s16(q)
			"IOFFSET_U8", "IOFFSET_S16", "IOFFSET_U8_LOAD", "IOFFSET_S16_LOAD", "IOFFSET_U8_STORE", "IOFFSET_S16_STORE":
				var off := code[q] if nm.begins_with("IOFFSET_U8") else _s16(q)
				a[i] = off * 8
				internal = OP_OFFSET_LOAD if nm.ends_with("_LOAD") else (OP_OFFSET_STORE if nm.ends_with("_STORE") else OP_OFFSET_ADDR)
			_:
				internal = _simple(nm, q, i)
				if internal < 0:
					error = "opcode %s at 0x%X not supported" % [nm, p]
					return false
		op[i] = internal
	# calls: resolve through page padding
	for i in n:
		if op[i] == OP_CALL:
			var target := _call_entry(-1 - a[i], index_of)
			if target < 0:
				error = "CALL at 0x%X does not reach an ENTER" % pcs[i]
				return false
			a[i] = target
	return true

## Locals / statics / globals / arrays / arithmetic: operand-only opcodes.
func _simple(nm: String, q: int, i: int) -> int:
	match nm:
		"LOCAL_U8", "LOCAL_U8_LOAD", "LOCAL_U8_STORE":
			a[i] = code[q]
			return [OP_LOCAL_ADDR, OP_LOCAL_LOAD, OP_LOCAL_STORE][["LOCAL_U8", "LOCAL_U8_LOAD", "LOCAL_U8_STORE"].find(nm)]
		"LOCAL_U16", "LOCAL_U16_LOAD", "LOCAL_U16_STORE":
			a[i] = _u16(q)
			return [OP_LOCAL_ADDR, OP_LOCAL_LOAD, OP_LOCAL_STORE][["LOCAL_U16", "LOCAL_U16_LOAD", "LOCAL_U16_STORE"].find(nm)]
		"STATIC_U8", "STATIC_U8_LOAD", "STATIC_U8_STORE":
			a[i] = code[q]
			return [OP_STATIC_ADDR, OP_STATIC_LOAD, OP_STATIC_STORE][["STATIC_U8", "STATIC_U8_LOAD", "STATIC_U8_STORE"].find(nm)]
		"STATIC_U16", "STATIC_U16_LOAD", "STATIC_U16_STORE":
			a[i] = _u16(q)
			return [OP_STATIC_ADDR, OP_STATIC_LOAD, OP_STATIC_STORE][["STATIC_U16", "STATIC_U16_LOAD", "STATIC_U16_STORE"].find(nm)]
		"STATIC_U24", "STATIC_U24_LOAD", "STATIC_U24_STORE":
			a[i] = _u24(q)
			return [OP_STATIC_ADDR, OP_STATIC_LOAD, OP_STATIC_STORE][["STATIC_U24", "STATIC_U24_LOAD", "STATIC_U24_STORE"].find(nm)]
		"GLOBAL_U16", "GLOBAL_U16_LOAD", "GLOBAL_U16_STORE":
			a[i] = _u16(q)
			return [OP_GLOBAL_ADDR, OP_GLOBAL_LOAD, OP_GLOBAL_STORE][["GLOBAL_U16", "GLOBAL_U16_LOAD", "GLOBAL_U16_STORE"].find(nm)]
		"GLOBAL_U24", "GLOBAL_U24_LOAD", "GLOBAL_U24_STORE":
			a[i] = _u24(q)
			return [OP_GLOBAL_ADDR, OP_GLOBAL_LOAD, OP_GLOBAL_STORE][["GLOBAL_U24", "GLOBAL_U24_LOAD", "GLOBAL_U24_STORE"].find(nm)]
		"ARRAY_U8", "ARRAY_U8_LOAD", "ARRAY_U8_STORE":
			a[i] = code[q] * 8
			return [OP_ARRAY_ADDR, OP_ARRAY_LOAD, OP_ARRAY_STORE][["ARRAY_U8", "ARRAY_U8_LOAD", "ARRAY_U8_STORE"].find(nm)]
		"ARRAY_U16", "ARRAY_U16_LOAD", "ARRAY_U16_STORE":
			a[i] = _u16(q) * 8
			return [OP_ARRAY_ADDR, OP_ARRAY_LOAD, OP_ARRAY_STORE][["ARRAY_U16", "ARRAY_U16_LOAD", "ARRAY_U16_STORE"].find(nm)]
	if nm.begins_with("PUSH_CONST_F"):
		konst[i] = float(int(nm.substr(12)))
		return OP_PUSH
	if nm.begins_with("PUSH_CONST_"):
		konst[i] = int(nm.substr(11))
		return OP_PUSH
	var table := {
		"IADD": OP_IADD, "ISUB": OP_ISUB, "IMUL": OP_IMUL, "IDIV": OP_IDIV, "IMOD": OP_IMOD, "INOT": OP_INOT,
		"INEG": OP_INEG, "IEQ": OP_IEQ, "INE": OP_INE, "IGT": OP_IGT, "IGE": OP_IGE, "ILT": OP_ILT, "ILE": OP_ILE,
		"FADD": OP_FADD, "FSUB": OP_FSUB, "FMUL": OP_FMUL, "FDIV": OP_FDIV, "FMOD": OP_FMOD, "FNEG": OP_FNEG,
		"FEQ": OP_FEQ, "FNE": OP_FNE, "FGT": OP_FGT, "FGE": OP_FGE, "FLT": OP_FLT, "FLE": OP_FLE,
		"VADD": OP_VADD, "VSUB": OP_VSUB, "VMUL": OP_VMUL, "VDIV": OP_VDIV, "VNEG": OP_VNEG,
		"IAND": OP_IAND, "IOR": OP_IOR, "IXOR": OP_IXOR, "I2F": OP_I2F, "F2I": OP_F2I, "F2V": OP_F2V,
		"DUP": OP_DUP, "DROP": OP_DROP, "LOAD": OP_LOAD, "STORE": OP_STORE, "STORE_REV": OP_STORE_REV,
		"LOAD_N": OP_LOAD_N, "STORE_N": OP_STORE_N, "IOFFSET": OP_IOFFSET, "CATCH": OP_CATCH, "THROW": OP_THROW,
		"CALLINDIRECT": OP_CALLINDIRECT, "IS_BIT_SET": OP_IS_BIT_SET,
	}
	return table.get(nm, -1)

## Instruction index of the function a CALLINDIRECT byte address names.
func indirect_target(pc: int) -> int:
	if func_at_pc.has(pc):
		return func_at_pc[pc]
	# page padding before a page-aligned function
	var p := pc
	for _i in PAGE + 2:
		if p < 0 or p >= code.size():
			return -1
		var nm: String = YSC[code[p]][0]
		if nm == "ENTER":
			var idx: int = func_at_pc.get(p, -1)
			func_at_pc[pc] = idx
			return idx
		if nm == "NOP":
			p += 1
		elif nm == "J":
			p = p + 3 + _s16(p + 1)
		else:
			return -1
	return -1
