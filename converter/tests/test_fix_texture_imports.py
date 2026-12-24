"""Memory round 4: lossless texture imports rewritten as VRAM compressed with mips (synthetic files)."""
from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import fix_texture_imports as fti  # noqa: E402

LOSSLESS = ('[remap]\n\nimporter="texture"\ntype="CompressedTexture2D"\nuid="uid://abc"\n'
            'path="res://.godot/imported/x.png-1.ctex"\n\n[deps]\n\nsource_file="res://x.png"\n\n'
            '[params]\n\ncompress/mode=0\nmipmaps/generate=false\ndetect_3d/compress_to=1\n')
VRAM = LOSSLESS.replace("compress/mode=0", "compress/mode=2").replace("mipmaps/generate=false", "mipmaps/generate=true")


def _png(path: Path, w: int, h: int, alpha: bool) -> None:
    from PIL import Image

    Image.fromarray(np.zeros((h, w, 4 if alpha else 3), np.uint8), "RGBA" if alpha else "RGB").save(path)


def test_rewrites_lossless_only(tmp_path: Path) -> None:
    d = tmp_path / "vehicles" / "bus" / "tex"
    d.mkdir(parents=True)
    _png(d / "a.png", 64, 32, True)
    (d / "a.png.import").write_text(LOSSLESS)
    _png(d / "b.png", 16, 16, False)
    (d / "b.png.import").write_text(VRAM)
    r = fti.fix([tmp_path / "vehicles"], dry_run=True)
    assert (r.files, r.lossless, r.rewritten, r.rgba8_bytes) == (2, 1, 0, 64 * 32 * 4)
    assert (d / "a.png.import").read_text() == LOSSLESS   # a dry run writes nothing
    r = fti.fix([tmp_path / "vehicles"], dry_run=False)
    assert r.rewritten == 1
    t = (d / "a.png.import").read_text()
    assert "compress/mode=2\n" in t and "mipmaps/generate=true\n" in t and "compress/normal_map=2\n" in t
    assert 'uid="uid://abc"' in t and "[deps]" in t and t.count("[params]") == 1   # remap / deps kept
    assert "compress/mode=0" not in t and "detect_3d/compress_to=0\n" in t
    assert (d / "b.png.import").read_text() == VRAM   # already compressed: untouched
    assert fti.fix([tmp_path / "vehicles"], dry_run=False).lossless == 0   # idempotent


def test_vehicle_exporter_writes_compressed_import(tmp_path: Path) -> None:
    from gta5.vehexport import write_png

    p = tmp_path / "tex" / "dash.png"
    write_png(p, np.zeros((8, 8, 4), np.uint8))
    t = p.with_name("dash.png.import").read_text()
    assert "compress/mode=2\n" in t and "mipmaps/generate=true\n" in t


def _pck(path: Path, names: list[str]) -> None:
    """A format-3 pack directory (Godot 4.4+: directory offset in the header), empty files."""
    import struct

    d = b"".join(struct.pack("<I", (len(n) + 4) // 4 * 4) + n.encode().ljust((len(n) + 4) // 4 * 4, b"\0")
                 + struct.pack("<QQ", 0, 0) + b"\0" * 16 + struct.pack("<I", 0) for n in names)
    head = struct.pack("<IIIIII", 0x43504447, 3, 4, 7, 2, 0) + struct.pack("<QQ", 0, 0) + b"\0" * 64
    path.write_bytes(head + struct.pack("<I", len(names)) + d)
    raw = bytearray(path.read_bytes())
    raw[32:40] = struct.pack("<Q", len(head))   # the directory right after the header
    path.write_bytes(bytes(raw))


def test_pack_lossless_list(tmp_path: Path) -> None:
    import pack_lossless as pl

    for rel, text in (("gamedata/vehicles/bus/tex/a.png", LOSSLESS), ("gamedata/vehicles/bus/tex/b.png", VRAM),
                      ("gamedata/weapons/tex/commonmenu/c.png", LOSSLESS), ("gamedata/quest/loading/d.png", LOSSLESS)):
        p = tmp_path / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        _png(p, 32, 32, False)
        p.with_name(p.name + ".import").write_text(text)
    pck = tmp_path / "x.pck"
    _pck(pck, ["res://gamedata/vehicles/bus/tex/a.png.import", "res://gamedata/vehicles/bus/tex/b.png.import",
               "res://gamedata/weapons/tex/commonmenu/c.png.import", "res://gamedata/quest/loading/d.png.import",
               "res://.godot/imported/a.png-1.etc2.ctex"])
    assert len(pl.pck_paths(pck)) == 5
    r = pl.scan(pck, tmp_path)
    assert r.imports == ["gamedata/vehicles/bus/tex/a.png.import"]   # compressed, UI icons, loading screens left out
    assert r.rgba8_bytes == 32 * 32 * 4
    lst = tmp_path / "l.txt"
    pl.main([str(pck), "--root", str(tmp_path), "--out", str(lst)])
    assert fti.main(["--root", str(tmp_path), "--list", str(lst)]) == 0
    assert "compress/mode=2\n" in (tmp_path / "gamedata/vehicles/bus/tex/a.png.import").read_text()
    assert "compress/mode=0" in (tmp_path / "gamedata/weapons/tex/commonmenu/c.png.import").read_text()
