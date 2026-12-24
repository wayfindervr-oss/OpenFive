"""Default locations: the user's GTA V install (read-only), our tools and our cache.

Three roots, all optional (release round 1, docs/RELEASE_DESIGN.md section 4.4):

* ``GTA5_DIR``   the player's GTA V install (read-only). No default; the release wizard always sets it.
* ``GQAV_WORK``  the release work folder (tools, cache). Unset (the lead's checkout): ``<repo>/_tools`` and
                 ``<repo>/_tools/cache`` exactly as before.
* ``GQAV_REPO``  the Godot project the converter writes into. The converter always writes next to its own code
                 (``REPO_ROOT``, the checkout this file is in); the wizard runs a copy of the repo inside the work
                 folder, so the variable is only checked against ``REPO_ROOT`` (a mismatch is reported by the
                 pipeline, never silently followed).

``QUESTCITY_CACHE`` (a worktree pointing at the main checkout's cache) keeps its old meaning and wins for
``cache_dir()``. ``QC_GODOT`` keeps its old meaning and wins for ``godot_exe()``.
"""

from __future__ import annotations

import os
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

# No default: GTA5_DIR (the release wizard sets it from the game check).
DEFAULT_GTA5_DIR = ""

GODOT_NAME = "Godot_v4.7.2-stable_win64_console.exe"


def work_dir() -> Path | None:
    """The release work folder (GQAV_WORK), or None in a developer checkout."""
    w = os.environ.get("GQAV_WORK", "").strip()
    return Path(w) if w else None


def tools_dir() -> Path:
    """Python, Godot, JDK, the Android SDK: <work>/tools, else <repo>/_tools."""
    w = work_dir()
    return w / "tools" if w else REPO_ROOT / "_tools"


def gta5_dir() -> Path:
    return Path(os.environ.get("GTA5_DIR") or DEFAULT_GTA5_DIR)


def cache_dir() -> Path:
    """Gitignored cache for keys, name dictionaries and reports."""
    env = os.environ.get("QUESTCITY_CACHE")
    if env:
        return Path(env)
    w = work_dir()
    return w / "cache" if w else REPO_ROOT / "_tools" / "cache"


def build_cache_dir() -> Path:
    """Large intermediates of the pack builders (quest_build, cloth backups): <work>/cache, else <repo>/_tools/cache.

    Deliberately ignores QUESTCITY_CACHE: a worktree that borrows the main checkout's name caches must not write
    its mesh intermediates into the main checkout's quest_build (the behaviour before this function existed)."""
    w = work_dir()
    return w / "cache" if w else REPO_ROOT / "_tools" / "cache"


def godot_exe() -> Path:
    """The stock Godot 4.7.2 editor (console build) that imports, bakes and packs."""
    env = os.environ.get("QC_GODOT")
    if env:
        return Path(env)
    return tools_dir() / "godot" / GODOT_NAME


def install_present() -> bool:
    d = gta5_dir()
    return (d / "GTA5.exe").is_file() and (d / "common.rpf").is_file()
