"""Release 0.1 (12-23): an MLO room's box is put where its objects are (build_quest_pack.placed_room_box)."""
import numpy as np

import build_quest_pack as q


def test_box_of_the_right_size_moves_onto_its_objects():
    lo, hi = q.placed_room_box((-3, -2, 0), (3, 2, 3), [((10, 20, 0), (13, 24, 3)), ((12, 20, 0), (16.1, 24, 3))])
    assert np.allclose(lo, (10.05, 20, 0)) and np.allclose(hi, (16.05, 24, 3))


def test_box_stays_when_the_objects_do_not_have_its_size():
    lo, hi = q.placed_room_box((-3, -2, 0), (3, 2, 3), [((10, 20, 0), (40, 24, 3))])
    assert np.allclose(lo, (-3, -2, 0)) and np.allclose(hi, (3, 2, 3))


def test_box_stays_without_objects_or_size():
    assert np.allclose(q.placed_room_box((-3, -2, 0), (3, 2, 3), [])[0], (-3, -2, 0))
    assert np.allclose(q.placed_room_box((0, 0, 0), (0, 0, 0), [((1, 1, 1), (2, 2, 2))])[1], (0, 0, 0))


def test_doorways_place_a_box_its_objects_do_not_fill():
    # v_cashdepot's corridor: 13.6 m wide, its objects 11.5 m; the doorway at y -13.8
    lo, hi = q.placed_room_box((-15.4, -6.9, 0), (14.2, 6.7, 4), [((-13.9, -13.9, 0), (5.5, -2.4, 4))],
                               [(-13, -4.2, 0), (-8, -4.2, 3), (1.9, -13.8, 0), (4.8, -13.8, 2.5)])
    assert lo[1] < -13.9 and hi[1] > -4.2 and np.allclose(hi - lo, (29.6, 13.6, 4))


def test_box_stays_when_the_doorways_fit_it_better():
    lo, hi = q.placed_room_box((0, 0, 0), (6, 4, 3), [((20, 0, 0), (26, 4, 3))], [(0, 1, 0), (0, 3, 2)])
    assert np.allclose(lo, (0, 0, 0)) and np.allclose(hi, (6, 4, 3))


def test_mirror_portals_are_no_doorways():
    c = [[0, 0, 0]] * 4
    assert q.room_doors({"portals": [{"from": 3, "to": 0, "flags": 516, "corners": c},
                                     {"from": 3, "to": 4, "flags": 64, "corners": c}]}, 3) == c


def test_shell_subs_name_the_sub_chunks_of_the_limbo_pieces():
    from types import SimpleNamespace as N
    assert q.is_shell_piece({"bb_min": (-9, -19, 0), "bb_max": (9, 19, 4)})
    assert not q.is_shell_piece({"bb_min": (-2, -2, 0), "bb_max": (2, 2, 4)}) and not q.is_shell_piece(None)
    nd = [N(shell=s, drop=d, eset=e) for s, d, e in
          [("ranch#0", False, ""), ("ranch#0", True, ""), ("shop#1", False, "@shop#1:0^"), ("", False, ""), ("ranch#0", False, "")]]
    subs = [N(id=4, nodes=[0, 3]), N(id=5, nodes=[1, 2]), N(id=2, nodes=[4])]
    assert q.shell_subs(nd, subs) == {"ranch#0": [2, 4]}
