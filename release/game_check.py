"""Find the player's GTA V (Legacy) install and identify its build by hash (docs/RELEASE_DESIGN.md section 2).

    python -I release/game_check.py detect                         # candidate installs (Steam, Epic, Rockstar)
    python -I release/game_check.py verify --game-dir <dir> [--deep] [--json <out>]
    python -I release/game_check.py measure --game-dir <dir> --store steam [--id legacy-1.0.3889.0-steam]

Read-only: every file is opened for reading only; nothing in the install is written, renamed or locked.
``verify`` exit codes: 0 known build, 3 unknown build, 4 known exe but the archive set differs, 5 not a GTA V Legacy
install (missing files / Enhanced), 2 usage error.
The table (``release/game_builds.json``) holds sizes and hashes only: no game data.
"""

from __future__ import annotations

import argparse
import ctypes
import hashlib
import json
import os
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent
TABLE = HERE / "game_builds.json"
FULL_HASH = ("GTA5.exe", "common.rpf", "update/update.rpf", "update/update2.rpf")
HEAD = 64 * 1024
STEAM_LEGACY_APPID = "271590"
MOD_FILES = ("dinput8.dll", "ScriptHookV.dll", "ScriptHookVDotNet.asi", "OpenIV.asi")


def sha256_file(p: Path, limit: int | None = None) -> str:
    h = hashlib.sha256()
    left = limit
    with open(p, "rb") as f:
        while True:
            n = 1 << 20 if left is None else min(1 << 20, left)
            if n == 0:
                break
            b = f.read(n)
            if not b:
                break
            h.update(b)
            if left is not None:
                left -= len(b)
    return h.hexdigest()


def exe_version(p: Path) -> str:
    """FileVersion of a Windows executable (the version resource), or "" off Windows / without one."""
    if os.name != "nt":
        return ""
    ver = ctypes.windll.version
    size = ver.GetFileVersionInfoSizeW(str(p), None)
    if not size:
        return ""
    buf = ctypes.create_string_buffer(size)
    if not ver.GetFileVersionInfoW(str(p), 0, size, buf):
        return ""
    ptr = ctypes.c_void_p()
    n = ctypes.c_uint()
    if not ver.VerQueryValueW(buf, "\\", ctypes.byref(ptr), ctypes.byref(n)):
        return ""
    words = (ctypes.c_uint32 * 13).from_address(ptr.value)  # VS_FIXEDFILEINFO
    ms, ls = words[2], words[3]
    return f"{ms >> 16}.{ms & 0xFFFF}.{ls >> 16}.{ls & 0xFFFF}"


def rpf_files(game: Path) -> list[Path]:
    """Every .rpf of the install except a mods/ folder (OpenIV's overrides, which the converter never reads)."""
    out: list[Path] = []
    for root, dirs, files in os.walk(game):   # does not follow links / junctions
        dirs[:] = sorted(d for d in dirs if not (Path(root) == game and d.lower() == "mods"))
        out += [Path(root) / f for f in sorted(files) if f.lower().endswith(".rpf")]
    return out


def rpf_set(game: Path) -> tuple[str, list[dict]]:
    rows = []
    for p in rpf_files(game):
        rel = p.relative_to(game).as_posix()
        rows.append({"path": rel, "size": p.stat().st_size, "head": sha256_file(p, HEAD)})
    rows.sort(key=lambda r: r["path"].lower())
    text = "\n".join(f"{r['path'].lower()}\t{r['size']}\t{r['head']}" for r in rows)
    return hashlib.sha256(text.encode()).hexdigest(), rows


@dataclass
class Result:
    status: str                    # known | unknown | rpf_mismatch | not_legacy
    build: str = ""
    exe_version: str = ""
    store_guess: str = ""
    notes: list[str] = field(default_factory=list)
    differing: list[str] = field(default_factory=list)


def store_guess(game: Path) -> str:
    if (game / "steam_api64.dll").is_file():
        return "steam"
    if (game / "EOSSDK-Win64-Shipping.dll").is_file() or "epic" in str(game).lower():
        return "epic"
    return "rockstar"


def load_table() -> list[dict]:
    return json.loads(TABLE.read_text(encoding="utf-8"))["builds"]


def verify(game: Path, deep: bool = False) -> Result:
    if (game / "GTA5_Enhanced.exe").is_file() and not (game / "GTA5.exe").is_file():
        return Result("not_legacy", notes=["GTA V Enhanced is not supported; install GTA V Legacy (a separate install)."])
    missing = [f for f in ("GTA5.exe", "common.rpf", "x64a.rpf") if not (game / f).is_file()]
    if missing:
        return Result("not_legacy", notes=[f"not a GTA V Legacy install: missing {', '.join(missing)}"])
    r = Result("unknown", exe_version=exe_version(game / "GTA5.exe"), store_guess=store_guess(game))
    found = [m for m in MOD_FILES if (game / m).is_file()] + [p.name for p in game.glob("*.asi")]
    if found:
        r.notes.append("mods present (allowed, they do not change the archives read): " + ", ".join(sorted(set(found))))
    if (game / "mods").is_dir():
        r.notes.append("a mods/ folder exists: it is ignored; the converter reads the original archives only")
    exe_hash = sha256_file(game / "GTA5.exe")
    rows = [b for b in load_table() if b["files"]["GTA5.exe"]["sha256"] == exe_hash]
    if not rows:
        r.notes.append(f"GTA5.exe SHA-256 {exe_hash} is not a supported build")
        return r
    b = rows[0]
    r.build = b["id"]
    for rel, want in b["files"].items():
        p = game / rel
        if not p.is_file():
            r.differing.append(f"{rel}: missing")
        elif p.stat().st_size != want["size"]:
            r.differing.append(f"{rel}: size {p.stat().st_size}, expected {want['size']}")
        elif rel != "GTA5.exe" and sha256_file(p) != want["sha256"]:
            r.differing.append(f"{rel}: content differs")
    digest, set_rows = rpf_set(game)
    if digest != b["rpf_set"]["sha256"]:
        want_rows = {x["path"].lower(): x for x in b["rpf_set"].get("rows", [])}
        have = {x["path"].lower(): x for x in set_rows}
        for k in sorted(set(want_rows) | set(have)):
            if k not in have:
                r.differing.append(f"{k}: missing")
            elif k not in want_rows:
                r.differing.append(f"{k}: not in the supported build")
            elif (have[k]["size"], have[k]["head"]) != (want_rows[k]["size"], want_rows[k]["head"]):
                r.differing.append(f"{k}: size or header differs")
        if not r.differing:
            r.differing.append("archive set fingerprint differs")
    if deep and "deep" in b:
        for rel, want in b["deep"].items():
            p = game / rel
            if p.is_file() and sha256_file(p) != want:
                r.differing.append(f"{rel}: content differs (deep)")
    r.status = "known" if not r.differing else "rpf_mismatch"
    return r


def measure(game: Path, store: str, ident: str, deep: bool) -> dict:
    files = {}
    for rel in FULL_HASH:
        p = game / rel
        files[rel] = {"size": p.stat().st_size, "sha256": sha256_file(p)}
    digest, rows = rpf_set(game)
    ver = exe_version(game / "GTA5.exe")
    row = {"id": ident or f"legacy-{ver}-{store}", "store": store, "exe_version": ver, "files": files,
           "rpf_set": {"sha256": digest, "count": len(rows), "head_bytes": HEAD, "rows": rows}}
    if deep:
        row["deep"] = {x["path"]: sha256_file(game / x["path"]) for x in rows}
    return row


# --- detection -----------------------------------------------------------------------------------------------------

def _reg(root: str, key: str, value: str) -> str:
    if os.name != "nt":
        return ""
    import winreg
    hive = {"HKCU": winreg.HKEY_CURRENT_USER, "HKLM": winreg.HKEY_LOCAL_MACHINE}[root]
    for view in (winreg.KEY_WOW64_64KEY, winreg.KEY_WOW64_32KEY):
        try:
            with winreg.OpenKey(hive, key, 0, winreg.KEY_READ | view) as k:
                return str(winreg.QueryValueEx(k, value)[0])
        except OSError:
            continue
    return ""


def steam_libraries(steam: Path) -> list[Path]:
    libs = [steam]
    vdf = steam / "steamapps" / "libraryfolders.vdf"
    if vdf.is_file():
        for m in re.finditer(r'"path"\s+"([^"]+)"', vdf.read_text(encoding="utf-8", errors="replace")):
            libs.append(Path(m.group(1).replace("\\\\", "\\")))
    return libs


def detect() -> list[dict]:
    found: list[dict] = []
    steam = _reg("HKCU", r"Software\Valve\Steam", "SteamPath") or _reg("HKLM", r"SOFTWARE\Valve\Steam", "InstallPath")
    if steam:
        for lib in steam_libraries(Path(steam)):
            acf = lib / "steamapps" / f"appmanifest_{STEAM_LEGACY_APPID}.acf"
            if acf.is_file():
                m = re.search(r'"installdir"\s+"([^"]+)"', acf.read_text(encoding="utf-8", errors="replace"))
                if m:
                    found.append({"store": "steam", "dir": str(lib / "steamapps" / "common" / m.group(1))})
    manifests = Path(os.environ.get("ProgramData", r"C:\ProgramData")) / "Epic" / "EpicGamesLauncher" / "Data" / "Manifests"
    if manifests.is_dir():
        for item in manifests.glob("*.item"):
            try:
                d = json.loads(item.read_text(encoding="utf-8", errors="replace"))
            except ValueError:
                continue
            if "grand theft auto v" in str(d.get("DisplayName", "")).lower() and d.get("InstallLocation"):
                found.append({"store": "epic", "dir": d["InstallLocation"]})
    rgl = _reg("HKLM", r"SOFTWARE\WOW6432Node\Rockstar Games\Grand Theft Auto V", "InstallFolder")
    if rgl:
        found.append({"store": "rockstar", "dir": rgl})
    for f in found:
        g = Path(f["dir"])
        f["legacy"] = (g / "GTA5.exe").is_file()
        f["enhanced"] = (g / "GTA5_Enhanced.exe").is_file()
    return found


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("detect")
    v = sub.add_parser("verify")
    v.add_argument("--game-dir", required=True, type=Path)
    v.add_argument("--deep", action="store_true")
    v.add_argument("--json", type=Path)
    m = sub.add_parser("measure")
    m.add_argument("--game-dir", required=True, type=Path)
    m.add_argument("--store", required=True, choices=["steam", "epic", "rockstar"])
    m.add_argument("--id", default="")
    m.add_argument("--deep", action="store_true", help="also hash every archive in full (slow)")
    a = ap.parse_args(argv)
    if a.cmd == "detect":
        print(json.dumps(detect(), indent=1))
        return 0
    if a.cmd == "measure":
        print(json.dumps(measure(a.game_dir, a.store, a.id, a.deep), indent=1))
        return 0
    r = verify(a.game_dir, a.deep)
    out = r.__dict__
    if a.json:
        a.json.write_text(json.dumps(out, indent=1), encoding="utf-8")
    print(json.dumps(out, indent=1))
    return {"known": 0, "unknown": 3, "rpf_mismatch": 4, "not_legacy": 5}[r.status]


if __name__ == "__main__":
    sys.exit(main())
