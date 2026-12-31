// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Programs for the numbers that a draw's fragment function reads from its buffers: the matrix and the curves of a film's colours, how strongly the glass of a menu bends what is behind it. They are the
// same in each picture, and a program for any numbers fetches them for each pixel and calculates with those that are 0 or 1 too; one that has them as constants is a third shorter or more.
// Where the same numbers come again and again with draws of many pixels, such a program is made beside the running work. As with kernels (BroadcomV3D71Known.h) nothing here knows an
// app or a function.
//
// No picture may change when the second program takes over. So the compiler makes it in the very way in which it made the one for any numbers, and puts the numbers in only where nothing is calculated in another
// way any more than it stands there (V3DC_LATE). Made like that without any numbers it has to be the general program word for word, or the function gets none. What the GPU rounds by itself, logarithms, powers of
// two and reciprocals, the GPU still calculates, of known numbers too. Where the sign of what is no number would show, in targets of floats and in a float's bits, there is none.
// With V3DLATENUMBERS=0 or v3dlatenumbers=0 it is as it was before: only a function gets one whose general program is the one that comes out if nothing may be calculated in another way than it is written
// (V3DC_EXACTLY), as fast arithmetic had nothing to change in it.
//
// What is counted is pictures, that is command buffers in which such a draw is, and not draws, of which a picture may have ten with other numbers each. Numbers that are others in each picture, as while a person
// moves a slider, get no program and no place here, only a sum of theirs is noted for the next pictures. Those that stay get one whatever became of the ones before, a few at once and then one a second for each function.
// All of them together take a twentieth of a process's time at most, on a thread behind all that a person waits for.
//
// Programs that have paid are kept for the next process (BroadcomV3D71KeepNumbers()): a login finds the glass's there, and nobody has to draw it the long way first.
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

/// Makes programs for these contents of the fragment function's buffers. The object that has them, and `drawing`; nil: it could not, for want of something that may be there the next time; NSNull: there never will
/// be any for these. With `count` 0 it makes none and says whether there may be: something if the program that is made without numbers is the general one
typedef id (^BroadcomV3D71DrawingMaker)(const struct v3dc_known *known, uint32_t count, const struct BroadcomV3D71Drawing **drawing);
/// The same of such programs that are there already, which are its own from then on
typedef id (^BroadcomV3D71DrawingTaker)(const struct v3dc_pipeline *programs, const struct BroadcomV3D71Drawing **drawing);

/// The numbers that draws with one set of programs (`general`) have come with
@interface BroadcomV3D71KnownDraws : NSObject
/// Nil: programs for known numbers are nothing for these, as they are short already, or do more than to give a pixel its colours. `taker` nil: none are kept, and none looked for that were
+ (instancetype)of:(const struct BroadcomV3D71Drawing *)general device:(BroadcomV3D71Device *)device maker:(BroadcomV3D71DrawingMaker)maker taker:(BroadcomV3D71DrawingTaker)taker;
/// The buffers that the general program reads, a bit for each index. 0: nobody has to look now
@property (readonly, nonatomic, direct) uint32_t buffers;
/// For a draw that may reach so many pixels, and has these buffers (31, by index; `length` 0: nothing is known of what is in it), in a command buffer that is the process's `picture`th. Nil: the general program draws
- (BroadcomV3D71KnownNumbers *)numbersOf:(const struct BroadcomV3D71Piece *)pieces pixels:(uint64_t)pixels picture:(uint64_t)picture __attribute__((objc_direct));
/// Such a draw is encoded, with the program for its numbers or without: to be counted
- (void)drew:(uint64_t)pixels known:(BOOL)known __attribute__((objc_direct));
@end

/// For v3dperf: of the pixels that long functions drew in the last ten seconds, how many had a program for their numbers. Nil: ten seconds are not over, or there was nothing of that kind
NSString *BroadcomV3D71KnownDrawsText(void);
/// Since the process began: such programs made, and those that were of no use; draws of functions that may have some, without one and with one; and programs that an earlier process had kept. (Tools find it by its name)
void BroadcomV3D71KnownDrawsCounts(uint64_t counts[5]);
