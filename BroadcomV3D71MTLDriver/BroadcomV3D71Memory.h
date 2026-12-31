// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Memory.h
//  BroadcomV3D71MTLDriver
//
//  Memory that this program and the GPU both have: what buffers, textures and heaps are made of.
//

#import "BroadcomV3D71Device.h"

/// The memory of jobs that are done, which waits for the next: one for each device
@interface BroadcomV3D71Pool : NSObject
- (instancetype)initWithConnection:(io_connect_t)connection;
/// All of it back to the kext: when there is no more, and before the connection closes
- (void)empty;
/// The same, but for what stays in WindowServer when it draws nothing
- (void)emptyAsAtRest;
/// Bytes that wait
@property (readonly, nonatomic) NSUInteger bytes;
/// Whether it keeps pieces of more than 32 MB, too, for some seconds: the GPU's copies of photos
@property (nonatomic) BOOL keepsLarge;
/// How often a job's memory came from here, and how often not
@property (readonly, nonatomic) NSUInteger reused, made;
@end

@class BroadcomV3D71Memory;
/// The memory of surfaces, by the surface's plane: textures over the same plane have it together, and it waits two seconds for the next one when the last
/// is gone. Core Animation makes a surface's texture anew each time that something paints into the surface, a piece of a page in WebKit for one; else the
/// kext would hold the same pages and let go of them for each. A surface does not count as in use while it waits here.
@interface BroadcomV3D71Surfaces : NSObject
/// `length` bytes of the surface from `bytes` on. Nil: they are more than the GPU's memory may have at once. Each call has its -leave:.
- (BroadcomV3D71Memory *)memoryOfSurface:(IOSurfaceRef)surface bytes:(void *)bytes length:(NSUInteger)length device:(BroadcomV3D71Device *)device;
- (void)leave:(BroadcomV3D71Memory *)memory;
/// What waits goes now
- (void)empty;
/// Makes room for so many bytes more below `most` of the program's own memory with addresses for the GPU: what waits goes, and then surfaces whose address only copying passes ever had give it back, first those that
/// none has copied for longest. None that was copied within the last second: rather the processor copies than that two take turns with one place. NO: there is not enough. `gone`: how many gave theirs back
- (BOOL)makesRoomFor:(NSUInteger)length below:(NSUInteger)most device:(BroadcomV3D71Device *)device gone:(NSUInteger *)gone;
/// Bytes that wait
@property (readonly, nonatomic) NSUInteger bytes;
@end

/// So many zeros stand in for a buffer that a function reads and the program has not set: V3DC_ZERO_BYTES (compiler/pipeline.h). A function that may
/// read beyond them gets a program that has no such buffer (v3dc_mixing.unset).
enum { kBroadcomV3D71ZeroBytes = 1 << 16, kBroadcomV3D71BeforeZeros = 16 }; // and so many more before the address that is given out: place_within() in compiler/air.c

/// Whether the GPU has the first `end` bytes from `address` on, where a buffer of `length` bytes lies: its memory comes in whole pages of 4 KB, and so goes on
/// behind the buffer's end to that of its last page
static inline BOOL BroadcomV3D71Reaches(uint32_t address, uint32_t length, uint32_t end)
{
    return length >= end || (length != 0 && (uint64_t)address + end <= (((uint64_t)address + length + 4095) & ~(uint64_t)4095));
}

@interface BroadcomV3D71Memory : NSObject

/// Where it is in this program
@property (readonly, nonatomic) void *contents;
/// Where the driver itself reads and writes it. For memory that the program gave this is another address of the same pages: the program
/// may give `contents` back, or have something else there, while a texture over it is still drawn from. A GPU that reads the
/// pages themselves does not see that, and neither do the copies that this driver makes of them.
@property (readonly, nonatomic) uint8_t *bytes;
/// Where it is for the GPU. With a device that has no kext the memory is the program's alone, and this an address made up for it.
/// Of memory made with `later`, the first question maps it, and 0 says that it cannot be.
@property (readonly, nonatomic) uint64_t gpuAddress;
/// The same for a pass that copies it, runs on this thread and is through when -endsCopying is called. 0: there is no address, and that call is not to come. What asks for `gpuAddress` in between, on this thread, does
/// not keep it. Memory whose address nobody else ever asked for can give it back, and is mapped again when the next one asks
- (uint64_t)beginsCopying;
- (void)endsCopying;
/// When the last such pass was through, if the address could be given back now; else 0
@property (readonly, nonatomic) uint64_t idleSince;
/// YES: it has none any more
- (BOOL)givesAddressBack;
/// Where the GPU has nothing any more. 0: not known, as of memory that the program gave
@property (readonly, nonatomic) uint64_t gpuEnd;
/// The kext's number for it; 0: it has none
@property (readonly, nonatomic) uint32_t handle;
/// Whether the GPU has it now
@property (readonly, nonatomic) BOOL mapped;
/// Whether it is still to be made, as nobody has asked where it is (+memoryForProgramLaterWithLength:device:)
@property (readonly, nonatomic) BOOL putOff;
/// Whether it is the program's own memory, which may be a surface's, and not the kext's
@property (readonly, nonatomic) BOOL programs;
/// What the GPU's programs alone keep in it while a job runs, for that job's file (V3DLISTS): nobody reads after the job what is left there, and which thread
/// or group had which part of it is the GPU's to choose. NULL: somebody may read it
@property (nonatomic) const char *lostAfterJob;
/// There are a picture's pixels in it, a texture's rows or its copy for sampling: the files of a told picture's jobs say where it is and leave out what is in it
@property (nonatomic) BOOL hasPicture;
/// The CPU does not cache it (a surface made so, as WindowServer's are): there is nothing to sync, and of a 4K picture that would be much
@property (nonatomic) BOOL uncached;
@property (readonly, nonatomic) NSUInteger length;

/// New zeroed memory of at least `length` bytes, from the kext. The CPU does not cache it: reading it back is slow.
/// Nil if there is none, or no addresses for it in the program's 4 GiB.
/// For a program's own memory, which the CPU caches and the GPU reads and writes behind the caches: before a job reads it
/// (written: NO), before a job writes it and after that job (written: YES). Nothing to do for the kext's memory.
- (void)syncWritten:(BOOL)written;
/// The same of a part of it, from one of the GPU's addresses to another: the lines of the caches in which that lies. All of it if `first` is not in here, or with a kext that does not know parts
- (void)syncWritten:(BOOL)written from:(uint64_t)first to:(uint64_t)end;
/// Whether one of the GPU's addresses is in here, as it is mapped now. (Asking for `gpuAddress` would map it, and count as somebody who needs it)
- (BOOL)holds:(uint64_t)address;
/// All of it is to count for the program with this token: -setOwnerWithIdentity: of what is made of it. The kernel's answer, for memory of
/// -memoryForProgramWithLength:..., and else KERN_SUCCESS, without anything done.
- (kern_return_t)handOnTo:(task_id_token_t)token;
+ (instancetype)memoryWithLength:(NSUInteger)length device:(BroadcomV3D71Device *)device;

/// Memory for one job: of at least `length` bytes, with anything in it. When this object goes the memory stays with the device for the
/// next job, for a while: each pass needs some, and the kext zeroes, maps and unmaps what it gives, and waits for the GPU to be done
/// with all jobs before it takes something back. Without this that is an eighth of WindowServer's time.
+ (instancetype)memoryForJobWithLength:(NSUInteger)length device:(BroadcomV3D71Device *)device;
/// The same. `used`: somebody had it before, and what he left is still in it; else it is zeros
+ (instancetype)memoryForJobWithLength:(NSUInteger)length own:(BOOL)own device:(BroadcomV3D71Device *)device used:(BOOL *)used;

/// The same for the GPU's copy of a picture that the program itself writes and reads past the rows: this CPU caches it, which reads and writes 87 MB in a third of the time.
/// The GPU sees none of the caches. So whoever has the CPU touch it calls the two methods below, and nobody else has to: between them no cache holds anything that is not in the memory.
/// Where the kext cannot do that (or without v3dcached=1) it is a job's memory as above.
+ (instancetype)memoryForPictureWithLength:(NSUInteger)length device:(BroadcomV3D71Device *)device used:(BOOL *)used;
/// Whether it is such memory
@property (readonly, nonatomic) BOOL cached;
/// From `contents` to what the GPU has: 0, but for tools (V3DCACHED=2)
@property (readonly, nonatomic) ptrdiff_t past;
/// Before the CPU reads it, or writes less than whole parts of it: what a cache has of it is older than the GPU's writes
- (void)cpuBegins;
/// After the CPU wrote `range` of it
- (void)cpuWrote:(NSRange)range;

/// Memory for a buffer or a texture of the program's: zeros after its first `written` bytes, which the caller writes. A small one comes from what others
/// left with the device, and goes there again, which saves four calls to the kext.
/// Where the kext takes it (kBroadcomV3D71TakesOwnMemory) this is memory of the program, which the kernel counts for it.
+ (instancetype)memoryForProgramWithLength:(NSUInteger)length written:(NSUInteger)written device:(BroadcomV3D71Device *)device;

/// The same for a texture that probably nobody asks for: it is made when somebody asks where it is, by `contents`, `bytes`, `gpuAddress` or `handle`, and
/// zeros then. A photo's 87 MB take 22 ms to be made and 10 to go again, and with what goes past the rows (BroadcomV3D71Texture.m) nobody touches them.
/// If there is none by then, the program has memory that the GPU does not have, whose `gpuAddress` is 0.
+ (instancetype)memoryForProgramLaterWithLength:(NSUInteger)length device:(BroadcomV3D71Device *)device;

/// Memory that the program has already, held in place for the GPU until this object goes, whatever the program does with its addresses
/// meanwhile. `done` is called when it goes.
/// The CPU caches such memory and the GPU does not see its caches: whoever starts a job has to deal with that.
+ (instancetype)memoryWithBytes:(void *)bytes length:(NSUInteger)length device:(BroadcomV3D71Device *)device done:(void (^)(void))done;

/// The same, held in place and given an address for the GPU only when somebody asks for it: a surface that is only sampled the GPU
/// reads from a copy in its own order. A program has 4 GiB of addresses for the GPU, and WindowServer would use them up with the
/// surfaces of a 4K video. Only for memory that stays where it is as long as this object, as a surface that `done` lets go of.
+ (instancetype)memoryForLaterWithBytes:(void *)bytes length:(NSUInteger)length device:(BroadcomV3D71Device *)device done:(void (^)(void))done;

@end

/// Whether the CPU reads and writes a surface's memory without its caches: write-combined, as WindowServer makes them, or not cached at all
BOOL BroadcomV3D71SurfaceIsUncached(IOSurfaceRef surface);

/// A line of a job's file for memory that is `lostAfterJob`, "# lost <address> <bytes> <what is in it>"; else nothing. (A remark to the tools that do not ask for it)
NSString *BroadcomV3D71LostNote(BroadcomV3D71Memory *memory);
