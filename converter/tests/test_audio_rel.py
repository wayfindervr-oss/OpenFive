"""REL (audio metadata) reader tests on synthetic files."""

from __future__ import annotations

import struct

from gta5 import audio_rel as R
from gta5.hashes import joaat


def build_rel(rel_type: int, items: list[tuple[str, bytes]], names: list[str] = ()) -> bytes:  # type: ignore[assignment]
    block = bytearray(struct.pack("<I", 0x00123456))
    index = []
    for name, body in items:
        index.append((joaat(name), len(block), len(body)))
        block += body
    out = bytearray(struct.pack("<II", rel_type, len(block)) + bytes(block))
    nt = b"".join(n.encode() + b"\0" for n in names)
    offs = []
    o = 0
    for n in names:
        offs.append(o)
        o += len(n) + 1
    out += struct.pack("<II", len(nt) + 4 * len(names), len(names)) + b"".join(struct.pack("<I", x) for x in offs) + nt
    out += struct.pack("<I", len(index)) + b"".join(struct.pack("<III", *t) for t in index)
    out += struct.pack("<II", 0, 0)
    return bytes(out)


def sound(type_id: int, header_fields: dict[int, bytes], body: bytes) -> bytes:
    flags = 0
    hb = b""
    for bit in sorted(header_fields):
        flags |= 1 << bit
        hb += header_fields[bit]
    # bytes of the flags with no bits set are written as 0xAA ("none")
    for byte in range(4):
        if (flags >> (8 * byte)) & 0xFF == 0:
            flags |= 0xAA << (8 * byte)
    return bytes([type_id]) + struct.pack("<I", flags) + hb + body


def test_dat54_sound_graph() -> None:
    simple_l = sound(12, {2: struct.pack("<h", -300), 15: struct.pack("<I", joaat("radio"))},
                     struct.pack("<IIB", joaat("radio_02_pop/alright"), joaat("alright_left"), 0))
    simple_r = sound(12, {}, struct.pack("<IIB", joaat("radio_02_pop/alright"), joaat("alright_right"), 0))
    stream = sound(8, {}, struct.pack("<iB", 215000, 2) + struct.pack("<II", joaat("snd_l"), joaat("snd_r")))
    rnd = sound(14, {}, bytes([0, 2, 0, 0, 1]) + struct.pack("<If", joaat("snd_stream"), 1.0))
    speech = sound(4, {}, struct.pack("<iII", -1, 0, joaat("voice")) + bytes([5]) + b"hello")
    rel = build_rel(54, [("snd_l", simple_l), ("snd_r", simple_r), ("snd_stream", stream), ("snd_rnd", rnd),
                         ("snd_speech", speech)], names=["snd_l"])
    rf = R.parse_rel(rel)
    assert rf.rel_type == 54 and rf.names == ["snd_l"]
    assert all(i.parsed for i in rf.items), [i.error for i in rf.items]
    l = rf.get("snd_l")
    assert l is not None and l.type_name == "SimpleSound"
    assert l.header["volume"] == -300 and l.header["category"] == joaat("radio")
    assert l.fields["container"] == joaat("radio_02_pop/alright")
    st = rf.get("snd_stream")
    assert st is not None and st.fields["duration"] == 215000
    assert R.sound_children(st) == [joaat("snd_l"), joaat("snd_r")]
    tree = R.sound_tree(rf.by_hash, joaat("snd_rnd"))
    assert [d for d, _ in tree] == [0, 1, 2, 2]
    assert rf.get("snd_speech").fields["context"] == "hello"  # type: ignore[union-attr]


def test_dat54_trailing_bytes_fail() -> None:
    bad = sound(12, {}, struct.pack("<IIB", 1, 2, 0) + b"\x07")
    rf = R.parse_rel(build_rel(54, [("x", bad)]))
    assert not rf.items[0].parsed and "left over" in (rf.items[0].error or "")


def test_dat151_radio_station_and_padding() -> None:
    name = b"RADIO_02_POP".ljust(32, b"\0")
    st = struct.pack("<I", 25) + struct.pack("<IIIBb", 0xAA800A66, 2000, 0, 3, 0) + name + b"\0\0"
    st += struct.pack("<I", 2) + struct.pack("<II", joaat("tl_music"), joaat("tl_ads"))
    tl = struct.pack("<I", 26) + struct.pack("<IB", 0xAAAAAAA0, 2) + b"\0" * 8 + bytes([10]) + b"\0" * 4
    tl += struct.pack("<10I", *range(10)) + struct.pack("<IH", 0, 0)
    tl += struct.pack("<I", 2) + struct.pack("<IIII", 0, joaat("song_a"), 0, joaat("song_b"))
    tl += b"\0" * ((-len(tl)) % 16)  # game objects are zero padded to 16 bytes
    rf = R.parse_rel(build_rel(151, [("radio_02_pop", st), ("tl_music", tl)]))
    s = rf.get("radio_02_pop")
    t = rf.get("tl_music")
    assert s is not None and s.parsed and s.fields["name"] == "RADIO_02_POP"
    assert s.fields["track_lists"] == [joaat("tl_music"), joaat("tl_ads")]
    assert t is not None and t.parsed, t.error
    assert t.fields["category"] == 2 and [x["sound"] for x in t.fields["tracks"]] == [joaat("song_a"), joaat("song_b")]


def test_dat16_curve_and_dat22_category() -> None:
    pw = struct.pack("<I", 4) + struct.pack("<I", 0) + struct.pack("<ffI", 0.0, 1.0, 2) + struct.pack("<4f", 0, 0, 1, 1)
    rf = R.parse_rel(build_rel(16, [("lin", pw)]))
    c = rf.items[0]
    assert c.parsed and c.type_name == "PiecewiseLinearCurve" and c.fields["points"] == [(0.0, 0.0), (1.0, 1.0)]
    cat = struct.pack("<I", 0) + struct.pack("<I", 0) + struct.pack("<hhhhIhI", 0, -100, 0, 23900, 0, 0, 0)
    cat += struct.pack("<10h", *([0] * 10)) + bytes([0, 1]) + struct.pack("<I", joaat("child"))
    rf = R.parse_rel(build_rel(22, [("cat", cat)]))
    assert rf.items[0].parsed and rf.items[0].fields["volume"] == -100
    assert rf.items[0].fields["subcategories"] == [joaat("child")]
