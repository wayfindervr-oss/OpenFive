"""Story-state map layers (story_layers.py; build_quest_pack's per-layer cell trees and collision; hidden_collision's
island rule). Synthetic map index rows only."""

import numpy as np

import build_quest_pack as bq
import story_layers as sl
from hidden_collision import hidden_ybns

BASE = ["x64f.rpf/levels/gta5/destruction/exterior/des_x.rpf", "a.ymap"]
PATCH = ["update/x64/dlcpacks/patchday2ng/dlc.rpf/x64/levels/gta5/a.rpf", "a.ymap"]
MP = ["update/x64/dlcpacks/mpheist/dlc.rpf/x64/levels/gta5/a.rpf", "a.ymap"]


def _row(name, h, parent=0, flags=1, n=3, loc=BASE):
    return {"name": name, "hash": h, "parent": parent, "flags": flags, "n_entities": n, "loc": loc}


def _rows():
    return [
        _row("house_start", 1, parent=11),          # 0 composite start (LOD parent house_start_lod)
        _row("house_start_lod", 11, flags=3),       # 1 its script-flagged LOD ymap
        _row("house_end", 2, parent=12),            # 2 composite end
        _row("house_end_lod", 12, flags=1),         # 3
        _row("bill_old", 3, parent=13, loc=PATCH),  # 4 two billboards sharing one LOD ymap
        _row("bill_new", 4, parent=13, loc=PATCH),  # 5
        _row("bill_lod", 13, loc=PATCH),            # 6
        _row("mp_yacht", 5, loc=MP),                # 7 an Online DLC state
        _row("prologue03_grv", 6),                  # 8 North Yankton
        _row("trailer_int", 7),                     # 9 places an interior
        _row("occl_only", 8, n=0),                  # 10 no entities
        _row("base_block", 9, flags=0),             # 11 not script-managed
        _row("prop_on_base", 10, parent=9),         # 12 a script ymap under a base LOD ymap
        _row("sunkcargoship", 14),                  # 13 the Online extras switch it
    ]


TABLE = {"house_start", "house_end", "bill_old", "bill_new", "mp_yacht", "prologue03_grv", "trailer_int", "occl_only",
         "base_block", "prop_on_base", "sunkcargoship", "not_on_this_map"}


def _members():
    rows = _rows()
    return sl.select_members(rows, list(range(len(rows))), TABLE, {"trailer_int": 1}, interiors=False)


def test_select_members():
    m = _members()
    assert m == {
        "house_start": {"house_start"}, "house_start_lod": {"house_start"},
        "house_end": {"house_end"}, "house_end_lod": {"house_end"},
        "bill_old": {"bill_old"}, "bill_new": {"bill_new"}, "bill_lod": {"bill_new", "bill_old"},
        "prop_on_base": {"prop_on_base"},
    }
    # left out: the Online pack's state, North Yankton's, the interior, the empty one, the non-script ymap (and the
    # base LOD parent above prop_on_base), the extras' own, and a table name not on the map


def test_select_members_interiors():
    # story-state interiors (10-30): a building-table ymap placing an interior is a layer too; a LOD parent that
    # places one itself does not join
    rows = _rows() + [_row("lobby_int", 15, parent=16), _row("lobby_parent", 16)]
    table = TABLE | {"lobby_int"}
    m = sl.select_members(rows, list(range(len(rows))), table, {"trailer_int": 1, "lobby_int": 1, "lobby_parent": 1},
                          interiors=True)
    assert m["trailer_int"] == {"trailer_int"} and m["lobby_int"] == {"lobby_int"}
    assert "lobby_parent" not in m
    assert sl.select_members(rows, list(range(len(rows))), table, {"trailer_int": 1, "lobby_int": 1},
                             interiors=False).keys() == _members().keys()


def test_group_members():
    gs = {g.name: g for g in sl.group_members(_members())}
    assert set(gs) == {"house_start", "house_end", "bill_old", "bill_new", "bill_new+bill_old", "prop_on_base"}
    assert gs["house_start"].members == ["house_start", "house_start_lod"]   # the IPL's own ymap first
    assert gs["bill_new+bill_old"].ipls == ["bill_new", "bill_old"]          # the shared parent: shown while either is
    assert gs["bill_new+bill_old"].members == ["bill_lod"]


def test_profile_round_trip(tmp_path):
    p = tmp_path / "layers.txt"
    sl.write_profile(_members(), p)
    assert sl.read_profile(p) == _members()
    assert sl.read_profile(tmp_path / "missing.txt") == {}
    ng = tmp_path / "ng.txt"
    ng.write_text("# comment\nHOUSE_START\n\n")
    assert sl.read_new_game(ng) == {"house_start"}


def test_pack_of():
    assert sl.pack_of(BASE) == "base"
    assert sl.pack_of(PATCH) == "patchday2ng"
    assert sl.pack_of(MP) == "mpheist"


def _node(i, level, x, y, part="", parent=-1):
    n = bq.Node(id=i, level=level, lod_level=0, pos=np.array([x, y, 0.0]), arch=1, xf=[0.0] * 12, lod_dist=50.0,
                num_children=0, parent=parent)
    n.included = True
    n.key_pos = (x, y)
    n.part = part
    return n


def test_cells_partitioned_by_layer():
    # two layers on the same squares (a composite's start and end) and a region node: three separate trees
    nodes = [_node(0, 1, 10.0, 10.0, "house_start"), _node(1, 1, 12.0, 12.0, "house_end"),
             _node(2, 0, 10.0, 10.0, "house_start", parent=0), _node(3, 0, 11.0, 11.0, "house_end", parent=1),
             _node(4, 0, 11.0, 11.0)]
    nodes[0].kids = [2]
    nodes[1].kids = [3]
    cells, subs = bq.build_cells(nodes, top_per_entity=False)
    by_part = {}
    for s in subs:
        by_part.setdefault(s.part, []).append(s)
    assert {k: len(v) for k, v in by_part.items()} == {"house_start": 1, "house_end": 1, "": 1}
    for s in subs:
        assert all(nodes[i].part == s.part for i in s.nodes)
        assert cells[s.cell].part == s.part
    for c in cells:
        assert all(nodes[i].part == c.part for i in c.nodes)
        if c.parent >= 0:
            assert cells[c.parent].part == c.part


def test_cells_without_parts_unchanged():
    nodes = [_node(0, 1, 10.0, 10.0), _node(1, 0, 10.0, 10.0, parent=0), _node(2, 0, 300.0, 10.0)]
    nodes[0].kids = [1]
    cells, subs = bq.build_cells(nodes, top_per_entity=False)
    assert all(c.part == "" for c in cells) and all(s.part == "" for s in subs)
    assert [c.parent for c in cells][0] == -1 and len(subs) == 2


def _box(name, x0, y0, x1, y1):
    return [["a.rpf", name], [x0, y0, 0.0], [x1, y1, 10.0]]


def test_collision_per_layer():
    boxes = [_box("house_start_0.ybn", 1, 1, 20, 20), _box("house_end_0.ybn", 1, 1, 20, 20),
             _box("house_end_1.ybn", 200, 1, 220, 20)]
    parts = {"house_start": "house_start", "house_end": "house_end"}
    pb = bq.part_boxes(boxes, parts)
    assert [b[0][1] for b in pb["house_start"]] == ["house_start_0.ybn"]
    assert len(pb["house_end"]) == 2
    old = dict(sl.PARTS)
    sl.PARTS.clear()
    sl.PARTS.update(parts)
    try:
        man = {"rect": [-1000, -1000, 1000, 1000], "subs": [
            {"id": 0, "grid": [0, 0], "variants": [None], "part": "house_start"},
            {"id": 1, "grid": [0, 0], "variants": [None], "part": "house_end"}]}
        jobs = bq.collision_jobs(man, boxes, [], [])
        assert [j[4] for j in jobs] == [[["a.rpf", "house_start_0.ybn"]], [["a.rpf", "house_end_0.ybn"]]]
        # house_end's second YBN lies in a square none of its sub-chunks covers: a collision-only sub of that layer
        assert bq.add_collision_only_subs(man, boxes) == 1
        assert man["subs"][-1]["part"] == "house_end" and man["subs"][-1]["grid"] == [3, 0]
    finally:
        sl.PARTS.clear()
        sl.PARTS.update(old)


def test_island_collision_without_layers():
    ymaps = [{"name": "base", "flags": 0}, {"name": "house_end", "flags": 1}, {"name": "house_start", "flags": 1}]
    names = ["base_0.ybn", "house_end_0.ybn", "house_start_0.ybn"]
    # before: the profile's state (house_end on) decided
    assert set(hidden_ybns(names, ymaps, [0, 1, 2], {"house_end"})) == {"house_start_0"}
    # now: every story layer's bounds leave the island, whatever the profile
    assert set(hidden_ybns(names, ymaps, [0, 1, 2], {"house_end"}, story_layers={"house_end", "house_start"})) \
        == {"house_start_0", "house_end_0"}


def test_write_json(tmp_path):
    g1 = sl.Layer(name="house_start", ipls=["house_start"], members=["house_start"], entities=3,
                  gta_min=[0, 0, 0], gta_max=[10, 10, 5], default=True)
    g2 = sl.Layer(name="house_end", ipls=["house_end"], members=["house_end"], entities=2,
                  gta_min=[0, 0, 0], gta_max=[10, 10, 5])
    man = {"cells": [{"id": 0, "self": "c0", "timed": [], "part": "house_start"},
                     {"id": 1, "self": "c1", "timed": [["c1t0", 3]], "part": "house_end"}],
           "subs": [{"id": 0, "core": "s0c", "variants": ["s0d0", None], "timed": [], "sets": [], "part": "house_start"},
                    {"id": 1, "core": None, "variants": [None], "timed": [], "sets": [], "part": "house_end"},
                    {"id": 2, "core": "s2c", "variants": [], "timed": [], "sets": []}]}
    doc = sl.write_json([g1, g2], man, tmp_path / "story_layers.json", {"des_x": {"start": "house_start"}},
                        new_game={"house_start", "prologue01"})
    assert doc["new_game"] == ["house_start"]   # layer IPLs only
    by = {g["name"]: g for g in doc["layers"]}
    assert by["house_start"]["units"] == ["c0", "s0c", "s0d0"] and by["house_start"]["subs"] == [0]
    assert by["house_end"]["units"] == ["c1", "c1t0"] and by["house_end"]["subs"] == [1]
    assert by["house_start"]["default"] and not by["house_end"]["default"]
    assert by["house_start"]["box"] == [-40.0, -40.0, -50.0, 50.0, 45.0, 40.0]
    assert doc["composites"]["des_x"]["start"] == "house_start"


def test_interior_story_and_ids(monkeypatch):
    cfg = bq.Config()
    monkeypatch.setattr(sl, "layer_members", lambda: {"trevorstrailer", "trevorstrailertrash"})
    monkeypatch.setattr(sl, "STORY_INTERIORS", True)
    # the island: a layer member's interior is cut (kept in the tree, drawn by the story pack)
    f = bq.interior_story(cfg)
    assert f("trevorstrailertrash") == (True, "") and f("TREVORSTRAILER") == (True, "") and f("v_michael") == (False, "")
    assert bq.interior_id(cfg, "v_trailer", 0) == "v_trailer#0"
    # QC_STORY_INTERIORS=0: the island builds them from the profile as before
    monkeypatch.setattr(sl, "STORY_INTERIORS", False)
    assert bq.interior_story(cfg)("trevorstrailertrash") == (False, "")
    # the story pack: each interior in its member's layer, ids apart from the island's
    monkeypatch.setattr(sl, "STORY_INTERIORS", True)
    st = bq.Config(story_layers=True, only_ymaps=(1, 2))
    monkeypatch.setitem(sl.PARTS, "trevorstrailer", "trevorstrailer")
    g = bq.interior_story(st)
    assert g("trevorstrailer") == (False, "trevorstrailer") and g("other") == (False, "")
    assert bq.interior_id(st, "v_trailer", 0) == "v_trailer#s0"
    # the extras / Yankton never cut
    assert bq.interior_story(bq.Config(only_ymaps=(1,)))("trevorstrailer") == (False, "")


def test_interior_collision_per_layer(tmp_path):
    # two interiors in one square (the trailer's states): each layer's sub-chunk takes its own YBN and floor fill only
    m = [[1, 0, 0, 5], [0, 1, 0, 5], [0, 0, 1, 0]]
    ib = [(["a.rpf", "v_trailer.ybn"], m, [1, 1, 0], [20, 20, 5], "trevorstrailer"),
          (["a.rpf", "v_trailertrash.ybn"], m, [1, 1, 0], [20, 20, 5], "trevorstrailertrash"),
          (["a.rpf", "v_michael.ybn"], m, [1, 1, 0], [20, 20, 5])]   # (an island tuple: untagged)
    fill = tmp_path / "ifill.npy"
    fill.write_bytes(b"")
    fills = [(str(fill), [1, 1, 0], [20, 20, 5], "trevorstrailer")]
    man = {"subs": [{"id": 0, "grid": [0, 0], "part": "trevorstrailer"},
                    {"id": 1, "grid": [0, 0], "part": "trevorstrailertrash"},
                    {"id": 2, "grid": [0, 0]}]}
    jobs = {j[0]: j[4] for j in bq.collision_jobs(man, [], ib, fills)}
    assert jobs[0][0] == [["a.rpf", "v_trailer.ybn"], m] and jobs[0][1][:2] == ["@npy", str(fill)] and len(jobs[0]) == 2
    assert jobs[1] == [[["a.rpf", "v_trailertrash.ybn"], m]]
    assert jobs[2] == [[["a.rpf", "v_michael.ybn"], m]]
    # a layer's interior YBN in a square none of its sub-chunks covers: a collision-only sub of that layer
    lb = bq.layer_interior_boxes([(["a.rpf", "v_trailer.ybn"], m, [70, 1, 0], [80, 20, 5], "trevorstrailer")], [])
    assert list(lb) == ["trevorstrailer"] and lb["trevorstrailer"][0][1] == [70, 1, 0]
    man = {"rect": [-1000, -1000, 1000, 1000],
           "subs": [{"id": 0, "grid": [0, 0], "variants": [None], "part": "trevorstrailer"}]}
    assert bq.add_collision_only_subs(man, [], lb) == 1
    assert man["subs"][-1]["part"] == "trevorstrailer" and man["subs"][-1]["grid"] == [1, 0]
    assert bq.layer_interior_boxes([(["a.rpf", "v_michael.ybn"], m, [0, 0, 0], [1, 1, 1], "")], []) == {}


def test_new_game_sets(tmp_path):
    from gta5.hashes import joaat
    p = tmp_path / "sets.txt"
    p.write_text("# comment\nv_carshowroom:csr_beforeMission\nv_hospital:0x4c686ba9\n\n")
    assert sl.read_new_game_sets(p) == {f"v_carshowroom:{joaat('csr_beforemission'):08x}", "v_hospital:4c686ba9"}
    assert sl.read_new_game_sets(tmp_path / "missing.txt") == set()


def test_write_json_interiors(tmp_path):
    g1 = sl.Layer(name="trevorstrailer", ipls=["trevorstrailer"], members=["trevorstrailer"], entities=1,
                  gta_min=[0, 0, 0], gta_max=[10, 10, 5], default=True)
    g2 = sl.Layer(name="trevorstrailertrash", ipls=["trevorstrailertrash"], members=["trevorstrailertrash"], entities=1,
                  gta_min=[0, 0, 0], gta_max=[10, 10, 5])
    man = {"cells": [], "subs": [
        {"id": 0, "core": "s0c", "variants": [], "timed": [],
         "sets": [["s0e", "v_trailer:53261497"], ["s0r", "@v_trailer#s0:1"]], "part": "trevorstrailer"},
        {"id": 1, "core": "s1c", "variants": [], "timed": [], "sets": [], "part": "trevorstrailertrash"}]}
    ints = [{"id": "v_trailer#s0", "name": "v_trailer", "ymap": "trevorstrailer"},
            {"id": "v_trailertrash#s0", "name": "v_trailertrash", "ymap": "trevorstrailertrash"}]
    doc = sl.write_json([g1, g2], man, tmp_path / "story_layers.json", {}, new_game={"trevorstrailer"}, interiors=ints,
                        new_game_sets={"v_trailer:00000001", "v_michael:00000002"})
    by = {g["name"]: g for g in doc["layers"]}
    assert by["trevorstrailer"]["interiors"] == ["v_trailer#s0"]
    assert by["trevorstrailertrash"]["interiors"] == ["v_trailertrash#s0"]
    # the interior's room and entity-set units are its layer's
    assert by["trevorstrailer"]["units"] == ["s0c", "s0e", "s0r"]
    # a new game's sets: only the pack's interiors' (v_michael is the island's)
    assert doc["new_game_sets"] == ["v_trailer:00000001"]
