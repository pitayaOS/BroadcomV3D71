// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71UserClient.h
//  BroadcomV3D71
//
//  A process's connection to the GPU: the Metal plug-in opens one for each Metal device. BroadcomV3D71Interface.h has the methods.
//
//  Its calls run side by side, one for each thread of the program that makes one, and closing the connection does not wait for them
//  either. IOKit calls stop() when the last one is over, but a call that found the connection just before it was closed can still
//  come after that: `_mappings` is closed then.
//

#pragma once

#include <IOKit/IOUserClient.h>
#include "BroadcomV3D71Accelerator.h"
#include "BroadcomV3D71Interface.h"
#include "V3DHandles.h"

/// Activity Monitor goes through what is open on the GPU, and of a connection whose class has this name it reads the property AppUsage for
/// the program's GPU time. It asks by name (IOObjectConformsTo), so nothing but a class called this will do. Apple's own class of the name
/// is in IOGPUFamily, a kext for Apple's and AMD's GPUs, which must not be in the same kernel: the second of two such classes does not load.
class IOGPUDeviceUserClient : public IOUserClient {
    OSDeclareAbstractStructors(IOGPUDeviceUserClient)
};

/// The rules of some of macOS's services in a sandbox let them open this class and no other of a GPU's, so without it they should have
/// no GPU (by the rules; it is not known to happen). The desktop, apps and Safari draw without it too. What holds for a class holds for the
/// classes made from it too. As with the one above, Apple's own must not be in the same kernel: it needs IOGPUFamily.
class AGXDeviceUserClient : public IOGPUDeviceUserClient {
    OSDeclareAbstractStructors(AGXDeviceUserClient)
};

class BroadcomV3D71UserClient : public AGXDeviceUserClient {
    OSDeclareDefaultStructors(BroadcomV3D71UserClient)

public:
    bool initWithTask(task_t owningTask, void *securityID, UInt32 type, OSDictionary *properties) override;
    bool start(IOService *provider) override;
    void stop(IOService *provider) override;
    void free() override;
    IOReturn clientClose() override;
    /// None. IOKit would else take the accelerator's gate for stop(), and with it stop the GPU while a program's memory is taken apart.
    IOWorkLoop *getWorkLoop() const override { return nullptr; }
    IOReturn clientMemoryForType(UInt32 type, IOOptionBits *options, IOMemoryDescriptor **memory) override;
    IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *arguments, IOExternalMethodDispatch *dispatch, OSObject *target,
                            void *reference) override;
    // Somebody asks the registry: AppUsage is brought up to date first.
    bool serializeProperties(OSSerialize *serialize) const override;
    using IOUserClient::copyProperty;
    OSObject *copyProperty(const OSSymbol *key) const override;
    OSObject *copyProperty(const char *key) const override; // a program that asks for one property: this one does not come by the other

private:
    /// AppUsage: an array with one dictionary, as those of Apple's GPUs have it, for this connection alone. Who reads it adds them up.
    void publishUsage();
    /// Whether the program that opens this may have the GPU: see V3DOpens.
    static bool mayOpen();

    static IOReturn getInfo(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn log(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn createBuffer(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn wrapMemory(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn freeBuffer(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn draw(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn sync(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn compute(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn move(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn attachWindow(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn givePicture(OSObject *target, void *reference, IOExternalMethodArguments *arguments);
    static IOReturn takePicture(OSObject *target, void *reference, IOExternalMethodArguments *arguments);

    /// Holds memory of the program in place for the GPU, `bytes` from `first` on, whole pages. `result` says why if this returns nullptr.
    BroadcomV3D71Mapping *hold(uint64_t first, uint64_t bytes, BroadcomV3D71Mapping::Kind kind, bool *writable, IOReturn *result);
    IOReturn takeOwn(uint64_t first, uint64_t bytes, IOExternalMethodArguments *arguments);
    /// Maps the memory for the GPU and gives it a handle.
    IOReturn adopt(BroadcomV3D71Mapping *mapping, bool writable, uint32_t *handle);
    void discardAll();

    BroadcomV3D71Accelerator *_accelerator; // held on to
    static constexpr uid_t kWindowServersUser = 88; // _windowserver
    /// From the budget for programs' memory, if need be after a turn that lets go of what was given back
    bool take(V3DBudget::Kind kind, uint64_t bytes);
    V3DBudget::Share *_share = nullptr; // what the program has of the memory for all, or for WindowServer
    task_t _task = TASK_NULL; // only to tell which connections are of one program
    V3DSpace *_space;                  // the addresses of this connection's memory: its jobs see that and nothing else
    V3DHandles<BroadcomV3D71Mapping> _mappings; // the memory that the program has made and wrapped. Closed with the connection: nothing is made or run any more
    bool _logs; // boot argument v3dlog=1: the plug-in may write to the kernel's log, which the serial console shows
};
