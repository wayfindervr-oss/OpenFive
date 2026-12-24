#include "ysc_vm_native.h"
#include "qc_heap_count.h"

#include <godot_cpp/classes/dir_access.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>

using namespace godot;
using namespace ysc;

namespace {

constexpr uint64_t GLOBALS = 1;
constexpr uint64_t STATICS = 0x1000;
constexpr uint64_t STACK = 0x2000;
constexpr uint64_t STRINGS = 0x3000;
constexpr uint64_t RET_ROOT = ~0ULL;  // -1
constexpr double PI = 3.1415926535897932384626433833;

// YSC opcodes, current layout (FORMATS.md "Scripts")
enum Op : uint8_t {
	NOP = 0, IADD, ISUB, IMUL, IDIV, IMOD, INOT, INEG, IEQ, INE, IGT, IGE, ILT, ILE,
	FADD, FSUB, FMUL, FDIV, FMOD, FNEG, FEQ, FNE, FGT, FGE, FLT, FLE,
	VADD, VSUB, VMUL, VDIV, VNEG, IAND, IOR, IXOR, I2F, F2I, F2V,
	PUSH_CONST_U8, PUSH_CONST_U8_U8, PUSH_CONST_U8_U8_U8, PUSH_CONST_U32, PUSH_CONST_F, DUP, DROP,
	NATIVE, ENTER, LEAVE, LOAD, STORE, STORE_REV, LOAD_N, STORE_N,
	ARRAY_U8, ARRAY_U8_LOAD, ARRAY_U8_STORE, LOCAL_U8, LOCAL_U8_LOAD, LOCAL_U8_STORE,
	STATIC_U8, STATIC_U8_LOAD, STATIC_U8_STORE, IADD_U8, IMUL_U8, IOFFSET,
	IOFFSET_U8, IOFFSET_U8_LOAD, IOFFSET_U8_STORE, PUSH_CONST_S16, IADD_S16, IMUL_S16,
	IOFFSET_S16, IOFFSET_S16_LOAD, IOFFSET_S16_STORE, ARRAY_U16, ARRAY_U16_LOAD, ARRAY_U16_STORE,
	LOCAL_U16, LOCAL_U16_LOAD, LOCAL_U16_STORE, STATIC_U16, STATIC_U16_LOAD, STATIC_U16_STORE,
	GLOBAL_U16, GLOBAL_U16_LOAD, GLOBAL_U16_STORE, J, JZ, IEQ_JZ, INE_JZ, IGT_JZ, IGE_JZ, ILT_JZ, ILE_JZ,
	CALL, STATIC_U24, STATIC_U24_LOAD, STATIC_U24_STORE, GLOBAL_U24, GLOBAL_U24_LOAD, GLOBAL_U24_STORE,
	PUSH_CONST_U24, SWITCH, STRING, STRINGHASH, TEXT_LABEL_ASSIGN_STRING, TEXT_LABEL_ASSIGN_INT,
	TEXT_LABEL_APPEND_STRING, TEXT_LABEL_APPEND_INT, TEXT_LABEL_COPY, CATCH, THROW, CALLINDIRECT,
	PUSH_CONST_M1, PUSH_CONST_0, PUSH_CONST_1, PUSH_CONST_2, PUSH_CONST_3, PUSH_CONST_4, PUSH_CONST_5,
	PUSH_CONST_6, PUSH_CONST_7, PUSH_CONST_FM1, PUSH_CONST_F0, PUSH_CONST_F1, PUSH_CONST_F2, PUSH_CONST_F3,
	PUSH_CONST_F4, PUSH_CONST_F5, PUSH_CONST_F6, PUSH_CONST_F7, IS_BIT_SET, OP_COUNT
};

inline bool is_ptr(uint64_t v) { return (int64_t)v >= (int64_t)(1ULL << 32); }
inline int64_t wrap32(int64_t v) { return (int64_t)(int32_t)(uint32_t)v; }
inline uint64_t from_int(int64_t v) { return (uint64_t)v; }
// integer view: pointers whole, everything else the signed low 32 bits
inline int64_t ival(uint64_t v) { return is_ptr(v) ? (int64_t)v : (int64_t)(int32_t)(uint32_t)v; }
inline float fval(uint64_t v) {
	uint32_t b = (uint32_t)v;
	float f;
	std::memcpy(&f, &b, 4);
	return f;
}
inline uint64_t from_float(float f) {
	uint32_t b;
	std::memcpy(&b, &f, 4);
	return (uint64_t)b;
}
inline int64_t iarith(uint64_t x, uint64_t y, int kind) {
	int64_t p = ival(x), q = ival(y), r = 0;
	switch (kind) {
		case 0: r = (int64_t)((uint64_t)p + (uint64_t)q); break;
		case 1: r = (int64_t)((uint64_t)p - (uint64_t)q); break;
		case 2: r = (int64_t)((uint64_t)p * (uint64_t)q); break;
		case 3: r = p & q; break;
		case 4: r = p | q; break;
		default: r = p ^ q; break;
	}
	if (p >= (int64_t)(1ULL << 32) || q >= (int64_t)(1ULL << 32)) return r;
	return wrap32(r);
}
inline int64_t f2i(float f) {
	if (!std::isfinite(f)) return 0;
	double t = std::trunc((double)f);
	if (std::fabs(t) < 9.2e18) return wrap32((int64_t)t);
	double m = std::fmod(t, 4294967296.0);
	if (m < 0) m += 4294967296.0;
	return wrap32((int64_t)m);
}
// Godot's fposmod (double)
inline double fposmod(double x, double y) {
	double v = std::fmod(x, y);
	if ((v < 0 && y > 0) || (v > 0 && y < 0)) v += y;
	return v + 0.0;
}
inline double deg2rad(double d) { return d * (PI / 180.0); }
inline double rad2deg(double r) { return r * (180.0 / PI); }
// Transcendentals go through the engine (UtilityFunctions), so results are bit-identical to the`n// GDScript VM; Godot Vector3 (single precision) maths, as the GDScript natives compute it
inline float vlen2(float x, float y, float z) { return x * x + y * y + z * z; }
inline float vlen(float x, float y, float z) { return std::sqrt(vlen2(x, y, z)); }

std::string lower(std::string s) {
	for (char &c : s) {
		if (c >= 'A' && c <= 'Z') c = (char)(c - 'A' + 'a');
	}
	return s;
}

std::string to_std(const String &s) {
	CharString c = s.utf8();
	return std::string(c.get_data(), (size_t)c.length());
}

String from_std(const std::string &s) { return String::utf8(s.c_str(), (int)s.size()); }

std::string hex64(uint64_t h) {
	char buf[24];
	snprintf(buf, sizeof buf, "0x%016llX", (unsigned long long)h);
	return buf;
}

// -- core natives (engine-independent; same semantics as natives_system.gd and
// the pure part of natives_misc.gd)
enum Core {
	C_WAIT, C_GET_GAME_TIMER, C_GET_FRAME_COUNT, C_GET_FRAME_TIME, C_TIMESTEP, C_SETTIMERA, C_SETTIMERB, C_TIMERA,
	C_TIMERB, C_SIN, C_COS, C_TAN, C_ASIN, C_ACOS, C_ATAN, C_ATAN2, C_SQRT, C_POW, C_LOG10, C_ABSF, C_ABSI, C_FLOOR,
	C_CEIL, C_ROUND, C_TO_FLOAT, C_SHIFT_LEFT, C_SHIFT_RIGHT, C_VMAG, C_VMAG2, C_VDIST, C_VDIST2, C_REQUEST_SCRIPT,
	C_REQUEST_SCRIPT_WITH_NAME_HASH, C_HAS_SCRIPT_LOADED, C_HAS_SCRIPT_WITH_NAME_HASH_LOADED, C_DOES_SCRIPT_EXIST,
	C_DOES_SCRIPT_WITH_NAME_HASH_EXIST, C_SET_SCRIPT_AS_NO_LONGER_NEEDED, C_SET_SCRIPT_WITH_NAME_HASH_AS_NO_LONGER_NEEDED,
	C_START_NEW_SCRIPT, C_START_NEW_SCRIPT_WITH_ARGS, C_START_NEW_SCRIPT_WITH_NAME_HASH,
	C_START_NEW_SCRIPT_WITH_NAME_HASH_AND_ARGS, C_TERMINATE_THIS_THREAD, C_TERMINATE_THREAD, C_IS_THREAD_ACTIVE,
	C_GET_ID_OF_THIS_THREAD, C_GET_THIS_SCRIPT_NAME, C_GET_HASH_OF_THIS_SCRIPT_NAME,
	C_GET_NUMBER_OF_THREADS_RUNNING_THE_SCRIPT_WITH_THIS_HASH, C_GET_HASH_KEY, C_ARE_STRINGS_EQUAL, C_COMPARE_STRINGS,
	C_IS_STRING_NULL, C_IS_STRING_NULL_OR_EMPTY, C_GET_LENGTH_OF_LITERAL_STRING, C_GET_LENGTH_OF_LITERAL_STRING_IN_BYTES,
	C_STRING_TO_INT, C_SET_BIT, C_CLEAR_BIT, C_IS_BIT_SET, C_SET_BITS_IN_RANGE, C_GET_BITS_IN_RANGE,
	C_GET_DISTANCE_BETWEEN_COORDS, C_GET_HEADING_FROM_VECTOR_2D,
	C_DOES_ENTITY_EXIST, C_IS_ENTITY_DEAD, C_IS_PED_INJURED, C_IS_PED_DEAD_OR_DYING, C_IS_ENTITY_A_PED,
	C_IS_ENTITY_A_VEHICLE, C_COUNT
};

const char *CORE_NAMES[C_COUNT] = {
	"WAIT", "GET_GAME_TIMER", "GET_FRAME_COUNT", "GET_FRAME_TIME", "TIMESTEP", "SETTIMERA", "SETTIMERB", "TIMERA",
	"TIMERB", "SIN", "COS", "TAN", "ASIN", "ACOS", "ATAN", "ATAN2", "SQRT", "POW", "LOG10", "ABSF", "ABSI", "FLOOR",
	"CEIL", "ROUND", "TO_FLOAT", "SHIFT_LEFT", "SHIFT_RIGHT", "VMAG", "VMAG2", "VDIST", "VDIST2", "REQUEST_SCRIPT",
	"REQUEST_SCRIPT_WITH_NAME_HASH", "HAS_SCRIPT_LOADED", "HAS_SCRIPT_WITH_NAME_HASH_LOADED", "DOES_SCRIPT_EXIST",
	"DOES_SCRIPT_WITH_NAME_HASH_EXIST", "SET_SCRIPT_AS_NO_LONGER_NEEDED", "SET_SCRIPT_WITH_NAME_HASH_AS_NO_LONGER_NEEDED",
	"START_NEW_SCRIPT", "START_NEW_SCRIPT_WITH_ARGS", "START_NEW_SCRIPT_WITH_NAME_HASH",
	"START_NEW_SCRIPT_WITH_NAME_HASH_AND_ARGS", "TERMINATE_THIS_THREAD", "TERMINATE_THREAD", "IS_THREAD_ACTIVE",
	"GET_ID_OF_THIS_THREAD", "GET_THIS_SCRIPT_NAME", "GET_HASH_OF_THIS_SCRIPT_NAME",
	"GET_NUMBER_OF_THREADS_RUNNING_THE_SCRIPT_WITH_THIS_HASH", "GET_HASH_KEY", "ARE_STRINGS_EQUAL", "COMPARE_STRINGS",
	"IS_STRING_NULL", "IS_STRING_NULL_OR_EMPTY", "GET_LENGTH_OF_LITERAL_STRING", "GET_LENGTH_OF_LITERAL_STRING_IN_BYTES",
	"STRING_TO_INT", "SET_BIT", "CLEAR_BIT", "IS_BIT_SET", "SET_BITS_IN_RANGE", "GET_BITS_IN_RANGE",
	"GET_DISTANCE_BETWEEN_COORDS", "GET_HEADING_FROM_VECTOR_2D",
	"DOES_ENTITY_EXIST", "IS_ENTITY_DEAD", "IS_PED_INJURED", "IS_PED_DEAD_OR_DYING", "IS_ENTITY_A_PED",
	"IS_ENTITY_A_VEHICLE",
};

const std::unordered_map<std::string, int> &core_index() {
	static std::unordered_map<std::string, int> m = [] {
		std::unordered_map<std::string, int> r;
		for (int i = 0; i < C_COUNT; i++) r[CORE_NAMES[i]] = i;
		return r;
	}();
	return m;
}

struct Reader {
	const uint8_t *p;
	size_t n, at = 0;
	bool ok = true;
	uint32_t u32() {
		if (at + 4 > n) { ok = false; return 0; }
		uint32_t v;
		std::memcpy(&v, p + at, 4);
		at += 4;
		return v;
	}
	uint16_t u16() {
		if (at + 2 > n) { ok = false; return 0; }
		uint16_t v;
		std::memcpy(&v, p + at, 2);
		at += 2;
		return v;
	}
	uint64_t u64() {
		if (at + 8 > n) { ok = false; return 0; }
		uint64_t v;
		std::memcpy(&v, p + at, 8);
		at += 8;
		return v;
	}
	std::vector<uint8_t> bytes(size_t k) {
		if (at + k > n) { ok = false; return {}; }
		std::vector<uint8_t> v(p + at, p + at + k);
		at += k;
		return v;
	}
};

}  // namespace

// ---------------------------------------------------------------------------

YscVmNative::YscVmNative() {
	programs.emplace_back(nullptr);
	// VM perf round (11-09): QC_OLD_VM_RUN=1 runs the interpreter as before (run(), not run_fast())
	if (OS::get_singleton() && OS::get_singleton()->get_environment("QC_OLD_VM_RUN") == "1") fast_run = false;
}
YscVmNative::~YscVmNative() {}

uint32_t YscVmNative::joaat(const std::string &s) {
	uint32_t h = 0;
	for (unsigned char c : s) {
		if (c >= 'A' && c <= 'Z') c = (unsigned char)(c - 'A' + 'a');
		h += c;
		h += h << 10;
		h ^= h >> 6;
	}
	h += h << 3;
	h ^= h >> 11;
	h += h << 15;
	return h;
}

uint64_t YscVmNative::to_slot(const Variant &v) {
	switch (v.get_type()) {
		case Variant::INT: return (uint64_t)(int64_t)v;
		case Variant::FLOAT: return from_float((float)(double)v);
		case Variant::BOOL: return (bool)v ? 1 : 0;
		default: return 0;
	}
}

void YscVmNative::set_script_dir(const String &p) {
	script_dir = p;
	PackedStringArray files = DirAccess::get_files_at(p);
	PackedStringArray names;
	for (int i = 0; i < files.size(); i++) {
		if (files[i].ends_with(".qsc")) names.push_back(files[i].trim_suffix(".qsc").to_lower());
	}
	set_script_names(names);
}

void YscVmNative::set_script_names(const PackedStringArray &names) {
	script_by_hash.clear();
	script_exists.clear();
	for (int i = 0; i < names.size(); i++) {
		std::string n = lower(to_std(names[i]));
		script_by_hash[joaat(n)] = n;
		script_exists[n] = true;
	}
}

void YscVmNative::register_native(const String &name, const Callable &fn) {
	script_natives[to_std(name)] = fn;
	generation++;
}

void YscVmNative::set_entity(int64_t handle, int kind) {
	if (kind == 0) entities.erase(handle);
	else entities[handle] = kind;
}

void YscVmNative::register_const(const String &name, const Variant &value) {
	const_natives[to_std(name)] = value;
	generation++;
}

// -- programs ------------------------------------------------------------------
int YscVmNative::add_program_bytes(const PackedByteArray &qsc) {
	Reader r{qsc.ptr(), (size_t)qsc.size()};
	if (qsc.size() < 8 || std::memcmp(qsc.ptr(), "QSC1", 4) != 0) {
		UtilityFunctions::push_error("[ScriptVM] not a QSC container");
		return -1;
	}
	r.at = 4;
	if (r.u32() != 1) {
		UtilityFunctions::push_error("[ScriptVM] unsupported QSC version");
		return -1;
	}
	auto p = std::make_unique<Program>();
	auto nb = r.bytes(r.u32());
	p->name = std::string(nb.begin(), nb.end());  // as the file has it (thread names); lookups are lower-case
	p->arg_count = r.u32();
	uint32_t n = r.u32();
	p->statics.resize(n);
	for (uint32_t i = 0; i < n && r.ok; i++) p->statics[i] = r.u64();
	p->global_block = r.u32();
	n = r.u32();
	p->globals.resize(n);
	for (uint32_t i = 0; i < n && r.ok; i++) p->globals[i] = r.u64();
	n = r.u32();
	p->native_hashes.resize(n);
	p->native_names.resize(n);
	p->native_short.resize(n);
	for (uint32_t i = 0; i < n && r.ok; i++) {
		p->native_hashes[i] = r.u64();
		auto s = r.bytes(r.u16());
		p->native_names[i] = std::string(s.begin(), s.end());
		size_t c = p->native_names[i].rfind("::");
		p->native_short[i] = c == std::string::npos ? p->native_names[i] : p->native_names[i].substr(c + 2);
	}
	p->natives.resize(n);
	p->strings = r.bytes(r.u32());
	p->code = r.bytes(r.u32());
	if (!r.ok) {
		UtilityFunctions::push_error("[ScriptVM] truncated QSC");
		return -1;
	}
	std::string key = lower(p->name);
	auto it = program_ids.find(key);
	if (it != program_ids.end()) return it->second;
	int pid = (int)programs.size();
	program_ids[key] = pid;
	if (!p->globals.empty()) {
		size_t base = (size_t)p->global_block << 18;
		if (globals.size() < base + p->globals.size()) globals.resize(base + p->globals.size(), 0);
		for (size_t i = 0; i < p->globals.size(); i++) globals[base + i] = from_int(wrap32((int64_t)p->globals[i]));
		// memory round 4 (11-01): the block's initial values are in the VM's globals now and nothing reads the
		// program's copy again (a program is added once: the name lookup above returns before this)
		program_globals_freed += (int64_t)(p->globals.capacity() * sizeof(uint64_t));
		std::vector<uint64_t>().swap(p->globals);
	}
	programs.push_back(std::move(p));
	return pid;
}

int YscVmNative::load_program(const String &name) {
	std::string key = lower(to_std(name));
	auto it = program_ids.find(key);
	if (it != program_ids.end()) return it->second;
	String path = script_dir + "/" + from_std(key) + ".qsc";
	if (!FileAccess::file_exists(path)) return -1;
	return add_program_bytes(FileAccess::get_file_as_bytes(path));
}

bool YscVmNative::has_program(const String &name) const {
	return program_ids.count(lower(to_std(name))) > 0;
}

int YscVmNative::start_thread_raw(const std::string &name, const std::vector<uint64_t> &args) {
	int pid = load_program(from_std(name));
	if (pid < 0) return 0;
	Program *prog = programs[pid].get();
	auto t = std::make_unique<Thread>();
	t->tid = next_tid++;
	t->pid = pid;
	t->prog = prog;
	t->statics.resize(prog->statics.size());
	for (size_t i = 0; i < prog->statics.size(); i++) t->statics[i] = from_int(wrap32((int64_t)prog->statics[i]));
	size_t base = prog->statics.size() - prog->arg_count;
	for (size_t i = 0; i < std::min<size_t>(args.size(), prog->arg_count); i++) t->statics[base + i] = args[i];
	t->stack.reserve(1024);
	t->stack.push_back(RET_ROOT);
	t->timer_a = time_ms;
	t->timer_b = time_ms;
	int tid = t->tid;
	threads[tid] = t.get();
	thread_list.push_back(std::move(t));
	return tid;
}

int YscVmNative::start_thread(const String &name, const Array &args) {
	std::vector<uint64_t> a;
	for (int i = 0; i < args.size(); i++) a.push_back(to_slot(args[i]));
	return start_thread_raw(lower(to_std(name)), a);
}

Thread *YscVmNative::thread(int tid) const {
	auto it = threads.find(tid);
	return it == threads.end() ? nullptr : it->second;
}

void YscVmNative::kill(int tid) {
	if (Thread *t = thread(tid)) t->state = KILLED;
}

bool YscVmNative::is_alive(int tid) const {
	Thread *t = thread(tid);
	return t && (t->state == RUNNING || t->state == WAITING);
}

PackedInt64Array YscVmNative::thread_ids() const {
	PackedInt64Array out;
	for (auto &t : thread_list) out.push_back(t->tid);
	return out;
}
String YscVmNative::thread_name(int tid) const {
	Thread *t = thread(tid);
	return t ? from_std(t->prog->name) : String();
}
int YscVmNative::thread_state(int tid) const {
	Thread *t = thread(tid);
	return t ? t->state : KILLED;
}
String YscVmNative::thread_error(int tid) const {
	Thread *t = thread(tid);
	return t ? from_std(t->error) : String();
}
int64_t YscVmNative::thread_insns(int tid) const {
	Thread *t = thread(tid);
	return t ? t->insns : 0;
}
int64_t YscVmNative::thread_pc(int tid) const {
	Thread *t = thread(tid);
	return t ? t->pc : -1;
}
PackedInt64Array YscVmNative::thread_statics(int tid) const {
	PackedInt64Array out;
	if (Thread *t = thread(tid)) {
		out.resize((int64_t)t->statics.size());
		for (size_t i = 0; i < t->statics.size(); i++) out.set((int64_t)i, (int64_t)t->statics[i]);
	}
	return out;
}
PackedInt64Array YscVmNative::thread_callstack(int tid) const {
	// walks the frame chain: a frame at fp holds args[argc], return address, caller fp; argc comes
	// from the ENTER that starts the function containing the pc (found by scanning back for ENTER)
	PackedInt64Array out;
	Thread *t = thread(tid);
	if (!t) return out;
	const auto &code = t->prog->code;
	auto argc_of = [&](uint32_t pc) -> int {
		// linear sweep from the start of the program to the last ENTER at or before pc
		uint32_t p = 0;
		int argc = -1;
		while (p < code.size() && p <= pc) {
			uint8_t op = code[p];
			uint32_t size = 1;
			static const uint8_t fixed[OP_COUNT] = {0};
			(void)fixed;
			switch (op) {
				case ENTER: argc = code[p + 1]; size = 5 + code[p + 4]; break;
				case SWITCH: size = 2 + 6 * code[p + 1]; break;
				case PUSH_CONST_U8: case ARRAY_U8: case ARRAY_U8_LOAD: case ARRAY_U8_STORE: case LOCAL_U8:
				case LOCAL_U8_LOAD: case LOCAL_U8_STORE: case STATIC_U8: case STATIC_U8_LOAD: case STATIC_U8_STORE:
				case IADD_U8: case IMUL_U8: case IOFFSET_U8: case IOFFSET_U8_LOAD: case IOFFSET_U8_STORE:
				case TEXT_LABEL_ASSIGN_STRING: case TEXT_LABEL_ASSIGN_INT: case TEXT_LABEL_APPEND_STRING:
				case TEXT_LABEL_APPEND_INT: size = 2; break;
				case PUSH_CONST_U8_U8: case LEAVE: case PUSH_CONST_S16: case IADD_S16: case IMUL_S16: case IOFFSET_S16:
				case IOFFSET_S16_LOAD: case IOFFSET_S16_STORE: case ARRAY_U16: case ARRAY_U16_LOAD: case ARRAY_U16_STORE:
				case LOCAL_U16: case LOCAL_U16_LOAD: case LOCAL_U16_STORE: case STATIC_U16: case STATIC_U16_LOAD:
				case STATIC_U16_STORE: case GLOBAL_U16: case GLOBAL_U16_LOAD: case GLOBAL_U16_STORE: case J: case JZ:
				case IEQ_JZ: case INE_JZ: case IGT_JZ: case IGE_JZ: case ILT_JZ: case ILE_JZ: size = 3; break;
				case PUSH_CONST_U8_U8_U8: case NATIVE: case CALL: case STATIC_U24: case STATIC_U24_LOAD:
				case STATIC_U24_STORE: case GLOBAL_U24: case GLOBAL_U24_LOAD: case GLOBAL_U24_STORE:
				case PUSH_CONST_U24: size = 4; break;
				case PUSH_CONST_U32: case PUSH_CONST_F: size = 5; break;
				default: size = 1; break;
			}
			p += size;
		}
		return argc;
	};
	uint32_t pc = t->pc;
	uint32_t fp = t->fp;
	for (int depth = 0; depth < 64; depth++) {
		out.push_back(pc);
		int argc = argc_of(pc);
		if (argc < 0 || (size_t)fp + argc + 1 >= t->stack.size()) break;
		uint64_t ret = t->stack[fp + (uint32_t)argc];
		if (ret == RET_ROOT) break;
		fp = (uint32_t)t->stack[fp + (uint32_t)argc + 1];
		pc = (uint32_t)ret;
	}
	return out;
}

int64_t YscVmNative::global_raw(int64_t index) const {
	return index >= 0 && (size_t)index < globals.size() ? (int64_t)globals[(size_t)index] : 0;
}
PackedInt64Array YscVmNative::globals_range(int64_t from, int64_t count) const {
	PackedInt64Array out;
	out.resize(count);
	for (int64_t i = 0; i < count; i++) out.set(i, global_raw(from + i));
	return out;
}

std::string YscVmNative::script_name_of_hash(uint32_t h) const {
	auto it = script_by_hash.find(h);
	return it == script_by_hash.end() ? std::string() : it->second;
}

Dictionary YscVmNative::get_unknown_counts() const {
	Dictionary d;
	for (auto &kv : unknown_counts) d[from_std(kv.first)] = kv.second;
	return d;
}

Dictionary YscVmNative::get_script_call_counts() const {
	Dictionary d;
	for (auto &kv : script_call_counts) d[from_std(kv.first)] = kv.second;
	return d;
}

Dictionary YscVmNative::mem_stats() const {
	auto vb = [](const auto &v) -> int64_t { return (int64_t)(v.capacity() * sizeof(v[0])); };
	int64_t prog_b = 0, thr_b = 0;
	int64_t errored = 0;
	for (auto &p : programs) {
		if (!p) continue;
		prog_b += vb(p->statics) + vb(p->globals) + vb(p->native_hashes) + vb(p->strings) + vb(p->code) +
				(int64_t)(p->natives.capacity() * sizeof(ysc::NativeSlot));
		for (auto &s : p->native_names) prog_b += (int64_t)s.capacity() + 32;
		for (auto &s : p->native_short) prog_b += (int64_t)s.capacity() + 32;
	}
	for (auto &t : thread_list) {
		thr_b += vb(t->statics) + vb(t->stack) + (int64_t)(t->catches.capacity() * sizeof(ysc::Catch)) + (int64_t)sizeof(ysc::Thread);
		if (t->state == ysc::ERRORED) errored++;
	}
	Dictionary d;
	d["programs"] = (int64_t)programs.size();
	d["program_bytes"] = prog_b;
	d["threads"] = (int64_t)thread_list.size();
	d["threads_errored"] = errored;
	d["thread_bytes"] = thr_b;
	d["globals_bytes"] = vb(globals);
	d["string_pool_bytes"] = pool_pid >= 0 ? (int64_t)programs[(size_t)pool_pid]->strings.capacity() : (int64_t)0;
	d["entities"] = (int64_t)entities.size();
	d["requested"] = (int64_t)requested.size();
	d["native_log"] = (int64_t)native_log.size();
	d["trace"] = (int64_t)trace.size();
	d["unknown_counts"] = (int64_t)unknown_counts.size();
	d["script_call_counts"] = (int64_t)script_call_counts.size();
	// memory round 4 (11-01): this library's whole C++ heap (every VM's programs, globals, threads, tables)
	d["heap_bytes"] = qc_heap_bytes();
	d["heap_allocs"] = qc_heap_allocs();
	d["globals_size_bytes"] = (int64_t)(globals.size() * sizeof(uint64_t));
	d["program_globals_freed"] = program_globals_freed;
	return d;
}

// -- scheduling ------------------------------------------------------------------
void YscVmNative::tick() {
	size_t n = thread_list.size();  // threads started this frame run from the next one
	if (profile) prof_frames++;
	for (size_t i = 0; i < n; i++) {
		Thread *t = thread_list[i].get();
		if (t->state == WAITING && time_ms >= t->wake_at) t->state = RUNNING;
		if (t->state == RUNNING) {
			if (!profile) {
				exec(t);
				continue;
			}
			ProfRow &r = prof_scripts[t->prog->name];
			int64_t i0 = t->insns;
			auto c0 = std::chrono::steady_clock::now();
			exec(t);
			r.run_ns += std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now() - c0).count();
			r.insns += t->insns - i0;
			r.runs++;
		}
	}
	for (size_t i = 0; i < thread_list.size();) {
		if (thread_list[i]->state == KILLED && !keep_killed) {
			threads.erase(thread_list[i]->tid);
			thread_list.erase(thread_list.begin() + (long)i);
		} else {
			i++;
		}
	}
	frame++;
	time_ms += frame_ms;
}

Dictionary YscVmNative::take_profile() {
	Dictionary d, s, nat;
	for (auto &kv : prof_scripts) {
		const ProfRow &r = kv.second;
		Array row;
		row.push_back(r.run_ns / 1000);
		row.push_back(r.native_ns / 1000);
		row.push_back(r.insns);
		row.push_back(r.calls);
		row.push_back(r.runs);
		s[from_std(kv.first)] = row;
	}
	for (auto &kv : prof_natives) {
		Array row;
		row.push_back(kv.second.calls);
		row.push_back(kv.second.native_ns / 1000);
		nat[from_std(kv.first)] = row;
	}
	d["frames"] = prof_frames;
	d["scripts"] = s;
	d["natives"] = nat;
	prof_scripts.clear();
	prof_natives.clear();
	prof_frames = 0;
	return d;
}

void YscVmNative::wait(int tid, int ms) {
	if (Thread *t = thread(tid)) {
		t->state = WAITING;
		t->wake_at = time_ms + std::max(0, ms);
	}
}

void YscVmNative::terminate(int tid) {
	if (Thread *t = thread(tid)) t->state = KILLED;
}

// -- memory ----------------------------------------------------------------------
bool YscVmNative::resolve(Thread *t, uint64_t ptr, MemRef &mem, size_t &idx) {
	if (!is_ptr(ptr) || (ptr & 7)) return false;
	uint64_t sp = ptr >> 32;
	idx = (size_t)((ptr & 0xFFFFFFFFULL) >> 3);
	if (sp == GLOBALS) {
		if (idx >= globals.size()) globals.resize(idx + 1, 0);
		mem.p = globals.data();
		mem.n = globals.size();
		mem.globals = true;
		return true;
	}
	uint64_t kind = sp & 0xF000;
	int tid = (int)(sp & 0xFFF);
	Thread *th = (t && t->tid == tid) ? t : thread(tid);
	if (!th) return false;
	if (kind == STATICS) {
		mem.p = th->statics.data();
		mem.n = th->statics.size();
	} else if (kind == STACK) {
		mem.p = th->stack.data();
		mem.n = th->stack.size();
	} else {
		return false;
	}
	mem.globals = false;
	return true;
}

uint64_t YscVmNative::load(Thread *t, uint64_t ptr) {
	MemRef mem;
	size_t i;
	if (!resolve(t, ptr, mem, i) || i >= mem.size()) {
		fail(t, "bad read at " + hex64(ptr));
		return 0;
	}
	return mem[i];
}

void YscVmNative::store(Thread *t, uint64_t ptr, uint64_t v, uint32_t pc) {
	MemRef mem;
	size_t i;
	if (!resolve(t, ptr, mem, i) || i >= mem.size()) {
		fail(t, "bad write at " + hex64(ptr));
		return;
	}
	if (watching && mem.globals && mem[i] != v && watched(i)) watch_hit(t, i, mem[i], v, pc);
	mem[i] = v;
}

void YscVmNative::set_global_watch(const PackedInt64Array &ranges) {
	watch_ranges.clear();
	for (int64_t k = 0; k < ranges.size(); k++) watch_ranges.push_back(ranges[k]);
	watching = watch_ranges.size() >= 2;
}

Array YscVmNative::take_global_watch() {
	Array out = watch_log;
	watch_log = Array();
	return out;
}

void YscVmNative::watch_hit(Thread *t, size_t idx, uint64_t old_v, uint64_t new_v, uint32_t pc) {
	Array row;
	row.push_back(frame);
	PackedInt64Array cs;
	if (t) {
		if (pc != UINT32_MAX) t->pc = pc;  // run() keeps the pc in a local; the callstack walk reads t->pc
		row.push_back(from_std(t->prog->name));
		row.push_back((int64_t)t->pc);
		cs = thread_callstack(t->tid);
	} else {
		row.push_back(String("(host)"));
		row.push_back((int64_t)-1);
	}
	row.push_back(cs);
	row.push_back((int64_t)idx);
	row.push_back((int64_t)(int32_t)(uint32_t)old_v);
	row.push_back((int64_t)(int32_t)(uint32_t)new_v);
	watch_log.push_back(row);
}

std::string YscVmNative::cstring(Thread *t, uint64_t ptr, bool *is_null) {
	if (is_null) *is_null = ptr == 0;
	if (!is_ptr(ptr)) return std::string();
	uint64_t sp = ptr >> 32;
	size_t off = (size_t)(ptr & 0xFFFFFFFFULL);
	if ((sp & 0xF000) == STRINGS) {
		size_t pid = (size_t)(sp & 0xFFF);
		if (pid >= programs.size() || !programs[pid]) return std::string();
		const auto &s = programs[pid]->strings;
		if (off >= s.size()) return std::string();
		size_t e = off;
		while (e < s.size() && s[e]) e++;
		return std::string((const char *)s.data() + off, e - off);
	}
	MemRef mem;
	size_t i;
	if (!resolve(t, ptr & ~7ULL, mem, i)) return std::string();
	std::string out;
	size_t bo = off & 7;
	for (; i < mem.size(); i++, bo = 0) {
		uint64_t v = mem[i];
		for (size_t k = bo; k < 8; k++) {
			char c = (char)((v >> (8 * k)) & 0xFF);
			if (!c) return out;
			out.push_back(c);
		}
	}
	return out;
}

void YscVmNative::write_label(Thread *t, uint64_t ptr, const std::string &text, int size) {
	MemRef mem;
	size_t i;
	if (!resolve(t, ptr, mem, i)) {
		fail(t, "bad text label at " + hex64(ptr));
		return;
	}
	std::string data = text.substr(0, (size_t)std::max(size - 1, 0));
	data.push_back('\0');
	while (data.size() % 8) data.push_back('\0');
	int nslots = std::max(1, (size + 7) / 8);
	for (int k = 0; k < nslots; k++) {
		if (i + (size_t)k >= mem.size()) break;
		uint64_t v = 0;
		if ((size_t)(8 * k) < data.size()) std::memcpy(&v, data.data() + 8 * k, 8);
		mem[i + (size_t)k] = v;
	}
}

void YscVmNative::fail(Thread *t, const std::string &msg) {
	if (t && t->state != ERRORED) {
		t->state = ERRORED;
		char buf[32];
		snprintf(buf, sizeof buf, "@0x%X: ", t->pc);
		t->error = t->prog->name + buf + msg;
		UtilityFunctions::push_warning(String("[ScriptVM] ") + from_std(t->error));
	}
}

// -- the natives' API ---------------------------------------------------------------
int64_t YscVmNative::as_int(const Variant &v) const {
	if (v.get_type() == Variant::FLOAT) return (int64_t)(int32_t)(uint32_t)from_float((float)(double)v);
	return ival(to_slot(v));
}

double YscVmNative::as_float(const Variant &v) const {
	if (v.get_type() == Variant::FLOAT) return (double)v;
	return (double)fval(to_slot(v));
}

String YscVmNative::read_string(int t, const Variant &ptr) {
	return from_std(cstring(thread(t), to_slot(ptr)));
}

bool YscVmNative::is_null_string(const Variant &ptr) const {
	return ptr.get_type() != Variant::INT || (int64_t)ptr == 0;
}

Variant YscVmNative::load_ptr(int t, const Variant &ptr) {
	return (int64_t)load(thread(t), to_slot(ptr));
}

void YscVmNative::store_ptr(int t, const Variant &ptr, const Variant &v) {
	store(thread(t), to_slot(ptr), to_slot(v));
}

Array YscVmNative::read_slots(int t, const Variant &ptr, int count) {
	Array out;
	MemRef mem;
	size_t i;
	if (!resolve(thread(t), to_slot(ptr), mem, i)) return out;
	for (int k = 0; k < count && i + (size_t)k < mem.size(); k++) out.push_back((int64_t)mem[i + (size_t)k]);
	return out;
}

int64_t YscVmNative::string_ptr(const String &text) {
	if (pool_pid < 0) {
		auto p = std::make_unique<Program>();
		p->name = "__strings__";
		pool_pid = (int)programs.size();
		program_ids[p->name] = pool_pid;
		programs.push_back(std::move(p));
	}
	auto &s = programs[(size_t)pool_pid]->strings;
	std::string key = to_std(text);
	// reuse an identical string already in the pool
	std::string hay(s.begin(), s.end());
	size_t at = std::string::npos;
	for (size_t pos = hay.find(key); pos != std::string::npos; pos = hay.find(key, pos + 1)) {
		if ((pos == 0 || hay[pos - 1] == '\0') && pos + key.size() < hay.size() && hay[pos + key.size()] == '\0') {
			at = pos;
			break;
		}
	}
	if (at == std::string::npos) {
		at = s.size();
		s.insert(s.end(), key.begin(), key.end());
		s.push_back(0);
	}
	return (int64_t)(((STRINGS | (uint64_t)pool_pid) << 32) | at);
}

// -- natives ---------------------------------------------------------------------------
bool YscVmNative::bind_name(NativeSlot &s, const std::string &n) {
	if (n.empty()) return false;
	auto ci = core_index().find(n);
	if (ci != core_index().end()) {
		s.kind = NK_CORE;
		s.core = ci->second;
		return true;
	}
	auto k = const_natives.find(n);
	if (k != const_natives.end()) {
		s.kind = NK_CONST;
		s.value = k->second;
		return true;
	}
	auto f = script_natives.find(n);
	if (f != script_natives.end()) {
		s.kind = NK_SCRIPT;
		s.fn = f->second;
		return true;
	}
	return false;
}

void YscVmNative::resolve_native(Program *p, int idx) {
	NativeSlot &s = p->natives[(size_t)idx];
	s.generation = generation;
	const std::string &n = p->native_short[(size_t)idx];
	if (bind_name(s, n)) return;
	// a native this build's tables leave unnamed binds by its hash ("0x%016X", as the unknown counts name it): a
	// pin the host makes (natives_*.gd) without re-exporting the scripts, either bound under the hash itself or
	// aliased to the name it was pinned as (register_alias: the host's implementation of that name, built-ins too)
	if (n.empty()) {
		std::string hk = hex64(p->native_hashes[(size_t)idx]);
		if (bind_name(s, hk)) return;
		auto al = aliases.find(hk);
		if (al != aliases.end() && bind_name(s, al->second)) return;
	}
	s.kind = NK_UNKNOWN;
}

void YscVmNative::register_alias(const String &hash_key, const String &name) {
	aliases[to_std(hash_key)] = to_std(name);
	generation++;
}

void YscVmNative::call_native(Thread *t, int argc, int retc, int idx) {
	Program *p = t->prog;
	if ((size_t)idx >= p->natives.size()) {
		fail(t, "native index out of range");
		return;
	}
	NativeSlot &slot = p->natives[(size_t)idx];
	if (slot.kind == NK_UNRESOLVED || slot.generation != generation) resolve_native(p, idx);
	auto &st = t->stack;
	if (st.size() < (size_t)argc) {
		fail(t, "stack underflow in native call");
		return;
	}
	uint64_t args[64];
	int na = std::min(argc, 64);
	std::memcpy(args, st.data() + st.size() - (size_t)argc, sizeof(uint64_t) * (size_t)na);
	st.resize(st.size() - (size_t)argc);
	uint64_t ret[4] = {0, 0, 0, 0};
	std::chrono::steady_clock::time_point c_all;
	if (profile) c_all = std::chrono::steady_clock::now();
	switch (slot.kind) {
		case NK_CORE:
			core_native(slot.core, t, args, argc, ret, retc);
			break;
		case NK_CONST: {
			if (slot.value.get_type() == Variant::ARRAY) {
				Array a = slot.value;
				for (int k = 0; k < retc && k < a.size(); k++) ret[k] = to_slot(a[k]);
			} else {
				ret[0] = to_slot(slot.value);
			}
			break;
		}
		case NK_SCRIPT: {
			Array a;
			a.resize(argc);
			for (int k = 0; k < na; k++) a[k] = (int64_t)args[k];
			if (!slot.script_count) slot.script_count = &script_call_counts[p->native_short[(size_t)idx]];
			(*slot.script_count)++;
			std::chrono::steady_clock::time_point c0;
			if (profile) c0 = std::chrono::steady_clock::now();
			Variant res = slot.fn.call(this, t->tid, a);
			if (profile) {
				int64_t ns = std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now() - c0).count();
				ProfRow &rs = prof_scripts[p->name];
				rs.native_ns += ns;
				rs.calls++;
				const std::string &nm = p->native_short[(size_t)idx];
				ProfRow &rn = prof_natives[nm.empty() ? hex64(p->native_hashes[(size_t)idx]) : nm];
				rn.native_ns += ns;
				rn.calls++;
			}
			if (res.get_type() == Variant::ARRAY) {
				Array r = res;
				for (int k = 0; k < retc && k < r.size(); k++) ret[k] = to_slot(r[k]);
			} else if (res.get_type() != Variant::NIL) {
				ret[0] = to_slot(res);
			}
			break;
		}
		default: {
			const std::string &nm = p->native_names[(size_t)idx];
			if (!slot.unknown_count) slot.unknown_count = &unknown_counts[nm.empty() ? hex64(p->native_hashes[(size_t)idx]) : nm];
			(*slot.unknown_count)++;
			break;
		}
	}
	if (profile) {
		// (the whole call by kind, marshalling included: "~core:NAME", "~const", "~script", "~unknown")
		int64_t ns = std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now() - c_all).count();
		std::string k = slot.kind == NK_CORE ? std::string("~core:") + CORE_NAMES[slot.core] : slot.kind == NK_CONST ? "~const" : slot.kind == NK_SCRIPT ? "~script" : "~unknown";
		ProfRow &rk = prof_natives[k];
		rk.native_ns += ns;
		rk.calls++;
	}
	if (log_natives && (log_only.is_empty() || log_only.has(from_std(lower(p->name))))) {
		const std::string &nm = p->native_names[(size_t)idx];
		Array e;
		e.push_back(frame);
		e.push_back(from_std(p->name));
		e.push_back(from_std(nm.empty() ? hex64(p->native_hashes[(size_t)idx]) : nm));
		Array la;
		for (int k = 0; k < na; k++) la.push_back((int64_t)args[k]);
		e.push_back(la);
		e.push_back((int64_t)ret[0]);
		native_log.push_back(e);
	}
	for (int k = 0; k < retc; k++) st.push_back(ret[k]);
}

bool YscVmNative::core_native(int id, Thread *t, const uint64_t *a, int argc, uint64_t *ret, int retc) {
	auto F = [&](int i) { return fval(a[i]); };
	auto I = [&](int i) { return ival(a[i]); };
	auto S = [&](int i) { return cstring(t, a[i]); };
	auto setf = [&](double x) { ret[0] = from_float((float)x); };
	auto seti = [&](int64_t x) { ret[0] = from_int(x); };
	auto request = [&](const std::string &name) {
		std::string key = lower(name);
		if (!requested.count(key) && load_program(from_std(key)) >= 0) requested[key] = frame;
	};
	auto is_loaded = [&](const std::string &name) {
		auto it = requested.find(lower(name));
		return it != requested.end() && it->second < frame;
	};
	auto start = [&](const std::string &name, const std::vector<uint64_t> &args) -> int64_t {
		std::string key = lower(name);
		if (key.empty()) return 0;
		if (!requested.count(key)) {
			UtilityFunctions::push_warning(String("[ScriptVM] START_NEW_SCRIPT(") + from_std(key) + ") before REQUEST_SCRIPT");
			request(key);
		}
		return start_thread_raw(key, args);
	};
	auto read_args = [&](uint64_t ptr, int64_t n) {
		std::vector<uint64_t> out;
		MemRef mem;
		size_t i;
		if (resolve(t, ptr, mem, i)) {
			for (int64_t k = 0; k < n && i + (size_t)k < mem.size(); k++) out.push_back(mem[i + (size_t)k]);
		}
		return out;
	};
	switch (id) {
		case C_WAIT: wait(t->tid, (int)I(0)); break;
		case C_GET_GAME_TIMER: seti(wrap32(time_ms)); break;
		case C_GET_FRAME_COUNT: seti(wrap32(frame)); break;
		case C_GET_FRAME_TIME:
		case C_TIMESTEP: setf(frame_ms / 1000.0); break;
		case C_SETTIMERA: t->timer_a = time_ms - I(0); break;
		case C_SETTIMERB: t->timer_b = time_ms - I(0); break;
		case C_TIMERA: seti(wrap32(time_ms - t->timer_a)); break;
		case C_TIMERB: seti(wrap32(time_ms - t->timer_b)); break;
		case C_SIN: setf(UtilityFunctions::sin(deg2rad(F(0)))); break;
		case C_COS: setf(UtilityFunctions::cos(deg2rad(F(0)))); break;
		case C_TAN: setf(UtilityFunctions::tan(deg2rad(F(0)))); break;
		case C_ASIN: setf(rad2deg(UtilityFunctions::asin(std::clamp((double)F(0), -1.0, 1.0)))); break;
		case C_ACOS: setf(rad2deg(UtilityFunctions::acos(std::clamp((double)F(0), -1.0, 1.0)))); break;
		case C_ATAN: setf(rad2deg(UtilityFunctions::atan((double)F(0)))); break;
		case C_ATAN2: setf(rad2deg(UtilityFunctions::atan2((double)F(0), (double)F(1)))); break;
		case C_SQRT: { double x = F(0); setf(x >= 0.0 ? std::sqrt(x) : 0.0); break; }
		case C_POW: setf(UtilityFunctions::pow((double)F(0), (double)F(1))); break;
		case C_LOG10: { double x = F(0); setf(x > 0.0 ? UtilityFunctions::log(x) / UtilityFunctions::log(10.0) : 0.0); break; }
		case C_ABSF: setf(std::fabs((double)F(0))); break;
		case C_ABSI: seti(wrap32(std::llabs(I(0)))); break;
		case C_FLOOR: seti(wrap32((int64_t)std::floor((double)F(0)))); break;
		case C_CEIL: seti(wrap32((int64_t)std::ceil((double)F(0)))); break;
		case C_ROUND: seti(wrap32((int64_t)std::floor((double)F(0) + 0.5))); break;
		case C_TO_FLOAT: setf((double)I(0)); break;
		case C_SHIFT_LEFT: seti(wrap32((int64_t)((uint64_t)I(0) << (I(1) & 31)))); break;
		case C_SHIFT_RIGHT: seti(wrap32((int64_t)(((uint64_t)I(0) & 0xFFFFFFFFULL) >> (I(1) & 31)))); break;
		case C_VMAG: setf(vlen(F(0), F(1), F(2))); break;
		case C_VMAG2: setf(vlen2(F(0), F(1), F(2))); break;
		case C_VDIST: setf(vlen(F(3) - F(0), F(4) - F(1), F(5) - F(2))); break;
		case C_VDIST2: setf(vlen2(F(3) - F(0), F(4) - F(1), F(5) - F(2))); break;
		case C_REQUEST_SCRIPT: request(S(0)); break;
		case C_REQUEST_SCRIPT_WITH_NAME_HASH: {
			std::string n = script_name_of_hash((uint32_t)I(0));
			if (!n.empty()) request(n);
			break;
		}
		case C_HAS_SCRIPT_LOADED: seti(is_loaded(S(0)) ? 1 : 0); break;
		case C_HAS_SCRIPT_WITH_NAME_HASH_LOADED: {
			std::string n = script_name_of_hash((uint32_t)I(0));
			seti(!n.empty() && is_loaded(n) ? 1 : 0);
			break;
		}
		case C_DOES_SCRIPT_EXIST: seti(script_exists.count(lower(S(0))) ? 1 : 0); break;
		case C_DOES_SCRIPT_WITH_NAME_HASH_EXIST: seti(script_name_of_hash((uint32_t)I(0)).empty() ? 0 : 1); break;
		case C_SET_SCRIPT_AS_NO_LONGER_NEEDED:
		case C_SET_SCRIPT_WITH_NAME_HASH_AS_NO_LONGER_NEEDED: break;
		case C_START_NEW_SCRIPT: seti(start(S(0), {})); break;
		case C_START_NEW_SCRIPT_WITH_ARGS: seti(start(S(0), read_args(a[1], I(2)))); break;
		case C_START_NEW_SCRIPT_WITH_NAME_HASH: seti(start(script_name_of_hash((uint32_t)I(0)), {})); break;
		case C_START_NEW_SCRIPT_WITH_NAME_HASH_AND_ARGS:
			seti(start(script_name_of_hash((uint32_t)I(0)), read_args(a[1], I(2))));
			break;
		case C_TERMINATE_THIS_THREAD: t->state = KILLED; break;
		case C_TERMINATE_THREAD: kill((int)I(0)); break;
		case C_IS_THREAD_ACTIVE: seti(is_alive((int)I(0)) ? 1 : 0); break;
		case C_GET_ID_OF_THIS_THREAD: seti(t->tid); break;
		case C_GET_THIS_SCRIPT_NAME: seti(string_ptr(from_std(t->prog->name))); break;
		case C_GET_HASH_OF_THIS_SCRIPT_NAME: seti(wrap32(joaat(t->prog->name))); break;
		case C_GET_NUMBER_OF_THREADS_RUNNING_THE_SCRIPT_WITH_THIS_HASH: {
			uint32_t h = (uint32_t)I(0);
			int64_t n = 0;
			for (auto &th : thread_list) {
				if ((th->state == RUNNING || th->state == WAITING) && joaat(th->prog->name) == h) n++;
			}
			seti(n);
			break;
		}
		case C_GET_HASH_KEY: seti(wrap32(joaat(S(0)))); break;
		case C_ARE_STRINGS_EQUAL: seti(S(0) == S(1) ? 1 : 0); break;
		case C_COMPARE_STRINGS: {
			std::string x = S(0), y = S(1);
			if (I(2) == 0) {
				x = lower(x);
				y = lower(y);
			}
			int64_t n = I(3);
			if (n > 0) {
				x = x.substr(0, (size_t)n);
				y = y.substr(0, (size_t)n);
			}
			seti(x == y ? 0 : (x > y ? 1 : -1));
			break;
		}
		case C_IS_STRING_NULL: seti(a[0] == 0 ? 1 : 0); break;
		case C_IS_STRING_NULL_OR_EMPTY: seti(a[0] == 0 || S(0).empty() ? 1 : 0); break;
		case C_GET_LENGTH_OF_LITERAL_STRING: seti((int64_t)from_std(S(0)).length()); break;
		case C_GET_LENGTH_OF_LITERAL_STRING_IN_BYTES: seti((int64_t)S(0).size()); break;
		case C_STRING_TO_INT: {
			std::string s = S(0);
			size_t k = (!s.empty() && (s[0] == '-' || s[0] == '+')) ? 1 : 0;
			bool ok = s.size() > k;
			for (size_t j = k; j < s.size(); j++) ok = ok && s[j] >= '0' && s[j] <= '9';
			if (!ok) {
				seti(0);
				break;
			}
			store(t, a[1], from_int(wrap32((int64_t)std::strtoll(s.c_str(), nullptr, 10))));
			seti(1);
			break;
		}
		case C_SET_BIT: store(t, a[0], from_int(wrap32(ival(load(t, a[0])) | (int64_t)(1ULL << (I(1) & 31))))); break;
		case C_CLEAR_BIT: store(t, a[0], from_int(wrap32(ival(load(t, a[0])) & ~(int64_t)(1ULL << (I(1) & 31))))); break;
		case C_IS_BIT_SET: seti((I(0) >> (I(1) & 31)) & 1); break;
		case C_SET_BITS_IN_RANGE: {
			int64_t lo = I(1), hi = I(2);
			int64_t mask = (int64_t)(((1ULL << (uint64_t)(hi - lo + 1)) - 1) << lo);
			int64_t cur = ival(load(t, a[0]));
			store(t, a[0], from_int(wrap32((cur & ~mask) | ((I(3) << lo) & mask))));
			break;
		}
		case C_GET_BITS_IN_RANGE: {
			int64_t lo = I(1), hi = I(2);
			seti(wrap32((I(0) >> lo) & (int64_t)((1ULL << (uint64_t)(hi - lo + 1)) - 1)));
			break;
		}
		case C_GET_DISTANCE_BETWEEN_COORDS: {
			float z0 = F(2), z1 = F(5);
			if (I(6) == 0) z0 = z1 = 0.0f;
			setf(vlen(F(3) - F(0), F(4) - F(1), z1 - z0));
			break;
		}
		case C_DOES_ENTITY_EXIST: seti(entities.count(I(0)) ? 1 : 0); break;
		// a script entity is alive while it exists (no damage model yet), as natives_world.gd
		// kind | ENTITY_DEAD (16): the host's health record says dead / injured (ScriptCombat); the entity still exists
		case C_IS_ENTITY_DEAD: case C_IS_PED_INJURED: case C_IS_PED_DEAD_OR_DYING: { auto it = entities.find(I(0)); seti(it == entities.end() || (it->second & 16) ? 1 : 0); break; }
		case C_IS_ENTITY_A_PED: { auto it = entities.find(I(0)); seti(it != entities.end() && (it->second & 15) == 1 ? 1 : 0); break; }
		case C_IS_ENTITY_A_VEHICLE: { auto it = entities.find(I(0)); seti(it != entities.end() && (it->second & 15) == 2 ? 1 : 0); break; }
		case C_GET_HEADING_FROM_VECTOR_2D: setf(fposmod(rad2deg(UtilityFunctions::atan2(-(double)F(0), (double)F(1))), 360.0)); break;
		default: return false;
	}
	(void)argc;
	(void)retc;
	return true;
}

// -- interpreter --------------------------------------------------------------------------
void YscVmNative::run(Thread *t) {
	Program *prog = t->prog;
	const uint8_t *code = prog->code.data();
	const uint32_t size = (uint32_t)prog->code.size();
	auto &st = t->stack;
	auto &statics = t->statics;
	const uint64_t stack_base = (STACK | (uint64_t)t->tid) << 32;
	const uint64_t static_base = (STATICS | (uint64_t)t->tid) << 32;
	uint32_t pc = t->pc;
	int64_t budget = slice_budget;
	int64_t count = 0;

#define POP() (st.back()); st.pop_back()
#define NEED(n) if (st.size() < (size_t)(n)) { t->pc = pc; fail(t, "stack underflow"); break; }
#define U8(o) (code[pc + (o)])
#define U16(o) ((uint32_t)code[pc + (o)] | ((uint32_t)code[pc + (o) + 1] << 8))
#define S16(o) ((int32_t)(int16_t)U16(o))
#define U24(o) ((uint32_t)code[pc + (o)] | ((uint32_t)code[pc + (o) + 1] << 8) | ((uint32_t)code[pc + (o) + 2] << 16))

	const bool tracing = !trace_std.empty() && t->prog->name == trace_std;
	while (t->state == RUNNING) {
		if (--budget < 0) break;  // resume next frame
		if (tracing && trace.size() < trace_limit) trace.push_back((int64_t)pc);
		if (pc >= size) {
			// falling off the end returns from the root
			t->state = KILLED;
			break;
		}
		count++;
		const uint8_t op = code[pc];
		switch (op) {
			case NOP: pc += 1; break;
			case IADD: case ISUB: case IMUL: case IAND: case IOR: case IXOR: {
				NEED(2);
				uint64_t y = POP();
				uint64_t x = POP();
				int kind = op == IADD ? 0 : op == ISUB ? 1 : op == IMUL ? 2 : op == IAND ? 3 : op == IOR ? 4 : 5;
				st.push_back(from_int(iarith(x, y, kind)));
				pc += 1;
				break;
			}
			case IDIV: case IMOD: {
				NEED(2);
				int64_t y = ival(st.back()); st.pop_back();
				int64_t x = ival(st.back()); st.pop_back();
				int64_t r = 0;
				if (y != 0) {
					int64_t ax = x < 0 ? -x : x, ay = y < 0 ? -y : y;
					if (op == IDIV) {
						int64_t q = ax / ay;
						r = ((x >= 0) == (y >= 0)) ? q : -q;
					} else {
						int64_t m = ax % ay;
						r = x >= 0 ? m : -m;
					}
				}
				st.push_back(from_int(wrap32(r)));
				pc += 1;
				break;
			}
			case INOT: { NEED(1); uint64_t v = POP(); st.push_back(ival(v) == 0 ? 1 : 0); pc += 1; break; }
			case INEG: { NEED(1); uint64_t v = POP(); st.push_back(from_int(wrap32(-ival(v)))); pc += 1; break; }
			case IEQ: case INE: case IGT: case IGE: case ILT: case ILE: {
				NEED(2);
				int64_t y = ival(st.back()); st.pop_back();
				int64_t x = ival(st.back()); st.pop_back();
				bool r = op == IEQ ? x == y : op == INE ? x != y : op == IGT ? x > y : op == IGE ? x >= y : op == ILT ? x < y : x <= y;
				st.push_back(r ? 1 : 0);
				pc += 1;
				break;
			}
			case FADD: case FSUB: case FMUL: case FDIV: case FMOD: {
				NEED(2);
				float y = fval(st.back()); st.pop_back();
				float x = fval(st.back()); st.pop_back();
				float r;
				if (op == FADD) r = x + y;
				else if (op == FSUB) r = x - y;
				else if (op == FMUL) r = x * y;
				else if (op == FDIV) r = y == 0.0f ? (x != 0.0f ? std::copysign(INFINITY, x) : NAN) : x / y;
				else r = y != 0.0f ? std::fmod(x, y) : 0.0f;
				st.push_back(from_float(r));
				pc += 1;
				break;
			}
			case FNEG: { NEED(1); float x = fval(st.back()); st.back() = from_float(-x); pc += 1; break; }
			case FEQ: case FNE: case FGT: case FGE: case FLT: case FLE: {
				NEED(2);
				float y = fval(st.back()); st.pop_back();
				float x = fval(st.back()); st.pop_back();
				bool r = op == FEQ ? x == y : op == FNE ? x != y : op == FGT ? x > y : op == FGE ? x >= y : op == FLT ? x < y : x <= y;
				st.push_back(r ? 1 : 0);
				pc += 1;
				break;
			}
			case VADD: case VSUB: case VMUL: case VDIV: {
				NEED(6);
				size_t n = st.size();
				float y[3], x[3], r[3];
				for (int k = 0; k < 3; k++) {
					y[k] = fval(st[n - 3 + (size_t)k]);
					x[k] = fval(st[n - 6 + (size_t)k]);
				}
				for (int k = 0; k < 3; k++) {
					if (op == VADD) r[k] = x[k] + y[k];
					else if (op == VSUB) r[k] = x[k] - y[k];
					else if (op == VMUL) r[k] = x[k] * y[k];
					else r[k] = y[k] != 0.0f ? x[k] / y[k] : 0.0f;
				}
				st.resize(n - 3);
				for (int k = 0; k < 3; k++) st[n - 6 + (size_t)k] = from_float(r[k]);
				pc += 1;
				break;
			}
			case VNEG: {
				NEED(3);
				size_t n = st.size();
				for (size_t k = n - 3; k < n; k++) st[k] = from_float(-fval(st[k]));
				pc += 1;
				break;
			}
			case I2F: { NEED(1); st.back() = from_float((float)ival(st.back())); pc += 1; break; }
			case F2I: { NEED(1); st.back() = from_int(f2i(fval(st.back()))); pc += 1; break; }
			case F2V: { NEED(1); uint64_t v = st.back(); st.push_back(v); st.push_back(v); pc += 1; break; }
			case PUSH_CONST_U8: st.push_back(U8(1)); pc += 2; break;
			case PUSH_CONST_U8_U8: st.push_back(U8(1)); st.push_back(U8(2)); pc += 3; break;
			case PUSH_CONST_U8_U8_U8: st.push_back(U8(1)); st.push_back(U8(2)); st.push_back(U8(3)); pc += 4; break;
			case PUSH_CONST_U32: {
				uint32_t v;
				std::memcpy(&v, code + pc + 1, 4);
				st.push_back(from_int(wrap32((int64_t)v)));
				pc += 5;
				break;
			}
			case PUSH_CONST_F: {
				uint32_t v;
				std::memcpy(&v, code + pc + 1, 4);
				st.push_back((uint64_t)v);
				pc += 5;
				break;
			}
			case DUP: { NEED(1); uint64_t v = st.back(); st.push_back(v); pc += 1; break; }
			case DROP: { NEED(1); st.pop_back(); pc += 1; break; }
			case NATIVE: {
				int b = U8(1);
				int idx = (U8(2) << 8) | U8(3);
				pc += 4;
				t->pc = pc;
				t->insns += count;
				count = 0;
				call_native(t, b >> 2, b & 3, idx);
				if (t->state != RUNNING) {
					t->pc = pc;
					return;
				}
				break;
			}
			case ENTER: {
				uint32_t argc = U8(1);
				uint32_t frame_size = U16(2);
				uint32_t nlen = U8(4);
				st.push_back(t->fp);
				if (st.size() < argc + 2) { t->pc = pc; fail(t, "ENTER: stack underflow"); break; }
				t->fp = (uint32_t)(st.size() - argc - 2);
				if (st.size() < (size_t)t->fp + frame_size) st.resize((size_t)t->fp + frame_size, 0);
				pc += 5 + nlen;
				break;
			}
			case LEAVE: {
				uint32_t argc = U8(1), retc = U8(2);
				uint32_t fp = t->fp;
				if (st.size() < (size_t)fp + argc + 2 + retc) { t->pc = pc; fail(t, "LEAVE: stack underflow"); break; }
				uint64_t rets[256];  // retc is a u8: structs are returned by value
				uint32_t rc = retc;
				for (uint32_t k = 0; k < rc; k++) rets[k] = st[st.size() - retc + k];
				uint64_t ret = st[fp + argc];
				uint64_t old_fp = st[fp + argc + 1];
				st.resize(fp);
				for (uint32_t k = 0; k < rc; k++) st.push_back(rets[k]);
				t->fp = (uint32_t)old_fp;
				if (ret == RET_ROOT) {
					t->state = KILLED;
					t->pc = pc;
					t->insns += count;
					return;
				}
				pc = (uint32_t)ret;
				break;
			}
			case LOAD: { NEED(1); uint64_t p = POP(); st.push_back(load(t, p)); pc += 1; break; }
			case STORE: { NEED(2); uint64_t p = POP(); uint64_t v = POP(); store(t, p, v, pc); pc += 1; break; }
			case STORE_REV: { NEED(2); uint64_t v = POP(); store(t, st.back(), v, pc); pc += 1; break; }
			case LOAD_N: case STORE_N: {
				NEED(2);
				uint64_t p = POP();
				int64_t n = ival(st.back()); st.pop_back();
				MemRef mem;
				size_t i;
				if (n < 0 || !resolve(t, p, mem, i) || i + (size_t)n > mem.size()) { t->pc = pc; fail(t, "LOAD_N/STORE_N out of range"); break; }
				if (op == LOAD_N) {
					// (the view is raw: room first, so a load from this thread's own stack is not moved under it)
					st.reserve(st.size() + (size_t)n);
					resolve(t, p, mem, i);
					for (int64_t k = 0; k < n; k++) st.push_back(mem[i + (size_t)k]);
				} else {
					if (st.size() < (size_t)n) { t->pc = pc; fail(t, "STORE_N: stack underflow"); break; }
					size_t from = st.size() - (size_t)n;
					for (int64_t k = 0; k < n; k++) {
						if (watching && mem.globals && mem[i + (size_t)k] != st[from + (size_t)k] && watched(i + (size_t)k))
							watch_hit(t, i + (size_t)k, mem[i + (size_t)k], st[from + (size_t)k], pc);
						mem[i + (size_t)k] = st[from + (size_t)k];
					}
					st.resize(from);
				}
				pc += 1;
				break;
			}
			case ARRAY_U8: case ARRAY_U8_LOAD: case ARRAY_U8_STORE:
			case ARRAY_U16: case ARRAY_U16_LOAD: case ARRAY_U16_STORE: {
				NEED(2);
				bool wide = op >= ARRAY_U16;
				uint64_t esize = wide ? U16(1) : U8(1);
				uint64_t p = POP();
				int64_t i = ival(st.back()); st.pop_back();
				int64_t n = ival(load(t, p));
				if (t->state != RUNNING) break;
				if (i < 0 || i >= n) {
					t->pc = pc;
					fail(t, "array index " + std::to_string(i) + " out of range " + std::to_string(n));
					break;
				}
				uint64_t ep = p + 8 + (uint64_t)i * esize * 8;
				int kind = (op - (wide ? ARRAY_U16 : ARRAY_U8));
				if (kind == 0) st.push_back(ep);
				else if (kind == 1) st.push_back(load(t, ep));
				else { NEED(1); uint64_t v = POP(); store(t, ep, v, pc); }
				pc += wide ? 3 : 2;
				break;
			}
			case LOCAL_U8: case LOCAL_U16: {
				uint32_t n = op == LOCAL_U8 ? U8(1) : U16(1);
				st.push_back(stack_base | ((uint64_t)(t->fp + n) * 8));
				pc += op == LOCAL_U8 ? 2 : 3;
				break;
			}
			case LOCAL_U8_LOAD: case LOCAL_U16_LOAD: {
				uint32_t n = op == LOCAL_U8_LOAD ? U8(1) : U16(1);
				size_t at = (size_t)t->fp + n;
				if (at >= st.size()) { t->pc = pc; fail(t, "local out of frame"); break; }
				st.push_back(st[at]);
				pc += op == LOCAL_U8_LOAD ? 2 : 3;
				break;
			}
			case LOCAL_U8_STORE: case LOCAL_U16_STORE: {
				NEED(1);
				uint32_t n = op == LOCAL_U8_STORE ? U8(1) : U16(1);
				uint64_t v = POP();
				size_t at = (size_t)t->fp + n;
				if (at >= st.size()) { t->pc = pc; fail(t, "local out of frame"); break; }
				st[at] = v;
				pc += op == LOCAL_U8_STORE ? 2 : 3;
				break;
			}
			case STATIC_U8: case STATIC_U16: case STATIC_U24: {
				uint32_t n = op == STATIC_U8 ? U8(1) : op == STATIC_U16 ? U16(1) : U24(1);
				st.push_back(static_base | ((uint64_t)n * 8));
				pc += op == STATIC_U8 ? 2 : op == STATIC_U16 ? 3 : 4;
				break;
			}
			case STATIC_U8_LOAD: case STATIC_U16_LOAD: case STATIC_U24_LOAD: {
				uint32_t n = op == STATIC_U8_LOAD ? U8(1) : op == STATIC_U16_LOAD ? U16(1) : U24(1);
				if (n >= statics.size()) { t->pc = pc; fail(t, "static out of range"); break; }
				st.push_back(statics[n]);
				pc += op == STATIC_U8_LOAD ? 2 : op == STATIC_U16_LOAD ? 3 : 4;
				break;
			}
			case STATIC_U8_STORE: case STATIC_U16_STORE: case STATIC_U24_STORE: {
				NEED(1);
				uint32_t n = op == STATIC_U8_STORE ? U8(1) : op == STATIC_U16_STORE ? U16(1) : U24(1);
				if (n >= statics.size()) { t->pc = pc; fail(t, "static out of range"); break; }
				statics[n] = POP();
				pc += op == STATIC_U8_STORE ? 2 : op == STATIC_U16_STORE ? 3 : 4;
				break;
			}
			case GLOBAL_U16: case GLOBAL_U24: {
				uint32_t n = op == GLOBAL_U16 ? U16(1) : U24(1);
				st.push_back((GLOBALS << 32) | ((uint64_t)n * 8));
				pc += op == GLOBAL_U16 ? 3 : 4;
				break;
			}
			case GLOBAL_U16_LOAD: case GLOBAL_U24_LOAD: {
				uint32_t n = op == GLOBAL_U16_LOAD ? U16(1) : U24(1);
				if (n >= globals.size()) globals.resize((size_t)n + 1, 0);
				st.push_back(globals[n]);
				pc += op == GLOBAL_U16_LOAD ? 3 : 4;
				break;
			}
			case GLOBAL_U16_STORE: case GLOBAL_U24_STORE: {
				NEED(1);
				uint32_t n = op == GLOBAL_U16_STORE ? U16(1) : U24(1);
				if (n >= globals.size()) globals.resize((size_t)n + 1, 0);
				if (watching && globals[n] != st.back() && watched(n)) watch_hit(t, n, globals[n], st.back(), pc);
				globals[n] = POP();
				pc += op == GLOBAL_U16_STORE ? 3 : 4;
				break;
			}
			case IADD_U8: case IMUL_U8: case IADD_S16: case IMUL_S16: {
				NEED(1);
				bool s16 = op == IADD_S16 || op == IMUL_S16;
				int64_t k = s16 ? S16(1) : U8(1);
				bool add = op == IADD_U8 || op == IADD_S16;
				st.back() = from_int(iarith(st.back(), from_int(k), add ? 0 : 2));
				pc += s16 ? 3 : 2;
				break;
			}
			case IOFFSET: {
				NEED(2);
				int64_t off = ival(st.back()); st.pop_back();
				st.back() = st.back() + (uint64_t)(off * 8);
				pc += 1;
				break;
			}
			case IOFFSET_U8: case IOFFSET_U8_LOAD: case IOFFSET_U8_STORE:
			case IOFFSET_S16: case IOFFSET_S16_LOAD: case IOFFSET_S16_STORE: {
				NEED(1);
				bool s16 = op >= IOFFSET_S16;
				int64_t off = s16 ? S16(1) : U8(1);
				uint64_t p = POP();
				uint64_t ep = p + (uint64_t)(off * 8);
				int kind = op - (s16 ? IOFFSET_S16 : IOFFSET_U8);
				if (kind == 0) st.push_back(ep);
				else if (kind == 1) st.push_back(load(t, ep));
				else { NEED(1); uint64_t v = POP(); store(t, ep, v, pc); }
				pc += s16 ? 3 : 2;
				break;
			}
			case PUSH_CONST_S16: st.push_back(from_int(S16(1))); pc += 3; break;
			case J: pc = (uint32_t)((int64_t)pc + 3 + S16(1)); break;
			case JZ: {
				NEED(1);
				uint64_t v = POP();
				pc = ival(v) == 0 ? (uint32_t)((int64_t)pc + 3 + S16(1)) : pc + 3;
				break;
			}
			case IEQ_JZ: case INE_JZ: case IGT_JZ: case IGE_JZ: case ILT_JZ: case ILE_JZ: {
				NEED(2);
				int64_t y = ival(st.back()); st.pop_back();
				int64_t x = ival(st.back()); st.pop_back();
				bool ok = op == IEQ_JZ ? x == y : op == INE_JZ ? x != y : op == IGT_JZ ? x > y : op == IGE_JZ ? x >= y : op == ILT_JZ ? x < y : x <= y;
				pc = ok ? pc + 3 : (uint32_t)((int64_t)pc + 3 + S16(1));
				break;
			}
			case CALL: st.push_back(pc + 4); pc = U24(1); break;
			case PUSH_CONST_U24: st.push_back(U24(1)); pc += 4; break;
			case SWITCH: {
				NEED(1);
				int64_t v = ival(st.back()); st.pop_back();
				uint32_t n = U8(1);
				uint32_t cp = pc + 2;
				uint32_t next = pc + 2 + 6 * n;
				for (uint32_t k = 0; k < n; k++, cp += 6) {
					uint32_t cv;
					std::memcpy(&cv, code + cp, 4);
					if (wrap32((int64_t)cv) == v) {
						int16_t off;
						std::memcpy(&off, code + cp + 4, 2);
						next = (uint32_t)((int64_t)cp + 6 + off);
						break;
					}
				}
				pc = next;
				break;
			}
			case STRING: {
				NEED(1);
				int64_t off = ival(st.back());
				st.back() = ((STRINGS | (uint64_t)t->pid) << 32) | (uint64_t)(uint32_t)off;
				pc += 1;
				break;
			}
			case STRINGHASH: {
				NEED(1);
				uint64_t p = POP();
				std::string s = cstring(t, p);
				st.push_back(s.empty() ? 0 : from_int(wrap32(joaat(s))));
				pc += 1;
				break;
			}
			case TEXT_LABEL_ASSIGN_STRING: case TEXT_LABEL_ASSIGN_INT:
			case TEXT_LABEL_APPEND_STRING: case TEXT_LABEL_APPEND_INT: {
				NEED(2);
				int size_ = U8(1);
				uint64_t dst = POP();
				uint64_t src = POP();
				std::string cur;
				if (op == TEXT_LABEL_APPEND_STRING || op == TEXT_LABEL_APPEND_INT) cur = cstring(t, dst);
				if (op == TEXT_LABEL_ASSIGN_STRING || op == TEXT_LABEL_APPEND_STRING) cur += cstring(t, src);
				else cur += std::to_string(ival(src));
				write_label(t, dst, cur, size_);
				pc += 2;
				break;
			}
			case TEXT_LABEL_COPY: {
				NEED(3);
				uint64_t dst = POP();
				int64_t dst_n = ival(st.back()); st.pop_back();
				int64_t src_n = ival(st.back()); st.pop_back();
				if (src_n < 0 || st.size() < (size_t)src_n) { t->pc = pc; fail(t, "TEXT_LABEL_COPY: stack underflow"); break; }
				size_t from = st.size() - (size_t)src_n;
				std::vector<uint64_t> vals(st.begin() + (long)from, st.end());
				st.resize(from);
				MemRef mem;
				size_t i;
				if (!resolve(t, dst, mem, i)) { t->pc = pc; fail(t, "TEXT_LABEL_COPY target"); break; }
				int64_t n = std::min(dst_n, src_n);
				for (int64_t k = 0; k < n && i + (size_t)k < mem.size(); k++) mem[i + (size_t)k] = vals[(size_t)k];
				if (n == dst_n && n > 0 && i + (size_t)n - 1 < mem.size()) mem[i + (size_t)n - 1] &= 0x00FFFFFFFFFFFFFFULL;
				pc += 1;
				break;
			}
			case CATCH: t->catches.push_back({pc + 1, st.size(), t->fp}); st.push_back(RET_ROOT); pc += 1; break;
			case THROW: {
				NEED(1);
				uint64_t v = POP();
				if (t->catches.empty()) { t->pc = pc; fail(t, "THROW without CATCH"); break; }
				Catch c = t->catches.back();
				t->catches.pop_back();
				st.resize(c.depth);
				t->fp = c.fp;
				st.push_back(v);
				pc = c.pc;
				break;
			}
			case CALLINDIRECT: {
				NEED(1);
				uint64_t target = POP();
				st.push_back(pc + 1);
				pc = (uint32_t)ival(target);
				break;
			}
			case PUSH_CONST_M1: st.push_back(RET_ROOT); pc += 1; break;
			case PUSH_CONST_0: case PUSH_CONST_1: case PUSH_CONST_2: case PUSH_CONST_3:
			case PUSH_CONST_4: case PUSH_CONST_5: case PUSH_CONST_6: case PUSH_CONST_7:
				st.push_back((uint64_t)(op - PUSH_CONST_0));
				pc += 1;
				break;
			case PUSH_CONST_FM1: st.push_back(from_float(-1.0f)); pc += 1; break;
			case PUSH_CONST_F0: case PUSH_CONST_F1: case PUSH_CONST_F2: case PUSH_CONST_F3:
			case PUSH_CONST_F4: case PUSH_CONST_F5: case PUSH_CONST_F6: case PUSH_CONST_F7:
				st.push_back(from_float((float)(op - PUSH_CONST_F0)));
				pc += 1;
				break;
			case IS_BIT_SET: {
				NEED(2);
				int64_t bit = ival(st.back()); st.pop_back();
				int64_t v = ival(st.back()); st.pop_back();
				st.push_back((uint64_t)((v >> (bit & 31)) & 1));
				pc += 1;
				break;
			}
			default:
				t->pc = pc;
				fail(t, "unknown opcode " + std::to_string(op));
				break;
		}
	}
	t->insns += count;
	if (t->state == RUNNING) t->pc = pc;
#undef POP
#undef NEED
#undef U8
#undef U16
#undef S16
#undef U24
}

#include "ysc_vm_fast.inc"

// ---------------------------------------------------------------------------------
void YscVmNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_script_dir", "path"), &YscVmNative::set_script_dir);
	ClassDB::bind_method(D_METHOD("get_script_dir"), &YscVmNative::get_script_dir);
	ClassDB::bind_method(D_METHOD("set_script_names", "names"), &YscVmNative::set_script_names);
	ClassDB::bind_method(D_METHOD("register", "name", "fn"), &YscVmNative::register_native);
	ClassDB::bind_method(D_METHOD("register_const", "name", "value"), &YscVmNative::register_const);
	ClassDB::bind_method(D_METHOD("register_alias", "hash_key", "name"), &YscVmNative::register_alias);
	ClassDB::bind_method(D_METHOD("set_entity", "handle", "kind"), &YscVmNative::set_entity);
	ClassDB::bind_method(D_METHOD("clear_entities"), &YscVmNative::clear_entities);
	ClassDB::bind_method(D_METHOD("is_native_vm"), &YscVmNative::is_native_vm);
	ClassDB::bind_method(D_METHOD("add_program_bytes", "qsc"), &YscVmNative::add_program_bytes);
	ClassDB::bind_method(D_METHOD("load_program", "name"), &YscVmNative::load_program);
	ClassDB::bind_method(D_METHOD("has_program", "name"), &YscVmNative::has_program);
	ClassDB::bind_method(D_METHOD("start_thread", "name", "args"), &YscVmNative::start_thread, DEFVAL(Array()));
	ClassDB::bind_method(D_METHOD("kill", "tid"), &YscVmNative::kill);
	ClassDB::bind_method(D_METHOD("is_alive", "tid"), &YscVmNative::is_alive);
	ClassDB::bind_method(D_METHOD("thread_ids"), &YscVmNative::thread_ids);
	ClassDB::bind_method(D_METHOD("thread_name", "tid"), &YscVmNative::thread_name);
	ClassDB::bind_method(D_METHOD("thread_state", "tid"), &YscVmNative::thread_state);
	ClassDB::bind_method(D_METHOD("thread_error", "tid"), &YscVmNative::thread_error);
	ClassDB::bind_method(D_METHOD("thread_insns", "tid"), &YscVmNative::thread_insns);
	ClassDB::bind_method(D_METHOD("thread_pc", "tid"), &YscVmNative::thread_pc);
	ClassDB::bind_method(D_METHOD("thread_statics", "tid"), &YscVmNative::thread_statics);
	ClassDB::bind_method(D_METHOD("thread_callstack", "tid"), &YscVmNative::thread_callstack);
	ClassDB::bind_method(D_METHOD("set_log_only", "names"), &YscVmNative::set_log_only);
	ClassDB::bind_method(D_METHOD("get_log_only"), &YscVmNative::get_log_only);
	ClassDB::bind_method(D_METHOD("global_raw", "index"), &YscVmNative::global_raw);
	ClassDB::bind_method(D_METHOD("global_count"), &YscVmNative::global_count);
	ClassDB::bind_method(D_METHOD("globals_range", "from", "count"), &YscVmNative::globals_range);
	ClassDB::bind_method(D_METHOD("set_global_watch", "ranges"), &YscVmNative::set_global_watch);
	ClassDB::bind_method(D_METHOD("take_global_watch"), &YscVmNative::take_global_watch);
	ClassDB::bind_method(D_METHOD("take_profile"), &YscVmNative::take_profile);
	ClassDB::bind_method(D_METHOD("get_fast_run"), &YscVmNative::get_fast_run);
	ClassDB::bind_method(D_METHOD("set_fast_run", "v"), &YscVmNative::set_fast_run);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "fast_run"), "set_fast_run", "get_fast_run");
	ClassDB::bind_method(D_METHOD("get_profile"), &YscVmNative::get_profile);
	ClassDB::bind_method(D_METHOD("set_profile", "v"), &YscVmNative::set_profile);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "profile"), "set_profile", "get_profile");
	ClassDB::bind_method(D_METHOD("tick"), &YscVmNative::tick);
	ClassDB::bind_method(D_METHOD("as_int", "v"), &YscVmNative::as_int);
	ClassDB::bind_method(D_METHOD("as_float", "v"), &YscVmNative::as_float);
	ClassDB::bind_method(D_METHOD("f32", "x"), &YscVmNative::f32);
	ClassDB::bind_method(D_METHOD("read_string", "t", "ptr"), &YscVmNative::read_string);
	ClassDB::bind_method(D_METHOD("is_null_string", "ptr"), &YscVmNative::is_null_string);
	ClassDB::bind_method(D_METHOD("load_ptr", "t", "ptr"), &YscVmNative::load_ptr);
	ClassDB::bind_method(D_METHOD("store_ptr", "t", "ptr", "v"), &YscVmNative::store_ptr);
	ClassDB::bind_method(D_METHOD("read_slots", "t", "ptr", "count"), &YscVmNative::read_slots);
	ClassDB::bind_method(D_METHOD("string_ptr", "text"), &YscVmNative::string_ptr);
	ClassDB::bind_method(D_METHOD("wait", "t", "ms"), &YscVmNative::wait);
	ClassDB::bind_method(D_METHOD("terminate", "t"), &YscVmNative::terminate);
	ClassDB::bind_method(D_METHOD("get_native_log"), &YscVmNative::get_native_log);
	ClassDB::bind_method(D_METHOD("clear_native_log"), &YscVmNative::clear_native_log);
	ClassDB::bind_method(D_METHOD("get_unknown_counts"), &YscVmNative::get_unknown_counts);
	ClassDB::bind_method(D_METHOD("get_script_call_counts"), &YscVmNative::get_script_call_counts);
	ClassDB::bind_method(D_METHOD("mem_stats"), &YscVmNative::mem_stats);
	ClassDB::bind_method(D_METHOD("get_frame"), &YscVmNative::get_frame);
	ClassDB::bind_method(D_METHOD("set_frame", "v"), &YscVmNative::set_frame);
	ClassDB::bind_method(D_METHOD("get_time_ms"), &YscVmNative::get_time_ms);
	ClassDB::bind_method(D_METHOD("set_time_ms", "v"), &YscVmNative::set_time_ms);
	ClassDB::bind_method(D_METHOD("get_frame_ms"), &YscVmNative::get_frame_ms);
	ClassDB::bind_method(D_METHOD("set_frame_ms", "v"), &YscVmNative::set_frame_ms);
	ClassDB::bind_method(D_METHOD("get_slice_budget"), &YscVmNative::get_slice_budget);
	ClassDB::bind_method(D_METHOD("set_slice_budget", "v"), &YscVmNative::set_slice_budget);
	ClassDB::bind_method(D_METHOD("get_log_natives"), &YscVmNative::get_log_natives);
	ClassDB::bind_method(D_METHOD("set_log_natives", "v"), &YscVmNative::set_log_natives);
	ADD_PROPERTY(PropertyInfo(Variant::STRING, "script_dir"), "set_script_dir", "get_script_dir");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "frame"), "set_frame", "get_frame");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "time_ms"), "set_time_ms", "get_time_ms");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "frame_ms"), "set_frame_ms", "get_frame_ms");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "slice_budget"), "set_slice_budget", "get_slice_budget");
	ClassDB::bind_method(D_METHOD("get_keep_killed"), &YscVmNative::get_keep_killed);
	ClassDB::bind_method(D_METHOD("set_keep_killed", "v"), &YscVmNative::set_keep_killed);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "log_natives"), "set_log_natives", "get_log_natives");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "keep_killed"), "set_keep_killed", "get_keep_killed");
	ClassDB::bind_method(D_METHOD("set_trace_name", "name"), &YscVmNative::set_trace_name);
	ClassDB::bind_method(D_METHOD("get_trace_name"), &YscVmNative::get_trace_name);
	ClassDB::bind_method(D_METHOD("get_trace"), &YscVmNative::get_trace);
	ClassDB::bind_method(D_METHOD("clear_trace"), &YscVmNative::clear_trace);
	ADD_PROPERTY(PropertyInfo(Variant::STRING, "trace_name"), "set_trace_name", "get_trace_name");
	BIND_CONSTANT(RUNNING);
	BIND_CONSTANT(WAITING);
	BIND_CONSTANT(KILLED);
	BIND_CONSTANT(ERRORED);
}
