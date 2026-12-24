"""Radio stations rebuilt from the game's own metadata, and the sequencer.

What the data says (game.dat151 + sounds.dat54 + the AWC headers):

* ``RadioStationList`` -> ``RadioStationSettings`` (name, wheel position,
  genre, flags as 2-bit tri-states) -> ``RadioStationTrackList`` objects,
  each with a category and ``(context, sound)`` pairs. Categories seen:
  0 advert, 1 ident, 2 music, 3 news (global lists, not owned by a
  station), 4 weather (empty on PC), 5 DJ solo. Stations with two music
  lists play both (the second holds the tracks added for PC/NG).
* Each track sound is a ``StreamingSound`` (duration in ms) whose children
  are ``SimpleSound`` s naming the container (``<bank>/<awc>``) and wave:
  ``<awc>_left`` + ``<awc>_right`` for stereo, ``<awc>`` for mono.
* Song AWCs carry markers: ``trackid`` (float text id for the now-playing
  title), ``dj`` with value ``joaat("intro_start" | "intro_end" |
  "outro_start" | "outro_end")`` (where the DJ may talk over the song),
  ``beat`` (value = beats per bar), ``rockout`` (``start``/``end``) and
  ``tempo``.
* DJ speech lives in four containers per station: ``intro.awc`` (waves
  ``<song>_01``, ``_02``... = song-specific intros), ``general.awc``
  (``general_NN``), ``time.awc`` (``morning_NN`` / ``evening_NN``) and
  ``to.awc`` (``to_ad_NN`` / ``to_news_NN``). Wave names were recovered by
  hashing these patterns against the stream ids.
* ``RadioTrackCategoryData`` (5 global objects, names unknown) are tables
  indexed by category 0..14. One holds 600000/300000/90000/180000/60000 ms
  for categories 3/4/5/6-7/8-11, read here as "minimum time between two
  plays of a category"; another holds 3/5/7/1 for advert/ident/music/solo,
  read as "maximum back-to-back count".

What is inferred (no public documentation of the runtime rules; to be
calibrated against a capture of the real game, see FORMATS.md "Audio"):
the order of a break, the probabilities of an ident / DJ line / advert
block, the time-of-day split for ``morning``/``evening`` and how much the
music ducks under the DJ. Every such constant is in ``RULES`` below, and the
Godot sequencer (scripts/audio/radio_station.gd) uses the same numbers and
the same random generator so both produce identical schedules.
"""

from __future__ import annotations

import json
import re
import sys
from dataclasses import asdict, dataclass, field
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from . import audio_awc as A  # noqa: E402
from . import audio_rel as R  # noqa: E402
from .audio_index import AudioIndex, GameAudioData, InstallReader, load_game_audio, load_index  # noqa: E402
from .hashes import joaat  # noqa: E402

CATEGORY_NAMES = {0: "advert", 1: "ident", 2: "music", 3: "news", 4: "weather", 5: "dj_solo"}
MARKER_NAMES = {joaat(n): n for n in ("trackid", "beat", "rockout", "dj", "tempo")}
MARKER_VALUES = {joaat(n): n for n in ("start", "end", "intro_start", "intro_end", "outro_start", "outro_end")}

# Inferred sequencing rules (see module doc). Times in ms.
RULES = {
    "min_gap_ms": {"news": 600000, "weather": 300000, "dj_solo": 90000, "to_ad": 180000, "to_news": 180000,
                   "intro": 60000, "outro": 60000, "general": 60000, "time": 60000},
    "max_back_to_back": {"advert": 3, "ident": 5, "music": 7, "dj_solo": 1},
    "p_ident_after_song": 0.5,
    "p_dj_solo_after_song": 0.15,
    "songs_between_ads": [2, 4],
    "ads_per_break": [1, 3],
    "p_dj_intro": 0.5,
    "p_dj_outro": 0.35,
    "dj_duck_db": -6.0,
    "morning_hours": [5, 12],
    "evening_hours": [17, 24],
    "history": 10,
}


@dataclass
class Wave:
    container: str
    stream: int  # 29-bit AWC stream id
    name: str = ""
    samples: int = 0
    rate: int = 0
    encrypted: bool = False


@dataclass
class Track:
    sound: int
    category: str
    container: str
    waves: list[Wave]
    duration_ms: int
    text_id: int = 0
    intro: tuple[int, int] | None = None  # (start_ms, end_ms) DJ talk-over window
    outro: tuple[int, int] | None = None
    beats: list[int] = field(default_factory=list)  # ms
    rockout: list[tuple[int, int]] = field(default_factory=list)

    @property
    def stem(self) -> str:
        return self.container.split("/", 1)[1]


@dataclass
class Station:
    key: str
    name: str
    wheel: int
    genre: int
    flags: int
    hidden: bool
    tracks: dict[str, list[Track]] = field(default_factory=dict)
    dj: dict[str, list[Wave]] = field(default_factory=dict)


def _simple_sounds(g: GameAudioData, h: int, depth: int = 0) -> list[R.RelItem]:
    it = g.sounds.get(h)
    if it is None or depth > 8:
        return []
    if it.type_name == "SimpleSound":
        return [it]
    out: list[R.RelItem] = []
    for c in R.sound_children(it):
        out += _simple_sounds(g, c, depth + 1)
    return out


def _awc_header(idx: AudioIndex, reader: InstallReader, container: str, cache: dict) -> A.AwcFile | None:
    if container in cache:
        return cache[container]
    ref = idx.awcs.get(joaat(container))
    f = None
    if ref is not None:
        try:
            f = A.parse_awc(reader.read(ref.rpf, ref.inner))
        except A.AwcError:
            f = None  # whole-file encrypted: no header without the AWC key
    cache[container] = f
    return f


def _track(g: GameAudioData, idx: AudioIndex, reader: InstallReader, sound: int, cat: str, cache: dict) -> Track | None:
    simples = _simple_sounds(g, sound)
    if not simples:
        return None
    cont = idx.container_name(simples[0].fields["container"])
    if cont is None:
        return None
    waves = [Wave(cont, s.fields["wave"] & 0x1FFFFFFF) for s in simples]
    st = g.sounds.get(sound)
    dur = int(st.fields.get("duration", 0)) if st is not None else 0
    t = Track(sound, cat, cont, waves, dur)
    f = _awc_header(idx, reader, cont, cache)
    if f is None:
        for w in waves:
            w.encrypted = True
        return t
    rate = 0
    for w in waves:
        s = f.stream(w.stream)
        if s is not None:
            w.samples, w.rate, w.encrypted = s.samples, s.rate, f.encrypted
            rate = rate or s.rate
    if not t.duration_ms and waves[0].rate:
        t.duration_ms = waves[0].samples * 1000 // waves[0].rate
    ms = lambda smp: int(smp * 1000 // (rate or 48000))  # noqa: E731
    dj: dict[str, int] = {}
    rock_start = None
    for s in f.streams:
        for m in s.markers:
            kind = MARKER_NAMES.get(m.name)
            if kind == "trackid":
                t.text_id = int(round(m.value_f))
            elif kind == "dj":
                dj[MARKER_VALUES.get(m.value, "?")] = ms(m.sample)
            elif kind == "beat":
                t.beats.append(ms(m.sample))
            elif kind == "rockout":
                v = MARKER_VALUES.get(m.value)
                if v == "start":
                    rock_start = ms(m.sample)
                elif v == "end" and rock_start is not None:
                    t.rockout.append((rock_start, ms(m.sample)))
                    rock_start = None
    if "intro_start" in dj and "intro_end" in dj:
        t.intro = (dj["intro_start"], dj["intro_end"])
    if "outro_start" in dj and "outro_end" in dj:
        t.outro = (dj["outro_start"], dj["outro_end"])
    return t


DJ_CONTAINERS = ("general", "intro", "time", "to")


def _dj_lines(idx: AudioIndex, reader: InstallReader, bank: str, songs: list[str], cache: dict) -> dict[str, list[Wave]]:
    out: dict[str, list[Wave]] = {}
    pats = ["general_{:02d}", "morning_{:02d}", "evening_{:02d}", "to_ad_{:02d}", "to_news_{:02d}"]
    names: dict[int, str] = {}
    for n in range(1, 100):
        for p in pats:
            s = p.format(n)
            names[joaat(s) & 0x1FFFFFFF] = s
        for song in songs:
            s = f"{song}_{n:02d}"
            names[joaat(s) & 0x1FFFFFFF] = s
    for c in DJ_CONTAINERS:
        cont = f"{bank}/{c}"
        f = _awc_header(idx, reader, cont, cache)
        if f is None:
            continue
        for s in f.audio_streams():
            nm = names.get(s.id, f"0x{s.id:08X}")
            if c == "intro":
                kind = "intro:" + re.sub(r"_\d+$", "", nm)
            elif c == "to":
                kind = "to_news" if nm.startswith("to_news") else "to_ad"
            elif c == "time":
                kind = "morning" if nm.startswith("morning") else "evening"
            else:
                kind = "general"
            out.setdefault(kind, []).append(Wave(cont, s.id, nm, s.samples, s.rate, f.encrypted))
    return out


def load_stations(include_hidden: bool = False) -> tuple[list[Station], dict[str, list[Track]]]:
    """-> (stations, global lists such as news)."""
    idx = load_index()
    reader = InstallReader()
    g = load_game_audio(idx, reader)
    cache: dict = {}
    stations: list[Station] = []
    owned: set[int] = set()
    lists = [o for o in g.objects.values() if o.type_name == "RadioStationList"]
    order: list[int] = []
    for lst in lists:
        for h in lst.fields["stations"]:
            if h not in order:
                order.append(h)
    for h in order:
        o = g.objects.get(h)
        if o is None or o.type_name != "RadioStationSettings":
            continue
        f = o.fields
        hidden = f["name"].upper().startswith("HIDDEN_")
        if hidden and not include_hidden:
            continue
        st = Station(f["name"].lower(), f["name"], f["wheel_position"], f["genre"], f["flags"], hidden)
        for tl in f["track_lists"]:
            owned.add(tl)
            t = g.objects.get(tl)
            if t is None:
                continue
            cat = CATEGORY_NAMES.get(t.fields["category"], f"cat{t.fields['category']}")
            for x in t.fields["tracks"]:
                tr = _track(g, idx, reader, x["sound"], cat, cache)
                if tr is not None:
                    st.tracks.setdefault(cat, []).append(tr)
        bank = st.key
        songs = sorted({t.stem for t in st.tracks.get("music", [])})
        st.dj = _dj_lines(idx, reader, bank, songs, cache)
        stations.append(st)
    globals_: dict[str, list[Track]] = {}
    for o in g.objects.values():
        if o.type_name == "RadioStationTrackList" and o.hash not in owned:
            cat = CATEGORY_NAMES.get(o.fields["category"], f"cat{o.fields['category']}")
            for x in o.fields["tracks"]:
                tr = _track(g, idx, reader, x["sound"], cat, cache)
                if tr is not None:
                    globals_.setdefault(cat, []).append(tr)
    reader.close()
    stations.sort(key=lambda s: s.wheel)
    return stations, globals_


# ---------------------------------------------------------------------------
# Sequencer (same algorithm and RNG as scripts/audio/radio_station.gd)
# ---------------------------------------------------------------------------


class Rng:
    """xorshift32: tiny, deterministic, identical in GDScript."""

    def __init__(self, seed: int) -> None:
        self.s = (seed & 0xFFFFFFFF) or 0x9E3779B9

    def next(self) -> int:
        x = self.s
        x ^= (x << 13) & 0xFFFFFFFF
        x ^= x >> 17
        x ^= (x << 5) & 0xFFFFFFFF
        self.s = x & 0xFFFFFFFF
        return self.s

    def frac(self) -> float:
        return self.next() / 4294967296.0

    def range(self, lo: int, hi: int) -> int:
        """Inclusive."""
        return lo + self.next() % (hi - lo + 1)


@dataclass
class Segment:
    start_ms: int
    kind: str  # music / ident / advert / news / dj_solo / dj
    container: str
    streams: list[int]
    duration_ms: int
    name: str = ""
    duck_db: float = 0.0


def _pick(rng: Rng, items: list, recent: list, history: int):
    if not items:
        return None
    pool = [i for i in range(len(items)) if i not in recent] or list(range(len(items)))
    k = pool[rng.next() % len(pool)]
    recent.append(k)
    del recent[: max(0, len(recent) - min(history, len(items) - 1))]
    return items[k]


def schedule(st: Station, news: list[Track], seed: int, length_ms: int, hour: int = 12,
             rules: dict = RULES) -> list[Segment]:
    rng = Rng(seed ^ joaat(st.key))
    out: list[Segment] = []
    recent: dict[str, list] = {}
    last: dict[str, int] = {}
    music = st.tracks.get("music", [])
    ads = st.tracks.get("advert", [])
    idents = st.tracks.get("ident", [])
    solos = st.tracks.get("dj_solo", [])
    # flags are 2-bit tri-states; the first is 01 on exactly the two talk stations
    # (WCTR, Blaine County Radio): read as "plays the news" (inferred)
    talk = (st.flags & 3) == 1
    t = 0
    songs_to_ads = rng.range(*rules["songs_between_ads"])
    gap = rules["min_gap_ms"]

    def due(kind: str) -> bool:
        return t - last.get(kind, -10**9) >= gap.get(kind, 0)

    def dj_line(kinds: list[str]) -> Wave | None:
        for k in kinds:
            lines = st.dj.get(k, [])
            if lines and due(k.split(":")[0]):
                w = _pick(rng, lines, recent.setdefault("dj:" + k, []), rules["history"])
                last[k.split(":")[0]] = t
                return w
        return None

    def add(tr: Track, kind: str) -> None:
        nonlocal t
        out.append(Segment(t, kind, tr.container, [w.stream for w in tr.waves], tr.duration_ms, tr.stem))
        t += tr.duration_ms

    while t < length_ms:
        if not music:
            break
        song = _pick(rng, music, recent.setdefault("music", []), rules["history"])
        start = t
        # DJ over the intro window
        if song.intro and rng.frac() < rules["p_dj_intro"]:
            tod = "morning" if rules["morning_hours"][0] <= hour < rules["morning_hours"][1] else (
                "evening" if rules["evening_hours"][0] <= hour < rules["evening_hours"][1] else "")
            kinds = ["intro:" + song.stem] + ([tod] if tod else []) + ["general"]
            w = dj_line(kinds)
            if w is not None and w.rate:
                win = song.intro[1] - song.intro[0]
                dur = w.samples * 1000 // w.rate
                if dur <= win:
                    out.append(Segment(start + song.intro[1] - dur, "dj", w.container, [w.stream], dur, w.name,
                                       rules["dj_duck_db"]))
        add(song, "music")
        songs_to_ads -= 1
        next_is_ads = bool(ads) and songs_to_ads <= 0
        next_is_news = bool(news) and talk and due("news")
        # DJ over the outro window, announcing what comes next
        if song.outro and rng.frac() < rules["p_dj_outro"]:
            kinds = (["to_news"] if next_is_news else []) + (["to_ad"] if next_is_ads else []) + ["general"]
            w = dj_line(kinds)
            if w is not None and w.rate:
                win = song.outro[1] - song.outro[0]
                dur = w.samples * 1000 // w.rate
                if dur <= win:
                    out.append(Segment(start + song.outro[0], "dj", w.container, [w.stream], dur, w.name,
                                       rules["dj_duck_db"]))
        if next_is_news:
            add(_pick(rng, news, recent.setdefault("news", []), rules["history"]), "news")
            last["news"] = t
        if next_is_ads:
            n = min(rng.range(*rules["ads_per_break"]), rules["max_back_to_back"]["advert"])
            for _ in range(n):
                add(_pick(rng, ads, recent.setdefault("advert", []), rules["history"]), "advert")
            songs_to_ads = rng.range(*rules["songs_between_ads"])
        if solos and due("dj_solo") and rng.frac() < rules["p_dj_solo_after_song"]:
            add(_pick(rng, solos, recent.setdefault("dj_solo", []), rules["history"]), "dj_solo")
            last["dj_solo"] = t
        elif idents and rng.frac() < rules["p_ident_after_song"]:
            add(_pick(rng, idents, recent.setdefault("ident", []), rules["history"]), "ident")
    out.sort(key=lambda s: s.start_ms)
    return out


def manifest(stations: list[Station], globals_: dict[str, list[Track]]) -> dict:
    """JSON-ready description for the Godot side (no audio, metadata only)."""

    def tr(t: Track) -> dict:
        d = asdict(t)
        d["waves"] = [{"stream": w.stream, "samples": w.samples, "rate": w.rate, "encrypted": w.encrypted}
                      for w in t.waves]
        return d

    return {
        "version": 1,
        "rules": RULES,
        "stations": [{
            "key": s.key, "name": s.name, "wheel": s.wheel, "genre": s.genre, "flags": s.flags, "hidden": s.hidden,
            "tracks": {k: [tr(t) for t in v] for k, v in s.tracks.items()},
            "dj": {k: [asdict(w) for w in v] for k, v in s.dj.items()},
        } for s in stations],
        "globals": {k: [tr(t) for t in v] for k, v in globals_.items()},
    }


def _main() -> None:
    import argparse

    from .paths import cache_dir

    ap = argparse.ArgumentParser(description="Rebuild radio stations from game data.")
    ap.add_argument("--station", default="")
    ap.add_argument("--minutes", type=float, default=30)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--testvec", action="store_true", help="write gamedata/audio/radio_testvec.json")
    a = ap.parse_args()
    stations, globals_ = load_stations()
    out = cache_dir() / "audio" / "radio.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(manifest(stations, globals_), indent=0))
    news = globals_.get("news", [])
    for s in stations:
        n = {k: len(v) for k, v in s.tracks.items()}
        enc = sum(1 for v in s.tracks.values() for t in v if any(w.encrypted for w in t.waves))
        tot = sum(n.values())
        dj = {k.split(":")[0]: 0 for k in s.dj}
        for k, v in s.dj.items():
            dj[k.split(":")[0]] += len(v)
        win = sum(1 for t in s.tracks.get("music", []) if t.intro)
        print(f"{s.name:22s} wheel {s.wheel:5d} tracks {n} encrypted {enc}/{tot} dj {dj} songs with DJ window {win}")
    print(f"global lists: { {k: len(v) for k, v in globals_.items()} }")
    if a.testvec:
        # schedule test vector for scripts/audio/audio_selftest.gd (same rules + RNG in GDScript)
        from .audio_export import gamedata_audio

        vec = {}
        for s in stations:
            segs = schedule(s, news, a.seed, int(a.minutes * 60000))
            vec[s.key] = [[g.start_ms, g.kind, g.name, g.duration_ms] for g in segs]
        p = gamedata_audio() / "radio_testvec.json"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps({"seed": a.seed, "minutes": a.minutes, "hour": 12, "stations": vec}))
        print(f"written {p}")
    if a.station:
        st = next(s for s in stations if s.key == a.station.lower())
        for seg in schedule(st, news, a.seed, int(a.minutes * 60000)):
            print(f"  {seg.start_ms / 1000:8.1f}s {seg.kind:8s} {seg.duration_ms / 1000:6.1f}s {seg.container} {seg.name}")
    print(f"written {out}")


if __name__ == "__main__":
    _main()
