// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  again.h
//
//  For programs that try one thing after the other, by names in their arguments: <program> <folder or file> <name>... The one that ends the program (a failed assertion of a framework,
//  most often), or that takes too long, is told in the error output, and the program begins again with those after it. Call againAfter() once, before anything that takes memory or makes
//  threads, and set `s_now`, the place of the name that is tried; alarm() starts the time of each.
//
//  The process that was started looks on, and a child of it tries the names; where one of them ends the child the next child goes on. No process begins anew in its own place, by an exec:
//  macOS has that wait until every other thread has run once more, to end, and nothing can end the process meanwhile. Metal has a thread at QOS_CLASS_BACKGROUND, for its statistics of
//  each command queue, and while all processors are busy such a thread may wait for its turn for minutes: eight tests stood for 350 s.
//
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
static char **s_arguments;
static volatile int s_now;
static volatile pid_t s_child;
enum { kSaysNow = 57 }; // the child's end of a pipe: at which name it has ended

/// (Only what may be called in a signal's handler)
static void nextPlease(int which)
{
    const char *const why = which == SIGALRM ? ": took too long\n" : ": ended the program\n";
    const int now = s_now;
    write(STDERR_FILENO, s_arguments[now], strlen(s_arguments[now]));
    write(STDERR_FILENO, why, strlen(why));
    write(kSaysNow, &now, sizeof(now));
    _exit(1);
}

static void endsBoth(int which)
{
    kill(s_child, SIGKILL);
    _exit(128 + which);
}

/// Comes back in the child alone. V3DDEBUG=1: there is none, and nothing is caught, for a debugger
static void againAfter(char **arguments)
{
    s_arguments = arguments;
    if (getenv("V3DDEBUG") != NULL) {
        return;
    }
    if (getenv("V3DAGAIN") != NULL) {
        unsetenv("V3DAGAIN"); // (it is for this one, and not for whom it starts)
        const int ends[] = {SIGALRM, SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP};
        for (int i = 0; i < 6; i++) {
            signal(ends[i], nextPlease);
        }
        return;
    }
    setenv("V3DAGAIN", "1", 1);
    for (;;) {
        int says[2], how = 0, now = 0;
        posix_spawn_file_actions_t files;
        pid_t child = 0;
        if (pipe(says) != 0 || posix_spawn_file_actions_init(&files) != 0) {
            perror("again.h");
            exit(1);
        }
        posix_spawn_file_actions_adddup2(&files, says[1], kSaysNow);
        posix_spawn_file_actions_addclose(&files, says[0]);
        posix_spawn_file_actions_addclose(&files, says[1]);
        const int failed = posix_spawn(&child, arguments[0], &files, NULL, arguments, environ);
        posix_spawn_file_actions_destroy(&files);
        close(says[1]);
        fcntl(says[0], F_SETFL, O_NONBLOCK); // (what the child has started may live on and have the other end)
        if (failed != 0) {
            fprintf(stderr, "again.h: %s: %s\n", arguments[0], strerror(failed));
            exit(1);
        }
        s_child = child;
        const int stops[] = {SIGALRM, SIGTERM, SIGINT, SIGHUP}; // whoever ends the one that looks on means both
        for (int i = 0; i < 4; i++) {
            signal(stops[i], endsBoth);
        }
        while (waitpid(child, &how, 0) < 0 && errno == EINTR) {
        }
        const int code = WIFEXITED(how) ? WEXITSTATUS(how) : 128 + WTERMSIG(how);
        if (code != 1 || read(says[0], &now, sizeof(now)) != sizeof(now) || arguments[now + 1] == NULL) { // (a child that has failed in an ordinary way, with 1 too, has said nothing)
            exit(code);
        }
        close(says[0]);
        arguments[now] = arguments[1];
        arguments[now - 1] = arguments[0];
        arguments += now - 1;
    }
}
