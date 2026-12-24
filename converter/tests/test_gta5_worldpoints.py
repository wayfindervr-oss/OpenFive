"""World points of the script brains from a text IPL's 2dfx section (synthetic IPL, no game data)."""

from __future__ import annotations

from gta5.worldpoints import parse_ipl_world_points

IPL = """# IPL generated from SceneXml files:
#\tsynthetic.xml
vers
6
end
inst
end
2dfx
Scene_Root, 10.5, -20.25, 30, 13, 0, 0, 0, -1, test_brain_a, 0
Scene_Root, 1, 2, 3, 7, 0, 0, 0, -1, not_a_world_point, 0
Scene_Root, -4.5, 5.5, 6.75, 13, 0, 0, 0.5, -0.8660254, test_brain_b, 2
end
cars
Scene_Root, 1, 2, 3, 13, 0, 0, 0, -1, outside_2dfx, 0
end
"""


def test_type_13_rows_of_the_2dfx_section():
    pts = parse_ipl_world_points(IPL, "synthetic.ipl")
    assert [p.script for p in pts] == ["test_brain_a", "test_brain_b"]
    a, b = pts
    assert a.pos == (10.5, -20.25, 30.0) and a.rot == (0.0, 0.0, 0.0, -1.0) and a.flags == 0
    assert b.pos == (-4.5, 5.5, 6.75) and b.rot[2] == 0.5 and b.flags == 2 and b.src == "synthetic.ipl"


def test_the_three_ambient_ipls_are_read():
    """ambient_leeds.ipl holds the strangers-and-freaks launchers (money round 2): read beside ambient / ambient_sd,
    each with its update.rpf override; ambient_mp.ipl (MP brains) is not."""
    from gta5.worldpoints import OVERRIDES, SOURCES

    names = [e.rsplit("/", 1)[-1] for _a, e in SOURCES]
    assert names == ["ambient.ipl", "ambient_sd.ipl", "ambient_leeds.ipl"]
    assert all(e in OVERRIDES for _a, e in SOURCES)
    assert not any("ambient_mp" in e for _a, e in SOURCES)
