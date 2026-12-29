// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  tessellation.c
//
//  Tries BroadcomV3D71MTLDriver/BroadcomV3D71Tessellation.c, which makes ordinary draws of a draw of patches, without a GPU. tools/tessellation.sh builds it,
//  gives it the patches of tools/tessellation.py, and shows that it finds mistakes.
//
//  tessellation < <patches>: each of them has to be divided as an Apple M4 Max does it: the same points in every bit, the same triangles, turning the
//  same way and beginning with the same corner. Only their order is not compared. What was seen there is known here by a digest for each 100 patches. Then draws
//  by chance, held against the plainest way to go through their patches; numbers beyond every sense; the limits; and memory that is refused.
//
//  tessellation --reference <file>... < <patches>: holds them against the captures themselves, and prints the table of digests. Neither the captures nor the
//  program that made them on that Mac are in this repository: struct Capture below says what is in such a file.
//
//  tessellation --speed: what dividing a grid of patches takes
//

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

// The file asks these for its memory, so that a test can refuse it, and count what is not given back
static long gBlocks;      // that are there now
static long gRefuseAfter; // so many more are given, then none; below 0: all
static bool isRefused(void);
static void *countedRealloc(void *old, size_t size);
static void *countedCalloc(size_t count, size_t size);
static void countedFree(void *block);
#define realloc countedRealloc
#define calloc countedCalloc
#define free countedFree
#ifndef TESSELLATION // another one: with a mistake put in on purpose
#define TESSELLATION "../BroadcomV3D71MTLDriver/BroadcomV3D71Tessellation.c"
#endif
#include TESSELLATION
#undef realloc
#undef calloc
#undef free
#include <time.h>

static bool isRefused(void)
{
    if (gRefuseAfter < 0) {
        return false;
    }
    if (gRefuseAfter == 0) {
        return true;
    }
    gRefuseAfter--;
    return false;
}

static void *countedRealloc(void *old, size_t size)
{
    void *block = isRefused() ? NULL : realloc(old, size);
    gBlocks += old == NULL && block != NULL;
    return block;
}

static void *countedCalloc(size_t count, size_t size)
{
    void *block = isRefused() ? NULL : calloc(count, size);
    gBlocks += block != NULL;
    return block;
}

static void countedFree(void *block)
{
    gBlocks -= block != NULL;
    free(block);
}

enum { kCases = 16202, kGroup = 100, kGroups = (kCases + kGroup - 1) / kGroup };
static const uint64_t kCasesDigest = 0x6d4e1b1d3b3ccd31ull;
static const uint64_t kDigests[kGroups] = {
    0x0a06cc6c48599ca8, 0xf03f228f4d71706e, 0x865108cfc7a44cc4, 0x8f9debe234901eec, 0x3e439686f8810e5c, 0xb04af3cd64eea463,
    0xda132d766eee8cfa, 0x470bded7af0ba2d8, 0xd971fd6cec413396, 0x7e52317335cd8492, 0x758a65a2b9a46d92, 0x101c7331f1294d47,
    0x7300ef8cd6ba1a77, 0x69b2cfa5692db6e6, 0x81fbe91e3607483f, 0x2edd8d76e42248c0, 0x5c89ba649a6a918f, 0x6ec7542c9e303d4f,
    0x1b0c7cc8bcf2a8d3, 0xda4b1d57ff207171, 0x84476401313dc0d3, 0x8ee880be63c269d3, 0xdbbbcabb7164ccf7, 0x74a11b904ad39d67,
    0x800d4560a8171871, 0xf3b25ead279d220e, 0xf1ea30dd4682eb56, 0x2515c0a0a2dd9925, 0xaa6bf80e24e2362d, 0x31fec2de59feec43,
    0x601286768a9f7e5f, 0xbc0d15b1b5e59460, 0x30014fc8cfc90eff, 0x80b203836149e938, 0x85c8dfefb8067a4c, 0x71872fce930150a2,
    0x8516069f36146bd4, 0x6e704ea5dc9ce4e5, 0xd4ad03bd092889ef, 0x2e02c3e06f203356, 0x009ce21ed675d51a, 0xd30e6dce9874690b,
    0x1443c761a571e512, 0x3151f66f0c3f4841, 0xfdbd00225211fa9d, 0xe7cf90f72f3d638c, 0x994effb617f80cc0, 0x977459e35b7cb820,
    0x1d540b77b69ee969, 0x0648346f40cdb41e, 0x07f7236015921797, 0xd7d0a9345ffbde8a, 0xccc8fe6e58ceb608, 0xb0636d58b181f336,
    0x0d74f3c650fd6599, 0xa19632fd6e3d098c, 0x0e165af274fd6675, 0x0ccb0bcd85a0a364, 0x5a63b892d8f6a82d, 0xc5b1a8da45003f82,
    0xea9a4102e6d5cf91, 0xcb856c657cfd161c, 0x9a38fd508e84b4d8, 0x16b90da39677141b, 0xda6fadced561a70a, 0xad6bf78aadde381d,
    0xb72d94e252a0cfbd, 0xc4ed12ddb455f82d, 0xc8db8a1c1f50a90a, 0x3e97db691c860e1b, 0x9e78bc41a28c57fd, 0x7e66b46a0caef03c,
    0x3232edb31152cbce, 0x62f2d521a7e7db7d, 0xd633e5fa6b46cb5f, 0x8785fc14365100f5, 0xd3d97b3594bdfd9e, 0x9ea4136107b9a794,
    0xa7941e5c2b8dfe1f, 0x18f14dab139a9f87, 0xbe5398f0573d6333, 0xe981da2c814c46e6, 0x60aae61a705f0b79, 0xa751e63a63bd784a,
    0x7249ca10681175cf, 0xc80d9e8c4ee40d52, 0x37acb7c654b0572f, 0x38a163979f8962f6, 0x2eec81f1507704ed, 0x3f2aaa7f950f5f9b,
    0x803fb8bbc852618f, 0xd9d1e0b83597b441, 0x3877087c661e66d5, 0xefed857dd65fc112, 0x8ea5d55ba2c374ae, 0x10d1783385f7069c,
    0x4cac9c981cf51998, 0xd91af67865ce8de4, 0x3f026c14ae0e9a1c, 0x517b45bf3fa33da2, 0xc168840848d1e6e3, 0xbb25e584d5602a7f,
    0xc4de52a46f4f00d4, 0xcbf3d8a00cf1a9e1, 0x26d7029cc9a44c04, 0x0b92a8ca8c30aca1, 0x1ac6088c947cc32a, 0x757deea85a08ef14,
    0x9a47a3a1883f7d5c, 0xce5e077ca01ad537, 0x97d4040326483993, 0x55cb212ad700516f, 0x03cd48a0859599c9, 0x2dbb2efeeb4623f6,
    0x8aa4a35d67fb0416, 0x2bf99fb5076bf716, 0xa0a6ed6d44a6757b, 0x33dc592d91f4667c, 0xee6f82fc0d63c033, 0xe87f23420862a65e,
    0x5ace09a6db9fe1f1, 0x23c7bda7787e58e0, 0x561415e5c3ba3602, 0x573d24196e513698, 0x386018cc40ae9bbe, 0xf1706311f7001535,
    0xd331705b4236da44, 0x32a76336db1140d6, 0x97e30c6e8ee38e93, 0xc1867d43dab9e13e, 0x377bcfd4b135c468, 0xf59a2960a5d7a330,
    0xcc5a8a34bbfca162, 0xb29fc499fb3d3a47, 0xefdb78f5bf6ad760, 0xbade36b70b5e7f22, 0x7ce3f66069e0bce1, 0xf8b46275fc8a648c,
    0x0491a4058d25b861, 0x08e0b3e7931c4157, 0x63ee3d8e8e8e9e34, 0xb122ab1f8aed472a, 0x51ea750a66c33942, 0x872e4eb3ad79a717,
    0xf0d31cf5ff9d356a, 0x538475f3a8fe8116, 0x8d4fa04640c4a251, 0x4eda0f5442232d51, 0xcc763ffb9946e551, 0xd2aa0a7c62bba8c4,
    0xd565c14cf1f3fb37, 0x0ce55de4d906a184, 0xed2d96b8d7f3116e, 0x4f476559a873be1f, 0x3c939f9fb1d94e57, 0x43432896f636363d,
    0x43e470cbf96ba3a0, 0x1bf2cd4ab21cd4d2, 0xd7ce6c5e7a3784ed, 0x6b0683450f428bc0, 0xa7abe91daa861e18, 0x17d5c27eefc01330,
    0xd36d8ab070730513,
};

static int gFailures;

static bool check(bool right, const char *what, const char *which)
{
    if (!right && gFailures++ < 20) {
        printf("tessellation: FAILED: %s: %s\n", which, what);
    }
    return right;
}

static uint64_t mix(uint64_t hash, uint64_t value)
{
    hash = (hash ^ value) * 0x9e3779b97f4a7c15ull;
    return hash ^ hash >> 29;
}

// numbers by chance, the same ones every time
static uint64_t gState = 0x3d71;
static uint32_t chance(uint32_t below)
{
    gState = gState * 6364136223846793005ull + 1442695040888963407ull;
    return (uint32_t)((gState >> 32) * below >> 32);
}

/// Everything that has to hold for what a draw became, whatever the factors: which numbers follow from which
static bool holdsTogether(const struct BroadcomV3D71Divided *d, const char *name)
{
    uint64_t points = 0, indices = 0, records = 0;
    for (uint32_t i = 0; i < d->patternCount; i++) {
        if (!check(d->patterns[i].firstPoint == points && d->patterns[i].firstIndex == indices, "a pattern does not follow the one before it", name)) {
            return false;
        }
        points += d->patterns[i].points;
        indices += 3u * d->patterns[i].triangles;
    }
    for (uint32_t i = 0; i < d->runCount; i++) {
        if (!check(d->runs[i].pattern < d->patternCount && d->runs[i].firstRecord == records && d->runs[i].count != 0, "a run does not follow the one before it", name)
            || !check(i == 0 || d->runs[i].pattern != d->runs[i - 1].pattern, "two runs could be one", name)) {
            return false;
        }
        records += d->runs[i].count;
    }
    return check(points == d->pointCount && indices == d->indexCount && records == d->recordCount, "the sums are wrong", name);
}

/// A draw's points as whole numbers of 1/65536 and its indices, or NULL if a pattern is no division of a patch. Written into memory of just their size, so that
/// AddressSanitizer sees a write beyond it
struct Written {
    uint32_t (*points)[2];
    uint16_t (*triangles)[3];
};
static void letGo(struct Written *w)
{
    free(w->points);
    free(w->triangles);
}

static bool write(const struct BroadcomV3D71Divided *d, struct Written *to, const char *name)
{
    float(*floats)[2] = malloc((size_t)d->pointCount * kBroadcomV3D71PointBytes + 1);
    to->points = malloc((size_t)d->pointCount * sizeof(to->points[0]) + 1);
    to->triangles = malloc((size_t)d->indexCount * kBroadcomV3D71IndexBytes + 1);
    uint8_t *used = calloc((size_t)d->pointCount + 1, 1);
    memset(floats, 0xff, (size_t)d->pointCount * kBroadcomV3D71PointBytes); // what is not written is not a number, and no point
    memset(to->triangles, 0xff, (size_t)d->indexCount * kBroadcomV3D71IndexBytes);
    BroadcomV3D71WritePatterns(d, floats, to->triangles);
    bool right = true;
    for (uint32_t i = 0; right && i < d->pointCount; i++) {
        for (int k = 0; k < 2; k++) {
            const float at = floats[i][k] * kOne;
            right = right && check(at >= 0 && at <= kOne && at == floorf(at), "a point is not in the patch", name);
            to->points[i][k] = right ? (uint32_t)at : 0;
        }
        right = right && check(d->quads || to->points[i][0] + to->points[i][1] <= kOne, "a point is not in the triangle", name);
    }
    for (uint32_t n = 0; right && n < d->patternCount; n++) {
        const struct BroadcomV3D71Pattern *p = &d->patterns[n];
        const uint32_t(*at)[2] = (const uint32_t(*)[2])to->points + p->firstPoint;
        int64_t area = 0;
        for (uint32_t i = 0; right && i < p->triangles; i++) {
            const uint16_t *c = to->triangles[p->firstIndex / 3 + i];
            if (!check(c[0] < p->points && c[1] < p->points && c[2] < p->points, "an index is beyond the pattern's points", name)) {
                right = false;
                break;
            }
            for (int k = 0; k < 3; k++) {
                used[p->firstPoint + c[k]] = 1;
            }
            const int64_t twice = ((int64_t)at[c[1]][0] - at[c[0]][0]) * ((int64_t)at[c[2]][1] - at[c[0]][1])
                                - ((int64_t)at[c[2]][0] - at[c[0]][0]) * ((int64_t)at[c[1]][1] - at[c[0]][1]);
            // (one with two corners a single place apart may be turned over by the rounding of them: an M4 Max draws such ones too)
            bool narrow = false;
            for (int k = 0; k < 3; k++) {
                const uint32_t *from = at[c[k]], *to = at[c[(k + 1) % 3]];
                narrow |= llabs((int64_t)from[0] - to[0]) <= 1 && llabs((int64_t)from[1] - to[1]) <= 1;
            }
            right = check(narrow || (d->counterclockwise ? twice >= 0 : twice <= 0), "a triangle turns the wrong way", name);
            area += twice;
        }
        // with none turned over, the right sum means that nothing is covered twice and nothing left open
        right = right && check((d->counterclockwise ? area : -area) == (int64_t)kOne * kOne * (d->quads ? 2 : 1), "the triangles do not cover the patch once", name);
    }
    for (uint32_t i = 0; right && i < d->pointCount; i++) {
        right = check(used[i], "a point belongs to no triangle", name);
    }
    free(floats);
    free(used);
    if (!right) {
        letGo(to);
    }
    return right;
}

// MARK: - Patches one by one

struct Case {
    char name[48];
    struct BroadcomV3D71Patches patches;
    __fp16 factors[6];
};

static bool readCase(struct Case *c)
{
    char kind;
    int partition, winding;
    unsigned largest;
    float scale, f[6];
    if (scanf("%47s %c %d %u %f %d %f %f %f %f %f %f", c->name, &kind, &partition, &largest, &scale, &winding, &f[0], &f[1], &f[2], &f[3], &f[4], &f[5]) != 12) {
        return false;
    }
    for (int i = 0; i < 6; i++) {
        c->factors[i] = (__fp16)f[i];
    }
    c->patches = (struct BroadcomV3D71Patches){.quads = kind == 'q', .counterclockwise = winding != 0, .partition = (uint8_t)partition, .step = 1, .largest = largest,
                                               .scale = scale != 0 ? scale : 1, .factors = c->factors, .factorBytes = kind == 'q' ? 12 : 8, .patchCount = 1,
                                               .instances = 1, .mostBytes = 1 << 26};
    return true;
}

/// A digest of a pattern that says nothing of the order of its triangles, nor of how its points are numbered
static uint64_t digestOf(const struct BroadcomV3D71Divided *d, const struct Written *w)
{
    uint64_t sum = mix(d->pointCount, d->indexCount);
    for (uint32_t i = 0; i < d->indexCount / 3; i++) {
        uint64_t hash = 1;
        for (int k = 0; k < 3; k++) {
            const uint32_t *at = w->points[w->triangles[i][k]];
            hash = mix(hash, (uint64_t)at[0] << 32 | at[1]);
        }
        sum += hash;
    }
    return sum;
}

// What a file of captures has of each patch that the M4 Max drew: a Capture, then .calls times 4 floats (each call of the vertex function: the place in the patch, and the patch),
// then .seen times a SeenTriangle: the three calls of its corners in their order. One without an area is never seen, and is in the calls alone
struct Capture {
    char name[48];
    int32_t patch, mode, largest, winding;
    float scale, factors[6];
    uint32_t calls, top, seen, twice, looks;
    float area;
};
struct SeenTriangle {
    uint32_t call[3], front;
};
struct Corners {
    float at[3][3];
};

static int byPlace(const void *a, const void *b)
{
    return memcmp(a, b, 3 * sizeof(float));
}

static int byCorners(const void *a, const void *b)
{
    return memcmp(a, b, sizeof(struct Corners));
}

static bool isAsCaptured(FILE *file, const struct Case *c, const struct BroadcomV3D71Divided *d, const struct Written *w)
{
    struct Capture capture;
    if (!check(fread(&capture, sizeof(capture), 1, file) == 1 && strcmp(capture.name, c->name) == 0, "the captures are of other patches", c->name)) {
        return false;
    }
    float(*calls)[4] = malloc(capture.calls * sizeof(*calls) + 1);
    struct SeenTriangle *seen = malloc(capture.seen * sizeof(*seen) + 1);
    const uint32_t triangles = d->indexCount / 3;
    struct Corners *ours = malloc(triangles * sizeof(*ours) + 1), *theirs = malloc(capture.seen * sizeof(*theirs) + 1), *all = malloc(capture.calls * sizeof(float[3]) + 1);
    bool right = check(fread(calls, sizeof(*calls), capture.calls, file) == capture.calls && fread(seen, sizeof(*seen), capture.seen, file) == capture.seen,
                       "the capture is cut off", c->name)
              && check(capture.calls == d->indexCount, "another number of triangles", c->name);
    for (uint32_t i = 0; right && i < d->indexCount; i++) {
        const uint32_t *at = w->points[w->triangles[i / 3][i % 3]];
        float *to = ours[i / 3].at[i % 3];
        to[0] = (float)at[0] / kOne;
        to[1] = (float)at[1] / kOne;
        to[2] = d->quads ? 0 : (float)(kOne - at[0] - at[1]) / kOne;
        for (int k = 0; k < 3; k++) {
            ((float(*)[3])all)[i][k] = k == 2 && d->quads ? 0 : calls[i][k] + 0.0f; // (0 below zero is 0)
        }
    }
    for (uint32_t i = 0; right && i < 3 * capture.seen; i++) {
        const uint32_t call = seen[i / 3].call[i % 3];
        right = check(call < capture.calls, "the capture is spoilt", c->name);
        memcpy(theirs[i / 3].at[i % 3], ((float(*)[3])all)[right ? call : 0], sizeof(float[3]));
    }
    if (right && triangles != 0) {
        qsort(ours, triangles, sizeof(*ours), byCorners);
        qsort(theirs, capture.seen, sizeof(*theirs), byCorners);
        uint32_t found = 0;
        for (uint32_t i = 0; i < triangles && found < capture.seen; i++) {
            found += memcmp(&ours[i], &theirs[found], sizeof(*ours)) == 0;
        }
        right = check(found == capture.seen, "a triangle that was seen is not there", c->name);
        qsort(ours, d->indexCount, sizeof(float[3]), byPlace);
        qsort(all, d->indexCount, sizeof(float[3]), byPlace);
        right = check(memcmp(ours, all, d->indexCount * sizeof(float[3])) == 0, "other points", c->name) && right;
    }
    free(calls);
    free(seen);
    free(ours);
    free(theirs);
    free(all);
    return right;
}

static void onePatchEach(int captures, char **names)
{
    struct Case c;
    uint32_t cases = 0, drawn = 0;
    uint64_t triangles = 0, given = 0, digest = 0;
    int next = 0;
    FILE *file = NULL;
    while (cases < kCases && readCase(&c)) {
        uint64_t words[2] = {0};
        memcpy(words, c.factors, sizeof(c.factors));
        uint32_t scale;
        memcpy(&scale, &c.patches.scale, sizeof(scale));
        given = mix(mix(mix(given, words[0]), words[1]), (uint64_t)scale << 32 | c.patches.largest << 8 | c.patches.partition << 2 | c.patches.quads << 1 | c.patches.counterclockwise);
        struct BroadcomV3D71Divided d;
        struct Written w = {0};
        bool right = check(BroadcomV3D71DividePatches(&c.patches, &d) == kBroadcomV3D71Divided, "not divided", c.name) && holdsTogether(&d, c.name) && write(&d, &w, c.name);
        if (captures != 0) {
            for (int byte; file == NULL || (byte = fgetc(file)) == EOF || ungetc(byte, file) == EOF;) {
                if (file != NULL) {
                    fclose(file);
                }
                file = next < captures ? fopen(names[next++], "rb") : NULL;
                if (!check(file != NULL, "there is no capture of it", c.name)) {
                    return;
                }
            }
            right = right && isAsCaptured(file, &c, &d, &w);
        }
        digest = mix(digest, right ? d.runCount == 0 ? 1 : digestOf(&d, &w) : 0);
        cases++;
        drawn += d.runCount != 0;
        triangles += d.indexCount / 3;
        if (right) {
            letGo(&w);
        }
        BroadcomV3D71FreeDivided(&d);
        if (cases % kGroup == 0 || cases == kCases) {
            if (captures != 0) {
                printf("%s0x%016llx,%s", (cases - 1) / kGroup % 6 == 0 ? "    " : " ", (unsigned long long)digest, cases % (6 * kGroup) == 0 || cases == kCases ? "\n" : "");
            } else if (digest != kDigests[(cases - 1) / kGroup]) {
                char which[96];
                snprintf(which, sizeof(which), "patches %u to %u, the last %s", (cases - 1) / kGroup * kGroup + 1, cases, c.name);
                check(false, "not all are divided as an M4 Max does it", which);
            }
            digest = 0;
        }
    }
    if (captures != 0) {
        printf("all patches: 0x%016llx\n", (unsigned long long)given);
    } else {
        check(cases == kCases && given == kCasesDigest, "these are not the patches that the digests are of: was tools/tessellation.py changed?", "all patches");
    }
    printf("tessellation: %u patches, %u of them drawn, with %llu triangles\n", cases, drawn, (unsigned long long)triangles);
}

// MARK: - Draws

/// What one patch comes to by itself. false: it is not drawn
static bool alone(const struct BroadcomV3D71Patches *draw, const uint8_t *factors, float counting[6])
{
    struct BroadcomV3D71Patches one = *draw;
    one.step = 0;
    one.factors = factors;
    one.factorBytes = 12;
    one.patchIndices = NULL;
    one.firstPatch = one.baseInstance = 0;
    one.patchCount = one.instances = 1;
    one.mostBytes = 1 << 26;
    struct BroadcomV3D71Divided d;
    const bool there = BroadcomV3D71DividePatches(&one, &d) == kBroadcomV3D71Divided && d.runCount == 1;
    if (there) {
        memcpy(counting, d.patterns[0].factors, sizeof(d.patterns[0].factors));
    }
    BroadcomV3D71FreeDivided(&d);
    __fp16 halves[6];
    memcpy(halves, factors, 12);
    bool wanted = true;
    for (int i = 0; i < (draw->quads ? 4 : 3); i++) {
        wanted = wanted && (float)halves[i] * (float)(__fp16)draw->scale > 0;
    }
    check(there == wanted, "drawn or not", "a patch alone");
    return there;
}

/// The draw's patches one after the other, the plainest way, against what it became
static bool isAsPlain(const struct BroadcomV3D71Patches *draw, const struct BroadcomV3D71Divided *d, const char *name)
{
    uint32_t record = 0, run = 0;
    for (uint64_t n = 0; n < draw->instances; n++) {
        for (uint64_t i = draw->firstPatch; i < (uint64_t)draw->firstPatch + draw->patchCount; i++) {
            uint8_t halves[12] = {0};
            memcpy(halves, (const uint8_t *)draw->factors + (draw->step >= 2 ? (draw->baseInstance + n) * draw->instanceStride : 0)
                               + (draw->step & 1 ? i * (draw->quads ? 12 : 8) : 0), draw->quads ? 12 : 8);
            float counting[6];
            if (!alone(draw, halves, counting)) {
                continue;
            }
            if (!check(record < d->recordCount, "a patch is missing", name)) {
                return false;
            }
            run += record >= d->runs[run].firstRecord + d->runs[run].count;
            const struct BroadcomV3D71PatchRecord *r = &d->records[record++];
            uint32_t number = (uint32_t)i;
            if (draw->patchIndices != NULL) {
                memcpy(&number, (const uint8_t *)draw->patchIndices + 4 * i, 4);
            }
            if (!check(r->patch == number && r->primitive == (uint32_t)i && r->instance == draw->baseInstance + (uint32_t)n && r->step == n, "a wrong record", name)
                || !check(memcmp(counting, d->patterns[d->runs[run].pattern].factors, sizeof(counting)) == 0, "a patch with the pattern of another", name)) {
                return false;
            }
        }
    }
    return check(record == d->recordCount, "patches that are not in the draw", name);
}

static uint64_t bytesOf(const struct BroadcomV3D71Divided *d)
{
    return (uint64_t)d->pointCount * kBroadcomV3D71PointBytes + (uint64_t)d->indexCount * kBroadcomV3D71IndexBytes
         + (uint64_t)d->recordCount * sizeof(struct BroadcomV3D71PatchRecord) + (uint64_t)d->runCount * kBroadcomV3D71RunBytes;
}

static const char *const kAnswers[] = {"divided", "no factors", "no patch indices", "too many patches", "too many bytes", "no memory"};

/// Divides, and expects this answer; with another than "divided" nothing may be left
static bool answers(const struct BroadcomV3D71Patches *draw, enum BroadcomV3D71Division wanted, const char *name)
{
    struct BroadcomV3D71Divided d;
    const long before = gBlocks;
    const enum BroadcomV3D71Division got = BroadcomV3D71DividePatches(draw, &d);
    char what[80];
    snprintf(what, sizeof(what), "the answer is \"%s\", not \"%s\"", kAnswers[got], kAnswers[wanted]);
    bool right = check(got == wanted, what, name);
    if (got != kBroadcomV3D71Divided) {
        right = check(d.patterns == NULL && d.records == NULL && d.runs == NULL && d.runCount == 0 && d.patternCount == 0, "something is left after an error", name) && right;
    }
    BroadcomV3D71FreeDivided(&d);
    return check(gBlocks == before, "memory is not given back", name) && right;
}

/// Draws by chance: grids with few and with many different factors, lists of patches, all steps and strides, and each at its exact limit
static void draws(void)
{
    enum { kDraws = 6000 };
    uint32_t drawn = 0, triangles = 0;
    uint64_t records = 0, runs = 0;
    for (int n = 0; n < kDraws; n++) {
        char name[40];
        snprintf(name, sizeof(name), "draw %d", n);
        const bool quads = chance(2);
        const uint32_t each = quads ? 12 : 8, most = chance(20) == 0 ? 1500 : 40;
        struct BroadcomV3D71Patches draw = {.quads = quads, .counterclockwise = chance(2), .partition = (uint8_t)chance(4), .step = (uint8_t)chance(4),
                                            .largest = most > 40 ? 8 : (const uint32_t[]){64, 16, 2, 8}[chance(4)], .scale = 1, .firstPatch = chance(3) == 0 ? chance(most) : 0,
                                            .patchCount = chance(most), .instances = chance(3) == 0 ? chance(6) : 1, .baseInstance = chance(3) == 0 ? chance(5) : 0,
                                            .mostBytes = 1 << 28};
        if (chance(4) == 0) {
            const float scales[] = {0.5f, 2, 0.1f, 0, -1, NAN, INFINITY, 1e-9f, 1e30f, 1.7f};
            draw.scale = scales[chance(10)];
        }
        const uint64_t last = (uint64_t)draw.firstPatch + draw.patchCount;
        draw.instanceStride = chance(4) == 0 ? 0 : chance(4) == 0 ? 1 + chance(30) : last * each + chance(3) * 4; // also one that lets instances overlap
        const uint64_t end = (draw.step >= 2 && draw.instances != 0 ? ((uint64_t)draw.baseInstance + draw.instances - 1) * draw.instanceStride : 0)
                           + (draw.step & 1 ? last * each : each);
        // just as much memory as the draw reads, so that AddressSanitizer sees a read beyond it, and at odd places
        const uint32_t odd = chance(2);
        uint8_t *factors = malloc(end + odd), *list = malloc(4 * last + odd);
        const uint32_t kind = chance(5);
        __fp16 few[4][6];
        for (int i = 0; i < 24; i++) {
            few[i / 6][i % 6] = kind == 1 ? (__fp16)(chance(12) + 1) : (__fp16)((float)chance(700) / 10);
        }
        for (uint64_t at = 0; at + 2 <= end; at += 2) {
            __fp16 half = few[(at / each / 3 + at / 991) % 4][at % each / 2]; // three neighbours alike
            const uint16_t any = (uint16_t)chance(65536);                       // each number that a half can be
            if (kind == 2 || (kind == 3 && chance(40) == 0)) {
                memcpy(&half, &any, 2);
            } else if (kind == 4) {
                half = (__fp16)((float)chance(300) / 20);
            }
            memcpy(factors + odd + at, &half, 2);
        }
        if (end % 2 != 0) {
            factors[odd + end - 1] = 0;
        }
        draw.factors = factors + odd;
        draw.factorBytes = end;
        if (chance(3) == 0) {
            for (uint64_t i = 0; i < last; i++) {
                const uint32_t number = chance(3) == 0 ? 0xffffffffu - chance(9) : chance(1000);
                memcpy(list + odd + 4 * i, &number, 4);
            }
            draw.patchIndices = list + odd;
            draw.patchIndexBytes = 4 * last;
        }
        struct BroadcomV3D71Divided d;
        struct Written w;
        if (check(BroadcomV3D71DividePatches(&draw, &d) == kBroadcomV3D71Divided, "not divided", name) && holdsTogether(&d, name) && isAsPlain(&draw, &d, name)) {
            for (uint32_t i = 0; i < d.patternCount && d.patternCount < 100; i++) {
                for (uint32_t k = 0; k < i; k++) {
                    check(memcmp(d.patterns[i].factors, d.patterns[k].factors, sizeof(d.patterns[i].factors)) != 0, "a pattern is there twice", name);
                }
            }
            if (d.pointCount < 200000 && write(&d, &w, name)) {
                letGo(&w);
            }
            const uint64_t bytes = bytesOf(&d);
            draw.mostBytes = bytes;
            answers(&draw, kBroadcomV3D71Divided, name);
            draw.mostBytes = bytes - 1;
            if (bytes != 0) {
                answers(&draw, kBroadcomV3D71TooManyBytes, name);
            }
            draw.mostBytes = 1 << 28;
            if (draw.patchCount != 0 && draw.instances != 0) {
                draw.factorBytes--;
                answers(&draw, kBroadcomV3D71LacksFactors, name);
                draw.factorBytes++;
                if (draw.patchIndices != NULL) {
                    draw.patchIndexBytes--;
                    answers(&draw, kBroadcomV3D71LacksPatchIndices, name);
                }
            }
            drawn += d.runCount != 0;
            triangles += d.indexCount / 3;
            records += d.recordCount;
            runs += d.runCount;
        }
        BroadcomV3D71FreeDivided(&d);
        free(factors);
        free(list);
    }
    printf("tessellation: %d draws, %u of them not empty, with %llu records in %llu runs, patterns of %u triangles\n", kDraws, drawn, (unsigned long long)records,
           (unsigned long long)runs, triangles);
}

/// Numbers that an indirect buffer can hold and no program means
static void extremes(void)
{
    __fp16 factors[4096 * 6];
    uint32_t list[4096] = {0};
    for (int i = 0; i < 4096 * 6; i++) {
        factors[i] = 1;
    }
    const struct BroadcomV3D71Patches usual = {.quads = true, .step = 1, .largest = 64, .scale = 1, .factors = factors, .factorBytes = sizeof(factors),
                                               .patchCount = 4096, .instances = 1, .mostBytes = 1 << 26};
    struct BroadcomV3D71Patches draw;
#define WITH(answer, name, ...) (draw = usual, __VA_ARGS__, answers(&draw, answer, name))
    WITH(kBroadcomV3D71Divided, "as many patches as there are factors", (void)0);
    WITH(kBroadcomV3D71Divided, "no patches, and no factors", draw.patchCount = 0, draw.factors = NULL);
    WITH(kBroadcomV3D71Divided, "no instances", draw.instances = 0, draw.factorBytes = 0);
    WITH(kBroadcomV3D71LacksFactors, "no buffer of factors", draw.factors = NULL);
    WITH(kBroadcomV3D71LacksFactors, "one patch too many", draw.patchCount++);
    WITH(kBroadcomV3D71LacksFactors, "the most patches", draw.patchCount = 0xffffffff);
    WITH(kBroadcomV3D71LacksFactors, "a first patch and a count that are more than 32 bits hold", draw.firstPatch = 0xffffffff, draw.patchCount = 2);
    WITH(kBroadcomV3D71LacksFactors, "a base instance and a count that are more than 32 bits hold", draw.step = 2, draw.instanceStride = 12, draw.baseInstance = 0xffffffff,
         draw.instances = 2);
    WITH(kBroadcomV3D71LacksFactors, "a stride that is more than 64 bits hold", draw.step = 3, draw.instanceStride = SIZE_MAX, draw.baseInstance = 7);
    WITH(kBroadcomV3D71LacksFactors, "a place that is more than 64 bits hold", draw.step = 3, draw.instanceStride = SIZE_MAX, draw.baseInstance = 1);
    WITH(kBroadcomV3D71LacksPatchIndices, "a list that is too short", draw.patchIndices = list, draw.patchIndexBytes = sizeof(list) - 1);
    WITH(kBroadcomV3D71LacksPatchIndices, "a list for more than 32 bits hold", draw.step = 0, draw.patchIndices = list, draw.patchIndexBytes = sizeof(list),
         draw.firstPatch = 0xffffffff, draw.patchCount = 0xffffffff);
    // factors that are the same for all patches do not bound their number
    WITH(kBroadcomV3D71TooManyPatches, "the most patches of all", draw.step = 0, draw.patchCount = draw.instances = 0xffffffff);
    WITH(kBroadcomV3D71TooManyBytes, "millions of patches", draw.step = 0, draw.patchCount = 1 << 23);
    WITH(kBroadcomV3D71TooManyBytes, "the most instances", draw.instances = 0xffffffff);
    WITH(kBroadcomV3D71TooManyPatches, "the most instances, and no limit in bytes", draw.instances = 0xffffffff, draw.mostBytes = UINT64_MAX);
    WITH(kBroadcomV3D71TooManyBytes, "no bytes at all", draw.mostBytes = 0);
    // none is drawn, and still it has to end
    __fp16 none[4096 * 6] = {0};
    WITH(kBroadcomV3D71Divided, "the most patches, none drawn", draw.factors = none, draw.step = 0, draw.patchCount = draw.instances = 0xffffffff);
    WITH(kBroadcomV3D71Divided, "the most instances, none drawn", draw.factors = none, draw.instances = 0xffffffff);
    WITH(kBroadcomV3D71Divided, "the most instances without a stride, none drawn", draw.factors = none, draw.step = 3, draw.instances = 0xffffffff);
    WITH(kBroadcomV3D71TooManyPatches, "many instances that overlap, none drawn", draw.factors = none, draw.step = 3, draw.instanceStride = 1, draw.patchCount = 2000,
         draw.instances = 10000);
    // 4,096 patterns of 4,225 points: more than can be counted
    for (int i = 0; i < 4096 * 6; i++) {
        factors[i] = (__fp16)(64 - (float)(i % 6 == 0 ? i / 6 % 64 : i % 6 == 1 ? i / 6 / 64 : 0) / 32);
    }
    WITH(kBroadcomV3D71TooManyBytes, "too many points", draw.partition = 3, draw.mostBytes = UINT64_MAX);
    WITH(kBroadcomV3D71Divided, "nearly too many points", draw.partition = 3, draw.mostBytes = UINT64_MAX, draw.patchCount = kBroadcomV3D71MostRecords / 4225);
    for (int i = 0; i < 4096 * 6; i++) {
        factors[i] = 1;
    }
    // numbers that go round
    struct BroadcomV3D71Divided d;
    draw = usual;
    draw.step = 0;
    draw.firstPatch = draw.baseInstance = 0xffffffff;
    draw.patchCount = draw.instances = 2;
    check(BroadcomV3D71DividePatches(&draw, &d) == kBroadcomV3D71Divided && d.recordCount == 4 && d.runCount == 1 && d.records[0].patch == 0xffffffff && d.records[1].patch == 0
              && d.records[1].instance == 0xffffffff && d.records[2].instance == 0 && d.records[2].step == 1, "wrong records", "numbers that go round");
    BroadcomV3D71FreeDivided(&d);
    // a pipeline's largest factor that no pipeline should have
    for (uint32_t i = 0; i < 4 * 7 * 2; i++) {
        const __fp16 much[6] = {INFINITY, 65504, 100, 64, NAN, -INFINITY};
        draw = usual;
        draw.quads = i & 1;
        draw.partition = (uint8_t)(i / 2 % 4);
        draw.largest = (const uint32_t[]){0, 1, 3, 63, 65, 1000, 0xffffffff}[i / 8];
        draw.factors = much;
        draw.factorBytes = 12;
        draw.patchCount = 1;
        struct Written w;
        if (check(BroadcomV3D71DividePatches(&draw, &d) == kBroadcomV3D71Divided && d.runCount == 1, "not divided", "a largest factor beyond the range")
            && write(&d, &w, "a largest factor beyond the range")) {
            letGo(&w);
        }
        BroadcomV3D71FreeDivided(&d);
    }
    // the most records, to the last one
    WITH(kBroadcomV3D71TooManyPatches, "one record too many", draw.step = 0, draw.patchCount = kBroadcomV3D71MostRecords + 1, draw.mostBytes = UINT64_MAX);
    draw = usual;
    draw.step = 0;
    draw.patchCount = kBroadcomV3D71MostRecords;
    draw.mostBytes = UINT64_MAX;
    check(BroadcomV3D71DividePatches(&draw, &d) == kBroadcomV3D71Divided && d.recordCount == kBroadcomV3D71MostRecords
              && d.records[kBroadcomV3D71MostRecords - 1].patch == kBroadcomV3D71MostRecords - 1, "not divided", "as many records as there may be");
    BroadcomV3D71FreeDivided(&d);
}

/// Memory is refused at the first request, at the second, and so on, until the draw needs no more
static void refusals(void)
{
    enum { kPatches = 700 };
    __fp16 factors[kPatches * 6];
    for (int i = 0; i < kPatches * 6; i++) {
        factors[i] = (__fp16)(1 + (float)(i / 6 % 350) / 100 + (float)(i % 6)); // twice 350 different ones
    }
    const struct BroadcomV3D71Patches draw = {.quads = true, .partition = 3, .step = 1, .largest = 64, .scale = 1, .factors = factors, .factorBytes = sizeof(factors),
                                              .patchCount = kPatches, .instances = 2, .mostBytes = 1 << 26};
    long asked = 0;
    for (;; asked++) {
        struct BroadcomV3D71Divided d;
        gRefuseAfter = asked;
        const enum BroadcomV3D71Division answer = BroadcomV3D71DividePatches(&draw, &d);
        const bool enough = gRefuseAfter > 0;
        gRefuseAfter = -1;
        BroadcomV3D71FreeDivided(&d);
        char name[48];
        snprintf(name, sizeof(name), "memory refused after %ld requests", asked);
        check(answer == (enough ? kBroadcomV3D71Divided : kBroadcomV3D71NoMemoryToDivide) || (!enough && answer == kBroadcomV3D71Divided), "the wrong answer", name);
        if (!check(gBlocks == 0, "memory is not given back", name) || enough || asked == 1000) {
            break;
        }
    }
    check(asked > 15 && asked < 1000, "it asks for memory less often than this test needs, or without end", "memory refused");
    printf("tessellation: memory refused at each of %ld requests\n", asked - 1);
}

/// A grid of 22 x 19 patches with the camera at one edge: all alike, divided by their distance, and the same with fractions
static void speed(void)
{
    enum { kWide = 22, kHigh = 19 };
    static __fp16 factors[kWide * kHigh][6];
    for (int largest = 16; largest <= 64; largest *= 2) {
        for (int kind = 0; kind < 3; kind++) {
            for (int i = 0; i < kWide * kHigh; i++) {
                const float far = (float)(i / kWide) + fabsf((float)(i % kWide) - 10.5f) * 0.3f + 1, less = (float)largest * fminf(1, 3 / far);
                for (int k = 0; k < 6; k++) {
                    factors[i][k] = (__fp16)(kind == 0 ? (float)largest : less);
                }
            }
            const struct BroadcomV3D71Patches draw = {.quads = true, .partition = kind == 2 ? 3 : 0, .step = 1, .largest = (uint32_t)largest, .scale = 1, .factors = factors,
                                                      .factorBytes = sizeof(factors), .patchCount = kWide * kHigh, .instances = 1, .mostBytes = 1 << 26};
            double least[2] = {1e9, 1e9};
            struct BroadcomV3D71Divided d;
            uint32_t patterns = 0, runs = 0;
            uint64_t bytes = 0;
            for (int turn = 0; turn < 300; turn++) {
                struct timespec at[4];
                clock_gettime(CLOCK_MONOTONIC_RAW, &at[0]);
                if (BroadcomV3D71DividePatches(&draw, &d) != kBroadcomV3D71Divided) {
                    return;
                }
                clock_gettime(CLOCK_MONOTONIC_RAW, &at[1]);
                void *points = malloc((size_t)d.pointCount * 8), *indices = malloc((size_t)d.indexCount * 2);
                memset(points, 0, (size_t)d.pointCount * 8); // so that the pages are there
                memset(indices, 0, (size_t)d.indexCount * 2);
                clock_gettime(CLOCK_MONOTONIC_RAW, &at[2]);
                BroadcomV3D71WritePatterns(&d, points, indices);
                clock_gettime(CLOCK_MONOTONIC_RAW, &at[3]);
                for (int k = 0; k < 2; k++) {
                    const struct timespec from = at[2 * k], to = at[2 * k + 1];
                    const double us = (double)(to.tv_sec - from.tv_sec) * 1e6 + (double)(to.tv_nsec - from.tv_nsec) / 1e3;
                    least[k] = us < least[k] ? us : least[k];
                }
                patterns = d.patternCount;
                runs = d.runCount;
                bytes = bytesOf(&d);
                free(points);
                free(indices);
                BroadcomV3D71FreeDivided(&d);
            }
            printf("largest %2d, %-24s %3u patterns, %3u runs, %8llu bytes: divided in %6.2f us, written in %7.2f us\n", largest,
                   (const char *const[]){"all alike", "by distance", "by distance, fractions"}[kind], patterns, runs, (unsigned long long)bytes, least[0], least[1]);
        }
    }
}

int main(int argc, char **argv)
{
    gRefuseAfter = -1;
    if (argc > 1 && strcmp(argv[1], "--speed") == 0) {
        speed();
        return 0;
    }
    if (argc > 2 && strcmp(argv[1], "--reference") == 0) {
        onePatchEach(argc - 2, argv + 2);
        return gFailures != 0;
    }
    onePatchEach(0, NULL);
    draws();
    extremes();
    refusals();
    printf(gFailures == 0 ? "tessellation: all right\n" : "tessellation: %d FAILED\n", gFailures);
    return gFailures != 0;
}
