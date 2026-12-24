"""dispatch.meta / crimeinformation.meta readers (converter/wanted_data.py), synthetic XML."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from wanted_data import parse_crimes, parse_dispatch  # noqa: E402

DISPATCH = """<?xml version="1.0"?><CDispatchData>
<ImmediateDetectionRange value="25.0"/><OnScreenImmediateDetectionRange value="45.0f"/>
<WantedLevelThresholds><WantedLevelClean value="0"/><WantedLevel1 value="50"/><WantedLevel2 value="180"/>
<WantedLevel3 value="550"/><WantedLevel4 value="1200"/><WantedLevel5 value="3800"/></WantedLevelThresholds>
<HiddenEvasionTimes><WantedLevelClean value="0"/><WantedLevel1 value="30000"/><WantedLevel2 value="37500"/>
<WantedLevel3 value="45000"/><WantedLevel4 value="56250"/><WantedLevel5 value="82500"/></HiddenEvasionTimes>
<VehicleSets><Vehicle><Name>POLICE_CAR</Name><ConditionalVehicleSets>
<Item><ZoneType>VEHICLE_RESPONSE_COUNTRYSIDE</ZoneType><VehicleModels><Vehicle>SHERIFF</Vehicle></VehicleModels></Item>
<Item><VehicleModels><Vehicle>police3</Vehicle></VehicleModels><PedModels><Ped>S_M_Y_Cop_01</Ped></PedModels></Item>
</ConditionalVehicleSets></Vehicle></VehicleSets>
<WantedResponses><WantedLevel1><DispatchServices><Item><DispatchType>DT_PoliceAutomobile</DispatchType>
<NumPedsToSpawn value="4"/><DispatchVehicleSets><Dispatch>POLICE_CAR</Dispatch></DispatchVehicleSets></Item>
</DispatchServices></WantedLevel1></WantedResponses>
</CDispatchData>"""

CRIMES = """<?xml version="1.0"?><CCrimeInformations><CrimeInformations>
<Item key="CRIME_KILL_COP" />
<Item key="CRIME_FIREARM_DISCHARGE"><WitnessInformation><MaxDistanceToHear value="50.0" />
<Flags>MustBeWitnessed</Flags><AdditionalFlagsForSP>MustNotifyLawEnforcement</AdditionalFlagsForSP></WitnessInformation></Item>
</CrimeInformations></CCrimeInformations>"""


def test_dispatch() -> None:
    d = parse_dispatch(DISPATCH)
    assert d["WantedLevelThresholds"] == [0, 50, 180, 550, 1200, 3800]
    assert d["HiddenEvasionTimes"][3] == 45000 and d["OnScreenImmediateDetectionRange"] == 45.0
    assert d["VehicleSets"]["POLICE_CAR"][1]["VehicleModels"]["Vehicle"] == "police3"
    assert d["WantedResponses"][1][0]["NumPedsToSpawn"] == 4 if isinstance(d["WantedResponses"][1], list) \
        else d["WantedResponses"][1]["Item"]["NumPedsToSpawn"] == 4


def test_crimes() -> None:
    c = parse_crimes(CRIMES)
    assert c["CRIME_KILL_COP"] == {} or c["CRIME_KILL_COP"] == ""
    wi = c["CRIME_FIREARM_DISCHARGE"]["WitnessInformation"]
    assert wi["MaxDistanceToHear"] == 50.0 and wi["AdditionalFlagsForSP"] == "MustNotifyLawEnforcement"
