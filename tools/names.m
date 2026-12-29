// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  names.m
//
//  Whatever a program is made for is in the name that it is kept under: each byte of v3dc_options and of v3dc_kernel_options is made another one, one at a time, and what
//  their pointers show too, and each time the name has to be a new one. Else a process would take a program that was made for something else, from its own memory or
//  from a file. Only `version` (the names have the plug-in's own, which the options must have) and `print` may change without it. A field that is added to
//  the options is looked at without a word here. It needs no GPU and no compiler; tools/test.sh runs it.
//
#include "BroadcomV3D71Compiler.m"

static int wrong;
static NSMutableSet<NSString *> *all;

static void is(const char *what, long at, NSString *name)
{
    if ([all containsObject:name] && wrong++ < 20) {
        printf("names: FAILED: %s", what);
        printf(at >= 0 ? ", byte %ld: the name is one that there was\n" : ": the name is one that there was\n", at);
    }
    [all addObject:name];
}

/// Marks the bytes of what @encode says of one type at `at`, and not the gaps between a structure's fields; and what the encoding goes on with
static const char *mark(const char *type, uint8_t *used, size_t at)
{
    NSUInteger size = 0, alignment = 0;
    const char *next = NSGetSizeAndAlignment(type, &size, &alignment);
    if (*type == '{') {
        size_t to = at;
        for (type = strchr(type, '=') + 1; *type != '}';) {
            NSUInteger bytes, multiple;
            NSGetSizeAndAlignment(type, &bytes, &multiple);
            to = (to + multiple - 1) / multiple * multiple;
            type = mark(type, used, to);
            to += bytes;
        }
    } else if (*type == '[') {
        char *element;
        const size_t count = strtoul(type + 1, &element, 10);
        for (size_t i = 0; i < count; i++) {
            mark(element, used, at + i * size / count);
        }
    } else {
        memset(used + at, 1, size);
    }
    return next;
}

/// Each byte of the options but of what `skips` names, and but of the gaps
static void each(const char *what, const void *options, const uint8_t *used, size_t count, const NSRange *skips, int skipped, NSString *(^name)(const void *options))
{
    NSMutableData *other = [NSMutableData dataWithBytes:options length:count];
    [all addObject:name(options)];
    for (size_t at = 0; at < count; at++) {
        BOOL skip = used[at] == 0;
        for (int i = 0; i < skipped; i++) {
            skip |= NSLocationInRange(at, skips[i]);
        }
        if (!skip) {
            ((uint8_t *)other.mutableBytes)[at] ^= 1;
            is(what, (long)at, name(other.bytes));
            ((uint8_t *)other.mutableBytes)[at] ^= 1;
        }
    }
}

int main(void)
{
    @autoreleasepool {
        compilerDigest = [NSMutableData dataWithLength:16];
        all = [NSMutableSet set];
        NSData *vertex = [@"the vertex function" dataUsingEncoding:NSUTF8StringEncoding], *fragment = [@"and another" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *(^code)(const char *) = ^(const char *text) { return [NSData dataWithBytes:text length:strlen(text)]; };
        static const uint8_t content[64] = {1, 2, 3}, another[64] = {1, 2, 4};
        const char *const names[] = {"a", "b", "c"}, *const otherNames[] = {"a", "x", "c"};
        const void *const codes[] = {"AAAA", "BBBB", "CCCC"}, *const otherCodes[] = {"AAAA", "BXBB", "CCCC"};
        const size_t bytes[] = {4, 4, 4}, otherBytes[] = {4, 3, 4};
        const struct v3dc_linked linked = {.count = 2, .names = names, .bitcode = codes, .bytes = bytes};
        const struct v3dc_linked others[] = {{.count = 1, .names = names, .bitcode = codes, .bytes = bytes}, {.count = 3, .names = names, .bitcode = codes, .bytes = bytes},
                                             {.count = 2, .names = otherNames, .bitcode = codes, .bytes = bytes}, {.count = 2, .names = names, .bitcode = otherCodes, .bytes = bytes},
                                             {.count = 2, .names = names, .bitcode = codes, .bytes = otherBytes}};
        const int ways = sizeof(others) / sizeof(others[0]);

        struct v3dc_options o;
        static uint8_t used[sizeof(o)];
        memset(&o, 0, sizeof(o));
        o.version = V3DC_VERSION;
        o.known[0] = (struct v3dc_known){.fragment = true, .buffer = 1, .offset = 16, .bytes = content, .count = 32};
        o.known[1] = (struct v3dc_known){.buffer = 2, .bytes = content, .count = 16};
        o.known_count = 2;
        o.vertex_linked = o.fragment_linked = linked;
        mark(@encode(struct v3dc_options), used, 0);
#define OF(type, field) NSMakeRange(offsetof(struct type, field), sizeof(((struct type *)0)->field))
        // (what is behind the pointers comes after)
        const NSRange apart[] = {OF(v3dc_options, version), OF(v3dc_options, print), OF(v3dc_options, vertex_linked), OF(v3dc_options, fragment_linked), OF(v3dc_options, known),
                                 OF(v3dc_options, known_count)};
        each("a pipeline's options", &o, used, sizeof(o), apart, 6, ^(const void *options) { return nameOf(vertex, fragment, options); });
        const NSUInteger pipelines = all.count;
#define TRY(what, ...) do { struct v3dc_options c = o; __VA_ARGS__; is(what, -1, nameOf(vertex, fragment, &c)); } while (0)
        TRY("the stage of what is known", c.known[0].fragment = false);
        TRY("the buffer of what is known", c.known[0].buffer = 3);
        TRY("the place of what is known", c.known[0].offset = 20);
        TRY("how much is known", c.known[0].count = 28);
        TRY("what is known", c.known[0].bytes = another);
        TRY("what is known second", c.known[1].bytes = another);
        TRY("one piece known", c.known_count = 1);
        TRY("nothing known", c.known_count = 0);
        for (int i = 0; i < ways; i++) {
            TRY("a vertex function's linked ones", c.vertex_linked = others[i]);
            TRY("a fragment function's linked ones", c.fragment_linked = others[i]);
        }
        is("another vertex function", -1, nameOf(code("the vertex functioN"), fragment, &o));
        is("another fragment function", -1, nameOf(vertex, code("and anotheR"), &o));
        is("the same bytes, cut elsewhere", -1, nameOf(code("the vertex functiona"), code("nd another"), &o));
        is("no fragment function", -1, nameOf(vertex, NSData.data, &o));

        const NSUInteger before = all.count;
        struct v3dc_kernel_options k;
        static uint8_t usedToo[sizeof(k)];
        memset(&k, 0, sizeof(k));
        k.version = V3DC_VERSION;
        k.linked = linked;
        mark(@encode(struct v3dc_kernel_options), usedToo, 0);
        const NSRange apartToo[] = {OF(v3dc_kernel_options, version), OF(v3dc_kernel_options, print), OF(v3dc_kernel_options, linked), OF(v3dc_kernel_options, known),
                                    OF(v3dc_kernel_options, known_count), OF(v3dc_kernel_options, known_plain),
                                    OF(v3dc_kernel_options, known_apart), OF(v3dc_kernel_options, known_rounds)}; // (the last three only count with known arguments: below)
        each("a kernel's options", &k, usedToo, sizeof(k), apartToo, sizeof(apartToo) / sizeof(apartToo[0]), ^(const void *options) { return nameOfKernel(vertex, options); });
        for (int i = 0; i < ways; i++) {
            struct v3dc_kernel_options c = k;
            c.linked = others[i];
            is("a kernel's linked functions", -1, nameOfKernel(vertex, &c));
        }
        // known arguments: each byte of them, where they belong, how many there are
        uint8_t given[2][24];
        memset(given, 5, sizeof(given));
        struct v3dc_known pieces[2] = {{.buffer = 1, .bytes = given[0], .count = 24}, {.buffer = 2, .bytes = given[1], .count = 20}};
        struct v3dc_kernel_options with = k;
        with.known = pieces;
        for (with.known_count = 1; with.known_count <= 2; with.known_count++) {
            is("a kernel with known arguments", with.known_count, nameOfKernel(vertex, &with));
            with.known_plain = true;
            is("with known arguments, compiled as it is written", with.known_count, nameOfKernel(vertex, &with));
            with.known_plain = false, with.known_apart = true;
            is("with known arguments, one part after the other", with.known_count, nameOfKernel(vertex, &with));
            with.known_apart = false, with.known_rounds = 4;
            is("with known arguments, long loops in groups", with.known_count, nameOfKernel(vertex, &with));
            with.known_rounds = 0;
        }
        with.known_count = 2;
        for (int i = 0; i < 2; i++) {
            for (uint32_t at = 0; at < pieces[i].count; at++) {
                given[i][at] ^= 1;
                is(i == 0 ? "a kernel's first known argument" : "a kernel's second known argument", at, nameOfKernel(vertex, &with));
                given[i][at] ^= 1;
            }
            pieces[i].buffer += 4;
            is("the buffer of a kernel's known argument", i, nameOfKernel(vertex, &with));
            pieces[i].buffer -= 4;
            pieces[i].offset = 4;
            is("the place of a kernel's known argument", i, nameOfKernel(vertex, &with));
            pieces[i].offset = 0;
            pieces[i].count -= 4;
            is("the length of a kernel's known argument", i, nameOfKernel(vertex, &with));
            pieces[i].count += 4;
        }
        is("another kernel", -1, nameOfKernel(fragment, &k));
        ((uint8_t *)((NSMutableData *)compilerDigest).mutableBytes)[7] = 1;
        is("a pipeline of another compiler", -1, nameOf(vertex, fragment, &o));
        is("a kernel of another compiler", -1, nameOfKernel(vertex, &k));
        printf("names: %lu and %lu names for as many ways to make a pipeline's programs and a kernel's%s\n", (unsigned long)before, (unsigned long)(all.count - before),
               wrong != 0 ? "" : ", each its own");
        if (pipelines < 100 || all.count - before < 100) {
            printf("names: FAILED: hardly anything was looked at\n");
            wrong++;
        }
    }
    return wrong != 0;
}
