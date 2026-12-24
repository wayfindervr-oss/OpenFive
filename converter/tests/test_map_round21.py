"""Pack rebuild prep (step 1 rounds 19 / 20 rows): the LOD hand-over per LOD
entity in the HD variants, the level-2 open radius, the cloth re-export
procedure (synthetic data)."""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as bq  # noqa: E402
import build_scene as bs  # noqa: E402
import cloth_reexport as cr  # noqa: E402


def _n(i: int, level: int, x: float, y: float, arch: int, lod_dist: float = 100.0, parent: int = -1,
       cld: float = 0.0) -> bq.Node:
    n = bq.Node(id=i, level=level, lod_level=bs.HD if level == 0 else bs.LOD, pos=np.array([x, y, 0.0]), arch=arch,
                xf=[1.0, 0, 0, 0, 1.0, 0, 0, 0, 1.0, x, 0.0, -y], lod_dist=lod_dist, num_children=0, parent=parent,
                child_lod_dist=cld)
    n.included = True
    return n


def _world():
    """One level-1 cell: LOD entity 0 (childLodDist 90) with children 1, 2 (sub 0,
    grid (0, 0)) and 3 (sub 1, grid (1, 0)); 4 an HD tree child, 5 an orphan in sub 1;
    LOD entity 6 a tree LOD (trees_lod) with child 7; LOD entity 8 with
    childLodDist 400 (never switches in an open cell) and child 9."""
    nodes = [
        _n(0, 1, 30.0, 30.0, 100, lod_dist=400.0, cld=90.0),
        _n(1, 0, 10.0, 10.0, 1, parent=0), _n(2, 0, 40.0, 20.0, 1, parent=0), _n(3, 0, 70.0, 20.0, 1, parent=0),
        _n(4, 0, 20.0, 50.0, 2, parent=0), _n(5, 0, 80.0, 10.0, 1),
        _n(6, 1, 90.0, 40.0, 101, lod_dist=400.0, cld=60.0), _n(7, 0, 90.0, 40.0, 1, parent=6),
        _n(8, 1, 100.0, 50.0, 100, lod_dist=500.0, cld=400.0), _n(9, 0, 100.0, 50.0, 1, parent=8),
    ]
    for e, kids in ((0, [1, 2, 3, 4]), (6, [7]), (8, [9])):
        nodes[e].kids = kids
    cell = bq.Cell(id=0, level=1, key=("c",), parent=-1, grid=(0, 0), openable=True, nodes=[0, 6, 8], subs=[0, 1])
    subs = [bq.Sub(id=0, cell=0, grid=(0, 0), nodes=[1, 2, 4]), bq.Sub(id=1, cell=0, grid=(1, 0), nodes=[3, 5, 7, 9])]
    info = {1: {"shaders": ["normal"]}, 2: {"shaders": ["trees_normal_spec"]}, 100: {"shaders": ["normal_spec"]},
            101: {"shaders": ["trees_lod2"]}}
    return nodes, [cell], subs, info


def test_variant_switched() -> None:
    # the variant shown from v m: switched when every distance it is shown at is past childLodDist
    assert bq.variant_switched(100.0, 90.0)
    assert bq.variant_switched(90.0, 90.0)
    assert not bq.variant_switched(60.0, 90.0)
    assert not bq.variant_switched(0.0, 0.0)
    assert not bq.variant_switched(250.0, 0.0)    # no childLodDist: never
    assert not bq.variant_switched(0.0, -1.0)


def test_families_gathered_in_one_sub() -> None:
    nodes, cells, subs, info = _world()
    fams = bq.lod_families(nodes, cells, subs, info, 250.0, log=lambda *a: None)
    # only the building family: the tree LOD (6) does not switch, 8's childLodDist is past every variant
    assert set(fams) == {0}
    f = fams[0]
    assert f.home == 0 and f.kids == [1, 2, 3] and f.moved == 1 and f.child_lod_dist == 90.0
    # the whole family in its home sub-chunk (switches together); the HD tree stays where it was
    assert sorted(subs[0].nodes) == [1, 2, 3, 4]
    assert sorted(subs[1].nodes) == [5, 7, 9]
    for k in f.kids:
        assert k in subs[f.home].nodes


def test_family_home_prefers_most_children() -> None:
    nodes, cells, subs, info = _world()
    # move 1 and 2 into sub 1: it now holds three of the children
    subs[0].nodes = [4]
    subs[1].nodes = [1, 2, 3, 5, 7, 9]
    fams = bq.lod_families(nodes, cells, subs, info, 250.0, log=lambda *a: None)
    assert fams[0].home == 1 and fams[0].moved == 0


def test_family_skips_drop_timed_and_far() -> None:
    nodes, cells, subs, info = _world()
    nodes[0].hours = 0xF0003F
    assert bq.lod_families(nodes, cells, subs, info, 250.0, log=lambda *a: None) == {}
    nodes, cells, subs, info = _world()
    assert bq.lod_families(nodes, cells, subs, info, 60.0, log=lambda *a: None) == {}   # 90 past the last variant


def test_variants_bracket_common_child_lod_dists() -> None:
    cfg = bq.Config()
    v = cfg.hd_variants
    assert len(cfg.hd_budget) == len(v)
    assert list(v) == sorted(v) and v[0] == 0.0
    # Legion's bookshop LOD (childLodDist 90), the telegraph pole's (112: switched from 120),
    # the fire escapes' (150) and the commonest values switch at their own distance
    for cld in (60.0, 90.0, 100.0, 120.0, 150.0):
        assert cld in v
    assert bq.variant_switched(min(x for x in v if x >= 112.0), 112.0)


def test_level2_open_radius() -> None:
    nodes = [_n(0, 2, 0, 0, 1, lod_dist=800.0), _n(1, 1, 0, 0, 1, lod_dist=400.0), _n(2, 1, 0, 0, 1, lod_dist=300.0),
             _n(3, 1, 0, 0, 1, lod_dist=900.0)]
    nodes[3].drop = True
    cells = [bq.Cell(id=0, level=2, key=(2,), parent=-1, grid=(0, 0), openable=True, nodes=[0], children=[1]),
             bq.Cell(id=1, level=1, key=(1,), parent=0, grid=(0, 0), openable=True, nodes=[1, 2, 3]),
             bq.Cell(id=2, level=2, key=(3,), parent=-1, grid=(1, 0), openable=True, nodes=[], children=[])]
    bq.level2_open_radius(cells, nodes)
    # Del Perro's far palms: lodDist 400 x 1.5 = 600 m (drawn at 510-570 m); dropped nodes do not count
    assert cells[0].open_r == 600.0
    assert cells[1].open_r == 0.0 and cells[2].open_r == 0.0
    assert bq.LOD1_DRAW_SCALE == bs.ORPHAN_LOD_SCALE == 1.5


# --- cloth re-export ---------------------------------------------------------


def _models(tmp: Path) -> Path:
    d = tmp / "map"
    d.mkdir()
    (d / "awning.json").write_text(json.dumps({"source": ["yft x/awning.yft", "1 cloth drawable(s) merged"]}))
    (d / "awning.glb").write_bytes(b"old-awning")
    (d / "bunting.json").write_text(json.dumps({"source": ["yft y", "2 cloth drawable(s) merged"]}))
    (d / "bunting.glb").write_bytes(b"old-bunting")
    (d / "wall.json").write_text(json.dumps({"source": ["ydr z"]}))
    (d / "wall.glb").write_bytes(b"wall")
    (d / "noglb.json").write_text(json.dumps({"source": ["1 cloth drawable(s) merged"]}))
    (d / "broken.json").write_text("{")
    return d


def test_cloth_list(tmp_path: Path) -> None:
    d = _models(tmp_path)
    assert cr.cloth_archetypes(d) == ["awning", "bunting"]
    assert cr.arch_hash("0x1234abcd") == 0x1234ABCD
    from gta5.hashes import joaat
    assert cr.arch_hash("hw1_07_can_07_") == joaat("hw1_07_can_07_")


def test_cloth_backup_and_restore(tmp_path: Path) -> None:
    d = _models(tmp_path)
    b = tmp_path / "bk" / "20261012-000000"
    assert cr.backup(d, ["awning", "bunting", "missing"], b) == ["awning", "bunting"]
    assert not (d / "awning.glb").exists() and (b / "awning.glb").read_bytes() == b"old-awning"
    assert (b / "moved.txt").read_text().split() == ["awning", "bunting"]
    assert (d / "wall.glb").is_file()   # nothing else touched
    assert cr.restore(d, b) == 2
    assert (d / "awning.glb").read_bytes() == b"old-awning" and (d / "bunting.json").is_file()


def test_cloth_reexport_failed_keeps_old(tmp_path: Path) -> None:
    d = _models(tmp_path)
    b = tmp_path / "bk" / "s"
    hashes = {cr.arch_hash("awning"): "awning", cr.arch_hash("bunting"): "bunting"}

    def fake_export(hs: list[int], jobs: int) -> dict:
        out = {}
        for h in hs:
            n = hashes[h]
            if n == "bunting":
                out[h] = {"error": "boom"}
                continue
            (d / f"{n}.glb").write_bytes(b"new")
            (d / f"{n}.json").write_text(json.dumps({"source": ["yft x", "1 cloth drawable(s) merged"]}))
            out[h] = {"name": n}
        return out

    r = cr.reexport(d, ["awning", "bunting"], b, 2, export_all=fake_export, log=lambda *a: None)
    assert r["failed"] == ["bunting"]
    assert (d / "awning.glb").read_bytes() == b"new"
    assert (d / "bunting.glb").read_bytes() == b"old-bunting"      # put back
    assert (b / "awning.glb").read_bytes() == b"old-awning"        # the old one kept in the backup


def test_cloth_rules_ready() -> None:
    # the values the queue rows were previewed with (step 1 rounds 14 / 20)
    assert cr.check_rules() == []


def test_position_box_and_reach() -> None:
    pb = bq.position_box([[0.0, 0.0, 0.0], [10.0, 2.0, -5.0], [4.0, 1.0, 3.0]])
    assert pb == [[0.0, 0.0, -5.0], [10.0, 2.0, 3.0]]
    assert bq.position_box([]) is None
    # a prop inside the box: no reach; a road stretching 100 m past it along x and 3 m up
    assert bq.box_reach([1.0, 0.0, 0.0], [2.0, 1.0, 1.0], pb) == 0.0
    assert abs(bq.box_reach([-100.0, 0.0, -1.0], [5.0, 5.0, 1.0], pb) - (100.0 ** 2 + 3.0 ** 2) ** 0.5) < 1e-9
    assert bq.box_reach([0.0, 0.0, 0.0], [1.0, 1.0, 1.0], None) == float("inf")
    # a camera d from the box is at least d - reach from the piece (triangle inequality)
    rng = np.random.default_rng(1)
    lo, hi = np.array([-100.0, 0.0, -1.0]), np.array([5.0, 5.0, 1.0])
    r = bq.box_reach(lo, hi, pb)

    def bd(p, a, b):
        return float(np.linalg.norm(np.maximum(np.maximum(np.asarray(a) - p, p - np.asarray(b)), 0.0)))

    for _ in range(200):
        c = rng.uniform(-400, 400, 3)
        assert bd(c, lo, hi) >= bd(c, *pb) - r - 1e-9
