"""Facial clips of mission scenes through each ped's expressions (gta5/facial.py, gta5/exprvm.py).

A mission dictionary pairs every body clip ``X`` that has a face with ``X_facial``
(missprologueig_1: ``main_brad`` / ``main_brad_facial`` ...). The facial clip holds no
bones: only facial control tracks (24 floats, 25 vectors, 26 quaternions, plus 22 on
some), keyed by control ids that the ped's expressions read. So the bones it moves
depend on the ped: the same clip is baked once per ped model that plays ``X``, through
that model's expression dictionary (peds.ymt ExpressionDictionaryName -> .yed), the
expressions named after the drawables it wears.

Peds whose ExpressionDictionaryName is ``NULL`` (the prologue's guard ig_prolsec_02, the
hostages a_f_m_prolhost_01 / a_m_m_prolhost_01) have no expressions: their facial clips
drive nothing here (recorded as ``no_expressions``; a reference frame should confirm the
game shows them still-faced).

Output: ``gamedata/anims/<dict>/<facial clip>@<model>.tres`` (position / rotation / scale
tracks on the FACIAL_* / FB_* bones, axis-converted like every clip) and, in
``anims/index.json``, ``clips[<facial clip>].baked[<model>]``.
"""

from __future__ import annotations

import json
from pathlib import Path

from .charexport import facial_to_tres
from .facial import bake_facial
from .missionclips import OUT, safe_name
from .yed import parse_yed

NULL_EXPRESSIONS = 987444055  # joaat("NULL")


def worn_expressions(lp, ctx, outfit: dict[int, int] | None = None) -> list:
    """The ped's expressions named after the drawables it wears (default outfit unless given)."""
    from .pedexport import _ped_meta

    h = _ped_meta(lp.name, ctx).get("ExpressionDictionaryName")
    loc = ctx.yeds.get(h) if h and h != NULL_EXPRESSIONS else None
    if loc is None:
        return []
    exprs = parse_yed(ctx.ac.read(loc))
    worn = set()
    for c, dvs in lp.variation.components.items():
        if dvs:
            d = (outfit or {}).get(c, 0)
            worn.add(lp.variation.drawable_name(c, d if d < len(dvs) else 0, 0))
    return [e for e in exprs.values() if e.name.rsplit("/", 1)[-1].split(".")[0].lower() in worn]


def bake_for(dict_name: str, cd, clip_name: str, models: list[str], ctx, outfits: dict | None = None,
             out: Path = OUT) -> dict:
    """Bakes ``clip_name`` (a facial clip of ``cd``) for each model; returns model -> info."""
    from .pedexport import load_model

    clip = cd.clip(clip_name)
    res: dict = {}
    if clip is None:
        return res
    for m in models:
        lp = load_model(m, ctx)
        exprs = worn_expressions(lp, ctx, (outfits or {}).get(m))
        if not exprs:
            res[m] = {"no_expressions": True}
            continue
        prefix = "FACIAL_" if any(b.name and b.name.startswith("FACIAL_") and b.name != "FACIAL_facialRoot"
                                  for b in lp.skeleton.bones) else "FB_"
        bake = bake_facial(lp.skeleton, exprs, clip, bone_prefix=prefix)
        text, nt = facial_to_tres(bake, f"{clip_name}@{m}", loop=False)
        fn = out / safe_name(dict_name) / f"{safe_name(clip_name)}@{m}.tres"
        fn.parent.mkdir(parents=True, exist_ok=True)
        fn.write_text(text)
        res[m] = {"file": str(fn.relative_to(out)).replace("\\", "/"), "tracks": nt, "bones": len(bake.bones),
                  "inputs": bake.inputs, "frames": len(bake.times), "length": float(bake.times[-1]),
                  "expressions": [e.name for e in exprs], "stacks_ok": bake.depths_ok, "prefix": prefix}
    return res


def merge_index(out: Path, dict_name: str, clip_name: str, baked: dict) -> None:
    p = out / "index.json"
    doc = json.loads(p.read_text())
    ci = doc["dictionaries"].get(dict_name, {}).get("clips", {}).get(clip_name)
    if ci is None:
        return
    ci.setdefault("baked", {}).update(baked)
    p.write_text(json.dumps(doc, indent=1))
