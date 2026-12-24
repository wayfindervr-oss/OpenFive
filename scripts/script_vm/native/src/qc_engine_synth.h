// Main-thread round 4 (11-10): the engine sound's grain synthesis (scripts/audio/engine_granular.gd, _render_voice /
// _next_grain) as a native. The synth thread spent 57-116 ms a second of GDScript in that loop on the headset (the
// third busiest thread of the game, on cores the main thread needs). The arithmetic is the script's, operation by
// operation, in the script's types (GDScript floats are doubles; the samples and the output are 32-bit), with
// floating-point contraction off, so the buffers are the same sample for sample (scripts/audio/tests/test_engine_synth_native.gd).
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>

#include <vector>

namespace godot {

class QcEngineSynth : public RefCounted {
	GDCLASS(QcEngineSynth, RefCounted)

	struct Voice {
		PackedFloat32Array pcm;       // shared with the script's bank cache (read only)
		PackedFloat32Array grains;    // [start sample, cycle Hz] per grain
		PackedInt32Array loop_next;
		PackedFloat32Array loop_lo;
		PackedFloat32Array loop_hi;
		int64_t count = 0;
		bool idle = false;
		bool exhaust = false;
		// the playback state (the script's v["gi"], v["pos"], ...)
		int64_t gi = 0;
		double pos = 0.0;
		double xf_p = 0.0;
		double xf_step = 1.0;
		int64_t xf_left = 0;
		int64_t xf_len = 1;
		int64_t lim = 0;
	};
	std::vector<Voice> voices;
	int64_t limit_play = 0;
	int64_t limit_skip = 0;

	static int64_t next_grain(const Voice &v, const float *g, int64_t count, int64_t gi, double target, bool idle);
	void render_voice(Voice &v, Vector2 *buf, int64_t n, double gain, double target, bool lim_work);

protected:
	static void _bind_methods();

public:
	int add_voice(const PackedFloat32Array &pcm, const PackedFloat32Array &grains, int64_t count,
			const PackedInt32Array &loop_next, const PackedFloat32Array &loop_lo, const PackedFloat32Array &loop_hi,
			bool idle, bool exhaust);
	void set_limiter(int64_t play, int64_t skip);
	int get_voice_count() const;
	Array render(int64_t n, const PackedFloat32Array &gains, double hz, double hz_idle, bool limiter);
	Array get_state(int vi) const;
	void set_state(int vi, const Array &st);
};

} // namespace godot
