"""converter/pack_slim.py and release/story_assets.py's online cut (synthetic files)."""

from __future__ import annotations

import hashlib
import struct
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "converter"), str(ROOT / "release")]

import pack_slim as ps  # noqa: E402
import story_assets as sa  # noqa: E402


def make(path: Path, files: dict[str, bytes]) -> None:
    body, rows = b"", []
    for n, d in files.items():
        body += b"\0" * (-len(body) % 32)
        rows.append((n, len(body), len(d), hashlib.md5(d).digest()))
        body += d
    out = b"GDPC" + struct.pack("<5IQQ", 4, 4, 7, 2, 2, 128, 128 + len(body))
    out += b"\0" * (128 - len(out)) + body + struct.pack("<I", len(rows))
    for n, o, s, m in rows:
        p = n.encode() + b"\0" * (-len(n.encode()) % 4)
        out += struct.pack("<I", len(p)) + p + struct.pack("<2Q16sI", o, s, m, 0)
    path.write_bytes(out)


def files_of(path: Path) -> dict[str, bytes]:
    raw = path.read_bytes()
    return {e.path: raw[e.offset:e.offset + e.size] for e in ps.read_pack(path).entries}


def ctex(src: str) -> str:
    return f".godot/imported/{src.rsplit('/', 1)[-1]}-{hashlib.md5(('res://' + src).encode()).hexdigest()}.etc2.ctex"


SHARED = b"shared texture " * 500
PNG = "gamedata/vehicles/{}/tex/vehicle_generic_detail2.png"


def sample() -> dict[str, bytes]:
    f = {}
    for v in ("adder", "scramjet"):
        p = PNG.format(v)
        f[f"gamedata/vehicles/{v}/{v}.glb"] = v.encode() * 100
        f[p + ".import"] = b"[remap] " + v.encode()
        f[ctex(p)] = SHARED
    f["gamedata/anims/d/c.tres"] = b"text clip"
    f["gamedata/anims/d/c.tres.remap"] = b"remap"
    f["gamedata/anims/d/c.qcb.res"] = b"binary clip"
    f["gamedata/anims/d/only_text.tres"] = b"text only"
    f["gamedata/peds/a/a.png"] = b"raw"
    f["gamedata/peds/a/a.png.import"] = b"imp"
    f["gamedata/ui/raw.png"] = b"raw, not imported"
    f["gamedata/props/index.json"] = b"{old}"
    for m in ("prop_box", "stt_prop_loop"):
        f[f"gamedata/props/{m}.glb"] = m.encode()
        f[f"gamedata/props/{m}_wood.png.import"] = b"imp " + m.encode()
        f[ctex(f"gamedata/props/{m}_wood.png")] = b"ctex " + m.encode()
    return f


def test_repeats_stored_once_and_everything_else_the_same(tmp_path):
    p = tmp_path / "a.pck"
    f = sample()
    make(p, f)
    before = p.stat().st_size
    st = ps.slim(p)
    want = {k: v for k, v in f.items() if k not in ("gamedata/anims/d/c.tres", "gamedata/peds/a/a.png")}
    assert files_of(p) == want
    assert st["repeats"] >= len(SHARED) and before - p.stat().st_size >= len(SHARED)
    ps.slim(p)   # again: nothing changes
    assert files_of(p) == want
    assert list(tmp_path.iterdir()) == [p]


def test_keep_sources(tmp_path):
    p, o = tmp_path / "a.pck", tmp_path / "b.pck"
    make(p, sample())
    ps.slim(p, o, keep_sources=True)
    assert files_of(o) == sample() == files_of(p)


def test_drop_models_with_their_textures_and_replace(tmp_path):
    p = tmp_path / "a.pck"
    make(p, sample())
    ps.slim(p, drop={"vehicles": ["scramjet"], "props": ["stt_prop_loop"], "peds": []}, replace={"gamedata/props/index.json": b"{}"})
    got = files_of(p)
    assert not [k for k in got if "scramjet" in k or "stt_prop" in k]
    assert ctex(PNG.format("scramjet")) not in got and got[ctex(PNG.format("adder"))] == SHARED
    assert "gamedata/props/prop_box.glb" in got and got["gamedata/props/index.json"] == b"{}"


def test_damaged_pack_is_left_alone(tmp_path):
    p = tmp_path / "a.pck"
    make(p, sample())
    raw = bytearray(p.read_bytes())
    raw[raw.index(b"binary clip")] ^= 1
    p.write_bytes(raw)
    with pytest.raises(ValueError):
        ps.slim(p)
    assert p.read_bytes() == raw and list(tmp_path.iterdir()) == [p]


def test_is_online():
    dlc = "update/x64/dlcpacks/%s/dlc.rpf/x64/levels/gta5/vehicles.rpf"
    assert not sa.is_online(["x64e.rpf/levels/gta5/vehicles.rpf"])
    assert not sa.is_online(["x64e.rpf/levels/gta5/vehicles.rpf", dlc % "patchday3ng", dlc % "mp2023_01"])
    assert not sa.is_online([dlc % "mpheist"]) and not sa.is_online([dlc % "patchday2ng"]) and not sa.is_online([])
    assert sa.is_online([dlc % "mpsmuggler"]) and sa.is_online([dlc % "mpsum2", dlc % "patch2023_01"])
    assert sa.is_online(["update/update.rpf/dlc_patch/mp2025_02/x64/levels/gta5/vehicles/mp2025_02.rpf"])


def test_cut_online_keeps_what_a_mission_or_cutscene_names():
    doc = {"vehicles": ["adder", "deluxo"], "peds": ["a_new"], "props": ["cutprop", "mission", "prop_box", "stunt"]}
    src = {"adder": ["x64e.rpf"], "prop_box": ["x64c.rpf"]}
    per = {"creator": {"prop models": {"stunt": "x", "mission": "x", "cutprop": "x"}, "ped models": {"a_new": "x"},
                       "cutscene models": {"c": {"prop": ["CutProp"]}}},
           "armenian1": {"prop models": {"mission": "x"}, "vehicle models": {"deluxo": "x"}}}
    gone = sa.cut_online(doc, per, lambda k, n: src.get(n, ["update/x64/dlcpacks/mpstunt/dlc.rpf"]))
    assert doc == {"vehicles": ["adder"], "peds": [], "props": ["cutprop", "mission", "prop_box"]}
    assert gone == {"vehicles": ["deluxo"], "peds": ["a_new"], "props": ["stunt"]}


def test_online_trains_and_parked_cars_are_converted_and_not_dropped():
    doc, gone = {"vehicles": ["adder"]}, {"vehicles": ["deluxo", "freight2", "parkedcar"], "peds": [], "props": []}
    assert sa.export_vehicles(doc, gone, ["parkedcar"], ["freight", "freight2"]) == ["adder", "freight", "freight2", "parkedcar"]
    assert gone["vehicles"] == ["deluxo"]
    assert doc == {"vehicles": ["adder"]}
