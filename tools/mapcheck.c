// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// mapcheck.c: mapcheck <file>...: each file read with read() and looked at through mmap(), three times, and where the two differ.
// A digest that the plug-in made of its compiler's file through a mapping came out different in each program on a Pi, and
// never as the file's own, while shasum, which reads, found the file right: this is to see which of the two ways is off.
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

static uint64_t sum(const uint8_t *bytes, size_t count)
{
    uint64_t hash = 0xcbf29ce484222325ull; // FNV-1a
    for (size_t i = 0; i < count; i++) {
        hash = (hash ^ bytes[i]) * 0x100000001b3ull;
    }
    return hash;
}

int main(int argc, char *argv[])
{
    int failed = 0;
    const size_t page = (size_t)getpagesize();
    for (int f = 1; f < argc; f++) {
        for (int round = 0; round < 3; round++) {
            const int fd = open(argv[f], O_RDONLY);
            struct stat st;
            if (fd < 0 || fstat(fd, &st) != 0 || st.st_size == 0) {
                printf("mapcheck: FAILED: %s does not open\n", argv[f]);
                return 1;
            }
            const size_t size = (size_t)st.st_size;
            uint8_t *read_bytes = malloc(size);
            size_t got = 0;
            for (ssize_t n; read_bytes != NULL && got < size && (n = read(fd, read_bytes + got, size - got)) > 0; got += (size_t)n) {
            }
            const uint8_t *mapped = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
            if (read_bytes == NULL || got != size || mapped == MAP_FAILED) {
                printf("mapcheck: FAILED: %s: %zu of %zu bytes read, mapping %s\n", argv[f], got, size, mapped == MAP_FAILED ? "refused" : "made");
                return 1;
            }
            size_t differing = 0, pages = 0, first = 0, last_page = SIZE_MAX;
            for (size_t i = 0; i < size; i++) {
                if (read_bytes[i] != mapped[i]) {
                    first = differing == 0 ? i : first;
                    differing++;
                    pages += i / page != last_page;
                    last_page = i / page;
                }
            }
            printf("mapcheck: %s, round %d: %zu bytes, read %016llx, mapped %016llx", argv[f], round + 1, size, (unsigned long long)sum(read_bytes, size),
                   (unsigned long long)sum(mapped, size));
            if (differing != 0) {
                printf(": FAILED: %zu bytes on %zu pages of %zu differ, the first at 0x%zx (read %02x, mapped %02x)", differing, pages, page, first,
                       read_bytes[first], mapped[first]);
                failed = 1;
            }
            printf("\n");
            munmap((void *)mapped, size);
            free(read_bytes);
            close(fd);
        }
    }
    printf("mapcheck: %s\n", failed ? "FAILED: a mapping shows other bytes than reading gives" : "reading and mapping agree");
    return failed;
}
