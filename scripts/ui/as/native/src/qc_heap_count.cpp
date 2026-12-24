// Memory round 4 (11-01): this library's own C++ heap (std containers, new / delete), counted. The global
// operator new / delete are replaced in this shared library only (symbols are hidden: other modules keep theirs),
// and count the allocator's usable size of every live block. Godot-side allocations (godot-cpp memnew, Variant,
// String, PackedArrays) go through the engine's allocator and are in Godot's static memory, not here.
// Identical file in scripts/ui/as/native/src (one copy per library).
#include "qc_heap_count.h"

#include <atomic>
#include <cstdlib>
#include <new>

#if defined(_WIN32)
#include <malloc.h>
#define QC_USABLE(p) _msize(p)
#else
#include <malloc.h>
#define QC_USABLE(p) malloc_usable_size(p)
#endif

static std::atomic<int64_t> g_bytes{ 0 };
static std::atomic<int64_t> g_allocs{ 0 };
static std::atomic<int64_t> g_total{ 0 };

int64_t qc_heap_bytes() { return g_bytes.load(std::memory_order_relaxed); }
int64_t qc_heap_allocs() { return g_allocs.load(std::memory_order_relaxed); }
int64_t qc_heap_total_allocs() { return g_total.load(std::memory_order_relaxed); }

static inline void *qc_alloc(size_t n) {
	void *p = std::malloc(n ? n : 1);
	if (!p) {
		std::abort();
	}
	g_bytes.fetch_add((int64_t)QC_USABLE(p), std::memory_order_relaxed);
	g_allocs.fetch_add(1, std::memory_order_relaxed);
	g_total.fetch_add(1, std::memory_order_relaxed);
	return p;
}

static inline void qc_free(void *p) {
	if (!p) {
		return;
	}
	g_bytes.fetch_sub((int64_t)QC_USABLE(p), std::memory_order_relaxed);
	g_allocs.fetch_sub(1, std::memory_order_relaxed);
	std::free(p);
}

void *operator new(size_t n) { return qc_alloc(n); }
void *operator new[](size_t n) { return qc_alloc(n); }
void *operator new(size_t n, const std::nothrow_t &) noexcept { return qc_alloc(n); }
void *operator new[](size_t n, const std::nothrow_t &) noexcept { return qc_alloc(n); }
void operator delete(void *p) noexcept { qc_free(p); }
void operator delete[](void *p) noexcept { qc_free(p); }
void operator delete(void *p, size_t) noexcept { qc_free(p); }
void operator delete[](void *p, size_t) noexcept { qc_free(p); }
void operator delete(void *p, const std::nothrow_t &) noexcept { qc_free(p); }
void operator delete[](void *p, const std::nothrow_t &) noexcept { qc_free(p); }
