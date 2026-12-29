// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Accelerator.h
//  BroadcomV3D71
//
//  The driver for the BCM2712's GPU, Broadcom's VideoCore VII, whose 3D core is V3D 7.1.
//
//  Its node in the device tree (board/v3d.dtsi):
//    compatible    "brcm,2712-v3d"
//    registers     <address length>, physical and 64 bits each, of the hub, core 0, the GPU's power controller (SMS) and the SoC's power
//                  manager. Not `reg`: IOKit resolves that only if the `ranges` of arm-io have a length, which this board's do not.
//    interrupts    core 0's, then the hub's
//  The GPU's clock is the firmware's, which the platform expert asks for every driver. Without a node /arm-io/firmware (QEMU) there is
//  none, and the clock is taken to run.
//
//  A start without any argument is the everyday one: every program gets the GPU, WindowServer too. For the kernel, which has to know before WindowServer
//  starts whether that can draw with a GPU, the property GPUDrawsWindowServer of this service says so, from before it is registered: see tellWhetherItDraws().
//
//  Boot arguments, for tests, beside those in Documents/Using.md:
//    v3dscreen=<ms>  after the self-test, draw its triangle on the firmware's screen, again and again for that long
//    v3dwatch=<us>   how long a thread looks for the end of its job before it sleeps: 30 without it, 0 for not at all
//    v3dwakes=1      the interrupt's handler wakes the thread that waits for the GPU itself, and not the work loop's thread for it
//    v3dbusy=<n>     for tests: the firmware does not answer the first <n> questions about the clock. 1 to 4: the start works at a later try;
//                    more: the GPU does not start
//    v3downer=0      the kext makes the memory of all buffers, as without kBroadcomV3D71TakesOwnMemory: it counts for no program
//    v3dcheck=1      after the self-test, ask the GPU two questions (V3DSelfTest::probe) and write the answers to the log
//    v3dstates=1     after the self-test, measure how the GPU's memory unit forgets and how long small jobs take while others keep the memory busy (V3DMeasure): some seconds
//    v3dstates=2     and what no document says of resets: three of them, one after a job that hangs, and two bad accesses to a page of ours. For tests alone
//
//  Locks. A thread that has one of these may take those below it, and none above, with the one exception in 2:
//    1. The command gate, which is the work loop's lock. It guards the GPU's registers and everything in V3DJobs. It is let go of while
//       its holder sleeps: until its turn, for the GPU's interrupt, or between two resets. Before it sleeps for the interrupt it looks
//       for a moment (v3dwatch), so a short job can be over without the gate being let go of. The order of the turns does not depend
//       on who gets the gate first: V3DJobs::queue(). A place in that order lies on the stack of the thread that waits.
//    2. _holder, a read-write lock that whoever has the GPU holds for writing, from getting the turn to giving it back. Nobody ever
//       waits for it, as there is one turn at a time: so it does no harm that its holder, waking up, takes the gate again. It is
//       there because XNU does not let a thread that sleeps with such a lock fall below priority 46: a program in the background that
//       has the GPU must not wait for a processor while WindowServer waits for the GPU.
//       _comers does the same for all who have a place in the queue or are about to take one: each holds it for reading, before the gate,
//       and nobody ever takes it for writing. Else a turn could come to a thread that gets no processor.
//    3. The locks in V3DMemory, V3DStatistics and V3DBudget, and the one for places in V3DTurns, for a few lines each. Nothing is waited for with one of them, nor is any other lock
//       taken, but for the next. Mapping memory needs no more than those two, freeing it no more than that while somebody has the GPU.
//    4. The one in V3DTables, for as long as it takes to write the entries of some memory, or all of a program's. Memory for entries is
//       taken before it.
//  BroadcomV3D71UserClient's lock is for its table of handles only, and nothing of the above is taken or done with it. No thread waits
//  for its turn while it has another turn, or any lock but the gate. Turns end, as every wait of who has the GPU has a limit.
//  The kernel's own lock around the calls of a connection is off. Memory goes back to the system without any of these locks.
//

#pragma once

#include <IOKit/IOBufferMemoryDescriptor.h>
#include <IOKit/IOCommandGate.h>
#include <IOKit/IOFilterInterruptEventSource.h>
#include <IOKit/IOLocks.h>
#include <IOKit/IOService.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/graphics/IOAccelerator.h>
#include "BroadcomV3D71Interface.h"
#include "BroadcomV3D71Mapping.h"
#include "V3DGPU.h"
#include "V3DIdentity.h"
#include "V3DJobs.h"
#include "V3DMeasure.h"
#include "V3DSelfTest.h"
#include "V3DWindows.h"

class IOSurfaceRoot;

/// Its gate can be opened for a sleep that is not commandSleep()'s: BroadcomV3D71Accelerator::sleepForInterrupt()
class BroadcomV3D71WorkLoop : public IOWorkLoop {
    OSDeclareDefaultStructors(BroadcomV3D71WorkLoop)
public:
    static BroadcomV3D71WorkLoop *make();
    void open() { openGate(); }
    void close() { closeGate(); }
};

/// An IOAccelerator, because that is the class Metal looks for: it reads `MetalPluginName` and `MetalPluginClassName` from the service
/// (they are in the personality) and loads that bundle from /Library/GPUBundles or /System/Library/Extensions.
class BroadcomV3D71Accelerator : public IOAccelerator {
    OSDeclareDefaultStructors(BroadcomV3D71Accelerator)

public:
    bool init(OSDictionary *properties = nullptr) override;
    bool start(IOService *provider) override;
    void stop(IOService *provider) override;
    void free() override;
    IOWorkLoop *getWorkLoop() const override { return _workLoop; }
    using IOAccelerator::newUserClient;
    /// By the type: a program's connection (0), or WindowServer's for a window that a program draws into with OpenGL. No others.
    IOReturn newUserClient(task_t owningTask, void *securityID, UInt32 type, OSDictionary *properties, LIBKERN_RETURNS_RETAINED IOUserClient **handler) override;
    // Somebody asks the registry: the numbers in PerformanceStatistics are brought up to date first.
    bool serializeProperties(OSSerialize *serialize) const override;
    using IOAccelerator::copyProperty;
    OSObject *copyProperty(const OSSymbol *key) const override;
    OSObject *copyProperty(const char *key) const override; // a program that asks for one property: this one does not come by the other

    /// Also "sgx", the device tree's name of Apple's GPUs, by which System Information looks for the GPUs to list. Called with IOKit's locks, so
    /// it waits for nothing and makes nothing.
    using IOAccelerator::compareName;
    bool compareName(OSString *name, OSString **matched = nullptr) const override;

    /// For BroadcomV3D71UserClient. Nothing in it changes after start().
    void info(BroadcomV3D71Info *info) const;
    bool takesOwnMemory() const { return _takesOwn; }

    /// Addresses for one more program. `goesFirst`: it is WindowServer. nullptr: no memory for them
    V3DSpace *openSpace(const void *program, bool goesFirst) { return _memory.openSpace(program, goesFirst); }
    /// Its memory is retired, and none of its jobs runs.
    void closeSpace(V3DSpace *space) { _memory.closeSpace(space); }
    /// Maps the memory for the jobs of `client`, and the GPU holds on to `mapping` from then on. From any thread, without waiting for jobs, but for one
    /// case: if the GPU's addresses are used up and some are about to come back, it waits for those. kIOReturnNoSpace: there are none.
    IOReturn mapForGPU(V3DSpace *client, BroadcomV3D71Mapping *mapping, bool writable);
    /// Takes away what mapForGPU() gave, and does not wait: a job that runs has the memory until it is over. Only if the memory is the
    /// program's own and the job is `client`'s, or if far too much waits already (V3DMemory::kMostWaiting), this returns after the job.
    /// The caller still holds on to `mapping`.
    void unmapFromGPU(BroadcomV3D71Mapping *mapping, V3DSpace *client);
    /// The same for several, one after the other: first this for each of them, then reclaim() once.
    void retire(BroadcomV3D71Mapping *mapping) { _memory.retire(&mapping->gpu); }
    /// Waits for a turn on the GPU and lets go of all memory that waits for the GPU to forget it. Not for a job.
    /// `client`: whose line it waits in; null: it has a place of its own.
    void reclaim(V3DSpace *client = nullptr);
    /// Runs a job of `client` after the jobs that came before it, and waits for it. From any thread. An error is in `result`.
    void draw(V3DSpace *client, const BroadcomV3D71Draw &draw, const V3DTiles &tiles, BroadcomV3D71DrawResult *result);
    void compute(V3DSpace *client, const BroadcomV3D71Compute &compute, BroadcomV3D71DrawResult *result);
    void move(V3DSpace *client, const BroadcomV3D71Move &move, BroadcomV3D71DrawResult *result);

    /// The windows that programs draw into with OpenGL, and their pictures: those of BroadcomV3D71Pictures.h
    V3DWindows &windows() { return _windows; }
    /// A program's own memory was taken, or let go of by the program: for V3DWraps and V3DUnwraps
    void countsWrap(bool taken) { __atomic_fetch_add(&_wraps[taken ? 0 : 1], 1, __ATOMIC_RELAXED); }
    /// The picture of this number that the program has, or nullptr
    void *copyPicture(uint32_t number, task_t program);
    IOReturn copyPort(void *picture, task_t program, uint32_t *name);

private:
    enum Register { kHub, kCore, kSMS, kPM, kRegisters };
    enum Interrupt { kCoreInterrupt, kHubInterrupt, kInterrupts };
    enum Buffer { kScratch, kCompute, kWork, kPicture, kScreenWork, kOverflow, kList, kBuffers };
    /// Memory for binners that run out of it: V3DGPU::kMostOverflows pieces, in a program's addresses below those that it is given
    static constexpr uint32_t kOverflowAddress = 0x01800000, kOverflowPiece = 2u << 20;
    static_assert(V3DGPU::kMostOverflows <= V3DMemory::kMostSpares);

    bool mapRegisters(IOService *provider);
    IOReturn powerUp();
    bool addInterrupts(IOService *provider);
    /// Memory that the CPU maps write-combined, zeros. nullptr: there is none
    static IOBufferMemoryDescriptor *zeros(uint32_t bytes, IOOptionBits options = 0);
    /// The same, kept. With an `address` it is mapped there for the kext's own jobs.
    bool allocate(Buffer buffer, uint32_t bytes, uint32_t address, IOOptionBits options = 0);
    bool allocateTables();
    void publish();
    void choosePlugin();
    void tellWhetherItDraws();
    static void lookForPlugin(void *of, wait_result_t);
    bool runSelfTest();
    void askTheGPU();
    /// PerformanceStatistics, under the names that Apple's GPU drivers use as far as they have them, once a second at most. On the thread
    /// of a program that had a job done or asks the registry, so that a GPU that nobody uses or looks at costs nothing.
    void publishStatistics();
    void drawOnScreen(uint32_t milliseconds);
    bool mapScreen();
    /// Everything that start() has done, as far as it got.
    void tearDown();

    V3DWords registers(Register block) const;
    V3DWords memory(Buffer buffer) const;

    /// A job, or a turn without one, with the gate and back
    struct Turn {
        V3DSpace *client;
        const BroadcomV3D71Draw *draw;       // one of the three, or none
        const V3DTiles *tiles;               // with a drawing
        const BroadcomV3D71Compute *compute;
        const BroadcomV3D71Move *move;
        BroadcomV3D71DrawResult *result;
        const V3DMapping *own;               // for forgetGated()
        V3DPlace place;                      // in the order of jobs, taken before the gate
        uint64_t used;                       // microseconds of the GPU that the job had
        V3DMapping *forgotten;               // what the GPU has forgotten meanwhile, to be let go of without the gate
    };
    void run(Turn *turn, const char *what);
    static void letGo(V3DMapping *forgotten);

    // with the command gate
    IOReturn selfTestGated(void *turn, void *, void *, void *);
    IOReturn askGated(void *turn, void *probe, void *, void *);
    IOReturn measureGated(void *turn, void *reset, void *, void *);
    void measureTheGPU(bool all);
    static void keepMemoryBusy(void *how, wait_result_t);
    IOReturn drawFrameGated(void *turn, void *report, void *, void *);
    IOReturn turnGated(void *turn, void *, void *, void *);
    IOReturn forgetGated(void *turn, void *, void *, void *);
    void waitForGPU(uint32_t done, uint32_t limit);
    int sleepForInterrupt(uint32_t done, AbsoluteTime until);
    static void sleepAtGate(void *context, void *event, uint32_t limit);
    static void wakeAtGate(void *context, void *event);
    static void holdGPU(void *context, bool holds);

    void interruptOccurred(IOInterruptEventSource *source, int count);
    static bool filterInterrupt(OSObject *owner, IOFilterInterruptEventSource *source);
    static void waitForGPU(void *context, uint32_t done, uint32_t limit);
    static bool askLine(void *context, unsigned line, uint32_t microseconds);
    static bool overflow(void *context, unsigned piece, uint32_t *address, uint32_t *bytes);
    static IOReturn askFirmware(void *context, uint32_t tag, uint32_t *words, uint32_t count);

    IOWorkLoop *_workLoop;
    BroadcomV3D71WorkLoop *_waker = nullptr; // the same with v3dwakes=1, else none. Does not change once there are interrupts.
    IOCommandGate *_gate;
    IOFilterInterruptEventSource *_sources[kInterrupts];
    IOMemoryMap *_registers[kRegisters];
    IOBufferMemoryDescriptor *_buffers[kBuffers];
    IOBufferMemoryDescriptor *_tables[V3DTables::kMost];
    V3DIdentity _identity;
    V3DSpace *_own; // the kext's addresses
    IORWLock *_holder;
    IORWLock *_comers;
    V3DGPU _gpu;     // with the command gate, but for its interrupt handlers
    V3DMemory _memory;
    V3DStatistics _statistics;
    V3DJobs _jobs;   // with the command gate
    V3DSelfTest _test;
    uint32_t _clockHertz;
    static constexpr uint32_t kLongestWatch = 1000;
    uint32_t _watches; // how long a thread looks for the end of a job before it sleeps, in microseconds. Does not change after start().
    bool _works; // the self-test passed: does not change after start()
    bool _logsAll = false; // v3dlog=2: does not change after start()
    bool _takesOwn = false; // programs may make a buffer's memory themselves: does not change after start()
    bool _opensGL = false; // programs may draw with OpenGL: does not change after start()
    bool _forWindowServer = false; // it may open the GPU: does not change after start()
    bool _draws = false; // what kDrawsWindowServer says, atomic
    V3DWindows _windows;
    /// Apple's service for IOSurfaces, found when it is first needed: this one may start before it.
    IOSurfaceRoot *surfaces();
    IOSurfaceRoot *_surfaces = nullptr;
    bool _linesOff; // with the command gate: an interrupt came that nobody can answer until the GPU is out of its reset
    uint32_t _failedJobs;
    const OSSymbol *_statisticsKey;
    uint32_t _interruptCounts[kInterrupts];
    uint64_t _wraps[2];
    bool _powered;
};
