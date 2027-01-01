// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Device.h
//  BroadcomV3D71MTLDriver
//
//  The Metal device of the BCM2712's GPU. Metal finds the kext's service (an IOAccelerator), reads `MetalPluginName` and
//  `MetalPluginClassName` from it, loads this bundle from /Library/GPUBundles or /System/Library/Extensions and calls
//  -initWithAcceleratorPort:. It insists on a subclass of `_MTLDevice`, a class of Metal that has no public header: what
//  this driver needs of it is declared in BroadcomV3D71Metal.h.
//

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <Metal/Metal.h>
#import "BroadcomV3D71Addresses.h"
#import "BroadcomV3D71Interface.h"
#import "BroadcomV3D71Metal.h"
#import "BroadcomV3D71Said.h"

@class BroadcomV3D71Copies, BroadcomV3D71Device, BroadcomV3D71Numbers, BroadcomV3D71Pool, BroadcomV3D71Surfaces;

/// For a call that asks for what the driver does not have: says so in the log and in `error`, and is the nil that the program gets
id BroadcomV3D71Lacks(BroadcomV3D71Device *device, NSString *what, NSError **error);

/// Whether this is the program that draws the screen, or a tool that wants its answers (V3DASWINDOWSERVER), so that Core Animation takes the
/// ways it takes there
BOOL BroadcomV3D71IsWindowServer(void);

/// Whether a part of the driver is not taken away: by `variable` in the environment, a number that is 0, or else by the start argument `argument` ("v3d...=0")
BOOL BroadcomV3D71IsOn(const char *variable, const char *argument);

/// The seconds that the machine has been awake, for BroadcomV3D71Said.h
uint64_t BroadcomV3D71Second(void);

/// For a GPU that does not work, QEMU's of memory, or none: with the boot argument v3dpretend=1, or V3DPRETEND in the environment, a job
/// that it cannot run is said to be done, and nothing is drawn. So a program goes on to what it asks for after its first frame,
/// which is all that this is for. Never with a GPU whose self-test passed.
BOOL BroadcomV3D71Pretends(BroadcomV3D71Device *device);

@interface BroadcomV3D71Device : _MTLDevice <MTLDevice>

/// `port` is the kext's service. Nil if it cannot be opened, if the kext speaks another version of BroadcomV3D71Interface.h, or if the GPU does
/// not work: a program without a device has its own way to draw. WindowServer has none, and gets a device all the same.
- (instancetype)initWithAcceleratorPort:(io_registry_entry_t)port;

/// A device without a kext, which can run no job: for tools/mtlprobe, to try the class on a Mac that has no such GPU.
- (instancetype)initWithInfo:(const struct BroadcomV3D71Info *)info;

/// What the kext said of the GPU, or what -initWithInfo: was given
@property (readonly, nonatomic) const struct BroadcomV3D71Info *info;

/// The kext, or IO_OBJECT_NULL
@property (readonly, nonatomic) io_connect_t connection;
/// The kext's service, which Metal asks for too; 0: there is none
@property (readonly, nonatomic) io_registry_entry_t acceleratorPort;

/// To the kernel's log, which the serial console shows, if the kext was started with v3dlog=1; and to the system's log. For what is wrong or
/// missing: a line holds the machine up for as long as the serial console takes for it, 14 ms for 160 characters at 115,200 baud.
- (void)say:(NSString *)text;
/// The same from where it is counted already (BroadcomV3D71SaidNow()), so that no sentence is made for a call that comes at every picture: `time` is what that said, not 0
- (void)say:(NSString *)text time:(uint64_t)time;
/// What is as it should be, however often: to the system's log alone, and to the kernel's too with v3dlog=2.
- (void)note:(NSString *)text;

/// Memory for the GPU was taken (or given back, with a negative number): for currentAllocatedSize.
- (void)allocated:(int64_t)bytes;
/// The same for the program's own memory that the kext holds in place for the GPU
- (void)wrapped:(int64_t)bytes;
@property (readonly, nonatomic) NSUInteger wrappedBytes;

/// The memory of jobs that are done, for the next ones
@property (readonly, nonatomic) BroadcomV3D71Pool *pool;
/// The memory of the surfaces that its textures are over
@property (readonly, nonatomic) BroadcomV3D71Surfaces *surfaces;
/// The copies of its textures that the GPU samples
@property (readonly, nonatomic) BroadcomV3D71Copies *copies;
/// Has them give up what nothing sampled for so many nanoseconds. A command buffer that samples one keeps it.
- (void)dropCopiesUnusedFor:(uint64_t)nanoseconds;
/// macOS says that memory is short, or (`critical`) nearly gone: what this program holds only to be quick goes back, the copies of textures that nothing
/// samples now and the memory that waits for jobs. On the thread that calls, and at the same time as whatever others do. NO: too soon after the last time
- (BOOL)memoryIsShort:(BOOL)critical;
/// The numbers that stand for its textures and samplers in argument buffers
@property (readonly, nonatomic) BroadcomV3D71Numbers *numbers;
/// Its buffers and heaps by the GPU's addresses
@property (readonly, nonatomic) BroadcomV3D71Addresses *addresses;

@end
