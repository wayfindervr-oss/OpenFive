"""The car body's ride, pitch and roll modes from our vehicle manifests (FORMATS.md "Vehicle weight round (11-07)").

Mirrors GtaVehicle's mapping (scripts/vehicles/vehicle_handling.gd, gta_vehicle.gd): spring k = fSuspensionForce x m g
per wheel (x 2 fSuspensionBiasFront front, x 2 (1 - bias) rear), damper c = damp x DAMP_K x m / n (same bias), anti-roll
bar fAntiRollBarForce x m g x 2 bias per metre of travel difference, inertia = the hull box x vecInertiaMultiplier,
centre of mass = the fragment cg (or the hull box centre) + vecCentreOfMassOffset. Prints each mode's frequency and
damping ratio (linear, small motions) and the static sag. Read-only.

    _tools\\py\\Scripts\\python.exe converter\\vehicle_modes.py tailgater buffalo2 infernus
"""

from __future__ import annotations

import argparse
import json
import math
from dataclasses import dataclass
from pathlib import Path

G = 9.81
DAMP_K = 5.0


@dataclass
class Modes:
    name: str
    mass: float
    h_cg: float
    wheelbase: float
    track: float
    heave_hz: float
    heave_zeta: float
    pitch_hz: float
    pitch_zeta: float
    roll_hz: float
    roll_zeta: float
    sag_cm: float


def modes(name: str, d: dict, damp_k: float = DAMP_K) -> Modes:
    h = d["handling"]["values"]
    m = float(h["fMass"])
    wheels = d["wheels"]
    hull = d.get("hull", [])
    lo = [min(p[i] for p in hull) for i in range(3)]
    hi = [max(p[i] for p in hull) for i in range(3)]
    size = [hi[i] - lo[i] for i in range(3)]
    im = h.get("vecInertiaMultiplier", [1, 1, 1])
    i_pitch = m / 12 * (size[1] ** 2 + size[2] ** 2) * float(im[0])
    i_roll = m / 12 * (size[0] ** 2 + size[1] ** 2) * float(im[1])
    cg = d.get("cg") or [0.0, (lo[1] + hi[1]) / 2, (lo[2] + hi[2]) / 2]
    off = h.get("vecCentreOfMassOffset", [0, 0, 0])
    com_y = float(cg[1]) + float(off[2])
    com_z = float(cg[2]) - float(off[1])
    ground = min(float(w["pos"][1]) - float(w.get("radius", 0.35)) for w in wheels)
    fr = [w for w in wheels if w.get("front")]
    rr = [w for w in wheels if not w.get("front")]
    n = len(wheels)
    sf = float(h["fSuspensionForce"])
    bias = float(h.get("fSuspensionBiasFront", 0.5))
    kf, kr = sf * m * G * bias * 2, sf * m * G * (1 - bias) * 2
    cmean = (float(h["fSuspensionCompDamp"]) + float(h["fSuspensionReboundDamp"])) / 2
    cf, cr = cmean * damp_k * m / n * bias * 2, cmean * damp_k * m / n * (1 - bias) * 2
    zf = sum(float(w["pos"][2]) for w in fr) / len(fr)
    zr = sum(float(w["pos"][2]) for w in rr) / len(rr)
    track = 2 * abs(float(fr[0]["pos"][0]))
    k_heave = len(fr) * kf + len(rr) * kr
    c_heave = len(fr) * cf + len(rr) * cr
    a, b = abs(zf - com_z), abs(zr - com_z)
    k_pitch = len(fr) * kf * a * a + len(rr) * kr * b * b
    c_pitch = len(fr) * cf * a * a + len(rr) * cr * b * b
    t = track / 2
    arb = float(h.get("fAntiRollBarForce", 0.0))
    # a roll angle phi gives a travel difference 2 t phi across an axle; the bar's force arb m g x 2 bias x that acts
    # on both wheels (+ and -) at +-t: a moment 2 t x F per axle; both axles' bias shares sum to 2
    k_arb = arb * m * G * 2.0 * 2 * t * t * 2
    k_roll = k_heave * t * t + k_arb
    c_roll = c_heave * t * t

    def f(k: float, i: float) -> float:
        return math.sqrt(k / i) / (2 * math.pi)

    def z(c: float, k: float, i: float) -> float:
        return c / (2 * math.sqrt(k * i))

    return Modes(name, m, com_y - ground, abs(zf - zr), track, f(k_heave, m), z(c_heave, k_heave, m),
                 f(k_pitch, i_pitch), z(c_pitch, k_pitch, i_pitch), f(k_roll, i_roll), z(c_roll, k_roll, i_roll),
                 100.0 / (sf * n))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("models", nargs="+")
    ap.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1] / "gamedata" / "vehicles")
    ap.add_argument("--damp-k", type=float, default=DAMP_K)
    a = ap.parse_args()
    for name in a.models:
        d = json.loads((a.root / name / "vehicle.json").read_text())
        h = d["handling"]["values"]
        r = modes(name, d, a.damp_k)
        print(f"{name}: m {r.mass:.0f} kg, h_cg {r.h_cg:.2f} m, L {r.wheelbase:.2f} m, track {r.track:.2f} m; "
              f"susp {h['fSuspensionForce']} comp {h['fSuspensionCompDamp']} reb {h['fSuspensionReboundDamp']} "
              f"arb {h.get('fAntiRollBarForce')} inertia {h.get('vecInertiaMultiplier')}")
        print(f"  heave {r.heave_hz:.2f} Hz zeta {r.heave_zeta:.2f} | pitch {r.pitch_hz:.2f} Hz zeta {r.pitch_zeta:.2f} | "
              f"roll {r.roll_hz:.2f} Hz zeta {r.roll_zeta:.2f} | static sag {r.sag_cm:.1f} cm")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
