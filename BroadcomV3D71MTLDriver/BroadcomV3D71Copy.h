// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Copy.h
//  BroadcomV3D71MTLDriver
//
//  The GPU samples only its own order of pixels (BroadcomV3D71Tiling.h), so a texture that is sampled has a copy in that order. It is
//  made by the CPU when the texture is sampled and has changed since; a pass that draws into the texture stores into the copy as well.
//
//  Textures over the same plane of a surface share one copy: Core Animation makes a new texture for each new picture of a window or a
//  video, from a few surfaces in turn. The copy of a surface stays for two seconds after its last texture has gone, so that such a
//  picture takes no new memory, and one that has not changed is not copied again.
//
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <os/lock.h>
#import "BroadcomV3D71Cells.h"
#import "BroadcomV3D71Memory.h"
#import "BroadcomV3D71Tiling.h"

/// A part of the pixels of a texture that has a copy, in the copy's levels and slices
struct BroadcomV3D71Written {
    uint16_t level, slice, x, y, z, width, height, depth;
};

/// Levels and slices of a texture that has a copy
struct BroadcomV3D71Range {
    uint32_t level, levels, slice, slices;
};

/// How often a surface was locked for writing, by any program, and how often such a lock ended. Its pixels are what they were as long
/// as neither goes up. They are not to be compared with each other: what the kernel itself writes raises the first alone.
struct BroadcomV3D71Writes {
    uint32_t begun, ended; // `begun` is the surface's seed
};

/// Those of a surface now; NULL: none. Where the ends of locks are not seen, `ended` stays 0.
struct BroadcomV3D71Writes BroadcomV3D71WritesOf(IOSurfaceRef surface);
/// Whether the ends are seen (BroadcomV3D71Copy.m says how)
BOOL BroadcomV3D71SeesEnds(void);

static inline BOOL BroadcomV3D71SameWrites(struct BroadcomV3D71Writes a, struct BroadcomV3D71Writes b)
{
    return a.begun == b.begun && a.ended == b.ended;
}

/// Whether nobody has the surface open for writing. NO also if that cannot be seen
BOOL BroadcomV3D71IsAtRest(struct BroadcomV3D71Writes writes);

/// Whether one lock for writing, and nothing else, lies between the two
static inline BOOL BroadcomV3D71OneWrite(struct BroadcomV3D71Writes before, struct BroadcomV3D71Writes after)
{
    return after.begun == before.begun + 1 && after.ended == before.ended + (BroadcomV3D71SeesEnds() ? 1 : 0);
}

/// Whose pixels a texture has. A copy that is made for the first time is made of all of them, by the CPU: v3dperf says how much of that is whose.
enum BroadcomV3D71Writer {
    kBroadcomV3D71Nobody, kBroadcomV3D71Program, kBroadcomV3D71FromBuffer, kBroadcomV3D71FromTexture, kBroadcomV3D71Filled,
    kBroadcomV3D71Pass,       // and it asked for no copy: it loads what was there, or the texture is its depth or what it resolves into
    // passes that asked for one and got none:
    kBroadcomV3D71PassParts,  // the texture has slices, depth, or memory that others have too
    kBroadcomV3D71PassUsage,  // the program says that it does not sample it
    kBroadcomV3D71PassFirst,  // no texture of this size has been sampled yet
    kBroadcomV3D71PassUnused, // the last one of this size that had a copy early was never sampled
    kBroadcomV3D71Writers
};

/// For a copy into which not every pass stores what it draws, or not all of it (BroadcomV3D71Together.h): what of its pixels is not the texture's, by cells. It counts as made all the same
struct BroadcomV3D71Lacking {
    struct BroadcomV3D71Cells lacks; // who samples the texture gets them made right first, of those that he reads
    // What a pass that is not finished has drawn into the copy alone, for the jobs of its own command buffer: nobody else makes these cells right meanwhile, which would be to bring back what was
    // there before. Among `lacks`
    struct BroadcomV3D71Cells ahead;
    // Whether it pays to leave out what no later job of its own command buffer reads: such cells, stored or not, that nobody has read since, of the buffers before this one, and of this one. In
    // microseconds: what storing those of the last buffer takes, what it takes to make right those that were read after all, and by how much the first was more until now
    struct BroadcomV3D71Cells left, now;
    double storing, missed, won;
    uint32_t pictures;               // of which that is known
    uint32_t passes, drawn;          // into the texture, and the cells that they drew together, for who wants to know what a pass is about to draw
};

enum : uint64_t { kBroadcomV3D71NotKnown = UINT64_MAX };
/// By what a number for a texture's pixels is known (-contentsNumber in BroadcomV3D71Texture.h): the changes that the copy lacks, those that it has got as well, what came to the bytes in the texture's heap, and the
/// surface's
struct BroadcomV3D71Contents {
    uint64_t changes, stored, heap;
    struct BroadcomV3D71Writes writes;
};

/// Whether any copy of this program has ever owed a texture its rows: else nobody needs to look
BOOL BroadcomV3D71AnyOwes(void);

@class BroadcomV3D71Texture;
@interface BroadcomV3D71Copy : NSObject {
@public
    _Atomic uint64_t _changes; // of what it is a copy of: counted, without the lock, by everything that writes there and not here
    // Held while pixels go from the texture into the copy or back, 11 ms for a 4K screen on the Pi: for who needs them there. Taken
    // before `_lock`, never with it held.
    os_unfair_lock _making;
    // For the rest, and never held for long: a draw is encoded, a texture written or let go of, by a program's main thread for one, while
    // another thread's job makes the copy.
    os_unfair_lock _lock;
    _Atomic uint64_t _bytes;   // of its memory; 0: none. Read without the lock.
    BroadcomV3D71Memory *_memory;         // nil: not sampled yet, or given up
    __weak BroadcomV3D71Memory *_dropped; // what was given up, as long as a job holds it
    struct BroadcomV3D71Miptree _tree;
    uint64_t _number;          // of its memories: another one each time that it gets one
    uint64_t _made;            // the changes that it has; UINT64_MAX: nothing yet
    struct BroadcomV3D71Writes _writes; // of the surface, which the changes by other programs raise
    // Where the ends of locks are not seen: when a picture with this seed was copied first, and how long after that it was last
    uint64_t _seen, _age;
    uint64_t _used;            // when it was sampled last (CLOCK_UPTIME_RAW)
    // The parts that the CPU wrote from the one state to the other. While nothing else changed (what the GPU draws is not told by
    // parts), these are all that a copy of the first lacks to be one of the second.
    struct {
        uint64_t from, to; // changes
        struct BroadcomV3D71Writes fromWrites, toWrites;
        unsigned count;
        struct BroadcomV3D71Written parts[16];
    } _written;
    // What jobs that run now write here, kernels and fragment functions: only the copy has it until the job is done. Written with both
    // locks, read with one of them.
    struct BroadcomV3D71Range *_running;
    unsigned _runningCount, _runningRoom;
    // Passes that run now and store what they draw here as well as into the texture; and whether the CPU made the copy, or a part of it,
    // while one did. With the lock.
    unsigned _storing;
    BOOL _madeMeanwhile;
    // What kernels wrote here and the texture's own rows do not have yet (-owesRows:of:). Written with both locks, read with one of them; whether there
    // is any also without. `_overwritten`: another resource of the heap wrote over the texture's bytes since: then these rows are nobody's any more
    struct BroadcomV3D71Range _owed[4];
    unsigned _owedCount;
    _Atomic BOOL _owes, _overwritten;
    __weak BroadcomV3D71Texture *_owner; // whose rows they are
    // The program placed another texture over some of the same bytes of a heap, now or once (BroadcomV3D71Heap.h). So what the texture's rows are to have may be in the other's copy alone
    // (-bringRowsBeside:covered:), and nobody can say that they were never written
    _Atomic BOOL _beside;
    // What was read here past the rows since they are owed: who reads more than all of it gets the rows. And whether the CPU wrote it past the rows, and no
    // job has used it since. Both with the lock
    uint64_t _readPast;
    BOOL _straight;
    // No cache has anything of its memory that is older than the memory: no job has written it since the CPU looked (-cpuBegins). With the lock
    BOOL _seenNow;
    // Its memory is as new, zeros: nobody had it before, and nothing was written into it yet. With the lock
    BOOL _zeros;
    // For BroadcomV3D71LearnShape, with the lock: a pass drew into the texture when it had no copy yet; and the copy was made for a pass,
    // before anything sampled it, and nothing has since
    BOOL _drawn, _early;
    // Its surface got no address for the GPU (fills() in BroadcomV3D71Texture.m): the processor makes it until then. With _making
    uint64_t _noAddressUntil;
    // Nil: it lacks nothing, or by `_written` alone. With the lock
    struct BroadcomV3D71Lacking *_lacking;
    uint32_t _passTook;        // microseconds of the GPU's for one of the last passes into the texture. 0: not known. With the lock
    uint32_t _shape;
    // For v3dperf: who wrote the texture last, and why the last pass that asked for a copy before anything sampled it got none
    _Atomic uint8_t _writer, _noneEarly; // enum BroadcomV3D71Writer
    // Passes that wait look up what is here now, while something else is drawn over the bytes of the texture (-keepsCopy:): so long nobody makes it anew. Raised with _making
    _Atomic int _wanted;
    // For -contentsNumber: changes of which `_changes` says nothing, as they are here too, counted when they are done; writes into the texture that run now; and with the lock the last number, and for what it was given
    _Atomic uint64_t _stored;
    _Atomic int _writing;
    uint64_t _given;
    struct BroadcomV3D71Contents _givenFor;
}
/// The number for these contents: the last one if they are the same, else one that nobody has ever had. With the lock.
- (uint64_t)numberFor:(const struct BroadcomV3D71Contents *)now;
/// A job is about to write these levels and slices, and has done so: each of the two once for each job. Until then nothing else is to
/// be written over them. With both locks.
- (void)beginsWriting:(struct BroadcomV3D71Range)range;
- (void)endsWriting:(struct BroadcomV3D71Range)range;
/// Whether a job writes this level and slice now. With one of the locks.
- (BOOL)isWritingLevel:(uint32_t)level slice:(uint32_t)slice;
/// A kernel has written these levels and slices, and `texture`'s rows are to have them only when somebody asks for the rows. NO: there is no room to
/// remember it: they are to be brought now. With both locks.
- (BOOL)owesRows:(struct BroadcomV3D71Range)range of:(BroadcomV3D71Texture *)texture;
/// The CPU wrote this part, and nothing else, if `alone`: the change after `changes`, between these two of the surface's. With the lock.
- (void)wrote:(struct BroadcomV3D71Written)part after:(uint64_t)changes writes:(struct BroadcomV3D71Writes)writes to:(struct BroadcomV3D71Writes)now
        alone:(BOOL)alone;
/// Whether the parts written are all that it lacks to have so many changes and these writes. With the lock.
- (BOOL)lacksPartsOf:(uint64_t)changes writes:(struct BroadcomV3D71Writes)writes;
/// Of a copy that lacks only parts to have so many changes: it has now got the first `width` x `height` pixels of a level, and lacks what reaches beyond
/// them, and its parts of other levels. For a texture of one slice. With the lock.
- (void)hasPartsUpTo:(uint32_t)width height:(uint32_t)height level:(uint32_t)level of:(uint64_t)changes;
/// Whether a copy of a surface may have been made while a program drew, and is to be made once more although nothing changed since. With the
/// lock. Never where the ends of locks are seen.
- (BOOL)isDoubtful;
/// It is made now, whole or by the parts that it lacks, from pixels with these writes. With both locks, and before the pixels are read: what is
/// written from here on, it lacks.
- (void)makesParts:(BOOL)parts of:(uint64_t)changes writes:(struct BroadcomV3D71Writes)writes;
/// It lacks some of the pixels from here on, and is told of them: NO: there is no memory to note it. With the lock
- (BOOL)beginsToLack;
/// Before the CPU reads its memory, or writes parts of it. With _making and without _lock.
- (void)cpuBegins;
/// Its memory, or nil. With the lock. What was given up is the copy's still while a job holds it.
- (BroadcomV3D71Memory *)held;
/// It has this memory now, with nothing in it yet; nil: there was none. With the lock.
- (void)getsMemory:(BroadcomV3D71Memory *)memory;
/// Gives up the memory if nothing sampled it since then
- (void)dropUnusedSince:(uint64_t)then;
/// Gives it up whenever it was sampled. A job that has it keeps it, and it is made again for the next one.
- (void)drop;
@end

/// What -setPurgeableState: answers: the state before the call, as Apple's drivers do. A program that takes back what it gave up reads out of it
/// whether its contents may be gone, and makes them again after "empty". (Here they are still there: only the copies for sampling go. A state of 0,
/// from the start, is "not volatile".)
MTLPurgeableState BroadcomV3D71Purgeable(_Atomic MTLPurgeableState *state, MTLPurgeableState asked);

/// Textures that are new for each picture and are drawn into, then sampled: the passes of a blur, a window's glass. For the CPU to make the copy
/// of each, out of memory that no cache holds, is a third of its work for such a picture. If the last texture of the same size and format was
/// sampled after it was drawn, the next one gets its copy before its first pass, which then stores into both.
/// One number for a size, a format and how many levels there are: odd
uint32_t BroadcomV3D71ShapeOf(NSUInteger width, NSUInteger height, NSUInteger format, NSUInteger levels);
/// Whether textures of this shape are sampled after they were drawn, as far as known. V3DEARLY: for tools: 1: all are, 0: none.
BOOL BroadcomV3D71IsSampledLater(uint32_t shape);
void BroadcomV3D71LearnShape(uint32_t shape, BOOL sampled);
/// Whether the last one of them that had a copy early was not
BOOL BroadcomV3D71WasUnused(uint32_t shape);

/// All copies of a device
@interface BroadcomV3D71Copies : NSObject

/// The copy of a surface's plane as pixels of so many bytes, for one texture more
- (BroadcomV3D71Copy *)copyOfSurface:(IOSurfaceRef)surface plane:(NSUInteger)plane width:(NSUInteger)width height:(NSUInteger)height
                          pixelBytes:(NSUInteger)pixelBytes;
/// One of the textures of a surface's copy has gone
- (void)leave:(BroadcomV3D71Copy *)copy;
/// The surface changed: every copy of it is old but one, which may be nil
- (void)surface:(IOSurfaceRef)surface changedBeside:(BroadcomV3D71Copy *)current;
/// These bytes of the program's own memory were written, and not through a texture or buffer that is known to be of a surface. Surfaces
/// that have some of them, of those that have a copy here, changed: every program is told. Not with the lock of a copy.
- (void)bytes:(const void *)bytes length:(NSUInteger)length;
/// Whether there is such a surface
- (BOOL)hasSurfaceWithBytes:(const void *)bytes length:(NSUInteger)length;

/// The copy has memory now, which it can give up and make again. With much memory in use, copies that nothing sampled for five seconds
/// go, looked for once a second at most: those of windows that are hidden or do not change.
- (void)hasMemory:(BroadcomV3D71Copy *)copy ofDevice:(BroadcomV3D71Device *)device;
/// Has the copies give up what nothing sampled for so many nanoseconds. A job that samples one keeps it. One that owes its texture's rows brings them
/// first, and stays where it cannot, or where there would be no less memory in use after it.
- (void)dropUnusedFor:(uint64_t)nanoseconds;

/// Copies of surfaces that no texture has now
@property (readonly, nonatomic) NSUInteger waiting;
@end

/// V3DGIVEBACKAT, for tools: all copies that can be given back are, whenever they were sampled, as if macOS had said just now that memory is nearly gone. 1: after each command buffer; 2: after each of its
/// jobs too; 3: whenever somebody is about to do something with a copy, or has done it. Not with the lock of a copy.
enum { kBroadcomV3D71GiveBackAfterBuffers = 1, kBroadcomV3D71GiveBackAfterJobs, kBroadcomV3D71GiveBackAlways };
extern int BroadcomV3D71GivesBackFrom; // V3DGIVEBACKAT; 0: it is not set
void BroadcomV3D71GiveBackNow(BroadcomV3D71Device *device);
static inline void BroadcomV3D71GivesBack(BroadcomV3D71Device *device, int when)
{
    if (__builtin_expect(BroadcomV3D71GivesBackFrom >= when, 0)) {
        BroadcomV3D71GiveBackNow(device);
    }
}
/// How many were, by this or for another reason, since the program began. (Tools find it by its name)
uint64_t BroadcomV3D71CopiesGivenBack(void);
