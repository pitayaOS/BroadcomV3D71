// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* job.c: job [--told <file>] <memory file> <job file>...: runs jobs that tools/soft/soft.m wrote (V3DSOFTJOBS) on the V3D in software, in memory that lies in a file and begins at the GPU's address 0.
 * tools/visit/visit-linux.py --pretend uses it in the place of a GPU, to see that a job's file has all that the job needs.
 * --told: into this file come the lines "picture" and "numbers" that say what the last job wrote (tools/visit/again.py) */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include "../soft/softgpu.h"

int main(int argc, char **argv)
{
	const char *told = NULL;
	if (argc > 2 && strcmp(argv[1], "--told") == 0) { told = argv[2]; argv += 2; argc -= 2; }
	struct stat s;
	const int f = argc < 3 ? -1 : open(argv[1], O_RDWR);
	if (f < 0 || fstat(f, &s) != 0) { fprintf(stderr, "job <memory file> <job file>...\n"); return 2; }
	uint8_t *memory = mmap(NULL, (size_t)s.st_size, PROT_READ | PROT_WRITE, MAP_SHARED, f, 0);
	if (memory == MAP_FAILED) { perror(argv[1]); return 2; }
	softgpu_map(0, memory, (uint64_t)s.st_size);
	for (int i = 2; i < argc; i++) {
		FILE *in = fopen(argv[i], "r");
		if (in == NULL) { perror(argv[i]); return 2; }
		struct BroadcomV3D71Draw d = { 0 }; uint32_t c[7]; int patch; bool computes = false, begun = false;
		char *line = NULL; size_t room = 0;
		while (getline(&line, &room, in) > 0) {
			if (sscanf(line, "# gpu 7.1.%d", &patch) == 1) softgpu_revision(patch);
			else if (!begun && line[0] != '#') begun = sscanf(line, "%x %x %x %x", &d.binStart, &d.binEnd, &d.renderStart, &d.renderEnd) == 4;
			else if (sscanf(line, "compute %x %x %x %x %x %x %x", c, c + 1, c + 2, c + 3, c + 4, c + 5, c + 6) == 7) computes = true;
			else sscanf(line, "tiles %x %x %x", &d.tileState, &d.tileLists, &d.tileListsBytes);
		}
		free(line); fclose(in);
		char why[400] = "";
		if (told != NULL) softgpu_watch();
		if (!begun || !(computes ? softgpu_compute(c, why, sizeof(why)) : softgpu_draw(&d, why, sizeof(why)))) { fprintf(stderr, "%s: %s\n", argv[i], begun ? why : "no job in it"); return 1; }
	}
	if (told != NULL) { FILE *to = fopen(told, "w"); if (to == NULL) { perror(told); return 2; } softgpu_told(to); if (fclose(to) != 0) return 2; }
	return munmap(memory, (size_t)s.st_size) != 0;
}
