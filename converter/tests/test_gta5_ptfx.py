"""Particle dictionaries (gta5/ptfx.py, ptfx_export.py): a synthetic ptxFxList built byte by byte from
the documented layout, the data-file parsers, and (when the install is present) a real dictionary."""

from __future__ import annotations

import struct

import pytest

from gta5.hashes import joaat
from gta5.ptfx import EFFECT_KFPS, EMITTER_KFPS, KFP_SIZE, check_references, fxlist_json, read_fxlist
from gta5.ptfx_export import parse_clip_regions, parse_entityfx
from gta5.ptfx_world import parse_gpufx_xml
from gta5.rsc7 import ResourceError, ResourceReader

BASE = 0x50000000


class Buf:
    def __init__(self) -> None:
        self.b = bytearray(0x10000)
        self.top = 0x100

    def alloc(self, n: int) -> int:
        o = (self.top + 15) & ~15
        self.top = o + n
        return o

    def put(self, off: int, fmt: str, *v) -> None:
        struct.pack_into("<" + fmt, self.b, off, *v)

    def string(self, s: str) -> int:
        o = self.alloc(len(s) + 1)
        self.b[o:o + len(s)] = s.encode()
        return BASE + o


def kfp(buf: Buf, at: int, name: str, keys: list[list[float]]) -> None:
    buf.put(at + 0x68, "IBB", joaat(name), 0, 7)
    if keys:
        vo = buf.alloc(0x20 * len(keys))
        for i, k in enumerate(keys):
            buf.put(vo + i * 0x20, "8f", *k)
        buf.put(at + 0x70, "QHH", BASE + vo, len(keys), len(keys))


def build(spawn_keys=None, bad_behaviour: bool = False) -> bytes:
    buf = Buf()
    root = 0
    # particle rule with Age + Colour behaviours
    pr = buf.alloc(0x240)
    age = buf.alloc(0x30)
    buf.put(age + 8, "I", joaat("ptxu_Age") if not bad_behaviour else 0x12345678)
    col = buf.alloc(0x1F0)
    buf.put(col + 8, "I", joaat("ptxu_Colour"))
    plist = buf.alloc(8 * 3)
    for i, nm in enumerate(("rgbaMin", "rgbaMax", "emissiveIntensity")):
        kfp(buf, col + 0x30 + i * KFP_SIZE, f"ptxu_Colour:m_{nm}KFP", [[0, 0, 0, 0, 1, 0.5, 0.25, 1]] if i == 0 else [])
        buf.put(plist + i * 8, "Q", BASE + col + 0x30 + i * KFP_SIZE)
    buf.put(col + 0x10, "QHH", BASE + plist, 3, 3)
    blist = buf.alloc(16)
    buf.put(blist, "QQ", BASE + age, BASE + col)
    buf.put(pr + 0x120, "Q", buf.string("p_test"))
    buf.put(pr + 0x128, "QHH", BASE + blist, 2, 2)
    buf.put(pr + 0x148, "QHH", BASE + blist, 2, 2)  # update list
    # emitter rule
    em = buf.alloc(0x630)
    buf.put(em + 0x20, "Q", buf.string("e_test"))
    for i, k in enumerate(EMITTER_KFPS):
        keys = (spawn_keys or [[0, 0, 0, 0, 5, 5, 0, 0]]) if k == "spawnRateOverTime" else []
        kfp(buf, em + 0x78 + i * KFP_SIZE, f"ptxEmitterRule:m_{k}KFP", keys)
    # effect rule with one event emitter
    ef = buf.alloc(0x3C0)
    buf.put(ef + 0x20, "Q", buf.string("fx_test"))
    buf.put(ef + 0x50, "i", -1)
    buf.put(ef + 0x78, "ff", 2.0, 2.0)
    for i, k in enumerate(EFFECT_KFPS):
        kfp(buf, ef + 0xC0 + i * KFP_SIZE, f"ptxEffectRule:m_{k}KFP", [[0, 0, 0, 0, 100, 100, 0, 0]] if k == "zoomScalar" else [])
    ev = buf.alloc(0x70)
    buf.put(ev + 0x10, "ff", 0.0, 1.0)
    buf.put(ev + 0x30, "QQQQ", buf.string("e_test"), buf.string("p_test"), BASE + em, BASE + pr)
    evl = buf.alloc(8)
    buf.put(evl, "Q", BASE + ev)
    buf.put(ef + 0x38, "QHH", BASE + evl, 1, 1)

    def dictionary(name: str, item: int) -> int:
        d = buf.alloc(0x40)
        h = buf.alloc(4)
        buf.put(h, "I", joaat(name))
        p = buf.alloc(8)
        buf.put(p, "Q", BASE + item)
        buf.put(d + 0x20, "QHH", BASE + h, 1, 1)
        buf.put(d + 0x30, "QHH", BASE + p, 1, 1)
        return BASE + d

    buf.put(root + 0x10, "Q", buf.string("synthetic"))
    buf.put(root + 0x38, "Q", dictionary("p_test", pr))
    buf.put(root + 0x48, "Q", dictionary("fx_test", ef))
    buf.put(root + 0x50, "Q", dictionary("e_test", em))
    return bytes(buf.b[: buf.top + 16])


def test_synthetic_fxlist():
    fx = read_fxlist(ResourceReader(build()))
    assert fx.name == "synthetic"
    assert set(fx.effect_rules) == {"fx_test"} and set(fx.emitter_rules) == {"e_test"} and set(fx.particle_rules) == {"p_test"}
    e = fx.effect_rules["fx_test"]
    assert e.num_loops == -1 and e.duration == (2.0, 2.0)
    assert e.emitters[0].emitter == "e_test" and e.emitters[0].particle == "p_test"
    p = fx.particle_rules["p_test"]
    assert [b.kind for b in p.behaviours] == ["Age", "Colour"]
    assert p.lists["update"] == ["Age", "Colour"]
    c = p.behaviour("Colour").kfps["rgbaMin"]
    assert c.keys.shape == (1, 8) and c.keys[0, 4] == 1.0 and c.random_index == 7
    assert fx.emitter_rules["e_test"].kfps["spawnRateOverTime"].keys[0, 4] == 5.0
    assert check_references(fx) == []
    j = fxlist_json(fx)
    assert j["effects"]["fx_test"]["events"][0]["particle"] == "p_test"
    assert j["particles"]["p_test"]["behaviours"][1]["kfps"]["rgbaMin"]["keys"][0][4] == 1.0


def test_duplicate_key_time_gives_zero_reciprocal():
    # two keys at the same time: the precomputed 1 / dt is +inf in the data; stored as 0
    fx = read_fxlist(ResourceReader(build(spawn_keys=[[0, 0, 0, 0, 1, 1, 0, 0], [0, float("inf"), 0, 0, 2, 2, 0, 0]])))
    k = fx.emitter_rules["e_test"].kfps["spawnRateOverTime"].keys
    assert k[1, 1] == 0.0 and k[1, 4] == 2.0


def test_unknown_behaviour_is_an_error():
    with pytest.raises(ResourceError):
        read_fxlist(ResourceReader(build(bad_behaviour=True)))


def test_clip_regions_and_entityfx():
    g = parse_clip_regions("8.00\n\n2\n\nsheet_a 2 1 0 0.5 0 1 0.5 1 0 1\n\nglow 1 1 0 1 0 1\n")
    assert g["sheet_a"][:2] == [2, 1] and len(g["sheet_a"][2]) == 8 and g["glow"][:2] == [1, 1]
    t = parse_entityfx("ENTITYFX_AMBIENT_PTFX_START\n# c\nAMB_X core ent_amb_x 1 0 0.5 -1.0 -1.0 -100 100 6 20 0 0 10.0 0.0 0.0 1.0 0 0.0 0.0\n"
                       "ENTITYFX_AMBIENT_PTFX_END\nBRK_Y core ent_brk_y\n")
    assert list(t) == ["AMB_X"] and t["AMB_X"]["fx"] == "ent_amb_x" and t["AMB_X"]["timeMin"] == 6.0 and t["AMB_X"]["always"] == 0.0


def test_real_dictionary():
    from gta5.paths import install_present

    if not install_present():
        pytest.skip("GTA V install not present")
    from gta5.assets import ArchiveCache
    from gta5.ptfx import parse_ypt

    ac = ArchiveCache()
    try:
        fx = parse_ypt(ac.read(("update/update.rpf/x64/patch/data/effects/ptfx_hi.rpf", "cut_armenian1.ypt")),
                       with_textures=False, with_drawables=False)
    except FileNotFoundError:
        pytest.skip("archive not readable (keys)")
    finally:
        ac.close()
    assert "cs_ped_foot_dusty" in fx.effect_rules
    assert not fx.warnings


def test_gpufx_settings_xml() -> None:
    s = parse_gpufx_xml('<?xml version="1.0"?>\n<rage__ptxgpuDropEmitterSettings>\n'
                        '  <boxSize x="50.0" y="40.0" z="100.0" />\n  <lifeMinMax x="0.2" y="0.3" />\n'
                        '  <clampToGround value="true" />\n  <edgeSoftness value="35.0" />\n'
                        '</rage__ptxgpuDropEmitterSettings>')
    assert s == {"boxSize": [50.0, 40.0, 100.0], "lifeMinMax": [0.2, 0.3], "clampToGround": True,
                 "edgeSoftness": 35.0}


def test_fxc_variable_table() -> None:
    from gta5.ptfx_fxc import variable_table

    def var(name: str, ui: str, ann: list, vals: list) -> bytes:
        def ps(s: str) -> bytes:
            return bytes([len(s) + 1]) + s.encode() + b"\x00"
        out = ps(name) + ps(ui) + struct.pack("<II", 0, 0) + bytes([len(ann)])
        for an, t, v in ann:
            out += ps(an) + bytes([t]) + (ps(v) if t == 2 else struct.pack("<f" if t == 1 else "<i", v))
        return out + bytes([len(vals)]) + struct.pack(f"<{len(vals)}f", *vals)

    blob = b"\x00" * 7 + b"\x02\x00\x0f\x03".join([
        var("gAmbientMult", "AmbientMult", [("UIName", 2, "AmbientMult: ambient")], [1.0]),
        var("gNormalArc", "NormalArc", [("UIMin", 1, 0.0), ("UIName", 2, "NormalArc: bend")], [1.0]),
        var("gDirNormalBias", "DirNormalBias", [], [0.0])]) + b"\x02\x00\x10\x03" + b"\x00" * 8
    t = variable_table(blob, "gNormalArc")
    assert [v.name for v in t] == ["gAmbientMult", "gNormalArc", "gDirNormalBias"]
    assert t[1].defaults == [1.0] and t[1].annotations["UIName"] == "NormalArc: bend"


def test_field_hashes_are_case_sensitive() -> None:
    # vfxvehicleinfo.ymt field names hash with their exact case (the meta field convention)
    assert joaat("exhaustPtFxName", lower=False) == 0x86DDF717
    assert joaat("vfxVehicleInfos", lower=False) == 0x6D131A63


def test_texture_import_vram_mipmaps(tmp_path) -> None:
    """Particle sheets import VRAM compressed with mipmaps (stability round 12), and an import Godot has since
    rewritten with the same parameters is left alone."""
    from gta5.ptfx_export import write_texture_import

    png = tmp_path / "ptfx_fire.png"
    png.write_bytes(b"")
    assert write_texture_import(png)
    txt = (tmp_path / "ptfx_fire.png.import").read_text()
    assert "compress/mode=2\n" in txt and "mipmaps/generate=true\n" in txt
    (tmp_path / "ptfx_fire.png.import").write_text(txt + '\n[deps]\nsource_file="res://x"\n')
    assert not write_texture_import(png)
    (tmp_path / "ptfx_fire.png.import").write_text(txt.replace("compress/mode=2", "compress/mode=0"))
    assert write_texture_import(png)
