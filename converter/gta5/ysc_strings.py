"""Hash dictionary for reading script constants (``python -m gta5.ysc_strings``).

Script code passes many identifiers as joaat hashes (models, weapons, stat
names, restriction tags, relationship groups...). This builds hash -> string
from every identifier the user's install spells out, with the kinds of
thing each string is:

* file stems by extension: ``model`` (ydr/yft/ydd), ``vehicle`` (yft),
  ``animdict`` (ycd), ``txd`` (ytd), ``ptfx`` (ypt), ``scaleform`` (gfx),
  ``ipl`` (ymap), ``navmesh``/``nodes``, ``cutscene`` (cut), ``audio`` (awc/rel);
* tokens inside text / XML / meta files, tagged by the file they come from
  (``meta:<file stem>``, e.g. ``meta:weapons``, ``meta:peds``, ``meta:shop_ped_...``);
* script string literals (``script``).

Output: ``_tools/cache/ysc/strings_dict.json`` (derived from game data, never
committed): ``{hash hex: [string, [kinds...]]}``.
"""

from __future__ import annotations

import json
import re
import time
from pathlib import Path

from .hashes import joaat
from .keys import load_keys
from .paths import cache_dir, gta5_dir
from .rpf import BinaryEntry, RpfArchive, find_install_rpfs, walk

TEXT_EXT = {"meta", "xml", "dat", "txt", "ide", "ipl", "ini", "csv", "nametable", "cfg", "json", "lst"}
STEM_KIND = {"ydr": "model", "ydd": "model", "yft": "model", "ycd": "animdict", "ytd": "txd", "ypt": "ptfx",
             "gfx": "scaleform", "ymap": "ipl", "ynv": "navmesh", "ynd": "nodes", "cut": "cutscene", "awc": "audio",
             "rel": "audio", "ybn": "collision", "ytyp": "ytyp", "ysc": "scriptname", "ymt": "ymt", "yed": "expr"}
TOKEN = re.compile(rb"[A-Za-z_][A-Za-z0-9_.\-]{2,63}")
MAX_KINDS = 6


def dict_path() -> Path:
    return cache_dir() / "ysc" / "strings_dict.json"


def _meta_kind(file_name: str) -> str:
    stem = file_name.rsplit(".", 1)[0].lower()
    stem = re.sub(r"\d+$", "", stem).rstrip("_")
    return "meta:" + stem


def harvest() -> dict[int, list]:
    keys = load_keys()
    root = gta5_dir()
    out: dict[int, list] = {}

    def add(tok: str, kind: str) -> None:
        h = joaat(tok)
        e = out.get(h)
        if e is None:
            out[h] = [tok, [kind]]
        elif kind not in e[1] and len(e[1]) < MAX_KINDS:
            e[1].append(kind)

    for p in find_install_rpfs(root):
        try:
            a = RpfArchive.open(p, keys, str(p.relative_to(root)))
        except Exception:  # noqa: BLE001
            continue
        for ar in walk(a, on_error=lambda *_x: None):
            for e in ar.files():
                stem, _dot, ext = e.name.lower().rpartition(".")
                if ext in STEM_KIND:
                    add(stem, STEM_KIND[ext])
                    if ext == "yft":
                        add(stem, "vehicle_or_frag")
                if isinstance(e, BinaryEntry) and ext in TEXT_EXT and e.usize < 64 << 20:
                    try:
                        data = ar.read_binary(e)
                    except Exception:  # noqa: BLE001
                        continue
                    kind = _meta_kind(e.name)
                    for m in TOKEN.finditer(data):
                        add(m.group().decode("latin-1"), kind)
    from .ysc_install import story_scripts

    for s in story_scripts().values():
        prog = s.load()
        for chunk in prog.strings.split(b"\0"):
            if 2 < len(chunk) < 96:
                add(chunk.decode("latin-1"), "script")
    return out


def load() -> dict[int, list]:
    """hash -> [string, [kinds]]."""
    p = dict_path()
    if not p.is_file():
        return {}
    raw = json.loads(p.read_text(encoding="utf-8"))
    return {int(k, 16): (v if isinstance(v, list) else [v, []]) for k, v in raw.items()}


def main() -> None:
    t0 = time.time()
    d = harvest()
    dict_path().parent.mkdir(parents=True, exist_ok=True)
    dict_path().write_text(json.dumps({f"{k:08x}": v for k, v in d.items()}), encoding="utf-8")
    print(f"{len(d)} strings in {time.time() - t0:.0f}s -> {dict_path()}")


if __name__ == "__main__":
    main()
