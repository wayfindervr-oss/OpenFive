"""Tests against the user's real install. Skipped when it (or keys) is absent."""

from __future__ import annotations

import pytest

from gta5.keys import KeyError_, load_keys
from gta5.paths import gta5_dir, install_present
from gta5.rpf import ResourceEntry, RpfArchive

pytestmark = pytest.mark.skipif(not install_present(), reason="GTA V install not present")


def _keys(require_ng: bool):
    try:
        return load_keys(require_ng=require_ng)
    except KeyError_ as ex:
        pytest.skip(str(ex))


def test_aes_key_located_and_validated():
    k = _keys(require_ng=False)
    assert k.has_aes and not k.validate()


def test_open_common_rpf_and_parse_a_ymap():
    _keys(require_ng=True)
    k = load_keys()
    from gta5.rpf import walk
    from gta5.ymap import parse_ymap

    with RpfArchive.open(gta5_dir() / "x64i.rpf", k) as a:
        for sub in walk(a):
            for e in sub.files():
                if isinstance(e, ResourceEntry) and e.ext == "ymap":
                    y = parse_ymap(sub.read_resource(e))
                    assert y.name != 0
                    return
    pytest.skip("no ymap found in x64i.rpf")


def test_parse_real_models_and_textures():
    """First YTD/YDR/YDD/YFT in x64i.rpf parse, decode and pass the sanity checks."""
    _keys(require_ng=True)
    k = load_keys()
    from gta5.drawable import check_drawable, parse_ydd, parse_ydr, parse_yft
    from gta5.export import drawable_to_gltf
    from gta5.rpf import walk
    from gta5.ytd import parse_ytd

    want = {"ytd", "ydr", "ydd", "yft"}
    with RpfArchive.open(gta5_dir() / "x64i.rpf", k) as a:
        for sub in walk(a):
            for e in sub.files():
                if not (isinstance(e, ResourceEntry) and e.ext in want):
                    continue
                res = sub.read_resource(e)
                if e.ext == "ytd":
                    td = parse_ytd(res)
                    t = td.textures[0]
                    assert t.decode(0).shape == (t.height, t.width, 4)
                else:
                    if e.ext == "ydr":
                        ds = [parse_ydr(res)]
                    elif e.ext == "ydd":
                        ds = parse_ydd(res).drawables
                    else:
                        ds = [parse_yft(res).drawable]
                    if e.ext == "ydr":  # plain map drawable: boxes must hold strictly
                        assert not check_drawable(ds[0]).errors
                    g, rep = drawable_to_gltf(ds[0], lambda n: None)
                    assert rep.triangles > 0 and g.to_glb()[:4] == b"glTF"
                want.discard(e.ext)
                if not want:
                    return
    pytest.skip(f"not found in x64i.rpf: {want}")
