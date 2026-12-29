// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  named.m
//
//  named: memory of the program's own that a kernel finds by a pointer in memory that it finds by a pointer, and that only a residency set names. Metal applies a queue's sets, and what is in them, to a
//  command buffer when that is committed: so the set may be taken from the queue, or the memory from the set, as soon as the commit has returned, though the command buffer still waits for an event. What
//  the processor wrote before is there for the GPU, and what the GPU wrote is there for the processor. (Apple says it of the queue's sets. Of memory that is taken out of a set it says that the GPU is
//  to need it no more: that it is there all the same is more than is promised.) And memory may come into a set that a command buffer in flight has: it is there for what runs after that. With the V3D in software that does not see the processor's caches: see tools/named.sh.
//
#import <dlfcn.h>
#import "anyv3d.h"
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <Metal/Metal.h>

enum { kNumbers = 4096 };

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> device = anyV3D();
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;"
            "struct Last { const device uint *from; device uint *to; }; struct Middle { const device Last *last; }; struct First { const device Middle *middle; };"
            "kernel void copies(constant First &f [[buffer(0)]], uint k [[thread_position_in_grid]]) { f.middle->last->to[k] = f.middle->last->from[k] + 1; }" options:nil error:&error];
        id<MTLComputePipelineState> copies = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"copies"] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (copies == nil || queue == nil) {
            printf("named: FAILED: %s\n", error == nil ? "no V3D" : error.description.UTF8String);
            return 1;
        }
        static const char *const ways[] = {"the queue has the set until the end", "the set is taken from the queue after the commit", "the buffers are taken from the queue's set after the commit",
                                           "the buffers are taken from the command buffer's set after the commit",
                                           "the buffers come into the queue's set after the commit, before the event", "the same, of a command buffer behind the one that waits"};
        unsigned wrong = 0;
        for (int way = 0; way < 6; way++) {
            @autoreleasepool {
                id<MTLBuffer> own[2];
                for (int k = 0; k < 2; k++) {
                    mach_vm_address_t pages = 0;
                    mach_vm_allocate(mach_task_self(), &pages, kNumbers * 4, VM_FLAGS_ANYWHERE);
                    own[k] = [device newBufferWithBytesNoCopy:(void *)pages length:kNumbers * 4 options:0 deallocator:nil];
                }
                const uint64_t last[2] = {own[0].gpuAddress, own[1].gpuAddress};
                id<MTLBuffer> second = [device newBufferWithBytes:last length:16 options:0];
                const uint64_t middle = second.gpuAddress;
                id<MTLBuffer> first = [device newBufferWithBytes:&middle length:8 options:0];
                const uint64_t to = first.gpuAddress;
                id<MTLResidencySet> set = [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
                const id<MTLAllocation> all[] = {first, second, own[0], own[1]};
                [set addAllocations:all count:way < 4 ? 4 : 2];
                [set commit];
                way != 3 ? [queue addResidencySet:set] : (void)0;
                id<MTLSharedEvent> event = [device newSharedEvent];
                id<MTLCommandBuffer> c = [queue commandBuffer];
                way == 3 ? [c useResidencySet:set] : (void)0;
                if (way == 5) {
                    id<MTLCommandBuffer> before = [queue commandBuffer];
                    [before encodeWaitForEvent:event value:1];
                    [before commit];
                } else {
                    [c encodeWaitForEvent:event value:1];
                }
                id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
                [e setComputePipelineState:copies];
                [e setBytes:&to length:8 atIndex:0];
                [e dispatchThreads:MTLSizeMake(kNumbers, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                [e endEncoding];
                uint32_t *const from = own[0].contents, *const result = own[1].contents;
                for (uint32_t k = 0; k < kNumbers; k++) {
                    from[k] = k * 7 + (uint32_t)way;
                    result[k] = 0;
                }
                [c commit];
                if (way == 1) {
                    [queue removeResidencySet:set];
                } else if (way >= 2) {
                    way < 4 ? [set removeAllAllocations] : [set addAllocations:all + 2 count:2];
                    [set commit];
                }
                way >= 4 ? usleep(20000) : 0; // the command buffer that waits runs by now
                event.signaledValue = 1;
                [c waitUntilCompleted];
                if (c.error != nil) {
                    wrong++;
                    printf("named: WRONG: %s: %s\n", ways[way], c.error.localizedDescription.UTF8String);
                }
                for (uint32_t k = 0; k < kNumbers && c.error == nil; k++) {
                    if (result[k] != k * 7 + (uint32_t)way + 1) {
                        wrong++;
                        printf("named: WRONG: %s: number %u is %u, not %u\n", ways[way], k, result[k], k * 7 + way + 1);
                        break;
                    }
                }
                way != 1 && way != 3 ? [queue removeResidencySet:set] : (void)0;
            }
        }
        printf("named: %s\n", wrong == 0 ? "ok" : "WRONG");
        return wrong != 0;
    }
}
