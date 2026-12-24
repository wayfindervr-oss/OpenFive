"""props/index.json: merged under a lock, never a stale copy written back (missions round 22).

Synthetic only: a fake converter stands in for the game's drawables."""

from __future__ import annotations

import json
import os
import threading
import time
from pathlib import Path

import export_mission as em


def _fake_convert(calls: list[str] | None = None, delay: float = 0.0):
    def convert(name: str) -> tuple[bytes, dict]:
        if calls is not None:
            calls.append(name)
        if delay:
            time.sleep(delay)
        if name.startswith("bad"):
            raise KeyError(name)
        return b"glTF" + name.encode(), {"glb": f"{name}.glb", "triangles": len(name), "missing_textures": [],
                                          "bb_min": [0, 0, 0], "bb_max": [1, 1, 1], "lod_dist": 100.0,
                                          "source": ["synthetic"], "lights": []}
    return convert


def _index(out: Path) -> dict:
    return json.loads((out / "index.json").read_text())


def test_merge_keeps_entries_written_meanwhile(tmp_path: Path) -> None:
    idx = tmp_path / "index.json"
    em.merge_index(idx, {"a": {"glb": "a.glb"}})
    # another exporter's entry lands after this one started: the merge re-reads, so both stay
    em.merge_index(idx, {"b": {"glb": "b.glb"}})
    em.merge_index(idx, {"a": {"glb": "a.glb", "triangles": 3}})
    got = json.loads(idx.read_text())
    assert list(got) == ["a", "b"] and got["a"]["triangles"] == 3
    assert not idx.with_name("index.json.lock").exists()
    assert not list(tmp_path.glob("*.tmp"))


def test_two_exporters_at_once_lose_nothing(tmp_path: Path) -> None:
    # the old export_props read the index at start and wrote it back at the end: run two batches
    # concurrently, each slow per prop, and every prop must end up indexed
    a = [f"prop_a{i}" for i in range(6)]
    b = [f"prop_b{i}" for i in range(6)]
    ts = [threading.Thread(target=em.export_props, args=(m, tmp_path, _fake_convert(delay=0.01))) for m in (a, b)]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    assert sorted(_index(tmp_path)) == sorted(a + b)
    assert em.unindexed_props(tmp_path) == []


def test_export_writes_glb_and_entry_failures_skipped(tmp_path: Path) -> None:
    rep = em.export_props(["bad_one", "prop_x"], tmp_path, _fake_convert())
    assert "error" in rep["bad_one"] and rep["prop_x"]["triangles"] == len("prop_x")
    assert (tmp_path / "prop_x.glb").read_bytes() == b"glTFprop_x"
    assert list(_index(tmp_path)) == ["prop_x"]


def test_reindex_fills_only_missing(tmp_path: Path) -> None:
    for n in ("p1", "p2", "p3"):
        (tmp_path / f"{n}.glb").write_bytes(b"old")
    (tmp_path / "p1_tex.png").write_bytes(b"")  # textures beside the glb are not props
    (tmp_path / "index.json").write_text(json.dumps({"p1": {"glb": "p1.glb", "triangles": 7}}))
    assert em.unindexed_props(tmp_path) == ["p2", "p3"]
    calls: list[str] = []
    em.reindex_props(tmp_path, _fake_convert(calls))
    assert calls == ["p2", "p3"]
    got = _index(tmp_path)
    assert sorted(got) == ["p1", "p2", "p3"] and got["p1"]["triangles"] == 7
    assert em.reindex_props(tmp_path, _fake_convert(calls)) == {} and calls == ["p2", "p3"]


def test_stale_lock_taken_over(tmp_path: Path) -> None:
    idx = tmp_path / "index.json"
    lock = idx.with_name("index.json.lock")
    lock.write_text("999999")
    old = time.time() - 3600
    os.utime(lock, (old, old))
    em.merge_index(idx, {"a": {}})
    assert "a" in json.loads(idx.read_text()) and not lock.exists()


def test_held_lock_times_out(tmp_path: Path) -> None:
    idx = tmp_path / "index.json"
    idx.with_name("index.json.lock").write_text("1")
    try:
        with em.IndexLock(idx, timeout_s=0.2):
            raise AssertionError("lock taken while held")
    except TimeoutError:
        pass
