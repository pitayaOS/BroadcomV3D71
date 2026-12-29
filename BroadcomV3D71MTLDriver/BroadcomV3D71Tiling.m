// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0 AND MIT

//
//  BroadcomV3D71Tiling.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Tiling.h"
#import <arm_neon.h>
#import <stdatomic.h>
#import <sys/sysctl.h>

// The GPU reads memory in pages of 4 KiB, eight of them in a cache; a row of UIF blocks of four is 1 KiB
enum { kPage = 4096, kPageCache = kPage * 8, kUIFRow = 4 * 4 * 64 };
enum { kPageRows = kPage / kUIFRow, kCacheRows = kPageCache / kUIFRow };
enum { kPageRowsAndAHalf = kPageRows * 3 / 2, kCacheLessPageAndAHalf = kCacheRows - kPageRowsAndAHalf };

static uint32_t utileWidth(uint32_t pixelBytes)
{
    return pixelBytes <= 2 ? 8 : pixelBytes <= 8 ? 4 : 2;
}

static uint32_t utileHeight(uint32_t pixelBytes)
{
    return pixelBytes == 1 ? 8 : pixelBytes <= 4 ? 4 : 2;
}

static uint32_t alignTo(uint32_t value, uint32_t to)
{
    return (value + to - 1) / to * to;
}

static uint32_t minify(uint32_t size, uint32_t level)
{
    return MAX(size >> level, 1u);
}

/// From level 1 down the sizes are of powers of two, those of level 1 rounded up, of blocks if there are any (Mesa's
/// v3d_get_dimension_mpad). Level 0's, in pixels
static uint32_t potOfLevel1(uint32_t size, uint32_t block)
{
    const uint32_t one = alignTo(minify(size, 1), block) / block;
    uint32_t pot = 1;
    while (pot < one) {
        pot <<= 1;
    }
    return 2 * pot * block;
}

/// UIF blocks of padding so that a level does not start where the GPU's page cache ends up reading one bank (v3d_get_ub_pad)
static uint32_t ubPad(uint32_t pixelBytes, uint32_t height)
{
    const uint32_t blockHeight = 2 * utileHeight(pixelBytes), rows = height / blockHeight, inCache = rows % kCacheRows;
    if (inCache == 0) {
        return 0;
    }
    if (inCache < kPageRowsAndAHalf) {
        return rows < kCacheRows ? 0 : kPageRowsAndAHalf - inCache;
    }
    if (inCache > kCacheLessPageAndAHalf) {
        return kCacheRows - inCache;
    }
    return 0;
}

BOOL BroadcomV3D71MiptreeMake(uint32_t width, uint32_t height, uint32_t depth, uint32_t levels, uint32_t layers, BOOL deep,
                              struct BroadcomV3D71Block block, struct BroadcomV3D71Miptree *tree)
{
    const uint32_t pixelBytes = block.bytes;
    if (block.width == 0 || block.height == 0 || levels == 0 || levels > 15 || width == 0 || height == 0 || depth == 0 || layers == 0 || width > 16384 || height > 16384
        || (pixelBytes != 1 && pixelBytes != 2 && pixelBytes != 4 && pixelBytes != 8 && pixelBytes != 16)) {
        return NO;
    }
    *tree = (struct BroadcomV3D71Miptree){.pixelBytes = pixelBytes, .levels = levels, .layers = layers, .deep = deep};
    const uint32_t utileW = utileWidth(pixelBytes), utileH = utileHeight(pixelBytes), blockW = 2 * utileW, blockH = 2 * utileH;
    const uint32_t potWidth = potOfLevel1(width, block.width), potHeight = potOfLevel1(height, block.height), potDepth = potOfLevel1(depth, 1);
    uint64_t offset = 0;
    // from the smallest level to the largest, which is last in memory
    for (int i = (int)levels - 1; i >= 0; i--) {
        struct BroadcomV3D71Level *l = &tree->level[i];
        // the sizes are halved in pixels, and what is left is counted in blocks
        l->width = alignTo(minify(width, (uint32_t)i), block.width) / block.width;
        l->height = alignTo(minify(height, (uint32_t)i), block.height) / block.height;
        l->depth = deep ? minify(depth, (uint32_t)i) : 1;
        uint32_t w = i < 2 ? l->width : alignTo(minify(potWidth, (uint32_t)i), block.width) / block.width;
        uint32_t h = i < 2 ? l->height : alignTo(minify(potHeight, (uint32_t)i), block.height) / block.height;
        const uint32_t d = !deep ? 1 : i < 1 ? depth : minify(potDepth, (uint32_t)i);
        if (w <= utileW || h <= utileH) {
            l->tiling = kBroadcomV3D71LinearTile;
            w = alignTo(w, utileW);
            h = alignTo(h, utileH);
        } else if (w <= blockW) {
            l->tiling = kBroadcomV3D71UBLinear1;
            w = alignTo(w, blockW);
            h = alignTo(h, blockH);
        } else if (w <= 2 * blockW) {
            l->tiling = kBroadcomV3D71UBLinear2;
            w = alignTo(w, 2 * blockW);
            h = alignTo(h, blockH);
        } else {
            w = alignTo(w, 4 * blockW);
            h = alignTo(h, blockH);
            l->ubPad = ubPad(pixelBytes, h);
            h += l->ubPad * blockH;
            l->tiling = (h / blockH) % kCacheRows == 0 ? kBroadcomV3D71UIFXor : kBroadcomV3D71UIF;
        }
        l->offset = (uint32_t)offset;
        l->stride = w * pixelBytes;
        l->paddedHeight = h;
        l->size = h * l->stride;
        uint64_t total = (uint64_t)l->size * d;
        // the GPU puts level 1 at a page if it or a smaller level could have its columns moved
        if (i == 1 && w > 4 * blockW && h > kCacheLessPageAndAHalf * blockH) {
            total = (total + kPage - 1) / kPage * kPage;
        }
        offset += total;
        if (offset > UINT32_MAX / 2) {
            return NO;
        }
    }
    // level 0 at a page, the smaller levels before it moved along
    const uint32_t move = alignTo(tree->level[0].offset, kPage) - tree->level[0].offset;
    for (uint32_t i = 0; i < levels; i++) {
        tree->level[i].offset += move;
    }
    offset += move;
    tree->layerStride = deep ? tree->level[0].size : alignTo(tree->level[0].offset + tree->level[0].size, 64);
    const uint64_t bytes = deep ? offset : offset + (uint64_t)tree->layerStride * (layers - 1);
    if (bytes > UINT32_MAX / 2) {
        return NO;
    }
    tree->bytes = (uint32_t)bytes;
    return YES;
}

uint32_t BroadcomV3D71MiptreeOffset(const struct BroadcomV3D71Miptree *tree, uint32_t level, uint32_t layer, uint32_t z)
{
    const struct BroadcomV3D71Level *l = &tree->level[level];
    return tree->deep ? l->offset + z * l->size : l->offset + layer * tree->layerStride;
}

/// Where a utile's 64 bytes are in a picture of the level, for the utile at (ux, uy) in utiles
static uint32_t utileOffset(const struct BroadcomV3D71Level *l, uint32_t pixelBytes, uint32_t ux, uint32_t uy)
{
    const uint32_t utileH = utileHeight(pixelBytes);
    switch (l->tiling) {
    case kBroadcomV3D71LinearTile:
        return 64 * (ux + uy); // one of them is 0: utiles along one row or one column
    case kBroadcomV3D71UBLinear1:
    case kBroadcomV3D71UBLinear2: {
        const uint32_t columns = l->tiling == kBroadcomV3D71UBLinear1 ? 1 : 2;
        return 256 * ((uy / 2) * columns + ux / 2) + (ux & 1) * 64 + (uy & 1) * 128;
    }
    default: {
        uint32_t bx = ux / 2, by = uy / 2;
        if (l->tiling == kBroadcomV3D71UIFXor && ((bx / 4) & 1)) {
            by ^= 0x10;
        }
        const uint32_t blocksHigh = l->paddedHeight / (2 * utileH);
        const uint32_t block = (bx / 4) * blocksHigh * 4 + bx % 4 + by * 4;
        return 256 * block + (uy & 1) * 128 + (ux & 1) * 64;
    }
    }
}

/// One whole utile's lines, each `LINE` bytes, a size the compiler knows: it copies them with vector moves, not memcpy's calls
#define MOVE_UTILE(LINE)                                                                                                       \
    for (uint32_t line = 0; line < utileH; line++) {                                                                            \
        uint8_t *a = utile + line * (LINE), *b = lines + line * rowBytes;                                                       \
        if (toPicture) {                                                                                                       \
            __builtin_memcpy(a, b, LINE);                                                                                      \
        } else {                                                                                                               \
            __builtin_memcpy(b, a, LINE);                                                                                      \
        }                                                                                                                      \
    }

/// A whole UIF block, four utiles in 256 bytes, to or from its lines: 16 of 16 bytes, 8 of 32 or 4 of 64. The block's own bytes are written
/// one after the other, whole cache lines in pairs of registers; of the lines as much is read at once as the block has of one: where no
/// cache holds them each read goes to memory, and so a read of 16 bytes costs as much there as one of 32.
static inline __attribute__((always_inline)) void moveBlock(uint32_t cpp, uint8_t *block, uint8_t *lines, NSUInteger row, BOOL toPicture)
{
    uint8_t *b[2] = {block, block + 128}; // the upper two utiles, and the lower two
    if (cpp == 1) {                       // utiles of 8 x 8
        for (int half = 0; half < 2; half++, lines += 8 * row) {
            for (int y = 0; y < 4; y++) { // two lines of both utiles
                uint8_t *one = lines + 2 * y * row, *two = one + row, *left = b[half] + 16 * y, *right = left + 64;
                if (toPicture) {
                    const uint64x2_t p = vld1q_u64((const uint64_t *)(const void *)one), q = vld1q_u64((const uint64_t *)(const void *)two);
                    vst1q_u64((uint64_t *)(void *)left, vzip1q_u64(p, q));
                    vst1q_u64((uint64_t *)(void *)right, vzip2q_u64(p, q));
                } else {
                    const uint64x2_t p = vld1q_u64((const uint64_t *)(const void *)left), q = vld1q_u64((const uint64_t *)(const void *)right);
                    vst1q_u64((uint64_t *)(void *)one, vzip1q_u64(p, q));
                    vst1q_u64((uint64_t *)(void *)two, vzip2q_u64(p, q));
                }
            }
        }
    } else if (cpp <= 4) { // 8 x 4 pixels of two bytes, or 4 x 4 of four: four lines of 16 bytes
        for (int half = 0; half < 2; half++, lines += 4 * row) {
            uint8x16_t l[4], r[4];
            for (int y = 0; y < 4; y++) {
                const uint8_t *from = toPicture ? lines + y * row : b[half] + 16 * y;
                l[y] = vld1q_u8(from);
                r[y] = vld1q_u8(from + (toPicture ? 16 : 64));
            }
            for (int y = 0; y < 4; y++) {
                vst1q_u8(toPicture ? b[half] + 16 * y : lines + y * row, l[y]);
                if (!toPicture) {
                    vst1q_u8(lines + y * row + 16, r[y]);
                }
            }
            for (int y = 0; toPicture && y < 4; y++) {
                vst1q_u8(b[half] + 64 + 16 * y, r[y]);
            }
        }
    } else { // 4 x 2 pixels of eight bytes, or 2 x 2 of sixteen: two lines of 32 bytes
        for (int half = 0; half < 2; half++, lines += 2 * row) {
            uint8x16_t q[8]; // the first line's 64 bytes, then the second's
            for (int k = 0; k < 8; k++) {
                q[k] = vld1q_u8(toPicture ? lines + k / 4 * row + 16 * (k % 4) : b[half] + 64 * (k / 2 % 2) + 32 * (k / 4) + 16 * (k % 2));
            }
            for (int k = 0; k < 8; k++) { // the left utile, then the right one; or the lines
                if (toPicture) {
                    vst1q_u8(b[half] + 16 * k, q[4 * (k / 2 % 2) + 2 * (k / 4) + k % 2]);
                } else {
                    vst1q_u8(lines + k / 4 * row + 16 * (k % 4), q[k]);
                }
            }
        }
    }
}

/// Two UIF blocks beside each other, of pixels of two or four bytes: of each line 64 bytes at once, which is all that a cache line has, or a burst of
/// the memory where no cache holds them. A block alone takes 32, and each line goes to memory twice. (Of eight and sixteen bytes a block has 64.)
static inline __attribute__((always_inline)) void moveTwoBlocks(uint8_t *block, uint8_t *lines, NSUInteger row, BOOL toPicture)
{
    for (int half = 0; half < 2; half++, block += 128, lines += 4 * row) {
        uint8x16_t q[4][4]; // four lines
        for (int y = 0; y < 4; y++) {
            for (int k = 0; k < 4; k++) {
                q[y][k] = vld1q_u8(toPicture ? lines + y * row + 16 * k : block + 256 * (k / 2) + 64 * (k % 2) + 16 * y);
            }
        }
        if (toPicture) {
            for (int k = 0; k < 4; k++) {
                for (int y = 0; y < 4; y++) {
                    vst1q_u8(block + 256 * (k / 2) + 64 * (k % 2) + 16 * y, q[y][k]);
                }
            }
        } else {
            for (int y = 0; y < 4; y++) {
                for (int k = 0; k < 4; k++) {
                    vst1q_u8(lines + y * row + 16 * k, q[y][k]);
                }
            }
        }
    }
}

// A picture in memory that the CPU caches and the GPU does not look into: what is written goes out of the caches as soon as it is there, and what is read is forgotten before, all of
// the band in one pass. Measured under Linux on a Raspberry Pi 5 (85 MB): a block written out as it is done takes 19.9 ms, and a pass after them all 24.4; but to forget block by
// block while reading takes 45 ms, a pass before 37. `past`: how far from
// the CPU's bytes the GPU's lie, for tools (V3DCACHED=2), or 0: the same ones. NULL: nothing of this.
enum { kLine = 64, kUtile = 64, kFour = 1024 }; // bytes

static inline __attribute__((always_inline)) void outOfCaches(const uint8_t *bytes, NSUInteger count)
{
    for (NSUInteger i = 0; i < count; i += kLine) {
        __asm__ volatile("dc civac, %0" : : "r"(bytes + i) : "memory");
    }
}

static inline __attribute__((always_inline)) void toMemory(uint8_t *bytes, NSUInteger count, const ptrdiff_t *past)
{
    if (past != NULL) {
        if (*past != 0) {
            memcpy(bytes + *past, bytes, count);
        }
        outOfCaches(bytes, count);
    }
}

static inline __attribute__((always_inline)) void forget(uint8_t *bytes, NSUInteger count, const ptrdiff_t *past)
{
    outOfCaches(bytes, count); // a read of the same line that comes later waits for it
    if (*past != 0) {
        memcpy(bytes, bytes + *past, count);
    }
}

static inline __attribute__((always_inline)) void fromMemory(uint8_t *bytes, NSUInteger count, const ptrdiff_t *past)
{
    if (past != NULL) {
        forget(bytes, count, past);
        for (NSUInteger i = 0; i < count; i += kLine) {
            __builtin_prefetch(bytes + i);
        }
    }
}

/// The whole blocks from (left, top) up to (right, bottom), in blocks, of a level in UIF: `raster` is the first one's first line
static inline __attribute__((always_inline)) void moveBlocksOf(uint32_t cpp, const struct BroadcomV3D71Level *l, uint32_t left, uint32_t top, uint32_t right,
                                                               uint32_t bottom, uint8_t *raster, NSUInteger rowBytes, uint8_t *picture, BOOL toPicture,
                                                               const ptrdiff_t *past)
{
    const uint32_t lines = 2 * utileHeight(cpp), across = 2 * utileWidth(cpp) * cpp; // of a block: its lines, and the bytes of one
    const NSUInteger column = (NSUInteger)l->paddedHeight / lines * 1024;            // from a column of four blocks to the next
    const uint32_t moved = l->tiling == kBroadcomV3D71UIFXor ? 0x10 : 0;
#define FOUR(C, BY) (picture + (C) * column + (NSUInteger)((BY) ^ (((C) & 1) != 0 ? moved : 0)) * kFour)
    for (uint32_t c = left / 4; !toPicture && past != NULL && c < (right + 3) / 4; c++) {
        for (uint32_t by = top; by < bottom; by++) {
            forget(FOUR(c, by), kFour, past);
        }
    }
    for (uint32_t by = top; by < bottom; by++, raster += lines * rowBytes) {
        uint8_t *at = raster;
        for (uint32_t bx = left; bx < right;) {
            uint8_t *four = FOUR(bx / 4, by);
            const uint32_t begin = bx, end = MIN((bx / 4 + 1) * 4, right);
            for (; (cpp == 2 || cpp == 4) && bx % 2 == 0 && bx + 2 <= end; bx += 2, at += 2 * across) {
                moveTwoBlocks(four + 256 * (bx % 4), at, rowBytes, toPicture);
            }
            for (; bx < end; bx++, at += across) {
                moveBlock(cpp, four + 256 * (bx % 4), at, rowBytes, toPicture);
            }
            if (toPicture) {
                toMemory(four + 256 * (begin % 4), 256 * (end - begin), past);
            }
        }
    }
#undef FOUR
}

static void moveBlocks(const struct BroadcomV3D71Level *l, uint32_t cpp, uint32_t left, uint32_t top, uint32_t right, uint32_t bottom, uint8_t *raster,
                       NSUInteger rowBytes, uint8_t *picture, BOOL toPicture, const ptrdiff_t *past)
{
    // a loop of its own for each size and way
#define MOVE_BLOCKS(CPP)                                                                                                        \
    case CPP:                                                                                                                   \
        if (toPicture) {                                                                                                        \
            moveBlocksOf(CPP, l, left, top, right, bottom, raster, rowBytes, picture, YES, past);                               \
        } else {                                                                                                                \
            moveBlocksOf(CPP, l, left, top, right, bottom, raster, rowBytes, picture, NO, past);                                \
        }                                                                                                                       \
        break;
    switch (cpp) {
        MOVE_BLOCKS(1)
        MOVE_BLOCKS(2)
        MOVE_BLOCKS(4)
        MOVE_BLOCKS(8)
        MOVE_BLOCKS(16)
    default: break;
    }
#undef MOVE_BLOCKS
}

/// The utiles of rows `first` to `last` (in utiles) of a picture, as far as they are in `rect`, between its lines and the picture
static void moveUtiles(const struct BroadcomV3D71Level *l, uint32_t cpp, struct BroadcomV3D71Rect rect, uint8_t *raster, NSUInteger rowBytes,
                     uint8_t *picture, BOOL toPicture, uint32_t first, uint32_t last, const ptrdiff_t *past)
{
    const uint32_t utileW = utileWidth(cpp), utileH = utileHeight(cpp), lineBytes = utileW * cpp;
    const uint32_t right = rect.x + rect.width, bottom = rect.y + rect.height;
    for (uint32_t uy = first; uy < last; uy++) {
        const uint32_t top = MAX(uy * utileH, rect.y), count = MIN((uy + 1) * utileH, bottom) - top;
        for (uint32_t ux = rect.x / utileW; ux * utileW < right; ux++) {
            const uint32_t left = MAX(ux * utileW, rect.x), bytes = (MIN((ux + 1) * utileW, right) - left) * cpp;
            uint8_t *utile = picture + utileOffset(l, cpp, ux, uy);
            uint8_t *lines = raster + (NSUInteger)(top - rect.y) * rowBytes + (NSUInteger)(left - rect.x) * cpp;
            const BOOL whole = count == utileH && bytes == lineBytes;
            if (!toPicture || !whole) { // (one that is written in part has to be as it is in the memory before)
                fromMemory(utile, kUtile, past);
            }
            if (whole && lineBytes == 8) {
                MOVE_UTILE(8);
            } else if (whole && lineBytes == 16) {
                MOVE_UTILE(16);
            } else if (whole && lineBytes == 32) {
                MOVE_UTILE(32);
            } else {
                uint8_t *part = utile + (top - uy * utileH) * lineBytes + (left - ux * utileW) * cpp;
                for (uint32_t line = 0; line < count; line++) {
                    uint8_t *a = part + line * lineBytes, *b = lines + line * rowBytes;
                    memcpy(toPicture ? a : b, toPicture ? b : a, bytes);
                }
            }
            if (toPicture) {
                toMemory(utile, kUtile, past);
            }
        }
    }
}

/// The same, with what of it is whole UIF blocks by blocks, and the edges around them by utiles
static void moveRows(const struct BroadcomV3D71Level *l, uint32_t cpp, struct BroadcomV3D71Rect rect, uint8_t *raster, NSUInteger rowBytes,
                     uint8_t *picture, BOOL toPicture, uint32_t first, uint32_t last, const ptrdiff_t *past)
{
    const uint32_t utileH = utileHeight(cpp), blockW = 2 * utileWidth(cpp), blockH = 2 * utileH;
    // the part of the rectangle that these rows are
    const uint32_t y = MAX(rect.y, first * utileH), end = MIN(rect.y + rect.height, last * utileH), x = rect.x, right = rect.x + rect.width;
    const uint32_t left = (x + blockW - 1) / blockW, over = right / blockW, top = (y + blockH - 1) / blockH, under = end / blockH;
    if (l->tiling < kBroadcomV3D71UIF || left >= over || top >= under || end <= y) {
        moveUtiles(l, cpp, rect, raster, rowBytes, picture, toPicture, first, last, past);
        return;
    }
#define PART(X, Y, RIGHT, BOTTOM)                                                                                               \
    if ((X) < (RIGHT) && (Y) < (BOTTOM)) {                                                                                      \
        const struct BroadcomV3D71Rect part = {(X), (Y), (RIGHT) - (X), (BOTTOM) - (Y)};                                        \
        moveUtiles(l, cpp, part, raster + (NSUInteger)((Y) - rect.y) * rowBytes + (NSUInteger)((X) - rect.x) * cpp, rowBytes, picture, toPicture, \
                   (Y) / utileH, ((BOTTOM) + utileH - 1) / utileH, past);                                                       \
    }
    PART(x, y, right, top * blockH);                                  // above
    PART(x, top * blockH, left * blockW, under * blockH);             // at the left
    moveBlocks(l, cpp, left, top, over, under, raster + (NSUInteger)(top * blockH - rect.y) * rowBytes + (NSUInteger)(left * blockW - x) * cpp, rowBytes,
               picture, toPicture, past);
    PART(over * blockW, top * blockH, right, under * blockH);         // at the right
    PART(x, under * blockH, right, end);                              // below
#undef PART
}

void BroadcomV3D71MoveRect(const struct BroadcomV3D71Level *l, uint32_t cpp, struct BroadcomV3D71Rect rect, uint8_t *raster, NSUInteger rowBytes,
                           uint8_t *picture, BOOL toPicture)
{
    BroadcomV3D71MoveRectOf(l, cpp, rect, raster, rowBytes, picture, toPicture, NO);
}

void BroadcomV3D71MoveRectOf(const struct BroadcomV3D71Level *l, uint32_t cpp, struct BroadcomV3D71Rect rect, uint8_t *raster, NSUInteger rowBytes,
                             uint8_t *picture, BOOL toPicture, BOOL cached)
{
    BroadcomV3D71MoveRectPast(l, cpp, rect, raster, rowBytes, picture, toPicture, cached, NULL);
}

/// How many cores copy one large picture at most; 0: as many as there are. V3DCORES=<n>, or the start argument v3dcores=<n>. Under Linux on a Raspberry Pi 5 two are quicker than four, by
/// 4 to 18 ms for 85 MB: the memory is the limit
static uint32_t coresForCopies(void)
{
    static uint32_t cores;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DCORES");
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        if (said == NULL && sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) == 0) {
            said = strstr(arguments, "v3dcores=");
            said = said != NULL ? said + strlen("v3dcores=") : NULL;
        }
        const int number = said != NULL ? atoi(said) : 0;
        cores = number > 0 ? (uint32_t)number : 0;
    });
    return cores;
}

void BroadcomV3D71MoveRectPast(const struct BroadcomV3D71Level *l, uint32_t cpp, struct BroadcomV3D71Rect rect, uint8_t *raster, NSUInteger rowBytes,
                               uint8_t *picture, BOOL toPicture, BOOL cached, const ptrdiff_t *past)
{
    if (rect.width == 0 || rect.height == 0) {
        return;
    }
    const uint32_t utileH = utileHeight(cpp), begin = rect.y / utileH, rows = (rect.y + rect.height + utileH - 1) / utileH - begin;
    // A large picture in bands of rows, one for each core: a screen's 8 MB is a frame's time for one core of the Pi. Not out of the caches: there one
    // core has all that the memory gives (7.0 ms for 4K, and 9.1 with four), and the other three would only be in the GPU's way.
    const NSUInteger bytes = (NSUInteger)rect.width * rect.height * cpp;
    const uint32_t cores = coresForCopies(), bands = bytes >= 512 * 1024 && !cached && cores != 1 ? MIN(8u, rows) : 1;
    if (bands <= 1) {
        moveRows(l, cpp, rect, raster, rowBytes, picture, toPicture, begin, begin + rows, past);
        if (past != NULL) {
            __asm__ volatile("dsb sy" : : : "memory"); // all of it is there before the GPU hears of it
        }
        return;
    }
    void (^move)(size_t) = ^(size_t band) {
        // (each begins at a UIF block, which is two utiles high)
        const uint32_t first = band == 0 ? begin : (begin + (uint32_t)(rows * band / bands)) & ~1u;
        const uint32_t last = band + 1 == bands ? begin + rows : (begin + (uint32_t)(rows * (band + 1) / bands)) & ~1u;
        moveRows(l, cpp, rect, raster, rowBytes, picture, toPicture, first, last, past);
        if (past != NULL) {
            __asm__ volatile("dsb sy" : : : "memory");
        }
    };
    if (cores == 0 || cores >= bands) {
        dispatch_apply(bands, DISPATCH_APPLY_AUTO, move);
        return;
    }
    __block _Atomic uint32_t next = 0;
    dispatch_apply(cores, DISPATCH_APPLY_AUTO, ^(size_t core) {
        (void)core;
        for (uint32_t band; (band = atomic_fetch_add(&next, 1)) < bands;) {
            move(band);
        }
    });
}

void BroadcomV3D71Untile(const struct BroadcomV3D71Miptree *tree, uint32_t level, uint32_t layer, uint32_t z, const uint8_t *copy,
                         uint8_t *to, NSUInteger rowBytes)
{
    const struct BroadcomV3D71Level *l = &tree->level[level];
    const struct BroadcomV3D71Rect whole = {0, 0, l->width, l->height};
    BroadcomV3D71MoveRect(l, tree->pixelBytes, whole, to, rowBytes, (uint8_t *)copy + BroadcomV3D71MiptreeOffset(tree, level, layer, z), NO);
}
