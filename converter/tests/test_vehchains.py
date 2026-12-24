"""Ambient boat / aircraft routes (gta5.vehchains): synthetic inputs only."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5 import vehchains  # noqa: E402


def test_nav_speed_enum() -> None:
    assert abs(vehchains.nav_speed(0) - 5 * 0.44704) < 1e-6
    assert abs(vehchains.nav_speed(9) - 100 * 0.44704) < 1e-6
    assert abs(vehchains.nav_speed(12) - 200 * 0.44704) < 1e-6
    assert vehchains.nav_speed(13) == 1.5


def test_parse_model_sets() -> None:
    text = """<CAmbientModelSets><ModelSets>
    <Item type="CAmbientModelSet"><Name>JETSKI</Name><Models>
      <Item><Name>SEASHARK</Name><Variations type="NULL" /><Probability value="1.0" /></Item>
    </Models></Item>
    <Item type="CAmbientModelSet"><Name>POLICE_HELI</Name><Models>
      <Item><Name>BUZZARD2</Name></Item><Item><Name>polmav</Name></Item>
    </Models></Item></ModelSets></CAmbientModelSets>"""
    assert vehchains.parse_model_sets(text) == {"JETSKI": ["seashark"], "POLICE_HELI": ["buzzard2", "polmav"]}


def test_prune_keeps_connected_routes() -> None:
    # 0 -> 1 -> 2 a route with a point at 0; 3 -> 4 a ped chain without one
    nodes = [[0, 0, 0, 0], [10, 0, 0, -1], [20, 0, 0, -1], [0, 50, 0, -1], [0, 60, 0, -1]]
    edges = [[0, 1, 20.0, 0], [1, 2, 20.0, 0], [3, 4, 1.5, 1]]
    n2, e2 = vehchains.prune(nodes, edges)
    assert [n[0] for n in n2] == [0, 10, 20]
    assert e2 == [[0, 1, 20.0, 0], [1, 2, 20.0, 0]]
