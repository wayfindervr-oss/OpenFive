"""Assets a story script needs (``python -m gta5.ysc_assets prologue1 [armenian1 ...]``).

Reads a mission script's bytecode and lists the game assets it can request,
each located in the user's install (gta5/assets.py index):

* models (ped / vehicle / prop) from the model-hash constants it pushes;
* clip dictionaries, cutscenes, IPLs (map files), ptfx assets, scaleform
  movies, from its string literals (classified by what the install has under
  that name);
* vehicle recordings: the recording-set names it uses, with every numbered
  recording of each set present in the install;
* audio banks and text blocks: the arguments of the (named) request natives.

Static: everything the script can ask for, including branches a given
playthrough may not take. ``run_story.gd`` shows what one run did request
(ScriptHost.gaps). Output: ``_tools/cache/ysc/assets_<script>.json`` + a
printed list (asset names and archive paths only, no content).
"""

from __future__ import annotations

import argparse
import json
from collections import defaultdict

from .assets import AssetIndex
from .hashes import joaat
from .paths import cache_dir
from .ysc_install import story_scripts
from .ysc_natives import NativeResolver
from .ysc_ops import sweep
from .ysc_strings import load as load_strings

PED_PREFIXES = ("a_c_", "a_f_", "a_m_", "s_f_", "s_m_", "u_f_", "u_m_", "g_f_", "g_m_", "ig_", "cs_", "csb_",
                "mp_", "player_", "hc_")
# request natives whose string argument names an asset of that kind
STRING_REQUESTS = {
    "REQUEST_SCRIPT_AUDIO_BANK": "audio bank", "REQUEST_AMBIENT_AUDIO_BANK": "audio bank",
    "HINT_SCRIPT_AUDIO_BANK": "audio bank", "REQUEST_ADDITIONAL_TEXT": "text block",
    "REQUEST_CUTSCENE": "cutscene", "REQUEST_CUTSCENE_WITH_PLAYBACK_LIST": "cutscene",
    "REQUEST_IPL": "ipl", "REMOVE_IPL": "ipl", "REQUEST_NAMED_PTFX_ASSET": "ptfx", "REQUEST_ANIM_DICT": "clip dictionary",
    "REQUEST_CLIP_SET": "clip set", "REQUEST_ANIM_SET": "clip set", "START_AUDIO_SCENE": "audio scene",
    "REQUEST_SCALEFORM_MOVIE": "scaleform",
}


EXTRA_EXT = ("ycd", "cut", "ymap", "yvr", "ypt", "gfx", "awc", "rel", "gxt2")


class FileIndex:
    """(ext, lower-case stem) -> archive path, for the file types AssetIndex does not cover."""

    def __init__(self) -> None:
        path = cache_dir() / "ysc" / "file_index.json"
        if path.is_file():
            self.files = json.loads(path.read_text(encoding="utf-8"))
            return
        from .keys import load_keys
        from .paths import gta5_dir
        from .rpf import RpfArchive, find_install_rpfs, walk

        keys = load_keys()
        root = gta5_dir()
        files: dict[str, str] = {}
        for p in find_install_rpfs(root):
            try:
                a = RpfArchive.open(p, keys, str(p.relative_to(root)).replace("\\", "/"))
            except Exception:  # noqa: BLE001
                continue
            for ar in walk(a, on_error=lambda *_x: None):
                for e in ar.files():
                    stem, _d, ext = e.name.lower().rpartition(".")
                    if ext in EXTRA_EXT:
                        files.setdefault(f"{ext}:{stem}", f"{ar.path}/{e.name}".replace("\\", "/"))
        path.write_text(json.dumps(files), encoding="utf-8")
        self.files = files

    def locate(self, ext: str, name: str) -> str | None:
        return self.files.get(f"{ext}:{name.lower()}")


def script_constants(prog) -> tuple[dict[int, int], dict[str, int], dict[str, set[str]]]:
    """(int constants, string literals, string args of request natives by kind)."""
    ints: dict[int, int] = defaultdict(int)
    strs: dict[str, int] = defaultdict(int)
    requested: dict[str, set[str]] = defaultdict(set)
    resolver = NativeResolver.load()
    last = None
    recent: list[str] = []
    for ins in sweep(prog.code):
        n = ins.name
        if n == "STRING" and last is not None:
            try:
                s = prog.string_at(last).decode("latin-1")
                strs[s] += 1
                recent.append(s)
            except Exception:  # noqa: BLE001
                pass
            last = None
            continue
        if n == "NATIVE":
            nm = resolver.name(prog.natives[ins.args[2]]) or ""
            short = nm.split("::")[-1]
            if short in STRING_REQUESTS and recent:
                requested[STRING_REQUESTS[short]].add(recent[-1])
            recent = []
        last = None
        if n.startswith("PUSH_CONST_") and n[11:].isdigit():
            last = int(n[11:])
        elif n in ("PUSH_CONST_U8", "PUSH_CONST_S16", "PUSH_CONST_U24", "PUSH_CONST_U32"):
            last = ins.args[0]
            ints[ins.args[0] & 0xFFFFFFFF] += 1
        if n not in ("STRING",) and not n.startswith("PUSH_CONST"):
            recent = recent[-2:]
    return ints, strs, requested


def classify(script: str, idx: AssetIndex, strings: dict, fidx: FileIndex) -> dict:
    prog = story_scripts()[script].load()
    ints, strs, requested = script_constants(prog)
    out: dict[str, dict[str, str | None]] = defaultdict(dict)

    def where(ext: str | None, name: str) -> str | None:
        if ext is None:
            return None
        if ext in EXTRA_EXT:
            return fidx.locate(ext, name)
        loc = idx.locate(ext, name)
        return f"{loc[0]}/{loc[1]}" if loc else None

    # models from hash constants
    for h in ints:
        e = strings.get(h)
        if not e:
            continue
        name, kinds = e[0], set(e[1])
        if not ({"model", "meta:peds", "meta:vehicles", "vehicle_or_frag"} & kinds):
            continue
        low = name.lower()
        if "meta:peds" in kinds or low.startswith(PED_PREFIXES):
            loc = where("yft", low) or where("ydd", low)
            if loc or "meta:peds" in kinds:
                out["ped models"][low] = loc
        elif "meta:vehicles" in kinds or "meta:handling" in kinds:
            out["vehicle models"][low] = where("yft", low)
        else:
            out["prop models"][low] = where("ydr", low) or where("yft", low) or where("ydd", low)
    # strings by what exists under that name
    for s in strs:
        low = s.lower()
        e = strings.get(joaat(low))
        kinds = set(e[1]) if e else set()
        if "animdict" in kinds or fidx.locate("ycd", low):
            out["clip dictionaries"][low] = where("ycd", low)
        if "cutscene" in kinds or fidx.locate("cut", low):
            out["cutscenes"][low] = where("cut", low)
        if "ipl" in kinds or fidx.locate("ymap", low):
            out["map files (IPL / ymap)"][low] = where("ymap", low)
        if "ptfx" in kinds:
            out["ptfx assets"][low] = where("ypt", low)
        if "scaleform" in kinds:
            out["scaleform movies"][low] = where("gfx", low)
        # vehicle recording sets: <set><nnn>.yvr
        recs = [f"{low}{k:03d}" for k in range(1, 1000) if fidx.locate("yvr", f"{low}{k:03d}")]
        if recs:
            for r in recs:
                out["vehicle recordings"][r] = where("yvr", r)
    for kind, names in requested.items():
        for n in names:
            key = {"cutscene": "cutscenes", "ipl": "map files (IPL / ymap)", "clip dictionary": "clip dictionaries",
                   "ptfx": "ptfx assets", "scaleform": "scaleform movies"}.get(kind, kind + "s")
            low = n.lower()
            if low not in out[key]:
                ext = {"cutscenes": "cut", "map files (IPL / ymap)": "ymap", "clip dictionaries": "ycd",
                       "ptfx assets": "ypt", "scaleform movies": "gfx"}.get(key)
                out[key][low] = where(ext, low)
    return {k: dict(sorted(v.items())) for k, v in sorted(out.items())}


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("scripts", nargs="+")
    a = ap.parse_args()
    idx = AssetIndex.load_or_build()
    strings = load_strings()
    fidx = FileIndex()
    for s in a.scripts:
        res = classify(s.lower(), idx, strings, fidx)
        (cache_dir() / "ysc" / f"assets_{s.lower()}.json").write_text(json.dumps(res, indent=1), encoding="utf-8")
        print(f"== {s}")
        for kind, items in res.items():
            missing = sum(1 for v in items.values() if v is None)
            print(f"  {kind}: {len(items)}{f' ({missing} not located)' if missing else ''}")
            for name, loc in items.items():
                print(f"    {name:40s} {loc or '-'}")


if __name__ == "__main__":
    main()
