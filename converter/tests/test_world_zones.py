"""popzone grouping for the world menu's travel page (converter/world_zones.py), synthetic popzone text."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5 import population as pop  # noqa: E402
from world_zones import group_zones  # noqa: E402

POPZONE = """# synthetic
zone
Z_AAA1, 0.0, 0.0, -100.0, 10.0, 10.0, 500.0, AAA, 0
Z_AAA2, 20.0, 0.0, -100.0, 60.0, 40.0, 500.0, aaa, 0
Z_BBB1, -50.0, -50.0, -100.0, -40.0, -45.0, 500.0, BBB, 0
end
"""


def test_group_by_label_largest_box_first() -> None:
    zones = group_zones(pop.parse_popzone_ipl(POPZONE))
    assert [z.label for z in zones] == ["AAA", "BBB"]
    a = zones[0]
    assert a.boxes[0] == [20.0, 0.0, 60.0, 40.0]   # 1600 m2 before the 100 m2 box
    assert a.area == 1700.0
    j = a.to_json()
    assert j["label"] == "AAA" and len(j["boxes"]) == 2 and j["area"] == 1700.0
    assert zones[1].boxes == [[-50.0, -50.0, -40.0, -45.0]]
