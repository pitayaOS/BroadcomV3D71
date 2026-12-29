// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// bounded <GB for one process> <GB for all> <command>...: runs the command and ends it, with all that it has started, when one of its processes or all together have more memory than
// allowed (macOS's own count, "footprint": also what is compressed or swapped). Exit code 137 then, and a line says who it was. macOS holds no such limit itself (ulimit -v does nothing).
#include <libproc.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
static pid_t mine[4096]; static int count;
static void below(pid_t p) {
	pid_t c[1024]; const int n = proc_listchildpids(p, c, sizeof(c));
	for (int k = 0; k < n && count < 4096; k++) { mine[count++] = c[k]; below(c[k]); }
}
static pid_t child;
static void pass(int s) { if (child > 0) { kill(child, s); } }
int main(int argc, char **argv) {
	if (argc < 4) { fprintf(stderr, "bounded <GB for one> <GB for all> <command>...\n"); return 2; }
	const double one = atof(argv[1]), all = atof(argv[2]);
	child = fork();
	if (child == 0) { execvp(argv[3], argv + 3); perror(argv[3]); _exit(127); }
	signal(SIGTERM, pass); signal(SIGINT, pass); signal(SIGHUP, pass);
	double most = 0;
	for (;;) {
		int status; const pid_t r = waitpid(child, &status, WNOHANG);
		if (r == child) {
			if (getenv("BOUNDED_SAY")) { fprintf(stderr, "bounded: at most %.2f GB\n", most); }
			return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
		}
		count = 0; mine[count++] = child; below(child);
		double sum = 0, worst = 0; pid_t who = 0;
		for (int k = 0; k < count; k++) {
			struct rusage_info_v0 u;
			if (proc_pid_rusage(mine[k], RUSAGE_INFO_V0, (rusage_info_t *)&u) != 0) { continue; }
			const double g = u.ri_phys_footprint / 1073741824.0; sum += g; if (g > worst) { worst = g; who = mine[k]; }
		}
		if (sum > most) { most = sum; }
		if (worst > one || sum > all) {
			char name[256] = ""; proc_name(who, name, sizeof(name));
			fprintf(stderr, "bounded: ENDED: %s (%d) has %.1f GB, all have %.1f GB; allowed are %.0f and %.0f\n", name, who, worst, sum, one, all);
			for (int k = 0; k < count; k++) { kill(mine[k], SIGSTOP); }
			for (int k = count - 1; k >= 0; k--) { kill(mine[k], SIGKILL); }
			waitpid(child, &status, 0); return 137;
		}
		usleep(200000);
	}
}
