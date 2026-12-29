// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71UserClient.cpp
//  BroadcomV3D71
//

#include "BroadcomV3D71UserClient.h"
#include "BroadcomV3D71Log.h"
#include "BroadcomV3D71Pictures.h"
#include "V3DOpens.h"
#include <IOKit/IOBufferMemoryDescriptor.h>
#include <IOKit/IOKitKeys.h>
#include <IOKit/IOLib.h>
#include <pexpert/pexpert.h>
#include <sys/kauth.h>
#include <sys/proc.h>

OSDefineMetaClassAndAbstractStructors(IOGPUDeviceUserClient, IOUserClient)
OSDefineMetaClassAndAbstractStructors(AGXDeviceUserClient, IOGPUDeviceUserClient)

#define super AGXDeviceUserClient
OSDefineMetaClassAndStructors(BroadcomV3D71UserClient, AGXDeviceUserClient)

static const char kAppUsage[] = "AppUsage";

bool
BroadcomV3D71UserClient::initWithTask(task_t owningTask, void *securityID, UInt32 type, OSDictionary *properties)
{
    if (!super::initWithTask(owningTask, securityID, type, properties)) {
        return false;
    }
    _task = owningTask;
    task_reference(_task); // so that no other gets its address while this has it
    // The kernel takes no lock around calls. It would hold it for the length of a job, and mapping memory (IOConnectMapMemory64) takes
    // it alone even if calls share it, so that a program that draws could not make a buffer meanwhile. The methods here take care of
    // themselves. The kernel asks for no entitlement: every program that draws needs the GPU.
    setProperty(kIOUserClientDefaultLockingKey, kOSBooleanFalse);
    setProperty(kIOUserClientDefaultLockingSetPropertiesKey, kOSBooleanTrue);
    setProperty(kIOUserClientDefaultLockingSingleThreadExternalMethodKey, kOSBooleanFalse);
    setProperty(kIOUserClientEntitlementsKey, kOSBooleanFalse);
    return true;
}

bool
BroadcomV3D71UserClient::start(IOService *provider)
{
    _accelerator = OSDynamicCast(BroadcomV3D71Accelerator, provider);
    if (_accelerator != NULL) {
        _accelerator->retain();
    }
    if (!_mappings.allocate()) {
        return false;
    }
    uint32_t logs = 0;
    _logs = PI_LOG_MAX > 1 && PE_parse_boot_argn("v3dlog", &logs, sizeof(logs)) && logs != 0;
    if (_accelerator == NULL || !mayOpen()) {
        return false;
    }
    char name[32] = "";
    proc_selfname(name, sizeof(name));
    const bool windowServer = strncmp(name, "WindowServer", sizeof(name)) == 0 && kauth_getuid() == kWindowServersUser; // any program can take the name
    _share = BroadcomV3D71Mapping::openShare(_task, windowServer);
    __atomic_store_n(&_space, _share != NULL ? _accelerator->openSpace(_task, windowServer) : NULL, __ATOMIC_RELEASE);
    return _space != NULL && super::start(provider);
}

/// By the arguments that the machine started with: see V3DOpens
bool
BroadcomV3D71UserClient::mayOpen()
{
    char name[V3DOpens::kName] = "", clients[256] = "";
    proc_selfname(name, sizeof(name));
    const bool listed = PE_parse_boot_argn("v3dclients", clients, sizeof(clients));
    uint32_t level = V3DOpens::kMetal;
    PE_parse_boot_argn("v3dmetal", &level, sizeof(level));
    return V3DOpens::toProgram(name, listed ? clients : nullptr, level);
}

/// The program is gone, or the GPU goes: either way nothing of the program's stays mapped for the GPU. None of its calls runs any more,
/// so none of its jobs does.
void
BroadcomV3D71UserClient::stop(IOService *provider)
{
    discardAll();
    super::stop(provider);
}

void
BroadcomV3D71UserClient::free()
{
    discardAll(); // nothing is left unless start() failed half way
    if (_space != NULL) {
        _accelerator->closeSpace(_space);
        _space = NULL;
    }
    if (_share != NULL) {
        BroadcomV3D71Mapping::closeShare(_share); // it stays while there is some of the memory
        _share = NULL;
    }
    if (_task != TASK_NULL) {
        task_deallocate(_task);
        _task = TASK_NULL;
    }
    _mappings.destroy();
    OSSafeReleaseNULL(_accelerator);
    super::free();
}

IOReturn
BroadcomV3D71UserClient::clientClose()
{
    terminate();
    return kIOReturnSuccess;
}

#pragma mark - What it had of the GPU

void
BroadcomV3D71UserClient::publishUsage()
{
    const V3DSpace *space = __atomic_load_n(&_space, __ATOMIC_ACQUIRE); // it is there until free(), and whoever asks holds on to this
    if (space == NULL) {
        return;
    }
    const V3DUsage usage = V3DJobs::usage(space);
    OSDictionary *dictionary = OSDictionary::withCapacity(3);
    OSString *api = OSString::withCString("Metal"); // OpenGL and OpenCL come through Metal too
    OSNumber *time = OSNumber::withNumber(usage.microseconds * 1000, 64), *last = OSNumber::withNumber(usage.lastSubmitted * 1000, 64);
    if (dictionary != NULL && api != NULL && time != NULL && last != NULL) {
        dictionary->setObject("API", api);
        dictionary->setObject("accumulatedGPUTime", time); // nanoseconds, both
        dictionary->setObject("lastSubmittedTime", last);
        const OSObject *entries[] = {dictionary};
        OSArray *array = OSArray::withObjects(entries, 1);
        if (array != NULL) {
            setProperty(kAppUsage, array);
        }
        OSSafeReleaseNULL(array);
    }
    OSSafeReleaseNULL(last);
    OSSafeReleaseNULL(time);
    OSSafeReleaseNULL(api);
    OSSafeReleaseNULL(dictionary);
}

bool
BroadcomV3D71UserClient::serializeProperties(OSSerialize *serialize) const
{
    const_cast<BroadcomV3D71UserClient *>(this)->publishUsage();
    return super::serializeProperties(serialize);
}

OSObject *
BroadcomV3D71UserClient::copyProperty(const OSSymbol *key) const
{
    if (key != NULL && key->isEqualTo(kAppUsage)) {
        const_cast<BroadcomV3D71UserClient *>(this)->publishUsage();
    }
    return super::copyProperty(key);
}

OSObject *
BroadcomV3D71UserClient::copyProperty(const char *key) const
{
    if (key != NULL && strcmp(key, kAppUsage) == 0) {
        const_cast<BroadcomV3D71UserClient *>(this)->publishUsage();
    }
    return super::copyProperty(key);
}

#pragma mark - Memory

IOReturn
BroadcomV3D71UserClient::adopt(BroadcomV3D71Mapping *mapping, bool writable, uint32_t *handle)
{
    IOReturn result = _accelerator->mapForGPU(_space, mapping, writable);
    if (result != kIOReturnSuccess) {
        return result;
    }
    using Handles = V3DHandles<BroadcomV3D71Mapping>;
    const Handles::Added added = _mappings.add(mapping, handle);
    if (added != Handles::kAdded) {
        _accelerator->unmapFromGPU(mapping, NULL);
    }
    return added == Handles::kAdded ? kIOReturnSuccess : added == Handles::kClosed ? kIOReturnOffline : kIOReturnNoResources; // all handles in use
}

/// All of it is given back first and forgotten by the GPU in one turn then.
void
BroadcomV3D71UserClient::discardAll()
{
    if (_accelerator == NULL) {
        return;
    }
    const bool any = _mappings.closeAll([this] { _accelerator->windows().leave(this); }, [this](BroadcomV3D71Mapping *mapping) {
        _accelerator->retire(mapping);
        mapping->release();
    });
    if (any) {
        _accelerator->reclaim();
    }
}

bool
BroadcomV3D71UserClient::take(V3DBudget::Kind kind, uint64_t bytes)
{
    if (BroadcomV3D71Mapping::budget.take(_share, kind, bytes)) {
        return true;
    }
    _accelerator->reclaim(_space);
    return BroadcomV3D71Mapping::budget.take(_share, kind, bytes);
}

IOReturn
BroadcomV3D71UserClient::createBuffer(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    if (client == NULL || arguments->scalarInputCount < 1 || arguments->scalarInputCount > 2) { // the table below lets any count through
        return kIOReturnBadArgument;
    }
    const uint64_t wanted = arguments->scalarInput[0];
    if (wanted == 0 || wanted > kBroadcomV3D71BufferLimit) {
        return kIOReturnBadArgument;
    }
    const vm_size_t bytes = round_page(static_cast<vm_size_t>(wanted));
    if (arguments->scalarInputCount == 2) {
        return client->takeOwn(arguments->scalarInput[1], bytes, arguments);
    }
    if (!client->take(V3DBudget::kMade, bytes)) {
        return kIOReturnNoMemory;
    }
    BroadcomV3D71Buffer *memory = BroadcomV3D71Buffer::make(bytes, client->_share);
    if (memory == NULL) {
        client->_accelerator->reclaim(client->_space); // what programs gave back a moment ago may be enough
        memory = client->take(V3DBudget::kMade, bytes) ? BroadcomV3D71Buffer::make(bytes, client->_share) : NULL;
    }
    if (memory == NULL) {
        return kIOReturnNoMemory;
    }
    BroadcomV3D71Mapping *mapping = BroadcomV3D71Mapping::withPreparedMemory(memory, BroadcomV3D71Mapping::kMade, client->_share);
    if (mapping == NULL) {
        return kIOReturnNoMemory;
    }
    uint32_t handle = 0;
    const IOReturn result = client->adopt(mapping, true, &handle);
    if (result == kIOReturnSuccess) {
        arguments->scalarOutput[0] = handle;
        arguments->scalarOutput[1] = mapping->address();
        arguments->scalarOutput[2] = mapping->bytes();
    }
    mapping->release();
    return result;
}

BroadcomV3D71Mapping *
BroadcomV3D71UserClient::hold(uint64_t first, uint64_t bytes, BroadcomV3D71Mapping::Kind kind, bool *writable, IOReturn *result)
{
    const V3DBudget::Kind account = BroadcomV3D71Mapping::account(kind);
    *result = kIOReturnNoMemory;
    if (!take(account, bytes)) {
        return NULL;
    }
    // Holds the pages in place, and fails for addresses that are not the program's. Memory that the program may only read,
    // a window's surface in WindowServer for one, the GPU may only read too: a job that writes there ends with a fault.
    IOMemoryDescriptor *memory = NULL;
    for (int attempt = 0; attempt < (kind == BroadcomV3D71Mapping::kWrapped ? 2 : 1); attempt++) {
        *writable = attempt == 0;
        memory = BroadcomV3D71Mapping::holdPages(first, bytes, *writable ? kIODirectionInOut : kIODirectionOut, _share, result);
        if (memory != NULL || *result == kIOReturnNoMemory) {
            break;
        }
    }
    if (memory == NULL) {
        BroadcomV3D71Mapping::give(_share, account, bytes);
        return NULL;
    }
    // The kernel zeroes a new page in the CPU's caches. The GPU does not see those: until they are written back it would read what the page's
    // last owner left, another program or the kernel. So this is not left to the program (kBroadcomV3D71Sync).
    *result = memory->performOperation(kIOMemoryIncoherentIOFlush, 0, bytes);
    if (*result != kIOReturnSuccess) {
        BroadcomV3D71Mapping::letPagesGo(memory, _share);
        BroadcomV3D71Mapping::give(_share, account, bytes);
        return NULL;
    }
    BroadcomV3D71Mapping *mapping = BroadcomV3D71Mapping::withPreparedMemory(memory, kind, _share);
    *result = mapping != NULL ? kIOReturnSuccess : kIOReturnNoMemory;
    return mapping;
}

/// How the calling program itself reaches a page of its own, as MAIR_EL1 has it: 0x44 is memory past the caches. -1: it does not reach it.
static int
typeForProgram(uint64_t address)
{
    uint8_t byte = 0;
    if (copyin(static_cast<user_addr_t>(address), &byte, sizeof(byte)) != 0) { // now the page is mapped
        return -1;
    }
    uint64_t answer = 1;
    IOSimpleLock *lock = IOSimpleLockAlloc(); // the question and its answer are on one core
    if (lock == NULL) {
        return -1;
    }
    const IOInterruptState state = IOSimpleLockLockDisableInterrupt(lock);
    __asm__ volatile("at s1e0r, %1\n isb\n mrs %0, par_el1" : "=r"(answer) : "r"(address) : "memory");
    IOSimpleLockUnlockEnableInterrupt(lock, state);
    IOSimpleLockFree(lock);
    return (answer & 1) != 0 ? -1 : static_cast<int>(answer >> 56);
}

/// kBroadcomV3D71CreateBuffer with memory that the driver has made in the program. Whatever else a program names here, the GPU gets no more than
/// kBroadcomV3D71WrapMemory would give it: pages that the program may write.
IOReturn
BroadcomV3D71UserClient::takeOwn(uint64_t first, uint64_t bytes, IOExternalMethodArguments *arguments)
{
    if (!_accelerator->takesOwnMemory()) {
        return kIOReturnUnsupported;
    }
    if ((first & PAGE_MASK) != 0 || first > UINT64_MAX - bytes) {
        return kIOReturnBadArgument;
    }
    IOReturn result = kIOReturnSuccess;
    bool writable = true;
    BroadcomV3D71Mapping *mapping = hold(first, bytes, BroadcomV3D71Mapping::kOwn, &writable, &result);
    if (mapping == NULL) {
        return result;
    }
    // The GPU does not see the CPU's caches, and nobody looks after them for this memory: so the program has to reach it past them
    const int type = typeForProgram(first), end = typeForProgram(first + bytes - PAGE_SIZE);
    static uint32_t said;
    if (said < 8 && (_logs || type != 0x44 || end != 0x44)) {
        said++;
        if (type != 0x44 || end != 0x44) {
            PiError("%llu KB of a program's memory are of type 0x%x for it, at the end 0x%x: refused", bytes >> 10, type, end);
        } else {
            PiDetail("%llu KB of a program's memory are of type 0x%x for it, at the end 0x%x", bytes >> 10, type, end);
        }
    }
    if (type != 0x44 || end != 0x44) {
        mapping->release();
        return kIOReturnUnsupported;
    }
    uint32_t handle = 0;
    result = adopt(mapping, true, &handle);
    if (result == kIOReturnSuccess) {
        arguments->scalarOutput[0] = handle;
        arguments->scalarOutput[1] = mapping->address();
        arguments->scalarOutput[2] = mapping->bytes();
    }
    mapping->release();
    return result;
}

IOReturn
BroadcomV3D71UserClient::wrapMemory(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    const uint64_t address = arguments->scalarInput[0], wanted = arguments->scalarInput[1];
    const uint64_t first = trunc_page_64(address);
    // not past the end of the addresses, where rounding up would wrap around
    if (client == NULL || wanted == 0 || wanted > kBroadcomV3D71BufferLimit || address > UINT64_MAX - wanted - PAGE_SIZE) {
        return kIOReturnBadArgument;
    }
    const uint64_t bytes = round_page_64(address + wanted) - first;
    if (bytes > kBroadcomV3D71BufferLimit) {
        return kIOReturnBadArgument;
    }
    IOReturn result = kIOReturnSuccess;
    bool writable = true;
    BroadcomV3D71Mapping *mapping = client->hold(first, bytes, BroadcomV3D71Mapping::kWrapped, &writable, &result);
    if (mapping == NULL) {
        return result;
    }
    uint32_t handle = 0;
    result = client->adopt(mapping, writable, &handle);
    if (result == kIOReturnSuccess) {
        client->_accelerator->countsWrap(true);
        arguments->scalarOutput[0] = handle;
        arguments->scalarOutput[1] = mapping->address() + (address - first);
        arguments->scalarOutput[2] = mapping->bytes() - (address - first);
    }
    mapping->release();
    return result;
}

IOReturn
BroadcomV3D71UserClient::freeBuffer(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    BroadcomV3D71Mapping *mapping = client != NULL ? client->_mappings.take(arguments->scalarInput[0]) : NULL;
    if (mapping == NULL) {
        return kIOReturnBadArgument;
    }
    client->_accelerator->unmapFromGPU(mapping, client->_space);
    if (mapping->kind() == BroadcomV3D71Mapping::kWrapped) {
        client->_accelerator->countsWrap(false);
    }
    mapping->release();
    return kIOReturnSuccess;
}

IOReturn
BroadcomV3D71UserClient::draw(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    if (client == NULL) {
        return kIOReturnBadArgument;
    }
    if (client->_mappings.isClosed()) {
        return kIOReturnOffline;
    }
    BroadcomV3D71Draw draw = {};
    BroadcomV3D71DrawResult result;
    const uint32_t bytes = arguments->structureInputSize;
    if (arguments->structureInput == NULL || (bytes != sizeof(draw) && bytes != kBroadcomV3D71DrawBytes)) {
        return kIOReturnBadArgument;
    }
    memcpy(&draw, arguments->structureInput, bytes);
    V3DTiles tiles;
    BroadcomV3D71Mapping *mapping = NULL;
    if (draw.handle != 0) {
        // held until the job is over: the kernel reads and writes there
        mapping = client->_mappings.copy(draw.handle);
        IOBufferMemoryDescriptor *memory = mapping == NULL || mapping->kind() != BroadcomV3D71Mapping::kMade ? NULL : OSDynamicCast(IOBufferMemoryDescriptor, mapping->memory());
        if (memory == NULL || !tiles.open(draw, memory->getBytesNoCopy(), mapping->address(), mapping->bytes())) {
            OSSafeReleaseNULL(mapping);
            return kIOReturnBadArgument;
        }
    }
    client->_accelerator->draw(client->_space, draw, tiles, &result);
    OSSafeReleaseNULL(mapping);
    memcpy(arguments->structureOutput, &result, sizeof(result));
    return kIOReturnSuccess;
}

IOReturn
BroadcomV3D71UserClient::compute(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    if (client == NULL) {
        return kIOReturnBadArgument;
    }
    if (client->_mappings.isClosed()) {
        return kIOReturnOffline;
    }
    BroadcomV3D71Compute compute;
    BroadcomV3D71DrawResult result;
    memcpy(&compute, arguments->structureInput, sizeof(compute));
    client->_accelerator->compute(client->_space, compute, &result);
    memcpy(arguments->structureOutput, &result, sizeof(result));
    return kIOReturnSuccess;
}

IOReturn
BroadcomV3D71UserClient::move(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    if (client == NULL) {
        return kIOReturnBadArgument;
    }
    if (client->_mappings.isClosed()) {
        return kIOReturnOffline;
    }
    BroadcomV3D71Move move; // a copy: the program cannot change it after it was looked at
    BroadcomV3D71DrawResult result;
    memcpy(&move, arguments->structureInput, sizeof(move));
    client->_accelerator->move(client->_space, move, &result);
    memcpy(arguments->structureOutput, &result, sizeof(result));
    return kIOReturnSuccess;
}

/// The CPU's caches and a program's memory that the GPU reads and writes behind them. The kext's own memory the CPU does not cache.
IOReturn
BroadcomV3D71UserClient::sync(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    const uint64_t what = arguments->scalarInput[1];
    if (client == NULL || what > kBroadcomV3D71SyncFlush) {
        return kIOReturnBadArgument;
    }
    BroadcomV3D71Mapping *mapping = client->_mappings.copy(arguments->scalarInput[0]);
    if (mapping == NULL) {
        return kIOReturnBadArgument;
    }
    IOReturn result = kIOReturnSuccess;
    if (mapping->kind() == BroadcomV3D71Mapping::kWrapped) {
        // (by address, and so in every core's caches, also for much memory: the Pi's kernel has no size from which on XNU goes by the sets of
        // one core's, c_bulksize_op in osfmk/arm/cpuid.c)
        result = mapping->memory()->performOperation(what == kBroadcomV3D71SyncStore ? kIOMemoryIncoherentIOStore : kIOMemoryIncoherentIOFlush, 0,
                                                     mapping->memory()->getLength());
    }
    mapping->release();
    return result;
}

/// IOConnectMapMemory64(connection, handle, ...): only memory that the kext made. The program has its own already.
IOReturn
BroadcomV3D71UserClient::clientMemoryForType(UInt32 type, IOOptionBits *options, IOMemoryDescriptor **memory)
{
    BroadcomV3D71Mapping *mapping = _mappings.copy(type);
    if (mapping == NULL) {
        return kIOReturnBadArgument;
    }
    IOReturn result = kIOReturnBadArgument;
    if (mapping->kind() == BroadcomV3D71Mapping::kMade) {
        *memory = mapping->memory();
        (*memory)->retain(); // the caller releases it
        *options = (*options & ~static_cast<IOOptionBits>(kIOMapCacheMask)) | static_cast<IOOptionBits>(kIOMapWriteCombineCache);
        result = kIOReturnSuccess;
    }
    mapping->release();
    return result;
}

#pragma mark - Methods

IOReturn
BroadcomV3D71UserClient::externalMethod(uint32_t selector, IOExternalMethodArguments *arguments, IOExternalMethodDispatch *, OSObject *, void *)
{
    // scalars in, bytes in, scalars out, bytes out: the kernel refuses a call with other sizes
    static const IOExternalMethodDispatch methods[kBroadcomV3D71Methods] = {
        {&BroadcomV3D71UserClient::getInfo, 0, 0, 0, sizeof(BroadcomV3D71Info)}, // kBroadcomV3D71GetInfo
        {&BroadcomV3D71UserClient::log, 0, kIOUCVariableStructureSize, 0, 0},     // kBroadcomV3D71Log
        {&BroadcomV3D71UserClient::createBuffer, kIOUCVariableStructureSize, 0, 3, 0}, // kBroadcomV3D71CreateBuffer: 1 or 2
        {&BroadcomV3D71UserClient::wrapMemory, 2, 0, 3, 0},                       // kBroadcomV3D71WrapMemory
        {&BroadcomV3D71UserClient::freeBuffer, 1, 0, 0, 0},                       // kBroadcomV3D71FreeBuffer
        {&BroadcomV3D71UserClient::draw, 0, kIOUCVariableStructureSize, 0, sizeof(BroadcomV3D71DrawResult)}, // kBroadcomV3D71Draw
        {&BroadcomV3D71UserClient::sync, 2, 0, 0, 0},                             // kBroadcomV3D71Sync
        {&BroadcomV3D71UserClient::compute, 0, sizeof(BroadcomV3D71Compute), 0, sizeof(BroadcomV3D71DrawResult)}, // kBroadcomV3D71Compute
        {&BroadcomV3D71UserClient::attachWindow, 3, 0, 4, 0},                     // kBroadcomV3D71AttachWindow
        {&BroadcomV3D71UserClient::givePicture, 3, 0, 0, 0},                      // kBroadcomV3D71GivePicture
        {&BroadcomV3D71UserClient::takePicture, 2, 0, 1, 0},                      // kBroadcomV3D71TakePicture
        {&BroadcomV3D71UserClient::move, 0, sizeof(BroadcomV3D71Move), 0, sizeof(BroadcomV3D71DrawResult)}, // kBroadcomV3D71Move
    };
    if (selector >= kBroadcomV3D71Methods) {
        return kIOReturnUnsupported;
    }
    return super::externalMethod(selector, arguments, const_cast<IOExternalMethodDispatch *>(&methods[selector]), this, NULL);
}

IOReturn
BroadcomV3D71UserClient::getInfo(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    if (client == NULL || client->_accelerator == NULL || arguments->structureOutput == NULL) {
        return kIOReturnBadArgument;
    }
    client->_accelerator->info(static_cast<BroadcomV3D71Info *>(arguments->structureOutput));
    return kIOReturnSuccess;
}

#pragma mark - Windows

IOReturn
BroadcomV3D71UserClient::attachWindow(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    const uint64_t *in = arguments->scalarInput;
    if (client == NULL || in[0] > UINT32_MAX || in[1] > UINT32_MAX || in[2] > UINT32_MAX) {
        return kIOReturnBadArgument;
    }
    const V3DWindows::Size own = {static_cast<uint32_t>(in[1]), static_cast<uint32_t>(in[2])};
    const bool asks = in[1] == UINT32_MAX && in[2] == UINT32_MAX;
    V3DWindows::State state = {};
    // so that a connection that closes leaves none behind
    const bool good = client->_mappings.whileOpen([&] {
        return client->_accelerator->windows().attach(static_cast<uint32_t>(in[0]), client->_task, client, asks ? nullptr : &own, &state);
    });
    if (!good) {
        return kIOReturnNotFound;
    }
    arguments->scalarOutput[0] = state.mode;
    arguments->scalarOutput[1] = state.size.width;
    arguments->scalarOutput[2] = state.size.height;
    arguments->scalarOutput[3] = state.has;
    return kIOReturnSuccess;
}

IOReturn
BroadcomV3D71UserClient::givePicture(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    const uint64_t *in = arguments->scalarInput;
    if (client == NULL || in[0] > UINT32_MAX || in[1] >= V3DWindows::kPlaces || in[2] > UINT32_MAX) {
        return kIOReturnBadArgument;
    }
    void *picture = client->_accelerator->copyPicture(static_cast<uint32_t>(in[2]), client->_task), *old = NULL;
    if (picture == NULL) {
        return kIOReturnNotFound;
    }
    const V3DWindows::Size size = {BroadcomV3D71Pictures::width(picture), BroadcomV3D71Pictures::height(picture)};
    const bool good = client->_accelerator->windows().give(static_cast<uint32_t>(in[0]), client->_task, static_cast<uint32_t>(in[1]), size, picture, &old);
    BroadcomV3D71Pictures::release(good ? old : picture);
    return good ? kIOReturnSuccess : kIOReturnBadArgument;
}

IOReturn
BroadcomV3D71UserClient::takePicture(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    const uint64_t *in = arguments->scalarInput;
    if (client == NULL || in[0] > UINT32_MAX || in[1] >= V3DWindows::kPlaces) {
        return kIOReturnBadArgument;
    }
    void *picture = client->_accelerator->windows().copy(static_cast<uint32_t>(in[0]), client->_task, static_cast<uint32_t>(in[1]), BroadcomV3D71Pictures::hold);
    if (picture == NULL) {
        return kIOReturnNotFound;
    }
    uint32_t name = 0;
    const IOReturn result = client->_accelerator->copyPort(picture, client->_task, &name);
    BroadcomV3D71Pictures::release(picture);
    arguments->scalarOutput[0] = name;
    return result;
}

/// For bring-up: what a program's Metal device has to say is otherwise in a log that nobody can read while macOS does not run well.
IOReturn
BroadcomV3D71UserClient::log(OSObject *target, void *, IOExternalMethodArguments *arguments)
{
    BroadcomV3D71UserClient *client = OSDynamicCast(BroadcomV3D71UserClient, target);
    if (client == NULL || !client->_logs) {
        return kIOReturnNotPermitted;
    }
    // More than 4096 bytes would come as a memory descriptor, and without a pointer here.
    if (arguments->structureInput == NULL || arguments->structureInputSize == 0 || arguments->structureInputSize > kBroadcomV3D71LogBytes) {
        return kIOReturnBadArgument;
    }
    char text[kBroadcomV3D71LogBytes + 1];
    const char *from = static_cast<const char *>(arguments->structureInput);
    uint32_t length = 0;
    for (; length < arguments->structureInputSize && from[length] != 0; length++) {
        text[length] = (from[length] >= 0x20 && from[length] < 0x7f) ? from[length] : '?';
    }
    text[length] = 0;
    char name[32] = "";
    proc_selfname(name, sizeof(name));
    PiDetail("%s[%d]: %s", name, proc_selfpid(), text);
    return kIOReturnSuccess;
}
