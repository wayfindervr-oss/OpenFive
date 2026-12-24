"""hidden_collision: the static YBNs of ymaps the pack does not draw (synthetic map index rows)."""

from hidden_collision import filter_boxes, hidden_ybns, ybn_ymap


def _ymaps():
    return [
        {"name": "cs3_07", "flags": 0},             # 0 drawn
        {"name": "cs3_07_mpgates", "flags": 1},     # 1 script IPL, off in the save
        {"name": "hei_cs3_07", "flags": 0},         # 2 an MP DLC copy (not active)
        {"name": "trevorstrailer", "flags": 1},     # 3 script IPL, on in the save
        {"name": "prologue01", "flags": 1},         # 4 North Yankton
        {"name": "m24_1_carrier", "flags": 1},      # 5 MP-only (not active)
    ]


ACTIVE = [0, 1, 3, 4]
STORY = {"trevorstrailer"}


def test_name_link():
    assert ybn_ymap("cs3_07_mpgates_1.ybn") == "cs3_07_mpgates"
    assert ybn_ymap("cs3_07_0") == "cs3_07"
    assert ybn_ymap("PO1_01_RACE_8.ybn") == "po1_01_race"


def test_hidden_island():
    names = ["cs3_07_0.ybn", "cs3_07_mpgates_1.ybn", "hei_cs3_07_0.ybn", "trevorstrailer_1.ybn", "prologue01_3.ybn",
             "m24_1_carrier_1.ybn", "no_ymap_of_this_name_1.ybn"]
    h = hidden_ybns(names, _ymaps(), ACTIVE, STORY)
    assert set(h) == {"cs3_07_mpgates_1", "hei_cs3_07_0", "prologue01_3", "m24_1_carrier_1"}
    assert h["cs3_07_mpgates_1"] == {"ymap": "cs3_07_mpgates", "duplicate": False}
    assert h["hei_cs3_07_0"]["duplicate"]          # a DLC copy of cs3_07's bounds
    assert not h["m24_1_carrier_1"]["duplicate"]


def test_hidden_yankton():
    names = ["cs3_07_0.ybn", "prologue01_3.ybn"]
    h = hidden_ybns(names, _ymaps(), ACTIVE, STORY, yankton=True)
    assert set(h) == {"cs3_07_0"}


def test_filter_boxes():
    boxes = [[["a.rpf", "cs3_07_0.ybn"], [0, 0, 0], [1, 1, 1]],
             [["a.rpf", "cs3_07_mpgates_1.ybn"], [0, 0, 0], [1, 1, 1]],
             [["a.rpf", "hei_cs3_07_0.ybn"], [0, 0, 0], [1, 1, 1]]]
    h = hidden_ybns([b[0][1] for b in boxes], _ymaps(), ACTIVE, STORY)
    assert [b[0][1] for b in filter_boxes(boxes, h, duplicates=False)] == ["cs3_07_0.ybn", "hei_cs3_07_0.ybn"]
    assert [b[0][1] for b in filter_boxes(boxes, h, duplicates=True)] == ["cs3_07_0.ybn"]
