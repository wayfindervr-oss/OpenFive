"""Brings a Godot source tree back to the stock release source, keeping its build products (memory round 5).

A tree seeded from an earlier custom build (build_godot.ps1 -Seed: its compiled objects make the next build
incremental) still carries that build's edits. Every file of the stock tree is copied over the target where the
bytes differ (or it is missing); source files the stock tree does not have (an earlier patch's new shader, say) are
removed with their generated headers. SCons then rebuilds what changed. Exit 1 if the tree still differs.

    python sync_stock.py <stock tree> <target tree>
"""
from __future__ import annotations

import shutil
import sys
from pathlib import Path

SRC_EXT = {".cpp", ".h", ".c", ".hpp", ".inc", ".glsl", ".py", ".java", ".kt", ".gradle", ".kts", ".xml", ".json"}
BUILD_DIRS = {"bin", ".scons_cache", "build", ".gradle", ".cxx", "__pycache__"}
GEN = (".gen.h", ".gen.cpp", ".gen.inc", ".gen.glsl")


def is_build_product(rel: Path) -> bool:
    return any(p in BUILD_DIRS for p in rel.parts[:-1]) or rel.name.endswith(GEN) or rel.name.startswith(".sconsign")


def sync(stock: Path, target: Path) -> tuple[int, int, int]:
    copied = removed = checked = 0
    stock_files: set[str] = set()
    for s in stock.rglob("*"):
        if not s.is_file():
            continue
        rel = s.relative_to(stock)
        stock_files.add(rel.as_posix())
        t = target / rel
        checked += 1
        if not t.is_file() or t.stat().st_size != s.stat().st_size or t.read_bytes() != s.read_bytes():
            t.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(s, t)
            copied += 1
            print(f"[sync_stock] restored {rel.as_posix()}")
    for t in target.rglob("*"):
        if not t.is_file():
            continue
        rel = t.relative_to(target)
        if rel.as_posix() in stock_files or is_build_product(rel) or t.suffix not in SRC_EXT:
            continue
        if any(p.startswith(".") for p in rel.parts):
            continue
        for g in [t] + [t.with_name(t.name + e) for e in GEN]:
            if g.is_file():
                g.unlink()
                removed += 1
                print(f"[sync_stock] removed {g.relative_to(target).as_posix()} (not in the stock source)")
    return checked, copied, removed


def differs(stock: Path, target: Path) -> int:
    n = 0
    for s in stock.rglob("*"):
        if s.is_file():
            t = target / s.relative_to(stock)
            if not t.is_file() or t.read_bytes() != s.read_bytes():
                n += 1
    return n


def main(argv: list[str]) -> int:
    stock, target = Path(argv[1]), Path(argv[2])
    if not (stock / "SConstruct").is_file() or not (target / "SConstruct").is_file():
        print("[sync_stock] need two Godot source trees")
        return 1
    checked, copied, removed = sync(stock, target)
    left = differs(stock, target)
    print(f"[sync_stock] {checked} stock files checked, {copied} restored, {removed} extra source files removed; {left} still differ")
    return 0 if left == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
