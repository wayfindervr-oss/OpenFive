"""Stability round 15: the export-time kerb rule (popexport.drop_blocked_kerb), on the same synthetic layout as the
runtime's scripts/tests/test_walk_kerb.gd (PopData.walk_blocked): a two-lane highway link and a two-lane town link
(GTA coordinates), kerb, footpath and density walk nodes around them."""

from __future__ import annotations

from gta5 import popexport as pe

# nodes: [x, y, z, speed, special, flags, density, street]; flags bit 5 vehicle node, bit 2 highway
ROADS = {"nodes": [
    [0.0, 0.0, 10.0, 3, 0, 32 | 4, 0, 0], [0.0, 100.0, 10.0, 3, 0, 32 | 4, 0, 0],    # highway along +y at x 0
    [200.0, 0.0, 10.0, 1, 0, 32, 0, 0], [200.0, 100.0, 10.0, 1, 0, 32, 0, 0]],       # town road at x 200
    "links": [[0, 1, 2, 0, 0.0, 0, 100], [2, 3, 1, 1, 0.0, 0, 100]], "node_keys": [[0, 0], [0, 1], [0, 2], [0, 3]]}

# walk nodes: [x, y, z, ext, density, foot]
WALK = {"nodes": [
    [8.0, 50.0, 10.0, 1.0, 0, 2],     # 0 kerb strip 5 m from the highway lanes (x +-2.7): out
    [8.0, 52.0, 10.0, 1.0, 0, 2],     # 1 its neighbour: out
    [8.0, 50.0, 10.0, 1.0, 0, 1],     # 2 a footpath there: kept (the navmesh's own pavement)
    [30.0, 50.0, 10.0, 1.0, 0, 2],    # 3 kerb far from the highway: kept
    [202.5, 50.0, 10.0, 1.0, 0, 2],   # 4 kerb inside a town lane: out
    [207.0, 50.0, 10.0, 1.0, 0, 2],   # 5 kerb beside the town road: kept
    [207.0, 52.0, 10.0, 1.0, 0, 2],   # 6 its neighbour: kept
    [8.0, 54.0, 10.0, 1.0, 3, 0],     # 7 a density polygon beside the highway: kept (the game's ped density)
    [8.0, 50.0, 40.0, 1.0, 0, 2],     # 8 kerb on a bridge 30 m over the highway: kept
    [8.0, 56.0, 10.0, 0.5, 0, 1]],    # 9 a crossing node (footpath) beside the highway: kept
    "edges": [[0, 1], [1, 3], [5, 6], [4, 5], [2, 7], [7, 9]], "crossings": [[9, 2, 0]], "meshes": [1]}


def test_lanes_as_the_runtime() -> None:
    a, b, hw = pe.lane_segments(ROADS)
    # the highway's two one-way lanes centred on its link: x -2.7 and +2.7; the town road one lane
    # each way: forward at x 202.7 (its backward link is not a separate lane: fwd only, as the runtime)
    assert len(a) == 3
    assert sorted(round(float(x), 2) for x in a[:, 0]) == [-2.7, 2.7, 202.7]
    assert list(hw) == [True, True, False]


def test_blocked_nodes() -> None:
    m = pe.kerb_blocked(WALK, ROADS)
    assert [i for i, v in enumerate(m) if v] == [0, 1, 4]


def test_drop_reindexes() -> None:
    out, n = pe.drop_blocked_kerb(WALK, ROADS)
    assert n == 3
    assert len(out["nodes"]) == 7
    # kept in order: 2 3 5 6 7 8 9 -> 0 1 2 3 4 5 6
    assert out["nodes"][0] == WALK["nodes"][2] and out["nodes"][6] == WALK["nodes"][9]
    assert sorted(map(tuple, out["edges"])) == [(0, 4), (2, 3), (4, 6)]
    assert out["crossings"] == [[6, 0, 0]]
    assert out["meshes"] == [1]


def test_switched_off_and_shortcut_lanes_ignored() -> None:
    roads = {"nodes": [list(n) for n in ROADS["nodes"]], "links": [list(ln) for ln in ROADS["links"]]}
    roads["nodes"][0][5] |= 2       # the highway's first node switched off: its lanes carry no traffic
    roads["links"][1][5] = 4        # the town link a shortcut
    assert not pe.kerb_blocked(WALK, roads).any()


def test_nothing_to_drop_returns_the_same_walk() -> None:
    walk = {"nodes": [[500.0, 500.0, 0.0, 1.0, 0, 2]], "edges": [], "crossings": [], "meshes": []}
    out, n = pe.drop_blocked_kerb(walk, ROADS)
    assert n == 0 and out is walk
