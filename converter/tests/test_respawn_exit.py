"""Combat round 7: a respawn site's exit point (respawn_data.exit_point) from synthetic scenes and movers."""

from __future__ import annotations

import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from respawn_data import exit_point  # noqa: E402


def test_exit_point_unturned_scene() -> None:
    # heading 0: the mover's x / y are the world's; the feet 1 m below the mover's root
    assert exit_point([100.0, 200.0, 30.0], [0.0, 0.0, 0.0], [2.0, -5.0, 1.0, 10.0]) == [102.0, 195.0, 30.0, 10.0]


def test_exit_point_turned_scene() -> None:
    # heading 90 (counter-clockwise about +Z): the mover's +x runs along the world's +y
    p = exit_point([0.0, 0.0, 10.0], [0.0, 0.0, 90.0], [3.0, 0.0, 0.5, 0.0])
    assert math.isclose(p[0], 0.0, abs_tol=1e-3) and math.isclose(p[1], 3.0, abs_tol=1e-3)
    assert math.isclose(p[2], 9.5, abs_tol=1e-3) and p[3] == 90.0


def test_exit_point_heading_wraps() -> None:
    p = exit_point([0.0, 0.0, 0.0], [0.0, 0.0, -146.16], [0.0, 0.0, 1.0, -158.07])
    assert -180.0 <= p[3] < 180.0 and math.isclose(p[3], 55.77, abs_tol=0.01)


def test_postfx_layers_synthetic() -> None:
    # an animpostfx list as the PSO decodes it (field hashes), one effect named DeathFailOut: its empty layer is
    # dropped, the modifier hashes resolve to names, the blend pair is kept; other effects are ignored
    import respawn_data as rd
    from gta5.hashes import joaat
    mods = {joaat("ng_deathfail_bw_base"): "ng_deathfail_bw_base", joaat("bloom"): "bloom",
            joaat("blend_a"): "blend_a", joaat("blend_b"): "blend_b"}
    lay = {rd.L_MOD: joaat("bloom"), rd.L_MODE: 1, rd.L_DELAY: 0, rd.L_IN: 0, rd.L_HOLD: 150, rd.L_OUT: 450,
           rd.L_LOOP: 2}
    const = {rd.L_MOD: joaat("ng_deathfail_bw_base"), rd.L_MODE: 0, rd.L_HOLD: 100000}
    empty = {rd.L_MOD: 0, rd.L_MODE: 0}
    fx = [{rd.F_NAME: joaat("deathfailout"), rd.F_STACK: {rd.F_LAYERS: [lay, const, empty], rd.F_BLEND: {
        rd.F_BLEND_A: joaat("blend_a"), rd.F_BLEND_B: joaat("blend_b"), rd.F_BLEND_OFF: False}}},
          {rd.F_NAME: joaat("somethingelse"), rd.F_STACK: {rd.F_LAYERS: [lay]}}]
    out = rd.postfx_layers(fx, ["DeathFailOut"], mods)
    assert list(out) == ["DeathFailOut"]
    ly = out["DeathFailOut"]["layers"]
    assert [x["mod"] for x in ly] == ["bloom", "ng_deathfail_bw_base"]
    assert ly[0] == {"mod": "bloom", "mode": 1, "delay": 0, "in": 0, "hold": 150, "out": 450, "loop": 2}
    assert out["DeathFailOut"]["blend"] == ["blend_a", "blend_b"]
