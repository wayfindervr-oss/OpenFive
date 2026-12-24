// See qc_engine_synth.h. Every expression below is engine_granular.gd's, in its order and its types: do not
// "simplify" one without the script (QC_OLD_ENGINE_SYNTH=1 runs the script's loop; the test compares the two).
#include "qc_engine_synth.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <cmath>
#include <cstring>
#include <limits>

// a * b + c must stay a multiply and an add (GDScript does them as two operations): no fused multiply-add
#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#elif defined(_MSC_VER)
#pragma fp_contract(off)
#endif

using namespace godot;

static const double MIX_RATE = 48000.0;
static const int64_t XF_MAX = 256;

void QcEngineSynth::_bind_methods() {
	ClassDB::bind_method(D_METHOD("add_voice", "pcm", "grains", "count", "loop_next", "loop_lo", "loop_hi", "idle", "exhaust"), &QcEngineSynth::add_voice);
	ClassDB::bind_method(D_METHOD("set_limiter", "play", "skip"), &QcEngineSynth::set_limiter);
	ClassDB::bind_method(D_METHOD("get_voice_count"), &QcEngineSynth::get_voice_count);
	ClassDB::bind_method(D_METHOD("render", "n", "gains", "hz", "hz_idle", "limiter"), &QcEngineSynth::render);
	ClassDB::bind_method(D_METHOD("get_state", "voice"), &QcEngineSynth::get_state);
	ClassDB::bind_method(D_METHOD("set_state", "voice", "state"), &QcEngineSynth::set_state);
}

int QcEngineSynth::add_voice(const PackedFloat32Array &pcm, const PackedFloat32Array &grains, int64_t count,
		const PackedInt32Array &loop_next, const PackedFloat32Array &loop_lo, const PackedFloat32Array &loop_hi,
		bool idle, bool exhaust) {
	// (the tables the loop indexes: refuse what the script's own indexing would have errored on)
	if (count < 2 || grains.size() < count * 2 || pcm.size() < 2 || loop_next.size() < count || loop_lo.size() < count || loop_hi.size() < count) {
		return -1;
	}
	Voice v;
	v.pcm = pcm;
	v.grains = grains;
	v.loop_next = loop_next;
	v.loop_lo = loop_lo;
	v.loop_hi = loop_hi;
	v.count = count;
	v.idle = idle;
	v.exhaust = exhaust;
	voices.push_back(v);
	return (int)voices.size() - 1;
}

void QcEngineSynth::set_limiter(int64_t play, int64_t skip) {
	limit_play = play;
	limit_skip = skip;
}

int QcEngineSynth::get_voice_count() const {
	return (int)voices.size();
}

Array QcEngineSynth::get_state(int vi) const {
	Array a;
	if (vi < 0 || vi >= (int)voices.size()) return a;
	const Voice &v = voices[vi];
	a.push_back(v.gi);
	a.push_back(v.pos);
	a.push_back(v.xf_p);
	a.push_back(v.xf_step);
	a.push_back(v.xf_left);
	a.push_back(v.xf_len);
	a.push_back(v.lim);
	return a;
}

void QcEngineSynth::set_state(int vi, const Array &st) {
	if (vi < 0 || vi >= (int)voices.size() || st.size() < 7) return;
	Voice &v = voices[vi];
	int64_t gi = st[0];
	if (gi < 0 || gi >= v.count) return;
	v.gi = gi;
	v.pos = st[1];
	v.xf_p = st[2];
	v.xf_step = st[3];
	v.xf_left = st[4];
	v.xf_len = st[5];
	v.lim = st[6];
}

// engine_granular.gd _next_grain
int64_t QcEngineSynth::next_grain(const Voice &v, const float *g, int64_t count, int64_t gi, double target, bool idle) {
	if (idle) {
		// the idle recording's cycles in a random order (never the same one twice running)
		int64_t n = count - 1 > 1 ? count - 1 : 1;
		if (n < 3) {
			return (gi + 1) % n;
		}
		int64_t r = UtilityFunctions::randi() % (n - 1);   // (the script's randi(): the same global generator)
		return r < gi ? r : r + 1;
	}
	const int32_t *ln = v.loop_next.ptr();
	const float *llo = v.loop_lo.ptr();
	const float *lhi = v.loop_hi.ptr();
	if (ln[gi] >= 0 && target >= (double)llo[gi] - 0.5 && target <= (double)lhi[gi] + 0.5) {
		return ln[gi];
	}
	double cur = g[gi * 2 + 1];
	int64_t ni = gi + 1 < count - 2 ? gi + 1 : count - 2;
	double nx = g[ni * 2 + 1];
	// the next grain in the recording is as close to the target as this one: carry on (no jump)
	if (std::fabs(nx - target) <= std::fabs(cur - target) + 0.25 && gi + 1 < count - 1) {
		return gi + 1;
	}
	int64_t best = 0;
	double bd = std::numeric_limits<double>::infinity();
	for (int64_t j = 0; j < count - 1; j++) {
		double d = std::fabs((double)g[j * 2 + 1] - target);
		if (d < bd) {
			bd = d;
			best = j;
		}
	}
	return best;
}

// engine_granular.gd _render_voice
void QcEngineSynth::render_voice(Voice &v, Vector2 *buf, int64_t n, double gain, double target, bool lim_work) {
	const float *pcm = v.pcm.ptr();
	const float *g = v.grains.ptr();
	const int64_t count = v.count;
	int64_t gi = v.gi;
	double pos = v.pos;
	double xf_p = v.xf_p;
	double xf_step = v.xf_step;
	int64_t xf_left = v.xf_left;
	int64_t xf_len = v.xf_len;
	int64_t lim = v.lim;
	const bool idle = v.idle;
	const int64_t last = v.pcm.size() - 2;
	double g0 = g[gi * 2];
	double hz = g[gi * 2 + 1];
	double glen = gi + 1 < count ? ((double)g[gi * 2 + 2] - g0) : MIX_RATE / hz;
	double step = target / hz;
	// rev limiter: `play` grains at the top, then `skip` grains with the fuel cut
	double cut = 1.0;
	if (lim_work && !idle && limit_play > 0 && lim >= limit_play) {
		cut = 0.15;
	}
	for (int64_t k = 0; k < n; k++) {
		double p = g0 + pos;
		int64_t i0 = (int64_t)p;
		double s = 0.0;
		if (i0 < last && i0 >= 0) {
			double f = p - (double)i0;
			double a = (double)pcm[i0] * (1.0 - f);
			double b = (double)pcm[i0 + 1] * f;
			s = a + b;
		}
		if (xf_left > 0) {
			int64_t j0 = (int64_t)xf_p;
			double t = (double)xf_left / (double)xf_len;
			if (j0 < last && j0 >= 0) {
				double f2 = xf_p - (double)j0;
				double a = (double)pcm[j0] * (1.0 - f2);
				double b = (double)pcm[j0 + 1] * f2;
				double head = s * (1.0 - t);
				double tail = (a + b) * t;
				s = head + tail;
			}
			xf_p += xf_step;
			xf_left -= 1;
		}
		s *= gain * cut;
		float fs = (float)s;   // Vector2(s, s): 32-bit components
		buf[k].x += fs;
		buf[k].y += fs;
		pos += step;
		if (pos >= glen) {
			pos -= glen;
			int64_t nxt = next_grain(v, g, count, gi, target, idle);
			if (nxt < 0 || nxt >= count) {
				nxt = 0;   // (a loop table pointing outside the bank: the script would have stopped on the index)
			}
			if (nxt != gi + 1) {
				// a jump in the recording: keep the old head running on (contiguous audio) and fade it out
				xf_p = g0 + glen + pos;
				xf_step = step;
				int64_t q = (int64_t)(glen * 0.25);
				if (q < 16) q = 16;
				xf_len = q < XF_MAX ? q : XF_MAX;
				xf_left = xf_len;
			}
			gi = nxt;
			g0 = g[gi * 2];
			hz = g[gi * 2 + 1];
			glen = gi + 1 < count ? ((double)g[gi * 2 + 2] - g0) : MIX_RATE / hz;
			step = target / hz;
			if (lim_work && !idle && limit_play > 0) {
				lim = (lim + 1) % (limit_play + (limit_skip > 1 ? limit_skip : 1));
				cut = lim >= limit_play ? 0.15 : 1.0;
			} else {
				lim = 0;
				cut = 1.0;
			}
		}
	}
	v.gi = gi;
	v.pos = pos;
	v.xf_p = xf_p;
	v.xf_step = xf_step;
	v.xf_left = xf_left;
	v.xf_len = xf_len;
	v.lim = lim;
}

// engine_granular.gd synth_split: [engine banks, exhaust banks]
Array QcEngineSynth::render(int64_t n, const PackedFloat32Array &gains, double hz, double hz_idle, bool limiter) {
	PackedVector2Array be;
	PackedVector2Array bx;
	if (n < 0) n = 0;
	be.resize(n);
	bx.resize(n);
	Vector2 *pe = be.ptrw();
	Vector2 *px = bx.ptrw();
	if (n > 0) {
		memset((void *)pe, 0, sizeof(Vector2) * (size_t)n);
		memset((void *)px, 0, sizeof(Vector2) * (size_t)n);
	}
	const int64_t gn = gains.size();
	const float *gp = gains.ptr();
	for (size_t vi = 0; vi < voices.size(); vi++) {
		if ((int64_t)vi >= gn) break;
		double gv = gp[vi];
		if (gv <= 0.00001) {
			continue;
		}
		Voice &v = voices[vi];
		render_voice(v, v.exhaust ? px : pe, n, gv, v.idle ? hz_idle : hz, limiter);
	}
	Array out;
	out.push_back(be);
	out.push_back(bx);
	return out;
}
