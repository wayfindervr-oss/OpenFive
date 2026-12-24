"""Which map archives the game actually mounts in story mode.

The base game registers every ``levels/gta5/**.rpf``. DLC packs (listed in
``update.rpf/common/data/dlclist.xml``, mounted in that order) carry a
``setup2.xml`` naming change-set groups and a ``content.xml`` whose change
sets list ``filesToEnable`` / ``filesToInvalidate`` (top level and inside
``mapChangeSetData``). A pack file enabled under the same platform path as a
base file replaces it (this is how map patches ship: the pack holds a whole
new ``sunset_metadata.rpf``). ``update.rpf/dlc_patch/<pack>/...`` replaces
files of that pack.

Rules implemented here (from reading the data, documented in FORMATS.md):

* groups taken: every group except ``GROUP_ON_DEMAND`` (scripts request
  those: interiors for missions, MP-only IPL sets) and ``GROUP_MAP`` (the
  multiplayer map's change sets, ``associatedMap`` MO_JIM_L11);
* application order: base, then packs in dlclist order; the last provider of
  a logical path wins;
* a pack RPF that no applied change set enables is not mounted.

``active_ymaps()`` returns one index per ymap name (the winner).
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field

from .assets import ArchiveCache

_PACK_RE = re.compile(r"^(?:update/x64/dlcpacks|x64\w?\.rpf/dlcpacks)/([^/]+)/dlc\d*\.rpf(?:/(.*))?$", re.I)
_PATCH_RE = re.compile(r"^update/update\.rpf/dlc_patch/([^/]+)/(.*)$", re.I)
_BASE_RE = re.compile(r"^x64[a-z]?\.rpf/(.*)$", re.I)


# GROUP_ON_DEMAND: requested by scripts. GROUP_MAP: the multiplayer map
# (its map change sets name associatedMap MO_JIM_L11 and are applied when
# GTA Online loads; story mode keeps the base map). Checked on Forum Drive:
# the lowrider pack's sc1_11 adds hanging baskets the story-mode capture
# does not have.
SKIPPED_GROUPS = {"GROUP_ON_DEMAND", "GROUP_MAP"}


def _norm(p: str) -> str:
    return p.replace("\\", "/").lower().strip("/")


@dataclass
class Pack:
    name: str  # folder name, lower case
    device: str = ""  # e.g. dlc_mpapartment (lower)
    order: int = 0
    enabled: set[str] = field(default_factory=set)  # pack-relative paths, "x64/levels/..."
    invalidated: set[str] = field(default_factory=set)  # base logical paths, "levels/..."


def _items(block: str, tag: str) -> list[str]:
    m = re.search(rf"<{tag}>(.*?)</{tag}>", block, re.S | re.I)
    if not m:
        return []
    return [x.strip() for x in re.findall(r"<Item>\s*([^<]+?)\s*</Item>", m.group(1), re.I)]


def _strip_comments(t: str) -> str:
    return re.sub(r"<!--.*?-->", "", t, flags=re.S)


def _pack_path(dev_path: str, device: str) -> tuple[str, str] | None:
    """'dlc_mpApartment:/%PLATFORM%/levels/x.rpf' -> ('dlc_mpapartment', 'x64/levels/x.rpf');
    'platform:/levels/x.rpf' -> ('platform', 'levels/x.rpf')."""
    if ":" not in dev_path:
        return None
    dev, rest = dev_path.split(":", 1)
    dev = dev.lower()
    if dev.endswith("crc"):
        dev = dev[:-3]
    rest = _norm(rest).replace("%platform%", "x64")
    return dev, rest


def load_packs(ac: ArchiveCache, data_files: list) -> tuple[list[Pack], list[str]]:
    by_arch: dict[str, dict[str, tuple[str, str]]] = {}
    dlclist: list[str] = []
    for n, a, e in data_files:
        by_arch.setdefault(a, {})[n] = (a, e)
        if n == "dlclist.xml" and a.startswith("update/"):
            t = ac.read((a, e)).decode("utf-8", "replace")
            dlclist = [x.lower() for x in re.findall(r"dlcpacks:/([^/<]+)/", t, re.I)]
    packs: list[Pack] = []
    for arch, files in by_arch.items():
        m = _PACK_RE.match(arch)
        if not m or "setup2.xml" not in files or files["setup2.xml"][1].lower() != "setup2.xml":
            continue
        name = m.group(1).lower()
        setup = _strip_comments(ac.read(files["setup2.xml"]).decode("utf-8", "replace"))
        dev = re.search(r"<deviceName>\s*([^<]+?)\s*</deviceName>", setup)
        o = re.search(r'<order value="(\d+)"', setup)
        p = Pack(name, dev.group(1).lower() if dev else f"dlc_{name}", int(o.group(1)) if o else 0)
        sets: set[str] = set()
        for g in re.findall(r"<Item>\s*<NameHash>(\w+)</NameHash>\s*<ContentChangeSets>(.*?)</ContentChangeSets>",
                            setup, re.S | re.I):
            if g[0].upper() in SKIPPED_GROUPS:
                continue
            sets.update(x.strip().lower() for x in re.findall(r"<Item>\s*([^<]+?)\s*</Item>", g[1], re.I))
        if "content.xml" in files:
            content = _strip_comments(ac.read(files["content.xml"]).decode("utf-8", "replace"))
            df = re.search(r"<dataFiles>(.*?)</dataFiles>", content, re.S | re.I)
            if df:
                for it in re.findall(r"<Item>(.*?)</Item>", df.group(1), re.S | re.I):
                    fn = re.search(r"<filename>\s*([^<]+?)\s*</filename>", it, re.I)
                    if not fn or not re.search(r"<fileType>\s*RPF_FILE", it, re.I):
                        continue
                    pp = _pack_path(fn.group(1), p.device)
                    folder_mount = False
                    if pp and pp[0] == "platform" and re.match(r"patch_\w+/", pp[1]):
                        # ExtraFolderMount packs (patchday1ng, mppatchesng): their map rpfs are
                        # registered as platform:/patch_N/... overlays.
                        pp = (p.device, "x64/" + pp[1].split("/", 1)[1])
                        folder_mount = True
                    if pp and pp[0] == p.device and (folder_mount or not re.search(r'<disabled value="true"', it, re.I)):
                        p.enabled.add(pp[1])
            cs = re.search(r"<contentChangeSets>(.*)</contentChangeSets>", content, re.S | re.I)
            if cs:
                for item in re.split(r"<changeSetName>", cs.group(1))[1:]:
                    cname = item.split("<", 1)[0].strip().lower()
                    if cname not in sets:
                        continue
                    for tag, dest in (("filesToEnable", p.enabled), ("filesToInvalidate", p.invalidated)):
                        for blk in re.findall(rf"<{tag}>(.*?)</{tag}>", item, re.S | re.I):
                            for x in re.findall(r"<Item>\s*([^<]+?)\s*</Item>", blk, re.I):
                                pp = _pack_path(x, p.device)
                                if pp is None:
                                    continue
                                if pp[0] == "platform" and re.match(r"patch_\w+/", pp[1]):
                                    pp = (p.device, "x64/" + pp[1].split("/", 1)[1])
                                if tag == "filesToEnable" and pp[0] == p.device:
                                    dest.add(pp[1])
                                elif tag == "filesToInvalidate" and pp[0] == "platform":
                                    dest.add(pp[1])
        packs.append(p)
    rank = {n: i for i, n in enumerate(dlclist)}
    packs = [p for p in packs if p.name in rank]
    packs.sort(key=lambda p: rank[p.name])
    return packs, dlclist


def classify(archive_path: str) -> tuple[str, str, str] | None:
    """archive chain -> (provider, logical path of the mounted rpf, pack-relative path).

    provider: 'base' or the pack name. The logical path is the platform path
    ('levels/gta5/....rpf') used to decide overrides."""
    a = _norm(archive_path)
    m = _PATCH_RE.match(a)
    if m:
        rel = m.group(2)
        return m.group(1), _logical(rel), _first_rpf(rel)
    m = _PACK_RE.match(a)
    if m:
        rel = m.group(2) or ""
        return m.group(1), _logical(rel), _first_rpf(rel)
    m = _BASE_RE.match(a)
    if m:
        rel = m.group(1)
        return "base", _first_rpf(rel), _first_rpf(rel)
    if a.startswith("update/update.rpf/x64/"):
        rel = a[len("update/update.rpf/x64/"):]
        return "base", _first_rpf(rel), _first_rpf(rel)
    return None


def _first_rpf(rel: str) -> str:
    parts = rel.split("/")
    for i, s in enumerate(parts):
        if s.endswith(".rpf"):
            return "/".join(parts[: i + 1])
    return rel


def _logical(rel: str) -> str:
    r = _first_rpf(rel)
    return r[4:] if r.startswith("x64/") else r


def active_ymaps(ymaps: list[dict], packs: list[Pack], dlclist: list[str]) -> tuple[list[int], dict]:
    rank = {p.name: i + 1 for i, p in enumerate(packs)}
    pmap = {p.name: p for p in packs}
    invalid: set[str] = set()
    for p in packs:
        invalid |= p.invalidated
    # logical rpf path -> best provider rank
    best: dict[str, int] = {}
    info: dict[int, tuple[str, str, int, bool]] = {}
    stats = {"unclassified": 0, "pack_not_listed": 0, "pack_rpf_not_enabled": 0, "invalidated": 0,
             "overridden": 0, "active": 0}
    for i, y in enumerate(ymaps):
        c = classify(y["loc"][0])
        if c is None:
            stats["unclassified"] += 1
            continue
        prov, logical, rel = c
        if prov == "base":
            r = 0
            ok = logical not in invalid
            if not ok:
                stats["invalidated"] += 1
        else:
            p = pmap.get(prov)
            if p is None:
                stats["pack_not_listed"] += 1
                continue
            r = rank[prov]
            ok = rel in p.enabled
            if not ok:
                stats["pack_rpf_not_enabled"] += 1
        patch = y["loc"][0].lower().startswith("update/update.rpf/dlc_patch/")
        info[i] = (prov, logical, r, ok)
        if ok:
            key = r * 2 + (1 if patch else 0)
            if key > best.get(logical, -1):
                best[logical] = key
    winners: dict[str, tuple[int, int]] = {}
    for i, (prov, logical, r, ok) in info.items():
        if not ok:
            continue
        patch = ymaps[i]["loc"][0].lower().startswith("update/update.rpf/dlc_patch/")
        key = r * 2 + (1 if patch else 0)
        if key != best[logical]:
            stats["overridden"] += 1
            continue
        nm = ymaps[i]["name"]
        old = winners.get(nm)
        if old is None or key > old[1]:
            winners[nm] = (i, key)
    out = sorted(v[0] for v in winners.values())
    stats["active"] = len(out)
    return out, stats
