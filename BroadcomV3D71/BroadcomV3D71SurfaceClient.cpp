// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71SurfaceClient.cpp
//  BroadcomV3D71
//

#include "BroadcomV3D71SurfaceClient.h"
#include "BroadcomV3D71Pictures.h"
#include <IOKit/IOKitKeys.h>
#include <IOKit/IOLib.h>
#include <IOKit/graphics/IOAccelSurfaceConnect.h>
#include <sys/kauth.h>

#define super IOUserClient
OSDefineMetaClassAndStructors(BroadcomV3D71SurfaceClient, IOUserClient)

/// What is asked by kIOAccelSurfaceControl
enum { kHowManyPictures = 17, kPortOfPicture = 20 };
/// The options with which SkyLight looks at a surface whose pictures it takes by kPortOfPicture. All others want addresses, which there are not.
static constexpr uint64_t kToCompose = 6;
static constexpr uid_t kWindowServersUser = 88; // _windowserver

bool
BroadcomV3D71SurfaceClient::initWithTask(task_t owningTask, void *securityID, UInt32 type, OSDictionary *properties)
{
    if (!super::initWithTask(owningTask, securityID, type, properties)) {
        return false;
    }
    _task = owningTask;
    task_reference(_task);
    setProperty(kIOUserClientDefaultLockingKey, kOSBooleanTrue); // one call at a time, and none while it closes
    setProperty(kIOUserClientDefaultLockingSetPropertiesKey, kOSBooleanTrue);
    setProperty(kIOUserClientDefaultLockingSingleThreadExternalMethodKey, kOSBooleanTrue);
    setProperty(kIOUserClientEntitlementsKey, kOSBooleanFalse);
    return true;
}

/// Any program may open a window for itself, and only the program that did may draw into it: whoever else says its number finds nothing. A window of
/// WindowServer's is for the first program that comes, as WindowServer opens it for another.
bool
BroadcomV3D71SurfaceClient::start(IOService *provider)
{
    BroadcomV3D71Accelerator *accelerator = OSDynamicCast(BroadcomV3D71Accelerator, provider);
    if (accelerator == nullptr) {
        return false;
    }
    accelerator->retain();
    _accelerator = accelerator;
    const bool forOthers = kauth_getuid() == kWindowServersUser || kauth_getuid() == 0;
    _window = _accelerator->windows().open(forOthers ? nullptr : _task);
    return _window != nullptr && super::start(provider);
}

void
BroadcomV3D71SurfaceClient::free()
{
    if (_window != nullptr) {
        const V3DWindows::Dropped dropped = _accelerator->windows().close(_window);
        for (void *picture : dropped.pictures) {
            BroadcomV3D71Pictures::release(picture);
        }
        _window = nullptr;
    }
    OSSafeReleaseNULL(_accelerator);
    if (_task != TASK_NULL) {
        task_deallocate(_task);
        _task = TASK_NULL;
    }
    super::free();
}

IOReturn
BroadcomV3D71SurfaceClient::clientClose()
{
    terminate();
    return kIOReturnSuccess;
}

IOReturn
BroadcomV3D71SurfaceClient::externalMethod(uint32_t selector, IOExternalMethodArguments *arguments, IOExternalMethodDispatch *, OSObject *, void *)
{
    if (_window == nullptr || isInactive()) {
        return kIOReturnNotReady;
    }
    switch (selector) {
    case kIOAccelSurfaceSetIDMode:
        if (arguments->scalarInputCount != 2) {
            return kIOReturnBadArgument;
        }
        return _accelerator->windows().name(_window, static_cast<uint32_t>(arguments->scalarInput[0]), static_cast<uint32_t>(arguments->scalarInput[1]))
            ? kIOReturnSuccess : kIOReturnBadArgument;
    case kIOAccelSurfaceSetShape:
        return setShape(arguments);
    case kIOAccelSurfaceReadLockOptions:
        return arguments->scalarInputCount == 1 && arguments->scalarInput[0] == kToCompose ? lockForReading(arguments) : kIOReturnUnsupported;
    case kIOAccelSurfaceReadUnlock:
    case kIOAccelSurfaceReadUnlockOptions:
        return kIOReturnSuccess; // nothing is locked: the pictures have use counts of their own
    case kIOAccelSurfaceControl:
        return control(arguments);
    default:
        return kIOReturnUnsupported;
    }
}

/// The options and the number of a screen, and the region in pixels: how many rectangles, the bounds, the rectangles. The bounds' size counts.
IOReturn
BroadcomV3D71SurfaceClient::setShape(const IOExternalMethodArguments *arguments)
{
    IOAccelDeviceRegion region = {};
    if (arguments->structureInputDescriptor != nullptr) { // a region of more than 4096 bytes
        IOMemoryDescriptor *memory = arguments->structureInputDescriptor;
        if (memory->prepare(kIODirectionOut) != kIOReturnSuccess) {
            return kIOReturnVMError;
        }
        const bool whole = memory->readBytes(0, &region, sizeof(region)) == sizeof(region);
        memory->complete(kIODirectionOut);
        if (!whole) {
            return kIOReturnBadArgument;
        }
    } else if (arguments->structureInput == nullptr || arguments->structureInputSize < sizeof(region)) {
        return kIOReturnBadArgument;
    } else {
        memcpy(&region, arguments->structureInput, sizeof(region));
    }
    if (region.bounds.w < 0 || region.bounds.h < 0) {
        return kIOReturnBadArgument;
    }
    const V3DWindows::Size size = {static_cast<uint32_t>(region.bounds.w), static_cast<uint32_t>(region.bounds.h)};
    return _accelerator->windows().shape(_window, size) ? kIOReturnSuccess : kIOReturnBadArgument;
}

/// Says whether there is a picture and how large it is. In the places of addresses is what SkyLight expects there: first something that is not 0, and as the
/// third the place of the picture to show, for as long as no frame has told it.
IOReturn
BroadcomV3D71SurfaceClient::lockForReading(IOExternalMethodArguments *arguments)
{
    if (arguments->structureOutput == nullptr || arguments->structureOutputSize != sizeof(IOAccelSurfaceInformation)) {
        return kIOReturnBadArgument;
    }
    IOAccelSurfaceInformation *information = static_cast<IOAccelSurfaceInformation *>(arguments->structureOutput);
    bzero(information, sizeof(*information));
    const V3DWindows::State state = _accelerator->windows().state(_window);
    if (state.any != 0) {
        information->address[0] = 1;
        information->address[2] = (state.any & 1u << V3DWindows::kFront) != 0 ? V3DWindows::kFront : V3DWindows::kBack;
    }
    const V3DWindows::Size size = state.any != 0 ? state.shown : state.size;
    information->width = size.width;
    information->height = size.height;
    information->pixelFormat = state.mode & kIOAccelSurfaceModeColorDepthBits;
    return kIOReturnSuccess;
}

IOReturn
BroadcomV3D71SurfaceClient::control(IOExternalMethodArguments *arguments)
{
    if (arguments->scalarInputCount != 2 || arguments->scalarOutputCount != 1) {
        return kIOReturnBadArgument;
    }
    switch (arguments->scalarInput[0]) {
    case kHowManyPictures:
        arguments->scalarOutput[0] = V3DWindows::kPlaces; // WindowServer takes 1 or 2, and nothing else
        return kIOReturnSuccess;
    case kPortOfPicture: {
        const uint64_t place = arguments->scalarInput[1];
        void *picture = place < V3DWindows::kPlaces ? _accelerator->windows().copy(_window, static_cast<uint32_t>(place), BroadcomV3D71Pictures::hold) : nullptr;
        if (picture == nullptr) {
            return kIOReturnNotFound;
        }
        uint32_t name = 0;
        const IOReturn result = _accelerator->copyPort(picture, _task, &name);
        BroadcomV3D71Pictures::release(picture);
        arguments->scalarOutput[0] = name;
        return result;
    }
    default:
        return kIOReturnUnsupported;
    }
}
