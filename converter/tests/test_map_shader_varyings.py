"""The Quest shaders' varying budget (white hills round, 10-26; FORMATS "White hills: terrain over the Quest's
varying limit").

Godot's shader parser counts 15 varyings of its own plus one per user varying (mat3 / mat4: 3 / 4) against the
device's limit: 28 on the Quest 3 (APK f149494), 32 on the desktop GPU here. A shader over it fails to compile on the
headset only, and Godot then draws its surfaces with the default material: flat white, lit and shadowed (pack v14 +
env round 10-26: quest_terrain at 15 with fades / 14 without; the countryside's hills and verges white). The desktop
never sees it, so the budget is checked from the source: every variant the presets compile (distance fades on / off).
"""
from __future__ import annotations

import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SHADERS = ROOT / "scripts" / "world" / "shaders"
GODOT_OWN = 15
QUEST_LIMIT = 28
USER_MAX = QUEST_LIMIT - GODOT_OWN   # 13

# the shaders the Quest draws the map, grass, water and props with (test_map_shader_varyings.gd SHADERS)
QUEST_SHADERS = ("quest_opaque", "quest_cutout", "quest_blend", "quest_terrain", "quest_grass", "quest_water",
                 "quest_water_fountain", "quest_shadow_proxy", "quest_procplant_merged", "quest_procobj_merged",
                 "quest_fur_shells")

_VAR = re.compile(r"^\s*varying\s+(?:(?:flat|smooth)\s+)?(?:(?:lowp|mediump|highp)\s+)?(\w+)\s+(\w+)")
_SLOTS = {"mat2": 2, "mat3": 3, "mat4": 4}


def _source(path: Path) -> str:
    code = path.read_text(encoding="utf-8")
    code = re.sub(r"/\*.*?\*/", "", code, flags=re.S)
    out = []
    for line in code.splitlines():
        line = line.split("//", 1)[0]
        m = re.match(r'\s*#include\s+"res://(.+)"', line)
        if m:
            out.append(_source(ROOT / m.group(1)))
        else:
            out.append(line)
    return "\n".join(out)


def count_varyings(code: str, defines: set[str]) -> int:
    """User varying slots of a shader with these preprocessor defines (#define lines in the code count too)."""
    defs = set(defines)
    stack: list[bool] = []
    n = 0
    for line in code.splitlines():
        s = line.strip()
        if s.startswith("#define "):
            if all(stack):
                defs.add(s.split()[1])
            continue
        if s.startswith("#ifdef ") or s.startswith("#ifndef "):
            on = s.split()[1] in defs
            stack.append(on if s.startswith("#ifdef ") else not on)
            continue
        if s.startswith("#else"):
            stack[-1] = not stack[-1]
            continue
        if s.startswith("#endif"):
            stack.pop()
            continue
        if not all(stack):
            continue
        m = _VAR.match(line)
        if m:
            n += _SLOTS.get(m.group(1), 1)
    return n


def _variants(code: str) -> dict[str, str]:
    out = {"fades on": code}
    if "#define GTA_FADES_ON\n" in code:
        out["fades off"] = code.replace("#define GTA_FADES_ON\n", "")   # quest_world._apply_fades (fast / low)
    return out


def test_counter_on_synthetic_code():
    code = "\n".join([
        "shader_type spatial;",
        "#define A",
        "varying float a;",
        "varying flat vec3 b;",
        "#ifdef A",
        "varying mat3 c;",
        "#else",
        "varying float d;",
        "#endif",
        "#ifdef B",
        "varying float e;",
        "#endif",
    ])
    assert count_varyings(code, set()) == 5
    assert count_varyings(code.replace("#define A\n", ""), set()) == 3


@pytest.mark.parametrize("name", QUEST_SHADERS)
def test_quest_shader_varyings_fit_the_quest(name: str):
    path = SHADERS / f"{name}.gdshader"
    if not path.is_file():
        pytest.skip(f"{name} not present")
    for label, code in _variants(_source(path)).items():
        n = count_varyings(code, set())
        assert n <= USER_MAX, f"{name} ({label}): {n} user varyings + {GODOT_OWN} > the Quest's {QUEST_LIMIT}"
