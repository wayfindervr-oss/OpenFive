"""Run story scripts in the reference interpreter with logging native stubs
(``python -m gta5.ysc_run startup --frames 300``).

Natives with obvious, engine-independent semantics (BUILTIN, SYSTEM, MISC
math/strings/bits, script lifecycle) are implemented; every other native
is a stub that returns zeros and is logged. The run stops at the first
*blocking dependency*: a frame in which every live thread only waits on
natives whose stubbed result cannot change (detected as N identical frames
of native calls in a row). Logs go to ``_tools/cache/ysc/runs``.
"""

from __future__ import annotations

import argparse
import json
import math
import random
import struct
from collections import Counter
from pathlib import Path

from .hashes import joaat
from .paths import cache_dir
from .ysc import ScriptProgram, parse_ysc
from .ysc_vm import (
    STATE_ERROR, STATE_KILLED, STATE_WAITING, Thread, Vm, as_float, as_int, f32, is_ptr, wrap32,
)


def _s(vm: Vm, t: Thread, v) -> str:
    return vm.read_string(t, v) or ""


def install_core(vm: Vm, seed: int = 0) -> None:
    """Natives whose behaviour does not depend on the game world."""
    rng = random.Random(seed)
    loaded: dict[str, int] = {}  # name -> frame of the request (scripts stream in asynchronously)
    r = vm.register

    # BUILTIN / SYSTEM
    r("WAIT", lambda vm, t, a: vm.wait(t, as_int(a[0])))
    r("GET_GAME_TIMER", lambda vm, t, a: wrap32(vm.time_ms))
    r("TIMESTEP", lambda vm, t, a: f32(vm.frame_ms / 1000.0))
    r("GET_FRAME_TIME", lambda vm, t, a: f32(vm.frame_ms / 1000.0))
    r("GET_FRAME_COUNT", lambda vm, t, a: wrap32(vm.frame))

    timers: dict[tuple[int, str], int] = {}
    r("SETTIMERA", lambda vm, t, a: timers.__setitem__((t.tid, "a"), vm.time_ms - as_int(a[0])))
    r("SETTIMERB", lambda vm, t, a: timers.__setitem__((t.tid, "b"), vm.time_ms - as_int(a[0])))
    r("TIMERA", lambda vm, t, a: wrap32(vm.time_ms - timers.get((t.tid, "a"), t.start_ms)))
    r("TIMERB", lambda vm, t, a: wrap32(vm.time_ms - timers.get((t.tid, "b"), t.start_ms)))

    for nm, fn in {
        "SIN": lambda x: math.sin(math.radians(x)), "COS": lambda x: math.cos(math.radians(x)),
        "SQRT": lambda x: math.sqrt(x) if x >= 0 else 0.0, "ABSF": abs, "ASIN": lambda x: math.degrees(math.asin(max(-1, min(1, x)))),
        "ACOS": lambda x: math.degrees(math.acos(max(-1, min(1, x)))), "TAN": lambda x: math.tan(math.radians(x)),
        "ATAN": lambda x: math.degrees(math.atan(x)), "LOG10": lambda x: math.log10(x) if x > 0 else 0.0,
    }.items():
        r(nm, lambda vm, t, a, fn=fn: f32(fn(as_float(a[0]))))
    r("ATAN2", lambda vm, t, a: f32(math.degrees(math.atan2(as_float(a[0]), as_float(a[1])))))
    r("POW", lambda vm, t, a: f32(math.pow(as_float(a[0]), as_float(a[1]))) if as_float(a[0]) >= 0 or float(as_float(a[1])).is_integer() else 0.0)
    r("ABSI", lambda vm, t, a: wrap32(abs(as_int(a[0]))))
    r("FLOOR", lambda vm, t, a: wrap32(math.floor(as_float(a[0]))))
    r("CEIL", lambda vm, t, a: wrap32(math.ceil(as_float(a[0]))))
    r("ROUND", lambda vm, t, a: wrap32(math.floor(as_float(a[0]) + 0.5)))
    r("TO_FLOAT", lambda vm, t, a: f32(float(as_int(a[0]))))
    r("SHIFT_LEFT", lambda vm, t, a: wrap32(as_int(a[0]) << (as_int(a[1]) & 31)))
    r("SHIFT_RIGHT", lambda vm, t, a: wrap32((as_int(a[0]) & 0xFFFFFFFF) >> (as_int(a[1]) & 31)))
    r("VMAG", lambda vm, t, a: f32(math.sqrt(sum(as_float(x) ** 2 for x in a[:3]))))
    r("VMAG2", lambda vm, t, a: f32(sum(as_float(x) ** 2 for x in a[:3])))
    r("VDIST", lambda vm, t, a: f32(math.dist([as_float(x) for x in a[:3]], [as_float(x) for x in a[3:6]])))
    r("VDIST2", lambda vm, t, a: f32(sum((as_float(p) - as_float(q)) ** 2 for p, q in zip(a[:3], a[3:6]))))

    def start(vm: Vm, t: Thread, a, args=None):
        name = _s(vm, t, a[0])
        return vm.start_thread(name, args) if name else 0

    def start_hash(vm: Vm, t: Thread, a, args=None):
        h = as_int(a[0]) & 0xFFFFFFFF
        name = vm_script_by_hash(vm, h)
        return vm.start_thread(name, args) if name else 0

    def read_args(vm, t, p, n):
        mem, i = vm.space(t, p)
        return list(mem[i : i + n])

    r("START_NEW_SCRIPT", start)
    r("START_NEW_SCRIPT_WITH_ARGS", lambda vm, t, a: start(vm, t, a, read_args(vm, t, a[1], as_int(a[2]))))
    r("START_NEW_SCRIPT_WITH_NAME_HASH", start_hash)
    r("START_NEW_SCRIPT_WITH_NAME_HASH_AND_ARGS",
      lambda vm, t, a: start_hash(vm, t, a, read_args(vm, t, a[1], as_int(a[2]))))
    r("TERMINATE_THIS_THREAD", lambda vm, t, a: setattr(t, "state", STATE_KILLED))
    r("TERMINATE_THREAD", lambda vm, t, a: vm.kill(as_int(a[0])))
    r("IS_THREAD_ACTIVE", lambda vm, t, a: 1 if as_int(a[0]) in vm.threads and vm.threads[as_int(a[0])].state not in (STATE_KILLED, STATE_ERROR) else 0)
    r("GET_ID_OF_THIS_THREAD", lambda vm, t, a: t.tid)
    r("GET_THIS_SCRIPT_NAME", lambda vm, t, a: vm.string_ptr_for(t, t.name))
    r("GET_HASH_OF_THIS_SCRIPT_NAME", lambda vm, t, a: wrap32(joaat(t.name)))

    def request(vm, t, a):
        n = _s(vm, t, a[0]).lower()
        if n not in loaded and vm.load_program(n) is not None:
            loaded[n] = vm.frame

    def request_hash(vm, t, a):
        n = vm_script_by_hash(vm, as_int(a[0]) & 0xFFFFFFFF)
        if n and n not in loaded and vm.load_program(n) is not None:
            loaded[n] = vm.frame

    def is_loaded(vm, n) -> int:
        # available from the frame after the request, like the engine (natives_system.gd)
        return 1 if n is not None and n in loaded and loaded[n] < vm.frame else 0

    r("REQUEST_SCRIPT", request)
    r("REQUEST_SCRIPT_WITH_NAME_HASH", request_hash)
    r("HAS_SCRIPT_LOADED", lambda vm, t, a: is_loaded(vm, _s(vm, t, a[0]).lower()))
    r("HAS_SCRIPT_WITH_NAME_HASH_LOADED", lambda vm, t, a: is_loaded(vm, vm_script_by_hash(vm, as_int(a[0]) & 0xFFFFFFFF)))
    r("DOES_SCRIPT_EXIST", lambda vm, t, a: 1 if vm_script_exists(vm, _s(vm, t, a[0])) else 0)
    r("DOES_SCRIPT_WITH_NAME_HASH_EXIST", lambda vm, t, a: 1 if vm_script_by_hash(vm, as_int(a[0]) & 0xFFFFFFFF) else 0)
    r("SET_SCRIPT_AS_NO_LONGER_NEEDED", lambda vm, t, a: None)
    r("SET_SCRIPT_WITH_NAME_HASH_AS_NO_LONGER_NEEDED", lambda vm, t, a: None)
    r("GET_NUMBER_OF_THREADS_RUNNING_THE_SCRIPT_WITH_THIS_HASH",
      lambda vm, t, a: sum(1 for th in vm.threads.values() if joaat(th.name) == (as_int(a[0]) & 0xFFFFFFFF) and th.state not in (STATE_KILLED, STATE_ERROR)))

    # MISC: strings, bits, hashes, random
    r("GET_HASH_KEY", lambda vm, t, a: wrap32(joaat(_s(vm, t, a[0]))))
    r("ARE_STRINGS_EQUAL", lambda vm, t, a: 1 if _s(vm, t, a[0]) == _s(vm, t, a[1]) else 0)
    r("COMPARE_STRINGS", lambda vm, t, a: _compare(_s(vm, t, a[0]), _s(vm, t, a[1]), as_int(a[2]), as_int(a[3])))
    r("IS_STRING_NULL", lambda vm, t, a: 1 if vm.read_string(t, a[0]) is None else 0)
    r("IS_STRING_NULL_OR_EMPTY", lambda vm, t, a: 1 if not vm.read_string(t, a[0]) else 0)
    r("GET_LENGTH_OF_LITERAL_STRING", lambda vm, t, a: len(_s(vm, t, a[0])))
    r("GET_LENGTH_OF_LITERAL_STRING_IN_BYTES", lambda vm, t, a: len(_s(vm, t, a[0]).encode("utf-8")))

    def string_to_int(vm, t, a):
        s = _s(vm, t, a[0])
        try:
            v = int(s)
        except ValueError:
            return 0
        vm.store(t, a[1], wrap32(v))
        return 1

    r("STRING_TO_INT", string_to_int)

    def set_bit(vm, t, a, on=True):
        v = as_int(vm.load(t, a[0]))
        b = 1 << (as_int(a[1]) & 31)
        vm.store(t, a[0], wrap32(v | b if on else v & ~b))

    r("SET_BIT", set_bit)
    r("CLEAR_BIT", lambda vm, t, a: set_bit(vm, t, a, False))
    r("IS_BIT_SET", lambda vm, t, a: (as_int(a[0]) >> (as_int(a[1]) & 31)) & 1)
    r("SET_BITS_IN_RANGE", lambda vm, t, a: _set_bits(vm, t, a))
    r("GET_BITS_IN_RANGE", lambda vm, t, a: wrap32((as_int(a[0]) >> as_int(a[1])) & ((1 << (as_int(a[2]) - as_int(a[1]) + 1)) - 1)))
    r("GET_RANDOM_INT_IN_RANGE", lambda vm, t, a: rng.randrange(as_int(a[0]), max(as_int(a[0]) + 1, as_int(a[1]))))
    r("GET_RANDOM_FLOAT_IN_RANGE", lambda vm, t, a: f32(rng.uniform(as_float(a[0]), as_float(a[1]))))
    r("GET_RANDOM_MWC_INT_IN_RANGE", lambda vm, t, a: rng.randrange(as_int(a[0]), max(as_int(a[0]) + 1, as_int(a[1]))))
    r("SET_RANDOM_SEED", lambda vm, t, a: rng.seed(as_int(a[0])))
    r("GET_DISTANCE_BETWEEN_COORDS", lambda vm, t, a: f32(
        math.dist([as_float(x) for x in a[:3]], [as_float(x) for x in a[3:6]]) if as_int(a[6]) else
        math.dist([as_float(x) for x in a[:2]], [as_float(x) for x in a[3:5]])))
    r("GET_HEADING_FROM_VECTOR_2D", lambda vm, t, a: f32(math.degrees(math.atan2(-as_float(a[0]), as_float(a[1]))) % 360.0))
    r("ABSF", lambda vm, t, a: f32(abs(as_float(a[0]))))
    r("ABSI", lambda vm, t, a: wrap32(abs(as_int(a[0]))))


def _compare(a: str, b: str, case_sensitive: int, n: int) -> int:
    if not case_sensitive:
        a, b = a.lower(), b.lower()
    if n > 0:
        a, b = a[:n], b[:n]
    return (a > b) - (a < b)


def _set_bits(vm: Vm, t: Thread, a: list) -> None:
    lo, hi, val = as_int(a[1]), as_int(a[2]), as_int(a[3])
    mask = ((1 << (hi - lo + 1)) - 1) << lo
    v = as_int(vm.load(t, a[0]))
    vm.store(t, a[0], wrap32((v & ~mask) | ((val << lo) & mask)))


def vm_script_by_hash(vm: Vm, h: int) -> str | None:
    names = getattr(vm, "script_names", None) or []
    for n in names:
        if joaat(n) == h:
            return n
    return None


def vm_script_exists(vm: Vm, name: str) -> bool:
    return name.lower() in set(getattr(vm, "script_names", None) or [])


def _string_ptr_for(self: Vm, t: Thread, text: str) -> int:
    """A pointer to a VM-owned string (for natives returning const char*)."""
    pool = getattr(self, "_pool", None)
    if pool is None:
        pool = self._pool = ScriptProgram("__strings__", 0, 0, b"", 0, [], [], b"")
        self.add_program(pool)
    key = text.encode("latin-1", "replace") + b"\0"
    i = pool.strings.find(key)
    if i < 0:
        i = len(pool.strings)
        pool.strings += key
    from .ysc_vm import SPACE_SHIFT, STRINGS

    return ((STRINGS | self.program_ids["__strings__"]) << SPACE_SHIFT) | i


Vm.string_ptr_for = _string_ptr_for  # type: ignore[attr-defined]


# ---------------------------------------------------------------------------
# State digests, in the format of the game-side capture
# (scripts/script_vm/proposals/capture_script_trace.patch)

GLOBAL_CHUNK = 512


def slot_low32(v) -> int:
    """The low 32 bits of a slot as the game holds them (ints, float32 bits)."""
    if isinstance(v, float):
        return struct.unpack("<I", struct.pack("<f", f32(v)))[0]
    return v & 0xFFFFFFFF


def fnv64_low32(values) -> int:
    h = 14695981039346656037
    for v in values:
        x = slot_low32(v)
        for b in range(4):
            h ^= (x >> (8 * b)) & 0xFF
            h = (h * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return h


def state_digest(vm: Vm, blocks: list[tuple[int, int]]) -> str:
    """timer / running scripts / global chunk hashes, one item per line."""
    lines = [f"timer,{wrap32(vm.time_ms)}", f"frame,{vm.frame}"]
    running: Counter = Counter(t.name.lower() for t in vm.threads.values() if t.state not in (STATE_KILLED, STATE_ERROR))
    lines += [f"running,{n},{k}" for n, k in sorted(running.items())]
    g = vm.globals
    for block, size in blocks:
        base = block << 18
        for c0 in range(0, size, GLOBAL_CHUNK):
            end = min(size, c0 + GLOBAL_CHUNK)
            vals = [g[base + i] if base + i < len(g) else 0 for i in range(c0, end)]
            lines.append(f"globals,{block},{c0},{fnv64_low32(vals):016x}")
    return "\n".join(lines) + "\n"


def global_blocks(progs) -> list[tuple[int, int]]:
    """(block, size) for every program that defines a global block."""
    sizes: dict[int, int] = {}
    for p in progs:
        if p.globals:
            sizes[p.global_block] = max(sizes.get(p.global_block, 0), len(p.globals))
    return sorted(sizes.items())


class Runner:
    def __init__(self, resolver=None, programs: dict[str, ScriptProgram] | None = None, loader=None) -> None:
        self.resolver = resolver
        self.vm = Vm(loader=loader or (lambda n: (programs or {}).get(n)),
                     namer=(resolver.name if resolver else None))
        self.vm.script_names = sorted((programs or {}).keys())
        install_core(self.vm)
        self.stub_calls: Counter = Counter()
        self.first_seen: dict[int, tuple[int, str]] = {}

        def unknown(vm: Vm, t: Thread, h: int, args: list, retc: int):
            self.stub_calls[h] += 1
            self.first_seen.setdefault(h, (vm.frame, t.name))
            return None

        self.vm.unknown = unknown

    digest_at: dict[int, str] = {}  # frame -> file to write a state digest to
    digest_blocks: list[tuple[int, int]] = []

    def run(self, root: str | list[str], frames: int, stall_frames: int = 30) -> dict:
        """Runs ``root`` (or a boot sequence: each script starts when the
        previous one's thread has ended, the way the game starts ``main``
        after ``startup``)."""
        vm = self.vm
        boot = [root] if isinstance(root, str) else list(root)
        cur_tid = vm.start_thread(boot.pop(0))
        sigs: list[tuple] = []
        stalled_at = None
        for _ in range(frames):
            if boot and cur_tid not in vm.threads:
                cur_tid = vm.start_thread(boot.pop(0))
                sigs.clear()
            n0 = len(vm.log)
            if vm.frame in self.digest_at:
                Path(self.digest_at[vm.frame]).write_text(state_digest(vm, self.digest_blocks), encoding="utf-8")
            vm.tick()
            calls = tuple((c.thread, c.hash) for c in vm.log[n0:])
            sigs.append(calls)
            if len(vm.log) > 200_000:
                del vm.log[:100_000]
            if not vm.threads and not boot:
                break
            if not boot and all(t.state in (STATE_WAITING,) for t in vm.threads.values()) and len(sigs) >= stall_frames:
                tail = sigs[-stall_frames:]
                if all(s == tail[0] for s in tail):
                    stalled_at = vm.frame - stall_frames
                    break
        return {
            "frames": vm.frame,
            "stalled_at": stalled_at,
            "threads": {t.name + f"#{t.tid}": {"state": t.state, "pc": f"0x{t.pc:X}", "insns": t.insns, "error": t.error}
                        for t in vm.threads.values()},
            "loop_natives": [self._label(h) for h in dict.fromkeys(h for _th, h in (sigs[-1] if sigs else ()))],
        }

    def _label(self, h: int) -> str:
        if self.resolver is not None:
            n = self.resolver.name(h)
            if n:
                return n
        return f"0x{h:016X}"


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("root", nargs="?", default="startup,main", help="script, or comma-separated boot sequence")
    ap.add_argument("--frames", type=int, default=600)
    ap.add_argument("--stall", type=int, default=30)
    ap.add_argument("--digest-at", default="", help="comma-separated seconds after boot: write state digests "
                    "(same format as the game-side script trace) to _tools/cache/ysc/runs/digest/t<s>.txt")
    a = ap.parse_args()
    from .ysc_install import story_scripts
    from .ysc_natives import NativeResolver

    srcs = story_scripts()
    cache: dict[str, ScriptProgram] = {}

    def loader(n: str) -> ScriptProgram | None:
        if n not in srcs:
            return None
        if n not in cache:
            cache[n] = srcs[n].load()
        return cache[n]

    resolver = NativeResolver.load()
    run = Runner(resolver, loader=loader)
    run.vm.script_names = sorted(srcs)
    if a.digest_at:
        ddir = cache_dir() / "ysc" / "runs" / "digest"
        ddir.mkdir(parents=True, exist_ok=True)
        run.digest_at = {int(round(float(s) * 1000 / run.vm.frame_ms)): str(ddir / f"t{s.strip()}.txt")
                         for s in a.digest_at.split(",")}
        run.digest_blocks = json.loads((cache_dir() / "ysc" / "global_blocks.json").read_text())
    res = run.run(a.root.split(","), a.frames, a.stall)
    out = cache_dir() / "ysc" / "runs"
    out.mkdir(parents=True, exist_ok=True)
    calls = Counter(c.hash for c in run.vm.log)
    rows = []
    for h, c in calls.most_common():
        nm = resolver.resolve(h)
        rows.append({"hash": f"{h:016X}", "name": nm.label if nm.info else None, "source": nm.source, "calls": c,
                     "implemented": run.vm.natives_by_hash.get(h) is not None})
    res["natives"] = rows
    res["scripts_started"] = sorted({c.thread for c in run.vm.log})
    tag = a.root.replace(",", "+")
    (out / f"{tag}.json").write_text(json.dumps(res, indent=1), encoding="utf-8")
    with open(out / f"{tag}_calls.log", "w", encoding="utf-8") as f:
        for c in run.vm.log[-20000:]:
            f.write(f"{c.frame:5d} {c.thread:24s} {c.name or f'0x{c.hash:016X}'} {c.args} -> {c.result}\n")
    print(json.dumps({k: v for k, v in res.items() if k != "natives"}, indent=1))
    impl = sum(1 for r in rows if r["implemented"])
    print(f"distinct natives called: {len(rows)} (implemented {impl}, named {sum(1 for r in rows if r['name'])})")


if __name__ == "__main__":
    main()
