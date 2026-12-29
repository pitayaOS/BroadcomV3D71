# Where some parts come from

Some files of the driver say "SOURCES.md" at their top. They mean this page.

## Files written anew

These files were written anew in December 2026, from a description of what each part has to do and a table of the registers and their bits. Some of those that
they replaced had followed the structure of another open driver for this board.

| Files | What they do |
|---|---|
| `BroadcomV3D71/V3DPower.cpp`, `.h` | Clock, reset line, power and reset of the GPU |
| `BroadcomV3D71/V3DMemoryUnit.cpp`, `.h` | Starts the GPU's memory unit |
| `BroadcomV3D71/V3DFlush.cpp`, `.h` | Makes the memory unit forget old translations |
| `BroadcomV3D71MTLDriver/ProgramsByCircumstances.m`, `.h` | Keeps the programs that a kernel has been compiled to, by the circumstances that they are for |
| `compiler/own_bytes.c`, `own_memory.h`, `own_words.c`, `own_words.h` | A shader's own memory: the bytes of its constants, and values smaller than a word |

`compiler/own_layout.h`, which the last group uses, is not one of these files.

## The kernel extension's numbers

| What | Where from |
|---|---|
| The firmware's requests for the clock (`0x00038001`, `0x00030004`, `0x00038002`, clock 5) | Raspberry Pi, "Mailbox property interface" |
| Registers of the core that the VideoCore IV had too | Broadcom, *VideoCore IV 3D Architecture Reference Guide* |
| Addresses of the registers' blocks in `board/v3d.dtsi` | They agree with the device tree that a Raspberry Pi 5 has under Linux |
| Order of the registers when a job starts, fields of a dispatch and of the copy unit, the bits that tell a bad access | Mesa, see [CREDITS.md](../CREDITS.md) |
| Places and bits of the power, reset and memory unit's registers, and the bits of an entry in the page table | There is no public document of them that we know. They first came from the earlier open driver. What they do was then measured on a V3D 7.1.7 and a V3D 7.1.10, as far as the next table says |

Measured on the chips, with a program that read the registers through a start, resets and bad accesses:

| | V3D 7.1.7 | V3D 7.1.10 |
|---|---|---|
| After the reset command the word goes through `0x20b` and `0x200` to 0, all within a microsecond | yes | yes |
| The same with a job that hangs | yes, from `0x200` | yes, from `0x200` |
| After a reset the memory unit is off | yes | yes |
| With all seven settings for bad accesses, a read without a valid entry and a write to a page that may only be read are told, and neither reaches the page | yes | yes |
| The two commands that empty the memory unit's caches are no longer seen in the registers at the first look after them | yes | yes |

## Reasons for the order of steps

- **Power**: the clock comes first, as logic that is reset needs one; then the reset line, then the power, then the reset, which is always done, so that no
  setting of an earlier user is left. A step is over when two looks, at least 10 µs apart, find the same word at rest: the word is 0 once on its way, so one
  look proves nothing.
- **Memory unit**: table, spare page and cache are set before the unit is switched on, as it may read all of them from then on. The settings for bad accesses
  go into the same write as the switch. On an error the unit stays on, as every access would go past the table without it.
- **Forgetting translations**: the cache of the table's words is emptied first and the translations second. The other way round, a new translation could be
  made of an old word.
- **Constants and small values in a shader**: numbers go into the program or into the thread's scratch memory, whichever cost less in counts of instructions
  and memory requests with Mesa's compiler.
- **Programs of a kernel**: the last answer is compared first, and threads that want the same new program wait for one compilation.

The GPU's sign that it is still forgetting translations was never seen. That it does not go on too early was tested apart, on both chips: an entry was changed,
forgotten and used at once, 20,000 times on a V3D 7.1.7 and more than 100,000 times on a V3D 7.1.10, and the old page was never found; without forgetting it was found 100 of 100
times. In two runs on the V3D 7.1.10, while the system was starting beside the test, three jobs were given up
after a tenth of a second; such jobs took up to 47 ms then, with this forgetting and without it.
