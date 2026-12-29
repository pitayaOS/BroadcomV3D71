// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Archive.h
//  BroadcomV3D71MTLDriver
//
//  Metal's binary archives: a program's own files of compiled pipelines. An archive holds what the driver keeps of its programs anyway
//  (BroadcomV3D71Compiler.m), under the same names, which are digests of all that a program was made from. So it holds nothing for another build of
//  the compiler or another GPU, and what is found in it is what would be compiled.
//
//  What an archive holds of a pipeline is all that making the pipeline takes, and besides the programs that were made for it at draws and dispatches of
//  this process, before the archive is written. Some programs are known only there: a kernel's by the size of its threadgroups, a large function's by
//  the contents of its buffers, others by the formats of textures. A pipeline that is made with MTLPipelineOptionFailOnBinaryArchiveMiss is made if
//  nothing has to be compiled for that; a program that only its draw or its dispatch asks for is looked for in the archives then, and compiled if they
//  have it not.
//

#import "BroadcomV3D71Device.h"
#import "pipeline.h"
#import <os/lock.h>

/// The programs of an archive by name, which another archive may hold on to
@interface BroadcomV3D71ArchivedPrograms : NSObject {
@public
    os_unfair_lock lock;
    NSMutableDictionary<NSString *, NSData *> *byName; // under the lock
}
- (NSData *)bytesOf:(NSString *)name;
@end

@interface BroadcomV3D71BinaryArchive : _MTLBinaryArchive
/// What the archive has under a name (a digest in 64 digits), or nil. Its bytes are as they were written, but who wrote them nobody knows.
- (NSData *)bytesOf:(NSString *)name;
@end

/// What is compiled on this thread for a pipeline with archives, and what becomes of it, from BroadcomV3D71LookIn() on until the variable goes. One within
/// another looks in the same archives, and adds to what the outer one takes.
@interface BroadcomV3D71Looking : NSObject {
@public
    NSArray *archives;      // the pipeline's, or BroadcomV3D71ArchivedPrograms
    BOOL only;              // nothing is to be compiled, nor to come from elsewhere: what is not in them is `missed`
    BOOL missed;
    BOOL failed;            // a program could not be made
    NSMutableDictionary<NSString *, NSData *> *taken; // for an archive that the pipeline is added to: all that was asked for, by name. Else nil
    NSMutableSet<NSString *> *pipelines;              // and whose programs they are: BroadcomV3D71ProgramsOf()
    __unsafe_unretained BroadcomV3D71Looking *before;
}
@end

/// Metal's dynamic library, which writes itself into a file: Metal would have its own compiler put the GPU's code there, and there is none before a pipeline is made
@interface BroadcomV3D71DynamicLibrary : _MTLDynamicLibrary
@end
BroadcomV3D71Looking *BroadcomV3D71LookIn(NSArray *archives);
void BroadcomV3D71LookedIn(BroadcomV3D71Looking *__strong *looking);
/// This thread's, or nil
BroadcomV3D71Looking *BroadcomV3D71LooksNow(void);
#define BROADCOMV3D71_LOOKING(name, archives) \
    __attribute__((cleanup(BroadcomV3D71LookedIn), unused)) BroadcomV3D71Looking *name = BroadcomV3D71LookIn(archives)

/// Whether everything in programs that come out of an archive is within what the driver counts on: which place of its tables a number names, how many there
/// are of something. (An archive's check sum says that it is as somebody wrote it, not that this driver did.) What the programs do is nobody's to know:
/// a program can have the GPU do the same by a function of its own.
BOOL BroadcomV3D71SoundPipeline(const struct v3dc_pipeline *programs, BOOL patches);
BOOL BroadcomV3D71SoundKernel(const struct v3dc_kernel *kernel, const uint16_t size[3]);
BOOL BroadcomV3D71SoundKeys(const struct v3dc_keys *keys);
