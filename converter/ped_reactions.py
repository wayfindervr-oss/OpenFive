"""Ambient ped reactions to combat (roadmap step 6, combat d) from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\ped_reactions.py
        -> gamedata/weapons/reactions.json, gamedata/weapons/anims/<dict>/<clip>.tres

* ``common/data/events.meta`` (update.rpf, XML): the event decision makers (CEventDataDecisionMaker: Name,
  DecisionMakerParentRef, EventResponse list), their responses (CEventDecisionMakerResponse: Event, Decision
  items with TaskRef, Chance_Source*, DistanceMinSq / MaxSq, EventResponseDecisionFlags) and the response tasks
  (eventResponseTaskData). Each decision maker is written with its parent chain resolved (its own responses
  first), keeping the combat events (EVENTS).
* The reaction clips: the code cower scenario's clip dictionaries (``amb@code_human_cower@<gender>@*``,
  ``amb@code_human_cower_stand@<gender>@*``), exported with the population exporter's clip writer on the
  skeleton of a story ped (bone tags -> names).

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
EVENTS = ["EVENT_SHOT_FIRED", "EVENT_SHOT_FIRED_WHIZZED_BY", "EVENT_SHOT_FIRED_BULLET_IMPACT", "EVENT_GUN_AIMED_AT",
          "EVENT_EXPLOSION", "EVENT_DAMAGE", "EVENT_SHOCKING_GUNSHOT_FIRED", "EVENT_SHOCKING_EXPLOSION",
          "EVENT_SHOCKING_SEEN_PED_KILLED", "EVENT_SHOCKING_DEAD_BODY", "EVENT_SHOCKING_SEEN_WEAPON_THREAT",
          "EVENT_SHOCKING_PED_SHOT", "EVENT_SHOCKING_GUN_FIGHT", "EVENT_SHOCKING_INJURED_PED"]
DECISION_MAKERS = ["DEFAULT", "COP", "GANG", "SWAT", "BASE"]
CLIPS = {f"amb@code_human_cower{k}@{g}@{s}": None for k in ("", "_stand") for g in ("male", "female")
         for s in ("enter", "base", "exit", "react_cowering")}
SKELETON_PED = "a_m_y_hipster_01"


def _f(e: ET.Element | None, d: float = 0.0) -> float:
    return float(e.get("value", d)) if e is not None else d


def _kids(root: ET.Element, tag: str) -> list[ET.Element]:
    e = root.find(tag)
    return list(e) if e is not None else []


def parse_events(xml: bytes | str) -> dict:
    """events.meta -> {"tasks": {name: type}, "responses": {name: {event, decisions}}, "decision_makers":
    {name: {parent, responses}}}."""
    root = ET.fromstring(xml)
    tasks = {it.findtext("Name"): it.get("type", "") for it in _kids(root, "eventResponseTaskData")}
    responses = {}
    for it in _kids(root, "eventDecisionMakerResponseData"):
        ds = []
        for d in it.find("Decision") if it.find("Decision") is not None else []:
            ds.append({"task": d.findtext("TaskRef") or "",
                       "chance_player": _f(d.find("Chance_SourcePlayer")), "chance_friend": _f(d.find("Chance_SourceFriend")),
                       "chance_threat": _f(d.find("Chance_SourceThreat")), "chance_other": _f(d.find("Chance_SourceOther")),
                       "dist_min_sq": _f(d.find("DistanceMinSq"), -1.0), "dist_max_sq": _f(d.find("DistanceMaxSq"), -1.0),
                       "flags": (d.findtext("EventResponseDecisionFlags") or "").split(),
                       "flee_flags": (d.findtext("EventResponseFleeFlags") or "").split()})
        responses[it.findtext("Name")] = {"event": it.findtext("Event") or "", "decisions": ds,
                                          "cooldown": _f(it.find("Cooldown/Time"), -1.0) if it.find("Cooldown") is not None else -1.0}
    dms = {}
    for it in _kids(root, "eventDecisionMaker"):
        er = it.find("EventResponse")
        dms[it.findtext("Name")] = {"parent": it.findtext("DecisionMakerParentRef") or "",
                                    "responses": [x.text for x in er] if er is not None else []}
    return {"tasks": tasks, "responses": responses, "decision_makers": dms}


def resolve(ev: dict, dm: str, events: list[str]) -> dict[str, dict]:
    """A decision maker's response per event: its own first, then its parents' (the first response for an event
    wins), limited to `events`."""
    out: dict[str, dict] = {}
    seen: set[str] = set()
    n = dm
    while n and n not in seen:
        seen.add(n)
        d = ev["decision_makers"].get(n, {})
        for rn in d.get("responses", []):
            r = ev["responses"].get(rn)
            if r and r["event"] in events and r["event"] not in out:
                out[r["event"]] = dict(r, name=rn)
        n = d.get("parent", "")
    return out


def clip_names(pd, dname: str) -> list[str]:
    from gta5.hashes import joaat
    from gta5.ycd import parse_ycd
    y = pd.ycd.get(joaat(dname))
    return [n for n in parse_ycd(pd.ac.read(y[1])).clip_names() if n] if y is not None else []


def export_clip_dicts(pd, wanted: dict[str, list[str]], loop: dict[str, bool], out: Path) -> dict:
    """Clips (dictionary -> clip names; [] = all of them) as the population's .tres animations under out/anims, on
    the bone names of a story ped's skeleton (SKELETON_PED). Returns dict -> clip -> info."""
    from gta5.charexport import unique_bone_names
    from gta5.peds import load_ped, ped_files
    from gta5.popexport import _ped_listing, export_clips
    pf = ped_files(_ped_listing(pd.listing), SKELETON_PED, pd.dlc)
    p = load_ped(pd.ac.read, pf)
    tag_to_name = {b.tag: n for b, n in zip(p.skeleton.bones, unique_bone_names(p.skeleton))}
    full = {}
    for d, cs in wanted.items():
        names = cs or clip_names(pd, d)
        if not names:
            print("missing", d)
            continue
        full[d] = names
    return export_clips(pd, full, tag_to_name, out, loop)


def main() -> int:
    from gta5.assets import ArchiveCache
    from gta5.popexport import PopData
    from pop_listing import load_listing  # type: ignore

    ac = ArchiveCache()
    ev = parse_events(ac.read(("update/update.rpf", "common/data/events.meta")))
    doc: dict = {"decision_makers": {dm: resolve(ev, dm, EVENTS) for dm in DECISION_MAKERS},
                 "tasks": {t: ev["tasks"].get(t, "") for r in ev["responses"].values() for t in [d["task"] for d in r["decisions"]]},
                 "source": "update.rpf common/data/events.meta"}
    pd = PopData(ac, load_listing())
    wanted = {d: [] for d in CLIPS}   # every clip of these dictionaries
    loop = {}
    for dname in CLIPS:
        loop.update({f"{dname}/{c}": dname.endswith("@base") for c in clip_names(pd, dname)})
    doc["clips"] = export_clip_dicts(pd, wanted, loop, OUT)
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "reactions.json").write_text(json.dumps(doc, indent=1))
    n = sum(len(v) for v in doc["clips"].values())
    print(f"reactions: {len(doc['decision_makers'])} decision makers, {n} clips -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
