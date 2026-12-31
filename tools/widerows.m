// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// widerows: lines of pixels in wide colours (formats 550 to 555, ten bits a channel) as the 16-bit floats that the texture unit gets for them: BroadcomV3D71FromExtended() of BroadcomV3D71Pixels.m, which is
// built into this program. Each step of each channel and each alpha has to be what the format says. Lines of 1 to 700 pixels end where a page ends, with nothing behind, and nothing may be written behind the halves.
// And the time: textures that the GPU draws into are in memory that no cache holds, where each load goes to the memory. So a picture out of such memory (a surface with write-combining) may take little longer than to
// fetch its lines and to turn them where a cache has them. tools/widerows.sh runs it, also with mistakes.
#import <IOKit/IOKitLib.h>
#import <IOSurface/IOSurface.h>
#import <sys/mman.h>
#import "BroadcomV3D71Pixels.h"
#import "widerows.h"

extern uint32_t IOSurfaceGetCacheMode(IOSurfaceRef surface); // (in no header)

enum { kMost = 700, kBehind = 64 };
static int gFailed, gLines;

static void failed(NSString *what)
{
    if (gFailed++ < 12) {
        printf("FAILED: %s\n", what.UTF8String);
    }
}

/// Memory whose last bytes are the last that there are: behind it a page that nobody may touch
static uint8_t *untilTheEnd(size_t bytes)
{
    const size_t page = (size_t)getpagesize(), whole = (bytes + page - 1) / page * page;
    uint8_t *const at = mmap(NULL, whole + page, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (at == MAP_FAILED || mprotect(at + whole, page, PROT_NONE) != 0) {
        printf("FAILED: no memory\n");
        exit(1);
    }
    return at + whole;
}

static void lines(void)
{
    uint8_t *const pixelsEnd = untilTheEnd(kMost * 8), *const alphasEnd = untilTheEnd(kMost);
    uint16_t halves[4 * kMost + kBehind], right[4];
    uint32_t random = 2463534242u;
    for (unsigned format = 550; format <= 555; format++) {
        for (int curved = 0; curved < 2; curved++) {
            const uint32_t bytes = wideBytes(format);
            unsigned step = 0; // so that each comes in each channel
            for (NSUInteger count = 1; count <= kMost; count++) {
                uint8_t *const pixels = pixelsEnd - count * bytes, *const alphas = alphasEnd - count;
                for (NSUInteger i = 0; i < count; i++, step++) {
                    random ^= random << 13;
                    random ^= random >> 17;
                    random ^= random << 5;
                    const unsigned channels[4] = {step & 1023, (step * 7 + 300) & 1023, (step * 13 + 701) & 1023, (step * 3 + 100) & 1023};
                    if (bytes == 8) { // the six bits below a channel are nobody's
                        uint16_t words[4];
                        for (int k = 0; k < 4; k++) {
                            words[k] = (uint16_t)(channels[k] << 6 | (random >> (6 * k) & 63));
                        }
                        memcpy(pixels + 8 * i, words, 8);
                    } else {
                        const uint32_t word = channels[0] | channels[1] << 10 | channels[2] << 20 | random << 30;
                        memcpy(pixels + 4 * i, &word, 4);
                    }
                    alphas[i] = (uint8_t)(step * 5 + (random >> 24 & 1));
                }
                memset(halves, 0x5a, sizeof(halves));
                BroadcomV3D71FromExtended((MTLPixelFormat)format, curved, halves, pixels, format <= 551 ? alphas : NULL, count);
                gLines++;
                for (NSUInteger i = 0; i < count; i++) {
                    wideHalves(format, curved, pixels + i * bytes, alphas[i], right);
                    if (memcmp(halves + 4 * i, right, sizeof(right)) != 0) {
                        failed([NSString stringWithFormat:@"format %u%s, a line of %lu pixels: pixel %lu is %04x %04x %04x %04x, and has to be %04x %04x %04x %04x", format, curved ? " with the curve" : "",
                                                          (unsigned long)count, (unsigned long)i, halves[4 * i], halves[4 * i + 1], halves[4 * i + 2], halves[4 * i + 3], right[0], right[1], right[2], right[3]]);
                        break;
                    }
                }
                for (NSUInteger i = 4 * count; i < 4 * count + kBehind; i++) {
                    if (halves[i] != 0x5a5a) {
                        failed([NSString stringWithFormat:@"format %u, a line of %lu pixels: something is written behind it", format, (unsigned long)count]);
                        break;
                    }
                }
            }
        }
    }
}

/// The least of several times, in microseconds
static double least(void (^work)(void))
{
    double best = 1e9;
    for (int k = 0; k < 7; k++) {
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        work();
        best = MIN(best, (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000);
    }
    return best;
}

/// 1000 x 125 pixels, as a notification of Notification Center's has them
static void times(void)
{
    enum { kWidth = 1000, kHeight = 125, kColours = kWidth * 8, kRow = kColours + 1024 };
    const IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(kRow / 4), (id)kIOSurfaceHeight: @(kHeight), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @(kRow),
                                                                             (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA'), (id)kIOSurfaceCacheMode: @(kIOMapWriteCombineCache)});
    if (surface == NULL || IOSurfaceGetCacheMode(surface) != kIOMapWriteCombineCache) {
        failed(@"no surface that no cache holds");
        return;
    }
    IOSurfaceLock(surface, 0, NULL);
    uint8_t *const slow = IOSurfaceGetBaseAddress(surface), *const quick = malloc(kRow * kHeight);
    uint16_t *const halves = malloc(kWidth * 8);
    memset(quick, 0x5b, kRow * kHeight);
    memcpy(slow, quick, kRow * kHeight);
    for (unsigned format = 550; format <= 555; format += 2) {
        const size_t bytes = kWidth * wideBytes(format), more = format <= 551 ? kWidth : 0;
        void (^turns)(const uint8_t *) = ^(const uint8_t *rows) {
            for (int y = 0; y < kHeight; y++) {
                BroadcomV3D71FromExtended((MTLPixelFormat)format, NO, halves, rows + y * kRow, rows + y * kRow + kColours, kWidth);
            }
        };
        const double out = least(^{ turns(slow); }), cached = least(^{ turns(quick); }), fetched = least(^{
            for (int y = 0; y < kHeight; y++) {
                memcpy(quick + y * kRow, slow + y * kRow, bytes);
                memcpy(quick + y * kRow + kColours, slow + y * kRow + kColours, more);
            }
        });
        const double times = out / (fetched + cached);
        printf("format %u, 1000 x 125: %.0f us out of memory that no cache holds; %.0f to fetch it, %.0f to turn it: %.1f times both\n", format, out, fetched, cached, times);
        if (times > 2.5) {
            failed([NSString stringWithFormat:@"format %u: the lines are not fetched as a whole", format]);
        }
    }
    IOSurfaceUnlock(surface, 0, NULL);
    CFRelease(surface);
}

int main(void)
{
    @autoreleasepool {
        lines();
        times();
        printf(gFailed == 0 ? "widerows: ok: %d lines\n" : "widerows: FAILED, %d lines\n", gLines);
        return gFailed != 0;
    }
}
