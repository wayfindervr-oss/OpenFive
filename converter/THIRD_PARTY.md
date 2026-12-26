# Third-party material in `converter/`

## gta-toolkit / RageLib (Neodymium) - MIT

`gta5/_key_hashes.py` contains SHA-1 digests transcribed from
`RageLib.GTA5/Cryptography/GTA5Constants.cs` in
https://github.com/Neodymium146/gta-toolkit. They are digests only (no keys)
and are used to recognise key material in the user's own files. The MIT
notice is reproduced at the top of that module:

```
Copyright(c) 2015 Neodymium

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

The NG round structure (`gta5/keys.py: ng_decrypt`) was reimplemented in
numpy from the behaviour of `GTA5Encryption.cs` in the same project.

## .NET runtime - MIT

`gta5/keys.py: DotNetRandom` reimplements the documented algorithm of
`System.Random(int)` (dotnet/runtime `Random.CompatImpl.cs`, MIT,
(c) .NET Foundation and Contributors). No code copied.

## CodeWalker (dexyfex) - no licence

CodeWalker's repository has no licence file and states its source is
"released for educational purposes only". It was read to learn file layouts
and behaviour, which were reimplemented. No CodeWalker code or data
(including `magic.dat`) is included in this repository.

The peds and traffic step (`gta5/ynd.py`, `gta5/ynv.py`, `gta5/population.py`,
the PSO map reader in `gta5/meta.py`) read CodeWalker's `Resources/Node.cs` and
`Resources/Nav.cs` (both carry an MIT header, (c) 2016 Neodymium),
`FileTypes/YndFile.cs`, `FileTypes/YnvFile.cs`, `World/PopZones.cs`,
`World/Scenarios.cs`, `MetaTypes/MetaXml.cs` and the field names of
`MetaTypes/MetaNames.cs` for structure layouts, flag meanings and field
names; the readers were written from that behaviour, no code copied. The
junction data (11-02: `YndJunction` / `YndJunctionHeightmap`, the junction
refs, `YndNode` / `YndLink` flag names in `FileTypes/YndFile.cs`: the
heightmap's 2 m sample spacing, row order and byte scaling, "cannot go
left", "left turns only" sharing the special type's top bit) was read the
same way; no code copied. The
handful of meta field names we register (`peds.py`, `population.py`) are the
public identifiers the files themselves hash.

The procedural plants step (`gta5/ybn.py parse_ybn_surfaces`,
`gta5/procplants.py`) read `Resources/Bounds.cs` (`BoundGeometry` field order:
vertex colours, materials, material colours, polygon material indices and
their counts; `BoundMaterial_s` bit fields; `BoundMaterialColour`) for the
layout only; the reader was written from that, no code copied.
`procedural.meta` is plain XML in the player's files (field names as stored).

## texture2ddecoder (K0lb3) - MIT

`gta5/ytd.py` calls the `texture2ddecoder` wheel (https://github.com/K0lb3/texture2ddecoder,
MIT licence) at run time to decode BC1/BC3/BC4/BC5/BC6H/BC7 blocks. It is a pip
dependency listed in `requirements.txt`; no code from it is copied into this
repository. BC2 (DXT3) and the uncompressed formats are decoded in our own code.

## Audio (`gta5/audio_*.py`)

* CodeWalker (no licence, read only): `CodeWalker.Core/GameFiles/FileTypes/AwcFile.cs`
  (AWC header, chunk table, chunk types, format / streamformat / markers / granular
  chunks, multichannel block layout, the RSXXTEA variant and where it applies, the
  2048-byte IMA ADPCM frame) and `RelFile.cs` (the .rel container, the dat54 sound
  header bitfield, and the field order of the dat4/10/15/16/22/54/151 object types we
  parse). Layouts were re-expressed as our own field specs and verified on every
  item of the install (a spec must consume each item exactly); no code was copied.
  `PC_AWC_KEY` is not in any public digest list (gta-toolkit has none); see
  `gta5/audio_keys.py` for how the user supplies it.
* dat10 modular synths (`gta5/audio_synth.py`, round 6): the bytecode encoding (header nibbles,
  16-bit parameters, the buffer / register / constant / variable selector byte), the opcode
  numbering and each opcode's DSP as described by CodeWalker's `RelFile.cs` (Dat10Synth) and
  `CodeWalker/Utils/Synthesizer.cs` (no licence, read only, through descriptions; no code
  copied). The interpreter is our own. Round 9 extended it to every opcode but READ_INPUT_BUFFER*:
  the per-opcode instruction sizes (a table of facts about the format) and the opcode behaviours
  were read from the same two files and written anew in Python; where its notes mark a behaviour
  unsure, `audio_synth.py` says what it does instead.
* CollisionMaterialSettings / ShoeAudioSettings / WeatherAudioSettings blob slots (round 6):
  identified from this install's data (the referenced item types over all 408 materials), the
  slot order cross-checked against the field names CodeWalker lists.
* numba (BSD-2), soundfile (BSD-3; ships libsndfile, LGPL-2.1, as a separate DLL) and
  soundcard (BSD-3) are pip dependencies listed in `requirements.txt`; nothing from
  them is copied.
* ITU-R BS.1770-4 (loudness: K-weighting, gating) is a public standard; the filter
  coefficients are computed from its analog prototypes in `audio_capture.py`.
## JPEXS Free Flash Decompiler (jindrapetrik) - GPL-3.0

`gta5/gfx.py` reads Scaleform's extension tags (ExporterInfo, DefineExternalImage2,
DefineExternalGradient, DefineCompactedFont and its glyph edge encoding). Their layouts were
learned by reading https://github.com/jindrapetrik/jpexs-decompiler
(`libsrc/ffdec_lib/src/com/jpexs/decompiler/flash/tags/gfx/*`, `types/gfx/*`, GPL-3.0) and
reimplemented; no code was copied (the edge decoder is a generic little-endian bit-field
reader, not a transcription). The SWF/AVM1 side follows Adobe's public SWF specification.
## alloc8or's gta5-nativedb-data - no licence

https://github.com/alloc8or/gta5-nativedb-data (`natives.json`, the
community native database) gives native names, parameter and return types.
The repository has no licence file, so it is treated like CodeWalker: it is
downloaded into `_tools/cache/nativedb` and read at convert time only; no
part of it is copied into this repository. Converted script packs
(`gamedata/scripts`, gitignored) carry the native names for the user's own
scripts. The native names that appear in our code (the engine's binding
layer) are the identifiers the binding answers to.

* PyAV (BSD-3, bundles FFmpeg, LGPL-2.1) is an optional run-time dependency used only to decode the 8 XMA2 streams of `dlc_vinewood/vw_counterfeit_chips.awc` (`audio_awc.decode_xma2`); nothing is copied.
## godot-cpp (Godot Engine contributors) - MIT

The script VM GDExtension (`scripts/script_vm/native`) and the AVM1 GDExtension (`scripts/ui/as/native`) are built against
https://github.com/godotengine/godot-cpp (MIT licence, (c) the Godot Engine
contributors), cloned into `_tools/godot-cpp` and compiled into the extension
library; its sources are not copied into this repository. The bindings are
generated for the engine's API version (4.7). The MIT notice ships with the
library in godot-cpp's `LICENSE.md`.

Two community crossmap tables (thedroidgeek/gtav-native-crossmap-generator, MIT;
Apex-master/GTA-crossmap-natives, no licence) were evaluated for naming natives and
rejected: they target older builds and match none of this build's hashes. Nothing
from them is used or kept.

- **Cutscene structure names** (`gta5/cutfile.py` CUT_NAMES): the public `rage__cutf*` type and field names as CodeWalker's public source and the community `.cutxml` exports spell them; names only (each checked to hash to a field of this install's schemas), no code.

## Particle effects (`gta5/ptfx*.py`, `scripts/fx/`)

* CodeWalker (read only; `CodeWalker.Core/GameFiles/Resources/Particle.cs` carries an MIT header,
  (c) 2017 Neodymium, "mangled by dex"): the `ptxFxList` root and its three rule dictionaries, the
  `ptxParticleRule` / `ptxEmitterRule` / `ptxEffectRule` / `ptxEventEmitter` / `ptxDomain` /
  `ptxKeyframeProp` / evolution / shader-variable / drawable structures and the 23 behaviour
  layouts, read from its `Read()` methods; `Drawable.cs` for `DrawablePtfx(Dictionary)` (the YDD
  layout + one pointer); `Texture.cs` for the usage-flag field (not an atlas grid). Every offset was
  re-derived from the structure sizes and checked on all 1,240 `.ypt` copies of the install; the
  parser is our own code. The behaviour-type and keyframe-prop identifiers are the public names the
  files hash (`joaat("ptxu_Colour")`, `joaat("ptxu_Colour:m_rgbaMinKFP")`), each verified against the
  data; the shader-variable names are those CodeWalker lists in comments, each checked by hash.
* The sheet grids (`ptxclipregions.dat`) and the ambient table (`entityfx.dat`) are read from the
  player's own files; their column meanings come from the files' own header comments.
* `gta5/ptfx_fxc.py`: the variable-entry layout of a compiled effect's parameter table (type, count,
  slot, group, name, UI name, offset, hash, annotations, default floats) as CodeWalker's public
  `CodeWalker.Core/GameFiles/FileTypes/FxcFile.cs` (`FxcVariable`, `FxcAnnotation`) reads it; our own
  reader, which finds the table by a known variable instead of walking the shader programs. The
  variables' meanings are the shader's own UIName annotations in the player's `ptfx_sprite.fxc`.
* `gta5/ptfx_world.py`: `vfxvehicleinfo.ymt` field names are the public names (as CodeWalker / OpenIV
  print them), matched by their case-sensitive joaat against the file's hashes.

## Snapdragon Game Super Resolution 1 (`scripts/core/shaders/sgsr1.gdshader`, perf round 7)

* Qualcomm's SGSR 1 (https://github.com/SnapdragonStudios/snapdragon-gsr, `sgsr/v1/include/glsl/sgsr1_shader_mobile.frag`),
  BSD-3-Clause: "Copyright (c) 2023, Qualcomm Innovation Center, Inc. All rights reserved." (the LICENSE file; the shader
  file's own header reads 2025). Our port to the Godot shading language keeps the shader's copyright and SPDX header.
  Changes: Godot has no textureGather, so each gather is four texelFetch reads of the same 2x2 footprint in the same
  component order; named uniforms instead of ViewportInfo; OperationMode 1 (RGBA) only. Used by the desktop proxy's
  upscaler comparison (`quest_lod_probe` QC_UPSCALE=sgsr:<scale>); not in the headset frame. The licence's conditions:
  redistributions of source keep the notice, the conditions and the disclaimer (in the BSD-3-Clause text, SPDX id
  above); binaries reproduce them in their documentation; Qualcomm's name is not used to endorse the project.

## Godot Engine 4.7.2 and Vulkan Memory Allocator - MIT (engine patch 0003, memory round 5)

`tools/godot_patches/0003-qc-vma-release-blocks.patch` modifies the official Godot 4.7.2-stable source (MIT,
Copyright (c) 2014-present Godot Engine contributors; (c) 2007-2014 Juan Linietsky, Ariel Manzur) and its bundled
Vulkan Memory Allocator (`thirdparty/vulkan/vk_mem_alloc.h`, MIT, Copyright (c) 2017-2025 Advanced Micro Devices,
Inc.): an allocator flag that frees an empty device-memory block at once, a configurable preferred block size, and
a block-bytes figure (RenderingDevice MEMORY_QC_DEVICE_BLOCKS). The patch is a diff against the release archive
(SHA-512 checked by `tools/godot_patches/build_godot.ps1`); the built engine carries the projects' own MIT notices
(Godot's LICENSE.txt / COPYRIGHT.txt, VMA's header) unchanged. No Godot or VMA source is copied into this repository
beyond the patch's context lines.

Memory round 7 (11-02): `tools/godot_patches/0004-qc-merge-single-light-variants.patch` modifies the same Godot source
(MIT, as above; `servers/rendering/renderer_rd/forward_mobile/render_forward_mobile.cpp`): an option that specializes
one-light draws with the multiple-light pipeline variant. Same terms: a diff against the release archive, context lines
only.

Memory in play (11-11): `tools/godot_patches/0026-qc-merge-single-light-variants.patch` is patch 0004 again, made
against the engine tree as it stands after patches 0003-0025 (0004's own hunks no longer apply there); the same file,
the same change, the same terms.
`tools/godot_patches/0027-qc-skip-multiview-shadow-pipelines.patch` modifies the same file (an option: the multiview
shadow pipelines that no pass binds are not compiled ahead). Same terms: a diff against the tree, context lines only.

Release 0.1 (12-23): `tools/godot_patches/0032-qc-pipeline-cache-size.patch` modifies the same Godot source (MIT, as above;
`drivers/vulkan/rendering_device_driver_vulkan.cpp`): the saved pipeline cache has the length its header states;
`tools/godot_patches/0033-qc-pipeline-cache-no-lock.patch` (`servers/rendering/rendering_device.cpp`): that cache is
measured and copied on a worker thread without the RenderingDevice's lock. Same terms: diffs against the tree, context
lines only.

Release 0.1 (12-24): `tools/godot_patches/0034-qc-dependency-unhook-release.patch`
(`servers/rendering/storage/utilities.cpp`): a freed mesh or material forgets the instances that hold it in release builds
too; `tools/godot_patches/0035-qc-shader-compile-wait-helps.patch` (`core/object/worker_thread_pool.cpp` / `.h`,
`servers/rendering/renderer_rd/shader_rd.cpp`): the thread that waits for a shader's compilation runs it. Same terms:
diffs against the tree, context lines only. The engine asset also holds a Windows editor built from the same source with
our shader patches: it exports the APK, so that the shaders it bakes are those the engine looks for.

Release 0.1 (12-25): `tools/godot_patches/0036-qc-motion-vector-pass.patch`
(`servers/rendering/renderer_rd/forward_mobile/render_forward_mobile.cpp` / `.h`, `scene_shader_forward_mobile.cpp`): the motion-vector
pass uses the eyes' camera; `tools/godot_patches/0037-qc-motion-vector-drawn.patch` (`render_forward_mobile.cpp` / `.h`): an instance's
previous transform is where it was last drawn; `tools/godot_patches/0038-qc-reflections-only-where-seen.patch`
(`servers/rendering/renderer_rd/shaders/forward_mobile/scene_forward_mobile.glsl`): the scene shader doesn't read a reflection where the
result would be multiplied by zero. Same terms: diffs against the tree, context lines only.
