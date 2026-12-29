// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  reuse.m
//
//  reuse <seed> <steps> [<threads>]: a program that does what comes to its mind with memory: makes buffers and textures (shared, private, of its own memory, in heaps one after the other, in heaps
//  where it places them itself one over the other, textures over buffers), has kernels, draws and copies write them, lets go of them while the GPU still works, and makes others in their
//  place. Places in heaps are made aliasable while the GPU still uses what was there; memory is made volatile, or emptied, and taken back; surfaces are written by both; buffers and pictures are
//  reached by addresses, argument buffers and residency sets; draws keep what the draw before them has set, and count pixels into buffers. Beside all of it goes an account in ordinary memory of what is in each, and what the GPU made is compared with that. New buffers are zeros. Meanwhile another thread has the driver
//  give back what it holds only to be quick. Threads have things of their own and one device.
//  REUSENONE=1: pieces of the GPU's memory are refused now and then: whoever is told begins anew, and all else is right.
//  REUSEBREAK=1 plants a mistake in the account. REUSEEACH=<step>: from there on everything is looked at after each step, to find the one that went wrong. REUSETELLS=1: a line for each use. REUSETHREAD=<number>: this one alone.
//
//  With the V3D in software: see tools/reuse.sh.
//
#import <dlfcn.h>
#import <IOSurface/IOSurface.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <Metal/Metal.h>
#import <stdatomic.h>

@interface NSObject (WhatTheDriverHas)
- (id)pool;
- (void)empty;
- (void)dropCopiesUnusedFor:(uint64_t)nanoseconds;
@end

static id<MTLDevice> gDevice;
static id<MTLComputePipelineState> gDoubles, gLists, gReached, gTurns, gToPicture[2], gFromPicture[2], gArgued[2]; // for pictures of one number a pixel, and of four bytes
static id<MTLRenderPipelineState> gDraws[2], gFollows[2], gSamples, gPaints[2][2]; // by what is drawn into; and by what is read
static id<MTLFunction> gArguedFunction, gListsFunction;
static void (*softNone)(unsigned, unsigned);
static _Atomic BOOL gEnds;
static _Atomic unsigned gWrong, gToldTimes, gChecks;
static BOOL gRefuses, gBreaks, gTells;
static unsigned gEach = UINT32_MAX;

static NSString *const kSource = @R"(
#include <metal_stdlib>
using namespace metal;
constant bool from_four [[function_constant(0)]]; // a picture of four bytes a pixel, which are the number
constant bool to_four [[function_constant(1)]];
static uint number(uint4 v) { return from_four ? v.x | v.y << 8 | v.z << 16 | v.w << 24 : v.x; }
static uint4 pixel(uint v) { return to_four ? uint4(v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24) : uint4(v, 0, 0, 0); }
kernel void doubles(device uint *to [[buffer(0)]], const device uint *from [[buffer(1)]], constant uint *add [[buffer(2)]], uint k [[thread_position_in_grid]]) { to[k] = from[k] * 2 + add[k % 16]; }
struct Lists { command_buffer list [[id(0)]]; };
struct Entry { const device uint *from; device uint *to; constant uint *add; uint index, count; };
kernel void lists(device Lists &l [[buffer(0)]], const device Entry *entries [[buffer(1)]], uint k [[thread_position_in_grid]]) {
    const device Entry &e = entries[k]; compute_command c(l.list, e.index); c.set_kernel_buffer(e.to, 0); c.set_kernel_buffer(e.from, 1); c.set_kernel_buffer(e.add, 2); c.set_barrier();
    c.concurrent_dispatch_threads(uint3(e.count, 1, 1), uint3(64, 1, 1)); }
struct Reached { device uint *to; const device uint *from; uint times, add; };
kernel void reached(constant Reached &r [[buffer(0)]], uint k [[thread_position_in_grid]]) { r.to[k] = r.from[k] * r.times + r.add; }
kernel void turns(device uint *to [[buffer(0)]], const device uint *from [[buffer(1)]], constant uint *add [[buffer(2)]], threadgroup uint *own [[threadgroup(0)]], uint k [[thread_index_in_threadgroup]], uint g [[threadgroup_position_in_grid]]) {
    own[k] = from[g * 32 + k] ^ add[k % 16]; threadgroup_barrier(mem_flags::mem_threadgroup); to[g * 32 + k] = own[31 - k]; }
kernel void to_picture(texture2d<uint, access::write> t [[texture(0)]], const device uint *from [[buffer(1)]], constant uint *add [[buffer(2)]], uint2 at [[thread_position_in_grid]]) {
    t.write(pixel(from[at.x + at.y * t.get_width()] + add[at.x % 16]), at); }
kernel void from_picture(texture2d<uint> t [[texture(0)]], device uint *to [[buffer(0)]], constant uint *add [[buffer(2)]], uint2 at [[thread_position_in_grid]]) {
    to[at.x + at.y * t.get_width()] = number(t.read(at)) + add[at.x % 16]; }
vertex float4 all(uint k [[vertex_id]]) { return float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0, 1); }
fragment uint4 draws(float4 p [[position]], const device uint *from [[buffer(1)]], constant uint *add [[buffer(2)]], constant uint &width [[buffer(3)]]) {
    return pixel(from[uint(p.x) + uint(p.y) * width] ^ add[uint(p.x) % 16]); }
struct Followed { const device uint *from; uint width; };
fragment uint4 follows(float4 p [[position]], constant Followed &f [[buffer(1)]], constant uint *add [[buffer(2)]]) { return pixel(f.from[uint(p.x) + uint(p.y) * f.width] ^ add[uint(p.x) % 16]); }
fragment float4 samples(float4 p [[position]], const device uint *from [[buffer(1)]], constant uint *add [[buffer(2)]], constant uint &width [[buffer(3)]]) {
    const uint v = from[uint(p.x) + uint(p.y) * width] ^ add[uint(p.x) % 16]; return float4(v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24) / 255; }
fragment uint4 paints(float4 p [[position]], texture2d<uint> t [[texture(0)]], constant uint *add [[buffer(2)]]) {
    return pixel(number(t.read(uint2(p.xy) % uint2(t.get_width(), t.get_height()))) + add[uint(p.x) % 16]); }
struct Argued { texture2d<uint> t [[id(0)]]; const device uint *from [[id(1)]]; device uint *to [[id(2)]]; };
kernel void argued(constant Argued &a [[buffer(0)]], constant uint *add [[buffer(2)]], uint k [[thread_position_in_grid]]) {
    const uint w = a.t.get_width(); a.to[k] = a.from[k] * 3 + number(a.t.read(uint2(k % w, k / w % a.t.get_height()))) + add[k % 16]; }
)";

/// What is in memory, by the account: a buffer's bytes, a picture's lines, or a heap's of which several have a part
@interface Account : NSObject {
@public
    NSMutableData *bytes;
    unsigned busyUntil; // the command buffer that uses it last, by its number
    char wrote[5][48];  // what wrote it last, for who looks for a mistake
    unsigned writes;
}
@end
@implementation Account
@end

@interface Thing : NSObject {
@public
    id<MTLBuffer> buffer;
    id<MTLTexture> texture;
    Account *account;
    NSUInteger at, length; // in the account: of a buffer
    NSUInteger rowBytes;   // of a picture's lines there
    BOOL hidden;           // no contents for the processor
    id<MTLHeap> heap;
    BOOL own;              // the program's memory
    IOSurfaceRef surface;  // whose lines a picture has, or NULL
    BOOL empty;            // given up, says the program
    Thing *pages;          // whose memory of the program's this is, too
}
@end
@implementation Thing
- (void)dealloc
{
    surface != NULL ? CFRelease(surface) : (void)0;
}
- (uint32_t *)words
{
    return (uint32_t *)((uint8_t *)account->bytes.mutableBytes + at);
}
@end

@interface World : NSObject {
@public
    uint64_t seed;
    unsigned step, name, committed, over, made;
    id<MTLCommandQueue> queue;
    NSMutableArray<Thing *> *things;
    NSMutableArray<id<MTLHeap>> *heaps;         // where each takes the next place
    id<MTLHeap> placed;                         // and one where the program says the place
    Account *ofPlaced;                          // its first half, for buffers; in the second there are eight places for pictures, and the buffers may reach there, though nobody uses that part of them
    Thing *slots[8];
    Thing *prefers;                             // the picture that passes read, or nil
    NSMutableArray<id<MTLCommandBuffer>> *all;  // committed and not waited for
    id<MTLCommandBuffer> now;
    id<MTLComputeCommandEncoder> computes;
    // what the encoder has, for dispatches that set only a part of it
    Thing *to, *from;
    NSUInteger toOffset, fromOffset;
    uint32_t add[16];
    BOOL told;
    NSMutableArray<Thing *> *ghosts;            // whose places in heaps others may have now
    unsigned aliased;                           // the command buffer that may use such a place still
    NSMutableArray<Thing *> *away;              // volatile, or empty
    NSMutableArray *limbo;                      // what command buffers use that do not hold it
    BOOL loose;                                 // there are such command buffers
    id<MTLResidencySet> set;
    id<MTLTexture> sampled;                      // four samples a pixel, all four the same, and what they are
    NSMutableData *manyWords;
    BOOL sets;                                  // the open command buffer uses it
    struct {
        __strong id<MTLBuffer> buffer;
        __strong Thing *picture, *from, *to;
        unsigned busyUntil;
    } tables[4];
    id<MTLIndirectCommandBuffer> list;          // dispatches that stay, each until it is written again, by the processor or by a kernel
    id<MTLBuffer> listAdds, listHolder;
    unsigned listBusyUntil;
    struct {
        __strong Thing *from, *to;
        NSUInteger fromOffset, toOffset, count;
        uint32_t add[16];
    } listed[6];
}
@end

@implementation World

- (uint32_t)any:(uint32_t)most // 0 to most - 1
{
    seed ^= seed << 13;
    seed ^= seed >> 7;
    seed ^= seed << 17;
    return (uint32_t)((seed * 0x2545f4914f6cdd1dull) >> 33) % most;
}

- (void)wrong:(NSString *)what
{
    if (atomic_fetch_add(&gWrong, 1) < 8) {
        printf("reuse: WRONG: thread %u, step %u: %s\n", name, step, what.UTF8String);
    }
}

#pragma mark Command buffers

- (id<MTLCommandBuffer>)commands
{
    if (now == nil) {
        const BOOL holds = [self any:4] != 0;
        now = holds ? [queue commandBuffer] : [queue commandBufferWithUnretainedReferences];
        loose |= !holds;
        sets = [self any:3] == 0; // (elsewhere passes may be drawn as one)
        sets ? [now useResidencySet:set] : (void)0;
        committed++;
    }
    return now;
}

- (void)endCompute
{
    [computes endEncoding];
    computes = nil;
    to = from = nil;
}

- (void)commit
{
    if (now != nil) {
        [self endCompute];
        [now commit];
        gTells ? printf("%u commit of %u\n", step, committed) : 0;
        [all addObject:now];
        now = nil;
    }
}

/// All that was asked for is done
- (void)wait
{
    [self commit];
    for (id<MTLCommandBuffer> c in all) {
        [c waitUntilCompleted];
        if (c.status != MTLCommandBufferStatusCompleted) {
            told = YES;
            atomic_fetch_add(&gToldTimes, 1);
            if (!gRefuses || c.error == nil) {
                [self wrong:[NSString stringWithFormat:@"a command buffer failed: %@", c.error.localizedDescription ?: @"without an error"]];
            }
        }
    }
    [all removeAllObjects];
    over = committed;
    [limbo removeAllObjects];
    loose = NO;
    if ([self any:4] == 0) {
        [set removeAllAllocations];
        [set commit];
    }
    if (told) { // what is in memory now nobody knows: another beginning
        told = NO;
        [things removeAllObjects];
        [ghosts removeAllObjects];
        [away removeAllObjects];
        for (int k = 0; k < 4; k++) {
            tables[k].picture = tables[k].from = tables[k].to = nil;
        }
        for (int k = 0; k < 6; k++) {
            listed[k].from = listed[k].to = nil;
        }
        list = nil;
        sampled = nil;
        [heaps removeAllObjects];
        placed = nil;
        ofPlaced = nil;
        for (int k = 0; k < 8; k++) {
            slots[k] = nil;
        }
    }
}

- (void)use:(Thing *)thing
{
    thing->account->busyUntil = committed;
    if (gTells) {
        printf("%u.%u %s %p of %p: %lux%lu at %lu%s\n", step, committed, thing->texture != nil ? "texture" : "buffer", (__bridge void *)thing, (__bridge void *)thing->account, (unsigned long)(thing->texture != nil ? thing->texture.width : thing->length),
               (unsigned long)thing->texture.height, (unsigned long)thing->at, thing->texture.buffer != nil ? ", over a buffer" : thing->surface != NULL ? ", of a surface" : "");
    }
}

- (void)wrote:(Thing *)thing by:(const char *)what at:(NSUInteger)first bytes:(NSUInteger)bytes
{
    Account *const a = thing->account;
    gTells ? printf("%u.%u ... %p was written by %s, %lu + %lu\n", step, committed, (__bridge void *)a, what, (unsigned long)(thing->at + first), (unsigned long)bytes) : 0;
    snprintf(a->wrote[a->writes++ % 5], sizeof(a->wrote[0]), "%u: %s, %lu + %lu, buffer %u", step, what, (unsigned long)(thing->at + first), (unsigned long)bytes, committed);
}

- (void)free:(Thing *)thing // for the processor
{
    if (thing->account->busyUntil > over) {
        [self wait];
    }
}

#pragma mark Making

- (Account *)account:(NSUInteger)length
{
    Account *a = [Account new];
    a->bytes = [NSMutableData dataWithLength:length];
    return a;
}

- (void)add:(Thing *)thing
{
    [things addObject:thing];
    made++;
    while (things.count > 28) { // let go of, while the GPU may still work with it
        const uint32_t k = [self any:(uint32_t)things.count];
        loose ? [limbo addObject:things[k]] : (void)0;
        [things removeObjectAtIndex:k];
    }
}

/// All of a thing that may hold anything: by the processor or by the GPU
- (void)fill:(Thing *)thing
{
    uint32_t *const words = thing.words;
    const uint32_t value = [self any:256];
    if (thing->texture != nil) {
        const NSUInteger width = thing->texture.width, height = thing->texture.height;
        if (thing->hidden && (thing->texture.usage & MTLTextureUsageRenderTarget) == 0) { // through a buffer
            id<MTLBuffer> lines = [gDevice newBufferWithLength:height * thing->rowBytes options:0];
            if (lines == nil) {
                atomic_fetch_add(&gToldTimes, 1);
                told = YES;
                return;
            }
            for (NSUInteger k = 0; k < lines.length / 4; k++) {
                ((uint32_t *)lines.contents)[k] = words[k] = [self any:UINT32_MAX];
            }
            [self endCompute];
            id<MTLBlitCommandEncoder> b = [[self commands] blitCommandEncoder];
            [b copyFromBuffer:lines sourceOffset:0 sourceBytesPerRow:thing->rowBytes sourceBytesPerImage:lines.length sourceSize:MTLSizeMake(width, height, 1) toTexture:thing->texture destinationSlice:0 destinationLevel:0
                destinationOrigin:MTLOriginMake(0, 0, 0)];
            [b endEncoding];
            [limbo addObject:lines];
            [self use:thing];
            [self wrote:thing by:"lines at first" at:0 bytes:0];
            return;
        }
        if (thing->hidden || ([self any:2] == 0 && (thing->texture.usage & MTLTextureUsageRenderTarget) != 0)) {
            [self draw:thing whole:YES];
            return;
        }
        [self free:thing];
        thing->heap != nil && aliased > over ? [self wait] : (void)0;
        for (NSUInteger y = 0; y < height; y++) {
            for (NSUInteger x = 0; x < width; x++) {
                words[y * thing->rowBytes / 4 + x] = [self any:UINT32_MAX];
            }
        }
        [thing->texture replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:words bytesPerRow:thing->rowBytes];
        [self wrote:thing by:"the processor at first" at:0 bytes:0];
        return;
    }
    if (thing->hidden || [self any:2] == 0) {
        [self endCompute];
        id<MTLBlitCommandEncoder> b = [[self commands] blitCommandEncoder];
        [b fillBuffer:thing->buffer range:NSMakeRange(0, thing->length) value:(uint8_t)value];
        [b endEncoding];
        [self use:thing];
        [self wrote:thing by:"a fill" at:0 bytes:thing->length];
        memset(words, (int)value, thing->length);
        return;
    }
    [self free:thing];
    thing->heap != nil && aliased > over ? [self wait] : (void)0;
    for (NSUInteger k = 0; k < thing->length / 4; k++) {
        words[k] = [self any:UINT32_MAX];
    }
    memcpy(thing->buffer.contents, words, thing->length);
    [self wrote:thing by:"the processor at first" at:0 bytes:thing->length];
}

- (void)makeBuffer
{
    Thing *const t = [Thing new];
    t->length = 4 * (1 + [self any:[self any:60] == 0 ? 500000 : [self any:4] == 0 ? 60000 : 3000]);
    const uint32_t some = [self any:9], kind = some > 6 ? 2 : some;
    if (kind == 5 || kind == 6) {
        [self makePlaced:t];
        return;
    }
    t->account = [self account:t->length];
    if (kind == 0) { // zeros
        t->hidden = [self any:3] == 0;
        t->buffer = [gDevice newBufferWithLength:t->length options:t->hidden ? MTLResourceStorageModePrivate : 0];
    } else if (kind == 1) {
        for (NSUInteger k = 0; k < t->length / 4; k++) {
            t.words[k] = [self any:UINT32_MAX];
        }
        t->buffer = [gDevice newBufferWithBytes:t.words length:t->length options:0];
    } else if (kind == 2 && [self any:3] == 0) { // once more over the same pages of the program's, or some of them
        Thing *const other = [self buffer];
        if (other == nil || !other->own || other->length < 2 * PAGE_SIZE) {
            return;
        }
        const NSUInteger pages = other->length / PAGE_SIZE, first = [self any:(uint32_t)pages];
        t->own = YES;
        t->pages = other;
        t->account = other->account;
        t->at = other->at + first * PAGE_SIZE;
        t->length = (1 + [self any:(uint32_t)(pages - first)]) * PAGE_SIZE;
        t->buffer = [gDevice newBufferWithBytesNoCopy:(uint8_t *)other->buffer.contents + first * PAGE_SIZE length:t->length options:0 deallocator:^(void *bytes, NSUInteger length) {
            (void)other; // which has the pages, until the driver is through with these
        }];
        if (t->buffer != nil) {
            [self free:t];
            if (told || ![things containsObject:other]) {
                return;
            }
        }
    } else if (kind == 2) { // the program's own pages, which it takes away as soon as it is told
        mach_vm_address_t pages = 0;
        t->own = YES;
        t->length = round_page(t->length);
        t->account = [self account:t->length];
        if (mach_vm_allocate(mach_task_self(), &pages, t->length, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
            return;
        }
        for (NSUInteger k = 0; k < t->length / 4; k++) {
            ((uint32_t *)pages)[k] = t.words[k] = [self any:UINT32_MAX];
        }
        __block int gone = 0;
        __weak World *weak = self;
        t->buffer = [gDevice newBufferWithBytesNoCopy:(void *)pages length:t->length options:0 deallocator:^(void *bytes, NSUInteger length) {
            if (gone++ != 0) {
                [weak wrong:@"a buffer's deallocator is called twice"];
                return;
            }
            memset(bytes, 0xdd, length);
            mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)bytes, length);
        }];
        if (t->buffer == nil) {
            mach_vm_deallocate(mach_task_self(), pages, t->length);
        }
    } else { // in a heap, where the next place is that of the one that went last
        if (heaps.count < 3) {
            MTLHeapDescriptor *d = [MTLHeapDescriptor new];
            d.size = 1 << (18 + [self any:3]);
            d.storageMode = [self any:3] == 0 ? MTLStorageModePrivate : MTLStorageModeShared;
            id<MTLHeap> heap = [gDevice newHeapWithDescriptor:d];
            if (heap == nil) {
                atomic_fetch_add(&gToldTimes, 1);
                gRefuses ? (void)0 : [self wrong:@"no heap"];
                return;
            }
            [heaps addObject:heap];
        }
        t->heap = heaps[[self any:(uint32_t)heaps.count]];
        t->hidden = t->heap.storageMode == MTLStorageModePrivate;
        t->buffer = [t->heap newBufferWithLength:t->length options:t->heap.resourceOptions];
        if (t->buffer == nil) {
            if ([self any:3] == 0) {
                [heaps removeObject:t->heap]; // which is full. What is in it keeps it
            }
            return;
        }
        [self fill:t];
        [self add:t];
        return;
    }
    if (t->buffer == nil) {
        atomic_fetch_add(&gToldTimes, 1);
        gRefuses ? (void)0 : [self wrong:@"no buffer"];
        return;
    }
    if (!t->hidden) {
        [self compare:t with:t->buffer.contents row:0 what:@"a new buffer"];
    }
    [self add:t];
}

/// Over others: all of them have the same bytes
- (void)makePlaced:(Thing *)t
{
    if (placed == nil) {
        MTLHeapDescriptor *d = [MTLHeapDescriptor new];
        d.size = 1 << 20;
        d.type = MTLHeapTypePlacement;
        d.storageMode = MTLStorageModeShared;
        placed = [gDevice newHeapWithDescriptor:d];
        if (placed == nil) {
            atomic_fetch_add(&gToldTimes, 1);
            gRefuses ? (void)0 : [self wrong:@"no heap"];
            return;
        }
        ofPlaced = [self account:1 << 19];
        id<MTLBuffer> whole = [placed newBufferWithLength:1 << 19 options:0 offset:0]; // nobody says what is in a new heap
        memset(whole.contents, 0, 1 << 19);
    }
    t->at = 256 * [self any:(1 << 11) - 240 * 4];
    t->account = ofPlaced;
    t->heap = placed;
    t->length = MIN(t->length, (1u << 19) - t->at);
    t->buffer = [placed newBufferWithLength:[self any:2] == 0 ? t->length : (1 << 20) - t->at options:0 offset:t->at];
    if (t->buffer == nil) {
        [self wrong:@"no buffer at a place in a heap"];
        return;
    }
    [self add:t];
}

- (void)makePicture
{
    Thing *const t = [Thing new];
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:[self any:3] == 0 ? MTLPixelFormatR32Uint : MTLPixelFormatRGBA8Uint width:1 + [self any:120] height:1 + [self any:90] mipmapped:NO];
    if ([self any:50] == 0) { // more than is kept for the next
        d.width = 512 + [self any:200];
        d.height = 520;
    }
    d.usage = [self any:3] == 0 ? MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite : MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    if ([self any:3] != 0) { // sizes that come again: from the first the driver learns what becomes of the next
        const uint32_t k = [self any:5];
        d.width = 20 + 23 * k;
        d.height = 80 - 15 * k;
    }
    const uint32_t kind = [self any:7];
    if (kind == 6 && placed != nil && d.width <= 120) {
        const uint32_t k = [self any:8];
        d.storageMode = placed.storageMode;
        if ([gDevice heapTextureSizeAndAlignWithDescriptor:d].size > 1 << 16) {
            return;
        }
        if (slots[k] != nil) { // who is there is written over
            [things removeObject:slots[k]];
            loose ? [limbo addObject:slots[k]] : (void)0;
        }
        slots[k] = t;
        t->heap = placed;
        t->rowBytes = d.width * 4;
        t->account = [self account:t->rowBytes * d.height];
        t->texture = [placed newTextureWithDescriptor:d offset:(1 << 19) + (k << 16)];
        if (t->texture == nil) {
            [self wrong:@"no texture at a place in a heap"];
            return;
        }
        aliased = committed; // (the processor's first lines wait for whoever uses the one before it)
        [self fill:t];
        [self add:t];
        return;
    }
    d.usage |= MTLTextureUsagePixelFormatView;
    if (kind >= 4 && kind < 6) {
        [self makeSurface:t descriptor:d];
        return;
    }
    if (kind == 0 && things.count != 0) { // over a buffer, whose bytes it has
        Thing *const under = things[[self any:(uint32_t)things.count]];
        const NSUInteger by = [gDevice minimumLinearTextureAlignmentForPixelFormat:d.pixelFormat];
        t->rowBytes = (d.width * 4 + by - 1) / by * by;
        const NSUInteger offset = by * [self any:4];
        if (under->buffer == nil || offset + t->rowBytes * d.height > under->length) {
            return;
        }
        d.storageMode = under->buffer.storageMode;
        t->texture = [under->buffer newTextureWithDescriptor:d offset:offset bytesPerRow:t->rowBytes];
        t->account = under->account;
        t->at = under->at + offset;
        t->hidden = under->hidden;
        t->own = under->own;
        if (t->texture == nil) {
            [self wrong:@"no texture over a buffer"];
            return;
        }
        [self add:t];
        return;
    }
    t->rowBytes = d.width * 4;
    t->account = [self account:t->rowBytes * d.height];
    if (kind == 1 && heaps.count != 0) {
        t->heap = heaps[[self any:(uint32_t)heaps.count]];
        d.storageMode = t->heap.storageMode;
        t->texture = [t->heap newTextureWithDescriptor:d];
        if (t->texture == nil) {
            return;
        }
    } else {
        d.storageMode = [self any:2] == 0 ? MTLStorageModePrivate : MTLStorageModeShared;
        t->texture = [gDevice newTextureWithDescriptor:d];
        if (t->texture == nil) {
            atomic_fetch_add(&gToldTimes, 1);
            gRefuses ? (void)0 : [self wrong:@"no texture"];
            return;
        }
    }
    t->hidden = d.storageMode == MTLStorageModePrivate;
    [self fill:t];
    [self add:t];
}

/// A surface's lines, or one more texture over those of another
- (void)makeSurface:(Thing *)t descriptor:(MTLTextureDescriptor *)d
{
    Thing *const other = [self any:3] == 0 ? [self picture] : nil;
    d.storageMode = MTLStorageModeShared;
    if (other != nil && other->surface != NULL) {
        d.width = other->texture.width;
        d.height = other->texture.height;
        t->surface = (IOSurfaceRef)CFRetain(other->surface);
        t->account = other->account;
    } else {
        t->surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @(d.width), (id)kIOSurfaceHeight : @(d.height), (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
        t->account = [self account:d.width * 4 * d.height];
    }
    t->rowBytes = d.width * 4;
    t->texture = [gDevice newTextureWithDescriptor:d iosurface:t->surface plane:0];
    if (t->texture == nil) {
        atomic_fetch_add(&gToldTimes, 1);
        gRefuses ? (void)0 : [self wrong:@"no texture of a surface"];
        return;
    }
    [self add:t];
}

#pragma mark Memory that is given up

- (NSArray<Thing *> *)allWith:(Account *)account
{
    NSMutableArray *all2 = [NSMutableArray array];
    for (Thing *t in things) {
        t->account == account ? [all2 addObject:t] : (void)0;
    }
    return all2;
}

/// The place of something in a heap may be another's from now on, though what was encoded before still uses it
- (void)alias
{
    Thing *const t = things.count != 0 ? things[[self any:(uint32_t)things.count]] : nil;
    if (t == nil || t->heap == nil || t->heap == placed || (t->texture != nil && t->texture.buffer != nil)) {
        return;
    }
    for (Thing *one in [self allWith:t->account]) { // textures over it with it
        [things removeObject:one];
        [ghosts addObject:one];
    }
    to = to != nil && to->account == t->account ? nil : to; // what the encoder has of it no later dispatch may use
    from = from != nil && from->account == t->account ? nil : from;
    t->buffer != nil ? [t->buffer makeAliasable] : [t->texture makeAliasable];
    gTells ? printf("%u.%u %p is aliasable\n", step, committed, (__bridge void *)t) : 0;
    aliased = committed;
    while (ghosts.count > 4) {
        const uint32_t k = [self any:(uint32_t)ghosts.count];
        loose ? [limbo addObject:ghosts[k]] : (void)0;
        [ghosts removeObjectAtIndex:k];
    }
}

- (void)giveUp
{
    Thing *const t = things.count != 0 ? things[[self any:(uint32_t)things.count]] : nil;
    if (t == nil || t->heap != nil || t->own || t->surface != NULL || (t->texture != nil && t->texture.buffer != nil) || [self allWith:t->account].count != 1) {
        return;
    }
    [self free:t];
    if (![things containsObject:t]) {
        return;
    }
    id<MTLResource> const it = (id<MTLResource>)t->buffer ?: t->texture;
    t->empty = [self any:3] == 0;
    if ([it setPurgeableState:t->empty ? MTLPurgeableStateEmpty : MTLPurgeableStateVolatile] != MTLPurgeableStateNonVolatile) {
        [self wrong:@"what nobody gave up was not \"not volatile\""];
    }
    [things removeObject:t];
    [away addObject:t];
}

- (void)takeBack
{
    Thing *const t = away.count != 0 ? away[[self any:(uint32_t)away.count]] : nil;
    if (t == nil) {
        return;
    }
    [away removeObject:t];
    id<MTLResource> const it = (id<MTLResource>)t->buffer ?: t->texture;
    const MTLPurgeableState was = [it setPurgeableState:MTLPurgeableStateNonVolatile];
    if (was != (t->empty ? MTLPurgeableStateEmpty : MTLPurgeableStateVolatile) && !(was == MTLPurgeableStateEmpty && !t->empty)) {
        [self wrong:[NSString stringWithFormat:@"what was given up (%s) was %lu", t->empty ? "empty" : "volatile", (unsigned long)was]];
    }
    was == MTLPurgeableStateEmpty ? [self fill:t] : (void)0;
    t->empty = NO;
    [self add:t];
}

#pragma mark Work

- (Thing *)buffer
{
    for (int turn = 0; turn < 40 && things.count != 0; turn++) {
        Thing *t = things[[self any:(uint32_t)things.count]];
        if (t->buffer != nil && t->length >= 64) {
            return t;
        }
    }
    return nil;
}

- (Thing *)picture
{
    for (int turn = 0; turn < 40 && things.count != 0; turn++) {
        Thing *t = things[[self any:(uint32_t)things.count]];
        if (t->texture != nil) {
            return t;
        }
    }
    return nil;
}

static int isFour(Thing *t)
{
    return t->texture.pixelFormat == MTLPixelFormatRGBA8Uint;
}

/// Whether the two have bytes in common, or may
static BOOL meet(Thing *a, Thing *b)
{
    return a == nil || b == nil || a->account == b->account; // (nor is there anything to do with nothing)
}

- (id<MTLComputeCommandEncoder>)computeEncoder
{
    if (computes == nil) {
        computes = [[self commands] computeCommandEncoder];
        [self newBytes];
        if ([self any:4] == 0) { // what no kernel asks for, and nobody has any more
            @autoreleasepool {
                id<MTLTexture> nobodys = [gDevice newTextureWithDescriptor:[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:16 height:16 mipmapped:NO]];
                [computes setTexture:nobodys atIndex:3];
                [computes setBuffer:[gDevice newBufferWithLength:64 options:0] offset:0 atIndex:5];
                loose && nobodys != nil ? [limbo addObject:nobodys] : (void)0;
            }
        }
    }
    return computes;
}

- (void)newBytes
{
    const uint32_t kinds = [self any:3];
    for (int k = 0; k < 16; k++) {
        add[k] = kinds == 0 ? k : [self any:kinds == 1 ? 4 : UINT32_MAX];
    }
    [computes setBytes:add length:sizeof(add) atIndex:2];
    gTells ? printf("%u.%u numbers to add: %08x %08x...\n", step, committed, add[0], add[1]) : 0;
}

/// The encoder's kernels may use it by an address
- (void)reaches:(id<MTLResource>)resource writes:(BOOL)writes
{
    if (!sets || [self any:2] == 0) {
        [computes useResource:resource usage:writes ? MTLResourceUsageRead | MTLResourceUsageWrite : MTLResourceUsageRead];
    } else {
        [set addAllocation:resource];
        [set commit];
    }
}

/// A picture and two buffers out of an argument buffer, which is written again and again, all of it or a part
- (void)argue
{
    __typeof__(tables[0]) *const a = &tables[[self any:4]];
    if (a->busyUntil > over) {
        [self wait];
    }
    id<MTLArgumentEncoder> const encoder = [gArguedFunction newArgumentEncoderWithBufferIndex:0];
    if (a->buffer == nil || [self any:6] == 0) {
        a->buffer = [gDevice newBufferWithLength:encoder.encodedLength options:0];
        a->picture = a->from = a->to = nil;
        if (a->buffer == nil) {
            atomic_fetch_add(&gToldTimes, 1);
            return;
        }
    }
    [encoder setArgumentBuffer:a->buffer offset:0];
    if (a->picture == nil || ![things containsObject:a->picture] || [self any:2] == 0) {
        a->picture = [self picture];
        a->picture != nil ? [encoder setTexture:a->picture->texture atIndex:0] : (void)0;
    }
    if (a->from == nil || ![things containsObject:a->from] || [self any:2] == 0) {
        a->from = [self buffer];
        a->from != nil ? [encoder setBuffer:a->from->buffer offset:0 atIndex:1] : (void)0;
    }
    if (a->to == nil || ![things containsObject:a->to] || [self any:2] == 0) {
        a->to = [self buffer];
        a->to != nil ? [encoder setBuffer:a->to->buffer offset:0 atIndex:2] : (void)0;
    }
    if (a->picture == nil || a->from == nil || a->to == nil || meet(a->from, a->to) || meet(a->picture, a->to)) {
        return;
    }
    id<MTLComputeCommandEncoder> const e = [self computeEncoder];
    [e setComputePipelineState:gArgued[isFour(a->picture)]];
    [e setBuffer:a->buffer offset:0 atIndex:0];
    to = nil;
    [self reaches:a->picture->texture writes:NO];
    [self reaches:a->from->buffer writes:NO];
    [self reaches:a->to->buffer writes:YES];
    const NSUInteger count = 1 + [self any:(uint32_t)MIN(a->from->length, a->to->length) / 4], width = a->picture->texture.width, height = a->picture->texture.height;
    [e dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    for (NSUInteger k = 0; k < count; k++) {
        a->to.words[k] = a->from.words[k] * 3 + a->picture.words[k / width % height * a->picture->rowBytes / 4 + k % width] + add[k % 16];
    }
    a->busyUntil = committed;
    loose ? [limbo addObject:a->buffer] : (void)0;
    [self use:a->picture];
    [self use:a->from];
    [self use:a->to];
    [self wrote:a->to by:"an argument buffer" at:0 bytes:count * 4];
}

/// Dispatches out of a list, some of which are written anew before
- (void)lists
{
    if (list == nil) {
        MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
        d.commandTypes = MTLIndirectCommandTypeConcurrentDispatchThreads;
        d.inheritPipelineState = YES;
        d.maxKernelBufferBindCount = 3;
        list = [gDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:6 options:0];
        id<MTLArgumentEncoder> a = [gListsFunction newArgumentEncoderWithBufferIndex:0];
        listHolder = [gDevice newBufferWithLength:a.encodedLength options:0];
        listAdds = [gDevice newBufferWithLength:6 * 64 options:0];
        if (list == nil || listHolder == nil || listAdds == nil) {
            atomic_fetch_add(&gToldTimes, 1);
            list = nil;
            return;
        }
        [a setArgumentBuffer:listHolder offset:0];
        [a setIndirectCommandBuffer:list atIndex:0];
    }
    const uint32_t bits = [self any:64];
    const BOOL byKernel = [self any:2] == 0;
    struct { uint64_t from, to, add; uint32_t index, count; } entries[6];
    uint32_t many = 0;
    for (uint32_t k = 0; k < 6; k++) {
        __typeof__(listed[0]) *const c = &listed[k];
        const BOOL gone = c->to != nil && !([things containsObject:c->to] && [things containsObject:c->from]);
        if (!gone && c->to != nil && (bits & 1 << k) != 0) {
            continue;
        }
        if (listBusyUntil > over) {
            [self wait];
            if (list == nil) {
                return; // told, and all begins anew
            }
        }
        c->to = [self buffer];
        c->from = [self buffer];
        if (c->to == nil || meet(c->to, c->from)) {
            c->to = c->from = nil;
            [[list indirectComputeCommandAtIndex:k] reset];
            continue;
        }
        c->toOffset = 4 * [self any:(uint32_t)MIN(c->to->length / 4, 64ul)];
        c->fromOffset = 4 * [self any:(uint32_t)MIN(c->from->length / 4, 64ul)];
        c->count = 1 + [self any:(uint32_t)MIN(MIN(c->to->length - c->toOffset, c->from->length - c->fromOffset) / 4, 3000ul)];
        for (int i = 0; i < 16; i++) {
            c->add[i] = [self any:UINT32_MAX];
        }
        memcpy((uint8_t *)listAdds.contents + 64 * k, c->add, 64);
        if (byKernel) {
            entries[many].from = c->from->buffer.gpuAddress + c->fromOffset;
            entries[many].to = c->to->buffer.gpuAddress + c->toOffset;
            entries[many].add = listAdds.gpuAddress + 64 * k;
            entries[many].index = k;
            entries[many++].count = (uint32_t)c->count;
        } else {
            id<MTLIndirectComputeCommand> one = [list indirectComputeCommandAtIndex:k];
            [one setKernelBuffer:c->to->buffer offset:c->toOffset atIndex:0];
            [one setKernelBuffer:c->from->buffer offset:c->fromOffset atIndex:1];
            [one setKernelBuffer:listAdds offset:64 * k atIndex:2];
            [one setBarrier];
            [one concurrentDispatchThreads:MTLSizeMake(c->count, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        }
    }
    id<MTLComputeCommandEncoder> const e = [self computeEncoder];
    if (many != 0) {
        [e setComputePipelineState:gLists];
        [e setBuffer:listHolder offset:0 atIndex:0];
        [e setBytes:entries length:many * sizeof(entries[0]) atIndex:1];
        [e useResource:list usage:MTLResourceUsageRead | MTLResourceUsageWrite];
        [e dispatchThreads:MTLSizeMake(many, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        to = from = nil;
    }
    const uint32_t first = [self any:6], length = 1 + [self any:6 - first];
    [e setComputePipelineState:gDoubles];
    for (uint32_t k = first; k < first + length; k++) {
        __typeof__(listed[0]) *const c = &listed[k];
        if (c->to == nil) {
            continue;
        }
        [e useResource:c->to->buffer usage:MTLResourceUsageRead | MTLResourceUsageWrite];
        [e useResource:c->from->buffer usage:MTLResourceUsageRead];
        uint32_t *const t = c->to.words + c->toOffset / 4;
        const uint32_t *const f = c->from.words + c->fromOffset / 4;
        for (NSUInteger i = 0; i < c->count; i++) {
            t[i] = f[i] * 2 + c->add[i % 16];
        }
        [self use:c->to];
        [self use:c->from];
        [self wrote:c->to by:"a list" at:c->toOffset bytes:c->count * 4];
    }
    [e useResource:listAdds usage:MTLResourceUsageRead];
    [e executeCommandsInBuffer:list withRange:NSMakeRange(first, length)];
    listBusyUntil = committed;
    loose ? [limbo addObject:list] : (void)0;
}

/// A kernel from one buffer to another; what is set already is set again only sometimes
- (void)dispatch
{
    id<MTLComputeCommandEncoder> const e = [self computeEncoder];
    if (to == nil || [self any:2] == 0) {
        to = [self buffer];
        toOffset = to == nil ? 0 : 4 * [self any:(uint32_t)MIN(to->length / 4, 64ul)];
        [e setBuffer:to != nil ? to->buffer : nil offset:toOffset atIndex:0];
    } else if ([self any:3] == 0) {
        toOffset = 4 * [self any:(uint32_t)MIN(to->length / 4, 64ul)];
        [e setBufferOffset:toOffset atIndex:0];
    }
    if (from == nil || [self any:2] == 0) {
        from = [self buffer];
        fromOffset = from == nil ? 0 : 4 * [self any:(uint32_t)MIN(from->length / 4, 64ul)];
        [e setBuffer:from != nil ? from->buffer : nil offset:fromOffset atIndex:1];
    }
    if ([self any:3] == 0) {
        [self newBytes];
    }
    if (to == nil || from == nil || meet(to, from)) {
        to = from = nil;
        return;
    }
    const uint32_t kind = [self any:3];
    NSUInteger count = MIN(to->length - toOffset, from->length - fromOffset) / 4;
    count = kind == 1 ? count / 32 * 32 : 1 + [self any:(uint32_t)count];
    if (count == 0) {
        return;
    }
    uint32_t *const t = to.words + toOffset / 4;
    const uint32_t *const f = from.words + fromOffset / 4;
    if (kind == 0) {
        [e setComputePipelineState:gDoubles];
        [e dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(1u << [self any:8], 1, 1)];
        for (NSUInteger k = 0; k < count; k++) {
            t[k] = f[k] * 2 + add[k % 16];
        }
        if (gBreaks && step == 200) {
            t[0]++;
        }
    } else if (kind == 1) {
        [e setComputePipelineState:gTurns];
        [e setThreadgroupMemoryLength:128 atIndex:0];
        [e dispatchThreadgroups:MTLSizeMake(count / 32, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
        for (NSUInteger k = 0; k < count; k++) {
            const NSUInteger other = 31 - k % 32;
            t[k] = f[k / 32 * 32 + other] ^ add[other % 16];
        }
    } else { // by addresses, out of bytes of the call or out of a buffer of its own that nobody keeps
        const struct { uint64_t to, from; uint32_t times, add; } r = {to->buffer.gpuAddress + toOffset, from->buffer.gpuAddress + fromOffset, 1 + 2 * [self any:100], [self any:UINT32_MAX]};
        [e setComputePipelineState:gReached];
        if ([self any:2] == 0) {
            [e setBytes:&r length:sizeof(r) atIndex:0];
        } else {
            id<MTLBuffer> holder = [gDevice newBufferWithBytes:&r length:sizeof(r) options:0];
            if (holder == nil) {
                atomic_fetch_add(&gToldTimes, 1);
                to = nil;
                return;
            }
            [e setBuffer:holder offset:0 atIndex:0];
            loose ? [limbo addObject:holder] : (void)0;
        }
        [self reaches:to->buffer writes:YES];
        [self reaches:from->buffer writes:NO];
        [e dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        for (NSUInteger k = 0; k < count; k++) {
            t[k] = f[k] * r.times + r.add;
        }
        [self use:to];
        [self wrote:to by:"addresses" at:toOffset bytes:count * 4];
        to = nil; // its place has the addresses now
        [self use:from];
        return;
    }
    [self use:to];
    [self wrote:to by:kind == 0 ? "a kernel" : "threadgroups" at:toOffset bytes:count * 4];
    [self use:from];
}

- (void)copyBuffers
{
    Thing *const a = [self buffer], *const b = [self buffer];
    if (a == nil || meet(a, b)) {
        return;
    }
    [self endCompute];
    id<MTLBlitCommandEncoder> e = [[self commands] blitCommandEncoder];
    for (uint32_t k = 0, many = 1 + [self any:3]; k < many; k++) {
        const NSUInteger x = 4 * [self any:(uint32_t)a->length / 4], y = 4 * [self any:(uint32_t)b->length / 4];
        const NSUInteger bytes = 4 * (1 + [self any:(uint32_t)MIN(a->length - x, b->length - y) / 4]);
        [e copyFromBuffer:a->buffer sourceOffset:x toBuffer:b->buffer destinationOffset:y size:bytes];
        memcpy(b.words + y / 4, a.words + x / 4, bytes);
        [self wrote:b by:"a copy" at:y bytes:bytes];
    }
    [e endEncoding];
    [self use:a];
    [self use:b];
}

/// Between a picture and a buffer, or two pictures
- (void)copyPicture
{
    Thing *const p = [self picture], *const b = [self any:3] == 0 ? [self picture] : [self buffer];
    if (p == nil || b == nil || meet(p, b) || (b->texture != nil && isFour(p) != isFour(b))) {
        return;
    }
    [self endCompute];
    const NSUInteger width = p->texture.width, height = p->texture.height;
    id<MTLBlitCommandEncoder> e = [[self commands] blitCommandEncoder];
    if (b->texture != nil) {
        const NSUInteger w = 1 + [self any:(uint32_t)MIN(width, b->texture.width)], h = 1 + [self any:(uint32_t)MIN(height, b->texture.height)];
        const NSUInteger x = [self any:(uint32_t)(width - w + 1)], y = [self any:(uint32_t)(height - h + 1)], x2 = [self any:(uint32_t)(b->texture.width - w + 1)], y2 = [self any:(uint32_t)(b->texture.height - h + 1)];
        [e copyFromTexture:p->texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(x, y, 0) sourceSize:MTLSizeMake(w, h, 1) toTexture:b->texture destinationSlice:0 destinationLevel:0
            destinationOrigin:MTLOriginMake(x2, y2, 0)];
        for (NSUInteger k = 0; k < h; k++) {
            memcpy(b.words + (y2 + k) * b->rowBytes / 4 + x2, p.words + (y + k) * p->rowBytes / 4 + x, w * 4);
        }
    } else {
        const NSUInteger row = width * 4 + 4 * [self any:8], h = MIN(height, b->length / row);
        const BOOL out = [self any:2] == 0;
        for (NSUInteger k = 0; k < h; k++) {
            uint32_t *const lines = b.words + k * row / 4, *const pixels = p.words + k * p->rowBytes / 4;
            memcpy(out ? lines : pixels, out ? pixels : lines, width * 4);
        }
        [self wrote:out ? b : p by:"a copy of lines" at:0 bytes:h * row];
        if (h != 0 && out) {
            [e copyFromTexture:p->texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(width, h, 1) toBuffer:b->buffer destinationOffset:0 destinationBytesPerRow:row
                destinationBytesPerImage:row * h];
        } else if (h != 0) {
            [e copyFromBuffer:b->buffer sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:row * h sourceSize:MTLSizeMake(width, h, 1) toTexture:p->texture destinationSlice:0 destinationLevel:0
                destinationOrigin:MTLOriginMake(0, 0, 0)];
        }
    }
    [e endEncoding];
    [self use:p];
    [self use:b];
}

- (void)kernelWithPicture
{
    Thing *const p = [self picture], *const b = [self buffer];
    if (p == nil || b == nil || meet(p, b) || b->length < p->texture.width * p->texture.height * 4) {
        return;
    }
    const BOOL out = [self any:2] == 0;
    id<MTLComputeCommandEncoder> const e = [self computeEncoder];
    [e setComputePipelineState:out ? gFromPicture[isFour(p)] : gToPicture[isFour(p)]];
    [e setTexture:p->texture atIndex:0];
    [e setBuffer:b->buffer offset:0 atIndex:out ? 0 : 1];
    out ? (to = nil) : (from = nil);
    const NSUInteger width = p->texture.width, height = p->texture.height;
    [e dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(8, 4, 1)];
    for (NSUInteger y = 0; y < height; y++) {
        for (NSUInteger x = 0; x < width; x++) {
            uint32_t *const pixel = p.words + y * p->rowBytes / 4 + x, *const number = b.words + y * width + x;
            out ? (*number = *pixel + add[x % 16]) : (*pixel = *number + add[x % 16]);
        }
    }
    [self use:p];
    [self use:b];
    [self wrote:out ? b : p by:"a kernel with a picture" at:0 bytes:width * height * 4];
}

- (void)draw:(Thing *)p whole:(BOOL)whole
{
    const NSUInteger width = p->texture.width, height = p->texture.height;
    Thing *const b = [self buffer];
    uint32_t mix[16];
    [self endCompute];
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    const uint32_t clear = [self any:1 << 20];
    const BOOL loads = !whole && [self any:3] != 0, draws = b != nil && !meet(p, b) && b->length >= width * height * 4;
    d.colorAttachments[0].texture = p->texture;
    d.colorAttachments[0].loadAction = loads ? MTLLoadActionLoad : MTLLoadActionClear;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    d.colorAttachments[0].clearColor = isFour(p) ? MTLClearColorMake(clear & 255, clear >> 8 & 255, clear >> 16 & 255, clear >> 24) : MTLClearColorMake(clear, 0, 0, 0);
    Thing *seen = [self any:4] == 0 ? [self buffer] : nil;
    seen = seen != nil && (meet(seen, p) || (b != nil && meet(seen, b)) || seen->at % 8 != 0) ? nil : seen;
    d.visibilityResultBuffer = seen != nil ? seen->buffer : nil;
    id<MTLRenderCommandEncoder> e = [[self commands] renderCommandEncoderWithDescriptor:d];
    if (e == nil) {
        told = YES;
        gRefuses ? (void)0 : [self wrong:@"no render pass"];
        return;
    }
    for (NSUInteger k = 0; k < width * height && !loads; k++) {
        p.words[k / width * p->rowBytes / 4 + k % width] = clear;
    }
    Thing *const painted = prefers != nil && [self any:3] != 0 ? prefers : [self any:2] == 0 ? [self picture] : nil;
    const BOOL paints = painted != nil && !meet(p, painted) && (seen == nil || !meet(seen, painted));
    Thing *source = nil;
    BOOL bytesSet = NO;
    for (uint32_t turn = 0, many = draws || paints ? 1 + [self any:3] : 0; turn < many; turn++) { // each sets what it needs and the one before it has not set, and sometimes the same again
        const uint32_t across = (uint32_t)width;
        const NSUInteger x = [self any:(uint32_t)width], y = [self any:(uint32_t)height], w = 1 + [self any:(uint32_t)(width - x)], h = 1 + [self any:(uint32_t)(height - y)];
        Thing *const next = draws && (!paints || [self any:2] == 0) ? b : painted;
        if (next != source || [self any:4] == 0) {
            const BOOL follows = [self any:3] == 0; // by its address
            [e setRenderPipelineState:next != b ? gPaints[isFour(painted)][isFour(p)] : follows ? gFollows[isFour(p)] : gDraws[isFour(p)]];
            if (next != b) {
                [e setFragmentTexture:painted->texture atIndex:0];
            } else if (follows) {
                const struct { uint64_t from; uint32_t width, none; } f = {b->buffer.gpuAddress, (uint32_t)width, 0};
                [e setFragmentBytes:&f length:sizeof(f) atIndex:1];
                if (!sets || [self any:2] == 0) {
                    [e useResource:b->buffer usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
                } else {
                    [set addAllocation:b->buffer];
                    [set commit];
                }
            } else {
                [e setFragmentBuffer:b->buffer offset:0 atIndex:1];
            }
            source = next;
        }
        if (!bytesSet || [self any:2] == 0) {
            for (int k = 0; k < 16; k++) {
                mix[k] = [self any:UINT32_MAX];
            }
            [e setFragmentBytes:mix length:sizeof(mix) atIndex:2];
        }
        bytesSet ? (void)0 : [e setFragmentBytes:&across length:4 atIndex:3];
        bytesSet = YES;
        [e setScissorRect:(MTLScissorRect){x, y, w, h}];
        const BOOL counts = seen != nil && [self any:3] != 0;
        seen != nil ? [e setVisibilityResultMode:counts ? MTLVisibilityResultModeCounting : MTLVisibilityResultModeDisabled offset:8 * turn] : (void)0;
        if (counts) {
            seen.words[2 * turn] = (uint32_t)(w * h);
            seen.words[2 * turn + 1] = 0;
        }
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        const NSUInteger wide = next == b ? 1 : next->texture.width, high = next == b ? 1 : next->texture.height;
        for (NSUInteger i = y; i < y + h; i++) {
            for (NSUInteger k = x; k < x + w; k++) {
                p.words[i * p->rowBytes / 4 + k] = next == b ? b.words[i * width + k] ^ mix[k % 16] : next.words[i % high * next->rowBytes / 4 + k % wide] + mix[k % 16];
            }
        }
        [self use:next];
    }
    if (seen != nil) {
        [self use:seen];
        [self wrote:seen by:"counted pixels" at:0 bytes:24];
    }
    [e endEncoding];
    [self use:p];
    [self wrote:p by:loads ? "a pass that loads" : "a pass" at:0 bytes:0];
}

/// A pass of four samples a pixel, in memory that stays or in none, whose mix goes into a picture
- (void)samples
{
    Thing *const p = [self picture], *const b = [self buffer];
    if (p == nil || !isFour(p) || meet(p, b) || (p->texture.usage & MTLTextureUsageRenderTarget) == 0 || b->length < p->texture.width * p->texture.height * 4) {
        return;
    }
    const NSUInteger width = p->texture.width, height = p->texture.height;
    const BOOL none = [self any:3] == 0;
    BOOL loads = !none && sampled != nil && sampled.width == width && sampled.height == height && [self any:3] != 0;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:width height:height mipmapped:NO];
    d.textureType = MTLTextureType2DMultisample;
    d.sampleCount = 4;
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = none ? MTLStorageModeMemoryless : MTLStorageModePrivate;
    id<MTLTexture> into = none || !loads ? [gDevice newTextureWithDescriptor:d] : sampled;
    id<MTLTexture> view = [p->texture newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm];
    if (into == nil || view == nil) {
        atomic_fetch_add(&gToldTimes, 1);
        gRefuses ? (void)0 : [self wrong:@"no texture of four samples, or no view"];
        return;
    }
    NSMutableData *words = none || !loads ? [NSMutableData dataWithLength:width * height * 4] : manyWords;
    uint32_t *const w = words.mutableBytes;
    const uint32_t clear = [self any:256];
    [self endCompute];
    MTLRenderPassDescriptor *r = [MTLRenderPassDescriptor renderPassDescriptor];
    r.colorAttachments[0].texture = into;
    r.colorAttachments[0].resolveTexture = view;
    r.colorAttachments[0].loadAction = loads ? MTLLoadActionLoad : MTLLoadActionClear;
    r.colorAttachments[0].storeAction = none ? MTLStoreActionMultisampleResolve : MTLStoreActionStoreAndMultisampleResolve;
    r.colorAttachments[0].clearColor = MTLClearColorMake(clear / 255.0, 0, 0, 1);
    id<MTLRenderCommandEncoder> e = [[self commands] renderCommandEncoderWithDescriptor:r];
    if (e == nil) {
        told = YES;
        gRefuses ? (void)0 : [self wrong:@"no render pass of four samples"];
        return;
    }
    for (NSUInteger k = 0; k < width * height && !loads; k++) {
        w[k] = clear | 0xff000000;
    }
    const uint32_t across = (uint32_t)width;
    uint32_t mix[16];
    for (int k = 0; k < 16; k++) {
        mix[k] = [self any:UINT32_MAX];
    }
    [e setRenderPipelineState:gSamples];
    [e setFragmentBuffer:b->buffer offset:0 atIndex:1];
    [e setFragmentBytes:mix length:sizeof(mix) atIndex:2];
    [e setFragmentBytes:&across length:4 atIndex:3];
    const NSUInteger x = [self any:(uint32_t)width], y = [self any:(uint32_t)height], wide = 1 + [self any:(uint32_t)(width - x)], high = 1 + [self any:(uint32_t)(height - y)];
    [e setScissorRect:(MTLScissorRect){x, y, wide, high}];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    for (NSUInteger i = y; i < y + high; i++) {
        for (NSUInteger k = x; k < x + wide; k++) {
            w[i * width + k] = b.words[i * width + k] ^ mix[k % 16];
        }
    }
    for (NSUInteger i = 0; i < height; i++) {
        memcpy(p.words + i * p->rowBytes / 4, w + i * width, width * 4);
    }
    [self use:p];
    [self use:b];
    [self wrote:p by:loads ? "a pass of samples that loads" : "a pass of samples" at:0 bytes:0];
    if (loose) {
        sampled != nil ? [limbo addObject:sampled] : (void)0;
        [limbo addObjectsFromArray:@[into, view]];
    }
    if (!none) {
        sampled = into;
        manyWords = words;
    }
}

/// Passes into two pictures by turns, which read each other's: the driver may draw those into one of them as one
- (void)passes
{
    Thing *const one = [self picture], *const other = [self picture];
    if (one == nil || meet(one, other) || ((one->texture.usage & other->texture.usage) & MTLTextureUsageRenderTarget) == 0) {
        return;
    }
    for (uint32_t k = 0, many = 2 + [self any:5]; k < many; k++) {
        const BOOL first = [self any:3] != 0;
        prefers = first ? other : one;
        [self draw:first ? one : other whole:NO];
    }
    prefers = nil;
}

#pragma mark Looking

- (void)compare:(Thing *)t with:(const void *)bytes row:(NSUInteger)row what:(NSString *)what
{
    atomic_fetch_add(&gChecks, 1);
    const NSUInteger lines = t->texture != nil ? t->texture.height : 1, count = t->texture != nil ? t->texture.width : t->length / 4;
    for (NSUInteger y = 0; y < lines; y++) {
        const uint32_t *const is = (const uint32_t *)((const uint8_t *)bytes + y * row), *const right = t.words + y * t->rowBytes / 4;
        for (NSUInteger k = 0; memcmp(is, right, count * 4) != 0 && k < count; k++) {
            if (is[k] != right[k]) {
                NSMutableString *story = [NSMutableString string];
                for (unsigned i = 0; i < MIN(t->account->writes, 5u); i++) {
                    [story appendFormat:@"%s%s", i == 0 ? "; written last at step " : "; ", t->account->wrote[(t->account->writes - 1 - i) % 5]];
                }
                NSUInteger unlike = 0, last = 0; // it may be one word, or all from there on
                for (NSUInteger i = y * count + k; i < lines * count; i++) {
                    const BOOL other = *(const uint32_t *)((const uint8_t *)bytes + i / count * row + i % count * 4) != t.words[i / count * (t->rowBytes / 4) + i % count];
                    unlike += other;
                    last = other ? i : last;
                    other && gTells ? printf("wrong %lu %lu: %08x not %08x\n", (unsigned long)(i % count), (unsigned long)(i / count), *(const uint32_t *)((const uint8_t *)bytes + i / count * row + i % count * 4), t.words[i / count * (t->rowBytes / 4) + i % count]) : 0;
                }
                [story appendFormat:@"; %lu words of %lu x %lu, the last is word %lu, line %lu", (unsigned long)unlike, (unsigned long)count, (unsigned long)lines, (unsigned long)(last % count), (unsigned long)(last / count)];
                [self wrong:[NSString stringWithFormat:@"%@%s%s%s of %lu: word %lu, line %lu, is %08x, not %08x%@", what, t->heap != nil ? t->heap == placed ? ", placed in a heap" : ", in a heap" : "",
                                                       t->own ? ", of the program's memory" : "", t->hidden ? ", private" : "", (unsigned long)(t->texture != nil ? count : t->length), (unsigned long)k,
                                                       (unsigned long)y, is[k], right[k], story]];
                memcpy((void *)right, is, count * 4); // said once
                return;
            }
        }
    }
}

- (void)look:(Thing *)t
{
    if (t == nil) {
        return;
    }
    if (t->texture != nil) {
        const NSUInteger width = t->texture.width, height = t->texture.height;
        if (t->hidden) {
            id<MTLBuffer> to2 = [gDevice newBufferWithLength:width * height * 4 options:0];
            [self endCompute];
            id<MTLBlitCommandEncoder> b = [[self commands] blitCommandEncoder];
            to2 == nil ? (void)0 : [b copyFromTexture:t->texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(width, height, 1) toBuffer:to2 destinationOffset:0
                                        destinationBytesPerRow:width * 4 destinationBytesPerImage:0];
            [b endEncoding];
            [self wait];
            if (to2 != nil && [things containsObject:t]) {
                [self compare:t with:to2.contents row:width * 4 what:@"a texture"];
            }
            return;
        }
        [self free:t];
        if ([things containsObject:t]) {
            if (t->surface != NULL && [self any:2] == 0) {
                IOSurfaceLock(t->surface, kIOSurfaceLockReadOnly, NULL);
                [self compare:t with:IOSurfaceGetBaseAddress(t->surface) row:IOSurfaceGetBytesPerRow(t->surface) what:@"a surface"];
                IOSurfaceUnlock(t->surface, kIOSurfaceLockReadOnly, NULL);
                return;
            }
            NSMutableData *lines = [NSMutableData dataWithLength:width * height * 4];
            [t->texture getBytes:lines.mutableBytes bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
            [self compare:t with:lines.bytes row:width * 4 what:@"a texture"];
        }
        return;
    }
    if (t->hidden) {
        id<MTLBuffer> to2 = [gDevice newBufferWithLength:t->length options:0];
        [self endCompute];
        id<MTLBlitCommandEncoder> b = [[self commands] blitCommandEncoder];
        to2 == nil ? (void)0 : [b copyFromBuffer:t->buffer sourceOffset:0 toBuffer:to2 destinationOffset:0 size:t->length];
        [b endEncoding];
        [self wait];
        if (to2 != nil && [things containsObject:t]) {
            [self compare:t with:to2.contents row:0 what:@"a buffer"];
        }
        return;
    }
    [self free:t];
    if ([things containsObject:t]) {
        [self compare:t with:t->buffer.contents row:0 what:@"a buffer"];
    }
}

/// The processor writes some of a buffer or a picture, perhaps while the GPU works for others
- (void)write
{
    Thing *const t = things.count != 0 ? things[[self any:(uint32_t)things.count]] : nil;
    if (t == nil || t->hidden) {
        return;
    }
    [self free:t];
    if (![things containsObject:t]) {
        return;
    }
    if (t->texture != nil) {
        const NSUInteger width = t->texture.width, height = t->texture.height;
        const NSUInteger x = [self any:(uint32_t)width], y = [self any:(uint32_t)height], w = 1 + [self any:(uint32_t)(width - x)], h = 1 + [self any:(uint32_t)(height - y)];
        for (NSUInteger i = y; i < y + h; i++) {
            for (NSUInteger k = x; k < x + w; k++) {
                t.words[i * t->rowBytes / 4 + k] = [self any:UINT32_MAX];
            }
        }
        if (t->surface != NULL && [self any:2] == 0) {
            IOSurfaceLock(t->surface, 0, NULL);
            for (NSUInteger i = y; i < y + h; i++) {
                memcpy((uint8_t *)IOSurfaceGetBaseAddress(t->surface) + i * IOSurfaceGetBytesPerRow(t->surface) + x * 4, t.words + i * t->rowBytes / 4 + x, w * 4);
            }
            IOSurfaceUnlock(t->surface, 0, NULL);
            return;
        }
        [t->texture replaceRegion:MTLRegionMake2D(x, y, w, h) mipmapLevel:0 withBytes:t.words + y * t->rowBytes / 4 + x bytesPerRow:t->rowBytes];
        return;
    }
    const NSUInteger first = [self any:(uint32_t)(t->length / 4)], count = 1 + [self any:(uint32_t)(t->length / 4 - first)];
    for (NSUInteger k = first; k < first + count; k++) {
        ((uint32_t *)t->buffer.contents)[k] = t.words[k] = [self any:UINT32_MAX];
    }
    [self wrote:t by:"the processor" at:first * 4 bytes:count * 4];
}

- (void)go:(unsigned)steps
{
    queue = [gDevice newCommandQueue];
    things = [NSMutableArray array];
    heaps = [NSMutableArray array];
    all = [NSMutableArray array];
    ghosts = [NSMutableArray array];
    away = [NSMutableArray array];
    limbo = [NSMutableArray array];
    set = [gDevice newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:NULL];
    for (step = 0; step < steps && atomic_load(&gWrong) < 8; step++) {
        @autoreleasepool {
            if (gRefuses && [self any:12] == 0) {
                softNone([self any:12], [self any:4] == 0 ? 40 : 1 + [self any:4]);
            }
            const uint32_t what = [self any:100];
            what < 14 ? [self makeBuffer] : what < 24 ? [self makePicture] : what < 48 ? [self dispatch] : what < 56 ? [self copyBuffers] : what < 64 ? [self copyPicture] : what < 74 ? [self kernelWithPicture] : (void)0;
            if (what == 0 || what == 50 || what == 60) {
                what == 0 ? [self alias] : what == 50 ? [self giveUp] : [self takeBack];
            }
            what % 12 == 5 ? [self argue] : what % 12 == 7 ? [self passes] : what % 24 == 9 ? [self lists] : what % 24 == 11 ? [self samples] : what % 24 == 13 ? [self alias] : (void)0;
            if (what >= 74 && what < 82) {
                Thing *const p = [self picture];
                p != nil && (p->texture.usage & MTLTextureUsageRenderTarget) != 0 ? [self draw:p whole:NO] : (void)0;
            } else if (what >= 82 && what < 88) {
                [self write];
            } else if (what >= 88 && what < 94) {
                [self commit];
            } else if (what >= 94) {
                [self look:things.count != 0 ? things[[self any:(uint32_t)things.count]] : nil];
            }
            if (all.count > 6) {
                [self wait];
            }
            if (step >= gEach) { // to find the step
                const uint64_t was = seed;
                [self wait];
                for (Thing *t in [things copy]) {
                    [self look:t];
                }
                seed = was;
            }
        }
    }
    gRefuses ? softNone(UINT32_MAX, 0) : (void)0;
    while (away.count != 0) {
        [self takeBack];
    }
    for (Thing *t in [things copy]) {
        @autoreleasepool {
            [things containsObject:t] ? [self look:t] : (void)0;
        }
    }
    [self wait];
}

@end

static id<MTLComputePipelineState> kernel(id<MTLLibrary> library, NSString *name)
{
    NSError *error = nil;
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = [library newFunctionWithName:name];
    d.supportIndirectCommandBuffers = YES;
    id<MTLComputePipelineState> state = [gDevice newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&error];
    if (state == nil) {
        printf("reuse: FAILED: %s: %s\n", name.UTF8String, error.description.UTF8String);
        exit(1);
    }
    return state;
}

int main(int count, char **says)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        id<MTLDevice> (*const soft)(void) = (id<MTLDevice> (*)(void))dlsym(RTLD_DEFAULT, "pretendDevice");
        softNone = (void (*)(unsigned, unsigned))dlsym(RTLD_DEFAULT, "softNone");
        gDevice = soft != NULL ? soft() : nil;
        gRefuses = getenv("REUSENONE") != NULL;
        gBreaks = getenv("REUSEBREAK") != NULL;
        gTells = getenv("REUSETELLS") != NULL;
        gEach = getenv("REUSEEACH") != NULL ? (unsigned)atoi(getenv("REUSEEACH")) : gEach;
        NSError *error = nil;
        id<MTLLibrary> library = [gDevice newLibraryWithSource:kSource options:nil error:&error];
        if (library == nil || softNone == NULL || count < 3) {
            printf("reuse: FAILED: %s\n", error == nil ? "<seed> <steps>, and the V3D in software" : error.description.UTF8String);
            return 1;
        }
        gDoubles = kernel(library, @"doubles");
        gLists = kernel(library, @"lists");
        gListsFunction = [library newFunctionWithName:@"lists"];
        gReached = kernel(library, @"reached");
        gTurns = kernel(library, @"turns");
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"all"];
        id<MTLFunction> (^const function)(NSString *, int, int) = ^(NSString *name, int source, int target) {
            MTLFunctionConstantValues *four = [MTLFunctionConstantValues new];
            const bool from = source, to = target;
            [four setConstantValue:&from type:MTLDataTypeBool atIndex:0];
            [four setConstantValue:&to type:MTLDataTypeBool atIndex:1];
            return [library newFunctionWithName:name constantValues:four error:NULL];
        };
        id<MTLRenderPipelineState> (^const drawer)(NSString *, int, int) = ^(NSString *name, int source, int target) {
            d.fragmentFunction = function(name, source, target);
            d.colorAttachments[0].pixelFormat = target ? MTLPixelFormatRGBA8Uint : MTLPixelFormatR32Uint;
            return [gDevice newRenderPipelineStateWithDescriptor:d error:NULL];
        };
        for (int k = 0; k < 2; k++) {
            gToPicture[k] = [gDevice newComputePipelineStateWithFunction:function(@"to_picture", 0, k) error:NULL];
            gFromPicture[k] = [gDevice newComputePipelineStateWithFunction:function(@"from_picture", k, 0) error:NULL];
            gArgued[k] = [gDevice newComputePipelineStateWithFunction:function(@"argued", k, 0) error:NULL];
            gDraws[k] = drawer(@"draws", 0, k);
            gFollows[k] = drawer(@"follows", 0, k);
            gPaints[0][k] = drawer(@"paints", 0, k);
            gPaints[1][k] = drawer(@"paints", 1, k);
            if (gToPicture[k] == nil || gFromPicture[k] == nil || gArgued[k] == nil || gDraws[k] == nil || gFollows[k] == nil || gPaints[0][k] == nil || gPaints[1][k] == nil) {
                printf("reuse: FAILED: a function has no pipeline\n");
                return 1;
            }
        }
        gArguedFunction = function(@"argued", 0, 0);
        d.fragmentFunction = [library newFunctionWithName:@"samples"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        d.rasterSampleCount = 4;
        gSamples = [gDevice newRenderPipelineStateWithDescriptor:d error:NULL];
        if (gSamples == nil) {
            printf("reuse: FAILED: no pipeline of four samples\n");
            return 1;
        }
        const unsigned threads = count > 3 ? (unsigned)atoi(says[3]) : 1, steps = (unsigned)atoi(says[2]);
        NSMutableArray<NSThread *> *all = [NSMutableArray array];
        dispatch_group_t group = dispatch_group_create(), gives = dispatch_group_create();
        dispatch_group_enter(gives);
        [NSThread detachNewThreadWithBlock:^{ // what is held only to be quick goes, whatever is done meanwhile
            uint32_t turn = 0;
            const uint32_t often = (uint32_t)(strtoull(says[1], NULL, 0) % 3); // or seldom, or never: what waits for the next is used again then
            while (!atomic_load(&gEnds) && often != 2) {
                @autoreleasepool {
                    usleep((500 + 700 * (turn++ % 13)) * (often == 0 ? 1 : 20));
                    turn % 2 == 0 ? [(id)gDevice dropCopiesUnusedFor:0] : [[(id)gDevice pool] empty];
                }
            }
            dispatch_group_leave(gives);
        }];
        for (unsigned k = 0; k < threads; k++) {
            if (getenv("REUSETHREAD") != NULL && atoi(getenv("REUSETHREAD")) != (int)k) {
                continue;
            }
            World *world = [World new];
            world->name = k;
            world->seed = (strtoull(says[1], NULL, 0) * 1000003 + k * 7919 + 1) * 0x9e3779b97f4a7c15ull | 1;
            dispatch_group_enter(group);
            NSThread *t = [[NSThread alloc] initWithBlock:^{
                @autoreleasepool {
                    [world go:steps];
                }
                dispatch_group_leave(group);
            }];
            t.stackSize = 4 << 20;
            [all addObject:t];
            [t start];
        }
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        atomic_store(&gEnds, YES);
        dispatch_group_wait(gives, DISPATCH_TIME_FOREVER);
        printf("reuse: %s, seed %s, %u steps, %u threads: %u things looked at%s\n", atomic_load(&gWrong) == 0 ? "ok" : "WRONG", says[1], steps, threads, atomic_load(&gChecks),
               gRefuses ? [NSString stringWithFormat:@", told %u times", atomic_load(&gToldTimes)].UTF8String : "");
        return atomic_load(&gWrong) != 0;
    }
}
