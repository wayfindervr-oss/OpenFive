"""Game text (GXT2) for the UI: every string the HUD, phone and menus show.

GXT2 (``*.gxt2`` in ``data/lang/<language>_rel.rpf``; format public on the
GTAMods wiki "GXT2" page)::

    'GXT2' magic stored as '2TXG', u32 count,
    count x (u32 joaat(label), u32 offset), then NUL-terminated UTF-8 strings

``global.gxt2`` holds the always-loaded text; the other tables are the
"additional text" blocks scripts request per mission (REQUEST_ADDITIONAL_TEXT).
Mount order (later wins): ``x64b.rpf`` base, ``update/update2.rpf`` and
``update/update.rpf`` patches, then story-mode DLC packs (``spupgrade``,
``patchday*``). Multiplayer DLC text is skipped (story mode only).

Output (gitignored cache, derived from the player's files):
``_tools/cache/ui/text/<language>.json`` = ``{table: {hex hash: text}}``.

CLI (the standard step that puts the text where the game side reads it)::

    _tools/py/Scripts/python.exe -m gta5.gfx_text build  [--language american]
    _tools/py/Scripts/python.exe -m gta5.gfx_text export [--language american]
                                                         [--tables global,arm1aud] [--out DIR]

``export`` writes ``<out>/text/<language>/<table>.json`` for every table (or the listed ones),
building the cache first when it is missing. ``<out>`` defaults to the repo's ``gamedata/ui``
(``QUESTCITY_UI_OUT`` overrides). scripts/ui/gfx_text.gd reads these files: the HUD, phone and
menus use ``global``, conversation subtitles the mission blocks (``arm1aud``, ...). The Quest
pack ships the same folder, ``gamedata/ui/text``.
"""

from __future__ import annotations

import json
import struct
from pathlib import Path

from .hashes import joaat
from .paths import cache_dir, gta5_dir


def parse_gxt2(data: bytes) -> dict[int, str]:
    if data[:4] != b"2TXG":
        raise ValueError("not a GXT2 table")
    n = struct.unpack_from("<I", data, 4)[0]
    out: dict[int, str] = {}
    for i in range(n):
        h, off = struct.unpack_from("<II", data, 8 + i * 8)
        end = data.find(b"\0", off)
        out[h] = data[off:end if end >= 0 else len(data)].decode("utf-8", "replace")
    return out


def build_gxt2(strings: dict[int, str]) -> bytes:
    """Inverse of ``parse_gxt2`` (tests / synthetic fixtures)."""
    items = sorted(strings.items())
    head = 8 + 8 * len(items)
    blob = b""
    offs = []
    for _, s in items:
        offs.append(head + len(blob))
        blob += s.encode("utf-8") + b"\0"
    out = b"2TXG" + struct.pack("<I", len(items))
    for (h, _), o in zip(items, offs):
        out += struct.pack("<II", h, o)
    return out + blob


def _mount_rank(archive_path: str) -> int:
    p = archive_path.lower()
    if p.startswith("x64"):
        return 0 if "dlcpacks" not in p else 3
    if p.startswith("update/update2.rpf"):
        return 1
    if p.startswith("update/update.rpf"):
        return 2
    return 3


STORY_DLC = ("spupgrade", "patchday", "patch")


def text_archives(language: str = "american") -> list[str]:
    """Archive paths (RpfArchive chains) holding the language's text, in mount order."""
    from .assets import ArchiveCache  # noqa: F401  (import check)
    from .keys import load_keys
    from .rpf import RpfArchive, find_install_rpfs, walk
    keys = load_keys()
    root = gta5_dir()
    found: list[str] = []
    for p in find_install_rpfs(root):
        rel = str(p.relative_to(root)).replace("\\", "/")
        rl = rel.lower()
        if not (rl.startswith("x64b") or rl.startswith("x64w") or rl.startswith("update/update")
                or "dlcpacks" in rl):
            continue
        if "dlcpacks" in rl and not any(k in rl for k in STORY_DLC):
            continue
        with RpfArchive.open(str(p), keys, display_path=rel) as a:
            for sub in walk(a, on_error=lambda *_: None):
                sp = sub.path.lower()
                leaf = sp.rsplit("/", 1)[-1]
                if leaf in (f"{language}_rel.rpf", f"{language}.rpf", f"{language}dlc.rpf"):
                    if "dlcpacks" in sp and not any(k in sp for k in STORY_DLC):
                        continue
                    found.append(sub.path)
    found.sort(key=lambda s: (_mount_rank(s), s.lower()))
    return found


def build_text_db(language: str = "american", log=print) -> dict[str, dict[str, str]]:
    from .assets import ArchiveCache
    ac = ArchiveCache()
    tables: dict[str, dict[str, str]] = {}
    for ap in text_archives(language):
        a = ac.get(ap)
        n = 0
        for e in a.files():
            if e.ext != "gxt2":
                continue
            name = e.name.lower().rsplit(".", 1)[0]
            try:
                strings = parse_gxt2(a.read(e))
            except ValueError:
                continue
            t = tables.setdefault(name, {})
            for h, s in strings.items():
                t[f"{h:08x}"] = s
            n += 1
        log(f"text: {ap}: {n} tables")
    ac.close()
    return tables


def text_db_path(language: str = "american") -> Path:
    return cache_dir() / "ui" / "text" / f"{language}.json"


def save_text_db(language: str = "american", log=print) -> Path:
    db = build_text_db(language, log)
    p = text_db_path(language)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(db, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    log(f"text: {sum(len(t) for t in db.values())} strings in {len(db)} tables -> {p}")
    return p


def load_text_db(language: str = "american") -> dict[str, dict[str, str]]:
    return json.loads(text_db_path(language).read_text(encoding="utf-8"))


def lookup(db: dict[str, dict[str, str]], label: str, tables: tuple[str, ...] = ("global",)) -> str | None:
    h = f"{joaat(label):08x}"
    for t in tables:
        s = db.get(t, {}).get(h)
        if s is not None:
            return s
    for t in db.values():
        if h in t:
            return t[h]
    return None


def export_ui_text(out_root: Path, language: str = "american", tables: list[str] | None = None,
                   log=print) -> int:
    """Writes text tables to ``<out_root>/text/<language>/<table>.json`` (``{hex joaat: text}``)
    for the Godot side (scripts/ui/gfx_text.gd): the listed tables, or all of them."""
    if not text_db_path(language).is_file():
        save_text_db(language, log)
    db = load_text_db(language)
    d = out_root / "text" / language
    d.mkdir(parents=True, exist_ok=True)
    from .gfx_export import mark_raw
    mark_raw(out_root)
    n = 0
    for t in tables or sorted(db):
        if t in db:
            (d / f"{t}.json").write_text(json.dumps(db[t], ensure_ascii=False, separators=(",", ":")),
                                         encoding="utf-8")
            n += len(db[t])
    log(f"text: {n} strings -> {d}")
    return n


def main(argv: list[str] | None = None) -> int:
    import argparse
    ap = argparse.ArgumentParser(prog="python -m gta5.gfx_text", description="Game text (GXT2) for the UI.")
    sub = ap.add_subparsers(dest="cmd")
    b = sub.add_parser("build", help="parse the install's GXT2 tables into the cache")
    b.add_argument("--language", default="american")
    e = sub.add_parser("export", help="write <out>/text/<language>/<table>.json")
    e.add_argument("--language", default="american")
    e.add_argument("--tables", default="", help="comma-separated table names (default: all)")
    e.add_argument("--out", default="", help="UI data root (default: gamedata/ui)")
    a = ap.parse_args(argv)
    if a.cmd == "export":
        from .gfx_export import ui_out_dir
        out = Path(a.out) if a.out else ui_out_dir()
        n = export_ui_text(out, a.language, [t for t in a.tables.split(",") if t] or None)
        return 0 if n > 0 else 1
    save_text_db(getattr(a, "language", None) or "american")
    return 0


if __name__ == "__main__":
    import sys
    # the old form `python -m gta5.gfx_text [language]` still builds the cache
    if len(sys.argv) > 1 and sys.argv[1] not in ("build", "export", "-h", "--help"):
        sys.argv = [sys.argv[0], "build", "--language", sys.argv[1]]
    raise SystemExit(main())
