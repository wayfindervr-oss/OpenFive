"""Synthetic-fixture tests for the GTA V format layer (no game data needed)."""

from __future__ import annotations

import struct

import numpy as np
import pytest

from gta5 import hashes
from gta5.hashes import NG_LUT, NameDict, joaat, meta_hash, ng_hash
from gta5.keys import (
    ENC_AES,
    ENC_NG,
    ENC_NONE,
    ENC_OPEN,
    DotNetRandom,
    GameKeys,
    aes_decrypt,
    aes_encrypt,
    ng_decrypt,
)
from gta5.meta import Meta, MetaError, Pso
from gta5.rpf import (
    BinaryEntry,
    DirEntry,
    Resource,
    ResourceEntry,
    RpfArchive,
    RpfError,
    resource_size_from_flags,
    resource_version,
    walk,
)
from gta5.ymap import parse_ymap
from gta5.ytyp import parse_ytyp

from synth import Bin, MetaBuilder, Nested, PsoBuilder, Res, build_rpf, ng_encrypt, synthetic_keys

# --------------------------------------------------------------------- hashes


def test_joaat_known_values():
    # Public reference values for the one-at-a-time hash.
    assert hashes.joaat_bytes(b"a") == 0xCA2E9442
    assert hashes.joaat_bytes(b"The quick brown fox jumps over the lazy dog") == 0x519E91F5
    assert joaat("ADDER") == joaat("adder")
    assert meta_hash("CEntityDef") != joaat("CEntityDef")


def test_ng_lut_matches_published_digest():
    import hashlib

    from gta5 import _key_hashes as KH

    assert hashlib.sha1(NG_LUT).hexdigest() == KH.PC_LUT_SHA1
    assert ng_hash("X64A.RPF") == ng_hash("x64a.rpf")
    assert ng_hash("a\\b") == ng_hash("a/b")


def test_name_dict_roundtrip(tmp_path):
    d = NameDict()
    d.add_file_name("Prop_Bench_01.ydr")
    assert d.get(joaat("prop_bench_01")) == "prop_bench_01"
    assert d.label(0x1234) == "0x00001234"
    p = tmp_path / "names.json"
    d.save(str(p))
    assert NameDict.load(str(p)).names == d.names


def test_key_hash_tables_shape():
    from gta5 import _key_hashes as KH

    assert len(KH.PC_NG_KEY_SHA1) == 101
    assert len(KH.PC_NG_DECRYPT_TABLE_SHA1) == 17 * 16
    assert all(len(h) == 40 for h in KH.PC_NG_KEY_SHA1)


# --------------------------------------------------------------------- crypto


def test_aes_roundtrip_keeps_tail():
    key = bytes(range(32))
    data = bytes(range(37))
    enc = aes_encrypt(data, key)
    assert enc[32:] == data[32:] and enc[:32] != data[:32]
    assert aes_decrypt(enc, key) == data


def test_ng_roundtrip_with_synthetic_tables():
    s = synthetic_keys()
    data = bytes(range(256)) * 3 + b"tail!"
    enc = ng_encrypt(s, data, "foo.rpf", 12345)
    assert enc != data and enc[-5:] == b"tail!"
    assert s.keys.decrypt_ng(enc, "foo.rpf", 12345) == data
    # a different name/length selects a different key
    assert s.keys.decrypt_ng(enc, "bar.rpf", 12345) != data or s.keys.ng_key_index("bar.rpf", 12345) == s.keys.ng_key_index("foo.rpf", 12345)


def test_ng_key_index_wraps_uint32():
    k = GameKeys()
    i = k.ng_key_index("x", 0xFFFFFFFF)
    assert i == ((ng_hash("x") + 0xFFFFFFFF + 61) & 0xFFFFFFFF) % 101


def test_dotnet_random_reference_values():
    # Reference outputs of System.Random(seed).Next() for the compat generator.
    r = DotNetRandom(0)
    assert [r.sample() for _ in range(3)] == [1559595546, 1755192844, 1649316166]
    r = DotNetRandom(42)
    assert r.sample() == 1434747710


# ------------------------------------------------------------------------ rpf


def _resource_system(n: int = 0x2000, fill: int = 7) -> bytes:
    return bytes([fill]) * n


@pytest.mark.parametrize("mode", [ENC_NONE, ENC_OPEN, ENC_AES, ENC_NG])
def test_rpf_roundtrip_all_modes(mode):
    s = synthetic_keys()
    inner = build_rpf({"inner.txt": b"hello nested" * 10}, s, mode, name="inner.rpf")
    tree = {
        "readme.txt": Bin(b"plain text " * 100, compress=False),
        "levels": {
            "gta5": {
                "data.meta": Bin(b"<xml/>" * 50, compress=True, encrypt=mode in (ENC_AES, ENC_NG)),
                "thing.ytyp": Res(2, _resource_system(0x2000, 3)),
                "big.ydr": Res(0x65, _resource_system(0x4000, 9), _resource_system(0x2000, 1)),
            },
            "empty": {},
        },
        "script.ysc": Res(10, _resource_system(0x2000, 5)),
        "inner.rpf": Nested(inner),
    }
    raw = build_rpf(tree, s, mode, name="outer.rpf")
    a = RpfArchive.from_bytes(raw, "outer.rpf", s.keys)
    assert a.encryption == mode
    paths = {a.entry_path(e): e for e in a.entries}
    assert "levels/gta5/thing.ytyp" in paths and isinstance(paths["levels/empty"], DirEntry)
    e = paths["readme.txt"]
    assert isinstance(e, BinaryEntry) and a.read_binary(e) == b"plain text " * 100
    assert a.read_binary(paths["levels/gta5/data.meta"]) == b"<xml/>" * 50
    r = a.read_resource(paths["levels/gta5/big.ydr"])
    assert isinstance(r, Resource) and r.version == 0x65
    assert r.system_size == 0x4000 and r.graphics_size == 0x2000
    assert bytes(r.system) == _resource_system(0x4000, 9) and bytes(r.graphics) == _resource_system(0x2000, 1)
    assert bytes(a.read_resource(paths["script.ysc"]).system) == _resource_system(0x2000, 5)
    nested = list(walk(a))
    assert [n.name for n in nested] == ["outer.rpf", "inner.rpf"]
    sub = nested[1]
    (f,) = list(sub.files())
    assert sub.read_binary(f) == b"hello nested" * 10
    assert sub.path == "outer.rpf/inner.rpf"


def test_rpf_wrong_key_is_detected():
    s = synthetic_keys(1)
    raw = build_rpf({"a.txt": b"x"}, s, ENC_NG, name="a.rpf")
    other = synthetic_keys(2)
    with pytest.raises(RpfError):
        RpfArchive.from_bytes(raw, "a.rpf", other.keys)


def test_rpf_bad_magic():
    with pytest.raises(RpfError):
        RpfArchive.from_bytes(b"\0" * 64, "x.rpf", None)


def test_resource_flag_helpers():
    from synth import flags_for_size

    f = flags_for_size(0x6000, 2)
    assert resource_size_from_flags(f) == 0x6000
    assert resource_version(f, flags_for_size(0x2000, 0)) == 0x20
    # documented examples: ss=0, s5=1 -> 16384; ss=1, s8=1 -> 262144
    assert resource_size_from_flags(1 << 11) == 16384
    assert resource_size_from_flags(1 | (1 << 4)) == 262144


# ----------------------------------------------------------------------- meta


MAPDATA_TYPES = ["CMapData", "rage__fwInstancedMapData", "rage__spdAABB",
                 "rage__fwGrassInstanceListDef", "rage__fwGrassInstanceListDef__InstanceData"]


def _ymap_meta(split_entities: bool = False) -> bytes:
    mb = MetaBuilder()
    H = meta_hash
    ents = [
        dict(archetypeName=joaat("prop_a"), position=(1.0, 2.0, 3.0), rotation=(0.0, 0.0, 0.7071, 0.7071),
             scaleXY=1.0, scaleZ=1.5, parentIndex=-1, lodDist=100.0, lodLevel=0, flags=32, guid=7),
        dict(archetypeName=joaat("prop_a_lod"), position=(1.0, 2.0, 3.0), rotation=(0.0, 0.0, 0.0, 1.0),
             scaleXY=1.0, scaleZ=1.0, parentIndex=-1, lodDist=500.0, lodLevel=1, numChildren=1),
        dict(archetypeName=joaat("hill_slod"), position=(5.0, 5.0, 0.0), rotation=(0.0, 0.0, 0.0, 1.0),
             scaleXY=2.0, scaleZ=2.0, parentIndex=3, lodDist=3000.0, lodLevel=4),
    ]
    if split_entities:
        b1 = mb.add_block(H("CEntityDef"), mb.pack("CEntityDef", ents[0]))
        b2 = mb.add_block(H("CEntityDef"), mb.pack("CEntityDef", ents[1]) + mb.pack("CEntityDef", ents[2]))
        locs = [(b1, 0), (b2, 0), (b2, 128)]
    else:
        b1 = mb.add_block(H("CEntityDef"), b"".join(mb.pack("CEntityDef", e) for e in ents))
        locs = [(b1, 0), (b1, 128), (b1, 256)]
    ptrs = b"".join(struct.pack("<Q", mb.ptr(b, o)) for b, o in locs)
    if split_entities:  # pointer array spanning two POINTER blocks
        pb = mb.add_block(7, ptrs[:8])
        mb.add_block(7, ptrs[8:])
    else:
        pb = mb.add_block(7, ptrs)
    hb = mb.add_block(0x4A, struct.pack("<2I", joaat("phys_a"), joaat("phys_b")))
    root = mb.add_block(H("CMapData"), mb.pack("CMapData", dict(
        name=joaat("test_strm_0"), parent=joaat("test_lod"), flags=2, contentFlags=1,
        streamingExtentsMin=(-10.0, -10.0, -5.0), streamingExtentsMax=(10.0, 10.0, 5.0),
        entitiesExtentsMin=(-1.0, -1.0, -1.0), entitiesExtentsMax=(1.0, 1.0, 1.0),
        entities=(mb.ptr(pb, 0), 3), physicsDictionaries=(mb.ptr(hb, 0), 2),
    )))
    return mb.build(root, MAPDATA_TYPES + ["CEntityDef"])


@pytest.mark.parametrize("split", [False, True])
def test_ymap_meta(split):
    sysb = _ymap_meta(split)
    res = Resource("t.ymap", 2, (2 << 28) | ((len(sysb) // 0x2000) << 17), 0, sysb)
    y = parse_ymap(res)
    assert y.name == joaat("test_strm_0") and y.parent == joaat("test_lod")
    assert y.streaming_extents_min == (-10.0, -10.0, -5.0)
    assert y.flags == 2 and y.content_flags == 1
    assert [e.lod_level for e in y.entities] == [0, 1, 4]
    e0 = y.entities[0]
    assert e0.archetype == joaat("prop_a") and e0.position == (1.0, 2.0, 3.0)
    assert e0.rotation[3] == pytest.approx(0.7071, abs=1e-4)
    assert e0.scale_z == 1.5 and e0.guid == 7 and e0.flags == 32
    assert y.entities[2].parent_index == 3 and y.entities[2].lod_name == "SLOD3"
    assert y.physics_dictionaries == [joaat("phys_a"), joaat("phys_b")]


def _ytyp_meta() -> bytes:
    mb = MetaBuilder()
    H = meta_hash
    base = dict(name=joaat("prop_a"), textureDictionary=joaat("prop_a_txd"), drawableDictionary=0,
                lodDist=150.0, flags=0x20000, bbMin=(-1.0, -2.0, -3.0), bbMax=(1.0, 2.0, 3.0),
                bsCentre=(0.0, 0.0, 0.0), bsRadius=3.7, assetType=3, assetName=joaat("prop_a"))
    b_base = mb.add_block(H("CBaseArchetypeDef"), mb.pack("CBaseArchetypeDef", base))
    timed = dict(base, name=joaat("lamp_night"), timeFlags=0x00FF0000)
    b_time = mb.add_block(H("CTimeArchetypeDef"), mb.pack("CTimeArchetypeDef", timed))
    ent = mb.add_block(H("CEntityDef"), mb.pack("CEntityDef", dict(
        archetypeName=joaat("prop_a"), position=(0.5, 0.5, 0.0), rotation=(0, 0, 0, 1.0), scaleXY=1.0, scaleZ=1.0, parentIndex=-1)))
    ep = mb.add_block(7, struct.pack("<Q", mb.ptr(ent, 0)))
    mlo = dict(base, name=joaat("int_room"), mloFlags=1, entities=(mb.ptr(ep, 0), 1))
    b_mlo = mb.add_block(H("CMloArchetypeDef"), mb.pack("CMloArchetypeDef", mlo))
    ptrs = mb.add_block(7, b"".join(struct.pack("<Q", mb.ptr(b, 0)) for b in (b_base, b_time, b_mlo)))
    deps = mb.add_block(0x4A, struct.pack("<I", joaat("dep_ytd")))
    root = mb.add_block(H("CMapTypes"), mb.pack("CMapTypes", dict(
        name=joaat("test_types"), archetypes=(mb.ptr(ptrs, 0), 3), dependencies=(mb.ptr(deps, 0), 1))))
    return mb.build(root, ["CMapTypes", "CBaseArchetypeDef", "CTimeArchetypeDef", "CMloArchetypeDef", "CEntityDef"])


def test_ytyp_meta():
    sysb = _ytyp_meta()
    y = parse_ytyp(Resource("t.ytyp", 2, (len(sysb) // 0x2000) << 17, 0, sysb))
    assert y.name == joaat("test_types") and y.dependencies == [joaat("dep_ytd")]
    a, t, m = y.archetypes
    assert (a.kind, t.kind, m.kind) == ("base", "time", "mlo")
    assert a.name == joaat("prop_a") and a.texture_dictionary == joaat("prop_a_txd")
    assert a.lod_dist == 150.0 and a.bb_max == (1.0, 2.0, 3.0) and a.bs_radius == pytest.approx(3.7)
    assert a.flags == 0x20000 and a.asset_name == joaat("prop_a")
    assert t.time_flags == 0x00FF0000
    assert m.mlo_flags == 1 and len(m.mlo_entities) == 1 and m.mlo_entities[0].position == (0.5, 0.5, 0.0)


def test_meta_rejects_wrong_root():
    sysb = _ytyp_meta()
    with pytest.raises(MetaError):
        parse_ymap(Resource("t.ymap", 2, (len(sysb) // 0x2000) << 17, 0, sysb))


def test_ymap_inside_ng_rpf_end_to_end():
    s = synthetic_keys()
    sysb = _ymap_meta()
    raw = build_rpf({"maps": {"test_strm_0.ymap": Res(2, sysb)}}, s, ENC_NG, name="maps.rpf")
    a = RpfArchive.from_bytes(raw, "maps.rpf", s.keys)
    (e,) = [f for f in a.files() if isinstance(f, ResourceEntry)]
    y = parse_ymap(a.read_resource(e))
    assert len(y.entities) == 3


# ------------------------------------------------------------------------ pso


def test_pso_ymap():
    """PSO layout as found in real files: 8-byte pointer cells whose first
    big-endian u32 is the block/offset pointer, arrays as u32 pointer, u32,
    u16 count, u16 capacity, and names stored as string pointers."""
    H = meta_hash
    pb = PsoBuilder()
    pb.add_struct("CEntityDef", 128, [
        ("archetypeName", 0x0B, 3, 8, 0), ("position", 0x09, 0, 32, 0), ("rotation", 0x0A, 0, 48, 0),
        ("scaleXY", 0x07, 0, 64, 0), ("scaleZ", 0x07, 0, 68, 0), ("parentIndex", 0x05, 0, 72, 0),
        ("lodLevel", 0x0E, 0, 84, 0),
    ])
    pb.add_struct("CMapData", 512, [
        ("name", 0x0B, 7, 8, 0), ("parent", 0x0B, 0, 12, 0x100000),
        ("ARRAYINFO", 0x0C, 3, 0, 0), ("entities", 0x0D, 0, 96, 2),
    ])
    ptr = lambda b, o: (b & 0xFFF) | (o << 12)  # noqa: E731
    sb = pb.add_block(1, b"pad\0Pso_Prop\0")
    e = bytearray(128)
    struct.pack_into(">IIHH", e, 8, ptr(sb, 4), 0, 8, 9)
    struct.pack_into(">3f", e, 32, 4.0, 5.0, 6.0)
    struct.pack_into(">4f", e, 48, 0.0, 0.0, 0.0, 1.0)
    struct.pack_into(">2f", e, 64, 1.0, 1.0)
    struct.pack_into(">i", e, 72, -1)
    struct.pack_into(">i", e, 84, 2)
    eb = pb.add_block(H("CEntityDef"), bytes(e))
    pblk = pb.add_block(12, struct.pack(">II", ptr(eb, 0), 0))
    m = bytearray(512)
    struct.pack_into(">I", m, 8, joaat("pso_map"))
    m[12:28] = b"pso_parent".ljust(16, b"\0")
    struct.pack_into(">IIHH", m, 96, ptr(pblk, 0), 0, 1, 1)
    root = pb.add_block(H("CMapData"), bytes(m))
    y = parse_ymap(pb.build(root))
    assert y.form == "pso" and y.name == joaat("pso_map") and y.parent == joaat("pso_parent")
    (ent,) = y.entities
    assert ent.archetype == joaat("pso_prop") and ent.position == (4.0, 5.0, 6.0) and ent.lod_level == 2



def test_codewalker_magic_roundtrip():
    """Synthetic blob in the magic.dat scheme unlocks to the same material."""
    import zlib

    from gta5.hashes import joaat_bytes
    from gta5.keys import decode_codewalker_magic

    s = synthetic_keys(7)
    k = s.keys
    payload = b"".join(k.ng_keys) + k.ng_tables.astype("<u4").tobytes() + NG_LUT + bytes(16)
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    db = aes_encrypt(c.compress(payload) + c.flush(), k.aes_key)
    h = joaat_bytes(k.aes_key)
    rnd = DotNetRandom(h - (1 << 32) if h & 0x80000000 else h)
    streams = [rnd.next_bytes(len(db)) for _ in range(4)]
    blob = bytes((db[i] + sum(st[i] for st in streams)) & 0xFF for i in range(len(db)))
    out = decode_codewalker_magic(blob, k.aes_key)
    assert out.ng_keys == k.ng_keys and np.array_equal(out.ng_tables, k.ng_tables) and out.lut == NG_LUT


# ---------------------------------------------------- graphics pages / grass


def _grass_ymap(split_instances: bool):
    """A *_grass_*.ymap-like resource: the grass instance blocks live in the
    graphics pages (0x6xxxxxxx pointers), and the instance array of one batch
    continues across two blocks."""
    mb = MetaBuilder()
    H = meta_hash
    inst = []
    for i in range(5):
        r = bytearray(16)
        struct.pack_into("<3H", r, 0, min(i * 16384, 65535), 32768, 65535 if i == 4 else 0)
        r[6], r[7] = 128, 128  # normal ~ up
        r[8:11] = bytes([10 * i, 20, 30])
        r[11], r[12] = 255 if i == 0 else 0, 200
        inst.append(bytes(r))
    t_inst = H("rage__fwGrassInstanceListDef__InstanceData")
    if split_instances:
        ib = mb.add_block(t_inst, b"".join(inst[:2]), graphics=True)
        mb.add_block(t_inst, b"".join(inst[2:]), graphics=True)
    else:
        ib = mb.add_block(t_inst, b"".join(inst), graphics=True)
    aabb = struct.pack("<8f", 0.0, 100.0, 10.0, 0.0, 64.0, 200.0, 20.0, 0.0)
    batch = mb.pack("rage__fwGrassInstanceListDef", dict(
        BatchAABB=aabb, ScaleRange=(0.5, 1.5, 0.2), archetypeName=joaat("prop_grass_01"),
        lodDist=60, LodFadeStartDist=40.0, LodInstFadeRange=0.5, OrientToTerrain=1.0,
        InstanceList=(mb.ptr(ib, 0), 5)))
    gb = mb.add_block(H("rage__fwGrassInstanceListDef"), batch)
    imd = mb.pack("rage__fwInstancedMapData", dict(ImapLink=joaat("link"), GrassInstanceList=(mb.ptr(gb, 0), 1)))
    root = mb.add_block(H("CMapData"), mb.pack("CMapData", dict(name=joaat("x_grass_0"), instancedData=imd)))
    sysb = mb.build(root, MAPDATA_TYPES)
    gfx = mb.graphics
    sysf = (len(sysb) // 0x2000) << 17
    gfxf = (len(gfx) // 0x2000) << 17
    return Resource("x_grass_0.ymap", 2, sysf, gfxf, sysb + gfx)


@pytest.mark.parametrize("split", [False, True])
def test_graphics_page_pointer_grass_ymap(split):
    res = _grass_ymap(split)
    assert res.graphics_size > 0
    m = Meta(res.system, res.graphics)
    assert any(b.in_graphics for b in m.blocks)
    y = parse_ymap(res)
    assert y.name == joaat("x_grass_0") and y.imap_link == joaat("link")
    (b,) = y.grass_batches
    assert b.archetype == joaat("prop_grass_01") and b.count == 5 and y.grass_instance_count == 5
    assert b.positions.shape == (5, 3)
    np.testing.assert_allclose(b.positions[1], [16.0, 150.0, 10.0], atol=1e-4)
    np.testing.assert_allclose(b.positions[4], [64.0 * 65535 / 65536, 150.0, 10.0 + 10.0 * 65535 / 65536], atol=1e-3)
    assert b.normals[0][2] > 0.99
    assert b.colors[3].tolist() == [30, 20, 30] and b.ao[0] == 200
    assert b.scales[0] == pytest.approx(1.5) and b.scales[1] == pytest.approx(0.5)
    assert b.lod_dist == 60 and b.scale_range == (0.5, 1.5, pytest.approx(0.2))


def test_graphics_pointer_needs_graphics_segment():
    res = _grass_ymap(False)
    with pytest.raises(MetaError):
        Meta(res.system)  # graphics pages not supplied -> out of range


def test_struct_array_crossing_blocks_and_array_bytes():
    res = _grass_ymap(True)
    m = Meta(res.system, res.graphics)
    root = m.root()
    gl = root["instancedData"]["GrassInstanceList"]
    (batch,) = m.array(gl)
    il = batch["InstanceList"]
    items = m.array(il)  # generic decode across the block boundary
    assert [it["Position"][0] for it in items] == [0, 16384, 32768, 49152, 65535]
    assert items[2]["Color"] == [20, 20, 30]
    assert len(m.array_bytes(il, 16)) == 80
    il.count = 6  # more items than exist
    with pytest.raises(MetaError):
        m.array_bytes(il, 16)
