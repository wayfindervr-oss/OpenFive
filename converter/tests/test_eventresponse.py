"""Synthetic events.meta: decision makers inherit responses; ped models map by hash."""

from gta5.eventresponse import parse_events_meta, ped_decision_makers, responses_of, to_json
from gta5.hashes import joaat

XML = """<?xml version="1.0" encoding="UTF-8"?>
<CEventDataManager>
  <eventResponseTaskData>
    <Item type="CEventDataResponseTaskThreat"><Name>RESPONSE_TASK_THREAT</Name></Item>
  </eventResponseTaskData>
  <eventDecisionMakerResponseData>
    <Item type="CEventDecisionMakerResponse">
      <Name>R_KNOCK</Name>
      <Event>EVENT_SHOCKING_PED_KNOCKED_INTO_BY_PLAYER</Event>
      <Decision>
        <Item>
          <TaskRef>RESPONSE_TASK_SHOCKING_EVENT_HURRY_AWAY</TaskRef>
          <Chance_SourcePlayer value="1.000000"/>
          <Chance_SourceFriend value="0.500000"/>
          <Chance_SourceThreat value="0.000000"/>
          <Chance_SourceOther value="0.250000"/>
          <DistanceMinSq value="-1.000000"/>
          <DistanceMaxSq value="4.000000"/>
          <EventResponseDecisionFlags>ValidOnFoot ValidInCar</EventResponseDecisionFlags>
        </Item>
      </Decision>
    </Item>
    <Item type="CEventDecisionMakerResponse">
      <Name>R_SHOT</Name>
      <Event>EVENT_SHOT_FIRED</Event>
      <Decision/>
    </Item>
  </eventDecisionMakerResponseData>
  <eventDecisionMaker>
    <Item type="CEventDataDecisionMaker">
      <Name>BASE</Name>
      <DecisionMakerParentRef/>
      <EventResponse><Item>R_SHOT</Item></EventResponse>
    </Item>
    <Item type="CEventDataDecisionMaker">
      <Name>DEFAULT</Name>
      <DecisionMakerParentRef>BASE</DecisionMakerParentRef>
      <EventResponse><Item>R_KNOCK</Item></EventResponse>
    </Item>
  </eventDecisionMaker>
</CEventDataManager>
"""


def test_parse_and_inherit():
    d = parse_events_meta(XML)
    assert d.tasks == ["RESPONSE_TASK_THREAT"]
    r = d.responses["R_KNOCK"]
    assert r.event == "EVENT_SHOCKING_PED_KNOCKED_INTO_BY_PLAYER"
    dec = r.decisions[0]
    assert dec.task == "RESPONSE_TASK_SHOCKING_EVENT_HURRY_AWAY"
    assert (dec.chance_player, dec.chance_friend, dec.chance_other) == (1.0, 0.5, 0.25)
    assert dec.distance_max_sq == 4.0 and dec.flags == ["ValidOnFoot", "ValidInCar"]
    assert responses_of(d, "DEFAULT") == ["R_KNOCK", "R_SHOT"]
    assert d.responses["R_SHOT"].decisions == []


def test_ped_models():
    d = parse_events_meta(XML)
    peds = ped_decision_makers([{"Name": "A_M_Y_Test_01", "DecisionMakerName": joaat("DEFAULT")},
                                {"Name": "Nope", "DecisionMakerName": 12345}], list(d.decision_makers))
    assert peds == {"a_m_y_test_01": "DEFAULT"}
    j = to_json(d, peds)
    assert j["decision_makers"]["DEFAULT"]["parent"] == "BASE"
    assert j["responses"]["R_KNOCK"]["decisions"][0]["chance_player"] == 1.0
