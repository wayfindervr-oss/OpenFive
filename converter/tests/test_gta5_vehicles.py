"""Vehicle metadata parsers (gta5.vehmeta) on synthetic data, plus a survey
check against the install (skipped when it is not present)."""

from __future__ import annotations

import struct

import pytest

from gta5 import vehmeta
from gta5.hashes import meta_hash
from gta5.vehmeta import (Handling, VehicleDatabase, VehMetaError, kind_of, pack_data_files, parse_file,
                          xml_tree)
from synth import PsoBuilder

VEHICLES_XML = b"""<?xml version="1.0" encoding="UTF-8"?>
<CVehicleModelInfo__InitDataList>
  <residentTxd>vehshare</residentTxd>
  <InitDatas>
    <Item>
      <modelName>Testcar</modelName>
      <txdName>testcar</txdName>
      <handlingId>TESTCAR</handlingId>
      <gameName>TESTCAR</gameName>
      <vehicleMakeName>OBEY</vehicleMakeName>
      <expressionDictName>null</expressionDictName>
      <layout>LAYOUT_STANDARD</layout>
      <PovCameraOffset x="0.000000" y="-0.175000" z="0.662500" />
      <wheelScale value="0.282600" />
      <wheelScaleRear value="0.300000" />
      <steerWheelMult value="0.700000" />
      <lodDistances content="float_array">
        15.000000
        30.000000
        60.000000
        120.000000
        500.000000
        500.000000
      </lodDistances>
      <flags>FLAG_RICH_CAR FLAG_AVERAGE_CAR</flags>
      <type>VEHICLE_TYPE_CAR</type>
      <vehicleClass>VC_SEDAN</vehicleClass>
      <pOverrideRagdollThreshold type="NULL" />
      <maxSteeringWheelAngle value="109.0" />
      <cinematicPartCamera>
        <Item>WHEEL_FRONT_RIGHT_CAMERA</Item>
      </cinematicPartCamera>
      <FirstPersonDriveByIKOffset x="0.000000" y="0.-020000" z="-0.040000" />
    </Item>
    <Item>
      <modelName>testbike</modelName>
      <handlingId>TESTBIKE</handlingId>
      <lodDistances content="float_array">10 20 40 80</lodDistances>
      <type>VEHICLE_TYPE_BIKE</type>
      <vehicleClass>VC_COMPACTS</vehicleClass>
    </Item>
  </InitDatas>
  <txdRelationships>
    <Item>
      <parent>vehshare</parent>
      <child>testcar</child>
    </Item>
  </txdRelationships>
</CVehicleModelInfo__InitDataList>
"""

HANDLING_XML = b"""<?xml version="1.0" encoding="UTF-8"?>
<CHandlingDataMgr>
  <HandlingData>
    <Item type="CHandlingData">
      <handlingName>TESTCAR</handlingName>
      <fMass value="1400.000000" />
      <fInitialDragCoeff value="8.000000" />
      <vecCentreOfMassOffset x="0.000000" y="0.200000" z="0.000000" />
      <nInitialDriveGears value="5" />
      <strModelFlags>440010</strModelFlags>
      <strHandlingFlags>0</strHandlingFlags>
      <AIHandling>SPORTS_CAR</AIHandling>
      <SubHandlingData>
        <Item type="CCarHandlingData">
          <fBackEndPopUpCarImpulseMult value="0.100000" />
        </Item>
        <Item type="NULL" />
        <Item type="NULL" />
      </SubHandlingData>
    </Item>
    <Item type="CHandlingData">
      <handlingName>testbike</handlingName>
      <fMass value="230.0" />
      <SubHandlingData>
        <Item type="CBikeHandlingData">
          <fMaxBankAngle value="38.000000" />
        </Item>
      </SubHandlingData>
    </Item>
  </HandlingData>
</CHandlingDataMgr>
"""

VARIATIONS_XML = b"""<?xml version="1.0" encoding="UTF-8"?>
<CVehicleModelInfoVariation>
  <variationData>
    <Item>
      <modelName>testcar</modelName>
      <colors>
        <Item>
          <indices content="char_array">
            0
            0
            10
            156
            0
            0
          </indices>
          <liveries>
            <Item value="false" />
            <Item value="true" />
          </liveries>
        </Item>
      </colors>
      <kits>
        <Item>0_default_modkit</Item>
      </kits>
      <lightSettings value="1" />
      <sirenSettings value="0" />
    </Item>
  </variationData>
</CVehicleModelInfoVariation>
"""

CARCOLS_XML = b"""<?xml version="1.0" encoding="UTF-8"?>
<CVehicleModelInfoVarGlobal>
  <Kits>
    <Item>
      <kitName>150_test_modkit</kitName>
      <id value="150" />
      <kitType>MKT_SPECIAL</kitType>
    </Item>
  </Kits>
  <Lights>
    <Item>
      <id value="7" />
      <name>test_lights</name>
    </Item>
  </Lights>
</CVehicleModelInfoVarGlobal>
"""


def test_xml_tree_basics() -> None:
    root, t = xml_tree(VEHICLES_XML)
    assert root == "CVehicleModelInfo__InitDataList"
    car = t["InitDatas"][0]
    assert car["wheelScale"] == pytest.approx(0.2826)
    assert car["PovCameraOffset"] == pytest.approx((0.0, -0.175, 0.6625))
    assert car["lodDistances"] == [15.0, 30.0, 60.0, 120.0, 500.0, 500.0]
    assert car["pOverrideRagdollThreshold"] is None
    assert car["cinematicPartCamera"] == ["WHEEL_FRONT_RIGHT_CAMERA"]
    # C atof semantics for malformed numbers in the data
    assert car["FirstPersonDriveByIKOffset"] == pytest.approx((0.0, 0.0, -0.04))


def test_vehicles_meta() -> None:
    pf = parse_file(VEHICLES_XML, "vehicles", "synthetic")
    assert [v.name for v in pf.vehicles] == ["testcar", "testbike"]
    v = pf.vehicles[0]
    assert v.handling_id == "TESTCAR" and v.vehicle_class == "VC_SEDAN" and v.type == "VEHICLE_TYPE_CAR"
    assert v.flags == ["FLAG_RICH_CAR", "FLAG_AVERAGE_CAR"]
    assert v.wheel_scale == pytest.approx(0.2826) and v.wheel_scale_rear == pytest.approx(0.3)
    assert v.max_steering_wheel_angle == 109.0 and v.steer_wheel_mult == pytest.approx(0.7)
    assert pf.vehicles[1].wheel_scale_rear == 0.0
    assert pf.txd_relationships == [("vehshare", "testcar")]


def test_handling_meta() -> None:
    pf = parse_file(HANDLING_XML, "handling")
    h = pf.handling[0]
    assert h.name == "TESTCAR" and h.f("fMass") == 1400.0
    assert h.vec("vecCentreOfMassOffset") == pytest.approx((0.0, 0.2, 0.0))
    assert h.values["nInitialDriveGears"] == 5
    assert h.flags("strModelFlags") == 0x440010
    assert [t for t, _ in h.sub] == ["CCarHandlingData"]  # NULL slots dropped
    assert pf.handling[1].name == "TESTBIKE"  # names are upper-cased like the game's hash lookups
    assert pf.handling[1].sub_of("CBikeHandlingData")["fMaxBankAngle"] == 38.0


def test_carvariations_and_carcols_xml() -> None:
    pf = parse_file(VARIATIONS_XML, "carvariations")
    var = pf.variations[0]
    assert var.model == "testcar" and var.colours == [[0, 0, 10, 156, 0, 0]]
    assert var.liveries == [[False, True]] and var.kits == ["0_default_modkit"] and var.light_settings == 1
    cc = parse_file(CARCOLS_XML, "carcols")
    assert cc.kits[0]["id"] == 150 and cc.lights[0]["name"] == "test_lights"


def _carcols_pso() -> bytes:
    """CVehicleModelInfoVarGlobal { Colors: [CVehicleModelColor {color, colorName}] }"""
    b = PsoBuilder()
    col = bytearray()
    for argb, name in ((0xFF080808, b"Black"), (0xFFF0F0F0, b"White")):
        col += struct.pack(">I", argb) + name.ljust(16, b"\0") + b"\0" * 4
    cb = b.add_block(meta_hash("CVehicleModelColor"), bytes(col))
    root = bytearray(32)
    struct.pack_into(">I", root, 8, cb | (0 << 12))
    struct.pack_into(">H", root, 16, 2)
    rb = b.add_block(meta_hash("CVehicleModelInfoVarGlobal"), bytes(root))
    b.add_struct("CVehicleModelColor", 24, [("color", 6, 0, 0, 0), ("colorName", 11, 0, 4, 16 << 16)])
    b.add_struct("CVehicleModelInfoVarGlobal", 32, [("ARRAYINFO", 12, 0, 0, meta_hash("CVehicleModelColor")),
                                                     ("Colors", 13, 0, 8, 0)])
    return b.build(rb)


def test_carcols_pso() -> None:
    pf = parse_file(_carcols_pso(), "carcols", "synthetic.ymt")
    assert pf.container == "pso"
    assert [c.rgb for c in pf.colours] == [(8, 8, 8), (240, 240, 240)]
    assert pf.colours[1].name == "White"


def test_pack_activation() -> None:
    content = """<CDataFileMgr__ContentsOfDataFileXml><dataFiles>
      <Item><filename>dlcTest:/common/data/handling.meta</filename><fileType>HANDLING_FILE</fileType>
        <disabled value="true" /></Item>
      <Item><filename>dlcTest:/common/data/carcols.meta</filename><fileType>CARCOLS_FILE</fileType>
        <disabled value="true" /></Item>
      <Item><filename>dlcTest:/common/data/levels/gta5/vehicles.meta</filename>
        <fileType>VEHICLE_METADATA_FILE</fileType><disabled value="false" /></Item>
      <Item><filename>dlcTest:/x64/levels/a.rpf</filename><fileType>RPF_FILE</fileType></Item>
    </dataFiles><contentChangeSets>
      <Item><changeSetName>TEST_AUTOGEN</changeSetName><filesToEnable>
        <Item>dlcTest:/common/data/handling.meta</Item></filesToEnable></Item>
      <Item><changeSetName>TEST_DEMAND</changeSetName><filesToEnable>
        <Item>dlcTest:/common/data/carcols.meta</Item></filesToEnable></Item>
    </contentChangeSets></CDataFileMgr__ContentsOfDataFileXml>"""
    setup = """<SSetupData><contentChangeSetGroups>
      <Item><NameHash>GROUP_STARTUP</NameHash><ContentChangeSets><Item>TEST_AUTOGEN</Item></ContentChangeSets></Item>
      <Item><NameHash>GROUP_ON_DEMAND</NameHash><ContentChangeSets><Item>TEST_DEMAND</Item></ContentChangeSets></Item>
    </contentChangeSetGroups></SSetupData>"""
    files = pack_data_files(content, setup)
    assert files == [("handling", "common/data/handling.meta", True),
                     ("carcols", "common/data/carcols.meta", False),
                     ("vehicles", "common/data/levels/gta5/vehicles.meta", True)]


def test_database_override_and_validate() -> None:
    db = VehicleDatabase()
    db.apply(parse_file(_carcols_pso(), "carcols"))
    db.apply(parse_file(VEHICLES_XML, "vehicles"))
    db.apply(parse_file(HANDLING_XML, "handling"))
    db.apply(parse_file(VARIATIONS_XML, "carvariations"))
    # a later file replaces a record of the same name
    later = HANDLING_XML.replace(b'"1400.000000"', b'"1500.0"')
    db.apply(parse_file(later, "handling"))
    assert db.handling_for("testcar").f("fMass") == 1500.0
    assert db.default_colours("testcar") == [0, 0, 10, 156, 0, 0]
    assert db.colour_rgb(0) == (8, 8, 8)
    assert db.class_counts() == {"VC_SEDAN": 1, "VC_COMPACT": 1}
    errs = db.validate(lambda m: m == "testcar")
    assert any("missing fInitialDriveForce" in e for e in errs)  # the synthetic items are partial
    assert any("testbike: no testbike.yft" in e for e in errs)
    assert any("colour index [10, 156]" in e for e in errs)  # palette has 2 entries
    assert not any("class" in e for e in errs)  # VC_COMPACTS is a known alias


def test_errors_and_kinds() -> None:
    with pytest.raises(VehMetaError):
        parse_file(b"<CHandlingDataMgr><HandlingData><Item type='CHandlingData'><fMass value='1'/></Item>"
                   b"</HandlingData></CHandlingDataMgr>", "handling")
    with pytest.raises(VehMetaError):
        parse_file(b"<Wrong/>", "vehicles")
    assert kind_of("common/data/carcols.ymt") == "carcols"
    assert kind_of("x/vehiclelayouts_avisa.meta") == "layouts"
    assert kind_of("x/content.xml") is None
    assert isinstance(Handling.from_tree({"handlingName": "a"}), Handling)


@pytest.mark.skipif(not __import__("gta5.paths", fromlist=["install_present"]).install_present(),
                    reason="GTA V install not present")
def test_install_survey_clean() -> None:
    from vehicles import survey

    d = survey()
    assert d["failures"] == []
    assert d["validation_problems"] == []
    assert d["merged"]["vehicles"] > 800


def test_paint_slot_from_mat_diffuse_color() -> None:
    import numpy as np
    from gta5.drawable import Shader, ShaderParam
    from gta5.hashes import joaat
    from gta5.vehexport import material_desc

    def shader(name: str, mdc, bucket: int = 0) -> Shader:
        sh = Shader(joaat(name), 0, bucket)
        sh.params.append(ShaderParam(joaat("matDiffuseColor"), 1, values=np.array([mdc], dtype=np.float32)))
        return sh

    assert material_desc(shader("vehicle_paint1", [2, 1, 1, 0]))["paint"] == "primary"
    assert material_desc(shader("vehicle_paint2", [2, 2, 2, 0]))["paint"] == "secondary"
    assert "paint" not in material_desc(shader("vehicle_mesh", [2, 5, 5, 0]))  # textured: no tint
    assert material_desc(shader("vehicle_vehglass", [1, 1, 1, 0], bucket=1))["mode"] == "blend"
    assert material_desc(shader("vehicle_lightsemissive", [1, 1, 1, 0], bucket=1))["emissive_kind"] == "lights"


def test_dlclist_reads_both_path_forms() -> None:
    import vehicles

    xml = """<SMandatoryPacksData><Paths>
      <Item>platform:/dlcPacks/mpBeach/</Item>
      <Item>platform:/dlcPacks/mpBusiness/</Item>
      <!-- <Item>dlcpacks:/commented/</Item> -->
      <Item>dlcpacks:/mpheist/</Item>
      <item>dlcpacks:/mpxmas_604490/</item>
    </Paths></SMandatoryPacksData>"""
    assert vehicles.dlclist_names(xml) == ["mpbeach", "mpbusiness", "mpheist", "mpxmas_604490"]


def test_dial_movies_in_the_ui_export() -> None:
    """Gauges round 11-30: the jets' dials movie (VDT_LAZER: dials_lazer.gfx) is written by `vehicles.py dials` and by
    the full UI export alike."""
    import vehicles
    from gta5.gfx_export import DEFAULT_MOVIES

    assert "dials_lazer" in vehicles.DIAL_MOVIES
    assert set(vehicles.DIAL_MOVIES) <= set(DEFAULT_MOVIES)


def test_repeated_element_kept_as_list() -> None:
    """A vehicles.meta entry with an element twice (tropic's dashboardType) is exported as a list; the runtime reads the
    last value (scripts/vehicles/vehicle_dials.gd dash_type_of)."""
    _root, tree = xml_tree(b"<CVehicleModelInfo__InitDataList><InitDatas><Item><modelName>boat</modelName>"
                           b"<dashboardType>VDT_TRUCK</dashboardType><dashboardType>VDT_TRUCK</dashboardType>"
                           b"</Item></InitDatas></CVehicleModelInfo__InitDataList>")
    item = tree["InitDatas"][0]
    assert item["dashboardType"] == ["VDT_TRUCK", "VDT_TRUCK"]
