"""Exports the map's petrol pump placements for the optional Realism: Fuel mode (gta5/fuel_pumps.py).

    _tools\\py\\Scripts\\python.exe converter\\fuel_pumps.py [--out gamedata\\population]

Reads only the converter's map index cache (no archive access, no world-pack build).
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.fuel_pumps import export_pumps  # noqa: E402
from gta5.paths import cache_dir  # noqa: E402


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(Path(__file__).resolve().parents[1] / "gamedata" / "population"))
    a = ap.parse_args()
    st = export_pumps(Path(a.out), cache_dir())
    print(f"fuel pumps: {json.dumps(st)} -> {Path(a.out) / 'fuel_pumps.json'}")


if __name__ == "__main__":
    main()
