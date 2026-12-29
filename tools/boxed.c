// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  boxed.c: put in front of a program (DYLD_INSERT_LIBRARIES), it goes under the sandbox rules in the file BOX after it has started, as WebKit's processes do. For tools/webkit-rules.sh
//
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <pwd.h>
#include <unistd.h>
#include <membership.h>
#include <CoreFoundation/CoreFoundation.h>
extern int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const parameters[], char **error);
__attribute__((constructor)) static void box(void)
{
    const char *path = getenv("BOX"); if (path == NULL) return;
    unsetenv("DYLD_INSERT_LIBRARIES"); // not for its children
    FILE *f = fopen(path, "r"); if (f == NULL) { fprintf(stderr, "box: no rules\n"); exit(9); }
    static char text[1 << 20]; text[fread(text, 1, sizeof(text) - 1, f)] = 0; fclose(f);
    // first words with the services that a program knows before it goes under its rules
    uuid_t u; mbr_uid_to_uuid(getuid(), u); const struct passwd *who = getpwuid(getuid()); int n = 64; int g[64]; getgrouplist(who ? who->pw_name : "nobody", who ? (int)who->pw_gid : 20, g, &n);
    const CFStringRef d[] = {CFSTR("com.apple.iosurface"), CFSTR("com.apple.Metal"), CFSTR("com.apple.CoreFoundation"), kCFPreferencesCurrentApplication};
    for (int i = 0; i < 4; i++) { CFTypeRef v = CFPreferencesCopyAppValue(CFSTR("box"), d[i]); if (v) CFRelease(v); }
    const char *home = getenv("HOME"); static char prefs[1024]; snprintf(prefs, sizeof(prefs), "%s/Library/Preferences", home);
    const char *p[] = {"CPU", "arm64", "ENABLE_SANDBOX_MESSAGE_FILTER", getenv("BOXFILTER") ? "YES" : "NO", "HOME_DIR", home, "HOME_LIBRARY_PREFERENCES_DIR", prefs, "DARWIN_USER_CACHE_DIR", getenv("BOXC"), "DARWIN_USER_TEMP_DIR", getenv("BOXT"), NULL};
    char *why = NULL; const int r = sandbox_init_with_parameters(text, 0, p, &why);
    fprintf(stderr, "box: %s\n", r == 0 ? "in" : why ? why : "refused"); if (r != 0) exit(9);
}
