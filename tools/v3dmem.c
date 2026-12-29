// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  v3dmem.c
//
//  Tries what the kext does for programs, in macOS on the Pi or in QEMU: buffers made, mapped, written and read, a piece of this
//  program's own memory wrapped, everything freed, what the kext must refuse, and a drawing that must fail. It leaves buffers behind on purpose: the
//  kext has to take them back when the program ends. Copies of this program do that, and the kext must have as much memory out as before.
//
//  v3dmem --one-page: one page of memory at 65,536 addresses, handed over in one call, which must be refused (V3DWirings.h). ONLY for a kext that has
//  that: with one that has not the kernel panics.
//

#include <spawn.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/memory_entry.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "BroadcomV3D71Interface.h"

static io_connect_t connection;
static int failures;

#define CHECK(condition)                                                    \
    do {                                                                    \
        if (!(condition)) {                                                 \
            printf("v3dmem: FAILED at line %d: %s\n", __LINE__, #condition); \
            failures++;                                                     \
        }                                                                   \
    } while (0)

struct Buffer {
    kern_return_t result;
    uint64_t handle, address, bytes;
};

static struct Buffer call(uint32_t selector, uint64_t a, uint64_t b, uint32_t inputs)
{
    const uint64_t in[2] = {a, b};
    uint64_t out[3] = {0, 0, 0};
    uint32_t outputs = 3;
    const kern_return_t result = IOConnectCallScalarMethod(connection, selector, in, inputs, out, &outputs);
    return (struct Buffer){result, out[0], out[1], out[2]};
}

static kern_return_t release(uint64_t handle)
{
    return IOConnectCallScalarMethod(connection, kBroadcomV3D71FreeBuffer, &handle, 1, NULL, NULL);
}

static int steps;

/// With --steps: says what comes next, and gives the line time to leave the machine, should the machine not outlive the step.
static void step(const char *what)
{
    if (steps) {
        printf("v3dmem: next: %s\n", what);
        fflush(stdout);
        usleep(300000);
    }
}

/// The kext renews its numbers once a second at most, and only for who asks for all properties.
static int64_t number(io_service_t service, CFStringRef key)
{
    CFMutableDictionaryRef properties = NULL;
    int64_t value = -1;
    usleep(1100000);
    if (IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS) {
        CFDictionaryRef numbers = CFDictionaryGetValue(properties, CFSTR("PerformanceStatistics"));
        CFNumberRef found = numbers != NULL ? CFDictionaryGetValue(numbers, key) : NULL;
        if (found != NULL) {
            CFNumberGetValue(found, kCFNumberSInt64Type, &value);
        }
        CFRelease(properties);
    }
    return value;
}

/// This program's GPU time and when its last job came, in nanoseconds, as Activity Monitor reads them: from those things that are open on the
/// GPU, whose class has the name that it looks for, and that this program opened. NO: there is none.
static int usage(io_service_t service, int64_t *time, int64_t *last)
{
    io_iterator_t children = IO_OBJECT_NULL;
    int found = 0;
    *time = *last = 0;
    if (IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) != KERN_SUCCESS) {
        return 0;
    }
    for (io_object_t child; (child = IOIteratorNext(children)) != IO_OBJECT_NULL; IOObjectRelease(child)) {
        char text[128] = "";
        int pid = 0;
        CFTypeRef creator = IORegistryEntryCreateCFProperty(child, CFSTR("IOUserClientCreator"), kCFAllocatorDefault, 0);
        if (creator != NULL && CFGetTypeID(creator) == CFStringGetTypeID()) {
            CFStringGetCString(creator, text, sizeof(text), kCFStringEncodingUTF8);
        }
        CFTypeRef list = IORegistryEntryCreateCFProperty(child, CFSTR("AppUsage"), kCFAllocatorDefault, 0);
        if (IOObjectConformsTo(child, "IOGPUDeviceUserClient") && sscanf(text, "pid %d,", &pid) == 1 && pid == getpid() && list != NULL
            && CFGetTypeID(list) == CFArrayGetTypeID()) {
            for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
                int64_t spent = 0, when = 0;
                CFDictionaryRef entry = CFArrayGetValueAtIndex(list, i);
                CFNumberRef number = CFDictionaryGetValue(entry, CFSTR("accumulatedGPUTime"));
                CFStringRef api = CFDictionaryGetValue(entry, CFSTR("API"));
                found |= api != NULL && CFEqual(api, CFSTR("Metal")) && number != NULL && CFNumberGetValue(number, kCFNumberSInt64Type, &spent);
                number = CFDictionaryGetValue(entry, CFSTR("lastSubmittedTime"));
                found &= number != NULL && CFNumberGetValue(number, kCFNumberSInt64Type, &when);
                *time += spent;
                *last = when > *last ? when : *last;
            }
        }
        if (creator != NULL) {
            CFRelease(creator);
        }
        if (list != NULL) {
            CFRelease(list);
        }
    }
    IOObjectRelease(children);
    return found;
}

enum { kLeft = 64 << 20, kCopies = 4 };

/// A copy of this program: 64 MB, and the end without giving them back
static int leave(void)
{
    if (call(kBroadcomV3D71CreateBuffer, kLeft, 0, 1).result != KERN_SUCCESS) {
        _exit(1);
    }
    kill(getpid(), SIGKILL);
    return 1;
}

/// Another copy: all the memory that the kext gives it, and then it stands still until it is ended
static int takeAll(void)
{
    uint64_t bytes = 0;
    for (uint64_t piece = 256 << 20; piece >= 1 << 20; piece /= 2) {
        while (call(kBroadcomV3D71CreateBuffer, piece, 0, 1).result == KERN_SUCCESS) {
            bytes += piece;
        }
    }
    printf("v3dmem: one program gets %llu MB\n", bytes >> 20);
    fflush(stdout);
    raise(SIGSTOP);
    return 0;
}

/// Memory of a cache mode, MAP_MEM_WCOMB for one, that is mapped here. 0: there is none
static mach_vm_address_t makeOf(uint64_t bytes, int mode)
{
    memory_object_size_t size = bytes;
    mach_port_t entry = MACH_PORT_NULL;
    mach_vm_address_t at = 0;
    if (mach_make_memory_entry_64(mach_task_self(), &size, 0, MAP_MEM_NAMED_CREATE | MAP_MEM_LEDGER_TAGGED | mode << 24 | VM_PROT_DEFAULT, &entry, MACH_PORT_NULL) != KERN_SUCCESS) {
        return 0;
    }
    if (mach_vm_map(mach_task_self(), &at, bytes, 0, VM_FLAGS_ANYWHERE, entry, 0, FALSE, VM_PROT_DEFAULT, VM_PROT_DEFAULT, VM_INHERIT_NONE) != KERN_SUCCESS) {
        at = 0;
    }
    mach_port_deallocate(mach_task_self(), entry);
    return at;
}

/// As the plug-in makes it for a buffer: not cached by the CPU
static mach_vm_address_t makeOwn(uint64_t bytes)
{
    return makeOf(bytes, MAP_MEM_WCOMB);
}

/// Makes and frees such buffers, and takes the memory away while the kext is about to have it, or has it
static void *makeAndFree(void *of)
{
    const unsigned which = (unsigned)(uintptr_t)of;
    static _Atomic mach_vm_address_t shared[4]; // (its lowest bits, which no address has: how many pages it is)
    for (unsigned i = 0; i < 2000; i++) {
        const uint64_t bytes = (1 + i % 7) * vm_page_size;
        const mach_vm_address_t at = makeOwn(bytes);
        const mach_vm_address_t old = atomic_exchange(&shared[(i + which) % 4], at != 0 ? at | bytes / vm_page_size : 0); // the other thread frees this one's, whatever it does with it
        const struct Buffer b = at != 0 ? call(kBroadcomV3D71CreateBuffer, bytes, at, 2) : (struct Buffer){0};
        if (b.handle != 0 && release(b.handle) != KERN_SUCCESS) {
            return (void *)1;
        }
        if (old != 0) {
            mach_vm_deallocate(mach_task_self(), old & ~7ull, (old & 7) * vm_page_size);
        }
    }
    return NULL;
}

/// `count` addresses one after the other with the same page of memory at each. 0: there is none
static mach_vm_address_t onePage(uint64_t count)
{
    memory_object_size_t size = vm_page_size;
    mach_port_t entry = MACH_PORT_NULL;
    mach_vm_address_t first = 0;
    if (mach_vm_allocate(mach_task_self(), &first, count * vm_page_size, VM_FLAGS_ANYWHERE) != KERN_SUCCESS
        || mach_make_memory_entry_64(mach_task_self(), &size, 0, MAP_MEM_NAMED_CREATE | VM_PROT_DEFAULT, &entry, MACH_PORT_NULL) != KERN_SUCCESS) {
        return 0;
    }
    for (uint64_t i = 0; i < count; i++) {
        mach_vm_address_t at = first + i * vm_page_size;
        if (mach_vm_map(mach_task_self(), &at, vm_page_size, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, entry, 0, FALSE, VM_PROT_DEFAULT, VM_PROT_DEFAULT,
                        VM_INHERIT_NONE) != KERN_SUCCESS) {
            return 0;
        }
    }
    mach_port_deallocate(mach_task_self(), entry);
    return first;
}

/// How the kext holds a program's pages: more than 128 MiB in several pieces, and one page 4096 times at most, as the kernel panics at 65,536
static void heldPages(const struct BroadcomV3D71Info *info)
{
    enum { kMost = 4096 };
    const uint64_t page = vm_page_size, piece = 128 << 20;
    uint64_t memory = 0;
    size_t size = sizeof(memory);
    CHECK(sysctlbyname("hw.memsize", &memory, &size, NULL, 0) == 0);
    for (int own = 0; own < ((info->works & kBroadcomV3D71TakesOwnMemory) != 0 ? 2 : 1); own++) {
        const uint64_t sizes[] = {piece, piece + page, kBroadcomV3D71BufferLimit};
        for (int i = 0; i < (memory >= 4ull << 30 ? 3 : 2); i++) { // (of less than that one program does not get 1 GiB)
            const uint64_t bytes = sizes[i];
            void *plain = own ? NULL : mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
            const mach_vm_address_t at = own ? makeOwn(bytes) : plain != MAP_FAILED ? (mach_vm_address_t)plain : 0;
            CHECK(at != 0);
            if (at == 0) {
                continue;
            }
            volatile uint32_t *first = (volatile uint32_t *)at, *last = (volatile uint32_t *)(at + bytes - 4), *seam = (volatile uint32_t *)(at + piece - 4);
            *first = 0x11111111;
            *seam = 0x33333333;
            *last = 0x22222222;
            const struct Buffer b = own ? call(kBroadcomV3D71CreateBuffer, bytes, at, 2) : call(kBroadcomV3D71WrapMemory, at, bytes, 2);
            CHECK(b.result == KERN_SUCCESS && b.handle != 0 && b.bytes == bytes);
            const uint64_t sync[2] = {b.handle, kBroadcomV3D71SyncFlush};
            CHECK(IOConnectCallScalarMethod(connection, kBroadcomV3D71Sync, sync, 2, NULL, NULL) == KERN_SUCCESS);
            CHECK(release(b.handle) == KERN_SUCCESS && *first == 0x11111111 && *last == 0x22222222 && (i == 0 || *seam == 0x33333333));
            CHECK(mach_vm_deallocate(mach_task_self(), at, bytes) == KERN_SUCCESS);
        }
    }
    // the same page in many calls, and in one
    static uint64_t handles[kMost + 200];
    const mach_vm_address_t at = onePage(kMost + 1);
    CHECK(at != 0);
    int got = 0;
    for (int i = 0; i < kMost + 200; i++) {
        handles[i] = call(kBroadcomV3D71WrapMemory, at, page, 2).handle;
        got += handles[i] != 0;
    }
    CHECK(got == kMost);
    for (int i = 0; i < kMost + 200; i++) {
        CHECK(handles[i] == 0 || release(handles[i]) == KERN_SUCCESS);
    }
    CHECK(call(kBroadcomV3D71WrapMemory, at, (kMost + 1) * page, 2).result != KERN_SUCCESS);
    // (what was given back is let go of after the job that runs)
    struct Buffer whole = call(kBroadcomV3D71WrapMemory, at, kMost * page, 2);
    for (int i = 0; i < 100 && whole.result != KERN_SUCCESS; i++) {
        usleep(10000);
        whole = call(kBroadcomV3D71WrapMemory, at, kMost * page, 2);
    }
    CHECK(whole.result == KERN_SUCCESS && release(whole.handle) == KERN_SUCCESS);
    CHECK(mach_vm_deallocate(mach_task_self(), at, (kMost + 1) * page) == KERN_SUCCESS);
}

/// Asks for a copy by the GPU's unit; gives what became of it
static uint32_t moveIt(struct BroadcomV3D71Move move)
{
    struct BroadcomV3D71DrawResult result = {0};
    size_t size = sizeof(result);
    CHECK(IOConnectCallStructMethod(connection, kBroadcomV3D71Move, &move, sizeof(move), &result, &size) == KERN_SUCCESS && size == sizeof(result));
    CHECK((result.failed == kBroadcomV3D71DrawDone) == (result.result == 0));
    return result.failed == kBroadcomV3D71DrawDone ? 0 : result.result;
}

static int comparePixels(const void *a, const void *b)
{
    const uint32_t x = *(const uint32_t *)a, y = *(const uint32_t *)b;
    return x < y ? -1 : x > y;
}

/// Copies of pictures by the GPU's own unit (kBroadcomV3D71Move): what is wrong is refused and nothing is written; a right one has each pixel once in its place's memory, and
/// nothing beside it. (Where each pixel has to be, tools/moves.m looks at.) Without kBroadcomV3D71Moves all of them are refused.
static void copies(const struct BroadcomV3D71Info *info)
{
    enum { W = 512, H = 256, kTimes = 20 };
    const int offers = (info->works & kBroadcomV3D71Moves) != 0;
    const uint64_t page = vm_page_size, bytes = W * H * 4;
    const mach_vm_address_t from = makeOwn(bytes), to = makeOwn(bytes + 2 * page);
    const struct Buffer a = call(kBroadcomV3D71CreateBuffer, bytes, from, 2), b = call(kBroadcomV3D71CreateBuffer, bytes + 2 * page, to, 2);
    uint8_t *looked = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    CHECK(from != 0 && to != 0 && a.handle != 0 && b.handle != 0 && looked != MAP_FAILED);
    if (from == 0 || to == 0 || a.handle == 0 || b.handle == 0 || looked == MAP_FAILED) {
        return;
    }
    memset(looked, 0x44, bytes);
    CHECK(mprotect(looked, bytes, PROT_READ) == 0);
    const struct Buffer only = call(kBroadcomV3D71WrapMemory, (uint64_t)looked, bytes, 2);
    CHECK(only.result == KERN_SUCCESS);
    uint32_t *source = (uint32_t *)from, *target = (uint32_t *)to;
    const uint32_t words = (uint32_t)((bytes + 2 * page) / 4), first = (uint32_t)(page / 4);
    for (uint32_t i = 0; i < W * H; i++) {
        source[i] = i + 1;
    }
    for (uint32_t i = 0; i < words; i++) {
        target[i] = 0xeeeeeeee;
    }
    const struct BroadcomV3D71Move right = {.from = (uint32_t)a.address, .to = (uint32_t)(b.address + page), .width = W, .height = H, .rowBytes = W * 4, .paddedHeight = H,
                                            .pixelBytes = 4, .layout = kBroadcomV3D71MoveUIF};
    struct { const char *what; struct BroadcomV3D71Move move; } wrong[16];
    int n = 0;
#define WRONG(text, change) do { struct BroadcomV3D71Move m = right; change; wrong[n].what = text; wrong[n++].move = m; } while (0)
    WRONG("from nowhere", m.from = 0xf0000000);
    WRONG("to nowhere", m.to = 0xf0000000);
    WRONG("from 0", m.from = 0);
    WRONG("off the end of all addresses", m.from = 0xfffff000);
    WRONG("to the end of all addresses", m.to = 0xfffff000);
    WRONG("into memory that the program may only read", m.to = (uint32_t)only.address);
    WRONG("into itself", m.to = m.from);
    WRONG("into its own last rows", m.from = m.to + (uint32_t)(bytes - 4 * W * 4));
    WRONG("to no page's begin", m.to += 256);
    WRONG("three bytes a pixel", m.pixelBytes = 3);
    WRONG("rows shorter than the picture", m.rowBytes = W * 4 - 4);
    WRONG("another order", m.layout = 5);
    WRONG("something in what is kept free", m.reserved = 1);
    WRONG("too large", m.width = 16384; m.rowBytes = 16384 * 4);
    WRONG("fewer rows than the picture has", m.paddedHeight = H - 8);
    WRONG("turned, and the last lot of blocks not whole", m.layout = kBroadcomV3D71MoveUIFTurned; m.paddedHeight = H + 8);
#undef WRONG
    int untouched = 1;
    for (int i = 0; i < n; i++) {
        const uint32_t got = moveIt(wrong[i].move);
        const int good = offers ? got == (uint32_t)kIOReturnBadArgument : got == (uint32_t)kIOReturnOffline || got == (uint32_t)kIOReturnUnsupported;
        if (!good) {
            printf("v3dmem: a copy %s: 0x%x\n", wrong[i].what, got);
        }
        CHECK(good);
    }
    for (uint32_t i = 0; i < words; i++) {
        untouched &= target[i] == 0xeeeeeeee;
    }
    CHECK(untouched && looked[0] == 0x44 && looked[bytes - 1] == 0x44);
    uint8_t part[8] = {0};
    struct BroadcomV3D71DrawResult result;
    size_t size = sizeof(result);
    CHECK(IOConnectCallStructMethod(connection, kBroadcomV3D71Move, part, sizeof(part), &result, &size) != KERN_SUCCESS); // not a copy's size
    if (!offers) {
        const uint32_t got = moveIt(right);
        CHECK(got == (uint32_t)kIOReturnOffline || got == (uint32_t)kIOReturnUnsupported);
        printf("v3dmem: the kext does not offer the GPU's copy unit: %d copies refused\n", n + 1);
    } else {
        int whole = 1;
        uint32_t *sorted = malloc(bytes);
        for (int i = 0; i < kTimes; i++) {
            for (uint32_t k = 0; k < W * H; k++) {
                source[k] = k + 1 + (uint32_t)i * 1000003u;
            }
            struct BroadcomV3D71Move move = right;
            move.layout = i % 2 != 0 ? kBroadcomV3D71MoveUIFTurned : kBroadcomV3D71MoveUIF;
            CHECK(moveIt(move) == 0);
            memcpy(sorted, target + first, bytes);
            qsort(sorted, W * H, 4, comparePixels);
            for (uint32_t k = 0; k < W * H; k++) {
                whole &= sorted[k] == source[k];
            }
            for (uint32_t k = 0; k < first; k++) {
                whole &= target[k] == 0xeeeeeeee && target[first + W * H + k] == 0xeeeeeeee;
            }
        }
        free(sorted);
        CHECK(whole);
        printf("v3dmem: the GPU's copy unit: %d wrong copies refused, %d right ones %s\n", n, kTimes, whole ? "whole" : "NOT WHOLE");
    }
    CHECK(release(only.handle) == KERN_SUCCESS && release(a.handle) == KERN_SUCCESS && release(b.handle) == KERN_SUCCESS);
    if (offers) { // memory that was given back: once a job has run after it, the GPU has forgotten it
        uint32_t got = moveIt(right);
        for (int i = 0; i < 100 && got == 0; i++) { // (until then the kext still holds it, and it is nobody else's)
            usleep(10000);
            got = moveIt(right);
        }
        CHECK(got == (uint32_t)kIOReturnBadArgument);
    }
    munmap(looked, bytes);
    CHECK(mach_vm_deallocate(mach_task_self(), from, bytes) == KERN_SUCCESS && mach_vm_deallocate(mach_task_self(), to, bytes + 2 * page) == KERN_SUCCESS);
}

/// Buffers whose memory this program has made: kBroadcomV3D71CreateBuffer with two numbers
static void ownMemory(const struct BroadcomV3D71Info *info)
{
    const uint64_t page = vm_page_size, bytes = 5 * page;
    const mach_vm_address_t at = makeOwn(bytes);
    CHECK(at != 0);
    if ((info->works & kBroadcomV3D71TakesOwnMemory) == 0) {
        CHECK(call(kBroadcomV3D71CreateBuffer, bytes, at, 2).result != KERN_SUCCESS);
        printf("v3dmem: the kext does not take a buffer's memory from its program\n");
        return;
    }
    // what the CPU caches here is no memory for the GPU, which does not see the caches
    const mach_vm_address_t cached = makeOf(bytes, MAP_MEM_COPYBACK);
    CHECK(cached != 0 && call(kBroadcomV3D71CreateBuffer, bytes, cached, 2).result == kIOReturnUnsupported);
    CHECK(mach_vm_deallocate(mach_task_self(), cached, bytes) == KERN_SUCCESS);
    const struct Buffer b = call(kBroadcomV3D71CreateBuffer, bytes, at, 2);
    CHECK(b.result == KERN_SUCCESS && b.handle != 0 && b.address % page == 0 && b.bytes == bytes);
    volatile uint32_t *words = (volatile uint32_t *)at;
    int zero = 1, same = 1;
    for (uint64_t i = 0; i < bytes / 4; i++) {
        zero &= words[i] == 0;
        words[i] = (uint32_t)(i * 2654435761u);
    }
    for (uint64_t i = 0; i < bytes / 4; i++) {
        same &= words[i] == (uint32_t)(i * 2654435761u);
    }
    CHECK(zero && same);
    // it is mapped already, and the kernel reads nothing of it
    mach_vm_address_t none = 0;
    mach_vm_size_t mapped = 0;
    CHECK(IOConnectMapMemory64(connection, (uint32_t)b.handle, mach_task_self(), &none, &mapped, kIOMapAnywhere) != KERN_SUCCESS);
    const struct BroadcomV3D71Draw draw = {.renderStart = (uint32_t)b.address, .renderEnd = (uint32_t)b.address + 64, .handle = (uint32_t)b.handle};
    struct BroadcomV3D71DrawResult result;
    size_t size = sizeof(result);
    CHECK(IOConnectCallStructMethod(connection, kBroadcomV3D71Draw, &draw, sizeof(draw), &result, &size) != KERN_SUCCESS);
    const uint64_t sync[2] = {b.handle, kBroadcomV3D71SyncFlush};
    CHECK(IOConnectCallScalarMethod(connection, kBroadcomV3D71Sync, sync, 2, NULL, NULL) == KERN_SUCCESS && words[7] == 7 * 2654435761u);
    // what must be refused
    CHECK(call(kBroadcomV3D71CreateBuffer, page, at + 4, 2).result != KERN_SUCCESS && call(kBroadcomV3D71CreateBuffer, 0, at, 2).result != KERN_SUCCESS);
    CHECK(call(kBroadcomV3D71CreateBuffer, page, 0, 2).result != KERN_SUCCESS);
    CHECK(call(kBroadcomV3D71CreateBuffer, page, ~0ull & ~(page - 1), 2).result != KERN_SUCCESS); // off the end
    CHECK(call(kBroadcomV3D71CreateBuffer, (uint64_t)kBroadcomV3D71BufferLimit + 1, at, 2).result != KERN_SUCCESS);
    CHECK(mach_vm_protect(mach_task_self(), at, page, FALSE, VM_PROT_READ) == KERN_SUCCESS);
    CHECK(call(kBroadcomV3D71CreateBuffer, page, at, 2).result != KERN_SUCCESS); // the GPU would write there
    const uint64_t three[3] = {page, at + page, 0};
    uint64_t out[3];
    uint32_t outputs = 3;
    CHECK(IOConnectCallScalarMethod(connection, kBroadcomV3D71CreateBuffer, three, 3, out, &outputs) != KERN_SUCCESS);
    outputs = 3;
    CHECK(IOConnectCallScalarMethod(connection, kBroadcomV3D71CreateBuffer, NULL, 0, out, &outputs) != KERN_SUCCESS);
    CHECK(release(b.handle) == KERN_SUCCESS && release(b.handle) != KERN_SUCCESS && words[7] == 7 * 2654435761u);
    CHECK(mach_vm_deallocate(mach_task_self(), at, bytes) == KERN_SUCCESS);

    pthread_t threads[2];
    for (uintptr_t i = 0; i < 2; i++) {
        CHECK(pthread_create(&threads[i], NULL, makeAndFree, (void *)i) == 0);
    }
    for (int i = 0; i < 2; i++) {
        void *failed = NULL;
        CHECK(pthread_join(threads[i], &failed) == 0 && failed == NULL);
    }
}

int main(int argc, const char *argv[])
{
    steps = argc > 1 && strcmp(argv[1], "--steps") == 0;
    step("open the kext");
    const io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("BroadcomV3D71Accelerator"));
    if (service == IO_OBJECT_NULL || IOServiceOpen(service, mach_task_self(), 0, &connection) != KERN_SUCCESS) {
        printf("v3dmem: FAILED: no kext to open, or its GPU failed the self-test (v3dpretend=1 offers it all the same)\n");
        return 1;
    }
    if (argc > 1 && strcmp(argv[1], "--leave") == 0) {
        return leave();
    }
    if (argc > 1 && strcmp(argv[1], "--take-all") == 0) {
        return takeAll();
    }
    if (argc > 1 && strcmp(argv[1], "--one-page") == 0) {
        const uint64_t count = kBroadcomV3D71BufferLimit / vm_page_size;
        const mach_vm_address_t at = onePage(count);
        CHECK(at != 0 && call(kBroadcomV3D71WrapMemory, at, count * vm_page_size, 2).result != KERN_SUCCESS);
        CHECK(at != 0 && call(kBroadcomV3D71CreateBuffer, count * vm_page_size, at, 2).result != KERN_SUCCESS);
        printf("v3dmem: one page at %llu addresses: %s\n", count, failures == 0 ? "refused, passed" : "FAILED");
        return failures != 0;
    }
    step("ask what the GPU is");
    struct BroadcomV3D71Info info;
    size_t size = sizeof(info);
    CHECK(IOConnectCallStructMethod(connection, kBroadcomV3D71GetInfo, NULL, 0, &info, &size) == KERN_SUCCESS);
    CHECK(info.interfaceVersion == kBroadcomV3D71InterfaceVersion);
    const uint64_t page = vm_page_size;

    // a buffer of the kext's: rounded up, zeroed, the same memory at the handle's mapping, written and read
    step("make a buffer");
    const struct Buffer a = call(kBroadcomV3D71CreateBuffer, 100000, 0, 1);
    CHECK(a.result == KERN_SUCCESS && a.handle != 0 && a.address >= 0x02000000 && a.address % page == 0 && a.bytes == (100000 + page - 1) / page * page);
    step("map it");
    mach_vm_address_t at = 0;
    mach_vm_size_t mapped = 0;
    CHECK(IOConnectMapMemory64(connection, (uint32_t)a.handle, mach_task_self(), &at, &mapped, kIOMapAnywhere) == KERN_SUCCESS);
    CHECK(mapped == a.bytes);
    step("write and read it");
    uint32_t *words = (uint32_t *)at;
    int zero = 1, same = 1;
    for (uint64_t i = 0; at != 0 && i < mapped / 4; i++) {
        zero &= words[i] == 0;
        words[i] = (uint32_t)(i * 2654435761u);
    }
    for (uint64_t i = 0; at != 0 && i < mapped / 4; i++) {
        same &= words[i] == (uint32_t)(i * 2654435761u);
    }
    CHECK(zero && same);

    // a second one does not share its addresses
    step("make a second buffer");
    const struct Buffer b = call(kBroadcomV3D71CreateBuffer, 1, 0, 1);
    CHECK(b.result == KERN_SUCCESS && b.bytes == page && b.handle != a.handle && (b.address >= a.address + a.bytes || b.address + b.bytes <= a.address));

    // this program's own memory, from the middle of a page to the middle of another
    step("wrap this program's memory");
    char *own = malloc(8 * page);
    memset(own, 0x5a, 8 * page);
    const uint64_t start = (uint64_t)own + page + 100;
    const struct Buffer w = call(kBroadcomV3D71WrapMemory, start, 3 * page, 2);
    CHECK(w.result == KERN_SUCCESS && w.handle != 0 && w.address % page == start % page && w.bytes == 4 * page - start % page);
    mach_vm_address_t none = 0;
    CHECK(IOConnectMapMemory64(connection, (uint32_t)w.handle, mach_task_self(), &none, &mapped, kIOMapAnywhere) != KERN_SUCCESS); // ours already

    // memory that this program may only read, as WindowServer has a window's surface: taken, for the GPU to read
    step("wrap memory that may only be read");
    char *looked = mmap(NULL, 2 * page, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    CHECK(looked != MAP_FAILED);
    looked[10] = 0x33;
    CHECK(mprotect(looked, 2 * page, PROT_READ) == 0);
    const struct Buffer r = call(kBroadcomV3D71WrapMemory, (uint64_t)looked, 2 * page, 2);
    CHECK(r.result == KERN_SUCCESS && r.handle != 0 && r.bytes == 2 * page);
    CHECK(release(r.handle) == KERN_SUCCESS && looked[10] == 0x33);
    munmap(looked, 2 * page);

    step("make buffers of this program's memory");
    ownMemory(&info);

    step("copy pictures by the GPU's own unit");
    copies(&info);

    step("hold much memory, and one page often");
    heldPages(&info);

    step("ask for what must be refused");
    // what must be refused
    CHECK(call(kBroadcomV3D71CreateBuffer, 0, 0, 1).result != KERN_SUCCESS);
    CHECK(call(kBroadcomV3D71CreateBuffer, (uint64_t)kBroadcomV3D71BufferLimit + 1, 0, 1).result != KERN_SUCCESS);
    CHECK(call(kBroadcomV3D71WrapMemory, 0x10, page, 2).result != KERN_SUCCESS);                    // nobody's memory
    CHECK(call(kBroadcomV3D71WrapMemory, start, 0, 2).result != KERN_SUCCESS);
    CHECK(call(kBroadcomV3D71WrapMemory, ~0ull - 100, 4096, 2).result != KERN_SUCCESS);             // off the end
    CHECK(release(0) != KERN_SUCCESS && release(123456) != KERN_SUCCESS && release(a.handle + 1000) != KERN_SUCCESS);

    step("free");
    // freed once, and the addresses come back
    CHECK(release(w.handle) == KERN_SUCCESS && release(w.handle) != KERN_SUCCESS);
    CHECK(own[page + 100] == 0x5a);
    CHECK(release(b.handle) == KERN_SUCCESS);
    // not before another program's job is over, should one run
    struct Buffer c = call(kBroadcomV3D71CreateBuffer, page, 0, 1);
    for (int i = 0; i < 100 && c.result == KERN_SUCCESS && c.address != b.address; i++) {
        CHECK(release(c.handle) == KERN_SUCCESS);
        usleep(10000);
        c = call(kBroadcomV3D71CreateBuffer, page, 0, 1);
    }
    CHECK(c.result == KERN_SUCCESS && c.address == b.address);
    // the mapping outlives its buffer
    CHECK(release(a.handle) == KERN_SUCCESS);
    CHECK(at == 0 || words[1] == 2654435761u);

    // a drawing whose lists are nowhere: refused by a GPU that does not work, caught as a fault by one that does, which then
    // has to take the next one just the same
    step("draw from nowhere");
    for (int i = 0; i < 2; i++) {
        const struct BroadcomV3D71Draw draw = {.binStart = 0xf0000000, .binEnd = 0xf0000100, .tileState = 0xf0010000, .tileLists = 0xf0020000,
                                               .tileListsBytes = 65536, .renderStart = 0xf0030000, .renderEnd = 0xf0030100, .milliseconds = 500};
        struct BroadcomV3D71DrawResult result = {0};
        size = sizeof(result);
        CHECK(IOConnectCallStructMethod(connection, kBroadcomV3D71Draw, &draw, kBroadcomV3D71DrawBytes, &result, &size) == KERN_SUCCESS);
        CHECK(size == sizeof(result) && result.failed == kBroadcomV3D71DrawBinning);
        CHECK(result.result == (uint32_t)((info.works & kBroadcomV3D71Works) != 0 ? kIOReturnVMError : kIOReturnOffline));
        if (i == 0) {
            printf("v3dmem: a drawing from nowhere: 0x%x, address 0x%llx\n", result.result, result.faultAddress);
        }
    }
    size = sizeof(info);
    CHECK(IOConnectCallStructMethod(connection, kBroadcomV3D71Draw, &info, 8, &info, &size) != KERN_SUCCESS); // not a drawing's size

    step("ask for this program's GPU time");
    int64_t spent, when;
    CHECK(usage(service, &spent, &when));
    if ((info.works & kBroadcomV3D71Works) != 0) { // else no job is begun
        const int64_t now = (int64_t)clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        CHECK(spent > 0 && when > now - 10000000000 && when < now);
    }

    step("let four copies of this program end without giving back");
    const CFStringRef given = number(service, CFSTR("V3DMappedMemory")) >= 0 ? CFSTR("V3DMappedMemory") : CFSTR("Alloc system memory"); // a kext without the first
    const int64_t before = number(service, given), programs = number(service, CFSTR("V3DPrograms"));
    extern char **environ;
    for (int i = 0; i < kCopies; i++) {
        pid_t child = 0;
        int status = 0;
        char *const arguments[] = {(char *)argv[0], "--leave", NULL};
        CHECK(posix_spawn(&child, argv[0], NULL, NULL, arguments, environ) == 0 && waitpid(child, &status, 0) == child);
        CHECK(WIFSIGNALED(status) && WTERMSIG(status) == SIGKILL);
    }
    const int64_t more = number(service, given) - before;
    CHECK(before >= 0 && more < kLeft); // other programs make and free some meanwhile
    printf("v3dmem: four programs that ended with 64 MB each leave %lld KB behind; %lld connections before, %lld after\n", more >> 10, programs,
           number(service, CFSTR("V3DPrograms")));

    step("let a copy of this program take all the memory it can get, and make a buffer beside it");
    {
        pid_t child = 0;
        int status = 0;
        char *const arguments[] = {(char *)argv[0], "--take-all", NULL};
        CHECK(posix_spawn(&child, argv[0], NULL, NULL, arguments, environ) == 0 && waitpid(child, &status, WUNTRACED) == child && WIFSTOPPED(status));
        const struct Buffer beside = call(kBroadcomV3D71CreateBuffer, kLeft, 0, 1);
        CHECK(beside.result == KERN_SUCCESS && release(beside.handle) == KERN_SUCCESS);
        kill(child, SIGKILL);
        CHECK(waitpid(child, &status, 0) == child);
    }

    // many, and two left behind
    step("make 200 buffers");
    struct Buffer many[200];
    int made = 1;
    for (int i = 0; i < 200; i++) {
        many[i] = call(kBroadcomV3D71CreateBuffer, (uint64_t)(1 + i % 5) * page, 0, 1);
        made &= many[i].result == KERN_SUCCESS;
    }
    CHECK(made);
    for (int i = 2; i < 200; i++) {
        CHECK(release(many[i].handle) == KERN_SUCCESS);
    }
    printf("v3dmem: %s; V3D 7.1.%u; the first buffer was at 0x%08llx, and two stay behind at 0x%08llx and 0x%08llx\n",
           failures == 0 ? "passed" : "FAILED", info.patch, a.address, many[0].address, many[1].address);
    return failures != 0;
}
