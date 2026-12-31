// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* softgpu.h: a V3D 7.1 in software for tests: it runs the jobs that the plug-in gives the kext, whole passes and dispatches, on the memory of this
 * process. See softgpu.c. */
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include "BroadcomV3D71Interface.h"

/* `bytes` of this process from `host` on are at `address` for the GPU; host NULL: nothing is there any more. Both on pages of 16 KB */
void softgpu_map(uint32_t address, void *host, uint64_t bytes);
/* For memory that the processor's caches may have: a bit for each line of 64 bytes, set in `clean` by whoever has it written out before a job; the tiles that a job stores set those in `wrote`. NULL: no such memory
 * there any more */
void softgpu_lines(uint32_t address, uint8_t *clean, uint8_t *wrote, uint64_t bytes);
/* Whether a tile since the last call was loaded from such a line that was not clean, or stored there, and which was the first */
bool softgpu_unclean(uint32_t *address);
/* false: `why` says what the job has that this GPU does not know, or what it did wrong. One job at a time */
bool softgpu_draw(const struct BroadcomV3D71Draw *draw, char *why, size_t room);
/* Not NULL: between the two halves of a pass, when the tiles' lists begin with the command that returns (18) where nothing was sorted into a tile, and with another where something was, as a V3D 7.1.7's
 * do. Returns where the renderer's list ends then; 0: there is nothing to render */
extern uint32_t (*softgpu_between)(const struct BroadcomV3D71Draw *draw);
bool softgpu_compute(const uint32_t cfg[7], char *why, size_t room);
bool softgpu_move(const struct BroadcomV3D71Move *move, char *why, size_t room);
/* 7.1.<patch>: 7 unless said, or 10, whose records of pipelines have their fields in other places */
void softgpu_revision(int patch);

/* From softgpu_watch() on what a job reads or writes is remembered as it was. softgpu_watched() tells it page by page, as it was and as it is, and ends that */
void softgpu_watch(void);
void softgpu_watched(void (*tell)(void *with, uint32_t address, const uint8_t *before, const uint8_t *after, uint32_t bytes), void *with);
/* And before that ends: lines that say what the job has written there: pictures of which format, and what the words of buffers are. tools/visit compares by them */
void softgpu_told(FILE *to);
