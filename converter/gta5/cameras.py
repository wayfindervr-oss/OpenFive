"""The scope cameras of cameras.ymt (update.rpf x64/data/metadata/cameras.ymt, PSO; combat round 5).

A weapon scope component (weaponcomponents.meta CWeaponComponentScopeInfo) names its aim camera by CameraHash
(the sniper rifle's large scope: SNIPER_LOW_ZOOM_AIM_CAMERA, the max scope: SNIPER_AIM_CAMERA). The camera item
(type 0x30F82CB7) carries BaseFov and a hash naming a second item (type 0x9A3D77A8, its zoom helper) whose Zoom
structure holds MinFov / MaxFov. The PSO's field names are hashed; BaseFov, Zoom, MinFov, MaxFov and Name are
the names whose joaat matches (the other fields stay unnamed). Read in 1.0.3889.0: SNIPER_LOW_ZOOM 45 -> 7.5 deg,
SNIPER 45 -> 5 deg.

The camera -> helper link is found by value (any hash field of the camera naming an item with a Zoom), so the
unnamed field's name is not needed.
"""

from __future__ import annotations

from typing import Any

from . import meta as M
from .hashes import joaat, meta_hash

NAMES = ["Name", "BaseFov", "Zoom", "MinFov", "MaxFov"]
M.NAMES.update({meta_hash(n): n for n in NAMES})


def _plain(v: Any) -> Any:
    if isinstance(v, M.StructValue):
        return {k: _plain(x) for k, x in v.values.items()}
    return v


def items_by_name(p: M.Pso) -> dict[int, dict]:
    """Every structure of the file with a Name hash, as plain dicts keyed by that hash."""
    out: dict[int, dict] = {}
    for b in p.blocks:
        st = p.structs.get(b.name_hash)
        if st is None or not st.size:
            continue
        for i in range(len(b.data) // st.size):
            try:
                sv = p.decode(b.name_hash, b.data, i * st.size)
            except Exception:  # noqa: BLE001 (blocks of other layouts)
                continue
            n = sv.values.get("Name")
            if isinstance(n, int) and n:
                out.setdefault(n, _plain(sv))
    return out


def scope_fovs(by_name: dict[int, dict], camera: str) -> dict:
    """{"base_fov", "min_fov", "max_fov"} of an aim camera by name ({} when it is not there)."""
    cam = by_name.get(joaat(camera))
    if cam is None:
        return {}
    out: dict = {}
    if isinstance(cam.get("BaseFov"), float):
        out["base_fov"] = cam["BaseFov"]
    for k, v in cam.items():
        if k == "Name" or not isinstance(v, int) or isinstance(v, bool):
            continue
        z = by_name.get(v, {}).get("Zoom")
        if isinstance(z, dict) and "MinFov" in z and "MaxFov" in z:
            out["min_fov"] = float(z["MinFov"])
            out["max_fov"] = float(z["MaxFov"])
            break
    return out


def parse_scope_cameras(data: bytes, cameras: list[str]) -> dict[str, dict]:
    by_name = items_by_name(M.Pso(data))
    return {c: f for c in cameras if (f := scope_fovs(by_name, c))}
