"""Ammu-Nation (roadmap step 6, combat d3): the story-mode prices and the stores, from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\weapon_shop.py
        -> gamedata/weapons/shop.json, gamedata/weapons/tex/<txd>/<texture>.png (the menu's sprites)

Prices: the game's gun shop script (``gunclub_shop.ysc``, story scripts) keeps them as constants in two
functions, read from its disassembly (gta5/ysc_ops.disassemble):

* weapon prices: a function of (weapon hash, &price, &ammo price, ...) that tests NETWORK_IS_GAME_IN_PROGRESS
  first (the guard native, named by the script tools' native table) and, when it is false (story mode),
  switches on the weapon hash; each case stores two constants: the weapon's price and its ammo's.
  The online branch reads the tunables global instead (not used).
* component prices: a function of (weapon hash, component hash) with the same guard; story branch: a switch on
  the weapon, then on the component, each case storing the price in a local.

The functions are found by these shapes (the guard, a switch whose cases are weapon hashes, the store pattern
of the case bodies), not by address. Values are the script's own; what the second weapon value buys (a clip's
rounds) is INFERRED (FORMATS.md).

Stores: the map's Ammu-Nation interiors (v_gun, v_gun2 in gamedata/quest_interiors/interiors.json): Godot
position, transform and box.

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
GUARD = "76CD105BCAC6EB9F"   # NETWORK::NETWORK_IS_GAME_IN_PROGRESS (the script tools' native table)
SCRIPT = "gunclub_shop"
TEXTURES = ["shopui_title_gunclub", "commonmenu"]

_LINE = re.compile(r"^([0-9A-F]{6})\s+(\S+)\s*(.*)$")
_CONST = re.compile(r"^PUSH_CONST_(?:S16|U24|U8|U32) (-?\d+)$|^PUSH_CONST_(\d)$|^PUSH_CONST_M1$")


def _const(ins: str) -> int | None:
    m = _CONST.match(ins)
    if not m:
        return None
    if ins == "PUSH_CONST_M1":
        return -1
    return int(m.group(1) if m.group(1) is not None else m.group(2))


class Dis:
    """Disassembly lines indexed by address."""

    def __init__(self, lines: list[str]) -> None:
        self.ins: list[tuple[str, str, str]] = []
        self.at: dict[str, int] = {}
        self.func_start: list[int] = []
        for ln in lines:
            if ln.startswith("func_"):
                self.func_start.append(len(self.ins))
                continue
            m = _LINE.match(ln.strip())
            if m:
                self.at[m.group(1)] = len(self.ins)
                self.ins.append((m.group(1), m.group(2), m.group(3)))

    def text(self, i: int) -> str:
        a, op, rest = self.ins[i]
        return f"{op} {rest}".strip()

    def cases(self, i: int) -> list[tuple[int, int]]:
        return [(int(v), self.at[a]) for v, a in re.findall(r"(\d+):@([0-9A-F]{6})", self.ins[i][2]) if a in self.at]


def _story_switch(d: Dis, fstart: int, fend: int, weapon_hashes: set[int]) -> int | None:
    """The switch on the weapon hash right after the story-mode guard (NATIVE guard, INOT, JZ) of a function."""
    for i in range(fstart, min(fend, fstart + 40)):
        if d.ins[i][1] == "NATIVE" and GUARD in d.ins[i][2] and d.ins[i + 1][1] == "INOT" and d.ins[i + 2][1] == "JZ":
            for j in range(i + 3, min(fend, i + 12)):
                if d.ins[j][1] == "SWITCH":
                    cs = d.cases(j)
                    if sum(1 for v, _ in cs if v in weapon_hashes) >= 5:
                        return j
            return None
    return None


def weapon_prices(d: Dis, weapon_hashes: set[int]) -> dict[int, tuple[int, int]]:
    """{weapon hash: (price, ammo price)} from the function whose story cases store two constants through
    its first two pointer arguments."""
    starts = d.func_start + [len(d.ins)]
    for fi in range(len(starts) - 1):
        sw = _story_switch(d, starts[fi], starts[fi + 1], weapon_hashes)
        if sw is None:
            continue
        out: dict[int, tuple[int, int]] = {}
        for v, j in d.cases(sw):
            t = [d.text(k) for k in range(j, min(j + 6, len(d.ins)))]
            a, b = _const(t[0]), _const(t[3]) if len(t) > 3 else None
            if a is not None and b is not None and t[1] == "LOCAL_U8_LOAD 1" and t[2] == "STORE" and t[4] == "LOCAL_U8_LOAD 2":
                out[v] = (a, b)
        if len(out) >= 10:
            return out
    return {}


def component_prices(d: Dis, weapon_hashes: set[int]) -> dict[int, dict[int, int]]:
    """{weapon hash: {component hash: price}} from the function whose story cases switch on the component and
    store one constant into a local."""
    starts = d.func_start + [len(d.ins)]
    for fi in range(len(starts) - 1):
        sw = _story_switch(d, starts[fi], starts[fi + 1], weapon_hashes)
        if sw is None:
            continue
        out: dict[int, dict[int, int]] = {}
        for v, j in d.cases(sw):
            if d.text(j) != "LOCAL_U8_LOAD 1" or d.ins[j + 1][1] != "SWITCH":
                continue
            per = {}
            for c, k in d.cases(j + 1):
                p = _const(d.text(k))
                if p is not None and d.ins[k + 1][1].startswith("LOCAL_U8_STORE"):
                    per[c] = p
            if per:
                out[v] = per
        if len(out) >= 5:
            return out
    return {}


def component_multiplier(d: Dis, weapon_hashes: set[int]) -> float:
    """The story branch of the component price function first stores a float constant in a local (``PUSH_CONST_F
    2.5; LOCAL_U8_STORE 5``) and, after the switch, passes it with the price to a helper (``CALL``) when the
    price is above 0. The bar capture of the Pillbox Hill store (10-14) shows every component at 2.5 x the
    switch's constant, rounded half up (clip_02 155 -> $388, flashlight 189 -> $473, luxury 18,600 -> $46,500),
    and the ammo at its plain price ($19): read as the price multiplier (the helper itself is unread). 1.0 when
    the pattern is absent."""
    starts = d.func_start + [len(d.ins)]
    for fi in range(len(starts) - 1):
        sw = _story_switch(d, starts[fi], starts[fi + 1], weapon_hashes)
        if sw is None:
            continue
        if d.text(sw - 1) != "LOCAL_U8_LOAD 0":
            continue
        for k in range(max(starts[fi], sw - 6), sw):
            if d.ins[k][1] == "PUSH_CONST_F" and d.ins[k + 1][1] == "LOCAL_U8_STORE":
                # only in the component function (its cases switch again on the component)
                cs = d.cases(sw)
                if cs and d.text(cs[0][1]) == "LOCAL_U8_LOAD 1" and d.ins[cs[0][1] + 1][1] == "SWITCH":
                    return float(d.ins[k][2])
    return 1.0


def tint_tables(d: Dis, string_at) -> list[list[dict]]:
    """The tint rows of the shop's item function: switches whose every case adds one item through the same helper
    (``LOCAL_U8_LOAD 0; PUSH_CONST <label>; STRING; PUSH_CONST_5; STRING; <price>; <tint index>; PUSH_CONST_0;
    CALL``) with a WM_TINT* label. Each table: [{"label", "price", "tint"}] in the switch's case order (the menu's
    row order). The story branch has two such tables (before NETWORK_IS_GAME_IN_PROGRESS's online switch): $100 ..
    $2,000 and $5,000 .. $15,000, picked by a lookup of the weapon (func_00BBFC != -1: the dearer one); the online
    tables read the tunables instead (no constants, not matched)."""
    out = []
    for i, (_a, op, _r) in enumerate(d.ins):
        if op != "SWITCH":
            continue
        rows = []
        for _v, j in d.cases(i):
            t = [d.text(k) for k in range(j, min(j + 9, len(d.ins)))]
            if len(t) < 9 or t[0] != "LOCAL_U8_LOAD 0" or t[2] != "STRING" or t[4] != "STRING" or not t[8].startswith("CALL"):
                continue
            lab = _const(t[1])
            price, idx = _const(t[5]), _const(t[6])
            if lab is None or price is None or idx is None:
                continue
            name = string_at(lab)
            name = name.decode("ascii", "replace") if isinstance(name, (bytes, bytearray)) else str(name)
            if name.startswith("WM_TINT"):
                rows.append({"label": name, "price": price, "tint": idx})
        if len(rows) >= 8:
            out.append(rows)
    return out


def stores(interiors: dict) -> list[dict]:
    out = []
    for it in interiors.get("interiors", []):
        if it.get("name") in ("v_gun", "v_gun2"):
            out.append({"id": it["id"], "name": it["name"], "xf": it.get("xf"), "aabb": it.get("aabb"),
                        "centre": it.get("centre"), "gta_position": it.get("gta_position")})
    return out


def main() -> int:
    from gta5.gfx_export import export_textures
    from gta5.hashes import joaat
    from gta5.ysc_install import story_scripts
    from gta5.ysc_ops import disassemble

    doc_w = json.loads((OUT / "weapons.json").read_text())
    comps = list(doc_w.get("components", {}))
    names = {joaat(n): n for n in list(doc_w["weapons"]) + comps}
    # every weapon and component name the metas define (prices exist for weapons not exported yet)
    from weapons import dlclist, gather
    from weapons_listing import load_listing
    from gta5.assets import ArchiveCache
    ac = ArchiveCache()
    infos, _ammo, allcomps, _ = gather(ac, load_listing(), dlclist(ac))
    names.update({joaat(n): n for n in list(infos) + list(allcomps)})
    names[joaat("weapon_unarmed")] = "WEAPON_UNARMED"
    whashes = {joaat(n) for n in infos}
    prog = story_scripts()[SCRIPT].load()
    d = Dis(list(disassemble(prog)))
    wp = weapon_prices(d, whashes)
    cp = component_prices(d, whashes)
    doc = {
        "source": f"{SCRIPT}.ysc (story-mode branch: NETWORK_IS_GAME_IN_PROGRESS false)",
        "weapons": {names.get(h, str(h)): {"price": p, "ammo_price": a} for h, (p, a) in wp.items()},
        "components": {names.get(w, str(w)): {names.get(c, str(c)): p for c, p in per.items()} for w, per in cp.items()},
        "component_multiplier": component_multiplier(d, whashes),
        # the story tint tables (the cheaper one is the base weapons': INFERRED, see tint_tables)
        "tints": sorted(tint_tables(d, prog.string_at), key=lambda rows: sum(r["price"] for r in rows)),
        "stores": stores(json.loads((REPO_ROOT / "gamedata" / "quest_interiors" / "interiors.json").read_text())),
    }
    for txd in TEXTURES:
        export_textures(txd, OUT, ac)
    (OUT / "shop.json").write_text(json.dumps(doc, indent=1))
    print(f"shop: {len(doc['weapons'])} weapon prices, {sum(len(v) for v in doc['components'].values())} component prices, "
          f"{len(doc['tints'])} tint tables {[[(r['label'], r['price']) for r in t] for t in doc['tints']]}, "
          f"{len(doc['stores'])} stores -> {OUT / 'shop.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
