# NOTICE

**OpenFive**: Copyright (c) 2026 OpenFive contributors. MIT licence (see LICENSE).

## Not affiliated

OpenFive is an independent, unofficial project. It is not affiliated with, endorsed, sponsored or approved by
Rockstar Games or Take-Two Interactive Software, Inc. Grand Theft Auto, Grand Theft Auto V and related marks are
trademarks of Take-Two Interactive Software, Inc. They are used here only to say which game OpenFive works with.

## No game data

This repository contains no Rockstar Games data: no game files, models, textures, text, audio, scripts or encryption
keys, and no data converted from them. To use OpenFive you must own a legitimate PC copy of Grand Theft Auto V and
build the app yourself from your own installation.

* File formats are implemented from public documentation and public community sources (see
  `converter/THIRD_PARTY.md`).
* The decryption keys are never distributed. They are found in the player's own running copy of the game by matching
  publicly documented SHA-1 fingerprints. They are kept only in the player's work folder.
* Converted data is for your personal use on your own devices. Don't share the converted packs, APKs that contain
  them, or key files.

## Story mode only

OpenFive plays the single-player story mode. It does not connect to GTA Online or Rockstar's online services, and it
must not be used with them. The key step refuses to run while BattlEye is running.

## Third-party software

* Godot Engine 4.7.2 (MIT) and the engine patches in `tools/godot_patches/` (diffs against Godot, MIT), including
  Vulkan Memory Allocator (MIT).
* godot-cpp (MIT), for the GDExtensions built from `scripts/script_vm/native/` and `scripts/ui/as/native/`.
* godot_openxr_vendors 5.1.0 (MIT; its Khronos OpenXR loader is Apache-2.0 and its Meta parts are under the Oculus SDK
  License). It is **not** in this repository: the wizard downloads it from its GitHub release and checks its SHA-256.
* gta-toolkit / RageLib (MIT): SHA-1 digests used to recognise key material.
* .NET runtime (MIT): the documented System.Random algorithm, reimplemented.
* Snapdragon Game Super Resolution 1 (BSD-3-Clause): a port of its shader.
* Sources that were read but not copied, and data downloaded at convert time and never shipped (for example alloc8or's
  native database), are listed in `converter/THIRD_PARTY.md`.

The full licence texts are in THIRD_PARTY_NOTICES.md.
