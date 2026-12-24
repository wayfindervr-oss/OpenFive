// Memory round 4 (11-01): this library's own C++ heap, counted (qc_heap_count.cpp).
#pragma once
#include <cstdint>

int64_t qc_heap_bytes();        // live bytes (the allocator's usable size of each block)
int64_t qc_heap_allocs();       // live blocks
int64_t qc_heap_total_allocs(); // blocks ever allocated
