// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  filmrules.m
//
//  filmrules <case>: how many programs for known numbers BroadcomV3D71KnownDraws.h has made, when, and which draws had one, for programs that run for days: its file as it is, with a clock
//  and a compiler of its own, for which a day is over at once. No GPU and no driver. tools/filmrules.sh builds it, and says what has to hold.
//
#import <Foundation/Foundation.h>
#include <time.h>

static uint64_t gNow = 1000000000; // nanoseconds
static uint64_t told(clockid_t clock) { return clock == CLOCK_UPTIME_RAW ? gNow : 0; }
#define clock_gettime_nsec_np told
#import "BroadcomV3D71KnownDraws.m"
#undef clock_gettime_nsec_np

enum { kInstructions = 81, kKnown = 43, kNumbers = 256 };

@implementation BroadcomV3D71Device
- (void)note:(NSString *)text {}
@end

BOOL BroadcomV3D71KnowsArguments(void) { return YES; }
BOOL BroadcomV3D71KnowsAtOnce(void) { return NO; }
uint8_t BroadcomV3D71PixelsOf(const uint64_t *code, uint32_t instructions) { return 0; }
uint8_t BroadcomV3D71Touches(const struct v3dc_pipeline *programs) { return 1; }
static NSMutableArray<dispatch_block_t> *gWork; // what waits for the thread that makes programs
void BroadcomV3D71MakesBeside(dispatch_block_t work) { [gWork addObject:work]; }

static uint64_t gTakes = 200000000; // nanoseconds for a program: about what the Pi takes for a film's
static uint64_t gMade, gSpent;      // of the case
static BOOL gBusy;                  // that thread has no time
static uint32_t gFails;             // so many of the next compiles give nothing
static BOOL gRefused;               // the general program is not the one that is calculated as it is written

@interface Pipeline : NSObject {
@public
    BroadcomV3D71KnownDraws *draws;
}
@end
@implementation Pipeline
@end

@interface Holder : NSObject {
@public
    struct v3dc_pipeline programs;
    struct BroadcomV3D71Drawing drawing;
}
@end
@implementation Holder
@end

static Holder *programsOf(uint32_t instructions)
{
    Holder *h = [Holder new];
    h->programs.fragment.instructions = instructions;
    h->programs.fragment_buffers = 1 << 1;
    h->programs.render_targets = 1;
    h->drawing.touches = 1;
    h->drawing.programs = &h->programs;
    return h;
}

static Pipeline *pipeline(void)
{
    static Holder *general;
    static BroadcomV3D71Device *device; // (never let go of: it is none)
    general = general ?: programsOf(kInstructions);
    device = device ?: [BroadcomV3D71Device alloc];
    Pipeline *p = [Pipeline new];
    p->draws = [BroadcomV3D71KnownDraws of:&general->drawing device:device maker:^id(const struct v3dc_known *known, uint32_t count, const struct BroadcomV3D71Drawing **drawing) {
        gNow += gTakes / (count == 0 ? 2 : 1);
        gSpent += gTakes / (count == 0 ? 2 : 1);
        if (count == 0) {
            return gRefused ? NSNull.null : general;
        }
        gMade++;
        if (gFails != 0) {
            gFails--;
            return nil;
        }
        Holder *h = programsOf(kKnown);
        memset(&h->programs.fragment_used, 0, sizeof(h->programs.fragment_used));
        for (uint32_t bit = 0; bit < kNumbers / 4; bit++) {
            h->programs.fragment_used.words[bit / 32] |= 1u << bit % 32;
        }
        *drawing = &h->drawing;
        return h;
    }];
    return p;
}

/// A draw of `pixels` with numbers named by one, and then `after` nanoseconds. Whether it has a program for them
static BOOL draw(Pipeline *p, uint64_t numbers, uint64_t pixels, uint64_t after)
{
    uint64_t bytes[kNumbers / 8];
    for (int i = 0; i < kNumbers / 8; i++) {
        bytes[i] = numbers * 0x9e3779b97f4a7c15ull + (uint64_t)i;
    }
    struct BroadcomV3D71Piece pieces[31] = {{0}};
    pieces[1] = (struct BroadcomV3D71Piece){1, kNumbers, (const uint8_t *)bytes};
    BroadcomV3D71KnownNumbers *found = [p->draws numbersOf:pieces pixels:pixels];
    const BOOL has = found != nil;
    if (has && ![found hold:pieces]) {
        printf("filmrules: FAILED: a draw got the program of other numbers\n");
        exit(1);
    }
    found = nil;
    gNow += after;
    // (programs are made while pictures are drawn: one of the waiting ones for each draw)
    if (gWork.count != 0 && !gBusy) {
        dispatch_block_t work = gWork[0];
        [gWork removeObjectAtIndex:0];
        work();
    }
    return has;
}

enum { k4K = 3840 * 2160, kHD = 1920 * 1080, kSmall = 480 * 270 };
static const uint64_t kPicture = 1000000000 / 30, kDay = 86400ull * 30, kHour = 3600ull * 30; // nanoseconds; pictures

static uint64_t gDrawn, gWith; // draws of the film at the end of a case, and those with a program

static void film(Pipeline *p, uint64_t numbers, uint64_t pixels, uint64_t pictures)
{
    gDrawn = gWith = 0;
    for (uint64_t n = 0; n < pictures; n++) @autoreleasepool {
        gDrawn++;
        gWith += draw(p, numbers, pixels, kPicture);
    }
}

static void say(const char *name, uint64_t from)
{
    printf("%s: %llu programs in %.1f hours, %.3f %% of the time; then a film of %llu pictures, %llu with a program\n", name, gMade, (double)(gNow - from) / 3.6e12, 100.0 * (double)gSpent / (double)(gNow - from), gDrawn, gWith);
}

int main(int argc, const char *argv[])
{
    if (argc != 2) { // (what is counted for a process begins with it: one case for each)
        return 2;
    }
    static const char *const cases[] = {"each", "seventh", "hundredth", "turns", "nine", "many", "again", "fade", "clips", "paid", "failed", "asleep", "worst", "night", "month", "failing", "refused", "filled", "burst"};
    for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); c++) @autoreleasepool {
        const char *name = cases[c];
        if (strcmp(argv[1], name) != 0) {
            continue;
        }
        gWork = [NSMutableArray array];
        Pipeline *p = pipeline();
        const uint64_t from = gNow;
        const char *is = name;
#define IS(one) (strcmp(is, one) == 0)
        if (IS("each") || IS("seventh") || IS("hundredth")) { // numbers that change for three days, and then a film
            const uint64_t stays = IS("each") ? 1 : IS("seventh") ? 7 : 100;
            for (uint64_t n = 0; n < 3 * kDay; n++) @autoreleasepool {
                draw(p, 1000 + n / stays, k4K, kPicture);
            }
        } else if (IS("turns") || IS("nine")) { // films side by side, each with numbers of its own
            const uint64_t films = IS("turns") ? 2 : 9;
            uint64_t with = 0;
            for (uint64_t n = 0; n < kDay; n++) @autoreleasepool {
                with += draw(p, 1000 + n % films, kHD, kPicture / films);
            }
            printf("%s: %.1f %% of the draws of %llu films side by side have a program\n", name, 100.0 * (double)with / (double)kDay, films);
        } else if (IS("many")) { // 500 pipelines, whose numbers change after ten seconds
            NSMutableArray<Pipeline *> *all = [NSMutableArray array];
            for (int k = 0; k < 500; k++) {
                [all addObject:pipeline()];
            }
            for (uint64_t n = 0; n < kDay * 2; n++) @autoreleasepool {
                draw(all[n % 500], 1000 + n / 500 / 300, kHD, kPicture / 500);
            }
        } else if (IS("again")) { // a pipeline that is made anew for each of a day's 17,280 films of five seconds
            for (uint64_t n = 0; n < 17280; n++) @autoreleasepool {
                p = pipeline();
                film(p, 5, k4K, 150);
            }
        } else if (IS("fade")) { // a film, that then fades for ten seconds: one number is another in each of 60 pictures a second; and later one with other numbers
            film(p, 7, k4K, 600);
            for (uint64_t n = 0; n < 600; n++) @autoreleasepool {
                draw(p, 1000 + n, k4K, kPicture / 2);
            }
        } else if (IS("clips")) { // twelve short films in a page, each with numbers of its own and none for long
            for (uint64_t n = 0; n < 12; n++) {
                film(p, 100 + n, kHD, 30 * 60);
                film(p, 200 + n, kSmall, 30 * 300);
            }
        } else if (IS("paid")) { // a hundred films of an hour in two weeks, which all pay
            for (uint64_t n = 0; n < 100; n++) {
                film(p, 100 + n, k4K, 30 * 3600);
            }
        } else if (IS("failed")) { // no memory for the first program
            gFails = 1;
            film(p, 5, k4K, 300);
        } else if (IS("worst") || IS("night") || IS("month")) { // numbers that stay for just as long as a program takes to be worth its while, for three days, or thirty; and a night without any
            for (uint64_t n = 0; n < (IS("month") ? 30 : 3) * kDay; n++) @autoreleasepool {
                draw(p, 1000 + n / 270, k4K, kPicture);
            }
            gNow += IS("night") ? 8 * 3600 * 1000000000ull : 0;
        } else if (IS("failing")) { // never memory for one, for three days
            gFails = UINT32_MAX;
            film(p, 5, k4K, 3 * kDay);
            gFails = 0;
        } else if (IS("refused")) { // one for which there may be none: that is asked once
            gRefused = YES;
            film(p, 5, k4K, kDay);
        } else if (IS("filled")) { // so many films in a week, each with a pipeline of its own that stays, that there are as many programs as a process may have; and then a day without any
            static NSMutableArray<Pipeline *> *all;
            all = [NSMutableArray array];
            for (int k = 0; k < 300; k++) {
                [all addObject:pipeline()];
                film(all[(NSUInteger)k], 5, k4K, kHour / 2);
            }
            gNow += 86400ull * 1000000000;
        } else if (IS("burst")) { // a game with 400 pipelines, of which each has numbers of its own that stay: they all have drawn enough in the same second, long before the first program is made
            NSMutableArray<Pipeline *> *all = [NSMutableArray array];
            for (int k = 0; k < 400; k++) {
                [all addObject:pipeline()];
            }
            gBusy = YES;
            for (uint64_t n = 0; n < 400 * 60; n++) @autoreleasepool {
                draw(all[n % 400], n % 400, kHD, 0);
                gNow += n % 400 == 0 ? kPicture : 0;
            }
            gBusy = NO;
            const uint64_t began = gNow;
            while (gWork.count != 0) @autoreleasepool {
                dispatch_block_t work = gWork[0];
                [gWork removeObjectAtIndex:0];
                work();
            }
            printf("burst: %llu programs one after the other, for %.0f s\n", gMade, (double)(gNow - began) / 1e9);
        } else if (IS("asleep")) { // the clock stands and then jumps ahead by a month, in the middle of a film and of a compile
            film(p, 5, k4K, 20);
            gNow += 30ull * 86400 * 1000000000;
            film(p, 5, k4K, 20);
        }
        film(p, 5, k4K, IS("worst") || IS("month") || IS("failing") ? 2 * kHour : 30 * 600); // (a try that was used up may take ten minutes to come back)
        say(name, from);
    }
    return 0;
}
