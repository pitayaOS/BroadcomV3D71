# Changes

## Version 63, 28 December 2026

What is new since the version published on 27 December 2026.

### Less work for the GPU

- Drawings that go into one picture one after the other are given to the GPU as one job where nobody reads the picture in between, or only a part that is known. The picture then goes through memory once.
- The copy of a picture from which the GPU samples is written only if somebody samples it.
- A film's matrix and colour curves, the same in each picture, are put into the shader as constants.
- A film of 8 bits no longer makes the GPU load the pixels that it covers.

Measured on a V3D 7.1.10 at 3840 x 2160, milliseconds of the GPU for each picture of a film over the whole screen:

| Film | A state between the two versions | Version 63 |
|---|---|---|
| 1280 x 720, 8 bits | 19.5 | 13.4 to 13.5 |
| 1920 x 1080, 8 bits | 19.7 | 14.2 to 15.1 |
| 3840 x 2160, 10 bits | 28.6 to 31.0 | 22.5 to 23.7 |

The start arguments `v3djoined=0`, `v3dwaits=0`, `v3dcopied=0`, `v3dframe=0` and `v3dknown=0` turn single parts of this off, to find out which one is to blame if something looks wrong.

### Repairs

- Corners of windows, and other small pictures, could be empty after the copy for sampling had been given back.
- Memory of heaps that several textures or buffers share: what was written through one is seen through the other.
- Barriers inside a pass: what an earlier draw reads is no longer changed by a later one that writes there.
- A list of commands without memory ends with an error that the program is told, not with a fault of the GPU.
- The depth that a fragment function gives is kept between 0 and 1.
- A window no longer gives a program the pictures of another program that had the window before.
- An error that the GPU tells late is no longer charged to the next job.

### Metal

The device stays **Metal 2**. It supports parts of Metal 3 and 4 and answers questions about single features truthfully, but never says that it is a Metal 3 or Metal 4 GPU.
Ray tracing is not planned: the chip has no unit for it.

### Tests

About 60 new test tools, most of them in `tools/series.sh`. They make all their pictures and films themselves.

### Not tested

- **V3D 7.1.7**: version 63 has run only on one Raspberry Pi 5 with a V3D 7.1.10.
- **Long use**: it has run for hours, not for weeks.
- **The loading of a film of 8 bits**: its repair was seen in software only. The films above did not have the fault.
- **OpenGL ES, tile shaders and copies by the GPU's copy unit**: in software only. The last two are off.
- **Updates of macOS**: only macOS 26.5 (build 25F71) has been tried.
- **Large apps and games**: small test programs, the desktop, Safari and films were tried, no list of apps.

### Known

- A drawing that hangs the GPU can hold it up for twice the time limit if it was joined with others.
- With `v3dperf=2` and a kernel that writes its log to a serial line, drawing stops for 0.1 to 0.2 s every five seconds.
