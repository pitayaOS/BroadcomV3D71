// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Programs for the numbers that a draw's fragment function reads from its buffers: the matrix and the curves of a film's colours, which are the same in each of its pictures. A program
// for any numbers fetches them for each pixel, and calculates with those that are 0 or 1 or the same for red, green and blue; one that has them as constants is a third shorter or more.
// Where the same numbers come again and again with draws of many pixels, such a program is made beside the running work. As with kernels (BroadcomV3D71Known.h) nothing here knows an
// app or a function.
//
// No picture may change when the second program takes over. So only a function gets one whose general program is the very one that comes out if nothing may be calculated in another way
// than it is written (V3DC_EXACTLY): fast arithmetic had nothing to change in it, and what it makes of numbers that are infinite or none is what it says. The second program is made in the
// same way, and what the GPU rounds by itself, logarithms, powers of two and reciprocals, the GPU still calculates, of known numbers too. Where the sign of what is no number would show,
// in targets of floats and in a float's bits, there is none.
//
// However often the numbers change, few are made: the wait for one grows with each that did not pay, and there are eight tries, of which one comes back every ten minutes.
//
// And no draw gets the program of other numbers: all that the program depends on is compared when the draw is encoded, and where the program that draws may still
// change it, once more when the job runs (BroadcomV3D71KeyedDraw).
#import "BroadcomV3D71Metal.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71Known.h"
#import "BroadcomV3D71States.h"

/// Some numbers of one pipeline's draws, and once there is one the program for them
@interface BroadcomV3D71KnownNumbers : NSObject
/// NULL: there is none. It stays as long as this object
@property (readonly, nonatomic, direct) const struct BroadcomV3D71Drawing *drawing;
/// The buffers that they are in, a bit for each index
@property (readonly, nonatomic, direct) uint32_t buffers;
/// Whether these buffers (31, by index) hold them now
- (BOOL)hold:(const struct BroadcomV3D71Piece *)pieces __attribute__((objc_direct));
@end

/// Makes programs for these contents of the fragment function's buffers. The object that has them, and `drawing`; nil: it could not; NSNull: there never will be any. With `count` 0 it makes none and
/// says whether there may be: something if the general program is the one that is calculated as it is written
typedef id (^BroadcomV3D71DrawingMaker)(const struct v3dc_known *known, uint32_t count, const struct BroadcomV3D71Drawing **drawing);

/// The numbers that draws with one set of programs (`general`) have come with
@interface BroadcomV3D71KnownDraws : NSObject
/// Nil: programs for known numbers are nothing for these, as they are short already, or do more than to give a pixel its colours
+ (instancetype)of:(const struct BroadcomV3D71Drawing *)general device:(BroadcomV3D71Device *)device maker:(BroadcomV3D71DrawingMaker)maker;
/// The buffers that the general program reads, a bit for each index
@property (readonly, nonatomic, direct) uint32_t buffers;
/// For a draw that may reach so many pixels, and has these buffers (31, by index; `length` 0: nothing is known of what is in it). Nil: the general program draws
- (BroadcomV3D71KnownNumbers *)numbersOf:(const struct BroadcomV3D71Piece *)pieces pixels:(uint64_t)pixels __attribute__((objc_direct));
@end
