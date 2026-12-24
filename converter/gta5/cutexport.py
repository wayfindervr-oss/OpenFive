"""Cutscene export: one cutscene -> ``gamedata/cutscenes/<name>/`` for scripts/cutscene (gitignored).

    _tools\\py\\Scripts\\python.exe -m gta5.cutexport armenian_1_int pro_mcs_1 [--no-faces] [--jobs N]

(run from ``converter/``.) Output, derived from the player's files:

* ``scene.json``: the scene frame (``vOffset`` GTA position, ``fRotation`` heading: world = offset +
  Rz(rotation) * local, checked on armenian_1_int's hidden map objects against their animated
  replacements: 5 mm), the clip range, fades, every object (kind, name, model name, the script handle,
  lights, hidden map objects, blocking bounds, audio), the play events, camera cut times, subtitles with
  their text (GXT2 through gta5.gfx_text), the audio streams and the sections;
* ``sections/<n>.qcs``: section ``n``'s clips. ``QCS1`` + u32 raw size + zlib stream of: u32 JSON length,
  JSON (per object id: its tracks as ``[kind, bone, float offset, float count]``), then a float32 blob.
  Track kinds and their float layout (Godot ``Animation`` ``tracks/N/keys`` layouts, so the runtime builds
  animations with no per-key work): ``pos`` / ``mover_pos`` / ``cam_pos`` / ``scale`` ``[t, 1, x, y, z]``,
  ``rot`` / ``mover_rot`` / ``cam_rot`` ``[t, 1, x, y, z, w]``, ``float`` (``bone`` = the track id, e.g.
  camera 27 field of view) ``[t, v]``. Times are section-local seconds, constant tracks keep one key.
  Axes are Godot's (gta5.charexport.to_y_up / quat_to_y_up). Peds' bone names are the ped skeleton's
  (by tag); other objects' bones are ``#<tag>``. ``mover_*`` is the object's root relative to the scene
  frame; the camera's rotation is the camera basis (GTA cameras look along local +Y, which the axis
  change turns into Godot's -Z). Faces: ``_dual`` clips' facial control tracks are baked through the
  ped's expressions (gta5.facial, as gta5.missionfacial does for mission clips) into FACIAL_ / FB_ bone
  tracks of the same clip;
* ``audio``: the cutscene's AWC streams through gta5.audio_export (``gamedata/audio``).
"""

from __future__ import annotations

import argparse
import json
import math
import os
import struct
import sys
import time
import zlib
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

import numpy as np  # noqa: E402

from .charexport import quat_to_y_up, to_y_up  # noqa: E402
from .cutfile import CutFile, kind_of, name_objects, parse_cut, partial_hash, resolve  # noqa: E402
from .hashes import joaat  # noqa: E402
from .paths import REPO_ROOT  # noqa: E402
from .ycd import (FMT_FLOAT, FMT_QUAT, FMT_VEC3, TRACK_BONE_ROTATION, TRACK_BONE_TRANSLATION,  # noqa: E402
                  TRACK_MOVER_ROTATION, TRACK_MOVER_TRANSLATION)

OUT = REPO_ROOT / "gamedata" / "cutscenes"
QCS_MAGIC = b"QCS1"
TRACK_BONE_SCALE = 2
TRACK_CAMERA_TRANSLATION, TRACK_CAMERA_ROTATION = 7, 8
TRACK_FACIAL = (22, 24, 25, 26)
SKIP_ARGS = ("_type", "attributeList", "cutfAttributes")

# --- section files ----------------------------------------------------------------------------------


class _Blob:
    def __init__(self) -> None:
        self.parts: list[np.ndarray] = []
        self.n = 0

    def add(self, arr: np.ndarray) -> tuple[int, int]:
        a = np.ascontiguousarray(arr, dtype="<f4").reshape(-1)
        off = self.n
        self.parts.append(a)
        self.n += len(a)
        return off, len(a)


def _keys(times: np.ndarray, v: np.ndarray, transition: bool = True) -> np.ndarray:
    """Interleaved key floats: [t, 1, values...] per key (constant tracks: one key)."""
    if len(v) > 1 and np.allclose(v, v[0], atol=1e-6):
        times, v = times[:1], v[:1]
    cols = [times[:, None]] + ([np.ones((len(times), 1))] if transition else []) + [v]
    return np.concatenate(cols, 1)


def _fix_quats(q: np.ndarray) -> np.ndarray:
    q = q.copy()
    for k in range(1, len(q)):
        if np.dot(q[k], q[k - 1]) < 0:
            q[k] = -q[k]
    return q


def write_qcs(path: Path, header: dict, blob: _Blob) -> int:
    hj = json.dumps(header, separators=(",", ":")).encode("utf-8")
    hj += b" " * ((4 - (len(hj) + 4) % 4) % 4)
    body = struct.pack("<I", len(hj)) + hj + b"".join(p.tobytes() for p in blob.parts)
    comp = zlib.compress(body, 6)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(QCS_MAGIC + struct.pack("<I", len(body)) + comp)
    return len(comp) + 8


def read_qcs(path: Path) -> tuple[dict, np.ndarray]:
    d = path.read_bytes()
    if d[:4] != QCS_MAGIC:
        raise ValueError("not a QCS1 file")
    body = zlib.decompress(d[8:])
    (n,) = struct.unpack_from("<I", body, 0)
    return json.loads(body[4 : 4 + n]), np.frombuffer(body[4 + n :], dtype="<f4")


# --- one section (worker) ----------------------------------------------------------------------------

_W: dict = {}


def _winit(tag_names: dict[int, str], faces: dict) -> None:
    _W["tags"] = tag_names
    _W["faces"] = faces  # model -> (skeleton, expressions, prefix)


def _clip_tracks(clip, obj: dict, blob: _Blob) -> list[list]:
    tags: dict[int, str] = _W["tags"]
    out: list[list] = []
    kind = obj["kind"]
    seen: set[tuple[int, int]] = set()
    for ref in clip.anims:
        a = ref.animation
        if a is None:
            continue
        t = a.times()
        sel = np.flatnonzero((t >= ref.start - 1e-4) & (t <= ref.end + 1e-4))
        if len(sel) == 0:
            sel = np.arange(a.frames)
        times = (t[sel] - ref.start) / (ref.rate or 1.0)
        for i, b in enumerate(a.bone_ids):
            key = (b.bone_id, b.track)
            if key in seen:
                continue
            seen.add(key)
            tr = b.track
            if tr in TRACK_FACIAL:
                continue
            v = a.evaluate(i)[sel]
            if tr == TRACK_MOVER_TRANSLATION:
                out.append(["mover_pos", "", *blob.add(_keys(times, to_y_up(v[:, :3])))])
            elif tr == TRACK_MOVER_ROTATION and b.format == FMT_QUAT:
                out.append(["mover_rot", "", *blob.add(_keys(times, _fix_quats(quat_to_y_up(v))))])
            elif tr == TRACK_CAMERA_TRANSLATION:
                out.append(["cam_pos", "", *blob.add(_keys(times, to_y_up(v[:, :3])))])
            elif tr == TRACK_CAMERA_ROTATION and b.format == FMT_QUAT:
                out.append(["cam_rot", "", *blob.add(_keys(times, _fix_quats(quat_to_y_up(v))))])
            elif tr in (TRACK_BONE_TRANSLATION, TRACK_BONE_ROTATION, TRACK_BONE_SCALE):
                bone = tags.get(b.bone_id) if kind == "ped" else None
                bone = bone or f"#{b.bone_id}"
                if tr == TRACK_BONE_ROTATION and b.format == FMT_QUAT:
                    out.append(["rot", bone, *blob.add(_keys(times, _fix_quats(quat_to_y_up(v))))])
                elif tr == TRACK_BONE_TRANSLATION:
                    out.append(["pos", bone, *blob.add(_keys(times, to_y_up(v[:, :3])))])
                elif tr == TRACK_BONE_SCALE and b.format == FMT_VEC3:
                    out.append(["scale", bone, *blob.add(_keys(times, v[:, [0, 2, 1]]))])
            elif b.format == FMT_FLOAT:
                out.append(["float", str(tr) if not b.bone_id else f"{tr}:{b.bone_id}",
                            *blob.add(_keys(times, v[:, :1], transition=False))])
    face = _W["faces"].get(obj.get("model", "")) if obj.get("face") else None
    if face is not None:
        from .facial import bake_facial

        sk, exprs, prefix = face
        bake = bake_facial(sk, exprs, clip, bone_prefix=prefix)
        for bone in sorted(bake.bones):
            for trk, k in ((0, "pos"), (1, "rot"), (2, "scale")):
                v = bake.bones[bone].get(trk)
                if v is None or (bone, k) in {(x[1], x[0]) for x in out}:
                    continue
                if trk == 1:
                    v = _fix_quats(quat_to_y_up(v))
                elif trk == 0:
                    v = to_y_up(v[:, :3])
                else:
                    v = v[:, [0, 2, 1]]
                out.append([k, bone, *blob.add(_keys(bake.times, v))])
    return out


def export_section(job: tuple) -> dict:
    from .assets import ArchiveCache
    from .ycd import parse_ycd

    n, loc, start, objects_by_clip, out_path = job
    ac = ArchiveCache()
    cd = parse_ycd(ac.read((loc[0], loc[1])))
    ac.close()
    blob = _Blob()
    clips: dict[str, dict] = {}
    length = 0.0
    for c in cd.clips.values():
        base = c.short_name.rsplit("-", 1)[0]
        obj = objects_by_clip.get(partial_hash(base)) or objects_by_clip.get(partial_hash(base[:-5]))
        if obj is None:
            continue
        length = max(length, float(c.duration))
        clips[str(obj["id"])] = {"clip": c.short_name, "length": float(c.duration), "tracks": _clip_tracks(c, obj, blob)}
    header = {"section": n, "start": start, "length": length, "clips": clips}
    size = write_qcs(out_path, header, blob)
    return {"n": n, "length": length, "bytes": size, "clips": len(clips), "floats": blob.n}


# --- scene description ------------------------------------------------------------------------------

def _args(a: dict | None) -> dict | None:
    if not a:
        return None
    out = {"kind": kind_of(a["_type"])}
    for k, v in a.items():
        if k not in SKIP_ARGS:
            out[k] = v
    return out


def _text_lookup() -> dict[str, tuple[str, str]]:
    """hex label hash -> (table, text) over every table of the American text (gfx_text cache)."""
    from .gfx_text import load_text_db, save_text_db, text_db_path

    if not text_db_path().is_file():
        save_text_db()
    out: dict[str, tuple[str, str]] = {}
    for t, d in load_text_db().items():
        for h, s in d.items():
            out.setdefault(h, (t, s))
    return out


_FX_NAMES: dict[str, dict[int, str]] = {}


def fx_names(fxlist: str) -> dict[int, str]:
    """joaat -> name of every identifier a particle dictionary (``<fxlist>.ypt``) spells out (its effect,
    emitter and particle rules, textures, models): names the cutscene's particle objects (all 601 of the
    story set resolve)."""
    import re

    from .assets import ArchiveCache

    if fxlist in _FX_NAMES:
        return _FX_NAMES[fxlist]
    out: dict[int, str] = {}
    p = cache_dir_path() / "ysc" / "file_index.json"
    loc = json.loads(p.read_text()).get("ypt:" + fxlist) if p.is_file() else None
    if loc:
        ac = ArchiveCache()
        a, e = loc.rsplit("/", 1)
        b = bytes(ac.read((a, e)).system)
        ac.close()
        for m in re.finditer(rb"[A-Za-z_][A-Za-z0-9_\-]{3,60}", b):
            out[joaat(m.group().decode())] = m.group().decode()
    _FX_NAMES[fxlist] = out
    return out


def cache_dir_path():
    from .paths import cache_dir

    return cache_dir()


def describe(cf: CutFile, strings: dict) -> dict:
    objs = []
    for o in sorted(cf.objects.values(), key=lambda x: x.id):
        f = o.fields
        d: dict = {"id": o.id, "kind": o.kind, "name": o.name}
        if o.model:
            d["model"] = resolve(o.model, strings).lower()
        if o.handle:
            d["handle"] = resolve(o.handle, strings)
            d["handle_hash"] = o.handle
        if o.kind == "ped":
            d["face"] = bool(f.get("bFoundFaceAnimation")) and bool(f.get("bFaceAndBodyAreMerged"))
        if o.kind in ("light", "animated_light"):
            for k in ("vPosition", "vDirection", "vColour", "fIntensity", "fFallOff", "fConeAngle", "fInnerConeAngle",
                      "fExponentialFallOff", "iLightType", "iLightProperty", "uLightFlags", "uHourFlags", "fVolumeIntensity",
                      "fVolumeSizeScale", "fCoronaSize", "fCoronaIntensity", "fShadowBlur", "bStatic"):
                if k in f:
                    d[k] = f[k]
        elif o.kind == "hidden" or o.kind == "fixup":
            d["model"] = resolve(int(f.get("cName") or 0), strings).lower()
            d["model_hash"] = int(f.get("cName") or 0)
            d["position"] = f.get("vPosition")
            d["radius"] = f.get("fRadius")
        elif o.kind == "blocking_bounds":
            d["corners"] = f.get("vCorners")
            d["height"] = f.get("fHeight")
        elif o.kind == "audio":
            d["sound"] = f.get("cName")
            d["offset"] = f.get("fOffset")
        elif o.kind == "camera":
            d["near"] = f.get("fNearDrawDistance")
            d["far"] = f.get("fFarDrawDistance")
        elif o.kind == "vehicle":
            d["remove_bones"] = f.get("cRemoveBoneNameList") or []
        elif o.kind in ("particle_effect", "animated_particle_effect"):
            d["fxlist"] = resolve(int(f.get("athFxListHash") or 0), strings)
            fh = int(f.get("StreamingName") or 0)
            d["fx"] = fx_names(d["fxlist"]).get(fh) or resolve(fh, strings)
            d["model"] = ""
        objs.append(d)
    events = [[round(e.time, 5), e.id, e.name, e.object_id, _args(e.args)] for e in cf.events
              if e.id not in (22, 23)]  # SET_ANIM / CLEAR_ANIM: every animated object, 0 .. end (sections carry them)
    anim_spans: dict[int, list] = {}
    for e in cf.events:
        if e.id in (22, 23) and e.args and "iObjectId" in e.args:
            anim_spans.setdefault(int(e.args["iObjectId"]), []).append([round(e.time, 5), e.id == 22])
    return {"objects": objs, "events": events, "anim_events": {str(k): v for k, v in anim_spans.items()}}


def subtitles(cf: CutFile, texts: dict[str, tuple[str, str]]) -> list[dict]:
    out = []
    for e in cf.events:
        if e.id != 30 or not e.args:
            continue
        h = int(e.args.get("cName") or 0)
        t, s = texts.get(f"{h:08x}", ("", ""))
        out.append({"t": round(e.time, 4), "duration": e.args.get("fSubtitleDuration"), "label_hash": h, "table": t,
                    "text": s, "language": e.args.get("iLanguageID")})
    return out


def export_audio(cf: CutFile, log=print) -> list[dict]:
    """The cutscene's sound: an audio object named ``<NAME>.WAV`` plays the AWC ``<name>_mastered_only``
    (CUTSCENE_MASTERED_ONLY / PROLOGUE ... banks) from ``fOffset`` s at cutscene time 0 (armenian_1_int: the
    AWC is silent for its first ~50 s, sound starts at 52.6 s = fOffset). Streams that are a stereo pair
    (their loudness envelopes correlate > 0.95) are marked so."""
    from . import audio_awc as A
    from .audio_export import Exporter

    out = []
    objs = [o for o in cf.objects.values() if o.kind == "audio"]
    if not objs:
        return out
    ex = Exporter()
    by_stem = {r.stem: r for r in ex.idx.awcs.values()}
    for o in objs:
        nm = str(o.fields.get("cName") or "").lower()
        stem = nm[:-4] if nm.endswith(".wav") else nm
        ref = by_stem.get(stem + "_mastered_only") or by_stem.get(stem)
        d: dict = {"object": o.id, "sound": nm, "offset": o.fields.get("fOffset"), "container": None, "streams": []}
        if ref is None:
            log(f"audio: no AWC for {nm}")
            out.append(d)
            continue
        d["container"] = ref.container
        f = ex.awc(ref.container)
        if f is None:
            out.append(d)
            continue
        envs = {}
        for s in f.audio_streams():
            w = ex.export(ref.container, [s.id])
            if w is None:
                continue
            pcm = f.decode(s).astype(np.float32)
            win = max(1, s.rate // 10)
            m = len(pcm) // win
            envs[s.id] = np.sqrt((pcm[: m * win].reshape(m, win) ** 2).mean(1) + 1e-9)
            d["streams"].append({"id": s.id, **w.__dict__})
        ids = list(envs)
        pairs = []
        for i in range(len(ids)):
            for j in range(i + 1, len(ids)):
                a, b = envs[ids[i]], envs[ids[j]]
                n = min(len(a), len(b))
                if n > 10 and float(np.corrcoef(np.log(a[:n]), np.log(b[:n]))[0, 1]) > 0.95:
                    pairs.append([ids[i], ids[j]])
        d["stereo_pairs"] = pairs
        out.append(d)
    ex.save()
    return out


def face_rigs(cf: CutFile, strings: dict, log=print) -> dict:
    """model -> (skeleton, worn expressions, bone prefix) for the peds whose clips carry a face."""
    from .missionfacial import worn_expressions
    from .pedexport import PedContext, load_model

    models = sorted({resolve(o.model, strings).lower() for o in cf.objects.values()
                     if o.kind == "ped" and o.fields.get("bFoundFaceAnimation") and o.fields.get("bFaceAndBodyAreMerged")})
    if not models:
        return {}
    ctx = PedContext.create()
    out = {}
    for m in models:
        try:
            lp = load_model(m, ctx)
        except Exception as ex:  # noqa: BLE001
            log(f"face: {m}: {ex}")
            continue
        exprs = worn_expressions(lp, ctx)
        if not exprs:
            log(f"face: {m}: no expressions")
            continue
        prefix = "FACIAL_" if any(b.name and b.name.startswith("FACIAL_") and b.name != "FACIAL_facialRoot"
                                  for b in lp.skeleton.bones) else "FB_"
        out[m] = (lp.skeleton, exprs, prefix)
    return out


def export_cutscene(name: str, faces: bool = True, jobs: int = 4, out_root: Path = OUT, log=print,
                    scene_only: bool = False) -> dict:
    from .assets import ArchiveCache
    from .cutsurvey import index, load_listing, survey_cut
    from . import ysc_strings
    from export_mission import tag_names  # type: ignore  # converter/ on sys.path

    t0 = time.time()
    name = name.lower()
    win, swin, _copies = index(load_listing(jobs))
    if name not in win:
        raise FileNotFoundError(f"no cutscene {name}")
    sv = survey_cut((name, win[name], swin.get(name, {})))
    if not sv["ok"]:
        raise ValueError(f"{name}: {sv.get('error') or sv['errors']}")
    ac = ArchiveCache()
    cf = parse_cut(bytes(ac.read((win[name][0], win[name][1]))), name)
    ac.close()
    strings = ysc_strings.load()
    nsec = sv["sections"]
    lens = sv["section_lengths"]
    secs = [swin[name][i] for i in range(nsec)]
    # object names from the clip names (cheap second pass: the survey named them in its own copy)
    clip_bases: set[str] = set()
    from .ycd import parse_ycd
    ac = ArchiveCache()
    for loc in secs[:1] + secs[-1:]:
        clip_bases |= {c.short_name for c in parse_ycd(ac.read((loc[0], loc[1]))).clips.values()}
    ac.close()
    name_objects(cf, sorted(clip_bases))
    desc = describe(cf, strings)
    by_clip: dict[int, dict] = {}  # AnimStreamingBase (partial hash of the clip base name) -> object
    for d in desc["objects"]:
        o = cf.objects[d["id"]]
        if o.anim_base:
            by_clip[o.anim_base] = d
    out = out_root / name
    rigs = face_rigs(cf, strings, log) if faces and not scene_only else {}
    starts = list(np.cumsum([0.0] + lens[:-1]))
    jobs_l = [(i, secs[i], float(starts[i]), by_clip, out / "sections" / f"{i}.qcs") for i in range(nsec)]
    res = []
    if scene_only:  # scene.json again from the .cut, the section files kept (sizes from the existing ones)
        for i in range(nsec):
            f = jobs_l[i][4]
            h, blob = read_qcs(f)
            res.append({"n": i, "length": h["length"], "bytes": f.stat().st_size, "clips": len(h["clips"]),
                        "floats": len(blob)})
    else:
        with ProcessPoolExecutor(max_workers=jobs, initializer=_winit, initargs=(tag_names(), rigs)) as ex:
            for r in ex.map(export_section, jobs_l):
                res.append(r)
                log(f"  section {r['n']}: {r['clips']} clips, {r['floats'] / 1e6:.2f} M floats, {r['bytes'] / 1e6:.2f} MB")
    from .cutprops import export_props as export_cut_props
    export_cut_props(sorted({d['model'] for d in desc['objects'] if d['kind'] in ('prop', 'weapon') and d.get('model')}), log)
    texts = _text_lookup()
    scene = {
        "name": name, "source": win[name][:2], "duration": cf.duration, "clip_start": cf.clip_start(),
        "clip_end": cf.clip_end(), "offset": list(cf.offset), "rotation": cf.rotation,
        "trigger_offset": list(cf.trigger_offset), "flags": cf.flags, "fades": cf.fades,
        "blend_out": [cf.fades.get("iBlendOutCutsceneDuration"), cf.fades.get("iBlendOutCutsceneOffset")],
        "camera_cuts": [round(e.time, 5) for e in cf.events if e.id == 43],
        "section_bounds": cf.section_bounds(), "concat": cf.concat,
        "sections": [{"n": r["n"], "start": float(starts[r["n"]]), "length": r["length"],
                      "file": f"sections/{r['n']}.qcs"} for r in sorted(res, key=lambda r: r["n"])],
        "subtitles": subtitles(cf, texts), "audio": export_audio(cf, log),
        "faces": {m: {"bones_prefix": v[2], "expressions": [e.name for e in v[1]]} for m, v in rigs.items()},
        **desc,
    }
    if scene_only and (out / "scene.json").is_file():  # the faces were baked by the full export
        scene["faces"] = json.loads((out / "scene.json").read_text()).get("faces", {}) or scene["faces"]
    (out / "scene.json").write_text(json.dumps(scene, indent=0))
    idx_p = out_root / "index.json"
    idx = json.loads(idx_p.read_text()) if idx_p.is_file() else {}
    idx[name] = {"duration": cf.duration, "sections": nsec, "bytes": sum(r["bytes"] for r in res)}
    idx_p.write_text(json.dumps(idx, indent=1, sort_keys=True))
    log(f"{name}: {nsec} sections, {sum(r['clips'] for r in res)} clips, {sum(r['bytes'] for r in res) / 1e6:.1f} MB, "
        f"{len(scene['subtitles'])} subtitles, {sum(len(a['streams']) for a in scene['audio'])} audio streams, "
        f"faces {sorted(rigs)} ({time.time() - t0:.0f}s) -> {out}")
    return scene


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("names", nargs="+")
    ap.add_argument("--no-faces", action="store_true")
    ap.add_argument("--scene-only", action="store_true", help="rewrite scene.json only (sections kept)")
    ap.add_argument("--jobs", type=int, default=max(1, min(8, (os.cpu_count() or 2) - 1)))
    a = ap.parse_args()
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    for n in a.names:
        export_cutscene(n, faces=not a.no_faces, jobs=a.jobs, scene_only=a.scene_only)


if __name__ == "__main__":
    main()
