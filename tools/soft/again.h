// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  again.h
//
//  For programs that try one thing after the other, by names in their arguments: <program> <folder or file> <name>... The one that ends the program (a failed assertion of a framework,
//  most often), or that takes too long, is told in the error output, and the program begins again with those after it. Set `s_arguments` and `s_now`, the place of the name that is
//  tried, and call againAfter() once; alarm() starts the time of each.
//
#include <signal.h>
#include <string.h>
#include <unistd.h>

extern char **environ;
static char **s_arguments;
static volatile int s_now;

/// (Only what may be called in a signal's handler)
static void nextPlease(int which)
{
    const char *const why = which == SIGALRM ? ": took too long\n" : ": ended the program\n";
    write(STDERR_FILENO, s_arguments[s_now], strlen(s_arguments[s_now]));
    write(STDERR_FILENO, why, strlen(why));
    if (s_arguments[s_now + 1] == NULL) {
        _exit(1);
    }
    s_arguments[s_now] = s_arguments[1];
    s_arguments[s_now - 1] = s_arguments[0];
    sigset_t none;
    sigemptyset(&none);
    sigprocmask(SIG_SETMASK, &none, NULL);
    execve(s_arguments[0], s_arguments + s_now - 1, environ);
    _exit(1);
}

/// V3DDEBUG=1: nothing is caught, for a debugger
static void againAfter(char **arguments)
{
    s_arguments = arguments;
    const int ends[] = {SIGALRM, SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP};
    for (int i = 0; i < 6 && getenv("V3DDEBUG") == NULL; i++) {
        signal(ends[i], nextPlease);
    }
}
