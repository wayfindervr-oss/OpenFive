"""The conversion pipeline: runs release/packs.json's steps in order, with fingerprints, resume and checks.

    python -I release/pipeline.py plan    [--optional]                 # what is done / stale / to do, and the time
    python -I release/pipeline.py run     [--optional] [--only a,b] [--from id] [--until id] [--force id,...] [--dry-run]
    python -I release/pipeline.py manifest                             # (re)hash the packs into the manifest

A step is skipped when its fingerprint matches the state file and its outputs are still there. The fingerprint is
SHA-256 over: the step's definition, the contents of its 'code' files, the game build id, and the fingerprints of
the steps it comes after. So a code change re-runs that step and everything after it, a game update re-runs
everything, and a crash re-runs only the step that did not finish (docs/RELEASE_DESIGN.md sections 5 and 7).

Runs in the project the converter writes into (this checkout, or the work folder's copy). Roots: GQAV_WORK (tools,
cache, logs, state), GTA5_DIR (the install, read only). Without GQAV_WORK the state and logs go to build/ and the
cache to _tools/cache, as for the lead's checkout.
"""

from __future__ import annotations

import argparse
import ctypes
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
sys.path.insert(0, str(REPO / "converter"))
from gta5 import paths  # noqa: E402

SPEC = HERE / "packs.json"
MIN_FREE_GB = 20


@dataclass
class Ctx:
    repo: Path
    work: Path | None
    cache: Path
    state_path: Path
    log_dir: Path
    py: str
    godot: Path
    jobs: int
    bake_jobs: int
    build_id: str
    optional: bool = False
    dry_run: bool = False
    out: list[str] = field(default_factory=list)

    def subst(self, s: str) -> str:
        return (s.replace("{py}", self.py).replace("{godot}", str(self.godot)).replace("{jobs}", str(self.jobs))
                .replace("{bake_jobs}", str(self.bake_jobs)).replace("{repo}", str(self.repo))
                .replace("{work}", str(self.work or "")).replace("{cache}", self.cache.as_posix()))

    def path(self, s: str) -> Path:
        p = Path(self.subst(s))
        return p if p.is_absolute() else self.repo / p


def total_ram_gb() -> float:
    if os.name != "nt":
        return 0.0

    class MS(ctypes.Structure):
        _fields_ = [("dwLength", ctypes.c_ulong), ("dwMemoryLoad", ctypes.c_ulong), ("ullTotalPhys", ctypes.c_ulonglong),
                    ("ullAvailPhys", ctypes.c_ulonglong), ("ullTotalPageFile", ctypes.c_ulonglong),
                    ("ullAvailPageFile", ctypes.c_ulonglong), ("ullTotalVirtual", ctypes.c_ulonglong),
                    ("ullAvailVirtual", ctypes.c_ulonglong), ("ullAvailExtendedVirtual", ctypes.c_ulonglong)]
    m = MS()
    m.dwLength = ctypes.sizeof(MS)
    ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m))
    return m.ullTotalPhys / 2**30


def default_jobs() -> tuple[int, int]:
    """(jobs, bake_jobs): the lead's 16-thread / 63 GB machine ran --jobs 10 --bake-jobs 6."""
    cpu = os.cpu_count() or 4
    ram = total_ram_gb()
    jobs = max(1, min(10, cpu - 2))
    bake = 6 if ram >= 56 else 4 if ram >= 30 else 2 if ram >= 15 else 1
    return jobs, min(bake, jobs)


def load_spec(path: Path = SPEC) -> dict:
    spec = json.loads(path.read_text(encoding="utf-8"))
    ids = [s["id"] for s in spec["steps"]]
    if len(ids) != len(set(ids)):
        raise SystemExit("packs.json: duplicate step ids")
    known = set(ids)
    for s in spec["steps"]:
        for d in s.get("after", []):
            if d not in known:
                raise SystemExit(f"packs.json: step {s['id']} comes after unknown step {d}")
    return spec


def order(spec: dict) -> list[dict]:
    """Topological order, stable in file order."""
    by = {s["id"]: s for s in spec["steps"]}
    done: list[str] = []
    seen: set[str] = set()

    def visit(i: str, stack: tuple[str, ...]) -> None:
        if i in seen:
            return
        if i in stack:
            raise SystemExit(f"packs.json: a cycle through {' -> '.join(stack + (i,))}")
        for d in by[i].get("after", []):
            visit(d, stack + (i,))
        seen.add(i)
        done.append(i)

    for s in spec["steps"]:
        visit(s["id"], ())
    return [by[i] for i in done]


def code_files(ctx: Ctx, step: dict) -> list[Path]:
    out: list[Path] = []
    for pat in step.get("code", []):
        hits = sorted(glob.glob(str(ctx.repo / pat)))
        out += [Path(h) for h in hits if Path(h).is_file()]
    return out


def fingerprint(ctx: Ctx, step: dict, parents: dict[str, str]) -> str:
    h = hashlib.sha256()
    h.update(json.dumps({k: step[k] for k in sorted(step) if k not in ("note", "est_minutes", "slow", "validated")},
                        sort_keys=True).encode())
    h.update(ctx.build_id.encode())
    for f in code_files(ctx, step):
        h.update(f.relative_to(ctx.repo).as_posix().encode())
        h.update(hashlib.sha256(f.read_bytes()).digest())
    for d in step.get("after", []):
        h.update(parents.get(d, "missing").encode())
    return h.hexdigest()


def load_state(ctx: Ctx) -> dict:
    if ctx.state_path.is_file():
        return json.loads(ctx.state_path.read_text(encoding="utf-8"))
    return {"schema": 1, "steps": {}}


def save_state(ctx: Ctx, st: dict) -> None:
    ctx.state_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = ctx.state_path.with_suffix(".part")
    tmp.write_text(json.dumps(st, indent=1), encoding="utf-8")
    os.replace(tmp, ctx.state_path)


def outputs_of(ctx: Ctx, step: dict) -> list[Path]:
    return [ctx.path(o) for o in step.get("outputs", [])] + [ctx.path(o) for o in step.get("requires", [])]


def outputs_ok(ctx: Ctx, step: dict, rec: dict) -> bool:
    sizes = rec.get("outputs", {})
    for p in outputs_of(ctx, step):
        if not p.exists():
            return False
        if p.is_file() and str(p) in sizes and sizes[str(p)] != p.stat().st_size:
            return False
    return True


def expand(ctx: Ctx, argv: list[str]) -> list[str]:
    """{...} substitution; '@list:<file>' -> the file's lines joined by commas, '@args:<file>' -> one arg per line."""
    out: list[str] = []
    for a in argv:
        a = ctx.subst(a)
        for tag, join in (("@list:", True), ("@args:", False)):
            if a.startswith(tag):
                f = ctx.path(a[len(tag):])
                if not f.is_file():
                    raise StepError(f"input list {f} does not exist (a TODO in packs.json: see the step's note)")
                lines = [x.strip() for x in f.read_text(encoding="utf-8").splitlines() if x.strip() and not x.startswith("#")]
                out += [",".join(lines)] if join else lines
                break
        else:
            out.append(a)
    if out and out[0] == "godot":
        out = [str(ctx.godot), "--headless", "--path", str(ctx.repo)] + out[1:]
    return out


class StepError(RuntimeError):
    pass


def _register_converter(ctx: Ctx) -> None:
    """The wizard's embeddable Python has a ._pth file, which makes it ignore PYTHONPATH and the working folder, so
    `python -m gta5.x` from converter/ finds no gta5. A .pth file in its site-packages (read even under -I) puts the
    project's converter/ on sys.path instead."""
    exe = Path(sys.executable)
    if not list(exe.parent.glob("python*._pth")):
        return
    site = exe.parent / "Lib" / "site-packages"
    site.mkdir(parents=True, exist_ok=True)
    pth = site / "openfive_converter.pth"
    want = str((ctx.repo / "converter").resolve()) + "\n"
    if not pth.exists() or pth.read_text(encoding="utf-8") != want:
        pth.write_text(want, encoding="utf-8")


def run_step(ctx: Ctx, step: dict) -> None:
    kind = step.get("kind", "run")
    if kind == "check":
        missing = [str(p) for p in outputs_of(ctx, step) if not p.exists()]
        if missing:
            raise StepError("missing: " + ", ".join(missing) + (f" ({step['note']})" if step.get("note") else ""))
        return
    if kind == "manifest":
        if not ctx.dry_run:
            write_manifest(ctx, load_spec_cached())
        return
    cwd = ctx.repo / "converter" if step.get("cwd") == "converter" else ctx.repo
    ctx.log_dir.mkdir(parents=True, exist_ok=True)
    log = ctx.log_dir / f"{step['id']}.log"
    env = dict(os.environ)
    if ctx.work:
        env["GQAV_WORK"] = str(ctx.work)
        for k in ("TEMP", "TMP"):
            env[k] = str(ctx.work / "tmp")
        env["NUMBA_CACHE_DIR"] = str(ctx.work / "tmp" / "numba")
        (ctx.work / "tmp").mkdir(parents=True, exist_ok=True)
    env["PYTHONPATH"] = str(ctx.repo / "converter")
    if not ctx.dry_run:
        _register_converter(ctx)
        log.write_text(f"# {step['id']} {time.strftime('%Y-%m-%d %H:%M:%S')}\n", encoding="utf-8")
    for argv in step.get("run", []):
        cmd = expand(ctx, argv)
        line = " ".join(f'"{c}"' if " " in c else c for c in cmd)
        ctx.out.append(line)
        print(f"  $ {line}", flush=True)
        if ctx.dry_run:
            continue
        if "--script" in cmd and not (ctx.repo / ".godot" / "global_script_class_cache.cfg").exists():
            # a fresh project has no class_name index yet, so --script runs fail to parse (ScriptHost not declared);
            # one editor import builds it (before the import step, little game data is there to import)
            imp = [str(ctx.godot), "--headless", "--path", str(ctx.repo), "--import"]
            with open(log, "a", encoding="utf-8", errors="replace") as f:
                f.write("$ " + " ".join(imp) + "\n")
                f.flush()
                subprocess.run(imp, cwd=ctx.repo, env=env, stdout=f, stderr=subprocess.STDOUT)
            if not (ctx.repo / ".godot" / "global_script_class_cache.cfg").exists():
                raise StepError(f"the editor import did not build the script class index (log {log})")
        # crash_retries: a step whose tool can crash part-way and resume (Godot's --import keeps every file it finished:
        # .import / .md5) runs again after a crash (a Windows exception code, or a signal elsewhere), up to N times.
        # 12-08 / 12-09: stock 4.7.2 crashed twice in the mass texture reimport (0xc0000005, then heap corruption
        # 0xc0000374) at different files, so it is not our data.
        tries = 1 + int(step.get("crash_retries", 0))
        for attempt in range(1, tries + 1):
            with open(log, "a", encoding="utf-8", errors="replace") as f:
                f.write(f"$ {line}\n")
                f.flush()
                r = subprocess.run(cmd, cwd=cwd, env=env, stdout=f, stderr=subprocess.STDOUT)
            crashed = r.returncode < 0 or (r.returncode & 0xFFFFFFFF) >= 0xC0000000
            if r.returncode == 0 or not crashed or attempt == tries:
                break
            print(f"[pipeline] {step['id']}: the tool crashed (exit 0x{r.returncode & 0xFFFFFFFF:08x}); "
                  f"running it again, it carries on where it stopped (try {attempt + 1} of {tries})", flush=True)
        if r.returncode != 0:
            raise StepError(f"exit {r.returncode}: {line} (log {log})")
    if not ctx.dry_run:
        check_log(log, step.get("check") or {})
        if step.get("pack_from"):   # a builder that writes its pack elsewhere (lod_groups: build/lod_groups/)
            src, dst = ctx.path(step["pack_from"]), ctx.repo / "build" / pack_names(step)[0]
            if src != dst and src.is_file():
                os.replace(src, dst)   # one file, same volume (both under the project)
        for p in outputs_of(ctx, step):
            if not p.exists():
                raise StepError(f"the step finished but {p} does not exist")
            if p.is_file() and p.stat().st_size == 0:
                raise StepError(f"the step finished but {p} is empty")
        check_outputs(ctx, step.get("check") or {})


# Every step's log: a Godot run (a 'godot' command, or one a converter starts) that could not load one of our
# GDExtensions ran on fallbacks or not at all: the 12-07 clean rebuild's flow_table ran without libysc (it was only
# copied into the project by the APK step) and wrote an empty mission table that the steps after it took as data.
ALWAYS_ABSENT = [r"GDExtension dynamic library not found: '[^']*'"]


def check_log(log: Path, chk: dict) -> None:
    text = log.read_text(encoding="utf-8", errors="replace") if log.is_file() else ""
    for pat in ALWAYS_ABSENT + list(chk.get("log_absent", [])):
        m = re.search(pat, text)
        if m:
            raise StepError(f"check failed: '{m.group(0)}' in {log}")
    for pat in chk.get("log_present", []):
        if not re.search(pat, text):
            raise StepError(f"check failed: no '{pat}' in {log}")


def _count(v: object) -> float:
    if isinstance(v, bool):
        return float(v)
    if isinstance(v, (int, float)):
        return float(v)
    if isinstance(v, (list, dict, str)):
        return float(len(v))
    return 0.0


def check_outputs(ctx: Ctx, chk: dict) -> None:
    """'min_bytes': {file: n} (the file at least n bytes); 'json_min': {file: {key: n}} (the JSON's top-level key, a
    number or the length of a list / object, at least n; key "" = the document itself); 'min_files': {dir: n} (at
    least n files below the folder). An output that exists but holds nothing fails the step instead of passing as data."""
    for f, n in chk.get("min_bytes", {}).items():
        p = ctx.path(f)
        size = p.stat().st_size if p.is_file() else -1
        if size < int(n):
            raise StepError(f"check failed: {p} is {size} bytes (at least {n} expected)")
    for f, keys in chk.get("json_min", {}).items():
        p = ctx.path(f)
        try:
            doc = json.loads(p.read_text(encoding="utf-8"))
        except (OSError, ValueError) as e:
            raise StepError(f"check failed: {p} is not readable JSON ({e})") from e
        for k, n in keys.items():
            v = doc if k == "" else doc.get(k) if isinstance(doc, dict) else None
            if _count(v) < float(n):
                raise StepError(f"check failed: {p} '{k or '(document)'}' holds {_count(v):g} (at least {n} expected)")
    for d, n in chk.get("min_files", {}).items():
        p = ctx.path(d)
        have = sum(1 for x in p.rglob("*") if x.is_file()) if p.is_dir() else 0
        if have < int(n):
            raise StepError(f"check failed: {p} holds {have} files (at least {n} expected)")


_SPEC_CACHE: dict | None = None


def load_spec_cached() -> dict:
    global _SPEC_CACHE
    if _SPEC_CACHE is None:
        _SPEC_CACHE = load_spec()
    return _SPEC_CACHE


def pack_names(step: dict) -> list[str]:
    p = step.get("pack")
    return [] if not p else [p] if isinstance(p, str) else list(p)


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(8 << 20), b""):
            h.update(b)
    return h.hexdigest()


def write_manifest(ctx: Ctx, spec: dict) -> Path:
    st = load_state(ctx)
    packs = []
    for step in order(spec):
        if step.get("optional") and not ctx.optional:
            continue
        for name in pack_names(step):
            p = ctx.repo / spec.get("pack_dir", "build") / name
            if not p.is_file():
                continue
            packs.append({"name": name, "size": p.stat().st_size, "sha256": sha256_file(p), "step": step["id"],
                          "fingerprint": st["steps"].get(step["id"], {}).get("fingerprint", ""),
                          "order": step.get("pack_order", 50), "optional": bool(step.get("optional"))})
    packs.sort(key=lambda x: (x["order"], x["name"]))
    man = {"schema": 1, "build_id": ctx.build_id, "written": time.strftime("%Y-%m-%dT%H:%M:%S"), "packs": packs}
    out = ctx.repo / spec.get("pack_dir", "build") / "questcity_manifest.json"
    out.write_text(json.dumps(man, indent=1), encoding="utf-8")
    print(f"[pipeline] manifest: {len(packs)} packs, {sum(p['size'] for p in packs) / 1e9:.2f} GB -> {out}")
    return out


def free_gb(p: Path) -> float:
    import shutil
    q = p
    while not q.exists():
        q = q.parent
    return shutil.disk_usage(q).free / 1e9


def keep_awake(on: bool) -> None:
    if os.name == "nt":
        ES_CONTINUOUS, ES_SYSTEM_REQUIRED = 0x80000000, 0x00000001
        ctypes.windll.kernel32.SetThreadExecutionState(ES_CONTINUOUS | (ES_SYSTEM_REQUIRED if on else 0))


def below_normal() -> None:
    if os.name == "nt":
        ctypes.windll.kernel32.SetPriorityClass(ctypes.windll.kernel32.GetCurrentProcess(), 0x00004000)


def _pid_alive(pid: int) -> bool:
    """True if a process with this id is still running (a stopped or killed run leaves its lock behind)."""
    if os.name == "nt":
        import ctypes
        k32 = ctypes.windll.kernel32
        h = k32.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
        if not h:
            return k32.GetLastError() == 5  # access denied: it exists
        code = ctypes.c_ulong()
        ok = k32.GetExitCodeProcess(h, ctypes.byref(code))
        k32.CloseHandle(h)
        return bool(ok) and code.value == 259  # STILL_ACTIVE
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


class Lock:
    def __init__(self, path: Path) -> None:
        self.path = path

    def __enter__(self) -> "Lock":
        self.path.parent.mkdir(parents=True, exist_ok=True)
        try:
            fd = os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        except FileExistsError:
            try:
                holder = int(self.path.read_text(encoding="utf-8").strip() or "0")
            except (OSError, ValueError):
                holder = 0
            if holder and _pid_alive(holder):
                raise SystemExit(f"[pipeline] another run (pid {holder}) holds {self.path} (delete it if no pipeline is running)")
            print(f"[pipeline] {self.path} was left by a run that is no longer running (pid {holder}): taking it over")
            self.path.unlink(missing_ok=True)
            fd = os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        os.write(fd, str(os.getpid()).encode())
        os.close(fd)
        return self

    def __exit__(self, *exc: object) -> None:
        self.path.unlink(missing_ok=True)


def statuses(ctx: Ctx, spec: dict) -> list[tuple[dict, str, str]]:
    st = load_state(ctx)
    fps: dict[str, str] = {}
    rows = []
    for step in order(spec):
        fp = fingerprint(ctx, step, fps)
        fps[step["id"]] = fp
        if step.get("optional") and not ctx.optional:
            rows.append((step, fp, "skipped (optional)"))
            continue
        rec = st["steps"].get(step["id"])
        if rec and rec.get("fingerprint") == fp and rec.get("finished") and outputs_ok(ctx, step, rec):
            rows.append((step, fp, "done"))
        elif rec and rec.get("finished"):
            rows.append((step, fp, "stale"))
        else:
            rows.append((step, fp, "to do"))
    return rows


def plan(ctx: Ctx, spec: dict) -> int:
    total = 0
    for step, _fp, s in statuses(ctx, spec):
        est = step.get("est_minutes", 0)
        if s in ("stale", "to do"):
            total += est
        flag = "" if step.get("validated", True) else "  [not yet validated]"
        print(f"  {step['id']:<15} {s:<19} ~{est:>4} min{'  slow' if step.get('slow') else ''}{flag}")
    print(f"[pipeline] left: ~{total / 60:.1f} h (estimates from the lead's 16-thread / 63 GB machine)")
    return 0


def run(ctx: Ctx, spec: dict, only: set[str], start: str, until: str, force: set[str]) -> int:
    st = load_state(ctx)
    rows = statuses(ctx, spec)
    ids = [r[0]["id"] for r in rows]
    for name in (start, until):
        if name and name not in ids:
            raise SystemExit(f"[pipeline] unknown step {name}")
    lo = ids.index(start) if start else 0
    hi = ids.index(until) if until else len(ids) - 1
    if ctx.work is None and os.environ.get("GQAV_REPO") and Path(os.environ["GQAV_REPO"]).resolve() != ctx.repo:
        raise SystemExit(f"[pipeline] GQAV_REPO={os.environ['GQAV_REPO']} but this pipeline belongs to {ctx.repo}")
    keep_awake(True)
    below_normal()
    t_all = time.time()
    try:
        for i, (step, fp, s) in enumerate(rows):
            sid = step["id"]
            if i < lo or i > hi or (only and sid not in only) or s.startswith("skipped"):
                continue
            if s == "done" and sid not in force:
                print(f"[pipeline] {sid}: done (fingerprint unchanged)")
                continue
            if not ctx.dry_run and step.get("slow") and free_gb(ctx.repo) < MIN_FREE_GB:
                raise SystemExit(f"[pipeline] {sid}: under {MIN_FREE_GB} GB free on the work drive; stopped before it")
            print(f"[pipeline] {sid}: {s} -> running (~{step.get('est_minutes', 0)} min)", flush=True)
            t0 = time.time()
            if not ctx.dry_run:
                st["steps"][sid] = {"fingerprint": fp, "finished": False, "started": time.strftime("%Y-%m-%dT%H:%M:%S")}
                save_state(ctx, st)
            try:
                run_step(ctx, step)
            except StepError as e:
                if ctx.dry_run:
                    print(f"[pipeline] {sid}: would stop here: {e}")
                    continue
                print(f"[pipeline] {sid}: FAILED: {e}")
                print("[pipeline] fix the cause and run again: finished steps are kept, this one starts over")
                return 1
            if not ctx.dry_run:
                st["steps"][sid] = {"fingerprint": fp, "finished": True, "seconds": round(time.time() - t0),
                                    "ended": time.strftime("%Y-%m-%dT%H:%M:%S"),
                                    "outputs": {str(p): p.stat().st_size for p in outputs_of(ctx, step) if p.is_file()}}
                save_state(ctx, st)
            print(f"[pipeline] {sid}: ok ({time.time() - t0:.0f} s)")
    finally:
        keep_awake(False)
    print(f"[pipeline] finished in {(time.time() - t_all) / 60:.1f} min")
    return 0


def make_ctx(a: argparse.Namespace) -> Ctx:
    work = paths.work_dir()
    jobs, bake = default_jobs()
    state_root = work if work else REPO / "build"
    build_id = os.environ.get("GQAV_BUILD_ID", "")
    gs = state_root / "game.json"
    if not build_id and gs.is_file():
        build_id = json.loads(gs.read_text(encoding="utf-8-sig")).get("build", "")
    return Ctx(repo=REPO, work=work, cache=paths.cache_dir(), state_path=state_root / "pipeline_state.json",
               log_dir=(work / "logs") if work else REPO / "build" / "pipeline_logs", py=sys.executable,
               godot=paths.godot_exe(), jobs=a.jobs or jobs, bake_jobs=a.bake_jobs or bake, build_id=build_id or "unknown",
               optional=a.optional, dry_run=getattr(a, "dry_run", False))


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("cmd", choices=["plan", "run", "manifest"])
    ap.add_argument("--optional", action="store_true", help="also the optional-mode packs (online map extras)")
    ap.add_argument("--only", default="")
    ap.add_argument("--from", dest="start", default="")
    ap.add_argument("--until", default="")
    ap.add_argument("--force", default="", help="re-run these steps even if done")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--jobs", type=int, default=0)
    ap.add_argument("--bake-jobs", type=int, default=0)
    ap.add_argument("--spec", type=Path, default=SPEC)
    a = ap.parse_args(argv)
    global _SPEC_CACHE
    _SPEC_CACHE = spec = load_spec(a.spec)
    ctx = make_ctx(a)
    print(f"[pipeline] project {ctx.repo}  work {ctx.work or '(none: developer checkout)'}  cache {ctx.cache}")
    print(f"[pipeline] game build {ctx.build_id}  jobs {ctx.jobs}  bake jobs {ctx.bake_jobs}")
    if a.cmd == "plan":
        return plan(ctx, spec)
    if a.cmd == "manifest":
        write_manifest(ctx, spec)
        return 0
    split = lambda s: {x.strip() for x in s.split(",") if x.strip()}  # noqa: E731
    if ctx.dry_run:
        return run(ctx, spec, split(a.only), a.start, a.until, split(a.force))
    with Lock(ctx.state_path.with_name("pipeline.lock")):
        return run(ctx, spec, split(a.only), a.start, a.until, split(a.force))


if __name__ == "__main__":
    sys.exit(main())
