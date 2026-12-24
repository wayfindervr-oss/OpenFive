"""Ambient animals and hunting (animals round 10-27) from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\animals.py export [--out <dir>] [--no-models] [--force]
        -> gamedata/population/animals.json, peds/a_c_*/<k>, anims/creatures_*

``export`` writes the animal scenario types, their island-wide land points (grid-indexed), the popgroups' animal
groups, each animal model's movement / attack / behaviour data, the models' outfits and every clip the runtime plays
(see ``gta5/animals.py``). Models already exported (the dogs of the population export) are kept unless ``--force``.
The output is a population delta (pack it into questcity_population_delta.pck with the other population folders).
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("stage", choices=["export"])
    ap.add_argument("--out", default=None, help="gamedata/population (default) or another directory")
    ap.add_argument("--no-models", action="store_true", help="data only: no models or clips")
    ap.add_argument("--force", action="store_true", help="re-export animal models already there")
    a = ap.parse_args()
    from gta5.animals import export

    export(a.out, models=not a.no_models, force=a.force)
    return 0


if __name__ == "__main__":
    sys.exit(main())
