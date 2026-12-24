// -- the fast interpreter (VM perf round, 11-09); included by ysc_vm_native.cpp -------------------
// run()'s semantics exactly (the same budget, instruction counts, failures and their pcs, stack contents), with the
// stack worked on through a raw pointer and a count (written back to the thread before anything else can see it), a
// thread's own stack / statics and the globals read and written in place, and threaded dispatch (computed goto) on
// GCC / Clang (the headset's NDK build); MSVC dispatches with a switch. QC_OLD_VM_RUN=1 runs run().
#if defined(__GNUC__) || defined(__clang__)
#define YSC_THREADED 1
#else
#define YSC_THREADED 0
#endif

#define YSC_OPS(X) \
	X(NOP) X(IADD) X(ISUB) X(IMUL) X(IDIV) X(IMOD) X(INOT) X(INEG) X(IEQ) X(INE) X(IGT) X(IGE) X(ILT) X(ILE) \
	X(FADD) X(FSUB) X(FMUL) X(FDIV) X(FMOD) X(FNEG) X(FEQ) X(FNE) X(FGT) X(FGE) X(FLT) X(FLE) \
	X(VADD) X(VSUB) X(VMUL) X(VDIV) X(VNEG) X(IAND) X(IOR) X(IXOR) X(I2F) X(F2I) X(F2V) \
	X(PUSH_CONST_U8) X(PUSH_CONST_U8_U8) X(PUSH_CONST_U8_U8_U8) X(PUSH_CONST_U32) X(PUSH_CONST_F) X(DUP) X(DROP) \
	X(NATIVE) X(ENTER) X(LEAVE) X(LOAD) X(STORE) X(STORE_REV) X(LOAD_N) X(STORE_N) \
	X(ARRAY_U8) X(ARRAY_U8_LOAD) X(ARRAY_U8_STORE) X(LOCAL_U8) X(LOCAL_U8_LOAD) X(LOCAL_U8_STORE) \
	X(STATIC_U8) X(STATIC_U8_LOAD) X(STATIC_U8_STORE) X(IADD_U8) X(IMUL_U8) X(IOFFSET) \
	X(IOFFSET_U8) X(IOFFSET_U8_LOAD) X(IOFFSET_U8_STORE) X(PUSH_CONST_S16) X(IADD_S16) X(IMUL_S16) \
	X(IOFFSET_S16) X(IOFFSET_S16_LOAD) X(IOFFSET_S16_STORE) X(ARRAY_U16) X(ARRAY_U16_LOAD) X(ARRAY_U16_STORE) \
	X(LOCAL_U16) X(LOCAL_U16_LOAD) X(LOCAL_U16_STORE) X(STATIC_U16) X(STATIC_U16_LOAD) X(STATIC_U16_STORE) \
	X(GLOBAL_U16) X(GLOBAL_U16_LOAD) X(GLOBAL_U16_STORE) X(J) X(JZ) X(IEQ_JZ) X(INE_JZ) X(IGT_JZ) X(IGE_JZ) X(ILT_JZ) X(ILE_JZ) \
	X(CALL) X(STATIC_U24) X(STATIC_U24_LOAD) X(STATIC_U24_STORE) X(GLOBAL_U24) X(GLOBAL_U24_LOAD) X(GLOBAL_U24_STORE) \
	X(PUSH_CONST_U24) X(SWITCH) X(STRING) X(STRINGHASH) X(TEXT_LABEL_ASSIGN_STRING) X(TEXT_LABEL_ASSIGN_INT) \
	X(TEXT_LABEL_APPEND_STRING) X(TEXT_LABEL_APPEND_INT) X(TEXT_LABEL_COPY) X(CATCH) X(THROW) X(CALLINDIRECT) \
	X(PUSH_CONST_M1) X(PUSH_CONST_0) X(PUSH_CONST_1) X(PUSH_CONST_2) X(PUSH_CONST_3) X(PUSH_CONST_4) X(PUSH_CONST_5) \
	X(PUSH_CONST_6) X(PUSH_CONST_7) X(PUSH_CONST_FM1) X(PUSH_CONST_F0) X(PUSH_CONST_F1) X(PUSH_CONST_F2) X(PUSH_CONST_F3) \
	X(PUSH_CONST_F4) X(PUSH_CONST_F5) X(PUSH_CONST_F6) X(PUSH_CONST_F7) X(IS_BIT_SET)

namespace {
#define YSC_COUNT_ONE(o) +1
static_assert(0 YSC_OPS(YSC_COUNT_ONE) == OP_COUNT, "YSC_OPS lists every opcode");
#undef YSC_COUNT_ONE
}  // namespace

template <bool TRACE>
void YscVmNative::run_fast(Thread *t) {
	Program *prog = t->prog;
	const uint8_t *code = prog->code.data();
	const uint32_t size = (uint32_t)prog->code.size();
	VStack &stk = t->stack;
	std::vector<uint64_t> &statics = t->statics;
	const uint64_t stack_space = STACK | (uint64_t)t->tid;
	const uint64_t static_space = STATICS | (uint64_t)t->tid;
	const uint64_t stack_base = stack_space << 32;
	const uint64_t static_base = static_space << 32;
	uint32_t pc = t->pc;
	int64_t budget = slice_budget;
	int64_t count = 0;
	uint8_t op = 0;
	const bool tracing = TRACE && t->prog->name == trace_std;
	(void)tracing;

	uint64_t *S = stk.data();
	size_t n = stk.n;
	size_t cap = stk.capacity();

#define SYNC() (stk.n = n)
#define RELOAD() (S = stk.data(), n = stk.n, cap = stk.capacity())
#define ROOM(k) if (n + (k) > cap) { SYNC(); stk.grow(n + (k)); S = stk.data(); cap = stk.capacity(); }
#define PUSH(v) do { uint64_t _v = (v); ROOM(1); S[n++] = _v; } while (0)
#define POPV() (S[--n])
#define FAIL(msg) do { t->pc = pc; SYNC(); fail(t, msg); goto out; } while (0)
#define NEED(k) if (n < (size_t)(k)) FAIL("stack underflow")
#define U8(o) (code[pc + (o)])
#define U16(o) ((uint32_t)code[pc + (o)] | ((uint32_t)code[pc + (o) + 1] << 8))
#define S16(o) ((int32_t)(int16_t)U16(o))
#define U24(o) ((uint32_t)code[pc + (o)] | ((uint32_t)code[pc + (o) + 1] << 8) | ((uint32_t)code[pc + (o) + 2] << 16))
// run()'s memory access is load() / store() through resolve(); here this thread's stack and statics and the globals
// in place (the same bounds), anything else through load() / store() (a failure there leaves t->pc as run() does and
// the op finishes as in run())
#define LOADP(p, outv) do { \
		uint64_t _p = (p); uint64_t _sp = _p >> 32; size_t _i = (size_t)((_p & 0xFFFFFFFFULL) >> 3); \
		if (!(_p & 7) && _sp == stack_space && _i < n) outv = S[_i]; \
		else if (!(_p & 7) && _sp == static_space && _i < statics.size()) outv = statics[_i]; \
		else if (!(_p & 7) && _sp == GLOBALS) { if (_i >= globals.size()) globals.resize(_i + 1, 0); outv = globals[_i]; } \
		else { SYNC(); outv = load(t, _p); } \
	} while (0)
#define STOREP(p, val) do { \
		uint64_t _p = (p); uint64_t _v = (val); uint64_t _sp = _p >> 32; size_t _i = (size_t)((_p & 0xFFFFFFFFULL) >> 3); \
		if (!(_p & 7) && _sp == stack_space && _i < n) S[_i] = _v; \
		else if (!(_p & 7) && _sp == static_space && _i < statics.size()) statics[_i] = _v; \
		else if (!(_p & 7) && _sp == GLOBALS) { \
			if (_i >= globals.size()) globals.resize(_i + 1, 0); \
			if (watching && globals[_i] != _v && watched(_i)) { SYNC(); watch_hit(t, _i, globals[_i], _v, pc); } \
			globals[_i] = _v; \
		} else { SYNC(); store(t, _p, _v, pc); } \
	} while (0)
#define CHECK_STATE() if (t->state != RUNNING) goto out

#if YSC_THREADED
	static void *tbl[256];
	static bool tbl_ready = false;
	if (!tbl_ready) {
		for (int k = 0; k < 256; k++) tbl[k] = &&L_DEFAULT;
#define YSC_TBL(o) tbl[o] = &&L_##o;
		YSC_OPS(YSC_TBL)
#undef YSC_TBL
		tbl_ready = true;
	}
#define CASE(o) L_##o:
#define DEFAULT_CASE L_DEFAULT:
#define NEXT goto dispatch
#else
#define CASE(o) case o:
#define DEFAULT_CASE default:
#define NEXT continue
#endif

#if YSC_THREADED
dispatch:
	if (--budget < 0) goto out;  // resume next frame
	if (TRACE && tracing && trace.size() < trace_limit) trace.push_back((int64_t)pc);
	if (pc >= size) {
		t->state = KILLED;  // falling off the end returns from the root
		goto out;
	}
	count++;
	op = code[pc];
	goto *tbl[op];
	{
#else
	for (;;) {
		if (--budget < 0) goto out;  // resume next frame
		if (TRACE && tracing && trace.size() < trace_limit) trace.push_back((int64_t)pc);
		if (pc >= size) {
			t->state = KILLED;  // falling off the end returns from the root
			goto out;
		}
		count++;
		op = code[pc];
		switch (op) {
#endif
		CASE(NOP) pc += 1; NEXT;
		CASE(IADD) CASE(ISUB) CASE(IMUL) CASE(IAND) CASE(IOR) CASE(IXOR) {
			NEED(2);
			uint64_t y = S[n - 1], x = S[n - 2];
			int kind = op == IADD ? 0 : op == ISUB ? 1 : op == IMUL ? 2 : op == IAND ? 3 : op == IOR ? 4 : 5;
			n -= 1;
			S[n - 1] = from_int(iarith(x, y, kind));
			pc += 1;
			NEXT;
		}
		CASE(IDIV) CASE(IMOD) {
			NEED(2);
			int64_t y = ival(S[n - 1]);
			int64_t x = ival(S[n - 2]);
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
			n -= 1;
			S[n - 1] = from_int(wrap32(r));
			pc += 1;
			NEXT;
		}
		CASE(INOT) { NEED(1); S[n - 1] = ival(S[n - 1]) == 0 ? 1 : 0; pc += 1; NEXT; }
		CASE(INEG) { NEED(1); S[n - 1] = from_int(wrap32(-ival(S[n - 1]))); pc += 1; NEXT; }
		CASE(IEQ) CASE(INE) CASE(IGT) CASE(IGE) CASE(ILT) CASE(ILE) {
			NEED(2);
			int64_t y = ival(S[n - 1]);
			int64_t x = ival(S[n - 2]);
			bool r = op == IEQ ? x == y : op == INE ? x != y : op == IGT ? x > y : op == IGE ? x >= y : op == ILT ? x < y : x <= y;
			n -= 1;
			S[n - 1] = r ? 1 : 0;
			pc += 1;
			NEXT;
		}
		CASE(FADD) CASE(FSUB) CASE(FMUL) CASE(FDIV) CASE(FMOD) {
			NEED(2);
			float y = fval(S[n - 1]);
			float x = fval(S[n - 2]);
			float r;
			if (op == FADD) r = x + y;
			else if (op == FSUB) r = x - y;
			else if (op == FMUL) r = x * y;
			else if (op == FDIV) r = y == 0.0f ? (x != 0.0f ? std::copysign(INFINITY, x) : NAN) : x / y;
			else r = y != 0.0f ? std::fmod(x, y) : 0.0f;
			n -= 1;
			S[n - 1] = from_float(r);
			pc += 1;
			NEXT;
		}
		CASE(FNEG) { NEED(1); float x = fval(S[n - 1]); S[n - 1] = from_float(-x); pc += 1; NEXT; }
		CASE(FEQ) CASE(FNE) CASE(FGT) CASE(FGE) CASE(FLT) CASE(FLE) {
			NEED(2);
			float y = fval(S[n - 1]);
			float x = fval(S[n - 2]);
			bool r = op == FEQ ? x == y : op == FNE ? x != y : op == FGT ? x > y : op == FGE ? x >= y : op == FLT ? x < y : x <= y;
			n -= 1;
			S[n - 1] = r ? 1 : 0;
			pc += 1;
			NEXT;
		}
		CASE(VADD) CASE(VSUB) CASE(VMUL) CASE(VDIV) {
			NEED(6);
			float y[3], x[3], r[3];
			for (int k = 0; k < 3; k++) {
				y[k] = fval(S[n - 3 + (size_t)k]);
				x[k] = fval(S[n - 6 + (size_t)k]);
			}
			for (int k = 0; k < 3; k++) {
				if (op == VADD) r[k] = x[k] + y[k];
				else if (op == VSUB) r[k] = x[k] - y[k];
				else if (op == VMUL) r[k] = x[k] * y[k];
				else r[k] = y[k] != 0.0f ? x[k] / y[k] : 0.0f;
			}
			for (int k = 0; k < 3; k++) S[n - 6 + (size_t)k] = from_float(r[k]);
			n -= 3;
			pc += 1;
			NEXT;
		}
		CASE(VNEG) {
			NEED(3);
			for (size_t k = n - 3; k < n; k++) S[k] = from_float(-fval(S[k]));
			pc += 1;
			NEXT;
		}
		CASE(I2F) { NEED(1); S[n - 1] = from_float((float)ival(S[n - 1])); pc += 1; NEXT; }
		CASE(F2I) { NEED(1); S[n - 1] = from_int(f2i(fval(S[n - 1]))); pc += 1; NEXT; }
		CASE(F2V) { NEED(1); uint64_t v = S[n - 1]; ROOM(2); S[n] = v; S[n + 1] = v; n += 2; pc += 1; NEXT; }
		CASE(PUSH_CONST_U8) PUSH(U8(1)); pc += 2; NEXT;
		CASE(PUSH_CONST_U8_U8) ROOM(2); S[n] = U8(1); S[n + 1] = U8(2); n += 2; pc += 3; NEXT;
		CASE(PUSH_CONST_U8_U8_U8) ROOM(3); S[n] = U8(1); S[n + 1] = U8(2); S[n + 2] = U8(3); n += 3; pc += 4; NEXT;
		CASE(PUSH_CONST_U32) {
			uint32_t v;
			std::memcpy(&v, code + pc + 1, 4);
			PUSH(from_int(wrap32((int64_t)v)));
			pc += 5;
			NEXT;
		}
		CASE(PUSH_CONST_F) {
			uint32_t v;
			std::memcpy(&v, code + pc + 1, 4);
			PUSH((uint64_t)v);
			pc += 5;
			NEXT;
		}
		CASE(DUP) { NEED(1); uint64_t v = S[n - 1]; PUSH(v); pc += 1; NEXT; }
		CASE(DROP) { NEED(1); n--; pc += 1; NEXT; }
		CASE(NATIVE) {
			int b = U8(1);
			int idx = (U8(2) << 8) | U8(3);
			pc += 4;
			t->pc = pc;
			t->insns += count;
			count = 0;
			SYNC();
			call_native(t, b >> 2, b & 3, idx);
			RELOAD();
			if (t->state != RUNNING) {
				t->pc = pc;
				return;
			}
			NEXT;
		}
		CASE(ENTER) {
			uint32_t argc = U8(1);
			uint32_t frame_size = U16(2);
			uint32_t nlen = U8(4);
			PUSH(t->fp);
			if (n < argc + 2) FAIL("ENTER: stack underflow");
			t->fp = (uint32_t)(n - argc - 2);
			size_t want = (size_t)t->fp + frame_size;
			if (n < want) {
				ROOM(want - n);
				for (size_t k = n; k < want; k++) S[k] = 0;
				n = want;
			}
			pc += 5 + nlen;
			NEXT;
		}
		CASE(LEAVE) {
			uint32_t argc = U8(1), retc = U8(2);
			uint32_t fp = t->fp;
			if (n < (size_t)fp + argc + 2 + retc) FAIL("LEAVE: stack underflow");
			uint64_t ret = S[fp + argc];
			uint64_t old_fp = S[fp + argc + 1];
			std::memmove(S + fp, S + n - retc, sizeof(uint64_t) * retc);
			n = (size_t)fp + retc;
			t->fp = (uint32_t)old_fp;
			if (ret == RET_ROOT) {
				t->state = KILLED;
				t->pc = pc;
				t->insns += count;
				SYNC();
				return;
			}
			pc = (uint32_t)ret;
			NEXT;
		}
		CASE(LOAD) {
			NEED(1);
			uint64_t p = S[n - 1];
			uint64_t v;
			n -= 1;  // (as run(): popped while load() runs)
			LOADP(p, v);
			S[n++] = v;
			pc += 1;
			CHECK_STATE();
			NEXT;
		}
		CASE(STORE) {
			NEED(2);
			uint64_t p = POPV();
			uint64_t v = POPV();
			STOREP(p, v);
			pc += 1;
			CHECK_STATE();
			NEXT;
		}
		CASE(STORE_REV) {
			NEED(2);
			uint64_t v = POPV();
			STOREP(S[n - 1], v);
			pc += 1;
			CHECK_STATE();
			NEXT;
		}
		CASE(LOAD_N) CASE(STORE_N) {
			NEED(2);
			uint64_t p = POPV();
			int64_t cnt = ival(POPV());
			SYNC();
			MemRef mem;
			size_t i;
			if (cnt < 0 || !resolve(t, p, mem, i) || i + (size_t)cnt > mem.size()) FAIL("LOAD_N/STORE_N out of range");
			if (op == LOAD_N) {
				ROOM((size_t)cnt);
				resolve(t, p, mem, i);  // (the view again after the room: a load from this stack)
				for (int64_t k = 0; k < cnt; k++) S[n + (size_t)k] = mem[i + (size_t)k];
				n += (size_t)cnt;
			} else {
				if (n < (size_t)cnt) FAIL("STORE_N: stack underflow");
				size_t from = n - (size_t)cnt;
				for (int64_t k = 0; k < cnt; k++) {
					if (watching && mem.globals && mem[i + (size_t)k] != S[from + (size_t)k] && watched(i + (size_t)k))
						watch_hit(t, i + (size_t)k, mem[i + (size_t)k], S[from + (size_t)k], pc);
					mem[i + (size_t)k] = S[from + (size_t)k];
				}
				n = from;
			}
			pc += 1;
			NEXT;
		}
		CASE(ARRAY_U8) CASE(ARRAY_U8_LOAD) CASE(ARRAY_U8_STORE)
		CASE(ARRAY_U16) CASE(ARRAY_U16_LOAD) CASE(ARRAY_U16_STORE) {
			NEED(2);
			bool wide = op >= ARRAY_U16;
			uint64_t esize = wide ? U16(1) : U8(1);
			uint64_t p = POPV();
			int64_t i = ival(POPV());
			uint64_t cntv;
			LOADP(p, cntv);
			int64_t cnt = ival(cntv);
			if (t->state != RUNNING) goto out;
			if (i < 0 || i >= cnt) FAIL("array index " + std::to_string(i) + " out of range " + std::to_string(cnt));
			uint64_t ep = p + 8 + (uint64_t)i * esize * 8;
			int kind = (op - (wide ? ARRAY_U16 : ARRAY_U8));
			if (kind == 0) PUSH(ep);
			else if (kind == 1) { uint64_t v; LOADP(ep, v); PUSH(v); }
			else { NEED(1); uint64_t v = POPV(); STOREP(ep, v); }
			pc += wide ? 3 : 2;
			CHECK_STATE();
			NEXT;
		}
		CASE(LOCAL_U8) CASE(LOCAL_U16) {
			uint32_t k = op == LOCAL_U8 ? U8(1) : U16(1);
			PUSH(stack_base | ((uint64_t)(t->fp + k) * 8));
			pc += op == LOCAL_U8 ? 2 : 3;
			NEXT;
		}
		CASE(LOCAL_U8_LOAD) CASE(LOCAL_U16_LOAD) {
			uint32_t k = op == LOCAL_U8_LOAD ? U8(1) : U16(1);
			size_t at = (size_t)t->fp + k;
			if (at >= n) FAIL("local out of frame");
			PUSH(S[at]);
			pc += op == LOCAL_U8_LOAD ? 2 : 3;
			NEXT;
		}
		CASE(LOCAL_U8_STORE) CASE(LOCAL_U16_STORE) {
			NEED(1);
			uint32_t k = op == LOCAL_U8_STORE ? U8(1) : U16(1);
			uint64_t v = POPV();
			size_t at = (size_t)t->fp + k;
			if (at >= n) FAIL("local out of frame");
			S[at] = v;
			pc += op == LOCAL_U8_STORE ? 2 : 3;
			NEXT;
		}
		CASE(STATIC_U8) CASE(STATIC_U16) CASE(STATIC_U24) {
			uint32_t k = op == STATIC_U8 ? U8(1) : op == STATIC_U16 ? U16(1) : U24(1);
			PUSH(static_base | ((uint64_t)k * 8));
			pc += op == STATIC_U8 ? 2 : op == STATIC_U16 ? 3 : 4;
			NEXT;
		}
		CASE(STATIC_U8_LOAD) CASE(STATIC_U16_LOAD) CASE(STATIC_U24_LOAD) {
			uint32_t k = op == STATIC_U8_LOAD ? U8(1) : op == STATIC_U16_LOAD ? U16(1) : U24(1);
			if (k >= statics.size()) FAIL("static out of range");
			PUSH(statics[k]);
			pc += op == STATIC_U8_LOAD ? 2 : op == STATIC_U16_LOAD ? 3 : 4;
			NEXT;
		}
		CASE(STATIC_U8_STORE) CASE(STATIC_U16_STORE) CASE(STATIC_U24_STORE) {
			NEED(1);
			uint32_t k = op == STATIC_U8_STORE ? U8(1) : op == STATIC_U16_STORE ? U16(1) : U24(1);
			if (k >= statics.size()) FAIL("static out of range");
			statics[k] = POPV();
			pc += op == STATIC_U8_STORE ? 2 : op == STATIC_U16_STORE ? 3 : 4;
			NEXT;
		}
		CASE(GLOBAL_U16) CASE(GLOBAL_U24) {
			uint32_t k = op == GLOBAL_U16 ? U16(1) : U24(1);
			PUSH((GLOBALS << 32) | ((uint64_t)k * 8));
			pc += op == GLOBAL_U16 ? 3 : 4;
			NEXT;
		}
		CASE(GLOBAL_U16_LOAD) CASE(GLOBAL_U24_LOAD) {
			uint32_t k = op == GLOBAL_U16_LOAD ? U16(1) : U24(1);
			if (k >= globals.size()) globals.resize((size_t)k + 1, 0);
			PUSH(globals[k]);
			pc += op == GLOBAL_U16_LOAD ? 3 : 4;
			NEXT;
		}
		CASE(GLOBAL_U16_STORE) CASE(GLOBAL_U24_STORE) {
			NEED(1);
			uint32_t k = op == GLOBAL_U16_STORE ? U16(1) : U24(1);
			if (k >= globals.size()) globals.resize((size_t)k + 1, 0);
			if (watching && globals[k] != S[n - 1] && watched(k)) { SYNC(); watch_hit(t, k, globals[k], S[n - 1], pc); }
			globals[k] = POPV();
			pc += op == GLOBAL_U16_STORE ? 3 : 4;
			NEXT;
		}
		CASE(IADD_U8) CASE(IMUL_U8) CASE(IADD_S16) CASE(IMUL_S16) {
			NEED(1);
			bool s16 = op == IADD_S16 || op == IMUL_S16;
			int64_t k = s16 ? S16(1) : U8(1);
			bool add = op == IADD_U8 || op == IADD_S16;
			S[n - 1] = from_int(iarith(S[n - 1], from_int(k), add ? 0 : 2));
			pc += s16 ? 3 : 2;
			NEXT;
		}
		CASE(IOFFSET) {
			NEED(2);
			int64_t off = ival(S[n - 1]);
			n -= 1;
			S[n - 1] = S[n - 1] + (uint64_t)(off * 8);
			pc += 1;
			NEXT;
		}
		CASE(IOFFSET_U8) CASE(IOFFSET_U8_LOAD) CASE(IOFFSET_U8_STORE)
		CASE(IOFFSET_S16) CASE(IOFFSET_S16_LOAD) CASE(IOFFSET_S16_STORE) {
			NEED(1);
			bool s16 = op >= IOFFSET_S16;
			int64_t off = s16 ? S16(1) : U8(1);
			uint64_t p = POPV();
			uint64_t ep = p + (uint64_t)(off * 8);
			int kind = op - (s16 ? IOFFSET_S16 : IOFFSET_U8);
			if (kind == 0) PUSH(ep);
			else if (kind == 1) { uint64_t v; LOADP(ep, v); PUSH(v); }
			else { NEED(1); uint64_t v = POPV(); STOREP(ep, v); }
			pc += s16 ? 3 : 2;
			CHECK_STATE();
			NEXT;
		}
		CASE(PUSH_CONST_S16) PUSH(from_int(S16(1))); pc += 3; NEXT;
		CASE(J) pc = (uint32_t)((int64_t)pc + 3 + S16(1)); NEXT;
		CASE(JZ) {
			NEED(1);
			uint64_t v = POPV();
			pc = ival(v) == 0 ? (uint32_t)((int64_t)pc + 3 + S16(1)) : pc + 3;
			NEXT;
		}
		CASE(IEQ_JZ) CASE(INE_JZ) CASE(IGT_JZ) CASE(IGE_JZ) CASE(ILT_JZ) CASE(ILE_JZ) {
			NEED(2);
			int64_t y = ival(S[n - 1]);
			int64_t x = ival(S[n - 2]);
			n -= 2;
			bool ok = op == IEQ_JZ ? x == y : op == INE_JZ ? x != y : op == IGT_JZ ? x > y : op == IGE_JZ ? x >= y : op == ILT_JZ ? x < y : x <= y;
			pc = ok ? pc + 3 : (uint32_t)((int64_t)pc + 3 + S16(1));
			NEXT;
		}
		CASE(CALL) PUSH(pc + 4); pc = U24(1); NEXT;
		CASE(PUSH_CONST_U24) PUSH(U24(1)); pc += 4; NEXT;
		CASE(SWITCH) {
			NEED(1);
			int64_t v = ival(POPV());
			uint32_t cases = U8(1);
			uint32_t cp = pc + 2;
			uint32_t next = pc + 2 + 6 * cases;
			for (uint32_t k = 0; k < cases; k++, cp += 6) {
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
			NEXT;
		}
		CASE(STRING) {
			NEED(1);
			int64_t off = ival(S[n - 1]);
			S[n - 1] = ((STRINGS | (uint64_t)t->pid) << 32) | (uint64_t)(uint32_t)off;
			pc += 1;
			NEXT;
		}
		CASE(STRINGHASH) {
			NEED(1);
			uint64_t p = POPV();
			SYNC();
			std::string s = cstring(t, p);
			PUSH(s.empty() ? 0 : from_int(wrap32(joaat(s))));
			pc += 1;
			NEXT;
		}
		CASE(TEXT_LABEL_ASSIGN_STRING) CASE(TEXT_LABEL_ASSIGN_INT)
		CASE(TEXT_LABEL_APPEND_STRING) CASE(TEXT_LABEL_APPEND_INT) {
			NEED(2);
			int size_ = U8(1);
			uint64_t dst = POPV();
			uint64_t src = POPV();
			SYNC();
			std::string cur;
			if (op == TEXT_LABEL_APPEND_STRING || op == TEXT_LABEL_APPEND_INT) cur = cstring(t, dst);
			if (op == TEXT_LABEL_ASSIGN_STRING || op == TEXT_LABEL_APPEND_STRING) cur += cstring(t, src);
			else cur += std::to_string(ival(src));
			write_label(t, dst, cur, size_);
			pc += 2;
			CHECK_STATE();
			NEXT;
		}
		CASE(TEXT_LABEL_COPY) {
			NEED(3);
			uint64_t dst = POPV();
			int64_t dst_n = ival(POPV());
			int64_t src_n = ival(POPV());
			if (src_n < 0 || n < (size_t)src_n) FAIL("TEXT_LABEL_COPY: stack underflow");
			size_t from = n - (size_t)src_n;
			std::vector<uint64_t> vals(S + from, S + n);
			n = from;
			SYNC();
			MemRef mem;
			size_t i;
			if (!resolve(t, dst, mem, i)) FAIL("TEXT_LABEL_COPY target");
			int64_t cnt = std::min(dst_n, src_n);
			for (int64_t k = 0; k < cnt && i + (size_t)k < mem.size(); k++) mem[i + (size_t)k] = vals[(size_t)k];
			if (cnt == dst_n && cnt > 0 && i + (size_t)cnt - 1 < mem.size()) mem[i + (size_t)cnt - 1] &= 0x00FFFFFFFFFFFFFFULL;
			pc += 1;
			NEXT;
		}
		CASE(CATCH) t->catches.push_back({pc + 1, n, t->fp}); PUSH(RET_ROOT); pc += 1; NEXT;
		CASE(THROW) {
			NEED(1);
			uint64_t v = POPV();
			if (t->catches.empty()) FAIL("THROW without CATCH");
			Catch c = t->catches.back();
			t->catches.pop_back();
			// run(): st.resize(c.depth) (zero-filled when it grows), then the value
			if (c.depth > n) {
				ROOM(c.depth - n);
				for (size_t k = n; k < c.depth; k++) S[k] = 0;
			}
			n = c.depth;
			t->fp = c.fp;
			PUSH(v);
			pc = c.pc;
			NEXT;
		}
		CASE(CALLINDIRECT) {
			NEED(1);
			uint64_t target = POPV();
			PUSH(pc + 1);
			pc = (uint32_t)ival(target);
			NEXT;
		}
		CASE(PUSH_CONST_M1) PUSH(RET_ROOT); pc += 1; NEXT;
		CASE(PUSH_CONST_0) CASE(PUSH_CONST_1) CASE(PUSH_CONST_2) CASE(PUSH_CONST_3)
		CASE(PUSH_CONST_4) CASE(PUSH_CONST_5) CASE(PUSH_CONST_6) CASE(PUSH_CONST_7)
			PUSH((uint64_t)(op - PUSH_CONST_0));
			pc += 1;
			NEXT;
		CASE(PUSH_CONST_FM1) PUSH(from_float(-1.0f)); pc += 1; NEXT;
		CASE(PUSH_CONST_F0) CASE(PUSH_CONST_F1) CASE(PUSH_CONST_F2) CASE(PUSH_CONST_F3)
		CASE(PUSH_CONST_F4) CASE(PUSH_CONST_F5) CASE(PUSH_CONST_F6) CASE(PUSH_CONST_F7)
			PUSH(from_float((float)(op - PUSH_CONST_F0)));
			pc += 1;
			NEXT;
		CASE(IS_BIT_SET) {
			NEED(2);
			int64_t bit = ival(S[n - 1]);
			int64_t v = ival(S[n - 2]);
			n -= 1;
			S[n - 1] = (uint64_t)((v >> (bit & 31)) & 1);
			pc += 1;
			NEXT;
		}
		DEFAULT_CASE
			FAIL("unknown opcode " + std::to_string(op));
#if !YSC_THREADED
		}
#endif
	}
out:
	SYNC();
	t->insns += count;
	if (t->state == RUNNING) t->pc = pc;
#undef SYNC
#undef RELOAD
#undef ROOM
#undef PUSH
#undef POPV
#undef FAIL
#undef NEED
#undef U8
#undef U16
#undef S16
#undef U24
#undef LOADP
#undef STOREP
#undef CHECK_STATE
#undef CASE
#undef DEFAULT_CASE
#undef NEXT
}

template void YscVmNative::run_fast<false>(Thread *t);
template void YscVmNative::run_fast<true>(Thread *t);
