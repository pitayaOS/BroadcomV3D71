// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* pixels.c: whether the plug-in reads out of an instruction what Mesa's unpacker does, as far as a pass that need not load its tiles depends on it (BroadcomV3D71PixelsOf: does
 * it leave samples out, does it read the tile), and for draws that go through windows (BroadcomV3D71AsksItsGroup). For random words, half of which have a register of the tile where one half of them writes. tools/pixels.sh builds and runs it. */
#include <stdio.h>
#include <stdlib.h>
#include "broadcom/common/v3d_device_info.h"
#include "broadcom/qpu/qpu_instr.h"
#include "BroadcomV3D71Covered.h"

static const struct v3d_device_info device = { .ver = 71, .rev = 10, .qpu_count = 12 };

static bool of_tile(bool magic, enum v3d_qpu_waddr to)
{
	return magic && (to == V3D_QPU_WADDR_TLB || to == V3D_QPU_WADDR_TLBU);
}

int main(int argc, char **argv)
{
	const long words = argc > 1 ? atol(argv[1]) : 20000000;
	uint64_t seed = 0x9e3779b97f4a7c15;
	long read = 0, wrong = 0, found[4] = { 0 }, beside = 0, asks = 0;
	for (long n = 0; n < words; n++) {
		seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17;
		uint64_t word = seed * 0x2545f4914f6cdd1d;
		if (n & 1) { /* the tile's two registers: 7 and 8, with the bit that says that it is none of the file's */
			const int at = n & 2 ? 32 : 38;
			word = (word & ~(63ull << at)) | (uint64_t)(7 + (n >> 2 & 1)) << at | 1ull << (n & 2 ? 44 : 45);
		}
		struct v3d_qpu_instr i;
		if (!v3d_qpu_instr_unpack(&device, word, &i) || i.type != V3D_QPU_INSTR_TYPE_ALU || v3d_qpu_reads_vpm(&i)) /* (a vertex program's, whose bit for such a register says something else) */
			continue;
		read++;
		const bool adds = v3d_qpu_add_op_has_dst(i.alu.add.op) && of_tile(i.alu.add.magic_write, i.alu.add.waddr);
		const bool multiplies = v3d_qpu_mul_op_has_dst(i.alu.mul.op) && of_tile(i.alu.mul.magic_write, i.alu.mul.waddr);
		const bool some = (adds && i.flags.ac != V3D_QPU_COND_NONE) || (multiplies && i.flags.mc != V3D_QPU_COND_NONE);
		const int is = (some || i.alu.add.op == V3D_QPU_A_SETMSF ? kBroadcomV3D71DropsSamples : 0) | (i.sig.ldtlb || i.sig.ldtlbu ? kBroadcomV3D71ReadsTile : 0);
		const int said = BroadcomV3D71PixelsOf(&word, 1);
		/* a half that writes no register may still name the tile: to say more there costs a load and no pixel */
		const bool idle = (!v3d_qpu_add_op_has_dst(i.alu.add.op) || !v3d_qpu_mul_op_has_dst(i.alu.mul.op)) && (said & ~is) == kBroadcomV3D71DropsSamples && (is & ~said) == 0;
		found[is]++;
		beside += !some && (adds || multiplies) && (i.flags.ac != V3D_QPU_COND_NONE || i.flags.mc != V3D_QPU_COND_NONE);
		bool group;
		switch (i.alu.add.op) {
		case V3D_QPU_A_EIDX: case V3D_QPU_A_BALLOT: case V3D_QPU_A_BCASTF: case V3D_QPU_A_ALLEQ: case V3D_QPU_A_ALLFEQ: case V3D_QPU_A_SHUFFLE: group = true; break;
		default: group = false;
		}
		asks += group;
		if (group != BroadcomV3D71AsksItsGroup(&word, 1) && wrong++ < 5)
			printf("pixels: FAILED: %016llx: whether it asks for its group is %d\n", (unsigned long long)word, group);
		if (said != is && !idle && wrong++ < 5)
			printf("pixels: FAILED: %016llx is %d and not %d\n", (unsigned long long)word, is, said);
	}
	printf("pixels: %ld instructions: %ld leave samples out, %ld read the tile, %ld do both; %ld write it whole beside a half with a condition; %ld ask for others of their group; %ld wrong\n",
	       read, found[1], found[2], found[3], beside, asks, wrong);
	return wrong != 0 || found[1] < 1000 || found[2] < 1000 || beside < 1000 || asks < 1000;
}
