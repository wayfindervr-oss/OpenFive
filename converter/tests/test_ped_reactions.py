"""events.meta reader (converter/ped_reactions.py) on a synthetic CEventDataManager."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from ped_reactions import parse_events, resolve  # noqa: E402

XML = """<?xml version="1.0" encoding="UTF-8"?>
<CEventDataManager>
  <eventResponseTaskData>
    <Item type="CEventDataResponseTaskFlee"><Name>RESPONSE_TASK_FLEE</Name><Flee value="1"/></Item>
  </eventResponseTaskData>
  <eventDecisionMakerResponseData>
    <Item type="CEventDecisionMakerResponse">
      <Name>BASE_SHOT</Name><Event>EVENT_SHOT_FIRED</Event>
      <Decision><Item><TaskRef>RESPONSE_TASK_HEAD_TRACK</TaskRef><Chance_SourcePlayer value="1.0"/>
        <DistanceMinSq value="-1"/><DistanceMaxSq value="-1"/><EventResponseDecisionFlags>ValidInCar</EventResponseDecisionFlags></Item></Decision>
    </Item>
    <Item type="CEventDecisionMakerResponse">
      <Name>DEFAULT_SHOT</Name><Event>EVENT_SHOT_FIRED</Event>
      <Decision><Item><TaskRef>RESPONSE_TASK_FLEE</TaskRef><Chance_SourcePlayer value="0.5"/>
        <DistanceMinSq value="-1"/><DistanceMaxSq value="400"/><EventResponseDecisionFlags>ValidOnFoot ValidOnBicycle</EventResponseDecisionFlags></Item></Decision>
    </Item>
    <Item type="CEventDecisionMakerResponse">
      <Name>BASE_BOOM</Name><Event>EVENT_EXPLOSION</Event>
      <Decision><Item><TaskRef>RESPONSE_TASK_FLEE</TaskRef><Chance_SourcePlayer value="1.0"/>
        <DistanceMinSq value="-1"/><DistanceMaxSq value="-1"/><EventResponseDecisionFlags>ValidOnFoot</EventResponseDecisionFlags></Item></Decision>
    </Item>
  </eventDecisionMakerResponseData>
  <eventDecisionMaker>
    <Item type="CEventDataDecisionMaker"><Name>BASE</Name><DecisionMakerParentRef/>
      <EventResponse><Item>BASE_SHOT</Item><Item>BASE_BOOM</Item></EventResponse></Item>
    <Item type="CEventDataDecisionMaker"><Name>DEFAULT</Name><DecisionMakerParentRef>BASE</DecisionMakerParentRef>
      <EventResponse><Item>DEFAULT_SHOT</Item></EventResponse></Item>
  </eventDecisionMaker>
</CEventDataManager>
"""


def test_own_response_wins_and_parent_fills_in() -> None:
    ev = parse_events(XML)
    assert ev["tasks"]["RESPONSE_TASK_FLEE"] == "CEventDataResponseTaskFlee"
    r = resolve(ev, "DEFAULT", ["EVENT_SHOT_FIRED", "EVENT_EXPLOSION"])
    assert r["EVENT_SHOT_FIRED"]["name"] == "DEFAULT_SHOT"
    d = r["EVENT_SHOT_FIRED"]["decisions"][0]
    assert d["task"] == "RESPONSE_TASK_FLEE" and d["chance_player"] == 0.5 and d["dist_max_sq"] == 400.0
    assert d["flags"] == ["ValidOnFoot", "ValidOnBicycle"]
    assert r["EVENT_EXPLOSION"]["name"] == "BASE_BOOM"
