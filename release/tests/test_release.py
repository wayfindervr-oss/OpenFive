"""Release round 1: the pipeline's fingerprints / resume, the game check and the APK allowlist, on synthetic data."""

from __future__ import annotations

import hashlib
import json
import sys
import zipfile
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "release"))
sys.path.insert(0, str(ROOT / "tools"))

import apk_allowlist  # noqa: E402
import game_check  # noqa: E402
import pipeline  # noqa: E402


def make_ctx(tmp: Path, **kw) -> pipeline.Ctx:
    repo = tmp / "proj"
    repo.mkdir(exist_ok=True)
    return pipeline.Ctx(repo=repo, work=None, cache=tmp / "cache", state_path=tmp / "state.json", log_dir=tmp / "logs",
                        py=sys.executable, godot=Path("godot.exe"), jobs=2, bake_jobs=1, build_id=kw.get("build", "b1"))


def spec_for(tmp: Path) -> dict:
    return {"schema": 1, "pack_dir": "build", "steps": [
        {"id": "a", "cwd": "repo", "code": ["code_a.py"], "outputs": ["out/a.txt"],
         "run": [["{py}", "-c", "import pathlib; p=pathlib.Path('out'); p.mkdir(exist_ok=True); (p/'a.txt').write_text('a')"]]},
        {"id": "b", "after": ["a"], "cwd": "repo", "code": ["code_b.py"], "outputs": ["build/b.pck"], "pack": "b.pck",
         "run": [["{py}", "-c", "import pathlib; p=pathlib.Path('build'); p.mkdir(exist_ok=True); (p/'b.pck').write_bytes(b'pck')"]]},
        {"id": "m", "kind": "manifest", "after": ["b"]},
    ]}


def setup(tmp: Path) -> tuple[pipeline.Ctx, dict]:
    ctx = make_ctx(tmp)
    (ctx.repo / "code_a.py").write_text("A = 1\n")
    (ctx.repo / "code_b.py").write_text("B = 1\n")
    spec = spec_for(tmp)
    pipeline._SPEC_CACHE = spec
    return ctx, spec


def status(ctx: pipeline.Ctx, spec: dict) -> dict[str, str]:
    return {s["id"]: st for s, _fp, st in pipeline.statuses(ctx, spec)}


def test_run_then_everything_done(tmp_path: Path) -> None:
    ctx, spec = setup(tmp_path)
    assert pipeline.run(ctx, spec, set(), "", "", set()) == 0
    assert status(ctx, spec) == {"a": "done", "b": "done", "m": "done"}
    man = json.loads((ctx.repo / "build" / "questcity_manifest.json").read_text())
    assert [p["name"] for p in man["packs"]] == ["b.pck"]
    assert man["packs"][0]["sha256"] == hashlib.sha256(b"pck").hexdigest()


def test_code_change_reruns_step_and_dependants(tmp_path: Path) -> None:
    ctx, spec = setup(tmp_path)
    pipeline.run(ctx, spec, set(), "", "", set())
    (ctx.repo / "code_a.py").write_text("A = 2\n")
    assert status(ctx, spec) == {"a": "stale", "b": "stale", "m": "stale"}
    (ctx.repo / "code_a.py").write_text("A = 1\n")
    assert status(ctx, spec)["a"] == "done"
    (ctx.repo / "code_b.py").write_text("B = 2\n")
    assert status(ctx, spec) == {"a": "done", "b": "stale", "m": "stale"}


def test_game_build_change_reruns_all(tmp_path: Path) -> None:
    ctx, spec = setup(tmp_path)
    pipeline.run(ctx, spec, set(), "", "", set())
    ctx.build_id = "b2"
    assert set(status(ctx, spec).values()) == {"stale"}


def test_missing_output_reruns(tmp_path: Path) -> None:
    ctx, spec = setup(tmp_path)
    pipeline.run(ctx, spec, set(), "", "", set())
    (ctx.repo / "out" / "a.txt").unlink()
    assert status(ctx, spec)["a"] == "stale"


def test_failure_stops_and_resume_keeps_finished(tmp_path: Path) -> None:
    ctx, spec = setup(tmp_path)
    spec["steps"][1]["run"] = [["{py}", "-c", "raise SystemExit(3)"]]
    assert pipeline.run(ctx, spec, set(), "", "", set()) == 1
    st = status(ctx, spec)
    assert st["a"] == "done" and st["b"] == "to do"


_CRASH_ONCE = ("import os, pathlib; m=pathlib.Path('tries.txt'); n=int(m.read_text()) if m.exists() else 0; "
               "m.write_text(str(n+1)); p=pathlib.Path('build'); p.mkdir(exist_ok=True); (p/'b.pck').write_bytes(b'pck'); "
               "os._exit({code} if n < {crashes} else 0)")


def test_crash_retries_carry_on(tmp_path: Path) -> None:
    ctx, spec = setup(tmp_path)
    spec["steps"][1]["crash_retries"] = 2
    spec["steps"][1]["run"] = [["{py}", "-c", _CRASH_ONCE.format(code=0xC0000374 - (1 << 32), crashes=2)]]
    assert pipeline.run(ctx, spec, set(), "", "", set()) == 0
    assert (ctx.repo / "tries.txt").read_text() == "3"
    assert status(ctx, spec)["b"] == "done"


def test_crash_retries_run_out_and_plain_errors_do_not_retry(tmp_path: Path) -> None:
    ctx, spec = setup(tmp_path)
    spec["steps"][1]["crash_retries"] = 1
    spec["steps"][1]["run"] = [["{py}", "-c", _CRASH_ONCE.format(code=0xC0000005 - (1 << 32), crashes=5)]]
    assert pipeline.run(ctx, spec, set(), "", "", set()) == 1
    assert (ctx.repo / "tries.txt").read_text() == "2"
    (ctx.repo / "tries.txt").unlink()
    spec["steps"][1]["run"] = [["{py}", "-c", _CRASH_ONCE.format(code=1, crashes=5)]]
    assert pipeline.run(ctx, spec, set(), "", "", set()) == 1
    assert (ctx.repo / "tries.txt").read_text() == "1"


def _write_step(code: str) -> list[list[str]]:
    return [["{py}", "-c", "import pathlib; p=pathlib.Path('build'); p.mkdir(exist_ok=True); " + code]]


def test_empty_output_fails(tmp_path: Path) -> None:
    ctx, spec = setup(tmp_path)
    spec["steps"][1]["run"] = _write_step("(p/'b.pck').write_bytes(b'')")
    assert pipeline.run(ctx, spec, set(), "", "", set()) == 1
    assert status(ctx, spec)["b"] == "to do"


def test_json_min_and_min_bytes_checks(tmp_path: Path) -> None:
    ctx, spec = setup(tmp_path)
    b = spec["steps"][1]
    b["outputs"].append("build/t.json")
    b["check"] = {"json_min": {"build/t.json": {"count": 1, "missions": 1}}}
    b["run"] = _write_step("(p/'b.pck').write_bytes(b'pck'); (p/'t.json').write_text('{\"count\": 0, \"missions\": []}')")
    assert pipeline.run(ctx, spec, set(), "", "", set()) == 1   # the 12-07 flow table: written, but empty
    assert status(ctx, spec)["b"] == "to do"
    b["run"] = _write_step("(p/'b.pck').write_bytes(b'pck'); (p/'t.json').write_text('{\"count\": 3, \"missions\": [1, 2, 3]}')")
    assert pipeline.run(ctx, spec, set(), "", "", set()) == 0
    b["check"] = {"min_bytes": {"build/b.pck": 10}}
    assert pipeline.run(ctx, spec, set(), "", "", {"b"}) == 1
    b["check"] = {"min_files": {"build": 99}}
    assert pipeline.run(ctx, spec, set(), "", "", {"b"}) == 1
    b["check"] = {"min_files": {"build": 2}}
    assert pipeline.run(ctx, spec, set(), "", "", {"b"}) == 0


def test_missing_gdextension_in_any_log_fails(tmp_path: Path) -> None:
    ctx, spec = setup(tmp_path)
    spec["steps"][1]["run"] = _write_step(
        "(p/'b.pck').write_bytes(b'pck'); "
        "print(\"ERROR: GDExtension dynamic library not found: 'res://scripts/script_vm/ysc.gdextension'.\")")
    assert pipeline.run(ctx, spec, set(), "", "", set()) == 1
    assert status(ctx, spec)["b"] == "to do"


def test_list_expansion_and_todo_inputs(tmp_path: Path) -> None:
    ctx, _ = setup(tmp_path)
    (tmp_path / "cache").mkdir()
    (tmp_path / "cache" / "names.txt").write_text("x\n# comment\ny\n")
    assert pipeline.expand(ctx, ["--m", "@list:{cache}/names.txt"]) == ["--m", "x,y"]
    assert pipeline.expand(ctx, ["@args:{cache}/names.txt"]) == ["x", "y"]
    with pytest.raises(pipeline.StepError):
        pipeline.expand(ctx, ["@list:{cache}/missing.txt"])


def test_real_spec_is_a_valid_graph() -> None:
    spec = pipeline.load_spec()
    ids = [s["id"] for s in pipeline.order(spec)]
    assert ids.index("world_base") < ids.index("lod_groups") < ids.index("manifest")
    assert ids.index("import") < ids.index("anims_bin")
    # the composites' models need the mission clips (12-07 clean rebuild: story_layers ran first and exported none)
    assert ids.index("missions") < ids.index("story_layers") and ids.index("ped_clips") < ids.index("story_layers")
    packs = [n for s in spec["steps"] for n in pipeline.pack_names(s)]
    for want in ("questcity_gamedata.pck", "questcity_audio.pck", "questcity_story.pck", "questcity_population.pck",
                 "questcity_weapons.pck", "questcity_anims_bin.pck", "questcity_ui.pck", "questcity_env.pck"):
        assert want in packs
    assert not any("delta" in n for n in packs), "the release builds no development deltas"


# --- game_check ----------------------------------------------------------------------------------------------------

def fake_install(d: Path) -> None:
    (d / "update" / "x64" / "dlcpacks" / "a").mkdir(parents=True)
    (d / "GTA5.exe").write_bytes(b"MZ fake exe")
    (d / "common.rpf").write_bytes(b"RPF7" + b"\0" * 100)
    (d / "x64a.rpf").write_bytes(b"RPF7" + b"\1" * 100)
    (d / "update" / "update.rpf").write_bytes(b"RPF7" + b"\2" * 100)
    (d / "update" / "update2.rpf").write_bytes(b"RPF7" + b"\3" * 100)
    (d / "update" / "x64" / "dlcpacks" / "a" / "dlc.rpf").write_bytes(b"RPF7" + b"\4" * 100)


def test_game_check_known_unknown_mismatch(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    g = tmp_path / "gta"
    fake_install(g)
    row = game_check.measure(g, "steam", "test-build", False)
    table = tmp_path / "builds.json"
    table.write_text(json.dumps({"builds": [row]}))
    monkeypatch.setattr(game_check, "TABLE", table)
    assert game_check.verify(g).status == "known"
    (g / "update" / "x64" / "dlcpacks" / "a" / "dlc.rpf").write_bytes(b"RPF7" + b"\5" * 100)
    r = game_check.verify(g)
    assert r.status == "rpf_mismatch" and any("dlc.rpf" in x for x in r.differing)
    (g / "GTA5.exe").write_bytes(b"MZ other exe")
    assert game_check.verify(g).status == "unknown"
    (g / "x64a.rpf").unlink()
    assert game_check.verify(g).status == "not_legacy"


def test_game_check_ignores_mods_folder(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    g = tmp_path / "gta"
    fake_install(g)
    row = game_check.measure(g, "steam", "t", False)
    table = tmp_path / "builds.json"
    table.write_text(json.dumps({"builds": [row]}))
    monkeypatch.setattr(game_check, "TABLE", table)
    (g / "mods").mkdir()
    (g / "mods" / "x64a.rpf").write_bytes(b"modded")
    r = game_check.verify(g)
    assert r.status == "known" and any("mods/" in n for n in r.notes)


# --- apk_allowlist -------------------------------------------------------------------------------------------------

def fake_project(d: Path) -> None:
    (d / "scripts").mkdir(parents=True)
    (d / "project.godot").write_text("")
    (d / "scripts" / "game.gd").write_text("extends Node\n")
    (d / "scenes").mkdir()
    (d / "scenes" / "main.tscn").write_text("")


def fake_apk(p: Path, extra: list[tuple[str, bytes]]) -> None:
    with zipfile.ZipFile(p, "w") as z:
        for n, b in [("AndroidManifest.xml", b""), ("classes.dex", b""), ("lib/arm64-v8a/libgodot_android.so", b""),
                     ("assets/project.binary", b""), ("assets/scripts/game.gd.remap", b""), ("assets/scripts/game.gdc", b""),
                     ("assets/scenes/main.tscn.remap", b""),
                     ("assets/.godot/exported/1/export-0123456789abcdef0123456789abcdef-main.scn", b"")] + extra:
            z.writestr(n, b)


def test_allowlist_clean(tmp_path: Path) -> None:
    fake_project(tmp_path / "p")
    fake_apk(tmp_path / "a.apk", [])
    assert apk_allowlist.check(tmp_path / "a.apk", tmp_path / "p") == []


@pytest.mark.parametrize("entry", [
    "assets/gamedata/quest/m/u1.res", "assets/scripts/x.ydr", "assets/converter/gta5/keys.py",
    "assets/scripts/unknown.gdc", "lib/arm64-v8a/libsomething.so", "assets/.godot/imported/hills.png-0123456789abcdef0123456789abcdef.ctex",
    "assets/stuff/radio.awc.bin",
])
def test_allowlist_refuses(tmp_path: Path, entry: str) -> None:
    fake_project(tmp_path / "p")
    fake_apk(tmp_path / "a.apk", [(entry, b"x")])
    bad = apk_allowlist.check(tmp_path / "a.apk", tmp_path / "p")
    assert len(bad) == 1 and entry in bad[0]


def test_allowlist_refuses_gamedata_source_in_project(tmp_path: Path) -> None:
    """A file that only exists under the project's gamedata/ does not count as a source."""
    fake_project(tmp_path / "p")
    (tmp_path / "p" / "gamedata").mkdir()
    (tmp_path / "p" / "gamedata" / "hills.png").write_bytes(b"x")
    fake_apk(tmp_path / "a.apk", [("assets/.godot/imported/hills.png-0123456789abcdef0123456789abcdef.ctex", b"x")])
    assert len(apk_allowlist.check(tmp_path / "a.apk", tmp_path / "p")) == 1


# files the engine reads that no build step wrote: the first 0.1 packs shipped without them (12-25)
ENGINE_FILES = {"population": ["gamedata/population/fuel_pumps.json", "gamedata/population/script_scenarios/index.json"],
                "missions": ["gamedata/anims/dam_ko@shot", "gamedata/anims/move_jump"]}


def test_engine_files_are_step_outputs() -> None:
    steps = {s["id"]: s for s in json.loads((ROOT / "release" / "packs.json").read_text(encoding="utf-8"))["steps"]}
    for step, files in ENGINE_FILES.items():
        missing = [f for f in files if f not in steps[step]["outputs"]]
        assert not missing, f"step {step} does not promise {missing}"


def test_engine_clip_dictionaries_are_listed() -> None:
    """The dictionaries the engine names itself, whatever the scripts list, are in the story lists."""
    import re

    import story_assets

    def const(path: str, name: str) -> str:
        src = (ROOT / path).read_text(encoding="utf-8")
        m = re.search(rf'^const {name} := "([^"]+)"', src, re.M)
        assert m, f"{path}: no const {name}"
        return m.group(1)

    for path, name in (("scripts/script_vm/script_combat.gd", "DEATH_DICT"), ("scripts/player/player.gd", "JUMP_DICT")):
        assert const(path, name) in story_assets.ENGINE_ANIMS
