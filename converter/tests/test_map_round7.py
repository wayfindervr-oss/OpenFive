"""Step 1 round 7: cloth air drag, lamp junction lanes (synthetic data)."""

from __future__ import annotations

import numpy as np

from gta5 import clothsim
from gta5.drawable import VerletCloth
from gta5.popexport import _lanes_in


def _pennant() -> tuple[VerletCloth, np.ndarray]:
    """A 1 x 1 m square hanging in the x-z plane from two pinned top corners."""
    pts, idx = [], {}
    n = 5
    for j in range(n):
        for i in range(n):
            idx[(i, j)] = len(pts)
            pts.append((i / (n - 1), 0.0, -j / (n - 1)))
    order = [idx[(0, 0)], idx[(n - 1, 0)]] + [k for k in range(len(pts)) if k not in (idx[(0, 0)], idx[(n - 1, 0)])]
    remap = {old: new for new, old in enumerate(order)}
    p = np.array([pts[o] for o in order], dtype=np.float64)
    edges = []
    for j in range(n):
        for i in range(n):
            for di, dj in ((1, 0), (0, 1), (1, 1)):
                if i + di < n and j + dj < n:
                    edges.append((remap[idx[(i, j)]], remap[idx[(i + di, j + dj)]]))
    e = np.array(edges, dtype=np.int64)
    r2 = np.sum((p[e[:, 0]] - p[e[:, 1]]) ** 2, axis=1)
    tris = []
    for j in range(n - 1):
        for i in range(n - 1):
            a, b, c, d = (remap[idx[(i, j)]], remap[idx[(i + 1, j)]], remap[idx[(i, j + 1)]], remap[idx[(i + 1, j + 1)]])
            tris += [(a, b, c), (b, d, c)]
    return VerletCloth(p, 2, e, r2, np.ones(len(e))), np.array(tris)


def test_drag_makes_a_pennant_stream_out() -> None:
    c, tris = _pennant()
    low = lambda x: x[:, 2].min()  # noqa: E731
    # wind in the pennant's plane: no face pressure, it hangs (~1 m down)
    hang = clothsim.settle(c, np.array([6.6, 0.0, 0.0]), tris=tris, steps=400, air_drag=0.0, turbulence=0.0)
    assert low(hang) < -0.9
    # across it: with air drag it streams out downwind, higher than with pressure alone
    wind = np.array([0.0, 6.6, 0.0])
    press = clothsim.settle(c, wind, tris=tris, steps=400, air_drag=0.0, turbulence=0.0)
    stream = clothsim.settle(c, wind, tris=tris, steps=400, turbulence=0.0)
    assert low(stream) > -0.6
    assert stream[2:, 1].mean() > 0.4
    assert low(stream) > low(press)
    # the pinned corners never move
    assert np.allclose(stream[:2], c.positions[:2])


def test_turbulence_is_deterministic_and_varies_over_the_cloth() -> None:
    c, tris = _pennant()
    wind = np.array([0.0, 6.6, 0.0])
    a = clothsim.settle(c, wind, tris=tris, steps=200, seed=3)
    b = clothsim.settle(c, wind, tris=tris, steps=200, seed=3)
    assert np.array_equal(a, b)
    w = clothsim._turbulent_wind(np.random.default_rng(0).uniform(-5, 5, (64, 3)), wind, 1.0,
                                 np.random.default_rng(1).uniform(0, 6.28, 9), 1.0)
    head = np.degrees(np.arctan2(w[:, 0], w[:, 1]))
    assert head.std() > 5.0 and np.abs(head).max() < np.degrees(clothsim.TURB_HEADING) + 1.0


def test_lanes_in_counts_forward_lanes_between_live_vehicle_nodes() -> None:
    V = 32
    roads = {"nodes": [[0, 0, 0, 0, 0, V, 0, 0], [10, 0, 0, 0, 15, V, 0, 0], [20, 0, 0, 0, 0, V | 1, 0, 0],
                       [10, 10, 0, 0, 15, V | 2, 0, 0], [0, 10, 0, 0, 15, 0, 0, 0]],
             # a, b, fwd, back, offset, flags, length
             "links": [[0, 1, 2, 1, 0.0, 0, 10], [1, 2, 2, 1, 0.0, 0, 10], [2, 1, 1, 2, 0.0, 0, 10],
                       [2, 3, 1, 0, 0.0, 0, 14], [0, 4, 1, 0, 0.0, 0, 10], [4, 1, 3, 0, 0.0, 4, 14]]}
    lin = _lanes_in(roads)
    assert lin[1] == 3          # 2 from node 0 + 1 from node 2; the shortcut (flag 4) is left out
    assert lin[2] == 2
    assert lin[3] == 0          # switched-off node
    assert lin[4] == 0          # not a vehicle node
