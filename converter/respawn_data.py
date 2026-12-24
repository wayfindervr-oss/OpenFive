"""The death and arrest flow's data (combat round 2, checkpoint 3) from the player's story scripts.

    _tools\\py\\Scripts\\python.exe converter\\respawn_data.py
        -> gamedata/weapons/respawn.json

Read from ``respawn_controller.ysc`` (the story script that runs WASTED / BUSTED), through the script tools'
disassembler (gta5/ysc_ops.sweep) and the program's string table:

* the respawn sites: each ``RESPAWN@HOSPITAL@<site>`` / ``RESPAWN@POLICE@<site>`` block stores, into one static
  structure, the anim dictionary, the site name (+0x1), its camera name (+0x2), a vector at +0x5 (the scene origin)
  and one at +0x8 (its rotation, degrees). The blocks are found by their STRING / STORE shape, not by address.
* each site's exit: the end of its RESPAWN@<kind>@<site> exit clip's mover through the scene (combat round 7: the
  player stood at the scene origin, inside the hospital's door area, where the game's clip starts; the clip walks out
  of the doors and down the steps): ``exit`` [x, y, feet z, heading] (site_exits / exit_point).
* the flow's names, checked present in the script: the shard movie MP_BIG_MESSAGE_FREEMODE and its method
  SHOW_SHARD_WASTED_MP_MESSAGE, the text labels RESPAWN_W / RESPAWN_B, the sound sets WastedSounds /
  BustedSounds (ScreenFlash, Bed, TextHit), the anim postfx DeathFail<Michael|Franklin|Trevor>In / DeathFailOut,
  the audio scenes DEATH_SCENE / BUSTED_SCENE.
* the timings (constants of the flow's state machine, read at the stated offsets of the 1.0.3889.0 script and
  checked by shape): the out postfx and time scale 0.2 after TIMERA > 2000 x 0.2 ms; the shard (and TextHit) once
  the movie is loaded; the screen fade out (DO_SCREEN_FADE_OUT 2500 ms: native name INFERRED from its argument)
  after TIMERB > 4000 x 0.075 ms.

* the anim postfx (``postfx``): the flow's effects from the player's animpostfx.ymt (update.rpf) with the timecycle
  modifiers they name, their values from gamedata/env/environment.json (postfx_stage).

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import json
import math
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
SCRIPT = "respawn_controller"
SITE = re.compile(r"^RESPAWN@(HOSPITAL|POLICE)@([A-Z_]+)$")
NAMES = ["MP_BIG_MESSAGE_FREEMODE", "SHOW_SHARD_WASTED_MP_MESSAGE", "RESPAWN_W", "RESPAWN_B", "WastedSounds",
         "BustedSounds", "ScreenFlash", "Bed", "TextHit", "DeathFailMichaelIn", "DeathFailFranklinIn",
         "DeathFailTrevorIn", "DeathFailOut", "DEATH_SCENE", "BUSTED_SCENE", "OFFMISSION_WASTED",
         "RespawnMichael", "RespawnFranklin", "RespawnTrevor", "RESPAWN_SOUNDSET", "Hit", "Whoosh"]


def listing(prog) -> list[tuple[str, list, str]]:
    """[(op name, args, string)] where string is the STRING op's text (the preceding constant's entry)."""
    from gta5.ysc_ops import sweep
    out: list[tuple[str, list, str]] = []
    last: int | None = None
    for ins in sweep(prog.code):
        s = ""
        if ins.name == "STRING" and last is not None:
            try:
                s = prog.string_at(last).decode("latin-1")
            except Exception:  # noqa: BLE001
                s = ""
        out.append((ins.name, list(ins.args), s))
        if ins.name.startswith("PUSH_CONST_") and ins.args and isinstance(ins.args[0], int):
            last = int(ins.args[0])
        elif ins.name.startswith("PUSH_CONST_") and ins.name[-1].isdigit():
            last = int(ins.name[-1])
        else:
            last = None
    return out


def _floats(ops: list, i: int) -> tuple[list[float], int]:
    """Three float pushes starting at ops[i] (PUSH_CONST_F x / PUSH_CONST_F0..7), the index after them."""
    vals: list[float] = []
    while i < len(ops) and len(vals) < 3:
        n, a, _ = ops[i]
        if n == "PUSH_CONST_F" and a:
            vals.append(float(a[0]))
        elif re.fullmatch(r"PUSH_CONST_F[0-7]", n):
            vals.append(float(n[-1]))
        else:
            break
        i += 1
    return vals, i


def sites(ops: list) -> list[dict]:
    out = []
    for i, (n, _a, s) in enumerate(ops):
        m = SITE.match(s) if n == "STRING" else None
        if not m:
            continue
        rec = {"kind": m.group(1).lower(), "dict": s}
        j = i + 1
        strings = []
        while j < len(ops) and len(strings) < 2 and j < i + 12:
            if ops[j][0] == "STRING":
                strings.append(ops[j][2])
            j += 1
        if len(strings) == 2:
            rec["name"], rec["cam"] = strings
        vecs = []
        while j < len(ops) and len(vecs) < 2 and j < i + 40:
            v, k = _floats(ops, j)
            if len(v) == 3:
                vecs.append(v)
                j = k
            else:
                j += 1
        if len(vecs) == 2:
            rec["pos"], rec["rot"] = vecs
            out.append(rec)
    return out


def exit_point(pos: list[float], rot: list[float], mover_end: list[float], root_height: float = 1.0) -> list[float]:
    """Where a site's exit clip leaves the player (GTA axes): the scene (origin ``pos``, heading ``rot[2]`` degrees about
    +Z) times the clip's last mover (x, y, z, yaw), the feet ``root_height`` below the mover's root. [x, y, z, heading]."""
    h = math.radians(float(rot[2]))
    x, y, z, yaw = (float(v) for v in mover_end[:4])
    c, s = math.cos(h), math.sin(h)
    wx = float(pos[0]) + x * c - y * s
    wy = float(pos[1]) + x * s + y * c
    wz = float(pos[2]) + z - root_height
    hd = (float(rot[2]) + yaw + 180.0) % 360.0 - 180.0
    return [round(wx, 3), round(wy, 3), round(wz, 3), round(hd, 2)]


def site_exits(site_list: list[dict]) -> dict[str, str]:
    """Each site's exit clip (its RESPAWN@<kind>@<site> dictionary's clip named like the site, the one with a mover;
    the _cam clip is the camera): the end of its mover -> ``exit`` (see exit_point), ``exit_clip``, ``exit_len`` (s).
    The game plays it from the scene origin, walking the player out of the hospital doors / down the station steps;
    the VR port does not play the third-person clip (VR-forced) and stands the player where it ends."""
    import export_chars as ec  # type: ignore
    from gta5.assets import ArchiveCache
    from gta5.missionclips import clip_to_tres
    from gta5.ycd import parse_ycd

    ac = ArchiveCache()
    listing = ec.load_listing()
    dl = ec.dlclist(ac)
    notes: dict[str, str] = {}
    for st in site_list:
        loc = ec.find_ycd(listing, st["dict"].lower(), dl)
        if not loc:
            notes[st["dict"]] = "not in the install"
            continue
        cd = parse_ycd(ac.read(loc))
        best = None
        for clip in cd.clips.values():
            name = (clip.short_name or "").lower()
            if name.endswith("_cam"):
                continue
            _text, info = clip_to_tres(clip, {})
            if "mover_end" not in info:
                continue
            if best is None or name == st.get("name", "").lower():
                best = (name, info)
        if best is None:
            notes[st["dict"]] = "no clip with a mover"
            continue
        st["exit"] = exit_point(st["pos"], st["rot"], best[1]["mover_end"])
        st["exit_clip"] = best[0]
        st["exit_len"] = round(float(best[1]["length"]), 3)
        notes[st["dict"]] = f"{best[0]} {best[1]['length']:.2f} s -> {st['exit']}"
    return notes


ANIMPOSTFX = ("update/update.rpf", "x64/data/effects/animpostfx.ymt")
## the anim postfx the flow plays (respawn_controller.ysc strings): the death / arrest In per character, the Out, and
## the respawn's per character (played as the respawn scene starts)
POSTFX = ["DeathFailMichaelIn", "DeathFailFranklinIn", "DeathFailTrevorIn", "DeathFailOut",
          "RespawnMichael", "RespawnFranklin", "RespawnTrevor"]
## animpostfx.ymt (PSO) field name hashes. The names are not in the file; the roles are read by shape (INFERRED):
## the effect list, an effect's name and its layer list, and per layer the timecycle modifier (joaat of its lower-case
## name), the envelope mode, start delay, in / hold / out durations (ms) and the loop mode.
F_LIST, F_NAME, F_STACK, F_LAYERS = 0xC3B03152, 0xACEC22BE, 0x6D0BE3D3, 0xEF888D7E
F_BLEND, F_BLEND_A, F_BLEND_B, F_BLEND_OFF = 0xEC833E97, 0xEE180A59, 0xE02C6E82, 0x1199E54A
L_MOD, L_MODE, L_DELAY, L_IN, L_HOLD, L_OUT, L_LOOP = (0xB0D7E6E9, 0x7026E415, 0x399D3369, 0x926E0B15, 0x8D227152,
                                                       0xD6252CEA, 0xBAE96805)


def postfx_layers(effects: list[dict], names: list[str], mod_names: dict[int, str]) -> dict[str, dict]:
    """The named effects of a decoded animpostfx list (dicts keyed by the field hashes above) ->
    {name: {"layers": [{mod, mode, delay, in, hold, out, loop}], "blend": [mod a, mod b] or absent}}.
    Empty layers (modifier 0) are dropped; an unknown modifier hash is kept as "0x%08x"."""
    from gta5.hashes import joaat
    want = {joaat(n.lower()): n for n in names}

    def mod(h: int) -> str:
        return mod_names.get(h, f"0x{h:08x}")

    out: dict[str, dict] = {}
    for e in effects:
        n = want.get(int(e.get(F_NAME, 0)))
        if n is None:
            continue
        st = e.get(F_STACK, {})
        rec: dict = {"layers": []}
        for ly in st.get(F_LAYERS, []):
            if not int(ly.get(L_MOD, 0)):
                continue
            rec["layers"].append({"mod": mod(int(ly[L_MOD])), "mode": int(ly.get(L_MODE, 0)),
                                  "delay": int(ly.get(L_DELAY, 0)), "in": int(ly.get(L_IN, 0)),
                                  "hold": int(ly.get(L_HOLD, 0)), "out": int(ly.get(L_OUT, 0)),
                                  "loop": int(ly.get(L_LOOP, 0))})
        bl = st.get(F_BLEND, {})
        if bl and not bl.get(F_BLEND_OFF, True) and int(bl.get(F_BLEND_A, 0)):
            rec["blend"] = [mod(int(bl[F_BLEND_A])), mod(int(bl.get(F_BLEND_B, 0)))]
        out[n] = rec
    return out


def postfx_stage(log=print) -> dict:
    """The flow's anim postfx from the player's animpostfx.ymt, with the timecycle modifiers they name (values from
    gamedata/env/environment.json's tc_modifiers: run converter/environment.py first)."""
    from gta5.assets import ArchiveCache
    from gta5.hashes import joaat
    from gta5.meta import ArrayRef, Pso, StructValue

    env_path = REPO_ROOT / "gamedata" / "env" / "environment.json"
    mods = json.loads(env_path.read_text(encoding="utf-8")).get("tc_modifiers", {}) if env_path.is_file() else {}
    pso = Pso(ArchiveCache().read(ANIMPOSTFX))

    def conv(v):
        if isinstance(v, StructValue):
            return {_key(k): conv(x) for k, x in v.values.items()}
        if isinstance(v, ArrayRef):
            return [conv(x) for x in pso.array(v)]
        if isinstance(v, list):
            return [conv(x) for x in v]
        return v

    def _key(k) -> int:
        if isinstance(k, int):
            return k
        return int(k, 16) if str(k).lower().startswith("0x") else joaat(str(k))

    root = conv(pso.root())
    fx = postfx_layers(root.get(F_LIST, []), POSTFX, {joaat(k.lower()): k for k in mods})
    used = sorted({ly["mod"] for e in fx.values() for ly in e["layers"]} | {m for e in fx.values() for m in e.get("blend", [])})
    missing = [n for n in POSTFX if n not in fx]
    if missing or not mods:
        log(f"  postfx: missing effects {missing}, {len(mods)} modifiers")
    return {"effects": fx, "modifiers": {m: mods[m] for m in used if m in mods}}


def main() -> int:
    from gta5.ysc_install import story_scripts
    prog = story_scripts()[SCRIPT].load()
    ops = listing(prog)
    strings = {s for n, _a, s in ops if n == "STRING"}
    missing = [x for x in NAMES if x not in strings]
    site_list = sites(ops)
    for k, v in site_exits(site_list).items():
        print(f"  {k}: {v}")
    doc = {
        "source": f"{SCRIPT}.ysc",
        "sites": site_list,
        "names": {x: x for x in NAMES if x in strings},
        "flow": {"out_after_ms": 2000 * 0.2, "time_scale": 0.2, "fade_after_ms": 4000 * 0.075, "fade_ms": 2500,
                 "postfx_in": "DeathFail{char}In", "postfx_out": "DeathFailOut",
                 "wasted": {"label": "RESPAWN_W", "sounds": "WastedSounds", "scene": "DEATH_SCENE"},
                 "busted": {"label": "RESPAWN_B", "sounds": "BustedSounds", "scene": "BUSTED_SCENE"},
                 "movie": "MP_BIG_MESSAGE_FREEMODE", "method": "SHOW_SHARD_WASTED_MP_MESSAGE",
                 "respawn_postfx": "Respawn{char}", "respawn_sounds": "RESPAWN_SOUNDSET"},
        "postfx": postfx_stage(),
    }
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "respawn.json").write_text(json.dumps(doc, indent=1))
    print(f"respawn: {len(doc['sites'])} sites ({sorted({s['kind'] + ':' + s.get('name', '?') for s in doc['sites']})}), "
          f"missing names {missing} -> {OUT / 'respawn.json'}")
    return 0 if not missing else 1


if __name__ == "__main__":
    raise SystemExit(main())
