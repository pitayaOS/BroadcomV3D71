// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71RenderPass.h
//  BroadcomV3D71MTLDriver
//
//  A render pass: what a program encodes between making a render command encoder and ending it. When it ends, the pass is a job:
//  the GPU's two lists in memory that the GPU has. The binner's list says what is drawn, and the binner sorts that by tile; the
//  renderer's list says for each tile what is loaded, drawn and stored. The kext runs the two.
//
//  A pass has up to eight colour attachments, a depth and a stencil, which it clears or loads, and stores, and draws into them with
//  pipelines whose functions the compiler takes. What is not written of the encoder says so in the log and does nothing, and
//  a draw that cannot be made is left out, and the log says so.
//

#import "BroadcomV3D71Device.h"

@class BroadcomV3D71Buffer, BroadcomV3D71CommandBuffer, BroadcomV3D71ToldJob, BroadcomV3D71ToldTextures;

/// Where a command buffer goes on: at another of its jobs, if a number that a buffer holds then is as the program says (if and while)
@interface BroadcomV3D71Jump : NSObject {
@public
    BroadcomV3D71Buffer *buffer;  // nil: in any case
    NSUInteger offset, comparison;
    uint32_t reference;
    BOOL whenNot;                 // it goes there if the number is not so
    NSUInteger target;            // the job's place among the buffer's
}
/// The place of the next job, for a jump that is before the job at `next`. `error`: there is no such number.
- (NSUInteger)after:(NSUInteger)next error:(NSError **)error;
@end

/// Whether a colour attachment of a pass can have the format
BOOL BroadcomV3D71DrawsInto(MTLPixelFormat format);
/// Whether such an attachment has floats or whole numbers, in which the sign and the digits of what is no number can be seen
BOOL BroadcomV3D71FormatKeepsBits(MTLPixelFormat format);
/// How many bytes a pixel of an attachment of that format has in the GPU's memory for a tile, or 0
uint32_t BroadcomV3D71BytesInTile(MTLPixelFormat format);

/// The GPU's own counters of visible samples, for places in a program's buffer
@interface BroadcomV3D71Counters : NSObject
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device;
/// Of the counter for that place, which is made if there is none yet. 0: there is no memory
- (uint32_t)addressFor:(NSUInteger)offset;
/// NULL: there is none for that place
- (uint64_t *)countFor:(NSUInteger)offset;
@end

/// Work that is ready to run: for the GPU, or something for the CPU to do between the GPU's jobs
@interface BroadcomV3D71Job : NSObject

/// A job that is the block: what it returns is what went wrong, or nil.
+ (instancetype)jobWithBlock:(NSError * (^)(void))block;

/// Runs it and returns when it is done. Nil, or what went wrong.
- (NSError *)run;

/// For tools/mtlprobe, of a job for the GPU: where the lists are, and the first bytes of the job's memory, which have the lists. `draw`'s addresses
/// are the GPU's; `listsAddress` is that of the first of the bytes.
@property (readonly, nonatomic) struct BroadcomV3D71Draw draw;
@property (readonly, nonatomic) uint64_t listsAddress;
@property (readonly, nonatomic) NSData *lists;
/// For tools/lists.py: a line "bin-start bin-end render-start render-end", then for each piece of the job's memory a line "@address
/// bytes", all hexadecimal. With V3DLISTS=<folder> in the environment every job writes this to a file there as it runs.
@property (readonly, nonatomic) NSString *dump;
/// It runs even after a job of its command buffer failed: whoever waits for an event would wait for ever.
@property (nonatomic) BOOL always;
/// Whose it is, of the command buffer's encoders in the order of their ending: for a program that asks what became of each. None: an event's
@property (nonatomic) NSRange encoders;
/// What the job works with, as far as it is textures and buffers, among other things that it keeps: to be set for a block, which
/// tells nobody what it holds. Their surfaces count as in use from the commit until the command buffer is done.
@property (nonatomic) NSArray *resources;
/// Not nil: it does nothing itself, and says which job of the command buffer comes next
@property (nonatomic) BroadcomV3D71Jump *jump;
/// Of a block that is an event or a time sample: which of the two (enum BroadcomV3D71NotEarly). 0: anything else
@property (nonatomic) uint8_t notEarly;
/// The textures that the job samples (BroadcomV3D71Texture): each has its copy for the GPU written anew before the GPU runs
@property (nonatomic) NSArray *sampled;
/// The textures that the job stores into: their copies for sampling are made anew after it
@property (nonatomic) NSArray *written;
/// The textures that its fragment programs write (images): written in their copies for sampling, which are their pixels after it
@property (nonatomic) NSArray *imaged;
/// The textures whose copies for sampling the job stores into as well: those copies stay current, and the CPU makes none
@property (nonatomic) NSArray *copied;
/// Blocks that say what of these copies is old once the job is done
@property (nonatomic) NSArray *edges;
/// Of `copied`, those of which the pass needs nothing that was there: it loads nothing, and each is one picture
@property (nonatomic) NSArray *afresh;
/// For tools: the place at which each of them is bound (NSNumber)
@property (nonatomic) NSArray *imagedSlots;
/// The CPU makes a part of the job only as it begins, out of memory that jobs before it may write: counts of an indirect dispatch, the base vertex of
/// an indirect draw (its counts the GPU reads itself), addresses in buffers, control points, indices, commands of lists. Who prepares it earlier has to
/// know that those before it are done. A pass says so by itself until it has run, and of its textures `sampled` tells; of a block it is YES until somebody
/// who knows the block says NO.
/// One thing it does not tell of: a pass that loads what it draws over looks at its vertices as it begins, to load less (-seesWhatIsCovered). Those too
/// may come from a job before it. Who prepares a pass earlier leaves that look out, and then everything is loaded: looked at too early, a tile would not
/// be loaded that the draws do not cover.
@property (nonatomic) BOOL preparedFromMemory;
/// The buffers that its vertex and fragment programs write (BroadcomV3D71Buffer), and for tools a name for each: "buffer<its place>" of the
/// fragment functions' buffers, "vbuffer<its place>" of the vertex functions'
@property (nonatomic) NSArray *stored;
@property (nonatomic) NSArray *storedNames;
@property (nonatomic) BroadcomV3D71Buffer *passMemory; // the pass's threadgroup memory, for the job's file (V3DLISTS)
/// Whether its vertex programs write into buffers: then the triangles are not sorted a second time
@property (nonatomic) BOOL vertexWrites;
/// The visibility buffer and the offsets in it that the job counts samples in, zeroed before it runs
@property (nonatomic) NSArray *cleared;
/// Where the GPU counts them, for an encoder and those of a parallel one: the numbers go into the visibility buffer when the job is done
@property (nonatomic) NSArray<BroadcomV3D71Counters *> *counters;
/// The counts are added to what the buffer holds (MTLVisibilityResultTypeAccumulate)
@property (nonatomic) BOOL accumulates;
/// Those that an earlier job of the same pass counted in: these go on in any case
@property (nonatomic) NSIndexSet *goesOn;
/// For tools/draws.py: a line for each draw of the job, with the buffers and textures it was given. Lines of `dump`.
@property (nonatomic) NSString *notes;
/// For V3DPICTURE (BroadcomV3D71Told.h), or nil: what is told of the job, and its lines, once it has run and before the program knows it
@property (nonatomic) BroadcomV3D71ToldJob *told;
- (void)tellsInto:(NSMutableArray<NSString *> *)lines names:(BroadcomV3D71ToldTextures *)names number:(unsigned)number since:(uint64_t)committed encodedSince:(uint64_t)made;
/// What the pass draws into, for -tellsDrawnPartOf:. Not changed any more.
@property (nonatomic) MTLRenderPassDescriptor *attachments;
/// Of a pass: how many draws were encoded into it
@property (readonly, nonatomic) uint32_t draws;
/// For BroadcomV3D71Pace.h, of a pass that has not run: some of its commands go by what memory holds when it runs; and one of its buffers is the program's own memory, which the CPU caches
@property (readonly, nonatomic) BOOL makesDrawsLate, keepsCachedMemory;
/// `dump` without the pixels of what is sampled
@property (readonly, nonatomic) NSString *dumpWithoutPictures;

@end

@interface BroadcomV3D71RenderCommandEncoder : _MTLCommandEncoder <MTLRenderCommandEncoder>

/// Nil if the GPU cannot draw into what the pass names.
- (instancetype)initWithCommandBuffer:(BroadcomV3D71CommandBuffer *)buffer descriptor:(MTLRenderPassDescriptor *)descriptor;

/// An encoder for some of this pass's draws, which another thread may use: it has memory of its own for them, and its end adds no
/// job. For the parallel encoder.
- (BroadcomV3D71RenderCommandEncoder *)newPart;
/// What was drawn with such an encoder comes after what is in this pass already.
- (void)append:(BroadcomV3D71RenderCommandEncoder *)part;

@end

struct BroadcomV3D71Sampled;
struct BroadcomV3D71Sampling;
enum { kBroadcomV3D71TextureRecordBytes = 24, kBroadcomV3D71SamplerRecordBytes = 24 };
/// The GPU's records of a texture (TEXTURE_SHADER_STATE) and of a sampler (SAMPLER_STATE), each to be placed at a multiple of 32 bytes
void BroadcomV3D71TextureRecord(const struct BroadcomV3D71Sampled *sampled, BOOL compared, uint8_t *record);
/// Before and after records and commands are packed: why what was packed on this thread since the first call is not for the GPU. Nil: it is.
void BroadcomV3D71BeginPacking(void);
NSString *BroadcomV3D71Unpacked(void);

/// Where every job writes what it tells the GPU, for tools (V3DLISTS); NULL: nowhere
const char *BroadcomV3D71ListsFolder(void);
void BroadcomV3D71SamplerRecord(const struct BroadcomV3D71Sampling *sampling, uint8_t *record);

/// Since the program began: draws that were left out as later ones cover them (BroadcomV3D71Hidden.h), draws that went through windows around what covers them, and pixels that needed no colour by
/// that. (tools/hidden.m finds it by its name)
void BroadcomV3D71HiddenCounts(uint64_t counts[3]);
/// And textures that only such draws sample, whose old copies for sampling were not made anew for them, and the bytes of these. V3DUNSEENCOPIES=1, for tools: they are made all the same. (Found by its name too)
void BroadcomV3D71UnseenCopies(uint64_t counts[2]);
/// For v3dperf: all this since the last line, or nil
NSString *BroadcomV3D71HiddenText(void);
