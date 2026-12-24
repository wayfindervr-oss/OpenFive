"""Peds and clip export with synthetic data (no game data)."""

from __future__ import annotations

import struct

import numpy as np

from gta5.charexport import clip_to_tres, mat_to_y_up, ped_to_gltf, quat_to_y_up, to_y_up
from gta5.drawable import (Bone, Drawable, Geometry, Model, Shader, ShaderParam, Skeleton, VertexComponent,
                           VertexDeclaration, quat_matrix)
from gta5.gltf import accessor_array, read_glb
from gta5.hashes import joaat
from gta5.peds import (DrawableVariation, Ped, PedComponent, PedVariation, SkinData, component_bone_map,
                       copy_nearest_skin, dlc_rank, ped_files, skin_geometry, verify_component_skin)
from gta5.ycd import CH_CACHED_QUAT1, CH_QUANT_FLOAT, CH_STATIC_VEC3, FMT_QUAT, FMT_VEC3, parse_ycd

from synth_anim import SynthChannel, make_ycd, write_animation, write_sequence


def _bone(name, tag, idx, parent, t=(0, 0, 0), r=(0, 0, 0, 1)):
    return Bone(name, tag, idx, parent, 0, r, t, (1, 1, 1))


def ped_skeleton() -> Skeleton:
    """root (180 deg about Z, like SKEL_ROOT) -> pelvis -> thigh -> calf; pelvis -> spine."""
    return Skeleton([
        _bone("SKEL_ROOT", 0, 0, -1, r=(0, 0, 1, 0)),
        _bone("SKEL_Pelvis", 11816, 1, 0),
        _bone("SKEL_L_Thigh", 58271, 2, 1, t=(0.1, 0, -0.1)),
        _bone("SKEL_L_Calf", 63931, 3, 2, t=(0, 0, -0.4)),
        _bone("SKEL_Spine0", 23553, 4, 1, t=(0, 0, 0.2)),
    ])


def _decl() -> VertexDeclaration:
    comps = [VertexComponent(0, 6, 0, 12), VertexComponent(1, 9, 12, 4), VertexComponent(2, 9, 16, 4),
             VertexComponent(3, 6, 20, 12), VertexComponent(6, 5, 32, 8)]
    return VertexDeclaration(0b1001111, 40, 5, 0, comps)


def _geometry(pos, weights, indices, bone_ids, shader=0) -> Geometry:
    raw = b""
    for p, w, i in zip(pos, weights, indices):
        raw += struct.pack("<3f4B4B3f2f", *p, *w, *i, 0, 0, 1, 0.5, 0.5)
    tris = np.arange(len(pos) - len(pos) % 3, dtype=np.uint16)
    return Geometry(shader, len(pos), len(tris), 3, _decl(), raw, tris, list(bone_ids))


def compact_component(owner: Skeleton) -> Drawable:
    """A component whose own skeleton keeps only root, calf and spine (calf's
    parent re-linked to the root, as in the game's compacted skeletons)."""
    own = Skeleton([_bone("SKEL_ROOT", 0, 0, -1), _bone("SKEL_L_Calf", 63931, 1, 0, t=(0.1, 0, -0.5)),
                    _bone("SKEL_Spine0", 23553, 2, 0, t=(0, 0, 0.2))])
    A = np.array([a[:3, 3] for a in owner.absolute()])
    pos = [A[3] + (0.02, 0, -0.1), A[3] + (0, 0.02, -0.2), A[3] + (0.01, 0, -0.15),
           A[4] + (0.05, 0, 0.0), A[4] + (0, 0.05, 0.05), A[4] + (0.03, 0.03, 0.02)]
    w = [(255, 0, 0, 0)] * 3 + [(128, 127, 0, 0)] * 3
    idx = [(1, 0, 0, 0)] * 3 + [(2, 1, 0, 0)] * 3  # compact indices: 1 = calf, 2 = spine
    g = _geometry(pos, w, idx, [0, 1, 2])
    sh = Shader(joaat("ped"), 0, 0, [ShaderParam(joaat("specularIntensityMult"), 1, values=np.array([[0.5, 0, 0, 0]]))])
    m = Model([g], [], render_mask=255, has_skin=True)
    return Drawable("lowr_000_u", [sh], {"high": [m]}, (0, 0, 0, 0), (0, 0, 0, 0), (0, 0, 0), 1.0,
                    (-1, -1, -1), (1, 1, 1), skeleton=own)


def test_ped_variation_names():
    var = PedVariation({0: [DrawableVariation(17, 0, [(1, 255), (1, 255)])],
                        2: [DrawableVariation(9, 2, [(0, 255)])],
                        3: [DrawableVariation(1, 0, [(0, 255)]), DrawableVariation(33, 1, [(2, 0)])]})
    assert var.drawable_name(0) == "head_000_r"
    assert var.texture_name(0, 0, 1) == "head_diff_000_b_whi"
    assert var.drawable_name(2, 0, 2) == "hair_000_u_2"
    assert var.drawable_name(3, 1) == "uppr_001_m" and var.texture_name(3, 1) == "uppr_diff_001_a_bla"


def test_component_bones_map_by_tag():
    owner = ped_skeleton()
    d = compact_component(owner)
    mp = component_bone_map(d, owner)[0]
    assert mp.tolist() == [0, 3, 4]  # compact root, calf, spine -> ped indices
    g = d.lods["high"][0].geometries[0]
    sd = skin_geometry(d, g, mp, owner)
    assert sd.joints[0, 0] == 3 and sd.joints[4, 0] == 4 and sd.joints[4, 1] == 3
    assert np.allclose(sd.weights.sum(1), 1)
    rep = verify_component_skin(d, owner)
    assert rep["unresolved"] == 0 and rep["median_bone_dist"] < 0.25
    # the compacted skeleton's own bind pose is not the ped's: by index the calf would be far off
    own_calf = d.skeleton.absolute()[1][:3, 3]
    assert np.linalg.norm(own_calf - owner.absolute()[3][:3, 3]) > 0.05


def test_copy_nearest_skin():
    src = SkinData(np.array([[1, 0, 0, 0], [2, 0, 0, 0]]), np.array([[1, 0, 0, 0], [1, 0, 0, 0]], dtype=np.float32))
    out = copy_nearest_skin(np.array([[0.0, 0, 0.1], [0, 0, 0.9]]), np.array([[0.0, 0, 0], [0, 0, 1]]), src)
    assert out.joints[:, 0].tolist() == [1, 2] and out.copied


def test_axis_conversion_is_one_rotation():
    rng = np.random.default_rng(1)
    q = rng.normal(size=4)
    q /= np.linalg.norm(q)
    v = rng.normal(size=3)
    R = quat_matrix(q)
    m = np.eye(4)
    m[:3, :3] = R
    # rotating then converting == converting both
    assert np.allclose(to_y_up(R @ v), quat_matrix(quat_to_y_up(q)) @ to_y_up(v))
    assert np.allclose(mat_to_y_up(m)[:3, :3], quat_matrix(quat_to_y_up(q)))


def test_ped_to_gltf_skin_and_bind():
    owner = ped_skeleton()
    d = compact_component(owner)
    ped = Ped("synthped", owner, PedVariation({}), [PedComponent(4, 0, 0, "lowr_000_u", d, None, "x", ("a", "b"))])
    ex = ped_to_gltf(ped)
    doc, binary = read_glb(ex.glb)
    skin = doc["skins"][0]
    assert len(skin["joints"]) == 5
    ibm = accessor_array(doc, binary, skin["inverseBindMatrices"]).reshape(-1, 4, 4).transpose(0, 2, 1)
    # node TRS chain reproduces the bind pose: global * inverse bind = identity
    nodes = doc["nodes"]

    def local(n):
        m = np.eye(4)
        if "rotation" in n:
            m[:3, :3] = quat_matrix(n["rotation"])
        if "translation" in n:
            m[:3, 3] = n["translation"]
        return m

    parent = {c: i for i, n in enumerate(nodes) for c in n.get("children", [])}
    for j in skin["joints"]:
        g = np.eye(4)
        k = j
        while k is not None and k in skin["joints"]:
            g = local(nodes[k]) @ g
            k = parent.get(k)
        assert np.allclose(g @ ibm[skin["joints"].index(j)], np.eye(4), atol=1e-5)
    prim = doc["meshes"][0]["primitives"][0]
    joints = accessor_array(doc, binary, prim["attributes"]["JOINTS_0"])
    assert joints[0, 0] == 3 and joints[4, 0] == 4
    pos = accessor_array(doc, binary, prim["attributes"]["POSITION"])
    assert np.allclose(pos[0], to_y_up(d.lods["high"][0].geometries[0].positions[0]), atol=1e-6)
    assert ex.manifest["materials"]["lowr:0"]["spec_intensity"] == 0.5
    assert abs(ex.manifest["root_height"] - (-float(d.lods["high"][0].geometries[0].positions[:, 2].min()))) < 1e-6


def test_clip_to_tres_tracks_and_mover():
    frames = 31
    t = np.arange(frames)
    rots = np.array([[0, 0, np.sin(a / 2), np.cos(a / 2)] for a in 0.05 * t])

    def build(rb):
        ch = [SynthChannel(CH_QUANT_FLOAT, 0, k, values=rots[:, k], quantum=1e-5, offset=-1.0) for k in range(3)]
        ch.append(SynthChannel(CH_CACHED_QUAT1, 0, 3))
        ch.append(SynthChannel(CH_QUANT_FLOAT, 1, 1, values=0.05 * t, quantum=1e-4, offset=0.0))  # mover y
        ch.append(SynthChannel(CH_STATIC_VEC3, 2, 0, static=(0.0, 0.0, 0.0)))
        s = write_sequence(rb, ch[:4] + [ch[4]], frames)
        a = write_animation(rb, [(11816, FMT_QUAT, 1), (0, FMT_VEC3, 5)], [s], frames, 64, 1.0)
        return {"a": a}

    cd = parse_ycd(make_ycd(build, [("walk", "a", 0.0, 1.0, 1.0)]))
    ex = clip_to_tres(cd.clip("walk"), {11816: "SKEL_Pelvis"})
    assert ex.tracks == 1
    assert 'NodePath("Skeleton3D:SKEL_Pelvis")' in ex.text and '"rotation_3d"' in ex.text
    assert abs(ex.mover_speed - 1.5) < 1e-3  # 1.5 m over 1 s
    keys = ex.text.split("PackedFloat32Array(")[1].split(")")[0].split(", ")
    assert len(keys) == frames * 6
    q_last = np.array([float(x) for x in keys[-4:]])
    assert np.allclose(q_last, quat_to_y_up(rots[-1]), atol=1e-4)


def test_ped_files_override_order():
    lst = [["x64v.rpf/models/cdimages/streamedpeds_players.rpf", "player_zero/head_000_r.ydd", 165, 1],
           ["update/x64/dlcpacks/mppatchesng/dlc.rpf/x64/models/cdimages/mppatches.rpf", "player_zero/head_000_r.ydd", 165, 1],
           ["update/x64/dlcpacks/patchday4ng/dlc.rpf/x64/models/cdimages/patchday4ng.rpf", "player_zero.ymt", 2, 1],
           ["update/x64/dlcpacks/patchday3ng/dlc.rpf/x64/models/cdimages/patchday3ng.rpf", "player_zero.ymt", 2, 1],
           ["x64v.rpf/models/cdimages/streamedpeds_players.rpf", "player_one/head_000_r.ydd", 165, 1]]
    dl = ["mppatchesng", "patchday3ng", "patchday4ng"]
    pf = ped_files(lst, "player_zero", dl)
    assert "mppatches" in pf.get("player_zero/head_000_r.ydd")[0]
    assert "patchday4ng" in pf.get("player_zero.ymt")[0]
    assert pf.get("player_one/head_000_r.ydd") is None
    assert dlc_rank("update/update.rpf", dl) > dlc_rank("update/x64/dlcpacks/patchday4ng/dlc.rpf", dl) > 0


def test_material_rules_hair_and_lashes():
    from gta5.charexport import material_for

    def sh(name, order=None):
        params = [] if order is None else [ShaderParam(joaat("orderNumber"), 1, values=np.array([[order, 0, 0, 0]]))]
        return Shader(joaat(name), 0, 0, params)

    assert material_for(sh("ped_hair_spiked", 0.0), "hair")["hidden"] is False
    shell = material_for(sh("ped_hair_spiked", 1.0), "hair")
    assert shell["hidden"] is True and shell["mode"] == "hair"
    assert material_for(sh("ped_hair_spiked", 8.0), "hair")["hidden"] is False
    assert material_for(sh("ped_hair_cutout_alpha"), "teef")["mode"] == "hair"  # eyelashes: soft alpha
    assert material_for(sh("ped_wrinkle_cs"), "head")["skin"] is True


def test_yed_input_map_runs():
    from gta5.yed import ExprTrack, Expression

    e = Expression("x", 0, [ExprTrack(100, 1, 1, False), ExprTrack(7, 26, 1, True), ExprTrack(8, 24, 2, True),
                            ExprTrack(200, 0, 0, False), ExprTrack(9, 24, 2, True), ExprTrack(0, 24, 2, True)])
    m = e.input_map()
    assert m[(7, 26)].bone_id == 100 and m[(8, 24)].bone_id == 100 and m[(9, 24)].bone_id == 200
    assert (0, 24) not in m
