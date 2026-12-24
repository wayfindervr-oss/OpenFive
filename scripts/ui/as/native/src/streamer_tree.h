// The streamer's tree pass (scripts/world/streamer.gd: _cell, _sub, _want, _is_ready, _timed, _prefetch_children,
// _variant_for, _dist) as native code, for the CPU round (10-26): the headset spent ~5 ms of main thread on each of
// the two tree passes of an update (the view's, then the predicted point's). The state stays the streamer's own
// GDScript containers (_open, _open_wait, _sub_vi, _want_list, _st, open_stalls ...), read and written here in the
// same order as the GDScript, so the result (wants and their order, what is shown, the open / waiting cells) is the
// same. Lives in the AVM1 GDExtension because that is the native library the APK already ships (tools/build_apk.ps1).
// streamer.gd stays the reference: QC_NATIVE_STREAMER=0.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <vector>

class StreamerTree : public godot::RefCounted {
	GDCLASS(StreamerTree, godot::RefCounted)

protected:
	static void _bind_methods();

public:
	// One tree pass from `cam` over `roots` into `out` (streamer.gd: for r in roots: _cell(r, cam, out)).
	void tree_pass(godot::Object *streamer, const godot::Vector3 &cam, const godot::Array &out);

	// Streamer slices off the main thread (11-16): the same pass, the same order of decisions and the same arithmetic,
	// with the streamer's dictionaries read once per key and written once per changed key. Each unit's _st entry is
	// looked up once a pass (its state and "used" stamp), the want list, open, waiting and variant entries are mirrored
	// in flat arrays for the pass and written back at its end (new keys in the order the pass first inserted them,
	// erases and inserts of _open / _open_wait replayed in their order: the dictionaries end with the same keys, values
	// and order), the packed arrays are read by pointer and what is shown is gathered in one vector (no Array per open
	// cell). keep = false (the look-ahead pass): _open, _open_wait, _sub_vi, open_stalls and `out` are left as they
	// were (streamer.gd restored them from copies after the pass); its wants and "used" stamps are written as always.
	// Returns the pass's counters (tests, measurement): [wants, readiness checks, distinct units, dictionary writes].
	godot::PackedInt64Array tree_pass_fast(godot::Object *streamer, const godot::Vector3 &cam, const godot::Array &out, bool keep);

private:
	// -- tree_pass_fast's per-pass mirrors (gen-stamped: nothing is cleared between passes)
	struct UnitMemo {
		uint32_t st_gen = 0;     // st looked up this pass
		uint32_t wl_gen = 0;     // want list entry known this pass
		int32_t sd_idx = -1;     // index into f_sd (its _st entry), -1: none
		bool ready = false;
		bool used_done = false;  // "used" written this pass
		bool wl_has = false;
		bool wl_new = false;     // inserted by this pass
		bool wl_dirty = false;   // value lowered (or inserted) by this pass
		double wl_val = 0.0;
	};
	struct CellMemo {
		uint32_t gen = 0;
		bool open = false;
		bool wait = false;
		double wait_t = 0.0;
	};
	struct SubMemo {
		uint32_t gen = 0;
		bool has = false;
		bool dirty = false;
		int64_t vi = 0;
	};
	struct EsMemo {
		uint32_t gen = 0;
		bool on = false;
		bool near = false;
	};
	uint32_t f_gen = 0;
	std::vector<UnitMemo> f_u;
	std::vector<CellMemo> f_c;
	std::vector<SubMemo> f_s;
	std::vector<EsMemo> f_es;
	std::vector<godot::Dictionary> f_sd;   // the _st entries of this pass's units (dropped at its end)
	std::vector<int64_t> f_out;
	std::vector<int64_t> f_wl_new;         // want list keys this pass inserted, in order
	std::vector<int64_t> f_wl_old;         // pre-existing want list keys this pass lowered
	std::vector<int64_t> f_sub_dirty;      // sub-chunks whose variant this pass set, in first-set order
	std::vector<int64_t> f_open_log;       // _open: ci (insert) or -ci - 1 (erase), effective ones in order
	std::vector<int64_t> f_wait_log;       // _open_wait: same, inserts at f_now
	std::vector<double> f_stalls;
	double f_rad[256];
	uint32_t f_rad_gen[256] = {};
	int64_t f_hb = 0;
	bool f_wl_empty = true;
	bool f_lod_keep_empty = true;
	// raw views of the packed arrays for the pass
	const uint8_t *p_gate = nullptr, *p_level = nullptr, *p_open = nullptr;
	int64_t n_gate = 0;
	const int32_t *p_self = nullptr, *p_ch_off = nullptr, *p_ch = nullptr, *p_sub_off = nullptr, *p_sub = nullptr, *p_ctm_off = nullptr,
				  *p_ctm_u = nullptr, *p_ctm_m = nullptr, *p_core = nullptr, *p_var = nullptr, *p_stm_off = nullptr, *p_stm_u = nullptr,
				  *p_stm_m = nullptr, *p_es_off = nullptr, *p_es_u = nullptr, *p_es_k = nullptr;
	int64_t n_es_off = 0, n_ctm_off = 0, n_stm_off = 0;
	const float *p_c_aabb = nullptr, *p_c_rad = nullptr, *p_c_lbox = nullptr, *p_s_aabb = nullptr, *p_s_lbox = nullptr;
	int64_t f_wants = 0, f_readies = 0, f_writes = 0, f_units = 0;

	UnitMemo &unit_f(int64_t u);
	void touch_st_f(int64_t u, UnitMemo &m);
	void want_f(int64_t u, double d);
	bool is_ready_f(int64_t u);
	CellMemo &cell_memo_f(int64_t ci);
	SubMemo &sub_memo_f(int64_t si);
	double radius_f(int64_t lv);
	bool cell_f(int64_t ci, const godot::Vector3 &cam);
	bool sub_f(int64_t si, const godot::Vector3 &cam);
	void timed_f(const int32_t *off, const int32_t *tu, const int32_t *tmask, int64_t i, double d);
	void prefetch_children_f(int64_t ci, const godot::Vector3 &cam);
	int64_t variant_for_f(int64_t si, double d);
	static double dist_f(const godot::Vector3 &p, const float *v, int64_t i);

	// read at the start of each pass
	godot::PackedByteArray u_gate, c_level, c_open;
	godot::PackedInt32Array roots, c_self, c_ch_off, c_ch, c_sub_off, c_sub, c_tm_off, c_tm_u, c_tm_m, s_core, s_var, s_tm_off,
			s_tm_u, s_tm_m, s_es_off, s_es_u, s_es_k;
	godot::PackedFloat32Array c_aabb, c_rad, c_lbox, s_aabb, s_lbox;
	godot::PackedStringArray es_keys;
	godot::Dictionary open_radius, es_active, st, want_list, open, sub_vi, open_wait, lod_keep, room_iid, room_near;
	godot::Array variants, open_stalls;
	double far_distance = 0, hysteresis = 1, open4_scale = 1, prefetch = 1, hd_scale = 1, hour = 0, now = 0, pred_extra = 0;
	bool predicting = false;
	bool warm_wants = true;   // streamer.gd warm_wants (QC_NATIVE_WARM=0: false, the pass before round 12)
	int64_t nv = 3;
	double var_k[16];
	int64_t n_var = 0;
	double r1 = 0, r3 = 0;

	void read_props(godot::Object *streamer);
	double dist(const godot::Vector3 &p, const godot::PackedFloat32Array &a, int64_t i) const;
	void want(int64_t u, double d);
	bool is_ready(int64_t u);
	bool cell(int64_t ci, const godot::Vector3 &cam, godot::Array &out);
	bool sub(int64_t si, const godot::Vector3 &cam, godot::Array &out);
	void timed(const godot::PackedInt32Array &off, const godot::PackedInt32Array &tu, const godot::PackedInt32Array &tmask, int64_t i,
			double d, godot::Array &out);
	void prefetch_children(int64_t ci, const godot::Vector3 &cam);
	int64_t variant_for(int64_t si, double d);
	double radius(int64_t lv) const;
};
