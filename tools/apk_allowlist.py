"""Release round 1 (11-08): the APK may carry no game data. Every zip entry must be on an allowlist.

    python -I tools/apk_allowlist.py --apk build/QuestCity.apk --project <the project the APK was exported from>

Allowed:
* Android / Gradle plumbing: AndroidManifest.xml, resources.arsc, classes*.dex, DebugProbesKt.bin, META-INF/,
  res/, kotlin/;
* lib/arm64-v8a/: the engine, the OpenXR loader and vendors plugin, and our two GDExtensions, by name;
* assets/: Godot's export forms of files that exist in the project outside the folders that hold converted data:
  ``<path>.remap`` and ``<path>.gdc`` (for ``<path>.gd``) and plain copies (shaders, .gdextension, json, cfg),
  Godot's own caches (``.godot/shader_cache``, ``uid_cache.bin``, ``global_script_class_cache.cfg``,
  ``extension_list.cfg``, ``project.binary``, ``_cl_``, ``assets.sparsepck``), exported scenes /
  resources (``.godot/exported/<n>/export-<md5>-<name>.scn|res``) and imports (``.godot/imported/<file>-<md5>.*``)
  whose source name exists in the project, and the shader baker's generated ``shader_bake/`` scene.

Refused whatever else holds: a path segment that names a data folder (gamedata, converter, build, bar, captures,
progress, _tools), a GTA V file extension, an asset entry over 16 MB, and anything not accounted for above.
Exit code 0 = clean, 1 = violations (printed), 2 = usage error.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
import zipfile
from pathlib import Path, PurePosixPath

DATA_DIRS = {"gamedata", "converter", "build", "bar", "captures", "progress", "_tools", "design"}
GAME_EXT = {
    ".rpf", ".ydr", ".ydd", ".yft", ".ytd", ".ybn", ".ymap", ".ytyp", ".ymt", ".ymf", ".ycd", ".yed", ".ynd",
    ".ynv", ".ypt", ".yvr", ".ywr", ".ysc", ".gxt2", ".awc", ".rel", ".nametable", ".gfx", ".cut", ".ypdb", ".yld",
    ".ysi", ".mrf", ".fxc", ".pso", ".rbf",
}
LIBS = {
    "libgodot_android.so", "libc++_shared.so", "libopenxr_loader.so", "libgodotopenxrvendors.so",
    "libysc.android.template_release.arm64.so", "libavm1.android.template_release.arm64.so",
}
TOP_EXACT = {"AndroidManifest.xml", "resources.arsc", "DebugProbesKt.bin", "kotlin-tooling-metadata.json",
             "assets/dexopt/baseline.prof", "assets/dexopt/baseline.profm"}
TOP_PREFIX = ("META-INF/", "res/", "kotlin/")
GODOT_EXACT = {
    "assets/project.binary", "assets/_cl_", "assets/assets.sparsepck", "assets/.godot/extension_list.cfg",
    "assets/.godot/global_script_class_cache.cfg", "assets/.godot/uid_cache.bin",
}
GENERATED_PREFIX = ("assets/shader_bake/",)   # gen_bake_scene.gd's output (gitignored /shader_bake/)
GENERATED_EXPORTS = {"bake_materials"}          # the same scene, exported (converter/godot/gen_bake_scene.gd)
MAX_ASSET = 16 * 1024 * 1024
EXPORTED = re.compile(r"^assets/\.godot/exported/\d+/export-[0-9a-f]{32}-(.+)\.(scn|res)$")
IMPORTED = re.compile(r"^assets/\.godot/imported/(.+)-[0-9a-f]{32}\.[^/]+$")


def project_names(project: Path) -> tuple[set[str], set[str]]:
    """(relative posix paths, file names) of the project's files outside the data folders."""
    rels: set[str] = set()
    names: set[str] = set()
    for root, dirs, files in os.walk(project):   # never follows links or junctions
        r = Path(root)
        top = r == project
        dirs[:] = [d for d in dirs if not d.startswith(".") and not (r / d).is_symlink() and not os.path.isjunction(r / d)
                   and not (top and (d in DATA_DIRS or d == "android"))]
        for f in files:
            rel = (r / f).relative_to(project).as_posix()
            if top and f.startswith("."):
                continue
            rels.add(rel)
            names.add(f)
    return rels, names


def check(apk: Path, project: Path) -> list[str]:
    rels, names = project_names(project)
    bad: list[str] = []
    with zipfile.ZipFile(apk) as z:
        for info in z.infolist():
            n = info.filename
            if n.endswith("/"):
                continue
            pp = PurePosixPath(n)
            low = n.lower()
            if any(seg in DATA_DIRS for seg in pp.parts[1:] if pp.parts[0] == "assets"):
                bad.append(f"data folder: {n}")
                continue
            if any(low.endswith(e) or (e + ".") in low for e in GAME_EXT):
                bad.append(f"game file extension: {n}")
                continue
            if n in TOP_EXACT or n.startswith(TOP_PREFIX) or re.fullmatch(r"classes\d*\.dex", n):
                continue
            if n.startswith("lib/"):
                if pp.parent.as_posix() == "lib/arm64-v8a" and pp.name in LIBS:
                    continue
                bad.append(f"unknown native library: {n}")
                continue
            if not n.startswith("assets/"):
                bad.append(f"unknown top-level entry: {n}")
                continue
            if info.file_size > MAX_ASSET:
                bad.append(f"asset over 16 MB ({info.file_size} bytes): {n}")
                continue
            if n in GODOT_EXACT or n.startswith(GENERATED_PREFIX):
                continue
            if n.startswith("assets/.godot/shader_cache/") and n.endswith(".cache"):
                continue
            m = EXPORTED.match(n) or IMPORTED.match(n)
            if m:
                src = m.group(1)
                if src in GENERATED_EXPORTS or any(x in names for x in (src, src + ".tscn", src + ".tres", src + ".scn", src + ".res")):
                    continue
                bad.append(f"exported / imported resource with no source in the project: {n}")
                continue
            rel = n[len("assets/"):]
            if rel.endswith(".remap"):
                rel = rel[: -len(".remap")]
            elif rel.endswith(".gdc"):
                rel = rel[: -len(".gdc")] + ".gd"
            if rel in rels:
                continue
            bad.append(f"no source in the project: {n}")
    return bad


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--apk", required=True, type=Path)
    ap.add_argument("--project", required=True, type=Path, help="the project the APK was exported from")
    a = ap.parse_args(argv)
    if not a.apk.is_file() or not (a.project / "project.godot").is_file():
        print(f"[apk_allowlist] usage: no APK at {a.apk} or no project.godot in {a.project}")
        return 2
    bad = check(a.apk, a.project)
    with zipfile.ZipFile(a.apk) as z:
        total = sum(1 for i in z.infolist() if not i.filename.endswith("/"))
    for b in bad[:200]:
        print(f"[apk_allowlist] {b}")
    if len(bad) > 200:
        print(f"[apk_allowlist] ... and {len(bad) - 200} more")
    print(f"[apk_allowlist] {total} entries, {len(bad)} outside the allowlist")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
