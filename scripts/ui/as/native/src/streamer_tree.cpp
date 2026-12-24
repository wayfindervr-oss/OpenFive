// See streamer_tree.h. Each function mirrors the streamer.gd function of the same name (comments there); GDScript's
// float maths is double here, the packed arrays' float32 values widened as GDScript reads them.
#include "streamer_tree.h"

#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/core/class_db.hpp>

#include <cmath>

using namespace godot;

namespace {
struct TreeNames {
	StringName u_gate = "u_gate", warm_wants = "warm_wants", c_level = "c_level", c_open = "c_open", roots = "roots", c_self = "c_self",
			c_ch_off = "c_ch_off", c_ch = "c_ch", c_sub_off = "c_sub_off", c_sub = "c_sub", c_tm_off = "c_tm_off",
			c_tm_u = "c_tm_u", c_tm_m = "c_tm_m", s_core = "s_core", s_var = "s_var", s_tm_off = "s_tm_off", s_tm_u = "s_tm_u",
			s_tm_m = "s_tm_m", s_es_off = "s_es_off", s_es_u = "s_es_u", s_es_k = "s_es_k", c_aabb = "c_aabb", c_rad = "c_rad",
			c_lbox = "c_lbox", s_aabb = "s_aabb", s_lbox = "s_lbox", es_keys = "es_keys", open_radius = "open_radius",
			es_active = "es_active", _st = "_st", _want_list = "_want_list", _open = "_open", _sub_vi = "_sub_vi",
			_open_wait = "_open_wait", _lod_keep = "_lod_keep", _room_iid = "_room_iid", _room_near = "_room_near",
			variants = "variants", open_stalls = "open_stalls", far_distance = "far_distance", hysteresis = "hysteresis",
			open4_scale = "open4_scale", prefetch = "prefetch", hd_scale = "hd_scale", hour = "hour", _now = "_now",
			_pred_extra = "_pred_extra", _predicting = "_predicting", _nv = "_nv";
	String used = "used", state = "state";
	Variant used_v = String("used"), state_v = String("state");
};
TreeNames *TN = nullptr;
const int64_t READY = 2;
// streamer.gd GATE_WARM (story layers): loaded like any unit near the camera, never shown
const int64_t GATE_WARM = 2;
const double OPEN_RADIUS_L2 = 400.0;

inline Variant g(Object *o, const StringName &n) { return o->get(n); }
inline double maxd(double a, double b) { return a > b ? a : b; }
}  // namespace

void StreamerTree::_bind_methods() {
	ClassDB::bind_method(D_METHOD("tree_pass", "streamer", "cam", "out"), &StreamerTree::tree_pass);
	ClassDB::bind_method(D_METHOD("tree_pass_fast", "streamer", "cam", "out", "keep"), &StreamerTree::tree_pass_fast);
}

void StreamerTree::tree_pass(Object *s, const Vector3 &cam, const Array &p_out) {
	if (s == nullptr) return;
	read_props(s);
	Array out = p_out;
	for (int64_t i = 0; i < roots.size(); i++) cell(roots[i], cam, out);
	// (drop the references: the streamer may replace or resize its arrays before the next pass)
	st = Dictionary();
	want_list = Dictionary();
	open = Dictionary();
	sub_vi = Dictionary();
	open_wait = Dictionary();
	lod_keep = Dictionary();
	room_iid = Dictionary();
	room_near = Dictionary();
	es_active = Dictionary();
	open_radius = Dictionary();
	open_stalls = Array();
	variants = Array();
}

void StreamerTree::read_props(Object *s) {
	if (TN == nullptr) TN = new TreeNames();
	u_gate = g(s, TN->u_gate);
	{
		Variant ww = g(s, TN->warm_wants);
		warm_wants = ww.get_type() == Variant::BOOL ? (bool)ww : true;
	}
	c_level = g(s, TN->c_level);
	c_open = g(s, TN->c_open);
	roots = g(s, TN->roots);
	c_self = g(s, TN->c_self);
	c_ch_off = g(s, TN->c_ch_off);
	c_ch = g(s, TN->c_ch);
	c_sub_off = g(s, TN->c_sub_off);
	c_sub = g(s, TN->c_sub);
	c_tm_off = g(s, TN->c_tm_off);
	c_tm_u = g(s, TN->c_tm_u);
	c_tm_m = g(s, TN->c_tm_m);
	s_core = g(s, TN->s_core);
	s_var = g(s, TN->s_var);
	s_tm_off = g(s, TN->s_tm_off);
	s_tm_u = g(s, TN->s_tm_u);
	s_tm_m = g(s, TN->s_tm_m);
	s_es_off = g(s, TN->s_es_off);
	s_es_u = g(s, TN->s_es_u);
	s_es_k = g(s, TN->s_es_k);
	c_aabb = g(s, TN->c_aabb);
	c_rad = g(s, TN->c_rad);
	c_lbox = g(s, TN->c_lbox);
	s_aabb = g(s, TN->s_aabb);
	s_lbox = g(s, TN->s_lbox);
	es_keys = g(s, TN->es_keys);
	open_radius = g(s, TN->open_radius);
	es_active = g(s, TN->es_active);
	st = g(s, TN->_st);
	want_list = g(s, TN->_want_list);
	open = g(s, TN->_open);
	sub_vi = g(s, TN->_sub_vi);
	open_wait = g(s, TN->_open_wait);
	lod_keep = g(s, TN->_lod_keep);
	room_iid = g(s, TN->_room_iid);
	room_near = g(s, TN->_room_near);
	variants = g(s, TN->variants);
	open_stalls = g(s, TN->open_stalls);
	far_distance = g(s, TN->far_distance);
	hysteresis = g(s, TN->hysteresis);
	open4_scale = g(s, TN->open4_scale);
	prefetch = g(s, TN->prefetch);
	hd_scale = g(s, TN->hd_scale);
	hour = g(s, TN->hour);
	now = g(s, TN->_now);
	pred_extra = g(s, TN->_pred_extra);
	predicting = g(s, TN->_predicting);
	nv = g(s, TN->_nv);
	n_var = variants.size() < 16 ? variants.size() : 16;
	for (int64_t k = 0; k < n_var; k++) {
		double v = variants[k];
		var_k[k] = v * hd_scale;
	}
	r1 = radius(1);
	r3 = radius(3);
}

double StreamerTree::radius(int64_t lv) const {
	return (double)open_radius.get(lv, 0.0);
}

double StreamerTree::dist(const Vector3 &p, const PackedFloat32Array &a, int64_t i) const {
	int64_t b = i * 6;
	const float *v = a.ptr();
	if (std::isnan(v[b])) return INFINITY;
	double px = p.x, py = p.y, pz = p.z;
	double dx = maxd(maxd((double)v[b] - px, px - (double)v[b + 3]), 0.0);
	double dy = maxd(maxd((double)v[b + 1] - py, py - (double)v[b + 4]), 0.0);
	double dz = maxd(maxd((double)v[b + 2] - pz, pz - (double)v[b + 5]), 0.0);
	double xx = dx * dx;
	double yy = dy * dy;
	double zz = dz * dz;
	double sum = xx + yy;
	sum = sum + zz;
	return std::sqrt(sum);
}

void StreamerTree::want(int64_t u, double d) {
	// perf round 72 on High (12): a warm unit is wanted (as streamer.gd's _want); only GATE_OFF units are never requested
	if (!u_gate.is_empty() && u_gate[u] != 0 && (u_gate[u] != GATE_WARM || !warm_wants)) return;
	if (predicting) d = d + pred_extra;
	Variant key = u;
	if (!want_list.has(key) || (double)want_list[key] > d) want_list[key] = d;
	Variant sv = st.get(key, Variant());
	if (sv.get_type() == Variant::DICTIONARY) {
		Dictionary sd = sv;
		sd[TN->used] = now;
	}
}

bool StreamerTree::is_ready(int64_t u) {
	if (u < 0) return true;
	if (!u_gate.is_empty() && u_gate[u] != 0) return true;
	Variant sv = st.get(u, Variant());
	if (sv.get_type() != Variant::DICTIONARY) return false;
	Dictionary sd = sv;
	Variant stv = sd.get(TN->state, Variant());
	return stv.get_type() == Variant::INT && (int64_t)stv == READY;
}

void StreamerTree::timed(const PackedInt32Array &off, const PackedInt32Array &tu, const PackedInt32Array &tmask, int64_t i, double d,
		Array &out) {
	int64_t a = off[i];
	int64_t b = off[i + 1];
	if (a == b) return;
	int64_t hb = ((int64_t)std::floor(hour)) % 24;
	for (int64_t k = a; k < b; k++) {
		if ((((int64_t)tmask[k]) >> hb) & 1) {
			want(tu[k], d + 5.0);
			if (is_ready(tu[k])) out.append((int64_t)tu[k]);
		}
	}
}

void StreamerTree::prefetch_children(int64_t ci, const Vector3 &cam) {
	if ((int64_t)c_level[ci] == 1) {
		for (int64_t k = c_sub_off[ci]; k < c_sub_off[ci + 1]; k++) {
			int64_t si = c_sub[k];
			double d = dist(cam, s_aabb, si);
			int64_t u = s_var[si * nv + variant_for(si, dist(cam, s_lbox, si))];
			if (u >= 0) want(u, d + 25.0);
			if (s_core[si] >= 0) want(s_core[si], d + 25.0);
		}
	} else {
		for (int64_t k = c_ch_off[ci]; k < c_ch_off[ci + 1]; k++) {
			int64_t ch = c_ch[k];
			if (c_self[ch] >= 0) want(c_self[ch], dist(cam, c_aabb, ch) + 25.0);
		}
	}
}

int64_t StreamerTree::variant_for(int64_t si, double d) {
	int64_t vi = 0;
	for (int64_t k = 0; k < n_var; k++) {
		if (d >= var_k[k]) vi = k;
	}
	Variant key = si;
	if (sub_vi.has(key)) {
		int64_t cur = (int64_t)sub_vi[key];
		if (cur != vi) {
			int64_t m = cur > vi ? cur : vi;
			double b = m < n_var ? var_k[m] : (double)variants[m] * hd_scale;
			if (std::fabs(d - b) < 3.0) vi = cur;
		}
	}
	return vi;
}

bool StreamerTree::sub(int64_t si, const Vector3 &cam, Array &out) {
	double d = dist(cam, s_aabb, si);
	int64_t core = s_core[si];
	if (core >= 0) {
		want(core, d);
		if (!is_ready(core)) return false;
	}
	int64_t vi = variant_for(si, dist(cam, s_lbox, si));
	int64_t u = s_var[si * nv + vi];
	int64_t shown = -1;
	bool ok = false;
	if (u < 0 || is_ready(u)) {
		shown = u;
		sub_vi[si] = vi;
		ok = true;
	} else {
		want(u, d);
		if (sub_vi.has(si)) {
			int64_t cur = s_var[si * nv + (int64_t)sub_vi[si]];
			if (cur < 0 || is_ready(cur)) {
				shown = cur;
				ok = true;
			}
		}
	}
	if (u >= 0) want(u, d);
	if (!ok) return false;
	if (shown >= 0) {
		want(shown, d);
		out.append(shown);
	}
	if (core >= 0) out.append(core);
	timed(s_tm_off, s_tm_u, s_tm_m, si, d, out);
	if (s_es_off.size() > si + 1) {
		for (int64_t k = s_es_off[si]; k < s_es_off[si + 1]; k++) {
			String key = es_keys[s_es_k[k]];
			bool on = es_active.get(key, false);
			bool near = false;
			if (!on && room_iid.has(key)) near = room_near.has(room_iid[key]);
			if (on || near) {
				want(s_es_u[k], d + 2.0);
				if (on && is_ready(s_es_u[k])) out.append((int64_t)s_es_u[k]);
			}
		}
	}
	return true;
}

bool StreamerTree::cell(int64_t ci, const Vector3 &cam, Array &out) {
	double d = dist(cam, c_aabb, ci);
	Variant key = ci;
	if (d > far_distance) {
		open.erase(key);
		return true;
	}
	int64_t lv = c_level[ci];
	double r = radius(lv);
	if (lv == 2 && (double)c_rad[ci] > 0.0) {
		double a = (double)c_rad[ci] * r;
		a = a / OPEN_RADIUS_L2;
		r = maxd(a, r1 * hysteresis);
	} else if (lv == 4 && (double)c_rad[ci] > 0.0) {
		double a = (double)c_rad[ci] * open4_scale;
		r = maxd(a, r3 * hysteresis);
	}
	bool openable = c_open[ci] == 1;
	double dl = lv == 1 ? dist(cam, c_lbox, ci) : d;
	bool want_open = openable && dl < (open.has(key) ? r * hysteresis : r);
	int64_t self_u = c_self[ci];
	if (want_open) {
		Array tmp;
		bool ok = true;
		if (lv == 1) {
			for (int64_t k = c_sub_off[ci]; k < c_sub_off[ci + 1]; k++) ok = sub(c_sub[k], cam, tmp) && ok;
		} else {
			for (int64_t k = c_ch_off[ci]; k < c_ch_off[ci + 1]; k++) ok = cell(c_ch[k], cam, tmp) && ok;
		}
		if (ok || self_u < 0) {
			if (open_wait.has(key)) {
				double t0 = open_wait[key];
				open_stalls.append(now - t0);
				open_wait.erase(key);
			}
			open[key] = true;
			out.append_array(tmp);
			if (self_u >= 0 && lod_keep.has(self_u)) {
				want(self_u, d);
				if (is_ready(self_u)) out.append(self_u);
			}
			if (self_u >= 0 && (lv >= 2 || dl > r * 0.75)) want(self_u, d + 50.0);
			return true;
		}
		if (!open_wait.has(key)) open_wait[key] = now;
	} else {
		open.erase(key);
		open_wait.erase(key);
		if (openable && dl < r * prefetch) prefetch_children(ci, cam);
	}
	if (self_u < 0) return true;
	want(self_u, d);
	if (is_ready(self_u)) {
		out.append(self_u);
		timed(c_tm_off, c_tm_u, c_tm_m, ci, d, out);
		return true;
	}
	return false;
}

// ---- tree_pass_fast (streamer slices off the main thread, 11-16) ------------------------------------------------------
// The functions below are cell / sub / want / is_ready / timed / prefetch_children / variant_for above, decision for
// decision; only where the state lives during the pass differs (see streamer_tree.h).

double StreamerTree::dist_f(const Vector3 &p, const float *v, int64_t i) {
	int64_t b = i * 6;
	if (std::isnan(v[b])) return INFINITY;
	double px = p.x, py = p.y, pz = p.z;
	double dx = maxd(maxd((double)v[b] - px, px - (double)v[b + 3]), 0.0);
	double dy = maxd(maxd((double)v[b + 1] - py, py - (double)v[b + 4]), 0.0);
	double dz = maxd(maxd((double)v[b + 2] - pz, pz - (double)v[b + 5]), 0.0);
	double xx = dx * dx;
	double yy = dy * dy;
	double zz = dz * dz;
	double sum = xx + yy;
	sum = sum + zz;
	return std::sqrt(sum);
}

StreamerTree::UnitMemo &StreamerTree::unit_f(int64_t u) {
	if ((size_t)u >= f_u.size()) {
		size_t n = f_u.size() * 2;
		if (n < (size_t)u + 1) n = (size_t)u + 1;
		f_u.resize(n);
	}
	return f_u[(size_t)u];
}

void StreamerTree::touch_st_f(int64_t u, UnitMemo &m) {
	if (m.st_gen == f_gen) return;
	m.st_gen = f_gen;
	m.used_done = false;
	m.sd_idx = -1;
	m.ready = false;
	f_units++;
	Variant sv = st.get(u, Variant());
	if (sv.get_type() != Variant::DICTIONARY) return;
	Dictionary sd = sv;
	m.sd_idx = (int32_t)f_sd.size();
	f_sd.push_back(sd);
	Variant stv = sd.get(TN->state_v, Variant());
	m.ready = stv.get_type() == Variant::INT && (int64_t)stv == READY;
}

void StreamerTree::want_f(int64_t u, double d) {
	if (n_gate > 0 && p_gate[u] != 0 && (p_gate[u] != GATE_WARM || !warm_wants)) return;
	if (predicting) d = d + pred_extra;
	f_wants++;
	UnitMemo &m = unit_f(u);
	if (m.wl_gen != f_gen) {
		m.wl_gen = f_gen;
		m.wl_has = false;
		m.wl_new = false;
		m.wl_dirty = false;
	}
	if (!m.wl_has) {
		m.wl_has = true;
		m.wl_new = true;
		m.wl_val = d;
		f_wl_new.push_back(u);
	} else if (m.wl_val > d) {
		m.wl_val = d;
		if (!m.wl_new && !m.wl_dirty) {
			m.wl_dirty = true;
			f_wl_old.push_back(u);
		}
	}
	touch_st_f(u, m);
	if (m.sd_idx >= 0 && !m.used_done) {
		m.used_done = true;
		f_sd[(size_t)m.sd_idx][TN->used_v] = now;
		f_writes++;
	}
}

bool StreamerTree::is_ready_f(int64_t u) {
	if (u < 0) return true;
	if (n_gate > 0 && p_gate[u] != 0) return true;
	f_readies++;
	UnitMemo &m = unit_f(u);
	touch_st_f(u, m);
	return m.ready;
}

StreamerTree::CellMemo &StreamerTree::cell_memo_f(int64_t ci) {
	CellMemo &c = f_c[(size_t)ci];
	if (c.gen != f_gen) {
		c.gen = f_gen;
		c.open = false;
		c.wait = false;
		c.wait_t = 0.0;
	}
	return c;
}

StreamerTree::SubMemo &StreamerTree::sub_memo_f(int64_t si) {
	SubMemo &s = f_s[(size_t)si];
	if (s.gen != f_gen) {
		s.gen = f_gen;
		s.dirty = false;
		Variant v = sub_vi.get(si, Variant());
		s.has = v.get_type() != Variant::NIL;
		s.vi = s.has ? (int64_t)v : 0;
	}
	return s;
}

double StreamerTree::radius_f(int64_t lv) {
	size_t k = (size_t)(lv & 255);
	if (f_rad_gen[k] != f_gen) {
		f_rad_gen[k] = f_gen;
		f_rad[k] = (double)open_radius.get(lv, 0.0);
	}
	return f_rad[k];
}

void StreamerTree::timed_f(const int32_t *off, const int32_t *tu, const int32_t *tmask, int64_t i, double d) {
	int64_t a = off[i];
	int64_t b = off[i + 1];
	if (a == b) return;
	for (int64_t k = a; k < b; k++) {
		if ((((int64_t)tmask[k]) >> f_hb) & 1) {
			want_f(tu[k], d + 5.0);
			if (is_ready_f(tu[k])) f_out.push_back((int64_t)tu[k]);
		}
	}
}

void StreamerTree::prefetch_children_f(int64_t ci, const Vector3 &cam) {
	if ((int64_t)p_level[ci] == 1) {
		for (int64_t k = p_sub_off[ci]; k < p_sub_off[ci + 1]; k++) {
			int64_t si = p_sub[k];
			double d = dist_f(cam, p_s_aabb, si);
			int64_t u = p_var[si * nv + variant_for_f(si, dist_f(cam, p_s_lbox, si))];
			if (u >= 0) want_f(u, d + 25.0);
			if (p_core[si] >= 0) want_f(p_core[si], d + 25.0);
		}
	} else {
		for (int64_t k = p_ch_off[ci]; k < p_ch_off[ci + 1]; k++) {
			int64_t ch = p_ch[k];
			if (p_self[ch] >= 0) want_f(p_self[ch], dist_f(cam, p_c_aabb, ch) + 25.0);
		}
	}
}

int64_t StreamerTree::variant_for_f(int64_t si, double d) {
	int64_t vi = 0;
	for (int64_t k = 0; k < n_var; k++) {
		if (d >= var_k[k]) vi = k;
	}
	SubMemo &sm = sub_memo_f(si);
	if (sm.has) {
		int64_t cur = sm.vi;
		if (cur != vi) {
			int64_t m = cur > vi ? cur : vi;
			double b = m < n_var ? var_k[m] : (double)variants[m] * hd_scale;
			if (std::fabs(d - b) < 3.0) vi = cur;
		}
	}
	return vi;
}

bool StreamerTree::sub_f(int64_t si, const Vector3 &cam) {
	double d = dist_f(cam, p_s_aabb, si);
	int64_t core = p_core[si];
	if (core >= 0) {
		want_f(core, d);
		if (!is_ready_f(core)) return false;
	}
	int64_t vi = variant_for_f(si, dist_f(cam, p_s_lbox, si));
	int64_t u = p_var[si * nv + vi];
	int64_t shown = -1;
	bool ok = false;
	if (u < 0 || is_ready_f(u)) {
		shown = u;
		SubMemo &sm = sub_memo_f(si);
		if (!sm.has || sm.vi != vi) {
			if (!sm.dirty) {
				sm.dirty = true;
				f_sub_dirty.push_back(si);
			}
			sm.has = true;
			sm.vi = vi;
		}
		ok = true;
	} else {
		want_f(u, d);
		SubMemo &sm = sub_memo_f(si);
		if (sm.has) {
			int64_t cur = p_var[si * nv + sm.vi];
			if (cur < 0 || is_ready_f(cur)) {
				shown = cur;
				ok = true;
			}
		}
	}
	if (u >= 0) want_f(u, d);
	if (!ok) return false;
	if (shown >= 0) {
		want_f(shown, d);
		f_out.push_back(shown);
	}
	if (core >= 0) f_out.push_back(core);
	timed_f(p_stm_off, p_stm_u, p_stm_m, si, d);
	if (n_es_off > si + 1) {
		for (int64_t k = p_es_off[si]; k < p_es_off[si + 1]; k++) {
			int64_t ki = p_es_k[k];
			EsMemo &em = f_es[(size_t)ki];
			if (em.gen != f_gen) {
				em.gen = f_gen;
				String key = es_keys[ki];
				em.on = es_active.get(key, false);
				em.near = false;
				if (!em.on && room_iid.has(key)) em.near = room_near.has(room_iid[key]);
			}
			if (em.on || em.near) {
				want_f(p_es_u[k], d + 2.0);
				if (em.on && is_ready_f(p_es_u[k])) f_out.push_back((int64_t)p_es_u[k]);
			}
		}
	}
	return true;
}

bool StreamerTree::cell_f(int64_t ci, const Vector3 &cam) {
	double d = dist_f(cam, p_c_aabb, ci);
	if (d > far_distance) {
		CellMemo &cm = cell_memo_f(ci);
		if (cm.open) {
			cm.open = false;
			f_open_log.push_back(-ci - 1);
		}
		return true;
	}
	int64_t lv = p_level[ci];
	double r = radius_f(lv);
	if (lv == 2 && (double)p_c_rad[ci] > 0.0) {
		double a = (double)p_c_rad[ci] * r;
		a = a / OPEN_RADIUS_L2;
		r = maxd(a, r1 * hysteresis);
	} else if (lv == 4 && (double)p_c_rad[ci] > 0.0) {
		double a = (double)p_c_rad[ci] * open4_scale;
		r = maxd(a, r3 * hysteresis);
	}
	bool openable = p_open[ci] == 1;
	double dl = lv == 1 ? dist_f(cam, p_c_lbox, ci) : d;
	bool want_open = openable && dl < (cell_memo_f(ci).open ? r * hysteresis : r);
	int64_t self_u = p_self[ci];
	if (want_open) {
		size_t mark = f_out.size();
		bool ok = true;
		if (lv == 1) {
			for (int64_t k = p_sub_off[ci]; k < p_sub_off[ci + 1]; k++) ok = sub_f(p_sub[k], cam) && ok;
		} else {
			for (int64_t k = p_ch_off[ci]; k < p_ch_off[ci + 1]; k++) ok = cell_f(p_ch[k], cam) && ok;
		}
		CellMemo &cm = cell_memo_f(ci);
		if (ok || self_u < 0) {
			if (cm.wait) {
				f_stalls.push_back(now - cm.wait_t);
				cm.wait = false;
				f_wait_log.push_back(-ci - 1);
			}
			if (!cm.open) {
				cm.open = true;
				f_open_log.push_back(ci);
			}
			// (the children's shown units are in f_out from `mark` on, in order: the old pass's tmp, appended)
			if (self_u >= 0 && !f_lod_keep_empty && lod_keep.has(self_u)) {
				want_f(self_u, d);
				if (is_ready_f(self_u)) f_out.push_back(self_u);
			}
			if (self_u >= 0 && (lv >= 2 || dl > r * 0.75)) want_f(self_u, d + 50.0);
			return true;
		}
		f_out.resize(mark);
		if (!cm.wait) {
			cm.wait = true;
			cm.wait_t = now;
			f_wait_log.push_back(ci);
		}
	} else {
		CellMemo &cm = cell_memo_f(ci);
		if (cm.open) {
			cm.open = false;
			f_open_log.push_back(-ci - 1);
		}
		if (cm.wait) {
			cm.wait = false;
			f_wait_log.push_back(-ci - 1);
		}
		if (openable && dl < r * prefetch) prefetch_children_f(ci, cam);
	}
	if (self_u < 0) return true;
	want_f(self_u, d);
	if (is_ready_f(self_u)) {
		f_out.push_back(self_u);
		timed_f(p_ctm_off, p_ctm_u, p_ctm_m, ci, d);
		return true;
	}
	return false;
}

PackedInt64Array StreamerTree::tree_pass_fast(Object *s, const Vector3 &cam, const Array &p_out, bool keep) {
	PackedInt64Array counters;
	counters.resize(4);
	if (s == nullptr) return counters;
	read_props(s);
	f_gen++;
	if (f_gen == 0) {
		// (wrapped: every memo stamp is stale again)
		for (auto &m : f_u) m.st_gen = m.wl_gen = 0;
		for (auto &c : f_c) c.gen = 0;
		for (auto &x : f_s) x.gen = 0;
		for (auto &e : f_es) e.gen = 0;
		for (auto &g : f_rad_gen) g = 0;
		f_gen = 1;
	}
	f_wants = f_readies = f_writes = f_units = 0;
	f_sd.clear();
	f_out.clear();
	f_wl_new.clear();
	f_wl_old.clear();
	f_sub_dirty.clear();
	f_open_log.clear();
	f_wait_log.clear();
	f_stalls.clear();
	p_gate = u_gate.ptr();
	n_gate = u_gate.size();
	p_level = c_level.ptr();
	p_open = c_open.ptr();
	p_self = c_self.ptr();
	p_ch_off = c_ch_off.ptr();
	p_ch = c_ch.ptr();
	p_sub_off = c_sub_off.ptr();
	p_sub = c_sub.ptr();
	p_ctm_off = c_tm_off.ptr();
	p_ctm_u = c_tm_u.ptr();
	p_ctm_m = c_tm_m.ptr();
	p_core = s_core.ptr();
	p_var = s_var.ptr();
	p_stm_off = s_tm_off.ptr();
	p_stm_u = s_tm_u.ptr();
	p_stm_m = s_tm_m.ptr();
	p_es_off = s_es_off.ptr();
	p_es_u = s_es_u.ptr();
	p_es_k = s_es_k.ptr();
	n_es_off = s_es_off.size();
	p_c_aabb = c_aabb.ptr();
	p_c_rad = c_rad.ptr();
	p_c_lbox = c_lbox.ptr();
	p_s_aabb = s_aabb.ptr();
	p_s_lbox = s_lbox.ptr();
	f_hb = ((int64_t)std::floor(hour)) % 24;
	f_lod_keep_empty = lod_keep.is_empty();
	if (f_c.size() < (size_t)c_level.size()) f_c.resize((size_t)c_level.size());
	if (f_s.size() < (size_t)s_core.size()) f_s.resize((size_t)s_core.size());
	if (f_es.size() < (size_t)es_keys.size()) f_es.resize((size_t)es_keys.size());
	if (f_u.size() < (size_t)n_gate) f_u.resize((size_t)n_gate);
	// the want list as it is (the look-ahead pass comes after the view's wants), _open and _open_wait as they are
	f_wl_empty = want_list.is_empty();
	if (!f_wl_empty) {
		Array ks = want_list.keys();
		Array vs = want_list.values();
		const int64_t n = ks.size();
		for (int64_t i = 0; i < n; i++) {
			UnitMemo &m = unit_f((int64_t)ks[i]);
			m.wl_gen = f_gen;
			m.wl_has = true;
			m.wl_new = false;
			m.wl_dirty = false;
			m.wl_val = (double)vs[i];
		}
	}
	if (!open.is_empty()) {
		Array ks = open.keys();
		const int64_t n = ks.size();
		for (int64_t i = 0; i < n; i++) cell_memo_f((int64_t)ks[i]).open = true;
	}
	if (!open_wait.is_empty()) {
		Array ks = open_wait.keys();
		Array vs = open_wait.values();
		const int64_t n = ks.size();
		for (int64_t i = 0; i < n; i++) {
			CellMemo &c = cell_memo_f((int64_t)ks[i]);
			c.wait = true;
			c.wait_t = (double)vs[i];
		}
	}
	const int32_t *rp = roots.ptr();
	for (int64_t i = 0; i < roots.size(); i++) cell_f(rp[i], cam);
	// write back: the want list (new keys in the order this pass inserted them; lowered ones in place)
	for (int64_t u : f_wl_new) {
		want_list[u] = f_u[(size_t)u].wl_val;
		f_writes++;
	}
	for (int64_t u : f_wl_old) {
		want_list[u] = f_u[(size_t)u].wl_val;
		f_writes++;
	}
	if (keep) {
		for (int64_t e : f_open_log) {
			if (e >= 0) open[e] = true;
			else open.erase(-e - 1);
		}
		for (int64_t e : f_wait_log) {
			if (e >= 0) open_wait[e] = now;
			else open_wait.erase(-e - 1);
		}
		for (double x : f_stalls) open_stalls.append(x);
		for (int64_t si : f_sub_dirty) sub_vi[si] = f_s[(size_t)si].vi;
		f_writes += (int64_t)(f_open_log.size() + f_wait_log.size() + f_stalls.size() + f_sub_dirty.size());
		if (!f_out.empty()) {
			PackedInt64Array pk;
			pk.resize((int64_t)f_out.size());
			int64_t *w = pk.ptrw();
			for (size_t i = 0; i < f_out.size(); i++) w[i] = f_out[i];
			Array out = p_out;
			out.append_array(Array(pk));
		}
	}
	counters.set(0, f_wants);
	counters.set(1, f_readies);
	counters.set(2, f_units);
	counters.set(3, f_writes);
	// drop every reference (the dictionaries, and the packed arrays: a held one is copied when the streamer writes it,
	// e.g. c_lbox in _room_cell_boxes)
	f_sd.clear();
	st = Dictionary();
	want_list = Dictionary();
	open = Dictionary();
	sub_vi = Dictionary();
	open_wait = Dictionary();
	lod_keep = Dictionary();
	room_iid = Dictionary();
	room_near = Dictionary();
	es_active = Dictionary();
	open_radius = Dictionary();
	open_stalls = Array();
	variants = Array();
	u_gate = PackedByteArray();
	c_level = PackedByteArray();
	c_open = PackedByteArray();
	roots = PackedInt32Array();
	c_self = c_ch_off = c_ch = c_sub_off = c_sub = c_tm_off = c_tm_u = c_tm_m = PackedInt32Array();
	s_core = s_var = s_tm_off = s_tm_u = s_tm_m = s_es_off = s_es_u = s_es_k = PackedInt32Array();
	c_aabb = c_rad = c_lbox = s_aabb = s_lbox = PackedFloat32Array();
	es_keys = PackedStringArray();
	return counters;
}
