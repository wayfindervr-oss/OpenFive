// Memory round 4 (11-01): the process's native memory as the system sees it (diagnostics for the perf log).
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>

namespace godot {

class NativeMem : public RefCounted {
	GDCLASS(NativeMem, RefCounted)

protected:
	static void _bind_methods();

public:
	// mallinfo(): arena / hblkhd (mapped), uordblks (allocated), fordblks (free) in bytes; {} where not available.
	static Dictionary mallinfo_stats();
	// malloc_info(0, ...) as text (Android scudo: per size class counts); "" elsewhere.
	static String malloc_info_text();
	// One file's text (e.g. /proc/self/smaps_rollup, /proc/self/status), at most max_bytes; "" if unreadable.
	static String read_text(const String &path, int64_t max_bytes);
	// /proc/self/smaps summed by mapping kind: {kind: [rss, pss, private_dirty, swap, swap_pss, mappings] (KB)}.
	static Dictionary smaps_by_kind();
	// Returns the allocator's free pages to the system (Android: mallopt M_PURGE_ALL / M_PURGE; Windows:
	// _heapmin). The result of the call (1 = done), -1 where not available.
	static int64_t purge();
	// This library's own C++ heap: {bytes, allocs, total_allocs}.
	static Dictionary lib_heap();
	// Windows: every process heap walked (slow: diagnostics only): {heaps, busy, busy_bytes, free_bytes, by_size}.
	static Dictionary heap_walk();
};

} // namespace godot
