"""Ped event responses: how a ped reacts to an event (shoved, shot near, attacked, ...).

Source data (story-mode copies, the update archive's first):

* ``common/data/events.meta`` (XML ``CEventDataManager``):
  ``eventResponseTaskData`` (the response tasks, ``RESPONSE_TASK_*``),
  ``eventDecisionMakerResponseData`` (``CEventDecisionMakerResponse``: an
  ``Event`` and its ``Decision`` list, each a ``TaskRef`` with per-source
  chances ``Chance_SourcePlayer`` / ``Friend`` / ``Threat`` / ``Other``,
  squared distance limits and ``EventResponseDecisionFlags``), and
  ``eventDecisionMaker`` (``CEventDataDecisionMaker``: a name, a parent and the
  responses it adds; a decision maker inherits its parent's responses).
* ``x64/data/peds.ymt`` (PSO ``CPedModelInfo__InitData``): each model's
  ``DecisionMakerName`` (a hash of a decision maker name).

``python -m gta5.eventresponse`` writes ``gamedata/ai/event_responses.json``:
``{"decision_makers": {name: {"parent": name, "responses": [name]}},
"responses": {name: {"event": EVENT_*, "decisions": [...]}},
"tasks": [RESPONSE_TASK_*], "ped_decision_makers": {model: name}}``.
"""

from __future__ import annotations

import json
import os
import sys
import xml.etree.ElementTree as ET
from dataclasses import asdict, dataclass, field
from pathlib import Path

from .hashes import joaat


@dataclass
class Decision:
    task: str
    chance_player: float
    chance_friend: float
    chance_threat: float
    chance_other: float
    distance_min_sq: float
    distance_max_sq: float
    flags: list[str] = field(default_factory=list)


@dataclass
class Response:
    event: str
    decisions: list[Decision]


@dataclass
class DecisionMaker:
    parent: str
    responses: list[str]


@dataclass
class EventData:
    tasks: list[str]
    responses: dict[str, Response]
    decision_makers: dict[str, DecisionMaker]


def _val(e: ET.Element, tag: str, default: float) -> float:
    x = e.find(tag)
    if x is None:
        return default
    v = x.get("value")
    return float(v) if v is not None else float((x.text or default))


def parse_events_meta(text: str) -> EventData:
    root = ET.fromstring(text)
    tasks = []
    for it in root.findall("eventResponseTaskData/Item"):
        n = (it.findtext("Name") or "").strip()
        if n:
            tasks.append(n)
    responses: dict[str, Response] = {}
    for it in root.findall("eventDecisionMakerResponseData/Item"):
        n = (it.findtext("Name") or "").strip()
        if not n:
            continue
        ds = []
        for d in it.findall("Decision/Item"):
            ds.append(Decision((d.findtext("TaskRef") or "").strip(),
                               _val(d, "Chance_SourcePlayer", 0.0), _val(d, "Chance_SourceFriend", 0.0),
                               _val(d, "Chance_SourceThreat", 0.0), _val(d, "Chance_SourceOther", 0.0),
                               _val(d, "DistanceMinSq", -1.0), _val(d, "DistanceMaxSq", -1.0),
                               (d.findtext("EventResponseDecisionFlags") or "").split()))
        responses[n] = Response((it.findtext("Event") or "").strip(), ds)
    dms: dict[str, DecisionMaker] = {}
    for it in root.findall("eventDecisionMaker/Item"):
        n = (it.findtext("Name") or "").strip()
        if not n:
            continue
        dms[n] = DecisionMaker((it.findtext("DecisionMakerParentRef") or "").strip(),
                               [(x.text or "").strip() for x in it.findall("EventResponse/Item") if (x.text or "").strip()])
    return EventData(tasks, responses, dms)


def responses_of(data: EventData, dm: str) -> list[str]:
    """A decision maker's responses, its own before its parents' (an event's first match wins)."""
    out: list[str] = []
    seen = set()
    while dm and dm in data.decision_makers and dm not in seen:
        seen.add(dm)
        out += data.decision_makers[dm].responses
        dm = data.decision_makers[dm].parent
    return out


def ped_decision_makers(peds_init: list[dict], dm_names: list[str]) -> dict[str, str]:
    """model (lower) -> decision maker name, from peds.ymt init data values (``DecisionMakerName`` is
    stored as a hash; it is resolved against the decision makers' names)."""
    from .hashes import meta_hash

    by_hash = {joaat(n) & 0xFFFFFFFF: n for n in dm_names}
    key = f"0x{meta_hash('DecisionMakerName'):08X}"
    out = {}
    for v in peds_init:
        name = v.get("Name")
        h = v.get("DecisionMakerName", v.get(key))
        if isinstance(name, str) and isinstance(h, int) and (h & 0xFFFFFFFF) in by_hash:
            out[name.lower()] = by_hash[h & 0xFFFFFFFF]
    return out


def to_json(data: EventData, peds: dict[str, str]) -> dict:
    return {
        "tasks": data.tasks,
        "responses": {k: {"event": r.event, "decisions": [asdict(d) for d in r.decisions]} for k, r in data.responses.items()},
        "decision_makers": {k: asdict(d) for k, d in data.decision_makers.items()},
        "ped_decision_makers": peds,
    }


def main() -> int:
    from .paths import cache_dir
    os.environ.setdefault("QUESTCITY_CACHE", str(cache_dir()))
    from .assets import ArchiveCache
    from .meta import Pso
    from .population import _arr

    ac = ArchiveCache()
    data = parse_events_meta(ac.read(("update/update.rpf", "common/data/events.meta")).decode("utf-8", "replace"))
    c = Pso(ac.read(("update/update.rpf", "x64/data/peds.ymt")))
    init = [it.values for it in _arr(c, c.root().get("InitDatas"))]
    peds = ped_decision_makers(init, list(data.decision_makers))
    out = Path(__file__).resolve().parents[2] / "gamedata" / "ai" / "event_responses.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(to_json(data, peds), indent=1))
    print(f"{len(data.responses)} responses, {len(data.decision_makers)} decision makers, {len(peds)} ped models -> {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
