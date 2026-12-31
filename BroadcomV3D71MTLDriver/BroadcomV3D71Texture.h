// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Texture.h
//  BroadcomV3D71MTLDriver
//
//  A texture's pixels are kept line after line, level after level, as the program gives and reads them. The GPU writes pictures
//  in that order, and it samples from another order of its own: what is sampled is converted before the job that samples it, by
//  the CPU (BroadcomV3D71Tiling.h), or if it is large by the GPU's copy unit, where the kext offers that (v3dmoves=1).
//

#import "BroadcomV3D71Copy.h"
#import "BroadcomV3D71Memory.h"
#import "BroadcomV3D71Tiling.h"
#import <IOSurface/IOSurface.h>

@class BroadcomV3D71Buffer, BroadcomV3D71Heap;

/// The bytes of a pixel. 0: a format whose pixels are not kept one by one (the compressed ones, and those with two planes).
NSUInteger BroadcomV3D71BytesPerPixel(MTLPixelFormat format);

/// The blocks of a compressed format, and of any other a pixel. No bytes: a format that this driver cannot keep.
struct BroadcomV3D71Block BroadcomV3D71BlockOf(MTLPixelFormat format);

/// PVRTC, whose levels are copied whole, their blocks in an order of their own
static inline BOOL BroadcomV3D71IsPVRTC(MTLPixelFormat format)
{
    return format >= (MTLPixelFormat)160 && format <= (MTLPixelFormat)167; // the headers call their names deprecated
}

/// Whether two of our buffers and textures have bytes in common
BOOL BroadcomV3D71Overlap(id<MTLResource> one, id<MTLResource> other);

/// For V3DPERF: a pass that was drawn
struct BroadcomV3D71PerfPass {
    uint64_t nanoseconds;              // its call
    uint32_t microseconds;             // the GPU's part of that
    BOOL keeps;                        // it loads what was there, and draws only the tiles that something is in
    BOOL loads;                        // it loads what was there: without `keeps` all of it, for want of the short list of tiles
    double share;                      // of the picture's tiles that were drawn
    uint32_t left, top, right, bottom; // the pixels around them
    uint32_t sorting;                  // microseconds, of `microseconds`
    uint32_t tilePixels, draws, targets, without, idle, dropped; // colour attachments: all, those without memory of their own, and of these those that no draw writes
    uint32_t frameTiles;               // the GPU's, of the frame that it was told of
    double box, spans, rows;           // of the picture's tiles: in the rectangle around them, between the first and last of each row, in their rows
};
/// Whether the last -sampled: of this thread that made none had no memory for it
BOOL BroadcomV3D71CopyLacksMemory(void);
BOOL BroadcomV3D71PerfWanted(void);
/// 0: nobody wants to know. 1: the lines go to the system's log. 2 (V3DPERF=2, v3dperf=2): and through the kext to the kernel's, with v3dlog=1: for a program whose sandbox keeps it from the first.
/// 3 (V3DPERF=3, v3dperf=3): nothing is measured, and BroadcomV3D71PerfWanted() says NO, but /var/tmp/v3dpicture is looked for: for the times of BroadcomV3D71Pace.h without all of this in them
int BroadcomV3D71PerfWay(void);
void BroadcomV3D71PerfCount(id<MTLTexture> into, const struct BroadcomV3D71PerfPass *pass);

/// One picture of a texture, as the GPU draws into it and loads it: a level of a slice, or of a step of a 3D texture's depth
struct BroadcomV3D71Picture {
    uint64_t address;   // the GPU's, of the first line
    NSUInteger rowBytes, width, height;
    uint32_t blockRows; // 0: line after line, `rowBytes` apart. Else in the GPU's own order of blocks (UIF without XOR), this many
                        // blocks high, as a picture of four samples is: each of its pixels is 2 x 2 of the picture in memory
    NSUInteger bytes;   // of a picture in blocks: all of it
    uint8_t samples;    // 1 or 4
};

/// What the GPU samples of a texture: all its levels and slices, in a copy in the order that the GPU samples from
/// (BroadcomV3D71Tiling.h), and what its record (TEXTURE_SHADER_STATE) says of it
struct BroadcomV3D71Sampled {
    uint32_t address;      // the GPU's, of the first slice's level 0 that the texture (a view: its first) has
    uint32_t width, height, depth; // of level 0 of the copy; `depth`: of a texture of three dimensions, else the slices
    uint32_t arrayStride;  // from a slice to the next in the copy, or from a step of the depth to the next
    uint8_t baseLevel, maxLevel; // of the copy's levels, those the texture has
    BOOL deep;             // of three dimensions
    BOOL cube;             // a cube or cube array: what is sampled is a cube
    BOOL line;             // a buffer's elements, one after the other (MTLTextureTypeTextureBuffer): not a copy
    BOOL four;             // four samples for a pixel, which a program reads one by one: not a copy either. `width` and `height` are twice the
                           // texture's, sample s of a pixel at 2x + (s & 1), 2y + (s >> 1), as Mesa's v3d_nir_lower_txf_ms.c looks for it
    BOOL uif, xor;         // level 0 of the copy is in UIF blocks, with its columns moved
    uint8_t ubPad;         // UIF blocks of padding below level 0
    uint8_t type;          // V3D's TEXTURE_DATA_FORMAT_
    uint8_t comparedType;  // and for a function that compares its depths: the GPU compares 16 bits as a depth alone, and filters them as a colour alone
    uint8_t swizzle[4];    // for red, green, blue and alpha: 0 zero, 1 one, 2 the texture's red, 3 green, 4 blue, 5 alpha
    BOOL sRGB;
    BOOL wide;             // what the texture unit gives back is 32 bits a channel: a program has to be compiled for it
    BOOL filters;          // the texture unit filters it; else only the nearest pixel
};

/// The words of a border's own colour in the GPU's record of a sampler, for textures of this format: `asked` are red, green, blue and alpha as a function is to get them.
/// MTLPixelFormatInvalid: nobody said for which, and they stay as they are
void BroadcomV3D71BorderWords(MTLPixelFormat format, const uint32_t asked[4], uint32_t words[4]);

/// What a copy takes of a texture: its pixels, or of a depth with a stencil the one or the other, which are pictures of their own
/// or of a colour with its alpha apart the one or the other. (The pixels of such a texture are its colours alone, as on Apple's GPUs.)
enum BroadcomV3D71PartKind { kBroadcomV3D71Pixels, kBroadcomV3D71Depth, kBroadcomV3D71Stencil, kBroadcomV3D71Alpha };

/// A region of such a part in one level and slice, or of a buffer that is one end of a copy, in this program's memory
struct BroadcomV3D71Part {
    uint8_t *bytes;                       // the region's first pixel; of a picture in blocks the picture's
    NSUInteger pixelBytes, rowBytes, imageBytes;
    NSUInteger x, y;                      // of the region in a picture in blocks
    NSUInteger width, height, depth;      // of the region: twice the pixels each way in a picture of four samples
    uint32_t blockRows;                   // as BroadcomV3D71Picture's: 0 for lines one after the other
    uint32_t samples;                     // of lines that have all samples of a pixel one after the other, as programs have them: 2 or 4, and the other end
                                          // is a picture in blocks. Then width and height are that end's, and a row is one of pixels. Else 0
};

/// Copies one region into another of the same size and bytes a pixel, each line after line or in blocks. NO: there was no memory for it, and it is not done
BOOL BroadcomV3D71CopyPart(const struct BroadcomV3D71Part *to, const struct BroadcomV3D71Part *from);

@interface MTLSharedTextureHandle (BroadcomV3D71)
- (instancetype)initWithIOSurface:(IOSurfaceRef)surface label:(NSString *)label; // Metal's own
@end

/// What the device's -newSharedTextureWithDescriptor: and -newSharedTextureWithHandle: give: BroadcomV3D71Shared.m
id<MTLTexture> BroadcomV3D71NewShared(BroadcomV3D71Device *device, MTLTextureDescriptor *descriptor) __attribute__((ns_returns_retained));
id<MTLTexture> BroadcomV3D71OpenShared(BroadcomV3D71Device *device, MTLSharedTextureHandle *handle) __attribute__((ns_returns_retained));

/// Across and down, of a picture that the GPU samples or draws into (Mesa's v3d_limits.h: a frame of V3D 7.1's), and of a cube, which Mesa keeps at 4096
enum { kBroadcomV3D71MostPixels = 7680, kBroadcomV3D71MostPixelsOfCube = 4096 };
/// The same of a picture of four samples: 4096, and 7680 with V3DWIDEFOUR=1. Mesa has a frame of either kind at 7680 (v3dv_formats.c), and the texture unit reads the samples as a
/// picture twice as wide and high, 15360, which is within its 16384. But such a pass is untried on a V3D, so it is not on by itself.
NSUInteger BroadcomV3D71MostPixelsOfFour(void);
/// Across and down, of a flat picture of one sample that only functions read, sample and write: the texture unit goes up to 16384, says Mesa. It also says
/// that the GPU hangs with the 15 levels that such a picture could have, and never gives it more than 13. So no job names a level after the 13th, which
/// is all that 7680 pixels have.
enum { kBroadcomV3D71MostSampledPixels = 16384, kBroadcomV3D71MostLevels = 13 }; // (the first not with V3DWIDE=0: mostPixels()). The GPU may hang with
// more levels, so of a texture that has 14 or 15 it is shown 13: what is missing are its last ones, of 2 x 2 pixels at most

@interface BroadcomV3D71Texture : _MTLResource <MTLTexture>

/// Whether its surface is one that the display shows: WindowServer names them "CA Framebuffer"
@property (readonly, nonatomic) BOOL isOfDisplay;

/// The bytes that a texture takes whose first level has lines of `bytesPerRow` bytes (0: no more than the pixels need).
/// 0: it cannot be made.
+ (NSUInteger)bytesForDescriptor:(MTLTextureDescriptor *)descriptor bytesPerRow:(NSUInteger)bytesPerRow;
/// Why there is no such texture, for the log: ": ..." where that is more than its sizes and format say, or nothing
+ (NSString *)whyNot:(MTLTextureDescriptor *)descriptor;

/// A texture in `memory` at `offset`, where `limit` bytes are for it; in memory of its own if `memory` is nil.
/// Nil if it cannot be made, or does not fit.
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLTextureDescriptor *)descriptor memory:(BroadcomV3D71Memory *)memory
                        offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow limit:(NSUInteger)limit;

/// A texture of one plane of a surface, whose memory it holds in place.
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLTextureDescriptor *)descriptor surface:(IOSurfaceRef)surface
                         plane:(NSUInteger)plane;

/// A texture that other programs have too: its memory, laid out as that of a texture of this program alone, is the surface's (BroadcomV3D71Shared.m).
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLTextureDescriptor *)descriptor shared:(IOSurfaceRef)surface;

/// NO: the texture has no such picture. A texture of four samples has one, in blocks.
- (BOOL)picture:(struct BroadcomV3D71Picture *)picture atLevel:(NSUInteger)level slice:(NSUInteger)slice depthPlane:(NSUInteger)plane;
/// The picture of the alpha that goes with it, one byte a pixel. NO: the format has none (BroadcomV3D71HasPlanes)
- (BOOL)alphaPicture:(struct BroadcomV3D71Picture *)picture atLevel:(NSUInteger)level slice:(NSUInteger)slice;
/// Where a picture of the texture is in its copy for sampling, if it has one, for a pass to store it there as well as into the
/// texture, in the copy's own order: the GPU's address, V3D's memory format (BroadcomV3D71Tiling's numbers are V3D's), and
/// what the store takes with it (the padded height in UIF blocks, or the bytes of a line). NO: no copy yet, or not of one sample.
- (BroadcomV3D71Memory *)copyPicture:(uint64_t *)address format:(uint8_t *)format height:(uint32_t *)height bytes:(uint32_t *)bytes atLevel:(NSUInteger)level
              slice:(NSUInteger)slice depthPlane:(NSUInteger)plane;

/// The depth and the stencil of a texture of such a format, each as a picture of its own: 4 bytes a pixel of depth as 32-bit
/// floats or 24 bits with the stencil's 8 (Depth24Unorm_Stencil8, which then has no stencil picture of its own), 2 of 16 bits,
/// 1 of stencil. An address of 0: the format has no such part. NO: the texture has no such picture.
- (BOOL)depth:(struct BroadcomV3D71Picture *)depth stencil:(struct BroadcomV3D71Picture *)stencil atLevel:(NSUInteger)level slice:(NSUInteger)slice;

/// A region of a part of a level and slice, for copies: also of a texture that the program itself may not read. NO: there is no such
/// region, or no such part.
- (BOOL)part:(struct BroadcomV3D71Part *)part kind:(enum BroadcomV3D71PartKind)kind region:(MTLRegion)region level:(NSUInteger)level
       slice:(NSUInteger)slice;

/// Where a region of a level and slice starts in this program's memory, also of a texture that the program itself may not read,
/// and what its lines and images are apart. NULL: there is no such region, or its pixels are not line after line (several samples
/// for a pixel, a stencil).
- (char *)contentsOfRegion:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice rowBytes:(NSUInteger *)row imageBytes:(NSUInteger *)image;

/// Something has been written into it. The copy that the GPU samples is made anew before it is sampled next, unless the same was written
/// into the copy (`with`), which was up to date before; and so are the copies of other textures over the same memory. Of a surface's
/// texture, other programs see that the surface changed.
- (void)writtenWithCopy:(BOOL)with;
/// For who writes on the CPU: not into the copy
- (void)contentsChanged;
/// The same, and nothing but these pixels was written: no more is brought into the copy than those. By a pass, or by whom it says (for v3dperf)
- (void)contentsChangedIn:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice;
- (void)contentsChangedIn:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice by:(enum BroadcomV3D71Writer)writer;

/// A job that writes this texture's levels and slices into the copy starts now: directly before the kext's call, and -takeSampledBack
/// after it, whatever came of the job. In between -updateSampled leaves them as they are, for jobs of other queues.
- (void)beginWriting;
/// A pass that stores into the copy as well as into the texture starts now, directly before the kext's call, and is done, whatever came of
/// it. NO: the copy may lack some of what it stored.
- (void)beginStoring;

/// For a pass that draws into the texture, or a level of it, without what was there, and that finds no copy for sampling: gives it one if textures
/// like it are sampled later. NO: it has none.
- (BOOL)getsCopyEarly;
/// Whether each of its levels is one picture, in memory that no other program and no buffer has: a pass that does not load it needs nothing of
/// what the copy lacks
- (BOOL)isOnePicture;
/// Whether the copy is old, for a job that stores into it all that it draws and loads nothing: it need not be made anew before. `changes`
/// is for -hasCopyOf:width:height:level: after the job, if that ended well.
- (BOOL)startsAfresh:(uint64_t *)changes;
/// The copy has one level as it was after so many changes, in its first `width` x `height` pixels, and lacks what is beside them and the other
/// levels, or what it lacked of these before if that is known
- (void)hasCopyOf:(uint64_t)changes width:(uint32_t)width height:(uint32_t)height level:(NSUInteger)level;
- (BOOL)endStoring;
/// A kernel or a pass's fragment programs wrote this texture's levels and slices into the copy that the GPU samples: from there into the
/// texture's own pixels, now or when somebody asks for them (-bringRows)
- (void)takeSampledBack;
/// The texture's own pixels are to be read or written, by the CPU or by a pass that draws into it: what kernels wrote and only the copy has is brought
/// there first. To be called when the job's turn comes, not when it is encoded, and with no lock of a copy.
- (void)bringRows;
/// The same for a pass. `all`: it draws all of the texture and loads nothing of it
- (void)bringRowsAllDrawn:(BOOL)all;
/// The same as -bringRows, but of a heap's texture without what others over the same bytes have (-[BroadcomV3D71Heap bringRowsBeside:covered:])
- (void)bringOwnRows;
/// A region's pixels between lines of the CPU's and the copy that the GPU samples, past the texture's own rows, when the job's turn comes: into it, if the region is
/// all of the texture, which then owes its rows; out of it, if it owes them. All of `lines` has been read or written when this returns. `cached`: the CPU's
/// caches hold the memory of the lines. NO: nothing was done, and it goes by the rows (-bringRows).
- (BOOL)movePastRows:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice lines:(const struct BroadcomV3D71Part *)lines cached:(BOOL)cached
           toTexture:(BOOL)toTexture by:(enum BroadcomV3D71Writer)writer;
/// The same for who may have a copy's locks: nothing happens when somebody has this one's
- (void)bringRowsIfFree;
/// For tools that look at the rows and the copy themselves: from now on nothing goes past the rows, or it does again
+ (void)goByRows:(BOOL)rows;

/// For a job's file: "sampled <from> <row bytes> <width> <height> <bytes a pixel> <to> <layout> <padded height>": level 0 of the
/// first slice as -updateSampled copies it, from its lines at <from> to its place in the copy, in the layout of
/// BroadcomV3D71Tiling (0 raster ... 5 UIF with XOR), all hexadecimal. Tools that run a job make that copy again from what
/// the jobs before drew there, when the plug-in made it anew for the job.
- (NSString *)sampledNote;

// The copy that the GPU samples (-sampled: below) is made when it is first asked for, but not of a texture that cannot be sampled (one
// without memory of its own, too large, or of a format that is not written). It holds what the texture had when updateSampled was
// last called: a job calls it right before the GPU runs, for each texture that the job samples.

/// It has no memory: a pass has it in the GPU's memory for a tile, and neither loads nor stores it.
@property (readonly, nonatomic) BOOL memoryless;

/// The memory of the copy, which has to be kept as long as a job uses the address in `sampled`; nil if the texture is of a kind
/// that is not written, or there is no memory.
- (BroadcomV3D71Memory *)sampled:(struct BroadcomV3D71Sampled *)sampled;
/// Which programs the texture wants: `type`, `wide` and `filters` as -sampled: has them, and nothing else. By the format alone: where a program is chosen it must not matter whether there is
/// memory for the copy just now, or a draw that gets some a moment later has the program of another format. NO: of a format that is not sampled.
- (BOOL)sampledKind:(struct BroadcomV3D71Sampled *)sampled;
- (BOOL)updateSampled; // YES: the copy was made anew
/// The same for a job that reads nothing outside of these cells: what the copy lacks elsewhere it goes on lacking, if this is a texture as below. NULL: it may read all
- (BOOL)updateSampledIn:(const struct BroadcomV3D71Cells *)cells;
/// About how many bytes that would bring into the copy now, for who leaves it. 0: the copy is as the texture is
- (uint64_t)oldBytesIn:(const struct BroadcomV3D71Cells *)cells;

// A copy into which a pass did not store what it drew, or stored more than the texture has: BroadcomV3D71Together.h.
/// Whether it can be noted of its copy which cells are not the texture's pixels: one level and one slice, each pixel as the copy has it
@property (readonly, nonatomic) BOOL lacksByCells;
/// Whether that has begun
@property (readonly, nonatomic) BOOL notesWhatItLacks;
/// What it is sampled from; the same object for all textures over a surface, and for all views. Only to be compared
@property (readonly, nonatomic) BroadcomV3D71Copy *copyForSampling;
/// Whether who samples this texture sees that level and slice of the other one and nothing else. (NO for textures of three dimensions)
- (BOOL)isJustLevel:(NSUInteger)level slice:(NSUInteger)slice of:(BroadcomV3D71Texture *)target;
/// Whether its memory is its own and its views': no buffer, heap or surface has it too
@property (readonly, nonatomic) BOOL hasMemoryAlone;
/// Passes that wait sample its copy as it is now, and something else is about to be drawn over the texture's bytes; or they wait no longer. Until then nobody makes the copy anew, and it goes on counting as old: who
/// samples the texture on another thread meanwhile finds what was there before. Beginning, it returns when nobody makes the copy any more: who does so by the old bytes would come after the new ones. Always both
- (void)keepsCopy:(BOOL)begins;
/// Whether a job that samples it now finds its copy as it is, and nothing is written there
@property (readonly, nonatomic) BOOL copyIsCurrent;
/// Before a pass that draws into the texture, which needs nothing of the copy: what is old there counts as lacking from here on, and is made right only for who reads it. NO: there is no memory
/// to note it
- (BOOL)oldIsLacking;
/// Such a pass has drawn these cells, and stored them into the copy as well (`stored`: those that it drew wholly), or not. `asked`: because a later job of its command buffer needs them, and not
/// for the buffers that come after. `parts`: how many passes that were, as one. Then it is to be said that the texture was written with its copy.
- (void)drew:(const struct BroadcomV3D71Cells *)cells whole:(const struct BroadcomV3D71Cells *)whole by:(uint32_t)parts stored:(BOOL)stored asked:(BOOL)asked;
/// These cells of the copy get what the texture has not yet, for the jobs that come now, and lack it for all others. NULL: those jobs are through. NO: there is no memory to note it
- (BOOL)isAheadIn:(const struct BroadcomV3D71Cells *)cells;
/// Whether it takes less not to store what no later job of a command buffer reads, and to make right what is read of it after all, as far as was seen
@property (readonly, nonatomic) BOOL sparesCopy;
/// How many cells a pass into it has drawn on average. 0: there was none
@property (readonly, nonatomic) uint32_t cellsOfPass;
/// So many passes into it, as one, took the GPU so many microseconds; and what one of the last took. 0: not known
- (void)passes:(uint32_t)parts took:(uint32_t)microseconds;
@property (readonly, nonatomic) uint32_t timeOfPass;
/// The command buffer that drew into the texture is done
- (void)bufferEnds;
/// The copy, if there is one, for tools
@property (readonly, nonatomic) BroadcomV3D71Memory *sampledMemory;
/// For tools: what lookups find in this texture's first level and slice, row after row with nothing between them, out of the copy as it is now; the texture's own rows are not looked at. `state`: how the
/// copy stands to them. Nil: there is no copy
- (NSData *)sampledPixels:(NSString *__autoreleasing *)state;
/// The GPU samples the texture's own memory, which is `sampledMemory` then, and there is never a copy: a buffer's elements, and four samples
/// for a pixel, which are in the GPU's own order already
@property (readonly, nonatomic) BOOL sampledInPlace;

@property (readonly, nonatomic) BroadcomV3D71Memory *memory;
@property (readonly, nonatomic) NSUInteger memoryOffset, memoryLength;
@property (readonly, nonatomic) uint32_t written; // for the compiler, of a texture that a function writes: V3DC_IMAGE()
/// Whether its pixels lie in rows in memory that others have too, a buffer of the program's or a surface, so that a kernel best stores right there (V3DC_IMAGE_ROWS): else the
/// GPU's copy of them is made before the kernel and taken back after it. `rows`, which may be NULL: where they are. v3dinrows=0: never
- (BOOL)liesInRows:(struct BroadcomV3D71Picture *)rows;
/// A kernel has stored into its rows
- (void)rowsWritten;
/// What its pixels are now, all levels and slices, as a number: the same one again means the same pixels. All textures of the process share these numbers, none is ever given for anything else, and a view has its
/// parent's, whatever its format, level and slice: they are not in it. 0: that is not known now, as something writes there or may do so without telling (a buffer's texture always, a heap's below a buffer, a surface
/// that is open for writing).
/// A write renews it when it has run, not when it is encoded, and until then the number is 0. So a job asks when its turn has come: for a pass that waits for the next one that is when it gets ready, and what it
/// samples stays for it as it was then. Who reads out of turn, on a thread of his own, asks before he reads or has a copy made, and again after it: the same number twice, and he has read that. It waits for nobody,
/// makes no copy and brings no rows.
@property (readonly, nonatomic) uint64_t contentsNumber;
/// The processor or a job writes there from here on; or it has done so, and has said what changed. Always both
- (void)writes:(BOOL)begins;
/// Passes into it wait for the next one from here on, or do so no longer: a job between them comes after them, and they have not drawn. Always both
- (void)waits:(BOOL)begins;
/// The same for as long as the block goes that this stands in
#define BROADCOMV3D71_WRITES_INTO(texture) \
    __attribute__((cleanup(BroadcomV3D71WriteEnds), unused)) BroadcomV3D71Texture *const writtenHere = (texture); \
    [writtenHere writes:YES]

/// What it was cut from, which then lives as long. A heap gets the bytes back when the texture goes.
- (void)cutFromBuffer:(BroadcomV3D71Buffer *)buffer;
- (void)cutFromHeap:(BroadcomV3D71Heap *)heap;

@end

static inline void BroadcomV3D71WriteEnds(BroadcomV3D71Texture *const *texture)
{
    [*texture writes:NO];
}

/// For tools/fill.m: how many copies of what another program drew into a surface the GPU has made, and how many it has not, by the reasons in fills(). V3DPERF=1 begins at 0 with each of its lines
void BroadcomV3D71FillCounts(uint64_t counts[10]);
/// How many surfaces got an address for that, and how many gave theirs back for another. The same
void BroadcomV3D71AddressCounts(uint64_t counts[2]);
/// For tools/uploads.m: how many bytes the processor has brought from copies back into rows since the program began, as somebody needed these
void BroadcomV3D71RowsBrought(uint64_t counts[1]);
/// Whether pictures go past a texture's rows (v3dstraight=0: they do not)
BOOL BroadcomV3D71GoesPastRows(void);
