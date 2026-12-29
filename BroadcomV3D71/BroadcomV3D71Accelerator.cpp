// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Accelerator.cpp
//  BroadcomV3D71
//

#include "BroadcomV3D71Accelerator.h"
#include "BroadcomV3D71Log.h"
#include "BroadcomV3D71Pictures.h"
#include "BroadcomV3D71SurfaceClient.h"
#include <IOKit/IODeviceTreeSupport.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOPlatformExpert.h>
#include <libkern/OSKextLib.h>
#include <mach/vm_param.h>
#include <pexpert/pexpert.h>
#include <ptrauth.h>
#include <sys/mount.h>
#include <sys/proc.h>
#include <sys/vnode.h>
#include "V3DOpens.h"
#include "V3DStart.h"

/// A program is given addresses from here on. Below it finds only the memory for its binner, if that needed more (kOverflowAddress).
static const uint32_t kOwnAddresses = 0x02000000;

#define super IOAccelerator
OSDefineMetaClassAndStructors(BroadcomV3D71Accelerator, IOAccelerator)

PI_LOG_LEVEL;

/// The locks are there from the first moment to the last: programs may ask the registry for this object before start() and after stop().
bool
BroadcomV3D71Accelerator::init(OSDictionary *properties)
{
    if (!super::init(properties)) {
        return false;
    }
    _holder = IORWLockAlloc();
    _comers = IORWLockAlloc();
    _statisticsKey = OSSymbol::withCStringNoCopy("PerformanceStatistics");
    return _windows.allocateLock() && _memory.allocateLock() && _jobs.allocateLock() && _statistics.allocateLock() && BroadcomV3D71Mapping::budget.allocateLock() && BroadcomV3D71Mapping::wirings.allocateLock() && _holder != nullptr && _comers != nullptr && _statisticsKey != nullptr;
}

static constexpr char kDrawsWindowServer[] = "GPUDrawsWindowServer"; // for the kernel: tellWhetherItDraws()

bool
BroadcomV3D71Accelerator::start(IOService *provider)
{
    if (!super::start(provider)) {
        return false;
    }
    PiLogStart();
    uint32_t untouched = 0;
    PE_parse_boot_argn("wsmetal", &untouched, sizeof(untouched));
    const bool mapped = mapRegisters(provider);
    if (mapped && powerUp() != kIOReturnSuccess && untouched != 0) {
        // With wsmetal=1 (see below) WindowServer ends again and again if there is no accelerator. So there is one, without a GPU. The
        // plug-in makes its textures and programs all the same, as for the first Pi 5s; BroadcomV3D71Info::works says that nothing runs.
        _gpu.setAbsent(true);
        _identity = { .patch = 7, .cores = 1, .slices = 4, .qpus = 16, .tmusPerSlice = 1, .virtualBits = 36, .physicalBits = 36 };
    }
    if (!mapped || (!_powered && !_gpu.isAbsent()) || !addInterrupts(provider) || !allocateTables()) {
        tearDown();
        super::stop(provider);
        return false;
    }
    publish();
    // Nearly as long as it takes to put a thread to sleep and to wake two, and longer than half of the desktop's jobs. v3dwatch=0: never.
    _watches = 30;
    PE_parse_boot_argn("v3dwatch", &_watches, sizeof(_watches));
    _watches = _watches < kLongestWatch ? _watches : kLongestWatch;
    uint32_t logs = 0;
    _logsAll = PE_parse_boot_argn("v3dlog", &logs, sizeof(logs)) && logs > 1;
    uint32_t owner = 1;
    PE_parse_boot_argn("v3downer", &owner, sizeof(owner));
    _takesOwn = owner != 0;
    uint32_t moves = 0; // off: untried on a Pi, and whether a reset brings a hung copy unit back is not known
    PE_parse_boot_argn("v3dmoves", &moves, sizeof(moves));
    _jobs.allowCopies(moves != 0); // else the call is refused, too, and not only left out of what info() offers
    _works = !_gpu.isAbsent() && runSelfTest();
    if (_works) { // so interrupts come
        _gpu.askAtTheEnd();
    }
    setProperty("V3DSelfTest", _works);
    uint32_t asks;
    if (_works && PE_parse_boot_argn("v3dcheck", &asks, sizeof(asks)) && asks != 0) {
        askTheGPU();
    }
    if (_works && PE_parse_boot_argn("v3dstates", &asks, sizeof(asks)) && asks != 0) {
        measureTheGPU(asks > 1);
    }
    uint32_t milliseconds;
    if (_works && PE_parse_boot_argn("v3dscreen", &milliseconds, sizeof(milliseconds))) {
        drawOnScreen(milliseconds);
    }
    _gpu.takeWaits(); // those of the tests above are no program's
    // A GPU that does not work is nobody's: Metal would give it to every program, whose every picture would fail, where without one programs
    // draw with the CPU or say that there is none. The registry still says what it is. (v3dpretend: a virtual machine's, for tests.)
    // wsmetal=1 is an argument of the changed kernel, for tests (else it goes by GPUDrawsWindowServer): WindowServer stays as Apple made it, and ends without a GPU,
    // again and again, until watchdogd restarts the machine. With a GPU whose jobs all fail the machine can be reached. So it is offered then.
    uint32_t pretends = 0;
    PE_parse_boot_argn("v3dpretend", &pretends, sizeof(pretends));
    char clients[256] = "";
    const bool listed = PE_parse_boot_argn("v3dclients", clients, sizeof(clients));
    uint32_t level = V3DOpens::kMetal;
    PE_parse_boot_argn("v3dmetal", &level, sizeof(level));
    _forWindowServer = V3DOpens::toWindowServer(listed ? clients : nullptr, level);
    setProperty(kDrawsWindowServer, false); // so that it is there in any case, and its absence means another driver
    tellWhetherItDraws();
    if (_works || pretends != 0 || untouched != 0) {
        // Apple's OpenGL and OpenCL look here for the renderer to use with this GPU: the one that goes through Metal. OpenGL ES, that of iPhone and iPad
        // programs, looks for the second name. Without them OpenGL draws with the CPU, and there is no OpenGL ES: v3dgl=0.
        uint32_t opens = V3DOpens::kOpenGL;
        PE_parse_boot_argn("v3dgl", &opens, sizeof(opens));
        if ((_works || pretends != 0) && opens != 0) {
            _opensGL = true;
            setProperty("IOGLBundleName", "AppleMetalOpenGLRenderer");
            setProperty("IOGLESBundleName", "AppleMetalGLRenderer");
        }
        choosePlugin();
        registerService();
        if (!_works && pretends == 0) {
            PiError("the GPU does not work: it is offered all the same, as WindowServer cannot do without one (wsmetal)");
        }
    } else {
        PiError("the GPU does not work: Metal is not told of it");
    }
    return true;
}

/// For the kernel: true while WindowServer may open this GPU and the GPU works. WindowServer as Apple makes it needs a GPU and ends again and again without one, so whoever starts
/// it looks here first. It is said before registerService(), and again when a GPU does not come back from a reset, or does later. Not said: whether the plug-in's bundle is on
/// the disk, which nobody knows before the disk is there (MetalPluginName has its name).
void
BroadcomV3D71Accelerator::tellWhetherItDraws()
{
    bool draws = _forWindowServer && _works && !_jobs.isBroken();
    while (__atomic_exchange_n(&_draws, draws, __ATOMIC_ACQ_REL) != draws) {
        setProperty(kDrawsWindowServer, draws);
        draws = _forWindowServer && _works && !_jobs.isBroken(); // another thread may have said the other in between: the last look counts
    }
}

// The plug-in's name is the personality's MetalPluginName, for the bundle in /Library/GPUBundles. WebKit's GPU process may map no code from there
// (WebGL, WebGPU), only from the system's own folders. So a second copy may be in /System/Library/Extensions, and its name is another: Metal looks
// in /Library/GPUBundles first, and would take the copy there. An update of macOS replaces the system's volume, and the copy is gone: then the name
// stays what it was, and the desktop has its GPU.
static constexpr char kSystemPlugin[] = "BroadcomV3D71MTLSystem";
static constexpr char kSystemPluginPath[] = "/System/Library/Extensions/BroadcomV3D71MTLSystem.bundle/Contents/MacOS/BroadcomV3D71MTLDriver"; // a copy, so its program is called as the first one's

void
BroadcomV3D71Accelerator::choosePlugin()
{
    retain(); // for the thread
    thread_t thread;
    if (kernel_thread_start(lookForPlugin, this, &thread) != KERN_SUCCESS) {
        release();
        return;
    }
    thread_deallocate(thread);
}

// This kext starts before there is a disk. The first program starts once the system's volume is mounted, and WindowServer seconds later.
void
BroadcomV3D71Accelerator::lookForPlugin(void *of, wait_result_t)
{
    BroadcomV3D71Accelerator *self = static_cast<BroadcomV3D71Accelerator *>(of);
    vnode_t root = NULLVP;
    for (uint32_t i = 0; i < 60 * 50 && !self->isInactive() && (root = vfs_rootvnode()) == NULLVP; i++) {
        IOSleep(20);
    }
    if (root != NULLVP) {
        vnode_put(root);
        vfs_context_t context = vfs_context_create(nullptr);
        vnode_t found = NULLVP;
        if (context != nullptr && vnode_lookup(kSystemPluginPath, 0, &found, context) == 0) {
            vnode_put(found);
            self->setProperty("MetalPluginName", kSystemPlugin);
            PiDetail("Metal's plug-in is the one on the system's volume");
        }
        if (context != nullptr) {
            vfs_context_rele(context);
        }
    }
    self->release();
    thread_terminate(current_thread());
}

IOReturn
BroadcomV3D71Accelerator::newUserClient(task_t owningTask, void *securityID, UInt32 type, OSDictionary *properties, IOUserClient **handler)
{
    if (type == 0) {
        return super::newUserClient(owningTask, securityID, type, properties, handler); // IOUserClientClass in the personality
    }
    if (type != BroadcomV3D71SurfaceClient::kType || !_opensGL) {
        return kIOReturnUnsupported;
    }
    BroadcomV3D71SurfaceClient *client = OSTypeAlloc(BroadcomV3D71SurfaceClient);
    if (client == nullptr || !client->initWithTask(owningTask, securityID, type, properties)) {
        OSSafeReleaseNULL(client);
        return kIOReturnNoMemory;
    }
    if (!client->attach(this)) {
        client->release();
        return kIOReturnError;
    }
    if (!client->start(this)) {
        client->detach(this);
        client->release();
        return kIOReturnNotPermitted;
    }
    *handler = client;
    return kIOReturnSuccess;
}

IOSurfaceRoot *
BroadcomV3D71Accelerator::surfaces()
{
    IOSurfaceRoot *root = __atomic_load_n(&_surfaces, __ATOMIC_ACQUIRE);
    if (root == nullptr && (root = BroadcomV3D71Pictures::copyRoot()) != nullptr) {
        IOSurfaceRoot *before = nullptr;
        if (!__atomic_compare_exchange_n(&_surfaces, &before, root, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            BroadcomV3D71Pictures::releaseRoot(root); // another thread was first
            root = before;
        }
    }
    return root;
}

void *
BroadcomV3D71Accelerator::copyPicture(uint32_t number, task_t program)
{
    IOSurfaceRoot *root = surfaces();
    return root != nullptr ? BroadcomV3D71Pictures::copy(root, number, program) : nullptr;
}

IOReturn
BroadcomV3D71Accelerator::copyPort(void *picture, task_t program, uint32_t *name)
{
    IOSurfaceRoot *root = surfaces();
    return root != nullptr ? BroadcomV3D71Pictures::copyPort(root, picture, program, name) : kIOReturnNotReady;
}

void
BroadcomV3D71Accelerator::stop(IOService *provider)
{
    tearDown();
    super::stop(provider);
}

void
BroadcomV3D71Accelerator::free()
{
    tearDown();
    _memory.destroyLock();
    _jobs.destroyLock();
    _statistics.destroyLock();
    _windows.destroyLock();
    BroadcomV3D71Pictures::releaseRoot(_surfaces);
    _surfaces = nullptr;
    if (_comers != nullptr) {
        IORWLockFree(_comers);
        _comers = nullptr;
    }
    if (_holder != nullptr) {
        IORWLockFree(_holder);
        _holder = nullptr;
    }
    OSSafeReleaseNULL(_statisticsKey);
    super::free();
}

void
BroadcomV3D71Accelerator::tearDown()
{
    if (_powered && !_gpu.isInReset()) {
        _gpu.silence();
    }
    for (IOFilterInterruptEventSource *&source : _sources) {
        if (source != nullptr) {
            source->disable();
            _workLoop->removeEventSource(source);
            OSSafeReleaseNULL(source);
        }
    }
    if (_gate != nullptr) {
        _workLoop->removeEventSource(_gate);
        OSSafeReleaseNULL(_gate);
    }
    _waker = nullptr;
    OSSafeReleaseNULL(_workLoop);
    if (_powered || _gpu.isAbsent()) {
        // After a reset the GPU translates nothing and runs nothing, so its memory can go. If it does not answer, the memory has to stay.
        // One that did not start never knew of any.
        const bool idle = !_powered || v3dReset(registers(kSMS)) == kIOReturnSuccess;
        _powered = false;
        _gpu.setAbsent(false);
        if (idle) {
            letGo(_memory.forget(true, [] { return true; }));
        }
        _memory.close();
        _memory.tables().removeAll();
        const auto drop = [idle](IOBufferMemoryDescriptor *&buffer) {
            if (idle && buffer != nullptr) {
                buffer->complete();
                OSSafeReleaseNULL(buffer);
            }
        };
        for (IOBufferMemoryDescriptor *&buffer : _buffers) {
            drop(buffer);
        }
        for (IOBufferMemoryDescriptor *&table : _tables) {
            drop(table);
        }
    }
    for (IOMemoryMap *&map : _registers) {
        OSSafeReleaseNULL(map);
    }
    if (_own != nullptr) {
        _memory.closeSpace(_own); // the programs' go with their connections
        _own = nullptr;
    }
}

#pragma mark - Hardware

V3DWords
BroadcomV3D71Accelerator::registers(Register block) const
{
    return V3DWords(reinterpret_cast<volatile void *>(_registers[block]->getVirtualAddress()));
}

bool
BroadcomV3D71Accelerator::mapRegisters(IOService *provider)
{
    struct Range {
        uint64_t address, length;
    } ranges[kRegisters];
    // the smallest block that has every register used there
    static constexpr uint64_t kLeast[kRegisters] = { 0x1300, 0x950, 0x404, 0x308 };
    OSData *data = OSDynamicCast(OSData, provider->getProperty("registers"));
    if (data == nullptr || data->getLength() != sizeof(ranges)) {
        PiError("the device tree's `registers` is missing or not %u ranges", kRegisters);
        return false;
    }
    memcpy(ranges, data->getBytesNoCopy(), sizeof(ranges));
    for (unsigned int i = 0; i < kRegisters; i++) {
        if (ranges[i].length < kLeast[i]) {
            PiError("register block %u is too small", i);
            return false;
        }
        IOMemoryDescriptor *block = IOMemoryDescriptor::withAddressRange(ranges[i].address, ranges[i].length, kIODirectionInOut, nullptr);
        _registers[i] = block != nullptr ? block->map(kIOMapInhibitCache) : nullptr;
        OSSafeReleaseNULL(block);
        if (_registers[i] == nullptr) {
            PiError("cannot map register block %u at 0x%llx", i, ranges[i].address);
            return false;
        }
    }
    return true;
}

IOReturn
BroadcomV3D71Accelerator::askFirmware(void *, uint32_t tag, uint32_t *words, uint32_t count)
{
    IOService *platform = getPlatform(); // IOService has the variant that takes a plain string
    return platform->callPlatformFunction("bcm2712-firmware", false, reinterpret_cast<void *>(static_cast<uintptr_t>(tag)), words,
        reinterpret_cast<void *>(static_cast<uintptr_t>(count)), nullptr);
}

/// Clock, power, reset, identity, in this order, and a few times if need be: see V3DStart.h.
IOReturn
BroadcomV3D71Accelerator::powerUp()
{
    IORegistryEntry *firmware = IORegistryEntry::fromPath("/arm-io/firmware", gIODTPlane);
    V3DFirmwareFunction ask = firmware != nullptr ? askFirmware : nullptr;
    V3DBusyFirmware test = { .firmware = ask };
    if (PE_parse_boot_argn("v3dbusy", &test.busy, sizeof(test.busy)) && test.busy != 0) {
        ask = V3DBusyFirmware::ask;
    }
    const V3DStart start = { .firmware = ask, .context = &test, .pm = registers(kPM), .sms = registers(kSMS), .hub = registers(kHub),
        .core = registers(kCore) };
    OSSafeReleaseNULL(firmware);
    V3DStart::Report report;
    const IOReturn result = start.run(&_clockHertz, &_identity, &report);
    if (result != kIOReturnSuccess) {
        PiError("the GPU does not start: %s failed at try %u, the last: %s", V3DStart::describe(report.failedAt), report.tries, stringFromReturn(result));
        if (_identity.hubWords[0] != 0 || _identity.coreWords[0] != 0) {
            PiError("not a V3D 7.1: hub 0x%08x 0x%08x, core 0x%08x", _identity.hubWords[0], _identity.hubWords[1], _identity.coreWords[0]);
        }
        return result;
    }
    if (report.tries > 1) {
        PiError("the GPU started at try %u; at the first, %s failed: %s", report.tries, V3DStart::describe(report.firstFailure), stringFromReturn(report.first));
    }
    _powered = true;
    _gpu.configure({ .hub = registers(kHub), .core = registers(kCore), .sms = registers(kSMS) });
    _gpu.silence();
    return kIOReturnSuccess;
}

#pragma mark - Memory

V3DWords
BroadcomV3D71Accelerator::memory(Buffer buffer) const
{
    return V3DWords(_buffers[buffer]->getBytesNoCopy());
}

IOBufferMemoryDescriptor *
BroadcomV3D71Accelerator::zeros(uint32_t bytes, IOOptionBits options)
{
    // what the GPU reaches, 36 bits, in whole pages of the CPU's
    const mach_vm_address_t mask = (1ull << 36) - 1 - PAGE_MASK;
    bytes = static_cast<uint32_t>(round_page(bytes));
    IOBufferMemoryDescriptor *memory = IOBufferMemoryDescriptor::inTaskWithPhysicalMask(kernel_task,
        static_cast<IOOptionBits>(kIODirectionInOut) | static_cast<IOOptionBits>(kIOMapWriteCombineCache) | options, bytes, mask);
    if (memory == nullptr || memory->prepare() != kIOReturnSuccess) {
        PiError("no memory: %u bytes", bytes);
        OSSafeReleaseNULL(memory);
        return nullptr;
    }
    bzero(memory->getBytesNoCopy(), bytes);
    return memory;
}

bool
BroadcomV3D71Accelerator::allocate(Buffer buffer, uint32_t bytes, uint32_t address, IOOptionBits options)
{
    IOBufferMemoryDescriptor *memory = zeros(bytes, options);
    if (memory == nullptr) {
        return false;
    }
    _buffers[buffer] = memory;
    bytes = static_cast<uint32_t>(memory->getLength());
    IOByteCount length;
    for (IOByteCount at = 0; address != 0 && at < bytes; at += length) {
        const addr64_t physical = memory->getPhysicalSegment(at, &length, kIOMemoryMapperNone);
        length = IOMin(length, bytes - at);
        const IOReturn result = physical == 0 ? kIOReturnVMError
            : _memory.tables().map(_own, address + static_cast<uint32_t>(at), physical, static_cast<uint32_t>(length), true);
        if (result != kIOReturnSuccess) {
            PiError("cannot map %u bytes for the GPU at 0x%08x: %s", bytes, address, stringFromReturn(result));
            return false;
        }
    }
    return true;
}

bool
BroadcomV3D71Accelerator::allocateTables()
{
    V3DTables &tables = _memory.tables();
    if (IORegistryEntry *chosen = IORegistryEntry::fromPath("/chosen", gIODTPlane)) {
        OSObject *low = chosen->copyProperty("low-memory");
        if (OSData *piece = OSDynamicCast(OSData, low); piece != nullptr && piece->getLength() == 2 * sizeof(uint64_t)) {
            uint64_t range[2]; // where it starts, and how long it is
            memcpy(range, piece->getBytesNoCopy(), sizeof(range));
            tables.setLow(range[0], range[1]);
        }
        OSSafeReleaseNULL(low);
        chosen->release();
    }
    for (IOBufferMemoryDescriptor *&table : _tables) {
        table = zeros(V3DTables::kBytes, kIOMemoryPhysicallyContiguous);
        if (table == nullptr) {
            break; // programs take turns with those that there are
        }
        tables.add(V3DWords(table->getBytesNoCopy()), table->getPhysicalSegment(0, nullptr, kIOMemoryMapperNone));
    }
    if (tables.count() < V3DTables::kMost) {
        PiError("%u page tables, not %u", tables.count(), V3DTables::kMost);
    }
    _memory.open(kOwnAddresses);
    BroadcomV3D71Mapping::budget.configure(max_mem);
    _own = _memory.openSpace();
    if (tables.count() == 0 || _own == nullptr || !allocate(kScratch, V3DTables::kPage, 0)) {
        return false;
    }
    _jobs.configure(&_gpu, &_memory, &_statistics, {
        .context = this,
        .sleep = &BroadcomV3D71Accelerator::sleepAtGate,
        .wake = &BroadcomV3D71Accelerator::wakeAtGate,
        .hold = &BroadcomV3D71Accelerator::holdGPU,
    }, _own);
    // A binner that runs out of memory for its tile lists gets pieces of this, one after the other; they stay the job's until its
    // tiles are drawn from them, and its program's until another one needs them.
    const bool feeds = allocate(kOverflow, V3DGPU::kMostOverflows * kOverflowPiece, 0, kIOMemoryPhysicallyContiguous);
    if (feeds) {
        _memory.setSpare({
            .words = memory(kOverflow),
            .physical = _buffers[kOverflow]->getPhysicalSegment(0, nullptr, kIOMemoryMapperNone),
            .address = kOverflowAddress,
            .pieces = V3DGPU::kMostOverflows,
            .bytes = kOverflowPiece,
        });
    } else {
        PiError("no memory for binners that run out of it: such a job fails");
    }
    uint32_t rest = 0; // off: whether it helps is not known: V3DGPU::Configuration
    PE_parse_boot_argn("v3drest", &rest, sizeof(rest));
    _gpu.configure({
        .hub = registers(kHub),
        .core = registers(kCore),
        .sms = registers(kSMS),
        .pageTable = tables.load(_own),
        .scratch = _buffers[kScratch]->getPhysicalSegment(0, nullptr, kIOMemoryMapperNone),
        .wait = &BroadcomV3D71Accelerator::waitForGPU,
        .waitContext = this,
        .overflow = feeds ? &BroadcomV3D71Accelerator::overflow : nullptr,
        .overflowContext = this,
        .changes = tables.changes(),
        .spare = memory(kScratch),
        .rest = rest < 1000 ? rest : 1000,
    });
    _gpu.askLinesBy(&BroadcomV3D71Accelerator::askLine, this, _identity.patch == 10);
    return true;
}

#pragma mark - Memory for programs

IOReturn
BroadcomV3D71Accelerator::mapForGPU(V3DSpace *client, BroadcomV3D71Mapping *mapping, bool writable)
{
    IOMemoryDescriptor *memory = mapping->memory();
    const IOByteCount bytes = memory->getLength();
    if (bytes == 0 || (bytes & PAGE_MASK) != 0 || bytes > kBroadcomV3D71BufferLimit) {
        return kIOReturnBadArgument;
    }
    IOReturn result = _memory.reserve(client, &mapping->gpu, static_cast<uint32_t>(bytes));
    if (result == kIOReturnNoSpace && _memory.isWaiting(client) && !_jobs.isBroken()) {
        reclaim(client);
        result = _memory.reserve(client, &mapping->gpu, static_cast<uint32_t>(bytes));
    }
    if (result != kIOReturnSuccess) {
        return result;
    }
    mapping->retain(); // the GPU's hold on it, until letGo()
    IOByteCount length = 0;
    for (IOByteCount at = 0; result == kIOReturnSuccess && at < bytes; at += length) {
        const addr64_t physical = memory->getPhysicalSegment(at, &length, kIOMemoryMapperNone);
        length = IOMin(length, bytes - at);
        result = physical == 0 || length == 0 ? kIOReturnVMError
            : _memory.enter(mapping->gpu, static_cast<uint32_t>(at), physical, static_cast<uint32_t>(length), writable);
    }
    v3dMemoryBarrier(); // the entries are there before anybody can tell a job of the address
    if (result != kIOReturnSuccess) {
        unmapFromGPU(mapping, nullptr);
    }
    return result;
}

void
BroadcomV3D71Accelerator::unmapFromGPU(BroadcomV3D71Mapping *mapping, V3DSpace *client)
{
    const bool idle = _memory.retire(&mapping->gpu);
    const bool own = client != nullptr && mapping->kind() == BroadcomV3D71Mapping::kWrapped;
    if (_gate != nullptr && (idle || own)) {
        Turn turn = { .client = client, .own = own ? &mapping->gpu : nullptr };
        _gate->runAction(OSMemberFunctionCast(IOCommandGate::Action, this, &BroadcomV3D71Accelerator::forgetGated), &turn);
        letGo(turn.forgotten);
    }
    if (_memory.isWaitingTooMuch() && !_jobs.isBroken()) { // a turn does not help if the GPU is broken
        reclaim(client);
    }
}

IOReturn
BroadcomV3D71Accelerator::forgetGated(void *argument, void *, void *, void *)
{
    Turn *turn = static_cast<Turn *>(argument);
    turn->forgotten = _jobs.forget(turn->client, turn->own);
    return kIOReturnSuccess;
}

void
BroadcomV3D71Accelerator::reclaim(V3DSpace *client)
{
    if (_gate != nullptr) {
        IORWLockRead(_comers);
        Turn turn = { .client = client };
        _jobs.queue(client, &turn.place);
        _gate->runAction(OSMemberFunctionCast(IOCommandGate::Action, this, &BroadcomV3D71Accelerator::turnGated), &turn);
        IORWLockUnlock(_comers);
        letGo(turn.forgotten);
    }
}

/// The GPU's hold on them. The memory goes back to the system with that, if nobody else has it.
void
BroadcomV3D71Accelerator::letGo(V3DMapping *forgotten)
{
    while (forgotten != nullptr) {
        V3DMapping *next = forgotten->next;
        static_cast<BroadcomV3D71Mapping *>(forgotten->owner)->release();
        forgotten = next;
    }
}

#pragma mark - Jobs of programs

void
BroadcomV3D71Accelerator::draw(V3DSpace *client, const BroadcomV3D71Draw &draw, const V3DTiles &tiles, BroadcomV3D71DrawResult *result)
{
    *result = {.failed = kBroadcomV3D71DrawBinning, .result = static_cast<uint32_t>(kIOReturnOffline)};
    Turn turn = { .client = client, .draw = &draw, .tiles = &tiles, .result = result };
    run(&turn, "drawing");
}

void
BroadcomV3D71Accelerator::compute(V3DSpace *client, const BroadcomV3D71Compute &compute, BroadcomV3D71DrawResult *result)
{
    *result = {.failed = kBroadcomV3D71Computing, .result = static_cast<uint32_t>(kIOReturnOffline)};
    Turn turn = { .client = client, .compute = &compute, .result = result };
    run(&turn, "compute job");
}

void
BroadcomV3D71Accelerator::move(V3DSpace *client, const BroadcomV3D71Move &move, BroadcomV3D71DrawResult *result)
{
    *result = {.failed = kBroadcomV3D71Moving, .result = static_cast<uint32_t>(kIOReturnOffline)};
    Turn turn = { .client = client, .move = &move, .result = result };
    run(&turn, "copy");
}

/// The kernel's own account of the GPU's time, by which powermetrics, the battery menu and the groups of programs go: what is told is added to
/// the program whose thread this is. macOS 26.5 lets only Apple's kexts link to it, so nothing is told there, but by a kernel that exports it to
/// all. A function that is missing is bound to the address of gOSKextUnresolved by kmutil, and to what that holds by the kernel's own linker,
/// which is what XNU's OSKextSymbolIsResolved() looks for: neither may be called.
extern "C" uint64_t gpu_accumulate_time(uint32_t scope, uint32_t gpu, uint32_t domain, uint64_t nanoseconds, uint64_t time) __attribute__((weak_import));

static void
tellTheKernel(uint64_t microseconds)
{
    const auto plain = [](const void *pointer) { return ptrauth_strip(pointer, ptrauth_key_function_pointer); };
    const void *function = plain(reinterpret_cast<const void *>(&gpu_accumulate_time));
    if (microseconds != 0 && function != nullptr && function != plain(gOSKextUnresolved) && function != plain(&gOSKextUnresolved)) {
        gpu_accumulate_time(1, 0, 0, microseconds * 1000, mach_absolute_time()); // 1: the thread that calls
    }
}

void
BroadcomV3D71Accelerator::run(Turn *turn, const char *what)
{
    if (_gate == nullptr || !_works) {
        _statistics.refused();
        return;
    }
    IORWLockRead(_comers);
    _jobs.queue(turn->client, &turn->place, V3DJobs::rank(turn->draw != nullptr ? turn->draw->milliseconds : turn->move != nullptr ? turn->move->milliseconds : turn->compute->milliseconds));
    _gate->runAction(OSMemberFunctionCast(IOCommandGate::Action, this, &BroadcomV3D71Accelerator::turnGated), turn);
    IORWLockUnlock(_comers);
    letGo(turn->forgotten);
    tellTheKernel(turn->used);
    tellWhetherItDraws();
    const BroadcomV3D71DrawResult &result = *turn->result;
    if (result.failed != kBroadcomV3D71DrawDone && result.result != static_cast<uint32_t>(kIOReturnOffline)) {
        // the 1st, 2nd, 4th, 8th ... one: a program can fail at every frame
        const uint32_t count = static_cast<uint32_t>(OSIncrementAtomic(&_failedJobs)) + 1;
        if ((count & (count - 1)) == 0) {
            char name[32] = "";
            proc_selfname(name, sizeof(name));
            PiError("a %s of %s[%d] failed while %s: %s, address 0x%llx, core status 0x%x, queue status 0x%x (failure %u)", what, name, proc_selfpid(),
                result.failed == kBroadcomV3D71DrawBinning ? "sorting" : result.failed == kBroadcomV3D71DrawRendering ? "drawing" : result.failed == kBroadcomV3D71Moving ? "copying" : "computing",
                stringFromReturn(static_cast<IOReturn>(result.result)), result.faultAddress, result.coreStatus, result.queueStatus, count);
        }
    }
    publishStatistics();
}

IOReturn
BroadcomV3D71Accelerator::turnGated(void *argument, void *, void *, void *)
{
    Turn *turn = static_cast<Turn *>(argument);
    turn->forgotten = turn->draw != nullptr ? _jobs.draw(turn->client, *turn->draw, *turn->tiles, turn->result, &turn->place)
        : turn->move != nullptr ? _jobs.move(turn->client, *turn->move, turn->result, &turn->place)
        : turn->compute != nullptr ? _jobs.compute(turn->client, *turn->compute, turn->result, &turn->place)
        : _jobs.pass(turn->client, &turn->place);
    turn->used = turn->result != nullptr ? _jobs.used() : 0;
    return kIOReturnSuccess;
}

#pragma mark - The gate

void
BroadcomV3D71Accelerator::sleepAtGate(void *context, void *event, uint32_t limit)
{
    IOCommandGate *gate = static_cast<BroadcomV3D71Accelerator *>(context)->_gate;
    if (limit == 0) {
        gate->commandSleep(event, THREAD_UNINT);
        return;
    }
    AbsoluteTime deadline;
    clock_interval_to_deadline(limit, kMicrosecondScale, &deadline);
    gate->commandSleep(event, deadline, THREAD_UNINT);
}

void
BroadcomV3D71Accelerator::wakeAtGate(void *context, void *event)
{
    static_cast<BroadcomV3D71Accelerator *>(context)->_gate->commandWakeup(event);
}

void
BroadcomV3D71Accelerator::holdGPU(void *context, bool holds)
{
    IORWLock *holder = static_cast<BroadcomV3D71Accelerator *>(context)->_holder;
    if (holds) {
        IORWLockWrite(holder);
    } else {
        IORWLockUnlock(holder);
    }
}

#pragma mark - Interrupts

OSDefineMetaClassAndStructors(BroadcomV3D71WorkLoop, IOWorkLoop)

BroadcomV3D71WorkLoop *
BroadcomV3D71WorkLoop::make()
{
    BroadcomV3D71WorkLoop *loop = OSTypeAlloc(BroadcomV3D71WorkLoop);
    if (loop != nullptr && !loop->init()) {
        OSSafeReleaseNULL(loop);
    }
    return loop;
}

bool
BroadcomV3D71Accelerator::addInterrupts(IOService *provider)
{
    uint32_t wakes = 0; // off: untried on a Pi, and nothing on a Mac tries it
    PE_parse_boot_argn("v3dwakes", &wakes, sizeof(wakes));
    _waker = wakes != 0 ? BroadcomV3D71WorkLoop::make() : nullptr;
    _workLoop = wakes != 0 ? _waker : IOWorkLoop::workLoop();
    _gate = IOCommandGate::commandGate(this);
    if (_workLoop == nullptr || _gate == nullptr || _workLoop->addEventSource(_gate) != kIOReturnSuccess) {
        PiError("no work loop");
        OSSafeReleaseNULL(_gate);
        return false;
    }
    for (int i = 0; i < kInterrupts && !_gpu.isAbsent(); i++) {
        _sources[i] = IOFilterInterruptEventSource::filterInterruptEventSource(this,
            OSMemberFunctionCast(IOInterruptEventSource::Action, this, &BroadcomV3D71Accelerator::interruptOccurred),
            &BroadcomV3D71Accelerator::filterInterrupt, provider, i);
        if (_sources[i] == nullptr || _workLoop->addEventSource(_sources[i]) != kIOReturnSuccess) {
            PiError("cannot take interrupt %d", i);
            OSSafeReleaseNULL(_sources[i]);
            return false;
        }
        _sources[i]->enable();
    }
    return true;
}

/// In interrupt context. The GPU's line is quiet when it returns, so the interrupt need not stay off until the work loop has run.
bool
BroadcomV3D71Accelerator::filterInterrupt(OSObject *owner, IOFilterInterruptEventSource *source)
{
    BroadcomV3D71Accelerator *self = static_cast<BroadcomV3D71Accelerator *>(owner);
    if (self->_gpu.isInReset()) {
        // Its registers must not be read now, so the line cannot be quieted. It stays off until the work loop has run, or an interrupt
        // that does not go away would take the processor for good.
        self->_gpu.cameInReset();
        return true;
    }
    const bool hub = source->getIntIndex() == kHubInterrupt;
    if (hub ? self->_gpu.handleHubInterrupt() : self->_gpu.handleCoreInterrupt()) {
        OSIncrementAtomic(&self->_interruptCounts[hub ? kHubInterrupt : kCoreInterrupt]);
        if (self->_gpu.hasToWake()) {
            if (self->_waker != nullptr) {
                thread_wakeup_prim(&self->_gpu, FALSE, THREAD_AWAKENED); // the work loop's thread would only do the same, later
            } else {
                source->signalInterrupt();
            }
        }
    }
    // A line that stays up whatever the handler does is turned off, or the machine would stand still. The job fails, and a reset follows.
    // So is one that is up without a reason, but then nothing fails: V3DGPU::looksItself().
    return self->_gpu.isStuck() || self->_gpu.looksItself();
}

/// On the work loop, with the gate: so the thread in waitForGPU() is either asleep or has not looked yet.
void
BroadcomV3D71Accelerator::interruptOccurred(IOInterruptEventSource *source, int)
{
    if (_gpu.isInReset() || _gpu.isStuck() || _gpu.looksItself()) {
        // The reset has failed, or is still to come. IOKit would turn the line on again now, only for the filter to turn it off again, and so on.
        source->disable();
        _linesOff = true;
    }
    _gate->commandWakeup(&_gpu);
}

bool
BroadcomV3D71Accelerator::overflow(void *context, unsigned piece, uint32_t *address, uint32_t *bytes)
{
    BroadcomV3D71Accelerator *self = static_cast<BroadcomV3D71Accelerator *>(context);
    return self->_memory.lend(self->_jobs.client(), piece, address, bytes);
}

void
BroadcomV3D71Accelerator::waitForGPU(void *context, uint32_t done, uint32_t limit)
{
    static_cast<BroadcomV3D71Accelerator *>(context)->waitForGPU(done, limit);
}

void
BroadcomV3D71Accelerator::waitForGPU(uint32_t done, uint32_t limit)
{
    if (_linesOff && !_gpu.looksItself()) { // the GPU is back, or there would be no job
        _linesOff = false;
        for (IOFilterInterruptEventSource *source : _sources) {
            source->enable();
        }
    }
    // The gate stays closed while this looks: whoever else wants it waits as long as that, at most.
    _gpu.waitAsleep(done, limit, _watches, [&](uint32_t microseconds) {
        AbsoluteTime until;
        clock_interval_to_deadline(microseconds, kMicrosecondScale, &until);
        _waker != nullptr ? sleepForInterrupt(done, until) : _gate->commandSleep(&_gpu, until, THREAD_UNINT);
    });
}

/// As commandSleep(), for a wake that comes from the interrupt's handler, which has no gate: this thread says that it will sleep and looks once
/// more then. So the handler finds it, or it finds what the handler wrote. (kern/sched_prim.h of the Kernel framework; IOLockSleep() of IOKit
/// does it in this order too: the wait is declared, the lock let go of, and then the thread stops.)
int
BroadcomV3D71Accelerator::sleepForInterrupt(uint32_t done, AbsoluteTime until)
{
    assert_wait_deadline(&_gpu, THREAD_UNINT, until);
    if (_gpu.isFinished(done)) {
        thread_wakeup_prim(&_gpu, FALSE, THREAD_AWAKENED); // this thread, which has not stopped yet
    }
    unsigned held = 0; // the gate may be closed more than once, one call within another
    for (; _waker->inGate(); held++) {
        _waker->open();
    }
    const int woken = thread_block(THREAD_CONTINUE_NULL);
    for (; held > 0; held--) {
        _waker->close();
    }
    return woken;
}

/// With the gate, between jobs, as V3DGPU::looksItself(): the filter then turns the line off at the first interrupt.
bool
BroadcomV3D71Accelerator::askLine(void *context, unsigned line, uint32_t microseconds)
{
    BroadcomV3D71Accelerator *self = static_cast<BroadcomV3D71Accelerator *>(context);
    static_assert(kCoreInterrupt == static_cast<int>(V3DLineNotes::kCore) && kHubInterrupt == static_cast<int>(V3DLineNotes::kHub));
    IOFilterInterruptEventSource *source = self->_sources[line];
    if (source == nullptr) {
        return false;
    }
    const V3DLineCalls &calls = self->_gpu.calls(static_cast<V3DLineNotes::Line>(line));
    const uint32_t before = calls.count();
    source->enable();
    const uint64_t began = v3dUptimeMicroseconds();
    while (calls.count() == before && v3dUptimeMicroseconds() - began < microseconds) {
        __builtin_arm_yield();
    }
    source->disable();
    self->_linesOff = true; // whatever interruptOccurred() finds when it gets the gate: waitForGPU() turns them on again
    return calls.count() != before;
}

#pragma mark - What it can do

void
BroadcomV3D71Accelerator::info(BroadcomV3D71Info *info) const
{
    *info = BroadcomV3D71Info{
        .interfaceVersion = kBroadcomV3D71InterfaceVersion,
        .patch = _identity.patch,
        .cores = _identity.cores,
        .slices = _identity.slices,
        .qpus = _identity.qpus,
        .virtualAddressBits = _identity.virtualBits,
        .physicalAddressBits = _identity.physicalBits,
        .vertexBytes = _identity.vertexBytes,
        .clockHertz = _clockHertz,
        .works = (_works ? kBroadcomV3D71Works | kBroadcomV3D71SkipsTiles | kBroadcomV3D71KeepsApart : 0u) | (_works && _jobs.copies() ? kBroadcomV3D71Moves : 0u) | (_opensGL ? kBroadcomV3D71Windows : 0u)
            | (_logsAll ? kBroadcomV3D71LogsAll : 0u)
            | (_takesOwn ? kBroadcomV3D71TakesOwnMemory : 0u),
    };
}

void
BroadcomV3D71Accelerator::publish()
{
    if (_gpu.isAbsent()) {
        setProperty("model", "Broadcom VideoCore VII (V3D 7.1), which did not start");
        return;
    }
    char model[64]; // the name of the Metal device: System Information tells the version of Metal only of a device with the same name
    snprintf(model, sizeof(model), "Broadcom VideoCore VII V3D 7.1.%u", _identity.patch);
    setProperty("model", model);
    // The number of Broadcom at the PCI-SIG, as the maker of a GPU on a card has it here. Mesa has the same for this GPU, and ANGLE, WebKit's
    // OpenGL, knows it as Broadcom's: it asks for the maker to choose what to work around.
    static constexpr uint8_t kBroadcom[] = { 0xe4, 0x14, 0, 0 };
    setProperty("vendor-id", const_cast<uint8_t *>(kBroadcom), sizeof(kBroadcom));
    setProperty("gpu-core-count", _identity.qpus, 32);
    setProperty("V3DClockHz", _clockHertz, 32);
    setProperty("V3DSlices", _identity.slices, 32);
    setProperty("V3DVirtualAddressBits", _identity.virtualBits, 32);
    setProperty("V3DPhysicalAddressBits", _identity.physicalBits, 32);
    setProperty("V3DVertexMemory", _identity.vertexBytes, 32);
    PiBasic("V3D 7.1.%u, %u core, %u slices, %u QPUs, %u-bit virtual and %u-bit physical addresses, %u KiB for vertices, %u MHz",
        _identity.patch, _identity.cores, _identity.slices, _identity.qpus, _identity.virtualBits, _identity.physicalBits,
        _identity.vertexBytes / 1024, _clockHertz / 1000000);
    PiDetail("version 63");
}

bool
BroadcomV3D71Accelerator::compareName(OSString *name, OSString **matched) const
{
    if (super::compareName(name, matched)) {
        return true;
    }
    if (name == nullptr || !name->isEqualTo("sgx")) {
        return false;
    }
    if (matched != nullptr) {
        name->retain(); // the caller releases it
        *matched = name;
    }
    return true;
}

void
BroadcomV3D71Accelerator::publishStatistics()
{
    V3DStatistics::Numbers numbers;
    if (!_statistics.sample(v3dUptimeMicroseconds(), &numbers)) {
        return;
    }
    const V3DMemory::Use memory = _memory.use();
    const uint64_t made = BroadcomV3D71Mapping::budget.made();
    const uint32_t core = _gpu.calls(V3DLineNotes::kCore).longestRun(), hub = _gpu.calls(V3DLineNotes::kHub).longestRun(), longest = core > hub ? core : hub;
    for (unsigned i = 0; i < V3DStatistics::kLineTexts; i++) {
        static const char *const keys[] = { "V3DInterruptLine", "V3DInterruptLineRegisters", "V3DInterruptLineEnd" };
        char text[V3DStatistics::kLineText];
        _statistics.copyLineText(i, text);
        if (text[0] != 0) {
            setProperty(keys[i], text);
        }
    }
    const struct {
        const char *key;
        uint64_t value;
    } entries[] = {
        { "Device Utilization %", numbers.device },
        { "Tiler Utilization %", numbers.tiler },
        { "Renderer Utilization %", numbers.renderer },
        // What the kext has made. A surface is wrapped by each program that has it, and would count for each: it is counted as the surface's already.
        { "Alloc system memory", made },
        { "In use system memory", made > memory.waitingMade ? made - memory.waitingMade : 0 }, // the two are not looked at in one moment
        { "V3DMappedMemory", memory.given }, // by the GPU's addresses, wrapped memory too: for tools that look for what stays behind
        // How often a program's own memory was taken, and let go of while the program went on: a program that does that for each picture loses time by it
        { "V3DWraps", __atomic_load_n(&_wraps[0], __ATOMIC_RELAXED) },
        { "V3DUnwraps", __atomic_load_n(&_wraps[1], __ATOMIC_RELAXED) },
        // Pages of 4 KiB that the GPU was given since the start, and those of them in the memory below the kernel's own, if the loader gave it that
        { "V3DMappedPages", _memory.tables().mapped() },
        { "V3DMappedPagesLow", _memory.tables().mappedLow() },
        { "recoveryCount", numbers.resets },
        { "lastRecoveryTime", numbers.lastReset },
        { "V3DFailedResets", numbers.failedResets },
        { "V3DJobs", numbers.jobs },
        { "V3DFailedJobs", numbers.failedJobs },
        // A job is given up when it stands still for 2 s: how near the others came. Long ones may be a program's own, or wait for a memory that others keep busy
        { "V3DLongestJobMicroseconds", numbers.longestJob },
        { "V3DJobsOver100ms", numbers.over100ms },
        { "V3DJobsOver1s", numbers.over1s },
        { "V3DLostInterrupts", _gpu.lostEnds() }, // ends that nobody had been told of, found when the job's time was over
        { "V3DRefusedJobs", numbers.refusedJobs },        // the GPU was not working: neither jobs nor failed ones
        { "V3DWorks", _works && !_jobs.isBroken() ? 1ull : 0ull }, // now, where V3DSelfTest is about the start
        { "V3DAddressBytesFree", memory.free }, // of the program that has the most memory
        { "V3DInterruptLineUp", _gpu.looksItself() ? 1ull : 0ull }, // without a reason: the jobs are looked at instead
        { "V3DInterruptLineUpTimes", numbers.lineUps },             // it was quiet again in between
        { "V3DInterruptLineUpJob", numbers.lineUpJob },             // the last job before the first of these times, by V3DJobs
        { "V3DInterruptLongestRun", longest },                     // calls without a reason, one after the other: V3DLineCalls
        { "V3DPrograms", memory.spaces },       // connections, the kext's own among them
        { "V3DCoreInterrupts", static_cast<uint64_t>(_interruptCounts[kCoreInterrupt]) },
        { "V3DWaits", numbers.waits }, // for a drawing, for each half of one whose tiles are looked through, or for a compute job
        { "V3DWaitsWithoutSleep", numbers.watched },
        { "V3DWaitsLateMicroseconds", numbers.late }, // all of them, from the GPU's interrupt until the program's thread went on
        { "V3DFlushes", numbers.flushes }, // of the GPU's translations, before a job whose program's memory has changed
        { "V3DFlushMicroseconds", numbers.flushMicroseconds },
    };
    OSDictionary *dictionary = OSDictionary::withCapacity(sizeof(entries) / sizeof(entries[0]));
    for (const auto &entry : entries) {
        OSNumber *number = OSNumber::withNumber(entry.value, 64);
        if (dictionary != nullptr && number != nullptr) {
            dictionary->setObject(entry.key, number);
        }
        OSSafeReleaseNULL(number);
    }
    if (dictionary != nullptr) {
        setProperty(_statisticsKey, dictionary);
    }
    OSSafeReleaseNULL(dictionary);
}

bool
BroadcomV3D71Accelerator::serializeProperties(OSSerialize *serialize) const
{
    const_cast<BroadcomV3D71Accelerator *>(this)->publishStatistics();
    return super::serializeProperties(serialize);
}

OSObject *
BroadcomV3D71Accelerator::copyProperty(const OSSymbol *key) const
{
    if (key == _statisticsKey && key != nullptr) {
        const_cast<BroadcomV3D71Accelerator *>(this)->publishStatistics();
    }
    return super::copyProperty(key);
}

OSObject *
BroadcomV3D71Accelerator::copyProperty(const char *key) const
{
    const OSSymbol *symbol = OSSymbol::withCString(key);
    OSObject *property = symbol != nullptr ? copyProperty(symbol) : nullptr;
    OSSafeReleaseNULL(symbol);
    return property;
}

IOReturn
BroadcomV3D71Accelerator::selfTestGated(void *turn, void *, void *, void *)
{
    V3DSelfTest::Step step = V3DSelfTest::kInitialize;
    static_cast<Turn *>(turn)->forgotten = _jobs.turn([&] {
        step = _test.run(_gpu, _identity.patch, memory(kCompute), memory(kWork), memory(kPicture));
        if (step == V3DSelfTest::kPassed) {
            return;
        }
        // Once more after a reset: whoever used the GPU before may have left it in the middle of something, and there is no other try until
        // the machine starts again
        PiError("self-test failed at %s: %s, address 0x%llx, core status 0x%x; once more after a reset", V3DSelfTest::describe(step),
            stringFromReturn(_test.result), _test.failure.address, _test.failure.coreStatus);
        static constexpr Buffer kUsed[] = { kCompute, kWork, kPicture };
        for (const Buffer buffer : kUsed) {
            bzero(_buffers[buffer]->getBytesNoCopy(), _buffers[buffer]->getLength());
        }
        if (_gpu.recover() == kIOReturnSuccess) {
            step = _test.run(_gpu, _identity.patch, memory(kCompute), memory(kWork), memory(kPicture));
        }
    });
    return step == V3DSelfTest::kPassed ? kIOReturnSuccess : kIOReturnError;
}

IOReturn
BroadcomV3D71Accelerator::askGated(void *turn, void *probe, void *, void *)
{
    static_cast<Turn *>(turn)->forgotten = _jobs.turn([&] {
        *static_cast<V3DSelfTest::Probe *>(probe) = _test.probe(_gpu, memory(kCompute), memory(kWork), memory(kList));
    });
    return kIOReturnSuccess;
}

/// The answers are for whoever reads the log. Nothing depends on them but one: a GPU that does not come back from this does not work.
void
BroadcomV3D71Accelerator::askTheGPU()
{
    if (_buffers[kList] == nullptr && !allocate(kList, V3DSelfTest::kListBytes, V3DSelfTest::kListAddress)) {
        return;
    }
    V3DSelfTest::Probe probe = {};
    Turn turn = {};
    _gate->runAction(OSMemberFunctionCast(IOCommandGate::Action, this, &BroadcomV3D71Accelerator::askGated), &turn, &probe);
    letGo(turn.forgotten);
    PiDetail("asked: a program that writes where there is no memory ends with %s, address 0x%llx", stringFromReturn(probe.write), probe.writeAddress);
    PiDetail("asked: a list that goes on after its picture ends with %s; its queue said 0x%x, %u us after the interrupt", stringFromReturn(probe.list),
        probe.queue.after, probe.queue.microseconds);
    const V3DGPU::Strange strange = _gpu.takeStrange();
    (void)strange; // a release build does not print it
    PiDetail("asked: a job whose interrupt nobody answers ends with %s, status 0x%x, and the next one with %s", stringFromReturn(probe.ignored),
        strange.stuckWith, stringFromReturn(probe.afterIgnored));
    if (probe.reset != kIOReturnSuccess) {
        PiError("the GPU does not come back from being asked: %s", stringFromReturn(probe.reset));
        _works = false;
        setProperty("V3DSelfTest", false);
    }
}

namespace {

/// For V3DMeasure: threads that read small blocks from all over some memory, as many as there are processors but one
struct Busy {
    static constexpr uint32_t kBytes = 32u << 20, kThreads = 3;
    enum : uint32_t { kWaits, kReads, kEnds };
    const uint8_t *memory;
    uint32_t state, threads;
};

} // namespace

void
BroadcomV3D71Accelerator::keepMemoryBusy(void *how, wait_result_t)
{
    Busy &busy = *static_cast<Busy *>(how);
    uint32_t place = 0x9e3779b9 * static_cast<uint32_t>(reinterpret_cast<uintptr_t>(current_thread()) >> 4), sum = 0;
    for (uint32_t state; (state = __atomic_load_n(&busy.state, __ATOMIC_ACQUIRE)) != Busy::kEnds;) {
        if (state == Busy::kWaits) {
            IOSleep(1);
            continue;
        }
        for (uint32_t n = 0; n < 4096; n++) {
            place = place * 1664525 + 1013904223;
            sum += *const_cast<const volatile uint8_t *>(busy.memory + (place >> 6) % (Busy::kBytes / 64) * 64);
        }
    }
    (void)sum;
    __atomic_sub_fetch(&busy.threads, 1, __ATOMIC_RELEASE);
    thread_terminate(current_thread());
}

IOReturn
BroadcomV3D71Accelerator::measureGated(void *turn, void *reset, void *busy, void *all)
{
    static_cast<Turn *>(turn)->forgotten = _jobs.turn([&] {
        if (_own->table == 0) { // the turn has given it one
            return;
        }
        V3DMeasure measure = { .say = [](void *, const char *line) { (void)line; PiBasic("%s", line); },
            .busy = [](void *how, bool keeps) { __atomic_store_n(&static_cast<Busy *>(how)->state, keeps ? Busy::kReads : Busy::kWaits, __ATOMIC_RELEASE); }, .context = busy };
        measure.run(_gpu, {
            .compute = memory(kCompute),
            .page = memory(kList), // its first two pages, which the GPU has at other addresses too; one of the CPU's has four of them
            .physical = _buffers[kList]->getPhysicalSegment(0, nullptr, kIOMemoryMapperNone),
            .spare = memory(kScratch),
            .entry = V3DWords(_tables[_own->table - 1]->getBytesNoCopy()).from(V3DMeasure::kTestAddress / V3DTables::kPage * 4),
        }, all != nullptr, static_cast<IOReturn *>(reset));
    });
    return kIOReturnSuccess;
}

/// Like askTheGPU(): for whoever reads the log.
void
BroadcomV3D71Accelerator::measureTheGPU(bool all)
{
    if (_buffers[kList] == nullptr && !allocate(kList, V3DSelfTest::kListBytes, V3DSelfTest::kListAddress)) {
        return;
    }
    Busy busy = {};
    uint8_t *memory = static_cast<uint8_t *>(IOMallocAligned(Busy::kBytes, PAGE_SIZE));
    if (memory != nullptr) {
        memset(memory, 1, Busy::kBytes); // else all of it may be one page
        busy.memory = memory;
        for (uint32_t i = 0; i < Busy::kThreads; i++) {
            __atomic_add_fetch(&busy.threads, 1, __ATOMIC_RELAXED);
            thread_t thread;
            if (kernel_thread_start(&BroadcomV3D71Accelerator::keepMemoryBusy, &busy, &thread) == KERN_SUCCESS) {
                thread_deallocate(thread);
            } else {
                __atomic_sub_fetch(&busy.threads, 1, __ATOMIC_RELAXED);
            }
        }
    }
    PiBasic("v3dstates: %u threads can keep the memory busy", __atomic_load_n(&busy.threads, __ATOMIC_RELAXED));
    IOReturn reset = kIOReturnSuccess;
    Turn turn = {};
    _gate->runAction(OSMemberFunctionCast(IOCommandGate::Action, this, &BroadcomV3D71Accelerator::measureGated), &turn, &reset, &busy, all ? &busy : nullptr);
    __atomic_store_n(&busy.state, Busy::kEnds, __ATOMIC_RELEASE);
    while (__atomic_load_n(&busy.threads, __ATOMIC_ACQUIRE) != 0) { // they read `busy` and its memory
        IOSleep(1);
    }
    if (memory != nullptr) {
        IOFreeAligned(memory, Busy::kBytes);
    }
    letGo(turn.forgotten);
    (void)_gpu.takeStrange();
    if (reset != kIOReturnSuccess) {
        PiError("the GPU does not come back from being measured: %s", stringFromReturn(reset));
        _works = false;
        setProperty("V3DSelfTest", false);
    }
}

bool
BroadcomV3D71Accelerator::runSelfTest()
{
    if (!allocate(kCompute, V3DSelfTest::kComputeBytes, V3DSelfTest::kComputeAddress)
        || !allocate(kWork, v3dSmallScene.workBytes(), v3dSmallScene.base)
        || !allocate(kPicture, v3dSmallScene.targetBytes(), v3dSmallScene.target)) {
        return false;
    }
    Turn turn = {};
    const IOReturn result = _gate->runAction(OSMemberFunctionCast(IOCommandGate::Action, this, &BroadcomV3D71Accelerator::selfTestGated), &turn);
    letGo(turn.forgotten);
    const uint32_t core = _interruptCounts[kCoreInterrupt], hub = _interruptCounts[kHubInterrupt];
    if (result == kIOReturnSuccess) {
        PiBasic("self-test passed: a job wrote 8 KiB in %u us, a fault was caught, a reset survived; %u core and %u hub interrupts",
            _test.computeMicroseconds, core, hub);
        PiDetail("drew a triangle, every pixel is right: sorted in %u us, drawn in %u us; top corner 0x%08x, right 0x%08x, left 0x%08x",
            _test.binMicroseconds, _test.renderMicroseconds, _test.samples[0], _test.samples[1], _test.samples[2]);
        const V3DGPU::QueueStatus &binner = _gpu.queueStatus(V3DGPU::kBinner), &renderer = _gpu.queueStatus(V3DGPU::kRenderer);
        PiDetail("the queues' status, while they ran and after: sorting 0x%x and 0x%x, drawing 0x%x and 0x%x; whether a list goes on after its job %s",
            binner.during, binner.after, renderer.during, renderer.after,
            binner.isChecked && renderer.isChecked ? "is looked at" : renderer.isChecked ? "is looked at for drawing only"
            : binner.isChecked ? "is looked at for sorting only" : "cannot be seen from that");
        return true;
    }
    if (_test.mismatch.got != _test.mismatch.want) {
        PiError("self-test failed at %s: word %u is 0x%08x, not 0x%08x; %u core and %u hub interrupts", V3DSelfTest::describe(_test.step),
            _test.mismatch.index, _test.mismatch.got, _test.mismatch.want, core, hub);
        if (_test.step == V3DSelfTest::kPicture) {
            PiError("the picture: top corner 0x%08x, right 0x%08x, left 0x%08x, first pixel 0x%08x, middle 0x%08x; %u pixels are not the background's; "
                "sorted in %u us, drawn in %u us", _test.samples[0], _test.samples[1], _test.samples[2], _test.samples[3], _test.samples[4],
                _test.painted, _test.binMicroseconds, _test.renderMicroseconds);
        }
    } else {
        PiError("self-test failed at %s: %s; address 0x%llx, core status 0x%x, queue status 0x%x; %u core and %u hub interrupts",
            V3DSelfTest::describe(_test.step), stringFromReturn(_test.result), _test.failure.address, _test.failure.coreStatus,
            _test.failure.queueStatus, core, hub);
    }
    return false;
}

namespace {

struct FrameReport {
    uint32_t binMicroseconds, renderMicroseconds;
    bool binned;
    V3DFailure failure;
    IOReturn reset;
};

} // namespace

IOReturn
BroadcomV3D71Accelerator::drawFrameGated(void *turn, void *argument, void *, void *)
{
    FrameReport *report = static_cast<FrameReport *>(argument);
    IOReturn result = kIOReturnError;
    static_cast<Turn *>(turn)->forgotten = _jobs.turn([&] {
        result = v3dScreenScene.draw(_gpu, 500000, &report->binned, &report->binMicroseconds, &report->renderMicroseconds);
        if (result != kIOReturnSuccess) { // it may still be at it, and the next turn is a program's
            report->failure = _gpu.failure();
            report->reset = _gpu.recover();
        }
    });
    return result;
}

/// The firmware's screen, if it is as the scene needs it.
bool
BroadcomV3D71Accelerator::mapScreen()
{
    PE_Video video = {};
    const V3DScene &scene = v3dScreenScene;
    if (getPlatform()->getConsoleInfo(&video) != kIOReturnSuccess || video.v_width != scene.width || video.v_height != scene.height
        || video.v_rowBytes != scene.stride || video.v_depth != 32) {
        PiError("no screen to draw on: %lux%lu, %lu bits, %lu bytes a row", video.v_width, video.v_height, video.v_depth, video.v_rowBytes);
        return false;
    }
    const uint64_t physical = video.v_baseAddr & ~3ul; // the low bits are flags
    const IOReturn result = _memory.tables().map(_own, scene.target, physical, scene.targetBytes(), true);
    if (result != kIOReturnSuccess) {
        PiError("cannot map the screen at 0x%llx: %s", physical, stringFromReturn(result));
        return false;
    }
    return true;
}

void
BroadcomV3D71Accelerator::drawOnScreen(uint32_t milliseconds)
{
    if (!allocate(kScreenWork, v3dScreenScene.workBytes(), v3dScreenScene.base) || !mapScreen()) {
        return;
    }
    v3dScreenScene.load(memory(kScreenWork), _identity.patch);
    uint32_t frames = 0, slowestBin = 0, slowestRender = 0;
    const uint64_t end = v3dUptimeMicroseconds() + 1000ull * milliseconds;
    while (v3dUptimeMicroseconds() < end) {
        FrameReport report = {};
        Turn turn = {};
        const IOReturn result = _gate->runAction(
            OSMemberFunctionCast(IOCommandGate::Action, this, &BroadcomV3D71Accelerator::drawFrameGated), &turn, &report);
        letGo(turn.forgotten);
        if (result != kIOReturnSuccess) {
            const V3DFailure &failure = report.failure;
            PiError("frame %u on the screen failed while %s: %s; address 0x%llx, core status 0x%x, queue status 0x%x", frames,
                report.binned ? "drawing" : "sorting", stringFromReturn(result), failure.address, failure.coreStatus, failure.queueStatus);
            _works = report.reset == kIOReturnSuccess; // else it is offered to nobody
            setProperty("V3DSelfTest", false);
            return;
        }
        frames++;
        slowestBin = IOMax(slowestBin, report.binMicroseconds);
        slowestRender = IOMax(slowestRender, report.renderMicroseconds);
        IOSleep(16); // 60 a second at most: the point is to see it
    }
    PiDetail("%u frames on the screen, the slowest sorted in %u us and drawn in %u us", frames, slowestBin, slowestRender);
}
