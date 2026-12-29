// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Pictures.cpp
//  BroadcomV3D71
//

#include "BroadcomV3D71Pictures.h"

// Apple's classes, only as far as the names of these functions go: none of them is virtual, and nothing is known here of what is in an object, but
// that each is an OSObject.
class IOSurface {
public:
    void clientRetain();
    void clientRelease();
    uint32_t getWidth() const;
    uint32_t getHeight() const;
};
class IOSurfaceRoot {
public:
    IOSurface *lookupSurface(unsigned int number, task_t task); // with a reference
    IOReturn copyPortNameForSurfaceInTask(task_t task, IOSurface *surface, unsigned int *name);
};

IOSurfaceRoot *
BroadcomV3D71Pictures::copyRoot()
{
    OSDictionary *matching = IOService::serviceMatching("IOSurfaceRoot");
    if (matching == nullptr) {
        return nullptr;
    }
    IOService *service = IOService::copyMatchingService(matching);
    matching->release();
    return reinterpret_cast<IOSurfaceRoot *>(service);
}

void
BroadcomV3D71Pictures::releaseRoot(IOSurfaceRoot *root)
{
    if (root != nullptr) {
        reinterpret_cast<OSObject *>(root)->release();
    }
}

void *
BroadcomV3D71Pictures::copy(IOSurfaceRoot *root, uint32_t number, task_t program)
{
    IOSurface *surface = root->lookupSurface(number, program);
    if (surface != nullptr) {
        surface->clientRetain(); // its memory goes with the last client: the program's is one, this is another
    }
    return surface;
}

uint32_t
BroadcomV3D71Pictures::width(const void *picture)
{
    return static_cast<const IOSurface *>(picture)->getWidth();
}

uint32_t
BroadcomV3D71Pictures::height(const void *picture)
{
    return static_cast<const IOSurface *>(picture)->getHeight();
}

void
BroadcomV3D71Pictures::hold(void *picture)
{
    static_cast<OSObject *>(picture)->retain();
    static_cast<IOSurface *>(picture)->clientRetain();
}

void
BroadcomV3D71Pictures::release(void *picture)
{
    if (picture != nullptr) {
        static_cast<IOSurface *>(picture)->clientRelease();
        static_cast<OSObject *>(picture)->release();
    }
}

IOReturn
BroadcomV3D71Pictures::copyPort(IOSurfaceRoot *root, void *picture, task_t program, uint32_t *name)
{
    unsigned int port = 0;
    const IOReturn result = root->copyPortNameForSurfaceInTask(program, static_cast<IOSurface *>(picture), &port);
    *name = port;
    return result == kIOReturnSuccess && port == 0 ? kIOReturnNoResources : result;
}
