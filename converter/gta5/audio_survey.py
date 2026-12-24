"""Survey every audio file in the user's install through ``audio_awc`` / ``audio_rel``.

* AWC: every ``.awc`` in every RPF (base, update, DLC). Each one is parsed;
  every audio stream is decoded to PCM (all of it, not a sample) unless the
  data is encrypted and no AWC key is cached. Reports files/streams/hours by
  status, codecs, sample rates, chunk types and markers.
* REL: every ``*.rel`` / ``*.dat4|10|15|16|22|54|149|150|151`` audio metadata
  file. Reports items parsed exactly (spec consumed every byte) per type and
  lists the types that are not implemented.

Writes ``_tools/cache/audio/survey.json`` (derived from game data, gitignored).

    _tools\\py\\Scripts\\python.exe converter\\gta5\\audio_survey.py [--jobs N] [--no-decode]
"""

from __future__ import annotations

import argparse
import json
import os
import struct
import sys
import time
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor, as_completed
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from . import audio_awc as A  # noqa: E402
from . import audio_rel as R  # noqa: E402
from .audio_keys import load_awc_key  # noqa: E402
from .keys import load_keys  # noqa: E402
from .paths import cache_dir, gta5_dir  # noqa: E402
from .rpf import RpfArchive, find_install_rpfs, walk  # noqa: E402

REL_EXTS = ("rel", "dat4", "dat10", "dat15", "dat16", "dat22", "dat54", "dat149", "dat150", "dat151")


def _awc_status(awc_path: str, data: bytes, key: bytes | None, decode: bool, res: dict) -> None:
    res["awc_files"] += 1
    res["awc_bytes"] += len(data)
    try:
        f = A.parse_awc(data, key)
    except A.AwcKeyRequired:
        res["awc_status"]["key:whole_file"] += 1
        res["awc_key_bytes"] += len(data)
        return
    except Exception as ex:  # noqa: BLE001
        res["awc_status"]["error"] += 1
        res["awc_errors"].append(f"{awc_path}: {type(ex).__name__}: {ex}")
        return
    kind = "multichannel" if f.multichannel else "single"
    res["awc_kinds"][kind] += 1
    res["flags"][f"0x{f.flags:04X}"] += 1
    for s in f.streams:
        for c in s.chunks:
            res["chunks"][c.name] += 1
        for m in s.markers:
            res["markers"][f"0x{m.name:08X}"] += 1
        if s.midi is not None:
            res["midi_streams"] += 1
    ok = True
    for s in f.audio_streams():
        res["streams"] += 1
        res["codecs"][A.CODEC_NAMES.get(s.codec, str(s.codec))] += 1
        res["rates"][str(s.rate)] += 1
        sec = s.samples / s.rate
        res["seconds"] += sec
        if not decode:
            continue
        try:
            pcm = f.decode(s)
            if len(pcm) != s.samples:
                raise A.AwcError("length mismatch")
            res["streams_decoded"] += 1
            res["seconds_decoded"] += sec
        except A.AwcKeyRequired:
            ok = False
            res["streams_key"] += 1
            res["seconds_key"] += sec
        except Exception as ex:  # noqa: BLE001
            ok = False
            res["streams_error"] += 1
            res["awc_errors"].append(f"{awc_path} stream 0x{s.id:08X}: {type(ex).__name__}: {ex}")
    if not decode:
        res["awc_status"]["parsed"] += 1
    elif ok:
        res["awc_status"]["decoded"] += 1
    elif f.encrypted and key is None:
        res["awc_status"]["key:" + ("multichannel_blocks" if f.multichannel else "data_chunks")] += 1
        res["awc_key_bytes"] += len(data)
    else:
        res["awc_status"]["error"] += 1


def _rel_status(path: str, data: bytes, res: dict) -> None:
    try:
        rf = R.parse_rel(data)
    except Exception as ex:  # noqa: BLE001
        res["rel_errors"].append(f"{path}: {type(ex).__name__}: {ex}")
        return
    res["rel_files"] += 1
    key = f"dat{rf.rel_type}"
    for it in rf.items:
        t = f"{key}:{it.type_name}"
        res["rel_items"][t] += 1
        if it.parsed:
            res["rel_parsed"][t] += 1
        elif "not implemented" not in (it.error or "") and len(res["rel_item_errors"]) < 200:
            res["rel_item_errors"].append(f"{path} {t} 0x{it.hash:08X}: {it.error}")


def _survey_one(path: str, root: str, decode: bool) -> dict:
    res: dict = {
        "awc_files": 0, "awc_bytes": 0, "awc_key_bytes": 0, "awc_status": Counter(), "awc_kinds": Counter(),
        "flags": Counter(), "chunks": Counter(), "markers": Counter(), "codecs": Counter(), "rates": Counter(),
        "streams": 0, "streams_decoded": 0, "streams_key": 0, "streams_error": 0, "midi_streams": 0,
        "seconds": 0.0, "seconds_decoded": 0.0, "seconds_key": 0.0, "awc_errors": [],
        "rel_files": 0, "rel_items": Counter(), "rel_parsed": Counter(), "rel_errors": [], "rel_item_errors": [],
        "open_errors": [], "rel_skipped_unpatched": 0,
    }
    keys = load_keys()
    key = load_awc_key()
    rel = os.path.relpath(path, root)
    try:
        top = RpfArchive.open(path, keys, rel)
    except Exception as ex:  # noqa: BLE001
        res["open_errors"].append(f"{rel}: {ex}")
        return res
    with top:
        for ar in walk(top, on_error=lambda n, e: res["open_errors"].append(f"{n}: {e}")):
            for e in ar.files():
                ext = e.ext
                if ext != "awc" and ext not in REL_EXTS:
                    continue
                full = f"{ar.path}/{ar.entry_path(e)}"
                if ext in REL_EXTS and "audio" not in full.lower():
                    continue
                if ext in REL_EXTS and ext != "rel":
                    # DLC packs also carry an unpatched ``.datNN`` + ``.nametable``
                    # beside each ``.datNN.rel``; the game reads the ``.rel``.
                    res["rel_skipped_unpatched"] += 1
                    continue
                try:
                    data = ar.read_binary(e)  # type: ignore[arg-type]
                except Exception as ex:  # noqa: BLE001
                    res["open_errors"].append(f"{full}: {ex}")
                    continue
                if ext == "awc":
                    _awc_status(full, data, key, decode, res)
                elif len(data) >= 4 and struct.unpack_from("<I", data, 0)[0] in R.REL_TYPES:
                    _rel_status(full, data, res)
    return res


def _merge(acc: dict, r: dict) -> None:
    for k, v in r.items():
        if isinstance(v, Counter):
            acc.setdefault(k, Counter()).update(v)
        elif isinstance(v, list):
            acc.setdefault(k, []).extend(v)
        else:
            acc[k] = acc.get(k, 0) + v


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) - 1))
    ap.add_argument("--no-decode", action="store_true", help="parse only, skip PCM decoding")
    ap.add_argument("--only", default="", help="substring filter on top-level archive paths")
    a = ap.parse_args()
    root = gta5_dir()
    rpfs = [str(p) for p in find_install_rpfs(root) if a.only.lower() in str(p).lower()]
    t0 = time.time()
    acc: dict = {}
    with ProcessPoolExecutor(a.jobs) as ex:
        futs = {ex.submit(_survey_one, p, str(root), not a.no_decode): p for p in rpfs}
        for fu in as_completed(futs):
            _merge(acc, fu.result())
    acc["awc_key_present"] = load_awc_key() is not None
    acc["elapsed_s"] = round(time.time() - t0, 1)
    out = cache_dir() / "audio" / "survey.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(acc, indent=1, default=str))
    print_report(acc)
    print(f"\nwritten {out}")


def print_report(acc: dict) -> None:
    n = acc.get("awc_files", 0)
    st = acc.get("awc_status", Counter())
    dec = st.get("decoded", 0)
    print(f"AWC files: {n} ({acc.get('awc_bytes', 0) / 2**30:.1f} GiB), AWC key cached: {acc.get('awc_key_present')}")
    for k, v in sorted(st.items()):
        print(f"  {k:28s} {v:6d}  {100 * v / max(n, 1):5.1f}%")
    print(f"  decoded to PCM: {dec}/{n} files = {100 * dec / max(n, 1):.1f}%")
    print(f"  streams: {acc.get('streams', 0)} with headers; decoded {acc.get('streams_decoded', 0)}, "
          f"need key {acc.get('streams_key', 0)}, errors {acc.get('streams_error', 0)}")
    print(f"  audio: {acc.get('seconds', 0) / 3600:.1f} h described, {acc.get('seconds_decoded', 0) / 3600:.1f} h decoded")
    print(f"  bytes behind the AWC key: {acc.get('awc_key_bytes', 0) / 2**30:.1f} GiB")
    print(f"  codecs {dict(acc.get('codecs', {}))}  rates {dict(Counter(acc.get('rates', {})).most_common(6))}")
    print(f"  chunks {dict(acc.get('chunks', {}))}")
    for e in acc.get("awc_errors", [])[:10]:
        print("  ERR", e)
    items = acc.get("rel_items", Counter())
    parsed = acc.get("rel_parsed", Counter())
    ti, tp = sum(items.values()), sum(parsed.values())
    print(f"\nREL files: {acc.get('rel_files', 0)}, items {ti}, parsed exactly {tp} = {100 * tp / max(ti, 1):.1f}%")
    by_dat: dict[str, list[int]] = defaultdict(lambda: [0, 0])
    for t, c in items.items():
        by_dat[t.split(":")[0]][0] += c
        by_dat[t.split(":")[0]][1] += parsed.get(t, 0)
    for d, (c, p) in sorted(by_dat.items()):
        print(f"  {d:8s} {p:7d}/{c:7d}  {100 * p / max(c, 1):5.1f}%")
    missing = [(t, c - parsed.get(t, 0)) for t, c in items.items() if c - parsed.get(t, 0) > 0]
    missing.sort(key=lambda x: -x[1])
    print("  not parsed (type: items):", ", ".join(f"{t}: {c}" for t, c in missing[:40]))
    for e in acc.get("rel_item_errors", [])[:10]:
        print("  ERR", e)
    for e in acc.get("rel_errors", [])[:10]:
        print("  RELERR", e)
    for e in acc.get("open_errors", [])[:10]:
        print("  OPENERR", e)


if __name__ == "__main__":
    main()
