// Script VM (GDExtension): runs YSC programs from QSC containers.
// Semantics are those of the reference VMs (converter/gta5/ysc_vm.py and
// scripts/script_vm/ysc_vm.gd); tests/test_script_vm.gd checks equivalence.
//
// Value model: every slot is 64 raw bits. Integer opcodes use the low 32 bits
// as signed (results are stored sign-extended), float opcodes the low 32 bits
// as float32 (stored zero-extended). That is the reference model's
// bit-for-bit reinterpretation without a type tag. Pointers are
// (space << 32) | byte offset, with the same spaces as the reference:
// GLOBALS 1, STATICS | tid, STACK | tid, STRINGS | program id.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/string.hpp>

#include <algorithm>
#include <cstdint>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace ysc {

enum ThreadState { RUNNING = 0, WAITING = 1, KILLED = 2, ERRORED = 3 };

enum NativeKind : uint8_t { NK_UNRESOLVED, NK_CORE, NK_CONST, NK_SCRIPT, NK_UNKNOWN };

struct NativeSlot {
	NativeKind kind = NK_UNRESOLVED;
	int core = -1;
	godot::Variant value;  // NK_CONST
	godot::Callable fn;    // NK_SCRIPT
	uint32_t generation = 0;
	// VM perf round (11-09): this slot's row in script_call_counts / unknown_counts (map values never move), found once
	int64_t *script_count = nullptr;
	int64_t *unknown_count = nullptr;
};

struct Program {
	std::string name;
	uint32_t arg_count = 0;
	std::vector<uint64_t> statics;
	uint32_t global_block = 0;
	std::vector<uint64_t> globals;
	std::vector<uint64_t> native_hashes;
	std::vector<std::string> native_names;
	std::vector<std::string> native_short;
	std::vector<uint8_t> strings;
	std::vector<uint8_t> code;
	std::vector<NativeSlot> natives;
};

struct Catch {
	uint32_t pc;
	size_t depth;
	uint32_t fp;
};

// VM perf round (11-09): a thread's stack. The std::vector interface the VM used (size, push_back, resize with a fill
// value, ...) over a buffer whose length is the capacity, so the fast interpreter (run_fast) can work on a raw pointer
// and a count and write the count back; the logical size is what pointer bounds and the natives see, as before.
struct VStack {
	std::vector<uint64_t> buf;
	size_t n = 0;
	size_t size() const { return n; }
	size_t capacity() const { return buf.size(); }
	bool empty() const { return n == 0; }
	uint64_t *data() { return buf.data(); }
	const uint64_t *data() const { return buf.data(); }
	uint64_t *begin() { return buf.data(); }
	uint64_t *end() { return buf.data() + n; }
	uint64_t &operator[](size_t i) { return buf[i]; }
	const uint64_t &operator[](size_t i) const { return buf[i]; }
	uint64_t &back() { return buf[n - 1]; }
	void pop_back() { n--; }
	void grow(size_t m) { buf.resize(std::max(m, buf.size() * 2 + 16)); }
	void reserve(size_t m) { if (m > buf.size()) buf.resize(m); }
	void push_back(uint64_t v) {
		if (n == buf.size()) grow(n + 1);
		buf[n++] = v;
	}
	void resize(size_t m, uint64_t fill = 0) {
		if (m > buf.size()) grow(m);
		for (size_t k = n; k < m; k++) buf[k] = fill;
		n = m;
	}
};

// a resolved pointer's memory (globals, a thread's statics or stack): its words and their count
struct MemRef {
	uint64_t *p = nullptr;
	size_t n = 0;
	bool globals = false;
	size_t size() const { return n; }
	uint64_t &operator[](size_t i) const { return p[i]; }
};

struct Thread {
	int tid = 0;
	int pid = 0;
	Program *prog = nullptr;
	std::vector<uint64_t> statics;
	VStack stack;
	uint32_t pc = 0;
	uint32_t fp = 0;
	int state = RUNNING;
	int64_t wake_at = 0;
	int64_t timer_a = 0;
	int64_t timer_b = 0;
	int64_t insns = 0;
	std::string error;
	std::vector<Catch> catches;
};

}  // namespace ysc

class YscVmNative : public godot::RefCounted {
	GDCLASS(YscVmNative, godot::RefCounted)

public:
	YscVmNative();
	~YscVmNative() override;

	// -- configuration
	void set_script_dir(const godot::String &p);
	godot::String get_script_dir() const { return script_dir; }
	void set_script_names(const godot::PackedStringArray &names);
	void register_native(const godot::String &name, const godot::Callable &fn);
	void register_const(const godot::String &name, const godot::Variant &value);
	void register_alias(const godot::String &hash_key, const godot::String &name);
	// entity table kept in sync by ScriptHost: kind 0 = gone, 1 ped, 2 vehicle, 3 object.
	// The existence queries (DOES_ENTITY_EXIST, IS_PED_INJURED, ...) then run in C++.
	void set_entity(int64_t handle, int kind);
	void clear_entities() { entities.clear(); }
	bool is_native_vm() const { return true; }

	// -- programs and threads
	int add_program_bytes(const godot::PackedByteArray &qsc);
	int load_program(const godot::String &name);
	bool has_program(const godot::String &name) const;
	int start_thread(const godot::String &name, const godot::Array &args);
	void kill(int tid);
	bool is_alive(int tid) const;
	godot::PackedInt64Array thread_ids() const;
	godot::String thread_name(int tid) const;
	int thread_state(int tid) const;
	godot::String thread_error(int tid) const;
	int64_t thread_insns(int tid) const;
	int64_t thread_pc(int tid) const;
	godot::PackedInt64Array thread_statics(int tid) const;
	godot::PackedInt64Array thread_callstack(int tid) const;  // debugging: pc, then return addresses
	int64_t global_raw(int64_t index) const;
	int64_t global_count() const { return (int64_t)globals.size(); }
	godot::PackedInt64Array globals_range(int64_t from, int64_t count) const;
	void tick();

	// -- the API the natives (natives_*.gd) use; `t` is a thread id here
	int64_t as_int(const godot::Variant &v) const;
	double as_float(const godot::Variant &v) const;
	double f32(double x) const { return (double)(float)x; }
	godot::String read_string(int t, const godot::Variant &ptr);
	bool is_null_string(const godot::Variant &ptr) const;
	godot::Variant load_ptr(int t, const godot::Variant &ptr);
	void store_ptr(int t, const godot::Variant &ptr, const godot::Variant &v);
	godot::Array read_slots(int t, const godot::Variant &ptr, int count);
	int64_t string_ptr(const godot::String &text);
	void wait(int t, int ms);
	void terminate(int t);

	// -- diagnostics
	godot::Array get_native_log() const { return native_log; }
	void clear_native_log() { native_log = godot::Array(); }  // callers may still hold the old array
	godot::Dictionary get_unknown_counts() const;
	godot::Dictionary get_script_call_counts() const;
	// memory round 2 (10-31): what the VM holds in its own (malloc, untracked by Godot) containers, in bytes and counts
	godot::Dictionary mem_stats() const;
	// debugging: log every write that changes a global in the watched ranges ([from, to) pairs); take_global_watch()
	// returns and clears [frame, script, pc, callstack, index, old, new] rows (old / new: the slots' low 32 bits, signed)
	void set_global_watch(const godot::PackedInt64Array &ranges);
	godot::Array take_global_watch();
	// VM perf round (11-09): QC_VM_PROFILE: per script the time in run() and in the GDScript natives it called, its
	// instructions; per native its calls and time. take_profile() returns {frames, scripts: {name: [run_us, native_us,
	// insns, native_calls, runs]}, natives: {name: [calls, us]}} since the last take and clears them.
	bool profile = false;
	bool get_fast_run() const { return fast_run; }
	void set_fast_run(bool v) { fast_run = v; }
	bool get_profile() const { return profile; }
	void set_profile(bool v) { profile = v; }
	godot::Dictionary take_profile();

	// properties
	int64_t frame = 0;
	int64_t time_ms = 0;
	int64_t frame_ms = 33;
	int64_t slice_budget = 2000000;
	bool log_natives = false;
	bool keep_killed = false;  // tests: keep ended threads inspectable
	godot::PackedStringArray log_only;  // debugging: log natives of these scripts only (lower-case); empty = all
	void set_log_only(const godot::PackedStringArray &names) { log_only = names; }
	godot::PackedStringArray get_log_only() const { return log_only; }
	godot::String trace_name;  // debugging: record byte pcs of this script's threads
	godot::PackedInt64Array trace;
	int64_t trace_limit = 2000000;
	void set_trace_name(const godot::String &n) { trace_name = n; trace_std = n.utf8().get_data(); }
	godot::String get_trace_name() const { return trace_name; }
	godot::PackedInt64Array get_trace() const { return trace; }
	void clear_trace() { trace.clear(); }
	std::string trace_std;

	int64_t get_frame() const { return frame; }
	void set_frame(int64_t v) { frame = v; }
	int64_t get_time_ms() const { return time_ms; }
	void set_time_ms(int64_t v) { time_ms = v; }
	int64_t get_frame_ms() const { return frame_ms; }
	void set_frame_ms(int64_t v) { frame_ms = v; }
	int64_t get_slice_budget() const { return slice_budget; }
	void set_slice_budget(int64_t v) { slice_budget = v; }
	bool get_log_natives() const { return log_natives; }
	void set_log_natives(bool v) { log_natives = v; }
	bool get_keep_killed() const { return keep_killed; }
	void set_keep_killed(bool v) { keep_killed = v; }

protected:
	static void _bind_methods();

private:
	godot::String script_dir = "res://gamedata/scripts";
	std::vector<std::unique_ptr<ysc::Program>> programs;  // index = pid (0 unused)
	std::unordered_map<std::string, int> program_ids;
	std::unordered_map<uint32_t, std::string> script_by_hash;
	std::unordered_map<std::string, bool> script_exists;
	std::unordered_map<std::string, int64_t> requested;  // name -> frame
	std::vector<std::unique_ptr<ysc::Thread>> thread_list;  // in start order
	std::unordered_map<int, ysc::Thread *> threads;
	int next_tid = 1;
	std::vector<uint64_t> globals;
	int64_t program_globals_freed = 0;  // memory round 4: the programs' global-block copies let go after the merge
	std::unordered_map<std::string, godot::Callable> script_natives;
	std::unordered_map<std::string, godot::Variant> const_natives;
	std::unordered_map<std::string, std::string> aliases;  // "0x%016X" -> pinned name
	std::unordered_map<int64_t, int> entities;
	uint32_t generation = 1;
	int pool_pid = -1;
	godot::Array native_log;
	std::unordered_map<std::string, int64_t> unknown_counts;
	std::unordered_map<std::string, int64_t> script_call_counts;
	struct ProfRow { int64_t run_ns = 0, native_ns = 0, insns = 0, calls = 0, runs = 0; };
	std::unordered_map<std::string, ProfRow> prof_scripts;
	std::unordered_map<std::string, ProfRow> prof_natives;
	int64_t prof_frames = 0;

	ysc::Thread *thread(int tid) const;
	bool resolve(ysc::Thread *t, uint64_t ptr, ysc::MemRef &mem, size_t &idx);
	uint64_t load(ysc::Thread *t, uint64_t ptr);
	void store(ysc::Thread *t, uint64_t ptr, uint64_t v, uint32_t pc = UINT32_MAX);
	std::vector<int64_t> watch_ranges;
	bool watching = false;
	godot::Array watch_log;
	void watch_hit(ysc::Thread *t, size_t idx, uint64_t old_v, uint64_t new_v, uint32_t pc);
	bool watched(size_t idx) const {
		for (size_t k = 0; k + 1 < watch_ranges.size(); k += 2)
			if ((int64_t)idx >= watch_ranges[k] && (int64_t)idx < watch_ranges[k + 1]) return true;
		return false;
	}
	std::string cstring(ysc::Thread *t, uint64_t ptr, bool *is_null = nullptr);
	void write_label(ysc::Thread *t, uint64_t ptr, const std::string &text, int size);
	void fail(ysc::Thread *t, const std::string &msg);
	void run(ysc::Thread *t);
	// VM perf round (11-09): the same semantics on a raw stack pointer, threaded dispatch where the compiler has it;
	// QC_OLD_VM_RUN=1 (fast_run = false) runs run() as before
	template <bool TRACE> void run_fast(ysc::Thread *t);
	bool fast_run = true;
	void exec(ysc::Thread *t) {
		if (!fast_run) run(t);
		else if (trace_std.empty()) run_fast<false>(t);
		else run_fast<true>(t);
	}
	void call_native(ysc::Thread *t, int argc, int retc, int idx);
	void resolve_native(ysc::Program *p, int idx);
	bool bind_name(ysc::NativeSlot &s, const std::string &n);
	bool core_native(int id, ysc::Thread *t, const uint64_t *args, int argc, uint64_t *ret, int retc);
	int start_thread_raw(const std::string &name, const std::vector<uint64_t> &args);
	std::string script_name_of_hash(uint32_t h) const;
	static uint64_t to_slot(const godot::Variant &v);
	static uint32_t joaat(const std::string &s);
};
