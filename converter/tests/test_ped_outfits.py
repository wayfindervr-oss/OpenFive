"""Ambient ped outfits: the YMT's inclusion / exclusion sets (CComponentInfo)
decide which drawables the population may combine. Synthetic variations; the
install check skips without the game."""

from __future__ import annotations

import json
import random
from pathlib import Path

import pytest

from gta5.paths import install_present
from gta5.peds import DrawableVariation, PedVariation, outfit_problems, restriction_fits
from gta5.popexport import _random_outfit, audit_outfit, audit_outfits


def _dv(races: list[int], mask: int = 1) -> DrawableVariation:
    return DrawableVariation(mask, 0, [(r, 255) for r in races])


def _overalls() -> PedVariation:
    """head; uppr 0 = bib (set 1), 1 = shirt (set 2); lowr 0 = overall trousers (1), 1 = work trousers (2)."""
    return PedVariation({0: [_dv([1, 2])], 3: [_dv([0]), _dv([0])], 4: [_dv([0]), _dv([0])]},
                        restrictions={(3, 0): (1, 0), (3, 1): (2, 0), (4, 0): (1, 0), (4, 1): (2, 0)})


def test_restriction_fits() -> None:
    assert restriction_fits(0, 0, 5, 0)
    assert restriction_fits(1, 0, 0, 0)
    assert restriction_fits(1, 0, 3, 0)
    assert not restriction_fits(2, 0, 1, 0)
    assert restriction_fits(4, 0, 4, 0)  # shares the bit
    assert not restriction_fits(0, 4, 4, 0)  # excludes an earlier set
    assert not restriction_fits(4, 0, 4 | 2, 4)  # sits in an excluded set


def test_mixed_overalls_are_flagged() -> None:
    v = _overalls()
    assert outfit_problems(v, {0: (0, 0, 0), 3: (0, 0, 0), 4: (0, 0, 0)}) == []
    assert outfit_problems(v, {0: (0, 0, 0), 3: (1, 0, 0), 4: (1, 0, 0)}) == []
    assert outfit_problems(v, {0: (0, 0, 0), 3: (0, 0, 0), 4: (1, 0, 0)})  # the bib over the work trousers
    assert outfit_problems(v, {3: (2, 0, 0)})  # drawable out of range
    assert outfit_problems(v, {0: (0, 0, 5)})  # texture out of range


def test_union_not_pairwise() -> None:
    """g_f_y_ballas_01's shape: uppr {2, 32} takes jbib (2) and decl (32), which share no bit."""
    v = PedVariation({3: [_dv([0])], 10: [_dv([0]), _dv([0])], 11: [_dv([0]), _dv([0])]},
                     restrictions={(3, 0): (34, 1), (10, 0): (16, 0), (10, 1): (32, 0), (11, 0): (4, 1), (11, 1): (2, 0)})
    assert outfit_problems(v, {3: (0, 0, 0), 10: (1, 0, 0), 11: (1, 0, 0)}) == []
    assert outfit_problems(v, {3: (0, 0, 0), 10: (0, 0, 0), 11: (0, 0, 0)})


def test_random_outfits_are_valid_and_one_race() -> None:
    v = _overalls()
    v.components[3][0] = DrawableVariation(17, 0, [(1, 255), (2, 255)])  # race-specific (_r) bib textures
    rng = random.Random(3)
    seen = set()
    for _ in range(300):
        o = _random_outfit(v, rng)
        assert set(o) == {0, 3, 4}
        assert outfit_problems(v, o) == []
        seen.add((o[3][0], o[4][0]))
        if o[3][0] == 0:
            head_race = v.components[0][0].textures[o[0][2]][0]
            assert v.components[3][0].textures[o[3][2]][0] == head_race
    assert seen == {(0, 0), (1, 1)}


def test_audit_outfit_missing_component(tmp_path: Path) -> None:
    v = _overalls()
    man = {"model": "synth", "outfit": {"0": [0, 0, 0], "3": [0, 0, 0], "4": [0, 0, 0]},
           "components": [{"drawable": "head_000_u"}, {"drawable": "uppr_000_u"}], "skipped": []}
    assert audit_outfit(v, man) == ["lowr_000_u: not exported"]
    man["skipped"] = ["lowr_000_u: placeholder (4 vertices)"]
    assert audit_outfit(v, man) == []
    d = tmp_path / "peds" / "synth" / "1"
    d.mkdir(parents=True)
    man["outfit"]["4"] = [1, 0, 0]
    man["components"].append({"drawable": "lowr_001_u"})
    (d / "ped.json").write_text(json.dumps(man))
    bad = audit_outfits(tmp_path, lambda m: v)
    assert list(bad) == ["synth/1"] and "lowr_001" in bad["synth/1"][0]


@pytest.mark.skipif(not install_present(), reason="GTA V install not present")
def test_install_random_outfits_valid() -> None:
    """Every population model's random outfits fit its YMT's sets."""
    from export_chars import dlclist
    from gta5.assets import ArchiveCache
    from gta5.meta import Meta, Pso, is_pso
    from gta5.peds import parse_ped_variation, ped_files
    from gta5.popexport import _ped_listing
    from pop_listing import load_listing

    try:
        ac = ArchiveCache()
        listing = load_listing()
    except Exception as ex:  # noqa: BLE001
        pytest.skip(f"no keys / listing: {ex}")
    dl = dlclist(ac)
    rng = random.Random(1)
    n = 0
    for model in ("a_m_m_hillbilly_01", "a_f_m_skidrow_01", "g_f_y_ballas_01"):
        loc = ped_files(_ped_listing(listing), model, dl).get(f"{model}.ymt")
        if loc is None:
            continue
        r = ac.read(loc)
        v = parse_ped_variation(Pso(r) if isinstance(r, (bytes, bytearray)) and is_pso(r) else Meta(r.system, r.graphics))
        assert v.restrictions, model
        for _ in range(50):
            assert outfit_problems(v, _random_outfit(v, rng)) == []
        n += 1
    assert n
