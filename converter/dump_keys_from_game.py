"""Read GTA V's NG archive keys from the player's own running game.

GTA5.exe on disk is packed, so the NG keys and decrypt tables only exist in
memory once the game has started (the title/landing screen is enough). This
tool reads the game's memory with ReadProcessMemory and looks for byte windows
whose SHA-1 matches the publicly documented digests in gta5/_key_hashes.py,
the same hash-matching approach used on the exe file. Nothing is disassembled,
nothing is written to the game, and the result is cached only under
_tools/cache/gta5_keys (gitignored, never distributed).

    _tools\\py\\Scripts\\python.exe converter\\dump_keys_from_game.py [--wait 300]
"""

from __future__ import annotations

import argparse
import ctypes
import ctypes.wintypes as wt
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from gta5 import keys as K  # noqa: E402

PROCESS_QUERY_INFORMATION = 0x0400
PROCESS_VM_READ = 0x0010
MEM_COMMIT = 0x1000
PAGE_NOACCESS = 0x01
PAGE_GUARD = 0x100
TH32CS_SNAPPROCESS = 0x2
CHUNK = 16 * 1024 * 1024
OVERLAP = 4096  # > largest window (1024-byte tables), so nothing straddling a chunk edge is missed


class MEMORY_BASIC_INFORMATION(ctypes.Structure):
    _fields_ = [
        ("BaseAddress", ctypes.c_void_p),
        ("AllocationBase", ctypes.c_void_p),
        ("AllocationProtect", wt.DWORD),
        ("PartitionId", wt.WORD),
        ("RegionSize", ctypes.c_size_t),
        ("State", wt.DWORD),
        ("Protect", wt.DWORD),
        ("Type", wt.DWORD),
    ]


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [
        ("dwSize", wt.DWORD),
        ("cntUsage", wt.DWORD),
        ("th32ProcessID", wt.DWORD),
        ("th32DefaultHeapID", ctypes.c_void_p),
        ("th32ModuleID", wt.DWORD),
        ("cntThreads", wt.DWORD),
        ("th32ParentProcessID", wt.DWORD),
        ("pcPriClassBase", ctypes.c_long),
        ("dwFlags", wt.DWORD),
        ("szExeFile", ctypes.c_wchar * 260),
    ]


k32 = ctypes.WinDLL("kernel32", use_last_error=True)
k32.OpenProcess.restype = wt.HANDLE
k32.VirtualQueryEx.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.POINTER(MEMORY_BASIC_INFORMATION), ctypes.c_size_t]
k32.VirtualQueryEx.restype = ctypes.c_size_t
k32.ReadProcessMemory.argtypes = [wt.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
k32.CreateToolhelp32Snapshot.restype = wt.HANDLE


ANTI_CHEAT_PROCESSES = ("gta5_be.exe", "belaunchernew.exe", "beservice.exe", "beservice_x64.exe")


def running_anti_cheat() -> list[str]:
    """Names of any BattlEye processes currently running."""
    found: list[str] = []
    snap = k32.CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
    entry = PROCESSENTRY32W()
    entry.dwSize = ctypes.sizeof(entry)
    try:
        ok = k32.Process32FirstW(snap, ctypes.byref(entry))
        while ok:
            if entry.szExeFile.lower() in ANTI_CHEAT_PROCESSES:
                found.append(entry.szExeFile)
            ok = k32.Process32NextW(snap, ctypes.byref(entry))
    finally:
        k32.CloseHandle(snap)
    return found


def find_pid(name: str = "GTA5.exe") -> int | None:
    snap = k32.CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
    entry = PROCESSENTRY32W()
    entry.dwSize = ctypes.sizeof(entry)
    try:
        ok = k32.Process32FirstW(snap, ctypes.byref(entry))
        while ok:
            if entry.szExeFile.lower() == name.lower():
                return int(entry.th32ProcessID)
            ok = k32.Process32NextW(snap, ctypes.byref(entry))
    finally:
        k32.CloseHandle(snap)
    return None


class MODULEENTRY32W(ctypes.Structure):
    _fields_ = [
        ("dwSize", wt.DWORD),
        ("th32ModuleID", wt.DWORD),
        ("th32ProcessID", wt.DWORD),
        ("GlblcntUsage", wt.DWORD),
        ("ProccntUsage", wt.DWORD),
        ("modBaseAddr", ctypes.c_void_p),
        ("modBaseSize", wt.DWORD),
        ("hModule", wt.HMODULE),
        ("szModule", ctypes.c_wchar * 256),
        ("szExePath", ctypes.c_wchar * 260),
    ]


TH32CS_SNAPMODULE = 0x8


def main_module_range(pid: int, name: str = "GTA5.exe") -> tuple[int, int] | None:
    """(base, size) of the game's own image, where the unpacked key material lives."""
    snap = k32.CreateToolhelp32Snapshot(TH32CS_SNAPMODULE, pid)
    entry = MODULEENTRY32W()
    entry.dwSize = ctypes.sizeof(entry)
    try:
        ok = k32.Module32FirstW(snap, ctypes.byref(entry))
        while ok:
            if entry.szModule.lower() == name.lower():
                return int(entry.modBaseAddr), int(entry.modBaseSize)
            ok = k32.Module32NextW(snap, ctypes.byref(entry))
    finally:
        k32.CloseHandle(snap)
    return None


def readable_regions(handle, lo: int = 0, hi: int = 0x7FFFFFFFFFFF):
    addr = lo
    mbi = MEMORY_BASIC_INFORMATION()
    while addr < hi and k32.VirtualQueryEx(handle, ctypes.c_void_p(addr), ctypes.byref(mbi), ctypes.sizeof(mbi)):
        size = mbi.RegionSize
        base = mbi.BaseAddress or 0
        if mbi.State == MEM_COMMIT and not (mbi.Protect & (PAGE_NOACCESS | PAGE_GUARD)) and mbi.Protect:
            yield base, min(size, hi - base)
        addr = base + size


def read(handle, addr: int, size: int) -> bytes:
    buf = ctypes.create_string_buffer(size)
    got = ctypes.c_size_t(0)
    if not k32.ReadProcessMemory(handle, ctypes.c_void_p(addr), buf, size, ctypes.byref(got)):
        return b""
    return buf.raw[: got.value]


def scan_process(pid: int, whole: bool = False) -> K.GameKeys:
    handle = k32.OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, False, pid)
    if not handle:
        raise SystemExit(f"Could not open GTA5.exe (pid {pid}) for reading, error {ctypes.get_last_error()}")
    lo, hi = 0, 0x7FFFFFFFFFFF
    mod = None if whole else main_module_range(pid)
    if mod:
        lo, hi = mod[0], mod[0] + mod[1]
        print(f"scanning GTA5.exe image: {mod[1] / 2**20:.0f} MiB at {lo:#x}", flush=True)
    aes = lut = None
    keys: dict[int, bytes] = {}
    tabs: dict[int, bytes] = {}
    scanned = 0
    t0 = time.time()
    try:
        for base, size in readable_regions(handle, lo, hi):
            off = 0
            while off < size:
                n = min(CHUNK + OVERLAP, size - off)
                data = read(handle, base + off, n)
                if data:
                    a, l, ks, ts = K.scan_buffer(data, want_ng=True, align=8)
                    aes = aes or a
                    lut = lut or l
                    keys.update(ks)
                    tabs.update(ts)
                    scanned += len(data)
                off += CHUNK
            if len(keys) == K.NG_KEY_COUNT and len(tabs) == K.NG_ROUNDS * 16 and aes:
                break
    finally:
        k32.CloseHandle(handle)
    print(f"scanned {scanned / 2**20:.0f} MiB in {time.time() - t0:.0f}s: "
          f"aes={'yes' if aes else 'no'} ng_keys={len(keys)}/{K.NG_KEY_COUNT} "
          f"ng_tables={len(tabs)}/{K.NG_ROUNDS * 16}")
    return K.assemble_keys(aes, lut, keys, tabs, "running GTA5.exe (memory hash scan)")


def scan_awc_key(pid: int, whole: bool = False) -> None:
    """Finds PC_AWC_KEY in the game image (see gta5/audio_keys.py).

    No public digest of this key exists, so each 16-byte window is tried as the
    key on the smallest whole-file-encrypted AWC in the install, and accepted
    only if it turns every probe AWC into a valid ADAT header + chunk table.
    Read-only, like the NG scan.
    """
    from gta5 import audio_keys as AK

    probes = AK.probe_awcs()
    if not probes:
        raise SystemExit("no encrypted AWC probes found in the install")
    handle = k32.OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, False, pid)
    if not handle:
        raise SystemExit(f"Could not open GTA5.exe (pid {pid}) for reading, error {ctypes.get_last_error()}")
    lo, hi = 0, 0x7FFFFFFFFFFF
    mod = None if whole else main_module_range(pid)
    if mod:
        lo, hi = mod[0], mod[0] + mod[1]
    t0 = time.time()
    key = None
    try:
        for base, size in readable_regions(handle, lo, hi):
            off = 0
            while off < size and key is None:
                data = read(handle, base + off, min(CHUNK + OVERLAP, size - off))
                if data:
                    key = AK.find_awc_key(data, probes)
                off += CHUNK
            if key is not None:
                break
    finally:
        k32.CloseHandle(handle)
    if key is None:
        print(f"AWC key not found ({time.time() - t0:.0f}s)")
        return
    AK.awc_key_path().parent.mkdir(parents=True, exist_ok=True)
    AK.awc_key_path().write_bytes(key)
    print(f"AWC key verified on {len(probes)} encrypted AWCs and cached in {AK.awc_key_path()} ({time.time() - t0:.0f}s)")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--wait", type=int, default=0, help="seconds to wait for GTA5.exe to start")
    ap.add_argument("--whole", action="store_true", help="scan all process memory, not just the exe image (slow)")
    ap.add_argument("--awc", action="store_true",
                    help="also find the AWC audio key (known-plaintext check against the install's own encrypted AWCs)")
    args = ap.parse_args()

    deadline = time.time() + args.wait
    pid = find_pid()
    while pid is None and time.time() < deadline:
        time.sleep(5)
        pid = find_pid()
    if pid is None:
        raise SystemExit("GTA5.exe is not running. Start the game (story mode) and run this again.")
    # Never touch the game while anti-cheat is active. BattlEye must be switched off in the
    # Rockstar Games Launcher (story mode only) before this tool will open the process.
    time.sleep(10)  # BattlEye's launcher can start a few seconds after GTA5.exe
    ac = running_anti_cheat()
    if ac:
        raise SystemExit(f"Refusing to read GTA5.exe: anti-cheat is running ({', '.join(ac)}). "
                         "Turn BattlEye off in the Rockstar Games Launcher and restart the game.")
    time.sleep(20)  # let the game unpack and reach its loading screen

    if args.awc:
        scan_awc_key(pid, args.whole)
    found = scan_process(pid, args.whole)
    if not found.has_ng:
        raise SystemExit("NG material not complete yet; wait for the game to reach its title screen and retry.")
    problems = found.validate()
    if problems:
        raise SystemExit(f"Validation failed for: {problems[:10]}")
    out = K.keys_cache_dir()
    existing = K.GameKeys.load_dir(out) if out.exists() else K.GameKeys()
    found.aes_key = found.aes_key or existing.aes_key
    found.save(out)
    print(f"NG keys and tables verified against published SHA-1 digests and cached in {out}")


if __name__ == "__main__":
    main()
