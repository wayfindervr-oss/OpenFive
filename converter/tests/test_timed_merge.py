"""Env round 34: time archetypes merged into their cell / sub-chunk units with a per-vertex hour-mask index
(build_quest_pack TIMED_MERGE). Synthetic nodes only."""
from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import build_quest_pack as bq  # noqa: E402

DUSK_DAWN = 0xF0003F   # 20:00 -> 05:59 (the street lights' window)
NIGHT2 = 0xE0007F


def node(i: int, hours: int, drop: bool = False, eset: str = "") -> bq.Node:
    n = bq.Node(id=i, level=0, lod_level=0, pos=np.zeros(3), arch=1, xf=[0.0] * 12, lod_dist=50.0, num_children=0)
    n.hours, n.drop, n.eset, n.included = hours, drop, eset, True
    return n


def test_mask_table_most_common_first_and_capped() -> None:
    nodes = [node(0, NIGHT2), node(1, DUSK_DAWN), node(2, DUSK_DAWN), node(3, 0), node(4, 0x1, drop=True),
             node(5, 0x2, eset="@x:1")]
    assert bq.timed_mask_table(nodes) == [DUSK_DAWN, NIGHT2]
    many = [node(i, i + 1) for i in range(40)]
    assert len(bq.timed_mask_table(many)) == bq.MAX_TIMED_MASKS


def test_on_bits_follow_the_hour() -> None:
    masks = [DUSK_DAWN, NIGHT2, 0xFFFFFF]
    assert bq.timed_on_bits(masks, 23) == 0b111
    assert bq.timed_on_bits(masks, 12) == 0b100
    assert bq.timed_on_bits(masks, 6) == 0b110       # NIGHT2 keeps hour 6 (0x7F: 00-06)
    assert bq.timed_on_bits(masks, 20) == 0b101      # NIGHT2 starts at 21 (0xE0 << 16)


def test_vertex_code_is_exact_in_halves_and_clear_of_the_other_flags() -> None:
    for i in range(bq.MAX_TIMED_MASKS):
        z = bq.timed_z(i)
        assert float(np.float16(z)) == z                 # CUSTOM1 is stored as halves
        assert z < -15.5 and int(-z - 16 + 0.5) == i     # the shaders' decode (gta_timed_off)
        assert not (-2.5 < z < -1.5) and not (-1.5 < z < -0.5)   # night-only (-2) / multiply decal (-1)


def test_shaders_decode_the_same_code() -> None:
    root = Path(__file__).resolve().parents[2] / "scripts" / "world" / "shaders"
    for name in ("quest_opaque", "quest_cutout", "quest_blend"):
        code = (root / f"{name}.gdshader").read_text(encoding="utf-8")
        assert "global uniform int gta_timed_on;" in code and "gta_timed_off(CUSTOM1.z)" in code, name
        assert "CUSTOM1.z > -2.5 && gta_night <= 0.0" in code, name
