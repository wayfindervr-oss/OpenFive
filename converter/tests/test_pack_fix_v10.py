"""Pack v10 fixes (synthetic data): queue row 34 in the pack's gather (priority-3
fragments without archetype flag bit 27 are never created)."""
from __future__ import annotations

import sys
from pathlib import Path
from types import SimpleNamespace

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as bq  # noqa: E402
import build_scene as bs  # noqa: E402
from gta5.mapindex import ENTITY_DTYPE  # noqa: E402

FRAG_CUT = 0x20C20000     # Grove's bin, Vinewood's taxi sign (no bit 27)
FRAG_BASKET = 0x30C20000  # Forum's left basket (no bit 27)
FRAG_KEEP = 0x28C20000    # Forum's door plant (bit 27)


class _Ms:
    """The parts of build_scene.MapState gather() reads: one island ymap."""

    def __init__(self, rows: list[tuple]) -> None:
        ents = np.zeros(len(rows), dtype=ENTITY_DTYPE)
        for i, (arch, prio, x) in enumerate(rows):
            ents[i]["ymap"], ents[i]["index"], ents[i]["archetype"] = 0, i, arch
            ents[i]["pos"] = (x, 0.0, 30.0)
            ents[i]["rot"] = (0.0, 0.0, 0.0, 1.0)
            ents[i]["scale_xy"] = ents[i]["scale_z"] = 1.0
            ents[i]["parent_index"] = -1
            ents[i]["lod_dist"] = 60.0
            ents[i]["lod_level"] = bs.ORPHANHD
            ents[i]["priority"] = prio
        self._ents = ents
        self.active = [0]
        self.ymaps = [{"name": "sc1_test_strm_0", "flags": 0, "n_entities": len(rows), "parent": 0,
                       "emin": ents["pos"].min(0), "emax": ents["pos"].max(0)}]
        self.by_hash: dict = {}
        arch = {
            1: {"asset_type": 1, "flags": FRAG_CUT, "lod_dist": 60.0},
            2: {"asset_type": 1, "flags": FRAG_BASKET, "lod_dist": 60.0},
            3: {"asset_type": 1, "flags": FRAG_KEEP, "lod_dist": 60.0},
            4: {"asset_type": 2, "flags": FRAG_CUT, "lod_dist": 60.0},   # a drawable (aerial, ivy)
        }
        self.idx = SimpleNamespace(archetypes=arch, names={})

    def entities(self, yi: int) -> np.ndarray:
        return self._ents

    def time_flags(self, h: int):
        return None


def test_gather_drops_optional_fragments(monkeypatch) -> None:
    monkeypatch.setattr(bs, "composite_types", lambda ms: {})
    monkeypatch.setattr(bq, "cutscene_hidden", lambda: {})
    ms = _Ms([(1, 3, 0.0), (2, 3, 5.0), (3, 3, 10.0), (4, 3, 15.0), (1, 2, 20.0), (1, 0, 25.0)])
    cfg = bq.Config(rect=(-100.0, -100.0, 100.0, 100.0), far_rect=(-100.0, -100.0, 100.0, 100.0),
                    map_groups=False, entity_tints=False, interiors=())
    nodes = bq.gather(ms, cfg, log=lambda *a: None)
    by_x = {round(float(n.pos[0])): n for n in nodes}
    # priority-3 fragments without bit 27: never created (taxi sign, bin, the left basket)
    assert by_x[0].drop and by_x[0].optional_cut
    assert by_x[5].drop and by_x[5].optional_cut
    # the door plant (bit 27), a priority-3 drawable and lower priorities stay
    for x in (10, 15, 20, 25):
        assert not by_x[x].drop and not by_x[x].optional_cut, x
    # dropped nodes stay in the LOD tree (cells / sub-chunks unchanged) but bring no archetype in
    assert all(n.included for n in nodes)
    assert {n.arch for n in nodes if n.included and not n.drop} == {1, 3, 4}


def test_cloth_page_check_ignores_colour_under_alpha() -> None:
    import cloth_page_check as cpc
    rng = np.random.default_rng(1)
    # a bunting texture: coloured flags (alpha 1) on transparent black
    tex = np.zeros((64, 64, 4), np.float32)
    tex[8:40, 4:20, :3] = (0.2, 0.3, 0.6)
    tex[8:40, 24:40, :3] = (0.8, 0.8, 0.8)
    tex[8:40, 44:60, :3] = (0.7, 0.2, 0.2)
    tex[8:40, :, 3] = (tex[8:40, :, :3].sum(2) > 0)
    # the pack's layer of it: the same flags, bled white under alpha 0
    page = tex.copy()
    page[..., :3][tex[..., 3] == 0] = 1.0
    plain = float(np.abs(tex[..., :3] - page[..., :3]).mean())
    assert plain > 0.3                                      # the old RGB thumbnail: "wrong page"
    rgb, alpha = cpc.layer_distance(tex, page)
    assert rgb < 1e-6 and alpha < 1e-6                      # alpha-weighted: the same texture
    other = page.copy()
    other[..., :3] = rng.random((64, 64, 3)).astype(np.float32)
    assert cpc.layer_distance(tex, other)[0] > 0.1          # another texture still differs
