"""Round 13: WeaponSettings / VehicleCollisionSettings slot reading, clip audio tags (synthetic data only)."""

import struct

from gta5 import audio_weapons as W
from gta5.rsc7 import ResourceReader
from gta5.ycd import ClipTag, read_tags

SYS = 0x50000000


def _weapon_raw() -> bytes:
    raw = bytearray(276)
    for k, off in W.SLOTS.items():
        struct.pack_into("<I", raw, off, 0x1000 + off)
    struct.pack_into("<I", raw, W.SLOTS["shell_casing_sound"], W.NULL)
    struct.pack_into("<f", raw, 24, -2.0)
    struct.pack_into("<I", raw, 28, 50)
    struct.pack_into("<f", raw, 32, 0.2)
    struct.pack_into("<i", raw, 80, 1)
    struct.pack_into("<I", raw, W.RELOAD_SET, 0xA2BE26FB)
    return bytes(raw)


def test_weapon_settings_slots():
    rec = W.read_weapon_settings(_weapon_raw(), lambda h: h != 0x1000 + W.SLOTS["echo"])
    assert rec["fire"] == f"{0x1000 + 8:08x}" and rec["report"] == f"{0x1000 + 20:08x}"
    assert rec["echo"] == ""                     # does not resolve to a sound
    assert rec["shell_casing_sound"] == ""       # the null sound
    assert rec["report_volume_delta"] == -2.0 and rec["report_predelay_delta"] == 50
    assert rec["shell_casing"] == 1 and rec["reload_set"] == "a2be26fb"


def test_vehicle_collision_slots():
    raw = bytearray(208)
    for k, off in W.VC_SOUNDS.items():
        struct.pack_into("<I", raw, off, 0x2000 + off)
    struct.pack_into("<f", raw, 36, 20.0)
    struct.pack_into("<ff", raw, 148, 0.0, 25.0)
    struct.pack_into("<ff", raw, 168, 1.0, 20.0)
    struct.pack_into("<I", raw, W.VC_MATERIAL, 0x022F79CB)
    rec = W.read_vehicle_collisions(bytes(raw), lambda h: True)
    assert rec["slow_scrape_loop"] == f"{0x2000 + 20:08x}" and rec["sweetener"] == f"{0x2000 + 32:08x}"
    assert rec["sweetener_threshold"] == 20.0 and rec["collision"] == [0.0, 25.0] and rec["scrape"] == [1.0, 20.0]
    assert rec["material"] == "022f79cb"


def _tag_resource() -> ResourceReader:
    """A crTags list with two tags: an audio event at phase 0.25 and a foley tag."""
    buf = bytearray(0x400)
    # list at 0x000: -> pointers at 0x020, count 2
    struct.pack_into("<QH", buf, 0x000, SYS + 0x020, 2)
    struct.pack_into("<QQ", buf, 0x020, SYS + 0x040, SYS + 0x0A0)
    for base, name, start, attr_p, value in ((0x040, W.AUDIO_TAG, 0.25, 0x100, 0x457C3DDE),
                                             (0x0A0, 0x7EA9DFC4, 0.5, 0x180, 0x2EDADD93)):
        struct.pack_into("<I", buf, base + 0x18, name)
        struct.pack_into("<QH", buf, base + 0x20, SYS + attr_p, 1)
        struct.pack_into("<ff", buf, base + 0x40, start, start)
        struct.pack_into("<Q", buf, attr_p, SYS + attr_p + 0x10)
        a = attr_p + 0x10
        struct.pack_into("<I", buf, a + 0x08, 0x0C)
        struct.pack_into("<I", buf, a + 0x18, W.AUDIO_TAG_EVENT if name == W.AUDIO_TAG else 0x7EA9DFC4)
        struct.pack_into("<I", buf, a + 0x20, value)
    return ResourceReader(bytes(buf))


def test_clip_tags_and_reload_events():
    tags = read_tags(_tag_resource(), SYS)
    assert [t.name for t in tags] == [W.AUDIO_TAG, 0x7EA9DFC4]
    assert tags[0].attrs[W.AUDIO_TAG_EVENT] == 0x457C3DDE and abs(tags[0].start - 0.25) < 1e-6
    ev = W.reload_events(tags, {0x457C3DDE: 0x0447F73F, 0x2EDADD93: 0x1})
    assert ev == [[0.25, "0447f73f"]]            # the foley tag is not a weapon audio event
    assert W.reload_events([ClipTag(W.AUDIO_TAG, 0.1, 0.1, {W.AUDIO_TAG_EVENT: 0x99})], {}) == []
    assert read_tags(_tag_resource(), 0) == []
