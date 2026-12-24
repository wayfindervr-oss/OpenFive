// Memory round 4 (11-01): native memory diagnostics (see native_mem.h).
#include "native_mem.h"
#include "qc_heap_count.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <malloc.h>
#include <windows.h>
#else
#include <dlfcn.h>
#include <malloc.h>
#endif

using namespace godot;

void NativeMem::_bind_methods() {
	ClassDB::bind_static_method("NativeMem", D_METHOD("mallinfo_stats"), &NativeMem::mallinfo_stats);
	ClassDB::bind_static_method("NativeMem", D_METHOD("malloc_info_text"), &NativeMem::malloc_info_text);
	ClassDB::bind_static_method("NativeMem", D_METHOD("read_text", "path", "max_bytes"), &NativeMem::read_text);
	ClassDB::bind_static_method("NativeMem", D_METHOD("smaps_by_kind"), &NativeMem::smaps_by_kind);
	ClassDB::bind_static_method("NativeMem", D_METHOD("purge"), &NativeMem::purge);
	ClassDB::bind_static_method("NativeMem", D_METHOD("lib_heap"), &NativeMem::lib_heap);
	ClassDB::bind_static_method("NativeMem", D_METHOD("heap_walk"), &NativeMem::heap_walk);
}

Dictionary NativeMem::mallinfo_stats() {
	Dictionary d;
#if defined(__ANDROID__) || defined(__linux__)
	struct mallinfo mi = ::mallinfo();
	d["arena"] = (int64_t)(size_t)mi.arena;
	d["hblkhd"] = (int64_t)(size_t)mi.hblkhd;
	d["uordblks"] = (int64_t)(size_t)mi.uordblks;
	d["fordblks"] = (int64_t)(size_t)mi.fordblks;
	d["usmblks"] = (int64_t)(size_t)mi.usmblks;
	d["ordblks"] = (int64_t)(size_t)mi.ordblks;
#endif
	return d;
}

String NativeMem::malloc_info_text() {
#if defined(__ANDROID__) || defined(__linux__)
	char *buf = nullptr;
	size_t len = 0;
	typedef int (*MallocInfoFn)(int, FILE *);
	MallocInfoFn fn = (MallocInfoFn)dlsym(RTLD_DEFAULT, "malloc_info");
	if (!fn) return String();
	FILE *f = open_memstream(&buf, &len);
	if (!f) return String();
	fn(0, f);
	fclose(f);
	String s = buf ? String::utf8(buf, (int64_t)len) : String();
	std::free(buf);
	return s;
#else
	return String();
#endif
}

String NativeMem::read_text(const String &path, int64_t max_bytes) {
	CharString p = path.utf8();
	FILE *f = fopen(p.get_data(), "rb");
	if (!f) return String();
	std::string out;
	char tmp[65536];
	size_t n;
	while ((n = fread(tmp, 1, sizeof(tmp), f)) > 0) {
		out.append(tmp, n);
		if (max_bytes > 0 && (int64_t)out.size() >= max_bytes) break;
	}
	fclose(f);
	return String::utf8(out.data(), (int64_t)out.size());
}

static std::string smaps_kind(const char *name) {
	while (*name == ' ' || *name == '\t') name++;
	std::string n(name);
	while (!n.empty() && (n.back() == '\n' || n.back() == '\r' || n.back() == ' ')) n.pop_back();
	if (n.empty()) return "[anon]";
	if (n.rfind("[anon:", 0) == 0) {
		// [anon:scudo:primary], [anon:libc_malloc], [anon:dalvik-...], [anon:stack_and_tls:123] ...
		std::string k = n;
		size_t colon2 = k.find(':', 6);
		if (k.rfind("[anon:dalvik-", 0) == 0) return "[anon:dalvik]";
		if (k.rfind("[anon:stack_and_tls", 0) == 0) return "[anon:stack_and_tls]";
		if (k.rfind("[anon:scudo:", 0) == 0) return k;
		if (colon2 != std::string::npos && k.rfind("[anon:", 0) == 0 && k.find("scudo") == std::string::npos) {
			// keep the first component only (e.g. [anon:thread signal stack:...])
			return k.substr(0, colon2) + "]";
		}
		return k;
	}
	if (n.rfind("/dev/kgsl", 0) == 0) return "/dev/kgsl";
	if (n.rfind("/dmabuf", 0) == 0 || n.find("dmabuf") != std::string::npos) return "dmabuf";
	if (n.rfind("/dev/ashmem", 0) == 0 || n.rfind("/memfd:", 0) == 0) {
		size_t sp = n.find(' ');
		return sp == std::string::npos ? n.substr(0, 40) : n.substr(0, sp);
	}
	if (n == "[heap]" || n == "[stack]" || n == "[vdso]" || n == "[vvar]") return n;
	auto ends = [&](const char *suf) {
		size_t l = strlen(suf);
		return n.size() >= l && n.compare(n.size() - l, l, suf) == 0;
	};
	if (n.find(".so") != std::string::npos) {
		size_t sl = n.rfind('/');
		std::string base = sl == std::string::npos ? n : n.substr(sl + 1);
		// our libraries and Godot's by name, the system's together
		if (base.find("godot") != std::string::npos || base.find("ysc") != std::string::npos || base.find("avm1") != std::string::npos ||
				base.find("openxr") != std::string::npos || base.find("vulkan") != std::string::npos || base.find("adreno") != std::string::npos ||
				base.find("gsl") != std::string::npos || base.find("llvm") != std::string::npos)
			return "so:" + base;
		return "so:other";
	}
	if (ends(".apk")) return "apk";
	if (ends(".pck")) return "pck";
	if (ends(".jar") || ends(".dex") || ends(".odex") || ends(".vdex") || ends(".oat") || ends(".art")) return "java-file";
	if (n.rfind("/data/", 0) == 0 || n.rfind("/storage/", 0) == 0 || n.rfind("/sdcard/", 0) == 0) return "data-file";
	return "other-file";
}

Dictionary NativeMem::smaps_by_kind() {
	Dictionary d;
	FILE *f = fopen("/proc/self/smaps", "rb");
	if (!f) return d;
	std::map<std::string, int64_t[6]> acc;
	char line[1024];
	int64_t *cur = nullptr;
	while (fgets(line, sizeof(line), f)) {
		// header: "7f12-7f34 rw-p 00000000 00:00 0    [anon:scudo:primary]"
		char *sp = strchr(line, ' ');
		char *dash = strchr(line, '-');
		if (sp && dash && dash < sp && ((line[0] >= '0' && line[0] <= '9') || (line[0] >= 'a' && line[0] <= 'f'))) {
			// pathname: after the 5th field
			char *p = line;
			for (int k = 0; k < 5 && p; k++) {
				p = strchr(p, ' ');
				while (p && *p == ' ') p++;
			}
			std::string kind = smaps_kind(p ? p : "");
			auto it = acc.find(kind);
			if (it == acc.end()) {
				int64_t *z = acc[kind];
				for (int k = 0; k < 6; k++) z[k] = 0;
				it = acc.find(kind);
			}
			cur = it->second;
			cur[5] += 1;
			continue;
		}
		if (!cur) continue;
		int idx = -1;
		if (strncmp(line, "Rss:", 4) == 0) idx = 0;
		else if (strncmp(line, "Pss:", 4) == 0) idx = 1;
		else if (strncmp(line, "Private_Dirty:", 14) == 0) idx = 2;
		else if (strncmp(line, "Swap:", 5) == 0) idx = 3;
		else if (strncmp(line, "SwapPss:", 8) == 0) idx = 4;
		if (idx < 0) continue;
		char *c = strchr(line, ':');
		cur[idx] += strtoll(c + 1, nullptr, 10);
	}
	fclose(f);
	for (auto &kv : acc) {
		PackedInt64Array a;
		for (int k = 0; k < 6; k++) a.push_back(kv.second[k]);
		d[String::utf8(kv.first.c_str())] = a;
	}
	return d;
}

int64_t NativeMem::purge() {
#if defined(__ANDROID__)
	// (bionic: M_PURGE -101 since API 28, M_PURGE_ALL -104 since API 34; looked up at run time, the headers hide
	// mallopt below the library's API level)
	typedef int (*MalloptFn)(int, int);
	MalloptFn fn = (MalloptFn)dlsym(RTLD_DEFAULT, "mallopt");
	if (!fn) return -1;
	int r = fn(-104, 0);
	if (r == 1) return r;
	return fn(-101, 0);
#elif defined(_WIN32)
	return _heapmin() == 0 ? 1 : 0;
#else
	return -1;
#endif
}

Dictionary NativeMem::lib_heap() {
	Dictionary d;
	d["bytes"] = qc_heap_bytes();
	d["allocs"] = qc_heap_allocs();
	d["total_allocs"] = qc_heap_total_allocs();
	return d;
}

Dictionary NativeMem::heap_walk() {
	Dictionary d;
#if defined(_WIN32)
	HANDLE heaps[256];
	DWORD nh = GetProcessHeaps(256, heaps);
	if (nh > 256) nh = 256;
	int64_t busy = 0, busy_b = 0, free_b = 0, overhead = 0;
	static const int64_t edges[] = { 16, 32, 48, 64, 96, 128, 256, 512, 1024, 4096, 65536, 1048576 };
	const int ne = (int)(sizeof(edges) / sizeof(edges[0]));
	int64_t cnt[16] = { 0 }, byt[16] = { 0 };
	for (DWORD h = 0; h < nh; h++) {
		if (!HeapLock(heaps[h])) continue;
		PROCESS_HEAP_ENTRY e;
		e.lpData = nullptr;
		while (HeapWalk(heaps[h], &e)) {
			if (e.wFlags & PROCESS_HEAP_ENTRY_BUSY) {
				busy++;
				busy_b += (int64_t)e.cbData;
				overhead += (int64_t)e.cbOverhead;
				int b = 0;
				while (b < ne && (int64_t)e.cbData > edges[b]) b++;
				cnt[b]++;
				byt[b] += (int64_t)e.cbData;
			} else if (!(e.wFlags & (PROCESS_HEAP_REGION | PROCESS_HEAP_UNCOMMITTED_RANGE))) {
				free_b += (int64_t)e.cbData;
			}
		}
		HeapUnlock(heaps[h]);
	}
	d["heaps"] = (int64_t)nh;
	d["busy"] = busy;
	d["busy_bytes"] = busy_b;
	d["overhead_bytes"] = overhead;
	d["free_bytes"] = free_b;
	Dictionary by;
	for (int b = 0; b <= ne; b++) {
		PackedInt64Array a;
		a.push_back(cnt[b]);
		a.push_back(byt[b]);
		by[b < ne ? String::num_int64(edges[b]) : String("more")] = a;
	}
	d["by_size"] = by;
#endif
	return d;
}
