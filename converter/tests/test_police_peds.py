"""Police ped models from the dispatch vehicle sets (converter/police_peds.py), synthetic wanted.json."""

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from police_peds import models_from_wanted  # noqa: E402


def test_models_from_sets(tmp_path: Path) -> None:
    doc = {"dispatch": {"VehicleSets": {
        "POLICE_CAR": [{"ZoneType": "VEHICLE_RESPONSE_ARMY_BASE", "PedModels": {"Ped": "S_M_M_Marine_01"}},
                       {"ZoneType": "VEHICLE_RESPONSE_COUNTRYSIDE", "PedModels": {"Ped": "S_M_Y_Sheriff_01"}},
                       {"PedModels": {"Ped": "S_M_Y_Cop_01"}}],
        "SWAT_JEEP": [{"PedModels": {"Ped": ["S_M_Y_Swat_01", "S_M_Y_Cop_01"]}}]}}}
    p = tmp_path / "wanted.json"
    p.write_text(json.dumps(doc))
    assert models_from_wanted(p) == ["s_m_y_sheriff_01", "s_m_y_cop_01", "s_m_y_swat_01"]
