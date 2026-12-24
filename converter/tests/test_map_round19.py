"""Step 1 round 19: LOD hand-over per LOD entity (synthetic data)."""
from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as bq  # noqa: E402
import build_scene as bs  # noqa: E402


def _node(lod_dist: float, parent: int) -> bq.Node:
    return bq.Node(id=0, level=0, lod_level=bs.HD, pos=np.zeros(3), arch=1, xf=[0.0] * 12,
                   lod_dist=lod_dist, num_children=0, parent=parent)


def test_lod_switched_at_child_lod_dist() -> None:
    # Sandy's sign LOD (childLodDist 50) at 86 m, Legion's dt1_23 LOD (90) at 125 m: LOD drawn
    assert bq.lod_switched(86.2, 50.0)
    assert bq.lod_switched(125.6, 90.0)
    # within: the children; no childLodDist (0 / unknown -1): never switched
    assert not bq.lod_switched(80.0, 90.0)
    assert not bq.lod_switched(500.0, 0.0)
    assert not bq.lod_switched(500.0, -1.0)


def test_parented_not_cut_past_60() -> None:
    # Legion's fire escapes (lodDist 150) at 162-167 m and Sandy's sign stay in the HD
    # variants past 60 m (their LOD parent is what the game draws; the cell has no hole)
    assert not bq.hd_dropped(_node(150.0, 7), 150.0, {"bs_radius": 4.2})
    assert not bq.hd_dropped(_node(50.0, 7), 100.0, {"bs_radius": 3.5})
    assert bq.hd_dropped(_node(50.0, 7), 60.0, {"bs_radius": 3.5})
    assert bq.hd_dropped(_node(39.0, -1), 60.0, None)   # orphans: lodDist x 1.5 as round 17
