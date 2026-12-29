// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71SurfaceClient.h
//  BroadcomV3D71
//
//  The other end of a window that a program draws into with OpenGL: SkyLight opens one for each such window (IOAccelCreateSurface, client type 0x20),
//  says its number and size, and asks for the pictures that OpenGL's renderer has brought. Since macOS 26 it does
//  so in the program itself, whose user may be anybody; on the older way in WindowServer. The methods are those of Apple's header
//  IOAccelSurfaceConnect.h, of which SkyLight needs these; the rest is refused.
//

#pragma once

#include <IOKit/IOUserClient.h>
#include "BroadcomV3D71Accelerator.h"

class BroadcomV3D71SurfaceClient : public IOUserClient {
    OSDeclareDefaultStructors(BroadcomV3D71SurfaceClient)

public:
    static constexpr UInt32 kType = 0x20; // kIOAccelSurface2ClientType

    bool initWithTask(task_t owningTask, void *securityID, UInt32 type, OSDictionary *properties) override;
    bool start(IOService *provider) override;
    void free() override;
    IOReturn clientClose() override;
    IOWorkLoop *getWorkLoop() const override { return nullptr; } // as for BroadcomV3D71UserClient
    IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *arguments, IOExternalMethodDispatch *dispatch, OSObject *target,
                            void *reference) override;

private:
    IOReturn setShape(const IOExternalMethodArguments *arguments);
    IOReturn lockForReading(IOExternalMethodArguments *arguments);
    IOReturn control(IOExternalMethodArguments *arguments);

    BroadcomV3D71Accelerator *_accelerator; // held on to
    V3DWindows::Window *_window;
    task_t _task;
};
