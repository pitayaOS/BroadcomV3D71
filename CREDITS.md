# Credits

The driver is under the [Apache License 2.0](LICENSE), but for the parts named here.

What the driver knows about the hardware comes from the sources below and from measurements on two Raspberry Pi 5, with a V3D 7.1.7 and a V3D 7.1.10. Some values, limits and ideas first came from an earlier driver for this board. The values were then measured on those two chips, as far as [SOURCES.md](Documents/SOURCES.md) says.

## Mesa

[Mesa](https://mesa3d.org) 26.3.2. The files and parts below are from Mesa or follow it, under the MIT licence, whose text is at the end of this section.

| Here | From | Copyright |
|---|---|---|
| `BroadcomV3D71MTLDriver/mesa/cle/v3d_packet_helpers.h`, `BroadcomV3D71MTLDriver/mesa/util/bitpack_helpers.h` | Mesa's files of the same names, unchanged | © 2016 Intel Corporation |
| `BroadcomV3D71MTLDriver/mesa/cle/v3d_packet_v71_pack.h`: how the GPU's commands are packed | Made by Mesa's `src/broadcom/cle/gen_pack_header.py` from its `v3d_packet.xml`, unchanged | © 2016 Intel Corporation, © 2016 Broadcom |
| `compiler/mesa.patch`: changes to Mesa's compiler | The lines of Mesa's in it are under the licence of the file that they are from; so are the changes | © 2014-2019 Broadcom, © 2010-2018 Intel Corporation, © 2014 Connor Abbott, © 2015 Thomas Helland, © 2015, 2016 Red Hat, © 2018, 2019, 2023 Valve Corporation, © 2021, 2026 Raspberry Pi Ltd, © 2025 Igalia S.L. |
| `compiler/target.h`, `shaders/common.h`: what the compiler is told about this GPU | Nearly the tables of `src/gallium/drivers/v3d/v3d_screen.c` and `src/broadcom/common/v3d_device_info.c` | © 2014-2017 Broadcom, © 2016 Broadcom, © 2012 Rob Clark |
| `compiler/pipeline.c`, `compiler/pipeline.h`: keys, shader records and the words of a dispatch | Follow `v3d_program.c` and `v3dx_draw.c` in `src/gallium/drivers/v3d`, and `src/broadcom/common/v3d_csd.h` | © 2014-2017 Broadcom, © 2023 Raspberry Pi Ltd |
| The command lists, the textures' layout, formats and records in `BroadcomV3D71MTLDriver/`, and `shaders/triangle.c` | Follow Mesa's driver for OpenGL, `src/gallium/drivers/v3d`, and `src/broadcom/common`; reading single samples follows `src/broadcom/compiler/v3d_nir_lower_txf_ms.c` | © 2014-2019 Broadcom, © 2015 Broadcom, © 2021, 2022 Raspberry Pi Ltd, © 2012 Rob Clark |
| Some choices in the command lists and the textures' records | Follow Mesa's driver for Vulkan, `src/broadcom/vulkan` | © 2019, 2020, 2021 Raspberry Pi Ltd |
| `BroadcomV3D71MTLDriver/BroadcomV3D71Covered.c`: how the GPU's instructions are packed | `src/broadcom/qpu/qpu_pack.c` | © 2016 Broadcom |
| `BroadcomV3D71/V3DGPU.cpp`: the order in which a job is started and the caches are emptied after it | Follows Mesa's simulator, `src/broadcom/simulator/v3dx_simulator.c` | © 2014-2017 Broadcom |
| `BroadcomV3D71/V3DIdentity.cpp`: the fields that say what the GPU has | `src/broadcom/common/v3d_device_info.c` | © 2016 Broadcom |
| `BroadcomV3D71/V3DCopy.cpp`: the fields of the copy unit's registers | `src/broadcom/common/v3d_tfu.h` and `src/gallium/drivers/v3d/v3dx_tfu.c` | © 2021, 2022 Raspberry Pi Ltd |
| Tests: `tools/soft/softgpu.c`, `tools/soft/blocks.c`, `tools/calls.m`, `tests/Model.cpp`, `tools/gpu-linux.py` (where a pixel or a sample lies in memory), `tools/qpu-run.c` and `tools/fours.m` (where a pixel's samples lie) | Follow `src/broadcom/common/v3d_tiling.c`, `src/broadcom/compiler/nir_to_vir.c`, `src/gallium/drivers/v3d/v3d_context.c` and files named above | © 2014-2017 Broadcom, © 2016 Broadcom |

Some tools are built together with Mesa's source, which `tools/shaders.sh` fetches; it is not in this repository.

The plug-in that `tools/build-plugin.sh` builds has Mesa's compiler for this GPU in it. The script puts the notices of all of Mesa's files that were built in into the bundle, as `Contents/Resources/LICENSE-Mesa.txt` (`tools/notices.py`). Nearly all are under the MIT licence; a few are under the Apache, BSD, Boost or SGI Free Software B licence or in the public domain. The hash BLAKE3 in it is in the public domain (CC0 1.0) or under the Apache License 2.0, as one chooses.

```
Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice (including the next
paragraph) shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
IN THE SOFTWARE.
```

## LLVM

The built plug-in has parts of [LLVM](https://llvm.org) in it, which read Metal's compiled functions. LLVM is under the Apache License 2.0 with the LLVM exceptions; its library of regular expressions (Copyright 1992, 1993, 1994 Henry Spencer, Copyright (c) 1994 The Regents of the University of California) and its hash xxHash (Copyright (C) 2012-2023 Yann Collet) are under BSD licences, and its conversion of Unicode text (Copyright © 1991-2015 Unicode, Inc.) is under Unicode's. The build script puts all these notices into the bundle, as `Contents/Resources/LICENSE-LLVM.txt`. No file of LLVM's is in this repository.

## Linux

`tools/gpu-linux.py` and `tools/visit/visit-linux.py`, test tools that run jobs on a Pi under Linux, use the structures and numbers of Linux's public interface to this GPU, `include/uapi/drm/v3d_drm.h` (Copyright © 2014-2018 Broadcom) and `drm.h` (Copyright 1999 Precision Insight, Inc., Copyright 2000 VA Linux Systems, Inc.), which are under the MIT licence above.

## Documents

- Broadcom, *VideoCore IV 3D Architecture Reference Guide* (VideoCoreIV-AG100-R, 2013): registers of an older V3D that this one still has, such as the one that empties the caches of the slices (`V3D_SLCACTL`, table 72) and the control lists' status.
- Raspberry Pi, *Mailbox property interface*, in the wiki of the firmware's repository: how the firmware is asked for the GPU's clock.
- Khronos, *Data Format Specification* 1.3, and OpenGL's extension `KHR_texture_compression_astc_hdr`: the texture formats ASTC and PVRTC, which `BroadcomV3D71ASTC.c` and `BroadcomV3D71PVRTC.c` unpack, with the tables that the texts define, such as ASTC's of block modes.
