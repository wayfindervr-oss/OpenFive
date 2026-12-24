// AVM1 interpreter core (see avm1_native.h). Every function here mirrors the GDScript of the same name in
// scripts/ui/as/avm1.gd, as_object.gd, as_array.gd, as_function.gd, as_super.gd and as_clip.gd; behaviour
// must stay identical (the pause menu / HUD captures are compared pixel for pixel).
#include "avm1_native.h"
#include "qc_heap_count.h"

#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/classes/random_number_generator.hpp>
#include <godot_cpp/classes/script.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <atomic>
#include <chrono>
#include <cstring>
#include <thread>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

using namespace godot;

namespace avm1 {

static const int64_t MAX_STEPS = 4000000;
static const int64_t MAX_DEPTH = 200;

// ---------------------------------------------------------------------------------------------------------------
// Variant access. The core Variant is {int32 type; pad; union data (8-aligned)}: with g_raw the type, numbers and
// object ids are read straight from that layout (checked once in setup against the API; otherwise the API is used).

static bool g_raw = false;

static inline int vt(const Variant &v) {
	return g_raw ? *reinterpret_cast<const int32_t *>(&v) : (int)v.get_type();
}
static inline double vf(const Variant &v) {
	return g_raw ? *reinterpret_cast<const double *>(reinterpret_cast<const uint8_t *>(&v) + 8) : (double)v;
}
static inline int64_t vi(const Variant &v) {
	return g_raw ? *reinterpret_cast<const int64_t *>(reinterpret_cast<const uint8_t *>(&v) + 8) : (int64_t)v;
}
static inline bool vb(const Variant &v) {
	return g_raw ? *reinterpret_cast<const bool *>(reinterpret_cast<const uint8_t *>(&v) + 8) : (bool)v;
}
static inline uint64_t vid(const Variant &v) {
	if (g_raw) return *reinterpret_cast<const uint64_t *>(reinterpret_cast<const uint8_t *>(&v) + 8);
	ObjectID id = v;
	return (uint64_t)id;
}
static inline bool is_num_t(int t) { return t == Variant::FLOAT || t == Variant::INT; }
// float(v) of a FLOAT / INT
static inline double numval(const Variant &v) { return vt(v) == Variant::FLOAT ? vf(v) : (double)vi(v); }
static inline bool same_obj(const Variant &a, const Variant &b) {
	int ta = vt(a), tb = vt(b);
	if (ta != Variant::OBJECT || tb != Variant::OBJECT) return false;
	return vid(a) == vid(b);
}

// ---------------------------------------------------------------------------------------------------------------
// diagnostic sampler (set_profile): a spinning thread samples what the main thread is doing (the running opcode,
// or a helper / call-out state set by ST) every ~20 us

static std::atomic<int> g_state{ 0 };
static bool g_sampling = false;
static std::atomic<bool> g_sampler_run{ false };
static std::thread *g_sampler = nullptr;
static const int NSTATES = 2048;
static std::atomic<int64_t> *g_hist = nullptr;

struct StState {
	int prev = -1;
	explicit StState(int st) {
		if (g_sampling) {
			prev = g_state.load(std::memory_order_relaxed);
			g_state.store(st, std::memory_order_relaxed);
		}
	}
	~StState() {
		if (prev >= 0) g_state.store(prev, std::memory_order_relaxed);
	}
};
#define ST_CAT2(a, b) a##b
#define ST_CAT(a, b) ST_CAT2(a, b)
#define ST(x) StState ST_CAT(_st, __LINE__)(x)

static void sampler_main() {
	auto next = std::chrono::steady_clock::now();
	while (g_sampler_run.load()) {
		next += std::chrono::microseconds(20);
		while (std::chrono::steady_clock::now() < next) {
		}
		int st = g_state.load(std::memory_order_relaxed);
		if (st >= 0 && st < NSTATES) g_hist[st].fetch_add(1, std::memory_order_relaxed);
	}
}

static void sampling(bool on) {
	if (!g_hist) {
		g_hist = new std::atomic<int64_t>[NSTATES];
	}
	for (int i = 0; i < NSTATES; i++) g_hist[i].store(0);
	if (on && !g_sampler) {
		g_state.store(1999);
		g_sampling = true;
		g_sampler_run.store(true);
		g_sampler = new std::thread(sampler_main);
	} else if (!on && g_sampler) {
		g_sampler_run.store(false);
		g_sampler->join();
		delete g_sampler;
		g_sampler = nullptr;
		g_sampling = false;
	}
}

// ---------------------------------------------------------------------------------------------------------------
// names

enum NameId {
	P_NONE = 0, P_X, P_Y, P_XSCALE, P_YSCALE, P_ROT, P_ALPHA, P_VISIBLE, P_WIDTH, P_HEIGHT, P_NAME, P_PARENT, P_TARGET,
	P_CURFRAME, P_TOTAL, P_LOADED, P_URL, P_XMOUSE, P_YMOUSE, P_LOCKROOT, P_HQ,
	S_ENABLED, S_TRANSFORM, S_FILTERS, S_BLEND, S_SCALE9, S_HITAREA, S_ONENTER,
	T_GET, T_SET
};

struct Names {
	StringName props, accessors, dont_enum, read_only, proto, cls, native, items, native_data, native_fn, native_ctor,
			fname, lazy_proto_base, movie, target, constructed_by, this_obj, level, script, new_, get_member, set_member,
			has_property, find_owner, delete_member, enum_names, display, type_name, materialize_proto, as_obj,
			as_object, root_clip, parent, level_object, level_clip, get_url, stop, play, next_frame, prev_frame,
			goto_frame, goto_label, call_frame, duplicate_clip, remove_clip, target_path, child_by_name, cur_movie,
			native_error, native_trace, has_method, randi_range, name, children;
	String length, __proto__, prototype, toString, valueOf, this_, arguments, super_, callee, __constructor__,
			constructor, Function, Date, _global, _root, _parent, _level0, _level, __implements, __get__, empty,
			undefined, null_, true_, false_, NaN, Infinity, mInfinity, type_function, object_object, string, number,
			boolean, object, movieclip, function, enabled, blendMode, filters, hitArea, onEnterFrame, Super, dot, colon,
			slash, dotdot, zero_x, zero_X, zero, period;
	std::vector<String> prop_names;
	StringName get_x, get_y, get_xscale, get_yscale, get_rotation, get_width, get_height, set_x, set_y, set_xscale,
			set_yscale, set_rotation, set_width, set_height, cxform, mul, visible, is_level_root, cur, total, lock_root,
			copy, mark_dirty;
	// AsClip property names (as_clip.gd): id by hash
	std::unordered_map<uint32_t, std::vector<std::pair<String, int>>> ids;
	void add_id(const char *n, int id) {
		String s(n);
		ids[s.hash()].emplace_back(s, id);
	}
	int name_id(const String &n) const {
		auto it = ids.find(n.hash());
		if (it == ids.end()) return 0;
		for (auto &e : it->second)
			if (e.first == n) return e.second;
		return 0;
	}
	Names() {
#define N(x) x = StringName(#x)
		N(props); N(accessors); N(dont_enum); N(read_only); N(proto); N(cls); N(native); N(items); N(native_data);
		N(native_fn); N(native_ctor); N(fname); N(lazy_proto_base); N(movie); N(target); N(constructed_by);
		N(this_obj); N(level); N(script); N(get_member); N(set_member); N(has_property); N(find_owner);
		N(delete_member); N(enum_names); N(display); N(type_name); N(as_obj); N(as_object); N(root_clip);
		N(parent); N(level_object); N(level_clip); N(get_url); N(stop); N(play); N(next_frame); N(prev_frame);
		N(goto_frame); N(goto_label); N(call_frame); N(duplicate_clip); N(remove_clip); N(target_path);
		N(child_by_name); N(cur_movie); N(has_method); N(randi_range); N(name); N(children);
#undef N
		new_ = StringName("new");
		materialize_proto = StringName("_materialize_proto");
		native_error = StringName("_native_error");
		native_trace = StringName("_native_trace");
		length = "length"; __proto__ = "__proto__"; prototype = "prototype"; toString = "toString";
		valueOf = "valueOf"; this_ = "this"; arguments = "arguments"; super_ = "super"; callee = "callee";
		__constructor__ = "__constructor__"; constructor = "constructor"; Function = "Function"; Date = "Date";
		_global = "_global"; _root = "_root"; _parent = "_parent"; _level0 = "_level0"; _level = "_level";
		__implements = "__implements"; __get__ = "__get__"; empty = ""; undefined = "undefined"; null_ = "null";
		true_ = "true"; false_ = "false"; NaN = "NaN"; Infinity = "Infinity"; mInfinity = "-Infinity";
		type_function = "[type Function]"; object_object = "[object Object]"; string = "string";
		number = "number"; boolean = "boolean"; object = "object"; movieclip = "movieclip"; function = "function";
		enabled = "enabled"; blendMode = "blendMode"; filters = "filters"; hitArea = "hitArea";
		onEnterFrame = "onEnterFrame"; Super = "Super"; dot = "."; colon = ":"; slash = "/"; dotdot = "..";
		zero_x = "0x"; zero_X = "0X"; zero = "0"; period = ".";
		const char *pn[] = { "_x", "_y", "_xscale", "_yscale", "_currentframe", "_totalframes", "_alpha",
			"_visible", "_width", "_height", "_rotation", "_target", "_framesloaded", "_name", "_droptarget",
			"_url", "_highquality", "_focusrect", "_soundbuftime", "_quality", "_xmouse", "_ymouse" };
		for (const char *p : pn) prop_names.push_back(String(p));
#define N2(x) x = StringName(#x)
		N2(get_x); N2(get_y); N2(get_xscale); N2(get_yscale); N2(get_rotation); N2(get_width); N2(get_height);
		N2(set_x); N2(set_y); N2(set_xscale); N2(set_yscale); N2(set_rotation); N2(set_width); N2(set_height);
		N2(cxform); N2(mul); N2(visible); N2(is_level_root); N2(cur); N2(total); N2(lock_root); N2(copy);
		N2(mark_dirty);
#undef N2
		add_id("_x", P_X); add_id("_y", P_Y); add_id("_xscale", P_XSCALE); add_id("_yscale", P_YSCALE);
		add_id("_rotation", P_ROT); add_id("_alpha", P_ALPHA); add_id("_visible", P_VISIBLE); add_id("_width", P_WIDTH);
		add_id("_height", P_HEIGHT); add_id("_name", P_NAME); add_id("_parent", P_PARENT); add_id("_target", P_TARGET);
		add_id("_currentframe", P_CURFRAME); add_id("_totalframes", P_TOTAL); add_id("_framesloaded", P_LOADED);
		add_id("_url", P_URL); add_id("_xmouse", P_XMOUSE); add_id("_ymouse", P_YMOUSE); add_id("_lockroot", P_LOCKROOT);
		add_id("_highquality", P_HQ); add_id("_quality", P_HQ); add_id("_focusrect", P_HQ); add_id("_soundbuftime", P_HQ);
		add_id("enabled", S_ENABLED); add_id("transform", S_TRANSFORM); add_id("filters", S_FILTERS);
		add_id("blendMode", S_BLEND); add_id("scale9Grid", S_SCALE9); add_id("hitArea", S_HITAREA);
		add_id("onEnterFrame", S_ONENTER);
		const char *tg[] = { "text", "htmlText", "html", "textColor", "autoSize", "verticalAlign", "textAutoSize",
			"autoTextSize", "textWidth", "textHeight", "multiline", "wordWrap", "length", "maxChars", "selectable",
			"border", "background", "borderColor", "backgroundColor", "embedFonts", "variable", "scroll", "maxscroll",
			"bottomScroll", "condenseWhite", "password", "type", "numLines" };
		for (const char *t : tg) add_id(t, T_GET);
		// set-only text names (as_clip.gd _set_text_prop), marked T_SET; the shared ones are T_GET (both)
		const char *ts[] = { "outline", "tabIndex", "mouseWheelEnabled", "antiAliasType", "gridFitType", "sharpness",
			"thickness", "styleSheet", "restrict" };
		for (const char *t : ts) add_id(t, T_SET);
	}
};
static Names *S = nullptr;

// ---------------------------------------------------------------------------------------------------------------
// kinds (what `v is AsObject / AsArray / ...` answers), cached by instance id (ids are never reused)

enum Kind : uint8_t { K_PRIM = 1, K_NULL, K_NONAS, K_OBJ, K_ARR, K_FN, K_SUPER, K_CLIP, K_OTHER };
enum DKind : uint8_t { D_NONE = 0, D_SPRITE, D_TEXT, D_OTHER };

static inline bool is_as(uint8_t k) { return k >= K_OBJ; }

struct KEntry {
	uint64_t id = 0;
	uint8_t k = 0;
	uint8_t d = 0;
};
static const int KBITS = 14;
static KEntry *g_kc = nullptr;

struct ScriptIds {
	uint64_t obj = 0, arr = 0, fn = 0, sup = 0, clip = 0, sprite = 0, text = 0, disp = 0;
};
static ScriptIds g_sid;
static std::unordered_map<uint64_t, std::pair<uint8_t, uint8_t>> *g_script_kinds = nullptr;

static std::pair<uint8_t, uint8_t> classify_script(const Variant &script) {
	if (vt(script) != Variant::OBJECT || vid(script) == 0) return { K_NONAS, D_NONE };
	uint64_t sid = vid(script);
	auto it = g_script_kinds->find(sid);
	if (it != g_script_kinds->end()) return it->second;
	uint8_t k = K_NONAS, d = D_NONE;
	if (sid == g_sid.obj) k = K_OBJ;
	else if (sid == g_sid.arr) k = K_ARR;
	else if (sid == g_sid.fn) k = K_FN;
	else if (sid == g_sid.sup) k = K_SUPER;
	else if (sid == g_sid.clip) k = K_CLIP;
	Ref<Script> s = Object::cast_to<Script>((Object *)script);
	int guard = 0;
	while (s.is_valid() && guard++ < 32) {
		uint64_t id = (uint64_t)s->get_instance_id();
		if (k == K_NONAS && id == g_sid.obj) k = K_OTHER;
		if (d == D_NONE) {
			if (id == g_sid.sprite) d = D_SPRITE;
			else if (id == g_sid.text) d = D_TEXT;
		}
		if (id == g_sid.disp && d == D_NONE) d = D_OTHER;
		s = s->get_base_script();
	}
	(*g_script_kinds)[sid] = { k, d };
	return { k, d };
}

static uint64_t g_null_id = 0;

static inline KEntry &kentry(uint64_t id) {
	return g_kc[(id * 0x9E3779B97F4A7C15ull) >> (64 - KBITS)];
}

static inline uint8_t kind(const Variant &v) {
	if (vt(v) != Variant::OBJECT) return K_PRIM;
	uint64_t id = vid(v);
	if (id == 0) return K_NONAS;
	if (id == g_null_id) return K_NULL;
	KEntry &e = kentry(id);
	if (e.id == id) return e.k;
	ST(303);
	bool ok = false;
	Variant s = v.get_named(S->script, ok);
	auto kd = classify_script(s);
	KEntry &e2 = kentry(id);
	e2.id = id;
	e2.k = kd.first;
	e2.d = kd.second;
	return kd.first;
}

static inline uint8_t dkind(const Variant &v) {
	if (vt(v) != Variant::OBJECT) return D_NONE;
	uint64_t id = vid(v);
	if (id == 0 || id == g_null_id) return D_NONE;
	KEntry &e = kentry(id);
	if (e.id == id) return e.d;
	kind(v);
	KEntry &e2 = kentry(id);
	return e2.id == id ? e2.d : D_NONE;
}

static inline bool is_obj(const Variant &v) { return vt(v) == Variant::OBJECT && vid(v) != 0; }
// GDScript `v == null` for a Variant (nil, or an object reference to nothing)
static inline bool gd_null(const Variant &v) {
	int t = vt(v);
	return t == Variant::NIL || (t == Variant::OBJECT && vid(v) == 0);
}

// ---------------------------------------------------------------------------------------------------------------
// per-object field cache: props / accessors / dont_enum / read_only / items are assigned once (the classes'
// initialisers) and never replaced, so their Dictionary / Array handles are kept by instance id. `proto` can change
// and is always read.

struct OEntry {
	uint64_t id = 0;
	uint8_t have = 0;
	Variant props, acc, de, ro, items;
};
static const int OBITS = 13;
static OEntry *g_oc = nullptr;

static inline OEntry &oentry(const Variant &o) {
	uint64_t id = vid(o);
	OEntry &e = g_oc[(id * 0x9E3779B97F4A7C15ull) >> (64 - OBITS)];
	if (e.id != id) {
		e.id = id;
		e.have = 0;
	}
	return e;
}

static inline Dictionary props_of(const Variant &o) {
	OEntry &e = oentry(o);
	if (!(e.have & 1)) {
		bool ok = false;
		e.props = o.get_named(S->props, ok);
		e.have |= 1;
	}
	return e.props;
}
static inline Dictionary acc_of(const Variant &o) {
	OEntry &e = oentry(o);
	if (!(e.have & 2)) {
		bool ok = false;
		e.acc = o.get_named(S->accessors, ok);
		e.have |= 2;
	}
	return e.acc;
}
static inline Dictionary de_of(const Variant &o) {
	OEntry &e = oentry(o);
	if (!(e.have & 4)) {
		bool ok = false;
		e.de = o.get_named(S->dont_enum, ok);
		e.have |= 4;
	}
	return e.de;
}
static inline Dictionary ro_of(const Variant &o) {
	OEntry &e = oentry(o);
	if (!(e.have & 8)) {
		bool ok = false;
		e.ro = o.get_named(S->read_only, ok);
		e.have |= 8;
	}
	return e.ro;
}
static inline Array items_of(const Variant &o) {
	OEntry &e = oentry(o);
	if (!(e.have & 16)) {
		bool ok = false;
		e.items = o.get_named(S->items, ok);
		e.have |= 16;
	}
	return e.items;
}
static inline Variant field(const Variant &o, const StringName &n) {
	ST(300);
	bool ok = false;
	return o.get_named(n, ok);
}
static inline void set_field(Variant &o, const StringName &n, const Variant &val) {
	bool ok = false;
	o.set_named(n, val, ok);
}
static inline void set_field_c(const Variant &o, const StringName &n, const Variant &val) {
	Variant w = o;
	bool ok = false;
	w.set_named(n, val, ok);
}

// perf round 72 on High (8): a display property set to the value it holds does not dirty the movie
// (QC_GFX_SKIP_SAME=0: it does, as before; set_skip_same for checks)
static int g_skip_same = -1;
static inline bool skip_same() {
	if (g_skip_same < 0) g_skip_same = OS::get_singleton()->get_environment("QC_GFX_SKIP_SAME") != "0" ? 1 : 0;
	return g_skip_same == 1;
}
void set_skip_same_flag(bool on) { g_skip_same = on ? 1 : 0; }

static Variant *g_missing = nullptr;  // (no Variant before the library is initialised)
static uint64_t g_missing_id = 0;

static inline bool dget(const Dictionary &d, const Variant &k, Variant &out) {
	ST(301);
	out = d.get(k, *g_missing);
	return !(vt(out) == Variant::OBJECT && vid(out) == g_missing_id);
}

// ---------------------------------------------------------------------------------------------------------------
// blocks: a movie's op list decoded once (cached per VM by the Array's storage)

struct PushItem {
	uint8_t t = 0;  // 0 literal, 1 constant pool, 2 register, 3 undefined
	int idx = 0;
	Variant v;
};

struct FnDef {
	String name;
	int end = 0;
	bool v2 = false;
	int flags = 0;
	int regs = 0;
	std::vector<std::pair<int, Variant>> params;  // v2: (register, name); v1: (0, name)
	Array params_gd;
};

struct TryDef {
	int try_end = 0, catch_end = 0, end = 0, catch_ = -1, finally_ = -1;
	Variant name;
};

// memory round 2 (10-31): live counts of the native core's own (malloc) structures, for Avm1Native.mem_stats()
static std::atomic<int64_t> g_live_vm{0}, g_live_act{0}, g_live_scope{0}, g_live_fn{0}, g_live_block{0}, g_live_insn{0};
struct LiveCount {
	std::atomic<int64_t> *c;
	explicit LiveCount(std::atomic<int64_t> *p) : c(p) { c->fetch_add(1, std::memory_order_relaxed); }
	LiveCount(const LiveCount &o) : c(o.c) { c->fetch_add(1, std::memory_order_relaxed); }
	LiveCount &operator=(const LiveCount &) { return *this; }
	~LiveCount() { c->fetch_sub(1, std::memory_order_relaxed); }
};

struct Insn {
	int code = 0;
	int a = 0;
	int b = 0;
	Variant v;
	Variant v2;
};

struct Block {
	LiveCount live_{&g_live_block};
	size_t counted_insns = 0;
	~Block() { g_live_insn.fetch_sub((int64_t)counted_insns, std::memory_order_relaxed); }
	Array ref;
	std::vector<Insn> code;
	std::vector<PushItem> push;
	std::vector<FnDef> fns;
	std::vector<TryDef> tries;
	std::vector<std::vector<Variant>> pools;
};

static inline int to_i(const Variant &v) {
	int t = vt(v);
	if (t == Variant::FLOAT) return (int)(int64_t)vf(v);
	if (t == Variant::INT) return (int)vi(v);
	if (t == Variant::BOOL) return vb(v) ? 1 : 0;
	if (t == Variant::STRING) return (int)((String)v).to_int();
	return 0;
}

// ---------------------------------------------------------------------------------------------------------------
// scope chain: immutable linked nodes (a function captures its definition chain; With / calls push a node)

struct Act;
struct ScopeNode {
	LiveCount live_{&g_live_scope};
	Variant obj;               // an AsObject, or nil for an activation
	std::shared_ptr<Act> act;  // the native activation object (avm1.gd: AsObject cls "Activation")
	std::shared_ptr<ScopeNode> parent;
};
using Scope = std::shared_ptr<ScopeNode>;

struct FnInfo {
	LiveCount live_{&g_live_fn};
	std::shared_ptr<Block> blk;
	const FnDef *def = nullptr;
	int start = 0;
	int end = 0;
	Scope scope;
	const std::vector<Variant> *pool = nullptr;
	Variant movie, target;
};

struct Frame {
	Scope scope;
	std::vector<Variant> regs;
	const std::vector<Variant> *pool = nullptr;
	Block *blk = nullptr;
	std::shared_ptr<Block> blk_sp;
	Variant this_obj, target, orig_target, fn, home, ret, movie;
	bool returned = false;
	const Array *args = nullptr;
};

class Vm;

// Diagnostic profile (Avm1Native.set_profile): inclusive usec and counts of the GDScript call-outs by source line
// (and the built-ins by name)
struct ProfEntry {
	int64_t n = 0, us = 0, excl = 0;
};
static inline int64_t now_us() { return (int64_t)Time::get_singleton()->get_ticks_usec(); }
struct ProfScope;
static ProfScope *g_prof_top = nullptr;
struct ProfScope {
	std::unordered_map<std::string, ProfEntry> *m;
	std::string key;
	int64_t t0 = 0, child = 0;
	ProfScope *up = nullptr;
	StState st;
	ProfScope(std::unordered_map<std::string, ProfEntry> *p_m, std::string p_key, int p_st = 1024) :
			m(p_m), key(std::move(p_key)), st(p_st) {
		if (m) {
			t0 = now_us();
			up = g_prof_top;
			g_prof_top = this;
		}
	}
	~ProfScope() {
		if (m) {
			int64_t el = now_us() - t0;
			ProfEntry &e = (*m)[key];
			e.n++;
			e.us += el;
			e.excl += el - child;
			if (up) up->child += el;
			g_prof_top = up;
		}
	}
};
#define PROF(line) ProfScope _prof_##line(prof ? &prof_map : nullptr, prof ? std::string("line ") + std::to_string(line) : std::string())
#define PROF_KEY(k) ProfScope _prof_k(prof ? &prof_map : nullptr, prof ? std::string(k) : std::string())

// The activation: props as a small list (it is never enumerated); `arguments` and `super` are made when first read
// (they capture only values fixed at call time).
struct Act {
	LiveCount live_{&g_live_act};
	std::vector<std::pair<String, Variant>> props;
	bool lazy_args = false, lazy_super = false;
	Variant args;  // (the call's Array: a Variant, so a new activation allocates nothing)
	Variant fn, this_obj, home;

	int find(const String &n) const {
		for (size_t i = 0; i < props.size(); i++)
			if (props[i].first == n) return (int)i;
		return -1;
	}
	void set(const String &n, const Variant &v) {
		int i = find(n);
		if (i >= 0) props[i].second = v;
		else props.emplace_back(n, v);
	}
};

// ---------------------------------------------------------------------------------------------------------------

class Vm {
public:
	LiveCount live_{&g_live_vm};
	Variant vmv;  // the GDScript Avm1
	Variant global, object_proto, function_proto, array_proto, string_proto, number_proto, boolean_proto;
	Variant host;
	Variant s_obj, s_arr, s_fn, s_super;
	Variant rng;
	Variant null_v;
	int64_t start_msec = 0;
	int64_t steps = 0;
	int64_t depth = 0;
	bool throwing = false;
	Variant thrown;
	Variant cur_movie;
	std::vector<String> ctx;
	std::unordered_map<const void *, std::shared_ptr<Block>> blocks;
	// stats
	int64_t n_ops = 0, n_calls = 0, n_gd = 0;
	bool prof = false;
	std::unordered_map<std::string, ProfEntry> prof_map;

	// perf round 72 on High (8): the onEnterFrame index's epoch (avm1.gd enter_epoch): a write that can change what an
	// onEnterFrame lookup finds (a member named onEnterFrame set / deleted / declared, a __proto__ set, Extends)
	void bump_enter_epoch() {
		static const StringName ep("enter_epoch");
		bool ok = false;
		Variant e = vmv.get_named(ep, ok);
		if (ok && e.get_type() == Variant::INT) vmv.set_named(ep, (int64_t)e + 1, ok);
	}
	static bool is_on_enter(const String &n) {
		static const String oe("onEnterFrame");
		return n.length() == 12 && n == oe;
	}

	// -------------------------------------------------------------------------------------------- blocks
	std::shared_ptr<Block> block_of(const Array &ops) {
		const void *key = *reinterpret_cast<const void *const *>(&ops);  // the shared ArrayPrivate
		auto it = blocks.find(key);
		if (it != blocks.end() && it->second->code.size() == (size_t)ops.size()) return it->second;
		auto b = std::make_shared<Block>();
		decode(*b, ops);
		blocks[key] = b;
		return b;
	}

	void decode(Block &b, const Array &ops) {
		b.ref = ops;
		int n = (int)ops.size();
		b.code.resize(n);
		g_live_insn.fetch_add((int64_t)n - (int64_t)b.counted_insns, std::memory_order_relaxed);
		b.counted_insns = (size_t)n;
		for (int i = 0; i < n; i++) {
			Insn &in = b.code[i];
			Array op = ops[i];
			if (op.size() == 0) continue;
			in.code = to_i(op[0]);
			Variant arg = op.size() > 1 ? op[1] : Variant();
			switch (in.code) {
				case 0x96: {
					Array items = arg;
					in.a = (int)b.push.size();
					in.b = (int)items.size();
					for (int j = 0; j < (int)items.size(); j++) {
						Variant v = items[j];
						PushItem pi;
						if (vt(v) == Variant::DICTIONARY) {
							Dictionary d = v;
							if (d.has("c")) {
								pi.t = 1;
								pi.idx = to_i(d["c"]);
							} else if (d.has("r")) {
								pi.t = 2;
								pi.idx = to_i(d["r"]);
							} else if (d.has("u")) {
								pi.t = 3;
							} else if (d.has("n")) {
								String s = d["n"];
								pi.t = 0;
								if (s == "nan") pi.v = NAN;
								else if (s == "inf") pi.v = INFINITY;
								else if (s == "-inf") pi.v = -INFINITY;
								else pi.t = 3;
							} else {
								pi.t = 3;
							}
						} else if (vt(v) == Variant::NIL) {
							pi.t = 0;
							pi.v = null_v;
						} else {
							pi.t = 0;
							pi.v = v;
						}
						b.push.push_back(pi);
					}
					break;
				}
				case 0x9D:
				case 0x99:
				case 0x87:
				case 0x94:
				case 0x81:
					in.a = to_i(arg);
					break;
				case 0x9B:
				case 0x8E: {
					Dictionary d = arg;
					FnDef f;
					f.name = d.get("name", "");
					f.end = to_i(d.get("end", 0));
					f.v2 = in.code == 0x8E;
					f.params_gd = d.get("params", Array());
					if (f.v2) {
						f.flags = to_i(d.get("flags", 0));
						f.regs = to_i(d.get("regs", 0));
						for (int j = 0; j < (int)f.params_gd.size(); j++) {
							Array p = f.params_gd[j];
							f.params.emplace_back(p.size() > 0 ? to_i(p[0]) : 0, p.size() > 1 ? p[1] : Variant());
						}
					} else {
						for (int j = 0; j < (int)f.params_gd.size(); j++) f.params.emplace_back(0, f.params_gd[j]);
					}
					in.a = (int)b.fns.size();
					b.fns.push_back(f);
					break;
				}
				case 0x8F: {
					Dictionary d = arg;
					TryDef t;
					t.try_end = to_i(d.get("try_end", 0));
					t.catch_end = to_i(d.get("catch_end", 0));
					t.end = to_i(d.get("end", 0));
					t.catch_ = to_i(d.get("catch", -1));
					t.finally_ = to_i(d.get("finally", -1));
					t.name = d.get("name", Variant());
					in.a = (int)b.tries.size();
					b.tries.push_back(t);
					break;
				}
				case 0x88: {
					Array items = arg;
					std::vector<Variant> pool;
					pool.reserve(items.size());
					for (int j = 0; j < (int)items.size(); j++) pool.push_back(items[j]);
					in.a = (int)b.pools.size();
					b.pools.push_back(std::move(pool));
					break;
				}
				case 0x9F: {
					Dictionary d = arg;
					in.a = ((bool)d.get("play", false)) ? 1 : 0;
					in.b = to_i(d.get("bias", 0));
					break;
				}
				case 0x83: {
					Array a = arg;
					in.v = a.size() > 0 ? a[0] : Variant();
					in.v2 = a.size() > 1 ? a[1] : Variant();
					break;
				}
				default:
					in.v = arg;
					break;
			}
		}
		// pool vectors are final now: nothing reallocates them
	}

	// -------------------------------------------------------------------------------------------- errors
	void error(String msg) {
		if (!ctx.empty()) {
			size_t from = ctx.size() > 4 ? ctx.size() - 4 : 0;
			String j;
			for (size_t i = from; i < ctx.size(); i++) {
				if (i > from) j += " > ";
				j += ctx[i];
			}
			msg += " [" + j + "]";
		}
		vmv.call(S->native_error, msg);
	}

	// -------------------------------------------------------------------------------------------- objects
	Variant new_object(const Variant &proto) {
		ProfScope _pk(prof ? &prof_map : nullptr, prof ? std::string("new AsObject") : std::string(), 1025);
		return s_obj.call(S->new_, proto);
	}
	Variant new_array(const Array &items) {
		ProfScope _pk(prof ? &prof_map : nullptr, prof ? std::string("new AsArray") : std::string(), 1025);
		return s_arr.call(S->new_, array_proto, items);
	}

	// -------------------------------------------------------------------------------------------- conversions
	static double str_to_num(const String &s) {
		String t = s.strip_edges();
		if (t.is_empty()) return NAN;
		if (t.begins_with(S->zero_x) || t.begins_with(S->zero_X)) {
			String h = t.substr(2);
			if (h.is_valid_hex_number(false)) return (double)h.hex_to_int();
			return NAN;
		}
		if (t.is_valid_float()) return t.to_float();
		if (t == S->Infinity) return INFINITY;
		if (t == S->mInfinity) return -INFINITY;
		return NAN;
	}

	static String num_to_str(double n) {
		if (std::isnan(n)) return S->NaN;
		if (std::isinf(n)) return n > 0 ? S->Infinity : S->mInfinity;
		if (n == std::floor(n) && std::fabs(n) < 1e15) return String::num_int64((int64_t)n);
		double e = std::floor(std::log(std::fabs(n)) / std::log(10.0)) + 1;
		int dec = 15 - (int)(e > 0.0 ? e : 0.0);
		String s = String::num(n, dec);
		if (s.contains(S->period)) s = s.rstrip("0").rstrip(".");
		return s;
	}

	double to_number(const Variant &v) {
		switch (vt(v)) {
			case Variant::FLOAT: return vf(v);
			case Variant::INT: return (double)vi(v);
			case Variant::BOOL: return vb(v) ? 1.0 : 0.0;
			case Variant::NIL: return NAN;
			case Variant::STRING: return str_to_num(v);
			case Variant::OBJECT: {
				uint8_t k = kind(v);
				if (k == K_NULL) return 0.0;
				if (is_as(k)) {
					Variant nat = field(v, S->native);
					int nt = vt(nat);
					if (nt == Variant::FLOAT) return vf(nat);
					if (nt == Variant::BOOL) return vb(nat) ? 1.0 : 0.0;
					if (nt == Variant::STRING) return str_to_num(nat);
				}
				return NAN;
			}
			default: return NAN;
		}
	}

	String to_str(const Variant &v) {
		switch (vt(v)) {
			case Variant::STRING: return v;
			case Variant::FLOAT: return num_to_str(vf(v));
			case Variant::INT: return String::num_int64(vi(v));
			case Variant::BOOL: return vb(v) ? S->true_ : S->false_;
			case Variant::NIL: return S->undefined;
			case Variant::OBJECT: {
				uint8_t k = kind(v);
				if (k == K_NULL) return S->null_;
				if (is_as(k)) {
					Variant nat = field(v, S->native);
					if (vt(nat) == Variant::STRING) return nat;
					if (vt(nat) == Variant::FLOAT) return num_to_str(vf(nat));
					Variant ts = get_member(v, S->toString, Variant());
					if (kind(ts) == K_FN) {
						Variant r = call_function(ts, v, Array(), Variant());
						if (vt(r) == Variant::STRING) return r;
						if (!is_as(kind(r))) return to_str(r);
					}
					if (k == K_FN) return S->type_function;
					return S->object_object;
				}
				return UtilityFunctions::str(v);
			}
			default: return UtilityFunctions::str(v);
		}
	}

	static bool to_bool(const Variant &v) {
		switch (vt(v)) {
			case Variant::BOOL: return vb(v);
			case Variant::FLOAT: {
				double d = vf(v);
				return d != 0.0 && !std::isnan(d);
			}
			case Variant::INT: return vi(v) != 0;
			case Variant::STRING: return !((String)v).is_empty();
			case Variant::NIL: return false;
			case Variant::OBJECT: return vid(v) != g_null_id;
			default: return false;
		}
	}

	int64_t to_int32(const Variant &v) {
		double n = to_number(v);
		if (std::isnan(n) || std::isinf(n)) return 0;
		double sg = n > 0 ? 1.0 : (n < 0 ? -1.0 : 0.0);
		int64_t i = (int64_t)std::fmod(std::floor(std::fabs(n)) * sg, 4294967296.0);
		i = i & 0xFFFFFFFFll;
		if (i >= 0x80000000ll) i -= 0x100000000ll;
		return i;
	}
	int64_t to_uint32(const Variant &v) { return to_int32(v) & 0xFFFFFFFFll; }
	static int64_t i32(int64_t v) {
		v = v & 0xFFFFFFFFll;
		return v >= 0x80000000ll ? v - 0x100000000ll : v;
	}

	String type_of(const Variant &v) {
		switch (vt(v)) {
			case Variant::STRING: return S->string;
			case Variant::FLOAT:
			case Variant::INT: return S->number;
			case Variant::BOOL: return S->boolean;
			case Variant::NIL: return S->undefined;
			case Variant::OBJECT: {
				uint8_t k = kind(v);
				if (k == K_NULL) return S->null_;
				if (is_as(k)) return type_name(v, k);
				return S->object;
			}
			default: return S->object;
		}
	}

	Variant to_primitive(const Variant &v, bool hint_string = false) {
		uint8_t k = kind(v);
		if (!is_as(k)) return v;
		Variant nat = field(v, S->native);
		int nt = vt(nat);
		if (nt == Variant::FLOAT || nt == Variant::STRING || nt == Variant::BOOL) return nat;
		if (hint_string || String(field(v, S->cls)) == S->Date) return to_str(v);
		Variant vo = get_member(v, S->valueOf, Variant());
		if (kind(vo) == K_FN) {
			Variant r = call_function(vo, v, Array(), Variant());
			if (!is_as(kind(r))) return r;
		}
		return to_str(v);
	}

	static bool is_nullish(const Variant &v) {
		int t = vt(v);
		return t == Variant::NIL || (t == Variant::OBJECT && (vid(v) == g_null_id || vid(v) == 0));
	}

	bool equals(const Variant &a, const Variant &b) {
		int ta = vt(a), tb = vt(b);
		bool na = is_nullish(a), nb = is_nullish(b);
		if (na && nb) return true;
		if (na || nb) return false;
		bool an = is_num_t(ta), bn = is_num_t(tb);
		if (an && bn) return numval(a) == numval(b);
		if (ta == Variant::STRING && tb == Variant::STRING) return (String)a == (String)b;
		if (ta == Variant::BOOL && tb == Variant::BOOL) return vb(a) == vb(b);
		if (ta == Variant::OBJECT && tb == Variant::OBJECT) return vid(a) == vid(b);
		if (ta == Variant::BOOL) return equals(Variant(vb(a) ? 1.0 : 0.0), b);
		if (tb == Variant::BOOL) return equals(a, Variant(vb(b) ? 1.0 : 0.0));
		if (an && tb == Variant::STRING) return numval(a) == str_to_num(b);
		if (ta == Variant::STRING && bn) return str_to_num(a) == numval(b);
		if (ta == Variant::OBJECT) {
			Variant pa = to_primitive(a);
			if (is_as(kind(pa))) return false;
			return equals(pa, b);
		}
		if (tb == Variant::OBJECT) {
			Variant pb = to_primitive(b);
			if (is_as(kind(pb))) return false;
			return equals(a, pb);
		}
		return false;
	}

	bool strict_equals(const Variant &a, const Variant &b) {
		int ta = vt(a), tb = vt(b);
		if (is_num_t(ta) && is_num_t(tb)) return numval(a) == numval(b);
		if (ta != tb) return false;
		if (ta == Variant::NIL) return true;
		if (ta == Variant::OBJECT) return vid(a) == vid(b);
		if (ta == Variant::STRING) return (String)a == (String)b;
		if (ta == Variant::BOOL) return vb(a) == vb(b);
		return a == b;
	}

	// 1 true, 0 false, -1 undefined
	int less_than(const Variant &a, const Variant &b) {
		Variant pa = to_primitive(a);
		Variant pb = to_primitive(b);
		if (vt(pa) == Variant::STRING && vt(pb) == Variant::STRING) return ((String)pa < (String)pb) ? 1 : 0;
		double x = to_number(pa), y = to_number(pb);
		if (std::isnan(x) || std::isnan(y)) return -1;
		return x < y ? 1 : 0;
	}

	Variant add(const Variant &a, const Variant &b) {
		Variant pa = to_primitive(a);
		Variant pb = to_primitive(b);
		if (vt(pa) == Variant::STRING || vt(pb) == Variant::STRING) return to_str(pa) + to_str(pb);
		return to_number(pa) + to_number(pb);
	}

	String key_of(const Variant &v) {
		ST(307);
		if (vt(v) == Variant::STRING) return v;
		return to_str(v);
	}

	// -------------------------------------------------------------------------------------------- object model
	// AsObject.find_owner on the chain (fields only)
	Variant find_owner_base(const Variant &self, const Variant &name) {
		Variant o = self;
		int guard = 0;
		while (is_obj(o) && guard < 64) {
			if (props_of(o).has(name) || acc_of(o).has(name)) return o;
			o = field(o, S->proto);
			guard++;
		}
		return Variant();
	}

	void materialize_if_lazy(const Variant &fn, const String &name) {
		if (name == S->prototype) {
			Variant lp = field(fn, S->lazy_proto_base);
			if (is_obj(lp)) {
				n_gd++;
				PROF(__LINE__);
				Variant w = fn;
				w.call(S->materialize_proto);
			}
		}
	}

	Variant find_owner(const Variant &self, uint8_t k, const String &name) {
		if (k == K_FN) materialize_if_lazy(self, name);
		else if (k == K_OTHER) {
			n_gd++;
				PROF(__LINE__);
			Variant w = self;
			return w.call(S->find_owner, name);
		}
		return find_owner_base(self, name);
	}

	// AsObject.get_member
	Variant get_member_base(const Variant &self, const String &name, const Variant &this_obj) {
		if (name == S->__proto__) return field(self, S->proto);
		Variant key = name;
		Variant o = self;
		Variant out;
		int guard = 0;
		while (is_obj(o) && guard < 64) {
			if (dget(props_of(o), key, out)) return out;
			if (dget(acc_of(o), key, out)) {
				Array acc = out;
				Variant g = acc.size() > 0 ? acc[0] : Variant();
				if (kind(g) == K_FN) return call_function(g, gd_null(this_obj) ? self : this_obj, Array(), Variant());
				return Variant();
			}
			o = field(o, S->proto);
			guard++;
		}
		return Variant();
	}

	static int index_of_name(const String &name) {
		int64_t n = name.length();
		if (n == 0 || n > 9) return -1;
		const char32_t *p = name.ptr();
		if (p[0] < 48 || p[0] > 57) return -1;
		for (int64_t i = 0; i < n; i++)
			if (p[i] < 48 || p[i] > 57) return -1;
		if (n > 1 && p[0] == 48) return -1;
		int v = 0;
		for (int64_t i = 0; i < n; i++) v = v * 10 + (int)(p[i] - 48);
		return v;
	}

	// AsClip.get_member past its props, for the common names: display properties through the display object's own
	// getters, children by name, everything else on the prototype chain; false = run as_clip.gd (text properties,
	// transform / filters ...). Same order as as_clip.gd.
	bool clip_get_fast(const Variant &o, const Variant &tgt, const String &name, const Variant &this_obj, Variant &out) {
		ST(310);
		uint8_t d = dkind(tgt);
		int id = S->name_id(name);
		Variant t = tgt;
		if (name.length() > 0 && name[0] == '_') {
			switch (id) {
				case P_X: out = t.call(S->get_x); return true;
				case P_Y: out = t.call(S->get_y); return true;
				case P_XSCALE: out = t.call(S->get_xscale); return true;
				case P_YSCALE: out = t.call(S->get_yscale); return true;
				case P_ROT: out = t.call(S->get_rotation); return true;
				case P_WIDTH: out = t.call(S->get_width); return true;
				case P_HEIGHT: out = t.call(S->get_height); return true;
				case P_ALPHA: {
					Color m = field(field(t, S->cxform), S->mul);
					out = (double)m.a * 100.0;
					return true;
				}
				case P_VISIBLE: out = field(t, S->visible); return true;
				case P_NAME: out = field(t, S->name); return true;
				case P_PARENT: {
					Variant p = field(t, S->parent);
					out = (!gd_null(p) && !(bool)t.call(S->is_level_root)) ? as_object_of(p) : Variant();
					return true;
				}
				case P_CURFRAME: out = d == D_SPRITE ? (double)((int64_t)field(t, S->cur) + 1) : 1.0; return true;
				case P_TOTAL:
				case P_LOADED: out = d == D_SPRITE ? (double)(int64_t)field(t, S->total) : 1.0; return true;
				case P_XMOUSE:
				case P_YMOUSE: out = 0.0; return true;
				case P_HQ: out = Variant(); return true;
				case P_LOCKROOT: out = d == D_SPRITE ? field(t, S->lock_root) : Variant(false); return true;
				case P_TARGET:
				case P_URL: return false;
				default: break;  // not a display property: as a plain name below
			}
		}
		if (d == D_TEXT) {
			if (id == T_GET || id == S_TRANSFORM) return false;
		} else if (d == D_SPRITE) {
			Variant c = t.call(S->child_by_name, name);
			if (is_obj(c)) {
				out = as_object_of(c);
				return true;
			}
			if (id == S_ENABLED || id == S_TRANSFORM || id == S_FILTERS || id == S_BLEND || id == S_SCALE9 || id == S_HITAREA)
				return false;
		} else if (id == S_TRANSFORM) {
			return false;
		}
		out = get_member_base(o, name, this_obj);
		return true;
	}

	// AsClip.set_member for the display properties and plain names; false = run as_clip.gd
	bool clip_set_fast(const Variant &o, const Variant &tgt, const String &name, const Variant &value) {
		ST(311);
		uint8_t d = dkind(tgt);
		int id = S->name_id(name);
		Variant t = tgt;
		if (name.length() > 0 && name[0] == '_') {
			const StringName *setter = nullptr;
			switch (id) {
				case P_X: setter = &S->set_x; break;
				case P_Y: setter = &S->set_y; break;
				case P_XSCALE: setter = &S->set_xscale; break;
				case P_YSCALE: setter = &S->set_yscale; break;
				case P_ROT: setter = &S->set_rotation; break;
				case P_WIDTH: setter = &S->set_width; break;
				case P_HEIGHT: setter = &S->set_height; break;
				case P_ALPHA: {
					double n = to_number(value);
					if (!std::isnan(n)) {
						Variant cx = field(t, S->cxform).call(S->copy);
						set_field(t, S->cxform, cx);
						Color m = field(cx, S->mul);
						float was = m.a;
						m.a = (float)(n / 100.0);
						set_field(cx, S->mul, m);
						// perf round 72 on High (8): the same value changes nothing drawn (QC_GFX_SKIP_SAME=0: mark anyway)
						if (!skip_same() || m.a != was) t.call(S->mark_dirty);
					}
					return true;
				}
				case P_VISIBLE: {
					bool vis = vt(value) != Variant::FLOAT ? to_bool(value) : to_number(value) != 0.0;
					bool was = field(t, S->visible);
					set_field(t, S->visible, vis);
					if (!skip_same() || vis != was) t.call(S->mark_dirty);
					return true;
				}
				case P_NAME: set_field(t, S->name, to_str(value)); return true;
				case P_HQ:
				case P_XMOUSE:
				case P_YMOUSE:
				case P_CURFRAME:
				case P_TOTAL:
				case P_LOADED:
				case P_TARGET:
				case P_URL:
				case P_PARENT: return true;
				default: return false;
			}
			double n = to_number(value);
			if (!std::isnan(n)) t.call(*setter, n);
			return true;
		}
		if (d == D_TEXT) {
			if (id == T_GET || id == T_SET) return false;
		} else if (d == D_SPRITE) {
			if (id == S_ENABLED || id == S_BLEND || id == S_FILTERS || id == S_HITAREA || id == S_ONENTER) return false;
		}
		set_member_base(o, name, value);
		return true;
	}

	// receiver dispatch (the classes' get_member overrides)
	Variant get_member_k(const Variant &o, uint8_t k, const String &name, const Variant &this_obj) {
		switch (k) {
			case K_OBJ: return get_member_base(o, name, this_obj);
			case K_ARR: {
				if (name == S->length) return (double)items_of(o).size();
				int i = index_of_name(name);
				if (i >= 0) {
					Array items = items_of(o);
					return i < items.size() ? items[i] : Variant();
				}
				return get_member_base(o, name, this_obj);
			}
			case K_FN:
				materialize_if_lazy(o, name);
				return get_member_base(o, name, this_obj);
			case K_SUPER: return super_find(o, name).first;
			case K_CLIP: {
				Variant out;
				if (dget(props_of(o), name, out)) return out;
				Variant tgt = field(o, S->target);
				if (!gd_null(tgt)) {
					if (clip_get_fast(o, tgt, name, this_obj, out)) return out;
					n_gd++;
					ProfScope _pk(prof ? &prof_map : nullptr, prof ? std::string(dkind(tgt) == D_TEXT ? "clipget(tf) " : "clipget ") + name.utf8().get_data() : std::string(), 1027);
					Variant w = o;
					return w.call(S->get_member, vmv, name, this_obj);
				}
				return get_member_base(o, name, this_obj);
			}
			case K_OTHER: {
				n_gd++;
				PROF(__LINE__);
				Variant w = o;
				return w.call(S->get_member, vmv, name, this_obj);
			}
			default: return Variant();
		}
	}

	// avm1.gd get_member (any value)
	Variant get_member(const Variant &obj, const String &name, const Variant &this_obj) {
		uint8_t k = kind(obj);
		if (is_as(k)) return get_member_k(obj, k, name, this_obj);
		switch (vt(obj)) {
			case Variant::STRING:
				if (name == S->length) return (double)((String)obj).length();
				return get_member_k(string_proto, kind(string_proto), name, obj);
			case Variant::FLOAT:
			case Variant::INT: return get_member_k(number_proto, kind(number_proto), name, obj);
			case Variant::BOOL: return get_member_k(boolean_proto, kind(boolean_proto), name, obj);
			default: return Variant();
		}
	}

	// AsObject.set_member
	void set_member_base(const Variant &self, const String &name, const Variant &value) {
		if (name == S->__proto__) {
			bump_enter_epoch();
			set_field_c(self, S->proto, is_as(kind(value)) ? value : Variant());
			return;
		}
		if (is_on_enter(name)) bump_enter_epoch();
		Variant key = name;
		if (ro_of(self).has(key)) return;
		Dictionary props = props_of(self);
		if (!props.has(key)) {
			Variant o = self;
			Variant out;
			int guard = 0;
			while (is_obj(o) && guard < 64) {
				if (dget(acc_of(o), key, out)) {
					Array acc = out;
					Variant st = acc.size() > 1 ? acc[1] : Variant();
					if (kind(st) == K_FN) {
						Array a;
						a.append(value);
						call_function(st, self, a, Variant());
					}
					return;
				}
				if (props_of(o).has(key)) break;
				o = field(o, S->proto);
				guard++;
			}
		}
		props[key] = value;
	}

	void set_member_k(const Variant &o, uint8_t k, const String &name, const Variant &value) {
		switch (k) {
			case K_OBJ: set_member_base(o, name, value); return;
			case K_ARR: {
				if (name == S->length) {
					int64_t n = (int64_t)to_number(value);
					if (n >= 0 && n < 10000000) {
						Array items = items_of(o);
						items.resize(n);
					}
					return;
				}
				int i = index_of_name(name);
				if (i >= 0) {
					Array items = items_of(o);
					if (i >= items.size()) items.resize(i + 1);
					items[i] = value;
					return;
				}
				set_member_base(o, name, value);
				return;
			}
			case K_FN:
				if (name == S->prototype) {
					Variant lp = field(o, S->lazy_proto_base);
					if (is_obj(lp)) set_field_c(o, S->lazy_proto_base, Variant());
				}
				set_member_base(o, name, value);
				return;
			case K_SUPER: {
				Variant th = field(o, S->this_obj);
				uint8_t tk = kind(th);
				if (is_as(tk)) set_member_k(th, tk, name, value);
				return;
			}
			case K_CLIP: {
				Variant tgt = field(o, S->target);
				if (!gd_null(tgt)) {
					bool gd = !clip_set_fast(o, tgt, name, value);
					if (gd) {
						n_gd++;
						ProfScope _pk(prof ? &prof_map : nullptr, prof ? std::string(dkind(tgt) == D_TEXT ? "clipset(tf) " : "clipset ") + name.utf8().get_data() : std::string(), 1028);
						Variant w = o;
						w.call(S->set_member, vmv, name, value);
						return;
					}
				}
				set_member_base(o, name, value);
				return;
			}
			case K_OTHER: {
				n_gd++;
				PROF(__LINE__);
				Variant w = o;
				w.call(S->set_member, vmv, name, value);
				return;
			}
			default: return;
		}
	}

	void set_member(const Variant &obj, const String &name, const Variant &value) {
		uint8_t k = kind(obj);
		if (is_as(k)) set_member_k(obj, k, name, value);
	}

	bool has_property_base(const Variant &self, uint8_t k, const String &name) {
		if (name == S->__proto__) return is_obj(field(self, S->proto));
		return is_obj(find_owner(self, k, name));
	}

	bool has_property(const Variant &o, uint8_t k, const String &name) {
		switch (k) {
			case K_OBJ:
			case K_FN: return has_property_base(o, k, name);
			case K_ARR: {
				if (name == S->length) return true;
				int i = index_of_name(name);
				if (i >= 0) return i < items_of(o).size();
				return has_property_base(o, k, name);
			}
			case K_SUPER: {
				Variant lvl = field(o, S->level);
				if (!is_obj(lvl)) return false;
				Variant lp = field(lvl, S->proto);
				if (!is_obj(lp)) return false;
				return has_property(lp, kind(lp), name);
			}
			case K_CLIP: {
				Variant key = name;
				if (props_of(o).has(key)) return true;
				Variant tgt = field(o, S->target);
				if (dkind(tgt) == D_SPRITE) {
					n_gd++;
				PROF(__LINE__);
					if (is_obj(tgt.call(S->child_by_name, name))) return true;
				}
				if (name.begins_with("_") && !gd_null(tgt)) {
					static const char *dn[] = { "_x", "_y", "_xscale", "_yscale", "_rotation", "_alpha", "_visible",
						"_width", "_height", "_name", "_parent", "_currentframe", "_totalframes", "_target",
						"_framesloaded", "_url" };
					for (const char *d : dn)
						if (name == d) return true;
					return false;
				}
				return has_property_base(o, k, name);
			}
			case K_OTHER: {
				n_gd++;
				PROF(__LINE__);
				Variant w = o;
				return (bool)w.call(S->has_property, name);
			}
			default: return false;
		}
	}

	bool delete_member_base(const Variant &o, const String &name) {
		if (is_on_enter(name)) bump_enter_epoch();
		Variant key = name;
		Dictionary p = props_of(o);
		if (p.has(key)) {
			p.erase(key);
			return true;
		}
		Dictionary a = acc_of(o);
		if (a.has(key)) {
			a.erase(key);
			return true;
		}
		return false;
	}

	bool delete_member(const Variant &o, uint8_t k, const String &name) {
		switch (k) {
			case K_OBJ:
			case K_CLIP:
			case K_SUPER: return delete_member_base(o, name);
			case K_ARR: {
				int i = index_of_name(name);
				Array items = items_of(o);
				if (i >= 0 && i < items.size()) {
					items[i] = Variant();
					return true;
				}
				return delete_member_base(o, name);
			}
			case K_FN:
				materialize_if_lazy(o, name);
				return delete_member_base(o, name);
			case K_OTHER: {
				n_gd++;
				PROF(__LINE__);
				Variant w = o;
				return (bool)w.call(S->delete_member, name);
			}
			default: return false;
		}
	}

	Variant display(const Variant &o, uint8_t k) {
		if (k == K_CLIP) return field(o, S->target);
		if (k == K_OTHER) {
			n_gd++;
				PROF(__LINE__);
			Variant w = o;
			return w.call(S->display);
		}
		return Variant();
	}

	String type_name(const Variant &o, uint8_t k) {
		if (k == K_FN) return S->function;
		if (k == K_CLIP) return dkind(field(o, S->target)) == D_SPRITE ? S->movieclip : S->object;
		if (k == K_OTHER) {
			n_gd++;
				PROF(__LINE__);
			Variant w = o;
			return w.call(S->type_name);
		}
		return S->object;
	}

	// AsSuper.find: [value, owner]
	std::pair<Variant, Variant> super_find(const Variant &s, const String &name) {
		Variant lvl = field(s, S->level);
		if (!is_obj(lvl)) return { Variant(), Variant() };
		Variant key = name;
		Variant o = field(lvl, S->proto);
		Variant out;
		int guard = 0;
		while (is_obj(o) && guard < 64) {
			if (dget(props_of(o), key, out)) return { out, o };
			if (dget(acc_of(o), key, out)) {
				Array acc = out;
				Variant g = acc.size() > 0 ? acc[0] : Variant();
				return { kind(g) == K_FN ? call_function(g, field(s, S->this_obj), Array(), Variant()) : Variant(), o };
			}
			o = field(o, S->proto);
			guard++;
		}
		return { Variant(), Variant() };
	}

	bool is_instance_of(const Variant &obj, const Variant &ctor) {
		uint8_t ck = kind(ctor);
		if (!is_as(ck)) return false;
		Variant p = get_member_k(ctor, ck, S->prototype, Variant());
		if (!is_as(kind(p))) return false;
		Variant o = field(obj, S->proto);
		int guard = 0;
		while (is_obj(o) && guard < 64) {
			if (vid(o) == vid(p)) return true;
			Variant nat = field(o, S->native);
			if (vt(nat) == Variant::DICTIONARY) {
				Dictionary nd = nat;
				if (nd.has(S->__implements)) {
					Array itfs = nd[S->__implements];
					for (int i = 0; i < (int)itfs.size(); i++)
						if (same_obj(itfs[i], ctor)) return true;
				}
			}
			o = field(o, S->proto);
			guard++;
		}
		return false;
	}

	Variant as_object_of(const Variant &disp) {
		Variant a = field(disp, S->as_obj);
		if (is_obj(a)) return a;
		n_gd++;
				PROF(__LINE__);
		Variant w = disp;
		return w.call(S->as_object);
	}

	// -------------------------------------------------------------------------------------------- activations
	bool act_has(Act &a, const String &name) {
		ST(309);
		if (name == S->__proto__) return false;
		materialize_act(a, name);
		return a.find(name) >= 0;
	}
	void materialize_act(Act &a, const String &name) {
		if (a.lazy_args && name == S->arguments) {
			a.lazy_args = false;
			a.set(S->arguments, make_arguments((Array)a.args, a.fn));
		} else if (a.lazy_super && name == S->super_) {
			a.lazy_super = false;
			a.set(S->super_, s_super.call(S->new_, a.this_obj, a.home));
		}
	}
	Variant act_get(Act &a, const String &name) {
		if (name == S->__proto__) return Variant();
		materialize_act(a, name);
		int i = a.find(name);
		return i >= 0 ? a.props[i].second : Variant();
	}
	void act_set(Act &a, const String &name, const Variant &v) {
		if (name == S->__proto__) return;
		materialize_act(a, name);
		a.set(name, v);
	}
	bool act_delete(Act &a, const String &name) {
		materialize_act(a, name);
		int i = a.find(name);
		if (i < 0) return false;
		a.props.erase(a.props.begin() + i);
		return true;
	}

	Variant make_arguments(const Array &args, const Variant &fn) {
		Variant a = new_array(args.duplicate());
		Dictionary p = props_of(a);
		p[S->callee] = fn;
		Dictionary d = de_of(a);
		d[S->callee] = true;
		return a;
	}

	// scope node helpers
	bool node_has(ScopeNode *n, const String &name) {
		if (n->act) return act_has(*n->act, name);
		return has_property(n->obj, kind(n->obj), name);
	}
	Variant node_get(ScopeNode *n, const String &name) {
		if (n->act) return act_get(*n->act, name);
		return get_member_k(n->obj, kind(n->obj), name, Variant());
	}
	void node_set(ScopeNode *n, const String &name, const Variant &v) {
		if (n->act) act_set(*n->act, name, v);
		else set_member(n->obj, name, v);
	}

	// -------------------------------------------------------------------------------------------- calls
	Variant call_function(const Variant &fn, const Variant &this_obj, const Array &args, const Variant &home) {
		if (kind(fn) != K_FN) return Variant();
		n_calls++;
		Variant nd = field(fn, S->native_data);
		if (vt(nd) == Variant::OBJECT && vid(nd) != 0) {
			Avm1FnData *fd = Object::cast_to<Avm1FnData>((Object *)nd);
			if (fd && fd->info) return call_bytecode(fn, *fd->info, this_obj, args, home);
		}
		Variant nf = field(fn, S->native_fn);
		if (vt(nf) == Variant::CALLABLE) {
			Callable c = nf;
			if (c.is_valid()) {
				n_gd++;
				ProfScope _pn(prof ? &prof_map : nullptr, prof ? std::string("native ") + String(field(fn, S->fname)).utf8().get_data() + (String(field(fn, S->fname)) == "call" && args.size() > 0 && vt(args[0]) == Variant::STRING ? std::string(":") + String(args[0]).utf8().get_data() : std::string()) : std::string(), 1026);
				return c.call(vmv, this_obj, args);
			}
		}
		return Variant();
	}

	void set_cur_movie(const Variant &m) {
		if (vt(m) == vt(cur_movie) && (vt(m) != Variant::OBJECT ? vt(m) == Variant::NIL : vid(m) == vid(cur_movie)))
			return;
		cur_movie = m;
		bool ok = false;
		vmv.set_named(S->cur_movie, m, ok);
	}

	Variant call_bytecode(const Variant &fnv, const FnInfo &f, const Variant &this_obj, const Array &args,
			const Variant &home) {
		if (depth >= MAX_DEPTH) {
			error("call depth exceeded in " + (f.def ? f.def->name : String()));
			return Variant();
		}
		const FnDef &def = *f.def;
		ST(305);
		ProfScope _pf(prof ? &prof_map : nullptr, prof ? std::string("fn ") + (def.name.is_empty() && !ctx.empty() ? "." + ctx.back() : def.name).utf8().get_data() : std::string(), 305);
		Frame fr;
		fr.fn = fnv;
		fr.args = &args;
		fr.pool = f.pool;
		fr.blk = f.blk.get();
		fr.blk_sp = f.blk;
		fr.movie = f.movie;
		fr.this_obj = this_obj;
		fr.home = home;
		uint8_t tk = kind(this_obj);
		if (gd_null(home) && is_as(tk)) fr.home = field(this_obj, S->proto);
		fr.target = f.target;
		if (is_as(tk)) {
			Variant d = display(this_obj, tk);
			if (!gd_null(d) && dkind(d) == D_SPRITE) fr.target = d;
		}
		fr.orig_target = fr.target;
		auto act = std::make_shared<Act>();
		auto node = std::make_shared<ScopeNode>();
		node->act = act;
		node->parent = f.scope;
		fr.scope = node;
		if (def.v2) {
			int rc = def.regs > 1 ? def.regs : 1;
			fr.regs.resize(rc + 1);
			int r = 1;
			int fl = def.flags;
			auto setr = [&](const Variant &v) {
				if (r < (int)fr.regs.size()) fr.regs[r] = v;
				r++;
			};
			if (fl & 0x0001) setr(this_obj);
			if (!(fl & 0x0002)) act->set(S->this_, this_obj);
			if (fl & 0x0004) setr(make_arguments(args, fnv));
			else if (!(fl & 0x0008)) {
				act->lazy_args = true;
				act->args = args;
				act->fn = fnv;
			}
			if (fl & 0x0010) setr(s_super.call(S->new_, fr.this_obj, fr.home));
			else if (!(fl & 0x0020)) {
				act->lazy_super = true;
				act->this_obj = fr.this_obj;
				act->home = fr.home;
			}
			if (fl & 0x0040) setr(root_obj(fr));
			if (fl & 0x0080) setr(parent_obj(fr));
			if (fl & 0x0100) setr(global);
			int na = (int)args.size();
			for (size_t i = 0; i < def.params.size(); i++) {
				Variant v = (int)i < na ? args[i] : Variant();
				int reg = def.params[i].first;
				if (reg > 0) {
					if (reg < (int)fr.regs.size()) fr.regs[reg] = v;
				} else {
					act->set(def.params[i].second, v);
				}
			}
		} else {
			fr.regs.resize(5);
			act->set(S->this_, this_obj);
			act->lazy_args = true;
			act->args = args;
			act->fn = fnv;
			act->lazy_super = true;
			act->this_obj = fr.this_obj;
			act->home = fr.home;
			int na = (int)args.size();
			for (size_t i = 0; i < def.params.size(); i++) {
				// (v1: act.props[name] = arg; arguments / super stay lazy unless a parameter has that name)
				String pn = def.params[i].second;
				materialize_act(*act, pn);
				act->set(pn, (int)i < na ? args[i] : Variant());
			}
		}
		depth++;
		Variant saved = cur_movie;
		if (!gd_null(f.movie)) set_cur_movie(f.movie);
		ST(306);
		run(fr.blk, f.start, f.end, fr);
		set_cur_movie(saved);
		depth--;
		return fr.ret;
	}

	Variant construct(const Variant &ctor, const Array &args) {
		if (kind(ctor) != K_FN) {
			error("new on a non-function");
			return Variant();
		}
		Variant nc = field(ctor, S->native_ctor);
		if (vt(nc) == Variant::CALLABLE) {
			Callable c = nc;
			if (c.is_valid()) {
				n_gd++;
				PROF(__LINE__);
				return c.call(vmv, args);
			}
		}
		Variant proto_v = get_member_k(ctor, K_FN, S->prototype, Variant());
		bool pa = is_as(kind(proto_v));
		Variant obj = new_object(pa ? proto_v : object_proto);
		set_field_c(obj, S->constructed_by, ctor);
		Dictionary p = props_of(obj);
		Dictionary de = de_of(obj);
		p[S->__constructor__] = ctor;
		de[S->__constructor__] = true;
		p[S->constructor] = ctor;
		de[S->constructor] = true;
		Variant nf = field(ctor, S->native_fn);
		if (vt(nf) == Variant::CALLABLE && ((Callable)nf).is_valid()) {
			n_gd++;
				PROF(__LINE__);
			Variant r = ((Callable)nf).call(vmv, obj, args);
			if (is_as(kind(r))) return r;
			return obj;
		}
		Variant r2 = call_function(ctor, obj, args, pa ? proto_v : Variant());
		uint8_t rk = kind(r2);
		if (is_as(rk) && rk != K_SUPER) return r2;
		return obj;
	}

	// -------------------------------------------------------------------------------------------- targets
	Variant root_obj(Frame &fr) {
		if (!gd_null(fr.target) && (bool)fr.target.call(S->has_method, S->root_clip)) {
			n_gd++;
				PROF(__LINE__);
			Variant r = fr.target.call(S->root_clip);
			return !gd_null(r) ? as_object_of(r) : Variant();
		}
		return Variant();
	}
	Variant parent_obj(Frame &fr) {
		if (!gd_null(fr.target)) {
			Variant p = field(fr.target, S->parent);
			if (!gd_null(p)) return as_object_of(p);
		}
		return Variant();
	}

	static bool is_plain_name(const String &name) {
		ST(308);
		int64_t n = name.length();
		const char32_t *p = name.ptr();
		for (int64_t i = 0; i < n; i++)
			if (p[i] == ':' || p[i] == '/' || p[i] == '.') return false;
		if (n > 0 && p[0] == '_') {
			if (name == S->_global || name == S->_root || name == S->_parent || name == S->_level0) return false;
			if (name.begins_with(S->_level) && name.substr(6).is_valid_int()) return false;
		} else if (n == 4 && name == S->this_) {
			return false;
		}
		return true;
	}

	Variant get_variable(Frame &fr, const String &name) {
		if (is_plain_name(name)) {
			for (ScopeNode *n = fr.scope.get(); n; n = n->parent.get())
				if (node_has(n, name)) return node_get(n, name);
			return Variant();
		}
		if (name.contains(S->colon) || (name.contains(S->slash) && !name.begins_with(S->slash)) ||
				name.begins_with(S->slash))
			return get_path_var(fr, name);
		if (name == S->this_) {
			for (ScopeNode *n = fr.scope.get(); n; n = n->parent.get()) {
				if (n->act) {
					int i = n->act->find(S->this_);
					if (i >= 0) return n->act->props[i].second;
				}
			}
			if (!gd_null(fr.this_obj)) return fr.this_obj;
			return !gd_null(fr.target) ? as_object_of(fr.target) : Variant();
		}
		if (name == S->_global) return global;
		if (name == S->_root) return root_obj(fr);
		if (name == S->_parent) return parent_obj(fr);
		if (name == S->_level0 && !gd_null(host)) {
			n_gd++;
				PROF(__LINE__);
			return host.call(S->level_object, 0);
		}
		if (name.begins_with(S->_level) && name.substr(6).is_valid_int() && !gd_null(host)) {
			n_gd++;
				PROF(__LINE__);
			return host.call(S->level_object, name.substr(6).to_int());
		}
		if (name.contains(S->dot)) {
			PackedStringArray parts = name.split(S->dot);
			Variant v = get_variable(fr, parts[0]);
			for (int i = 1; i < parts.size(); i++) v = get_member(v, parts[i], Variant());
			return v;
		}
		for (ScopeNode *n = fr.scope.get(); n; n = n->parent.get())
			if (node_has(n, name)) return node_get(n, name);
		return Variant();
	}

	Variant get_path_var(Frame &fr, const String &path) {
		String var_name;
		String clip_path = path;
		int64_t c = path.rfind(S->colon);
		if (c >= 0) {
			var_name = path.substr(c + 1);
			clip_path = path.substr(0, c);
		}
		Variant clip = resolve_target(fr.target, clip_path);
		if (gd_null(clip)) return Variant();
		Variant co = as_object_of(clip);
		if (var_name.is_empty()) return co;
		return get_member(co, var_name, Variant());
	}

	void set_variable(Frame &fr, const String &name, const Variant &value) {
		if (name.contains(S->colon) || name.begins_with(S->slash)) {
			int64_t c = name.rfind(S->colon);
			String var_name = c >= 0 ? name.substr(c + 1) : name;
			Variant clip = resolve_target(fr.target, c >= 0 ? name.substr(0, c) : String());
			if (!gd_null(clip)) set_member(as_object_of(clip), var_name, value);
			return;
		}
		if (name.contains(S->dot)) {
			PackedStringArray parts = name.split(S->dot);
			String head;
			for (int i = 0; i < parts.size() - 1; i++) {
				if (i > 0) head += ".";
				head += parts[i];
			}
			Variant o = get_variable(fr, head);
			set_member(o, parts[parts.size() - 1], value);
			return;
		}
		for (ScopeNode *n = fr.scope.get(); n; n = n->parent.get()) {
			if (!n->act && same_obj(n->obj, global)) break;
			if (node_has(n, name)) {
				node_set(n, name, value);
				return;
			}
		}
		if (!gd_null(fr.target)) set_member(as_object_of(fr.target), name, value);
		else if (fr.scope) node_set(fr.scope.get(), name, value);
	}

	Variant resolve_target(const Variant &target, const Variant &path) {
		uint8_t pk = kind(path);
		if (is_as(pk)) return display(path, pk);
		String p = to_str(path);
		Variant base = target;
		if (p.is_empty() || p == S->this_) return base;
		if (p.begins_with(S->slash)) {
			n_gd++;
				PROF(__LINE__);
			base = !gd_null(base) ? base.call(S->root_clip) : Variant();
			p = p.substr(1);
		} else if (p.begins_with(S->_root)) {
			n_gd++;
				PROF(__LINE__);
			base = !gd_null(base) ? base.call(S->root_clip) : Variant();
			p = p.substr(5);
			if (p.begins_with(S->dot) || p.begins_with(S->slash)) p = p.substr(1);
		} else if (p.begins_with(S->_level)) {
			String rest = p.substr(6);
			int64_t j = 0;
			while (j < rest.length() && rest[j] >= '0' && rest[j] <= '9') j++;
			n_gd++;
				PROF(__LINE__);
			base = !gd_null(host) ? host.call(S->level_clip, rest.substr(0, j).to_int()) : Variant();
			p = rest.substr(j);
			if (p.begins_with(S->dot) || p.begins_with(S->slash)) p = p.substr(1);
		}
		if (p.is_empty()) return base;
		PackedStringArray parts = p.replace("/", ".").split(".", false);
		Variant cur = base;
		for (int i = 0; i < parts.size(); i++) {
			const String &part = parts[i];
			if (gd_null(cur)) return Variant();
			if (part == S->dotdot || part == S->_parent) cur = field(cur, S->parent);
			else if (part == S->this_) {
			} else {
				Variant v = get_member(as_object_of(cur), part, Variant());
				uint8_t vk = kind(v);
				if (is_as(vk)) {
					Variant d = display(v, vk);
					if (!gd_null(d)) {
						cur = d;
						continue;
					}
				}
				return Variant();
			}
		}
		return cur;
	}

	// avm1.gd _local_scope: the innermost activation, else the target's object, else _global
	void local_set(Frame &fr, const String &name, const Variant &v) {
		for (ScopeNode *n = fr.scope.get(); n; n = n->parent.get()) {
			if (n->act) {
				act_set(*n->act, name, v);
				return;
			}
		}
		if (!gd_null(fr.target)) set_member(as_object_of(fr.target), name, v);
		else set_member(global, name, v);
	}
	void local_define(Frame &fr, const String &name) {
		for (ScopeNode *n = fr.scope.get(); n; n = n->parent.get()) {
			if (n->act) {
				// (sc.props.has / sc.props[nm] = null: no accessors, no lazies on the dictionary itself)
				Act &a = *n->act;
				if (a.find(name) < 0) {
					if ((a.lazy_args && name == S->arguments) || (a.lazy_super && name == S->super_)) return;
					a.props.emplace_back(name, Variant());
				}
				return;
			}
		}
		Variant o = !gd_null(fr.target) ? as_object_of(fr.target) : global;
		Dictionary p = props_of(o);
		Variant key = name;
		if (!p.has(key)) {
			if (is_on_enter(name)) bump_enter_epoch();
			p[key] = Variant();
		}
	}

	void do_goto(Frame &fr, const Variant &f, bool play_it, int bias) {
		Variant clip = fr.target;
		n_gd++;
				PROF(__LINE__);
		if (vt(f) == Variant::STRING) {
			String s = f;
			int64_t c = s.rfind(S->colon);
			if (c >= 0) {
				clip = resolve_target(fr.target, s.substr(0, c));
				s = s.substr(c + 1);
			}
			if (gd_null(clip)) return;
			if (s.is_valid_int()) clip.call(S->goto_frame, s.to_int() + bias, play_it);
			else clip.call(S->goto_label, s, play_it);
		} else {
			clip.call(S->goto_frame, (int64_t)to_number(f) + bias, play_it);
		}
	}

	String fn_name(const Frame &fr) {
		if (gd_null(fr.fn)) return "timeline";
		return field(fr.fn, S->fname);
	}

	String describe(const Variant &o, uint8_t k) {
		Variant d = display(o, k);
		if (!gd_null(d)) {
			n_gd++;
				PROF(__LINE__);
			return d.call(S->target_path);
		}
		Variant cb = field(o, S->constructed_by);
		if (is_obj(cb)) return "instance of " + String(field(cb, S->fname));
		return field(o, S->cls);
	}

	Variant call_method(Frame &fr, const Variant &o, const Variant &nmv, const Array &args) {
		uint8_t k = kind(o);
		bool empty_name = vt(nmv) == Variant::NIL || (vt(nmv) == Variant::STRING && ((String)nmv).is_empty());
		if (empty_name) {
			if (k == K_SUPER) {
				Variant lvl = field(o, S->level);
				Variant ctor = is_obj(lvl) ? get_member(lvl, S->__constructor__, Variant()) : Variant();
				if (kind(ctor) == K_FN) {
					Variant lp = is_obj(lvl) ? field(lvl, S->proto) : Variant();
					return call_function(ctor, field(o, S->this_obj), args, lp);
				}
				return Variant();
			}
			if (k == K_FN) return call_function(o, fr.this_obj, args, Variant());
			return Variant();
		}
		String nm = key_of(nmv);
		if (k == K_SUPER) {
			auto found = super_find(o, nm);
			if (kind(found.first) == K_FN) return call_function(found.first, field(o, S->this_obj), args, found.second);
			error("super method " + nm + " not found");
			return Variant();
		}
		if (is_as(k)) {
			Variant owner = find_owner(o, k, nm);
			Variant fnv = get_member_k(o, k, nm, Variant());
			if (kind(fnv) == K_FN) {
				ctx.push_back(nm);
				Variant home = (is_obj(owner) && vid(owner) != vid(o)) ? owner : field(o, S->proto);
				Variant rv = call_function(fnv, o, args, home);
				ctx.pop_back();
				return rv;
			}
			if (vt(fnv) == Variant::NIL && !nm.begins_with(S->__get__))
				error("method " + nm + " not found on " + describe(o, k) + " (in " + fn_name(fr) + ")");
			return Variant();
		}
		if (gd_null(o) || k == K_NULL) {
			error("method " + nm + " called on " + to_str(o) + " (in " + fn_name(fr) + ")");
			return Variant();
		}
		Variant fnp = get_member(o, nm, Variant());
		if (kind(fnp) == K_FN) return call_function(fnp, o, args, Variant());
		error("method " + nm + " not found on primitive " + to_str(o));
		return Variant();
	}

	// -------------------------------------------------------------------------------------------- the interpreter
	static inline Variant pop(std::vector<Variant> &st) {
		if (st.empty()) return Variant();
		Variant v = std::move(st.back());
		st.pop_back();
		return v;
	}

	void pop_args(std::vector<Variant> &st, int64_t n, Array &args) {
		for (int64_t i = 0; i < n; i++) args.append(pop(st));
	}

	void run(Block *b, int pc, int end, Frame &fr) {
		std::vector<Variant> st;
		st.reserve(16);
		const int size = (int)b->code.size();
		if (end > size) end = size;
		while (pc < end) {
			if (fr.returned || throwing) return;
			steps++;
			n_ops++;
			if (steps > MAX_STEPS) {
				error("step limit exceeded");
				fr.returned = true;
				return;
			}
			if (pc < 0) return;
			const Insn &in = b->code[pc];
			if (g_sampling) g_state.store(in.code, std::memory_order_relaxed);
			pc++;
			switch (in.code) {
				case 0x96: {  // Push
					const PushItem *pi = b->push.data() + in.a;
					for (int i = 0; i < in.b; i++) {
						const PushItem &p = pi[i];
						switch (p.t) {
							case 0: st.push_back(p.v); break;
							case 1:
								st.push_back(fr.pool && p.idx >= 0 && p.idx < (int)fr.pool->size() ? (*fr.pool)[p.idx] : Variant());
								break;
							case 2:
								st.push_back(p.idx >= 0 && p.idx < (int)fr.regs.size() ? fr.regs[p.idx] : Variant());
								break;
							default: st.push_back(Variant()); break;
						}
					}
					break;
				}
				case 0x4E: {  // GetMember
					Variant nm = pop(st);
					Variant o = pop(st);
					uint8_t k = kind(o);
					int nt = vt(nm);
					if (k == K_ARR && is_num_t(nt)) {
						int64_t idx = nt == Variant::FLOAT ? (int64_t)vf(nm) : vi(nm);
						Array items = items_of(o);
						if (idx >= 0 && idx < items.size() && (double)idx == numval(nm)) st.push_back(items[idx]);
						else st.push_back(get_member(o, key_of(nm), Variant()));
					} else if (is_as(k)) {
						st.push_back(get_member_k(o, k, nt == Variant::STRING ? (String)nm : to_str(nm), Variant()));
					} else {
						st.push_back(get_member(o, key_of(nm), Variant()));
					}
					break;
				}
				case 0x17: pop(st); break;
				case 0x4F: {  // SetMember
					Variant val = pop(st);
					Variant nm = pop(st);
					Variant o = pop(st);
					uint8_t k = kind(o);
					int nt = vt(nm);
					if (k == K_ARR && is_num_t(nt)) {
						double d = numval(nm);
						int64_t idx = nt == Variant::FLOAT ? (int64_t)vf(nm) : vi(nm);
						if ((double)idx == d && idx >= 0) {
							Array items = items_of(o);
							if (idx >= items.size()) items.resize(idx + 1);
							items[idx] = val;
							break;
						}
					}
					if (is_as(k)) set_member_k(o, k, key_of(nm), val);
					break;
				}
				case 0x1C: {  // GetVariable
					Variant nm = pop(st);
					st.push_back(get_variable(fr, key_of(nm)));
					break;
				}
				case 0x52: {  // CallMethod
					Variant nmv = pop(st);
					Variant o = pop(st);
					int64_t n = (int64_t)to_number(pop(st));
					Array args;
					pop_args(st, n, args);
					st.push_back(call_method(fr, o, nmv, args));
					break;
				}
				case 0x12: st.push_back(!to_bool(pop(st))); break;
				case 0x9D:  // If
					if (to_bool(pop(st))) pc = in.a;
					break;
				case 0x87: {  // StoreRegister
					int r = in.a;
					if (r >= (int)fr.regs.size()) fr.regs.resize(r + 1);
					if (r >= 0) fr.regs[r] = st.empty() ? Variant() : st.back();
					break;
				}
				case 0x49: {  // Equals2
					Variant b2 = pop(st);
					Variant a = pop(st);
					st.push_back(equals(a, b2));
					break;
				}
				case 0x3E:  // Return
					fr.ret = pop(st);
					fr.returned = true;
					return;
				case 0x0B: {  // Subtract
					Variant b2 = pop(st);
					double a = to_number(pop(st));
					st.push_back(a - to_number(b2));
					break;
				}
				case 0x47: {  // Add2
					Variant b2 = pop(st);
					Variant a = pop(st);
					if (vt(a) == Variant::FLOAT && vt(b2) == Variant::FLOAT) st.push_back(vf(a) + vf(b2));
					else st.push_back(add(a, b2));
					break;
				}
				case 0x0C: {  // Multiply
					Variant b2 = pop(st);
					double a = to_number(pop(st));
					st.push_back(a * to_number(b2));
					break;
				}
				case 0x53: {  // NewMethod
					Variant nmv = pop(st);
					Variant o = pop(st);
					int64_t n = (int64_t)to_number(pop(st));
					Array args;
					pop_args(st, n, args);
					Variant ctor = o;
					if (!(vt(nmv) == Variant::NIL || (vt(nmv) == Variant::STRING && ((String)nmv).is_empty())))
						ctor = get_member(o, key_of(nmv), Variant());
					if (kind(ctor) == K_FN) st.push_back(construct(ctor, args));
					else {
						error("new of unknown method " + to_str(nmv));
						st.push_back(Variant());
					}
					break;
				}
				case 0x99: pc = in.a; break;  // Jump
				case 0x48: {  // Less2
					Variant b2 = pop(st);
					Variant a = pop(st);
					int r = less_than(a, b2);
					if (r < 0) st.push_back(Variant());
					else st.push_back(r == 1);
					break;
				}
				case 0x4C: st.push_back(st.empty() ? Variant() : st.back()); break;
				case 0x50: st.push_back(to_number(pop(st)) + 1.0); break;
				case 0x66: {  // StrictEquals
					Variant b2 = pop(st);
					Variant a = pop(st);
					st.push_back(strict_equals(a, b2));
					break;
				}
				case 0x3C: {  // DefineLocal
					Variant val = pop(st);
					String nm = key_of(pop(st));
					local_set(fr, nm, val);
					break;
				}
				case 0x67: {  // Greater
					Variant b2 = pop(st);
					Variant a = pop(st);
					int r = less_than(b2, a);
					if (r < 0) st.push_back(Variant());
					else st.push_back(r == 1);
					break;
				}
				case 0x9B:
				case 0x8E: {  // DefineFunction / DefineFunction2
					const FnDef &d = b->fns[in.a];
					Variant f = s_fn.call(S->new_, function_proto);
					set_field(f, S->cls, S->Function);
					set_field(f, S->fname, d.name);
					set_field(f, S->lazy_proto_base, object_proto);
					set_field(f, S->movie, fr.movie);
					set_field(f, S->target, fr.target);
					Ref<Avm1FnData> data;
					data.instantiate();
					auto info = std::make_shared<FnInfo>();
					info->blk = fr.blk_sp;
					info->def = &d;
					info->start = pc;
					info->end = d.end;
					info->scope = fr.scope;
					info->pool = fr.pool;
					info->movie = fr.movie;
					info->target = fr.target;
					data->info = info;
					set_field(f, S->native_data, data);
					pc = d.end;
					if (d.name.is_empty()) st.push_back(f);
					else set_variable(fr, d.name, f);
					break;
				}
				case 0x2B: {  // CastOp
					Variant o = pop(st);
					Variant ctor = pop(st);
					if (is_as(kind(o)) && is_instance_of(o, ctor)) st.push_back(o);
					else st.push_back(null_v);
					break;
				}
				case 0x0D: {  // Divide
					double b2 = to_number(pop(st));
					double a = to_number(pop(st));
					if (b2 == 0.0) st.push_back((a == 0.0 || std::isnan(a)) ? NAN : (a > 0 ? INFINITY : -INFINITY));
					else st.push_back(a / b2);
					break;
				}
				case 0x1D: {  // SetVariable
					Variant val = pop(st);
					String nm = key_of(pop(st));
					set_variable(fr, nm, val);
					break;
				}
				case 0x40: {  // NewObject
					String nm = key_of(pop(st));
					int64_t n = (int64_t)to_number(pop(st));
					Array args;
					pop_args(st, n, args);
					Variant ctor = get_variable(fr, nm);
					if (kind(ctor) == K_FN) st.push_back(construct(ctor, args));
					else {
						error("new of unknown class " + nm);
						st.push_back(Variant());
					}
					break;
				}
				case 0x3A: {  // Delete
					String nm = key_of(pop(st));
					Variant o = pop(st);
					uint8_t k = kind(o);
					st.push_back(is_as(k) ? delete_member(o, k, nm) : false);
					break;
				}
				case 0x42: {  // InitArray
					int64_t n = (int64_t)to_number(pop(st));
					Array items;
					pop_args(st, n, items);
					st.push_back(new_array(items));
					break;
				}
				case 0x00: return;
				case 0x07:
					if (!gd_null(fr.target)) {
						n_gd++;
				PROF(__LINE__);
						fr.target.call(S->stop);
					}
					break;
				case 0x4A: st.push_back(to_number(pop(st))); break;
				case 0x44: {  // TypeOf
					Variant v = pop(st);
					uint8_t k = kind(v);
					if (is_as(k) && dkind(display(v, k)) == D_SPRITE) st.push_back(S->movieclip);
					else st.push_back(type_of(v));
					break;
				}
				case 0x46:
				case 0x55: {  // Enumerate / Enumerate2
					Variant o = pop(st);
					if (in.code == 0x46) o = get_variable(fr, key_of(o));
					st.push_back(null_v);
					if (is_as(kind(o))) {
						n_gd++;
				PROF(__LINE__);
						Array names = o.call(S->enum_names);
						for (int i = (int)names.size() - 1; i >= 0; i--) st.push_back(names[i]);
					}
					break;
				}
				case 0x88: fr.pool = &b->pools[in.a]; break;  // ConstantPool
				case 0x34:  // GetTime
					st.push_back((double)((int64_t)Time::get_singleton()->get_ticks_msec() - start_msec));
					break;
				case 0x43: {  // InitObject
					int64_t n = (int64_t)to_number(pop(st));
					Variant o = new_object(object_proto);
					Dictionary p = props_of(o);
					for (int64_t i = 0; i < n; i++) {
						Variant val = pop(st);
						String nm = key_of(pop(st));
						p[nm] = val;
					}
					st.push_back(o);
					break;
				}
				case 0x3D: {  // CallFunction
					String nm = key_of(pop(st));
					int64_t n = (int64_t)to_number(pop(st));
					Array args;
					pop_args(st, n, args);
					Variant fnv = get_variable(fr, nm);
					if (kind(fnv) == K_FN) st.push_back(call_function(fnv, Variant(), args, Variant()));
					else {
						if (!nm.is_empty()) error("call of undefined function " + nm);
						st.push_back(Variant());
					}
					break;
				}
				case 0x69: {  // Extends
					Variant sup = pop(st);
					Variant sub = pop(st);
					uint8_t sk = kind(sup);
					if (is_as(kind(sub)) && is_as(sk)) {
						bump_enter_epoch();
						Variant sp = get_member_k(sup, sk, S->prototype, Variant());
						Variant p = new_object(is_as(kind(sp)) ? sp : object_proto);
						Dictionary pp = props_of(p);
						pp[S->__constructor__] = sup;
						Dictionary pd = de_of(p);
						pd[S->__constructor__] = true;
						Dictionary sp2 = props_of(sub);
						sp2[S->prototype] = p;
					}
					break;
				}
				case 0x06:
					if (!gd_null(fr.target)) {
						n_gd++;
				PROF(__LINE__);
						fr.target.call(S->play);
					}
					break;
				case 0x3F: {  // Modulo
					double b2 = to_number(pop(st));
					double a = to_number(pop(st));
					st.push_back(b2 == 0.0 ? NAN : std::fmod(a, b2));
					break;
				}
				case 0x4B: st.push_back(to_str(pop(st))); break;
				case 0x2C: {  // ImplementsOp
					Variant ctor = pop(st);
					int64_t n = (int64_t)to_number(pop(st));
					Array itfs;
					pop_args(st, n, itfs);
					uint8_t ck = kind(ctor);
					if (is_as(ck)) {
						Variant p = get_member_k(ctor, ck, S->prototype, Variant());
						if (is_as(kind(p))) {
							Variant nat = field(p, S->native);
							if (vt(nat) != Variant::DICTIONARY) {
								nat = Dictionary();
								set_field_c(p, S->native, nat);
							}
							Dictionary nd = nat;
							nd[S->__implements] = itfs;
						}
					}
					break;
				}
				case 0x4D: {  // StackSwap
					Variant a = pop(st);
					Variant b2 = pop(st);
					st.push_back(a);
					st.push_back(b2);
					break;
				}
				case 0x0A: {  // Add
					Variant b2 = pop(st);
					double a = to_number(pop(st));
					st.push_back(a + to_number(b2));
					break;
				}
				case 0x0E: {  // Equals (legacy)
					double b2 = to_number(pop(st));
					st.push_back(to_number(pop(st)) == b2);
					break;
				}
				case 0x0F: {  // Less (legacy)
					double b2 = to_number(pop(st));
					st.push_back(to_number(pop(st)) < b2);
					break;
				}
				case 0x10: {  // And
					Variant b2 = pop(st);
					Variant a = pop(st);
					st.push_back(to_bool(a) && to_bool(b2));
					break;
				}
				case 0x11: {  // Or
					Variant b2 = pop(st);
					Variant a = pop(st);
					st.push_back(to_bool(a) || to_bool(b2));
					break;
				}
				case 0x51: st.push_back(to_number(pop(st)) - 1.0); break;
				case 0x18: {  // ToInteger
					double n = to_number(pop(st));
					st.push_back(std::isnan(n) ? 0.0 : (n >= 0 ? std::floor(n) : std::ceil(n)));
					break;
				}
				case 0x41: {  // DefineLocal2
					String nm = key_of(pop(st));
					local_define(fr, nm);
					break;
				}
				case 0x3B: {  // Delete2
					String nm = key_of(pop(st));
					bool done = false;
					for (ScopeNode *n = fr.scope.get(); n; n = n->parent.get()) {
						if (node_has(n, nm)) {
							done = n->act ? act_delete(*n->act, nm) : delete_member(n->obj, kind(n->obj), nm);
							break;
						}
					}
					st.push_back(done);
					break;
				}
				case 0x54: {  // InstanceOf
					Variant ctor = pop(st);
					Variant o = pop(st);
					st.push_back(is_as(kind(o)) && is_instance_of(o, ctor));
					break;
				}
				case 0x94: {  // With
					Variant o = pop(st);
					int wend = in.a;
					if (is_as(kind(o))) {
						Scope saved = fr.scope;
						auto node = std::make_shared<ScopeNode>();
						node->obj = o;
						node->parent = saved;
						fr.scope = node;
						run(b, pc, wend, fr);
						fr.scope = saved;
					}
					pc = wend;
					break;
				}
				case 0x8F: {  // Try
					const TryDef &d = b->tries[in.a];
					run(b, pc, d.try_end, fr);
					if (throwing && d.catch_ >= 0 && !fr.returned) {
						Variant exc = thrown;
						throwing = false;
						thrown = Variant();
						if (vt(d.name) == Variant::STRING) local_set(fr, d.name, exc);
						else {
							int r = to_i(d.name);
							if (r >= (int)fr.regs.size()) fr.regs.resize(r + 1);
							if (r >= 0) fr.regs[r] = exc;
						}
						run(b, d.try_end, d.catch_end, fr);
					}
					if (d.finally_ >= 0) {
						bool was_throwing = throwing;
						Variant exc2 = thrown;
						bool was_ret = fr.returned;
						Variant ret_v = fr.ret;
						throwing = false;
						fr.returned = false;
						run(b, d.catch_end, d.end, fr);
						if (!fr.returned && !throwing) {
							throwing = was_throwing;
							thrown = exc2;
							fr.returned = was_ret;
							fr.ret = ret_v;
						}
					}
					pc = d.end;
					break;
				}
				case 0x2A:  // Throw
					thrown = pop(st);
					throwing = true;
					return;
				case 0x21: {  // StringAdd
					Variant b2 = pop(st);
					String a = to_str(pop(st));
					st.push_back(a + to_str(b2));
					break;
				}
				case 0x13: {  // StringEquals
					Variant b2 = pop(st);
					String a = to_str(pop(st));
					st.push_back(a == to_str(b2));
					break;
				}
				case 0x29: {  // StringLess
					Variant b2 = pop(st);
					String a = to_str(pop(st));
					st.push_back(a < to_str(b2));
					break;
				}
				case 0x68: {  // StringGreater
					Variant b2 = pop(st);
					String a = to_str(pop(st));
					st.push_back(a > to_str(b2));
					break;
				}
				case 0x14:
				case 0x31: st.push_back((double)to_str(pop(st)).length()); break;
				case 0x15:
				case 0x35: {  // StringExtract
					int64_t cnt = (int64_t)to_number(pop(st));
					int64_t idx = (int64_t)to_number(pop(st));
					String s = to_str(pop(st));
					st.push_back(s.substr(idx - 1 > 0 ? idx - 1 : 0, cnt > 0 ? cnt : 0));
					break;
				}
				case 0x32:
				case 0x36: {  // CharToAscii
					String s = to_str(pop(st));
					st.push_back(!s.is_empty() ? (double)s.unicode_at(0) : 0.0);
					break;
				}
				case 0x33:
				case 0x37: st.push_back(String::chr((char32_t)(int64_t)to_number(pop(st)))); break;
				case 0x60: {
					int64_t b2 = to_int32(pop(st));
					st.push_back((double)i32(to_int32(pop(st)) & b2));
					break;
				}
				case 0x61: {
					int64_t b2 = to_int32(pop(st));
					st.push_back((double)i32(to_int32(pop(st)) | b2));
					break;
				}
				case 0x62: {
					int64_t b2 = to_int32(pop(st));
					st.push_back((double)i32(to_int32(pop(st)) ^ b2));
					break;
				}
				case 0x63: {
					int64_t b2 = to_int32(pop(st)) & 31;
					st.push_back((double)i32(to_int32(pop(st)) << b2));
					break;
				}
				case 0x64: {
					int64_t b2 = to_int32(pop(st)) & 31;
					st.push_back((double)(to_int32(pop(st)) >> b2));
					break;
				}
				case 0x65: {
					int64_t b2 = to_int32(pop(st)) & 31;
					st.push_back((double)(to_uint32(pop(st)) >> b2));
					break;
				}
				case 0x30: {  // RandomNumber
					int64_t mx = (int64_t)to_number(pop(st));
					n_gd++;
				PROF(__LINE__);
					st.push_back((double)(int64_t)rng.call(S->randi_range, 0, mx - 1 > 0 ? mx - 1 : 0));
					break;
				}
				case 0x26: {  // Trace
					String s = to_str(pop(st));
					vmv.call(S->native_trace, s);
					break;
				}
				case 0x45: {  // TargetPath
					Variant o = pop(st);
					uint8_t k = kind(o);
					Variant d = is_as(k) ? display(o, k) : Variant();
					if (!gd_null(d)) {
						n_gd++;
				PROF(__LINE__);
						st.push_back(d.call(S->target_path));
					} else st.push_back(Variant());
					break;
				}
				case 0x22: {  // GetProperty
					int64_t idx = (int64_t)to_number(pop(st));
					Variant clip = resolve_target(fr.target, pop(st));
					int64_t np = (int64_t)S->prop_names.size();
					if (!gd_null(clip) && idx < np && idx >= -np)
						st.push_back(get_member(as_object_of(clip), S->prop_names[idx < 0 ? idx + np : idx], Variant()));
					else st.push_back(Variant());
					break;
				}
				case 0x23: {  // SetProperty
					Variant val = pop(st);
					int64_t idx = (int64_t)to_number(pop(st));
					Variant clip = resolve_target(fr.target, pop(st));
					int64_t np = (int64_t)S->prop_names.size();
					if (!gd_null(clip) && idx < np && idx >= -np)
						set_member(as_object_of(clip), S->prop_names[idx < 0 ? idx + np : idx], val);
					break;
				}
				case 0x8B: {  // SetTarget
					String t = in.v;
					fr.target = t.is_empty() ? fr.orig_target : resolve_target(fr.orig_target, t);
					if (gd_null(fr.target)) fr.target = fr.orig_target;
					break;
				}
				case 0x20: {  // SetTarget2
					Variant t = pop(st);
					Variant tgt = resolve_target(fr.orig_target, t);
					fr.target = !gd_null(tgt) ? tgt : fr.orig_target;
					break;
				}
				case 0x04:
					if (!gd_null(fr.target)) {
						n_gd++;
				PROF(__LINE__);
						fr.target.call(S->next_frame);
					}
					break;
				case 0x05:
					if (!gd_null(fr.target)) {
						n_gd++;
				PROF(__LINE__);
						fr.target.call(S->prev_frame);
					}
					break;
				case 0x81:  // GotoFrame
					if (!gd_null(fr.target)) {
						n_gd++;
				PROF(__LINE__);
						fr.target.call(S->goto_frame, (int64_t)in.a + 1, false);
					}
					break;
				case 0x8C:  // GoToLabel
					if (!gd_null(fr.target)) {
						n_gd++;
				PROF(__LINE__);
						fr.target.call(S->goto_label, in.v, false);
					}
					break;
				case 0x9F: {  // GotoFrame2
					Variant f = pop(st);
					if (!gd_null(fr.target)) do_goto(fr, f, in.a != 0, in.b);
					break;
				}
				case 0x8A: break;
				case 0x8D: pop(st); break;
				case 0x24: {  // CloneSprite
					int64_t dep = (int64_t)to_number(pop(st));
					String nm = to_str(pop(st));
					Variant src = resolve_target(fr.target, pop(st));
					if (!gd_null(src)) {
						n_gd++;
				PROF(__LINE__);
						src.call(S->duplicate_clip, nm, dep - 16384);
					}
					break;
				}
				case 0x25: {  // RemoveSprite
					Variant clip = resolve_target(fr.target, pop(st));
					if (!gd_null(clip)) {
						n_gd++;
				PROF(__LINE__);
						clip.call(S->remove_clip);
					}
					break;
				}
				case 0x27: {  // StartDrag
					pop(st);
					pop(st);
					if (to_bool(pop(st)))
						for (int i = 0; i < 4; i++) pop(st);
					break;
				}
				case 0x28: break;
				case 0x83:  // GetURL
					if (!gd_null(host)) {
						n_gd++;
				PROF(__LINE__);
						host.call(S->get_url, in.v, in.v2);
					}
					break;
				case 0x9A: {  // GetURL2
					Variant tgt = pop(st);
					Variant url = pop(st);
					if (!gd_null(host)) {
						n_gd++;
				PROF(__LINE__);
						host.call(S->get_url, to_str(url), to_str(tgt));
					}
					break;
				}
				case 0x9E: {  // Call
					Variant f = pop(st);
					if (!gd_null(fr.target)) {
						n_gd++;
				PROF(__LINE__);
						fr.target.call(S->call_frame, f);
					}
					break;
				}
				case 0x08:
				case 0x09: break;
				default: {
					char buf[64];
					snprintf(buf, sizeof(buf), "unknown action 0x%02x", in.code);
					error(String(buf));
					break;
				}
			}
		}
	}

	// -------------------------------------------------------------------------------------------- entry points
	void run_timeline(const Array &ops, const Variant &target, const Variant &movie) {
		Frame fr;
		fr.target = target;
		fr.orig_target = target;
		fr.movie = movie;
		auto g = std::make_shared<ScopeNode>();
		g->obj = global;
		if (!gd_null(target)) {
			Variant to = as_object_of(target);
			fr.this_obj = to;
			auto t = std::make_shared<ScopeNode>();
			t->obj = to;
			t->parent = g;
			fr.scope = t;
		} else {
			fr.scope = g;
		}
		fr.regs.resize(5);
		steps = 0;
		Variant saved = cur_movie;
		set_cur_movie(movie);
		std::shared_ptr<Block> b = block_of(ops);
		fr.blk = b.get();
		fr.blk_sp = b;
		run(b.get(), 0, (int)ops.size(), fr);
		set_cur_movie(saved);
		if (throwing) {
			// (to_str runs with the flag still set, as in avm1.gd: a toString method returns at once)
			error("uncaught exception: " + to_str(thrown));
			throwing = false;
			thrown = Variant();
		}
	}

	Variant call_method_on(const Variant &obj, const String &name, const Array &args) {
		steps = 0;
		Frame fr;
		Variant r = call_method(fr, obj, name, args);
		if (throwing) {
			String s = to_str(thrown);
			error("uncaught exception in " + name + ": " + s);
			throwing = false;
			thrown = Variant();
		}
		return r;
	}
};

}  // namespace avm1

using namespace avm1;

// ---------------------------------------------------------------------------------------------------------------

void Avm1Native::_bind_methods() {
	ClassDB::bind_method(D_METHOD("setup", "vm", "cfg"), &Avm1Native::setup);
	ClassDB::bind_method(D_METHOD("run_timeline", "ops", "target", "movie"), &Avm1Native::run_timeline);
	ClassDB::bind_method(D_METHOD("call_function", "fn", "this_obj", "args", "home"), &Avm1Native::call_function);
	ClassDB::bind_method(D_METHOD("construct", "ctor", "args"), &Avm1Native::construct);
	ClassDB::bind_method(D_METHOD("call_method_on", "obj", "name", "args"), &Avm1Native::call_method_on);
	ClassDB::bind_method(D_METHOD("reset_steps"), &Avm1Native::reset_steps);
	ClassDB::bind_method(D_METHOD("stats"), &Avm1Native::stats);
	ClassDB::bind_static_method("Avm1Native", D_METHOD("mem_stats"), &Avm1Native::mem_stats);
	ClassDB::bind_static_method("Avm1Native", D_METHOD("flush_object_cache"), &Avm1Native::flush_object_cache);
	ClassDB::bind_method(D_METHOD("clear_stats"), &Avm1Native::clear_stats);
	ClassDB::bind_method(D_METHOD("set_profile", "mode"), &Avm1Native::set_profile);
	ClassDB::bind_method(D_METHOD("enter_frame_walk", "roots", "player", "clip_events"), &Avm1Native::enter_frame_walk);
	ClassDB::bind_method(D_METHOD("advance_walk_levels", "roots"), &Avm1Native::advance_walk_levels);
	ClassDB::bind_method(D_METHOD("set_enter_fast", "on"), &Avm1Native::set_enter_fast);
	ClassDB::bind_method(D_METHOD("set_skip_same", "on"), &Avm1Native::set_skip_same);
	ClassDB::bind_method(D_METHOD("set_enter_index", "on"), &Avm1Native::set_enter_index);
	ClassDB::bind_method(D_METHOD("enter_index_visited"), &Avm1Native::enter_index_visited);
}

Avm1Native::Avm1Native() {}

Avm1Native::~Avm1Native() {
	delete vm;
	vm = nullptr;
	free_enter_plan();
}

static uint64_t oid(const Variant &v) {
	if (v.get_type() != Variant::OBJECT) return 0;
	ObjectID id = v.operator ObjectID();
	return (uint64_t)id;
}

static bool check_raw(const Variant &obj) {
	Variant f = 1.5;
	Variant i = (int64_t)-7;
	Variant b = true;
	Variant n;
	Variant s = String("x");
	if (*reinterpret_cast<const int32_t *>(&f) != Variant::FLOAT) return false;
	if (*reinterpret_cast<const int32_t *>(&i) != Variant::INT) return false;
	if (*reinterpret_cast<const int32_t *>(&b) != Variant::BOOL) return false;
	if (*reinterpret_cast<const int32_t *>(&n) != Variant::NIL) return false;
	if (*reinterpret_cast<const int32_t *>(&s) != Variant::STRING) return false;
	if (*reinterpret_cast<const int32_t *>(&obj) != Variant::OBJECT) return false;
	if (*reinterpret_cast<const double *>(reinterpret_cast<const uint8_t *>(&f) + 8) != 1.5) return false;
	if (*reinterpret_cast<const int64_t *>(reinterpret_cast<const uint8_t *>(&i) + 8) != -7) return false;
	if (*reinterpret_cast<const bool *>(reinterpret_cast<const uint8_t *>(&b) + 8) != true) return false;
	ObjectID id = obj;
	if (*reinterpret_cast<const uint64_t *>(reinterpret_cast<const uint8_t *>(&obj) + 8) != (uint64_t)id) return false;
	return true;
}

bool Avm1Native::setup(Object *p_vm, const Dictionary &cfg) {
	if (!S) {
		S = new Names();
		g_kc = new KEntry[1 << KBITS];
		g_oc = new OEntry[1 << OBITS];
		g_script_kinds = new std::unordered_map<uint64_t, std::pair<uint8_t, uint8_t>>();
		Ref<RefCounted> m;
		m.instantiate();
		g_missing = new Variant(m);
		ObjectID mid = *g_missing;
		g_missing_id = (uint64_t)mid;
		g_sid.obj = oid(cfg.get("AsObject", Variant()));
		g_sid.arr = oid(cfg.get("AsArray", Variant()));
		g_sid.fn = oid(cfg.get("AsFunction", Variant()));
		g_sid.sup = oid(cfg.get("AsSuper", Variant()));
		g_sid.clip = oid(cfg.get("AsClip", Variant()));
		g_sid.sprite = oid(cfg.get("GfxSprite", Variant()));
		g_sid.text = oid(cfg.get("GfxTextField", Variant()));
		g_sid.disp = oid(cfg.get("GfxDisplayObject", Variant()));
		Variant nv = cfg.get("NULL", Variant());
		g_null_id = oid(nv);
		g_raw = check_raw(nv);
		if (!g_raw) UtilityFunctions::push_warning("[avm1] native core: Variant layout check failed, using the API");
	}
	delete vm;
	vm = new Vm();
	vm->vmv = Variant(p_vm);
	vm->null_v = cfg.get("NULL", Variant());
	vm->s_obj = cfg.get("AsObject", Variant());
	vm->s_arr = cfg.get("AsArray", Variant());
	vm->s_fn = cfg.get("AsFunction", Variant());
	vm->s_super = cfg.get("AsSuper", Variant());
	bool ok = false;
	vm->global = vm->vmv.get_named("global", ok);
	vm->object_proto = vm->vmv.get_named("object_proto", ok);
	vm->function_proto = vm->vmv.get_named("function_proto", ok);
	vm->array_proto = vm->vmv.get_named("array_proto", ok);
	vm->string_proto = vm->vmv.get_named("string_proto", ok);
	vm->number_proto = vm->vmv.get_named("number_proto", ok);
	vm->boolean_proto = vm->vmv.get_named("boolean_proto", ok);
	vm->host = vm->vmv.get_named("host", ok);
	vm->rng = vm->vmv.get_named("rng", ok);
	vm->start_msec = (int64_t)vm->vmv.get_named("start_msec", ok);
	vm->cur_movie = vm->vmv.get_named("cur_movie", ok);
	return g_raw;
}

void Avm1Native::run_timeline(const Array &ops, const Variant &target, const Variant &movie) {
	ST(1998);
	if (vm) vm->run_timeline(ops, target, movie);
}

Variant Avm1Native::call_function(const Variant &fn, const Variant &this_obj, const Array &args, const Variant &home) {
	ST(1998);
	return vm ? vm->call_function(fn, this_obj, args, home) : Variant();
}

Variant Avm1Native::construct(const Variant &ctor, const Array &args) {
	ST(1998);
	return vm ? vm->construct(ctor, args) : Variant();
}

Variant Avm1Native::call_method_on(const Variant &obj, const String &name, const Array &args) {
	ST(1998);
	return vm ? vm->call_method_on(obj, name, args) : Variant();
}

// GfxPlayer._enter_frame over every level (CPU round 10-26): the same walk (removed clips skipped, each clip's
// onEnterFrame looked up as AsClip.get_member does, then its clip events, then a snapshot of its children), with
// the member lookup here; the calls go back to GDScript (GfxPlayer._enter_call / _enter_events) in walk order.
namespace {
struct EnterNames {
	StringName removed = StringName("removed"), as_obj = StringName("as_obj"), children = StringName("children"),
			enter_call = StringName("_enter_call"), enter_events = StringName("_enter_events"), script = StringName("script"),
			playing = StringName("playing"), advance_frame = StringName("advance_frame");
	String on_enter = String("onEnterFrame");
	Variant on_enter_v = Variant(String("onEnterFrame"));
};
EnterNames *EN = nullptr;
}  // namespace

static void enter_walk(avm1::Vm *vm, const Variant &c, Object *player, const Dictionary &clip_events, uint64_t sprite_sid,
		int depth) {
	bool ok = false;
	if ((bool)c.get_named(EN->removed, ok)) return;
	Variant ao = c.get_named(EN->as_obj, ok);
	if (avm1::is_obj(ao)) {
		Variant f = vm->get_member(ao, EN->on_enter, Variant());
		if (avm1::kind(f) == avm1::K_FN) player->call(EN->enter_call, c, f);
	}
	if (!clip_events.is_empty() && clip_events.has(c)) player->call(EN->enter_events, c);
	if (depth > 256) return;
	Array ch = c.get_named(EN->children, ok);
	ch = ch.duplicate();
	for (int64_t i = 0; i < ch.size(); i++) {
		Variant k = ch[i];
		if (k.get_type() != Variant::OBJECT) continue;
		Variant s = k.get_named(EN->script, ok);
		if (oid(s) != sprite_sid) continue;   // (GfxSprite has no subclasses)
		if ((bool)k.get_named(EN->removed, ok)) continue;
		enter_walk(vm, k, player, clip_events, sprite_sid, depth + 1);
	}
}

// Perf round 72 on High (7): the same walk with the onEnterFrame lookup done here end to end. The old walk's lookup
// (Vm::get_member -> clip_get_fast) called GfxSprite.child_by_name in GDScript for every clip of every movie frame
// (AS2 finds a child clip named like the member before the prototype chain): ~4 us a clip, most of the weapon HUD's
// 0.64 ms walk. Here the clip's children's names are compared in C++ (child_by_name's loop: the first child whose
// `name` equals "onEnterFrame"; as_object_of it), then the prototype chain as before: the same value, the same calls in
// the same order. The children test reads the cached display kind instead of `script` per child (GfxSprite has no
// subclasses). QC_ENTER_FAST=0: the old walk.
static Variant enter_lookup(avm1::Vm *vm, const Variant &c, const Array &c_children, const Variant &ao) {
	uint8_t k = avm1::kind(ao);
	if (k != avm1::K_CLIP) return vm->get_member(ao, EN->on_enter, Variant());
	Variant out;
	if (avm1::dget(avm1::props_of(ao), EN->on_enter_v, out)) return out;   // (AsClip's own props first)
	Variant tgt = avm1::field(ao, avm1::S->target);
	if (avm1::gd_null(tgt)) return vm->get_member_base(ao, EN->on_enter, Variant());
	if (avm1::dkind(tgt) == avm1::D_SPRITE) {
		bool ok = false;
		// (the clip's own AsClip targets the clip: its children array is the one the walk has just read)
		Array ch = avm1::vid(tgt) == avm1::vid(c) ? c_children : (Array)tgt.get_named(avm1::S->children, ok);
		for (int64_t i = 0; i < ch.size(); i++) {
			const Variant &cc = ch[i];
			String nm = cc.get_named(avm1::S->name, ok);
			if (nm == EN->on_enter) return vm->as_object_of(cc);   // (a child clip named onEnterFrame)
		}
	}
	// (onEnterFrame is no display property, no text / transform name: clip_get_fast ends on the prototype chain)
	return vm->get_member_base(ao, EN->on_enter, Variant());
}

// `checked`: the caller has just read `removed` (false), as the old walk read it twice
static void enter_walk_fast(avm1::Vm *vm, const Variant &c, Object *player, const Dictionary &clip_events, int depth,
		bool checked) {
	bool ok = false;
	if (!checked && (bool)c.get_named(EN->removed, ok)) return;
	Variant ao = c.get_named(EN->as_obj, ok);
	Array ch = c.get_named(EN->children, ok);
	if (avm1::is_obj(ao)) {
		Variant f = enter_lookup(vm, c, ch, ao);
		if (avm1::kind(f) == avm1::K_FN) {
			player->call(EN->enter_call, c, f);
			ch = c.get_named(EN->children, ok);   // (read again after a call, as the old walk read it then)
		}
	}
	if (!clip_events.is_empty() && clip_events.has(c)) {
		player->call(EN->enter_events, c);
		ch = c.get_named(EN->children, ok);
	}
	if (depth > 256) return;
	ch = ch.duplicate();
	for (int64_t i = 0; i < ch.size(); i++) {
		Variant k = ch[i];
		if (k.get_type() != Variant::OBJECT) continue;
		if (avm1::dkind(k) != avm1::D_SPRITE) continue;
		if ((bool)k.get_named(EN->removed, ok)) continue;
		enter_walk_fast(vm, k, player, clip_events, depth + 1, true);
	}
}


// Perf round 72 on High (8): the onEnterFrame index. The frame walk (enter_walk_fast) visits every clip of every movie
// frame to look its onEnterFrame up (hud.gfx: 137 clips, 2 handlers). This walk is the same walk, the same calls in the
// same order, with the subtrees that hold nothing to call left out. Per clip it keeps what the last walk saw: whether
// the clip itself had something to call (its lookup gave a function, or it has clip events), its children's ids and
// their subtree generations (GfxSprite.sub_gen: bumped on every display-list change in a subtree), and which children's
// subtrees hold something to call. A subtree is left out only when nothing it depends on can have moved since:
//  * what a lookup finds: a member named onEnterFrame set / deleted anywhere, any __proto__ or class prototype change, a
//    clip's AS object made, a display object (re)named onEnterFrame, clip events attached / forgotten all bump the VM's
//    enter_epoch (avm1.gd); while it holds, every lookup gives what it gave. Any bump during a walk (a handler did it)
//    drops the index for the rest of that walk: from there on every clip is visited exactly as before.
//  * the tree below it: its sub_gen. A clip whose sub_gen moved has its children re-read and compared one by one (new
//    ones visited in full; unchanged ones skipped or followed by what they held).
// The snapshots are the walk's own (each visited clip's children read and duplicated after its calls, as before), so a
// later sibling removed by a handler is skipped and one added is visited exactly as the plain walk does. An addProperty
// accessor named onEnterFrame (its getter runs on every lookup) turns the index off for the VM (enter_noindex).
// QC_ENTER_INDEX=0: the plain walk.
struct EnterNode {
	int64_t gen = -1;                    // the clip's sub_gen when its children were last read
	bool self = false;                   // its lookup gave a function / it has clip events (when visited)
	std::vector<uint64_t> ids;           // its children (the snapshot), 0: not a live sprite
	std::vector<int64_t> gens;           // their sub_gen when visited / checked
	std::vector<std::pair<int, std::unique_ptr<EnterNode>>> kids;   // snapshot index -> a child holding a call
};

struct EnterPlan {
	uint64_t player = 0;
	int64_t epoch = -1;
	EnterNode top;                       // the levels as a node (ids / gens / kids of the roots)
	bool valid = false;
};

struct EnterIdx {
	avm1::Vm *vm = nullptr;
	Object *player = nullptr;
	const Dictionary *ev = nullptr;
	int64_t epoch0 = 0;
	bool lost = false;                   // the epoch moved during this walk: no index from here on
	int64_t visited = 0;
	StringName sub_gen = StringName("sub_gen"), epoch = StringName("enter_epoch");
	int64_t read_epoch() {
		bool ok = false;
		Variant e = vm->vmv.get_named(epoch, ok);
		return ok && e.get_type() == Variant::INT ? (int64_t)e : -1;
	}
	void check() {
		if (!lost && read_epoch() != epoch0) lost = true;
	}
	int64_t gen_of(const Variant &c) {
		bool ok = false;
		Variant g = c.get_named(sub_gen, ok);
		return ok && g.get_type() == Variant::INT ? (int64_t)g : -2;
	}
};

static bool enter_idx_children(EnterIdx &w, const Array &snap, int depth, bool checked, EnterNode *old, EnterNode &node);

// One clip: as enter_walk_fast; `slot` holds the clip's node from the last walk (or null) and gets its new one (null:
// nothing to call in the subtree). Returns whether the subtree holds a call.
static bool enter_idx_visit(EnterIdx &w, const Variant &c, int depth, bool checked, std::unique_ptr<EnterNode> &slot) {
	bool ok = false;
	if (!checked && (bool)c.get_named(EN->removed, ok)) {
		slot.reset();
		return false;
	}
	w.visited++;
	EnterNode *old = w.lost ? nullptr : slot.get();
	int64_t gen = w.gen_of(c);
	bool same = old != nullptr && old->gen == gen && gen >= 0;
	auto node = std::make_unique<EnterNode>();
	node->gen = gen;
	Array ch;
	if (same && !old->self) {
		// nothing to call here (the lookup gives what it gave: no function; no clip events), children as they were
		ch = c.get_named(EN->children, ok);
	} else {
		Variant ao = c.get_named(EN->as_obj, ok);
		ch = c.get_named(EN->children, ok);
		if (avm1::is_obj(ao)) {
			Variant f = enter_lookup(w.vm, c, ch, ao);
			if (avm1::kind(f) == avm1::K_FN) {
				node->self = true;
				w.player->call(EN->enter_call, c, f);
				ch = c.get_named(EN->children, ok);
				w.check();
			}
		}
		if (!w.ev->is_empty() && w.ev->has(c)) {
			node->self = true;
			w.player->call(EN->enter_events, c);
			ch = c.get_named(EN->children, ok);
			w.check();
		}
		if (node->self && !w.lost && w.gen_of(c) != gen) {
			same = false;   // (its own call changed its subtree: the children are compared one by one)
			node->gen = -1;
		}
	}
	if (depth > 256) {
		bool any = node->self;
		if (any) slot = std::move(node);
		else slot.reset();
		return any;
	}
	Array snap = ch.duplicate();
	bool any = enter_idx_children(w, snap, depth, true, same ? old : (w.lost ? nullptr : old), *node);
	any = any || node->self;
	if (any) slot = std::move(node);
	else slot.reset();
	return any;
}

// The children loop of a visited clip (or the levels: checked false): every snapshot entry in order, as the plain
// walk; an entry is left out when it is the same clip with the same sub_gen as last time and held nothing to call.
// `old`: the clip's node from the last walk when its children are the same as then (same sub_gen), else its node when
// they may differ (entries are then matched by id), or null.
static bool enter_idx_children(EnterIdx &w, const Array &snap, int depth, bool checked, EnterNode *old, EnterNode &node) {
	bool ok = false;
	int64_t n = snap.size();
	node.ids.assign((size_t)n, 0);
	node.gens.assign((size_t)n, -1);
	// old entries by id (for children that moved, or a changed list)
	std::unordered_map<uint64_t, int> where;
	bool aligned = old != nullptr && (int64_t)old->ids.size() == n;
	if (old != nullptr) {
		for (size_t i = 0; i < old->ids.size(); i++)
			if (old->ids[i] != 0) where[old->ids[i]] = (int)i;
	}
	std::unordered_map<int, EnterNode *> kid_at;
	if (old != nullptr)
		for (auto &kv : old->kids) kid_at[kv.first] = kv.second.get();
	bool any = false;
	for (int64_t i = 0; i < n; i++) {
		const Variant &k = snap[i];
		if (k.get_type() != Variant::OBJECT) continue;
		if (avm1::dkind(k) != avm1::D_SPRITE) continue;
		if (checked && (bool)k.get_named(EN->removed, ok)) continue;
		uint64_t id = oid(k);
		node.ids[(size_t)i] = id;
		int64_t kg = w.gen_of(k);
		node.gens[(size_t)i] = kg;
		int oi = -1;
		if (old != nullptr && !w.lost) {
			if (aligned && old->ids[(size_t)i] == id) oi = (int)i;
			else {
				auto it = where.find(id);
				if (it != where.end()) oi = it->second;
			}
		}
		std::unique_ptr<EnterNode> kslot;
		if (oi >= 0) {
			auto it = kid_at.find(oi);
			if (it == kid_at.end()) {
				if (old->gens[(size_t)oi] == kg && kg >= 0) continue;   // the same subtree, nothing to call in it
			} else {
				// (take the child's node over: it is used once)
				for (auto &kv : old->kids)
					if (kv.first == oi && kv.second) {
						kslot = std::move(kv.second);
						break;
					}
			}
		}
		if (enter_idx_visit(w, k, depth + 1, checked, kslot)) {
			node.kids.emplace_back((int)i, std::move(kslot));
			any = true;
		}
	}
	return any;
}

static bool g_enter_index_init = false;
static bool g_enter_index = true;

// The indexed walk over the levels; false: not usable here (the plain walk runs).
static bool enter_walk_indexed(avm1::Vm *vm, void *&plan_p, const Array &roots, Object *player, const Dictionary &clip_events,
		int64_t *visited) {
	bool ok = false;
	Variant nx = vm->vmv.get_named(StringName("enter_noindex"), ok);
	if (!ok || (bool)nx) return false;
	EnterIdx w;
	w.vm = vm;
	w.player = player;
	w.ev = &clip_events;
	w.epoch0 = w.read_epoch();
	if (w.epoch0 < 0) return false;
	if (plan_p == nullptr) plan_p = new EnterPlan();
	EnterPlan &plan = *static_cast<EnterPlan *>(plan_p);
	uint64_t pid = (uint64_t)player->get_instance_id();
	bool usable = plan.valid && plan.player == pid && plan.epoch == w.epoch0;
	EnterNode top;
	top.gen = 0;
	// the levels: as the plain walk (each root checked for `removed` by its visit)
	int64_t n = roots.size();
	top.ids.assign((size_t)n, 0);
	top.gens.assign((size_t)n, -1);
	EnterNode *old = usable ? &plan.top : nullptr;
	for (int64_t i = 0; i < n; i++) {
		const Variant &r = roots[i];
		std::unique_ptr<EnterNode> slot;
		uint64_t id = oid(r);
		top.ids[(size_t)i] = id;
		int64_t rg = r.get_type() == Variant::OBJECT ? w.gen_of(r) : -2;
		top.gens[(size_t)i] = rg;
		if (old != nullptr && !w.lost && (int64_t)old->ids.size() == n && old->ids[(size_t)i] == id) {
			bool kid = false;
			for (auto &kv : old->kids)
				if (kv.first == (int)i && kv.second) {
					slot = std::move(kv.second);
					kid = true;
					break;
				}
			if (!kid && old->gens[(size_t)i] == rg && rg >= 0) continue;   // (nothing to call on this level)
		}
		if (r.get_type() != Variant::OBJECT) continue;
		if (enter_idx_visit(w, r, 0, false, slot)) top.kids.emplace_back((int)i, std::move(slot));
	}
	plan.player = pid;
	plan.epoch = w.epoch0;
	plan.valid = !w.lost && w.read_epoch() == w.epoch0;
	plan.top = std::move(top);
	if (visited) *visited += w.visited;
	return true;
}

static bool g_enter_fast_init = false;
static bool g_enter_fast = true;

void Avm1Native::enter_frame_walk(const Array &roots, Object *player, const Dictionary &clip_events) {
	if (!vm || player == nullptr) return;
	if (EN == nullptr) EN = new EnterNames();
	if (!g_enter_fast_init) {
		g_enter_fast_init = true;
		g_enter_fast = OS::get_singleton()->get_environment("QC_ENTER_FAST") != "0";
	}
	if (!g_enter_index_init) {
		g_enter_index_init = true;
		g_enter_index = OS::get_singleton()->get_environment("QC_ENTER_INDEX") != "0";
	}
	if (g_enter_fast && g_enter_index && enter_walk_indexed(vm, enter_plan, roots, player, clip_events, &enter_visited)) return;
	if (g_enter_fast) {
		for (int64_t i = 0; i < roots.size(); i++) enter_walk_fast(vm, roots[i], player, clip_events, 0, false);
		return;
	}
	for (int64_t i = 0; i < roots.size(); i++) enter_walk(vm, roots[i], player, clip_events, avm1::g_sid.sprite, 0);
}

// GfxPlayer._advance over every level (perf round 72 on High (7)): the same walk (removed clips skipped, the clip's
// advance_frame, then a snapshot of its children, the GfxSprite ones walked), with advance_frame called only when its
// own test (playing and total > 1 and cur >= 0) holds: otherwise it does nothing. QC_ADVANCE_NATIVE=0: GDScript.
static void advance_walk(const Variant &c, int depth) {
	bool ok = false;
	if ((bool)c.get_named(EN->removed, ok)) return;
	if ((bool)c.get_named(EN->playing, ok) && (int64_t)c.get_named(avm1::S->total, ok) > 1 &&
			(int64_t)c.get_named(avm1::S->cur, ok) >= 0) {
		Variant w = c;
		w.call(EN->advance_frame);
	}
	if (depth > 256) return;
	Array ch = c.get_named(EN->children, ok);
	ch = ch.duplicate();
	for (int64_t i = 0; i < ch.size(); i++) {
		const Variant &k = ch[i];
		if (k.get_type() != Variant::OBJECT) continue;
		if (avm1::dkind(k) != avm1::D_SPRITE) continue;
		advance_walk(k, depth + 1);
	}
}

void Avm1Native::free_enter_plan() {
	if (enter_plan != nullptr) {
		delete static_cast<EnterPlan *>(enter_plan);
		enter_plan = nullptr;
	}
}

void Avm1Native::set_enter_index(bool on) {
	g_enter_index_init = true;
	g_enter_index = on;
	if (!on) free_enter_plan();
}

int64_t Avm1Native::enter_index_visited() {
	return enter_visited;
}

void Avm1Native::set_skip_same(bool on) {
	avm1::set_skip_same_flag(on);
}

void Avm1Native::set_enter_fast(bool on) {
	g_enter_fast_init = true;
	g_enter_fast = on;
}

void Avm1Native::advance_walk_levels(const Array &roots) {
	if (EN == nullptr) EN = new EnterNames();
	for (int64_t i = 0; i < roots.size(); i++) advance_walk(roots[i], 0);
}

void Avm1Native::reset_steps() {
	if (vm) vm->steps = 0;
}

void Avm1Native::set_profile(int mode) {
	// 0 off; 1 the call-out / function profile and the sampler; 2 the sampler alone (no per-call key strings)
	if (!vm) return;
	vm->prof = mode == 1;
	vm->prof_map.clear();
	sampling(mode != 0);
}

Dictionary Avm1Native::stats() {
	Dictionary d;
	if (vm) {
		d["ops"] = vm->n_ops;
		d["calls"] = vm->n_calls;
		d["gd_calls"] = vm->n_gd;
		d["blocks"] = (int64_t)vm->blocks.size();
		d["raw"] = g_raw;
		Dictionary p;
		for (auto &kv : vm->prof_map) {
			Array e;
			e.append(kv.second.n);
			e.append(kv.second.us);
			e.append(kv.second.excl);
			p[String(kv.first.c_str())] = e;
		}
		d["profile"] = p;
		Dictionary h;
		if (g_hist)
			for (int i = 0; i < NSTATES; i++)
				if (g_hist[i].load() > 0) h[i] = g_hist[i].load();
		d["samples"] = h;
	}
	return d;
}

void Avm1Native::flush_object_cache() {
	if (g_oc == nullptr) return;
	for (int i = 0; i < (1 << OBITS); i++) {
		OEntry &e = g_oc[i];
		e.id = 0;
		e.have = 0;
		e.props = Variant();
		e.acc = Variant();
		e.de = Variant();
		e.ro = Variant();
		e.items = Variant();
	}
}

Dictionary Avm1Native::mem_stats() {
	Dictionary d;
	d["vms"] = g_live_vm.load();
	d["activations"] = g_live_act.load();
	d["scopes"] = g_live_scope.load();
	d["functions"] = g_live_fn.load();
	d["blocks"] = g_live_block.load();
	d["insns"] = g_live_insn.load();
	d["block_bytes"] = g_live_insn.load() * (int64_t)sizeof(Insn);
	// memory round 4 (11-01): this library's whole C++ heap (the core, the streamer tree, the render helpers)
	d["heap_bytes"] = qc_heap_bytes();
	d["heap_allocs"] = qc_heap_allocs();
	return d;
}

void Avm1Native::clear_stats() {
	if (vm) vm->n_ops = vm->n_calls = vm->n_gd = 0;
}
