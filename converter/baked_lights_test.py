"""Pre-baked night lighting, desktop A/B on the current pack (FORMATS "Pre-baked night lighting").

Copies the qmesh intermediates of the pack's units in a rect (GTA x0 y0 x1 y1) out of the shared cache into
``--work`` (the cache and gamedata/ stay untouched), bakes the map lights into the copies (build_quest_pack
lights_stage), writes <work>/baked_lights.bin for that rect, then bakes the copies to <work>/res/<unit>.res with
quest_bake --units --out-dir. View with:

    QC_RES_OVERRIDE=res://<work>/res QC_BAKED_LIGHTS_BIN=res://<work>/baked_lights.bin  Godot ... --world=quest
    (QC_BAKED_LIGHTS=0 for the live-light side)

    _tools\\py\\Scripts\\python.exe converter\\baked_lights_test.py --rect -250 -2150 400 -750 --work build/bl_test
"""

from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import build_quest_pack as q  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--rect", nargs=4, type=float, required=True)
    ap.add_argument("--work", default="build/bl_test")
    ap.add_argument("--src", default=str(q.SRC_MESH), help="the pack's qmesh intermediates (read only)")
    ap.add_argument("--jobs", type=int, default=8)
    ap.add_argument("--max-level", type=int, default=q.BAKED_LIGHTS_MAX_LEVEL)
    ap.add_argument("--no-godot", action="store_true")
    a = ap.parse_args()
    work = (q.REPO_ROOT / a.work).resolve()
    (work / "m").mkdir(parents=True, exist_ok=True)
    (work / "res").mkdir(parents=True, exist_ok=True)
    (work / ".gdignore").write_text("")
    man = json.loads((q.QUEST_DIR / "manifest.json").read_text())
    x0, y0, x1, y1 = a.rect
    lv = q.unit_levels(man)
    sel = []
    for uid, u in man["units"].items():
        ab = u.get("aabb")
        if not ab or lv.get(uid, 0) > a.max_level:
            continue
        # Godot x = GTA x, Godot z = -GTA y
        if ab[1][0] >= x0 and ab[0][0] <= x1 and ab[1][2] >= -y1 and ab[0][2] <= -y0:
            sel.append(uid)
    t0 = time.time()
    src = Path(a.src)
    for uid in sel:
        d = work / "m" / f"{uid}.qmesh"
        s = src / f"{uid}.qmesh"
        if s.is_file() and (not d.is_file() or d.stat().st_size == 0):
            shutil.copy2(s, d)
    print(f"{len(sel)} units in the rect (levels <= {a.max_level}), copied in {time.time() - t0:.0f}s", flush=True)
    st = q.lights_stage(man, a.jobs, src_mesh=work / "m", out_bin=work / "baked_lights.bin", units=sel,
                        max_level=a.max_level, rect=a.rect)
    # the units to bake: those whose qmesh carries baked light (the rest load the pack's own .res)
    lit = []
    import gta5.bakedlights as bl
    for uid in sel:
        p = work / "m" / f"{uid}.qmesh"
        if p.is_file() and bl.read_head(p).get("baked_lights"):
            lit.append(uid)
    (work / "units.txt").write_text("\n".join(lit) + "\n")
    print(f"{len(lit)} units carry baked light", flush=True)
    if a.no_godot:
        return 0
    rel = work.relative_to(q.REPO_ROOT).as_posix()
    t1 = time.time()
    r = subprocess.run([str(q.GODOT), "--headless", "--path", str(q.REPO_ROOT), "--script", "res://converter/godot/quest_bake.gd",
                        "--", f"--src={work.as_posix()}", f"--root={q.RES_ROOT}", f"--units={(work / 'units.txt').as_posix()}",
                        f"--out-dir=res://{rel}/res"], capture_output=True, text=True, errors="replace")
    for ln in (r.stdout + r.stderr).splitlines():
        if "[quest_bake]" in ln or ("ERROR" in ln and "XR" not in ln):
            print("  " + ln)
    print(f"godot bake: exit {r.returncode} in {time.time() - t1:.0f}s", flush=True)
    res = list((work / "res").glob("*.res"))
    print(json.dumps({"stage": st, "res_files": len(res), "res_bytes": sum(f.stat().st_size for f in res)}))
    return r.returncode


if __name__ == "__main__":
    raise SystemExit(main())
