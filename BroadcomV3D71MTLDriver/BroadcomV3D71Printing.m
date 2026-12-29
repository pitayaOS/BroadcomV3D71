// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Printing.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Printing.h"
#import "BroadcomV3D71Memory.h"
#import "pipeline.h"
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>

/// The layout that Metal's log state (_MTLLogState) expects of its buffer: this, and then a ring of `size` less these 20 bytes
struct Ring {
    uint32_t size, level;
    _Atomic uint32_t end, start; // counted from the ring's first byte: where the next message goes, and where the first is that nobody has read
    _Atomic uint32_t lost;       // messages that had no room, ever
};
/// Before each message. The log's two names follow, unless `unnamed`, then the format, each with its nought, then the numbers
struct Message {
    uint32_t bytes, numbers; // with this; of the numbers
    uint32_t kind;           // an os_log_type_t
    uint8_t unnamed, ready;
    uint16_t zero;
};

static id ivarOf(id object, const char *name)
{
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    return ivar != NULL ? object_getIvar(object, ivar) : nil;
}

static NSInteger wholeOf(id object, const char *name)
{
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    return ivar != NULL ? *(NSInteger *)((char *)(__bridge void *)object + ivar_getOffset(ivar)) : 0;
}

BroadcomV3D71Memory *BroadcomV3D71NewLines(BroadcomV3D71Device *device, id<MTLLogState> state)
{
    id<MTLBuffer> buffer = ivarOf(state, "_logBuffer");
    if (buffer.contents == NULL || buffer.length < 1024) {
        return nil;
    }
    // (Metal takes up to 1 GiB. A line is shorter here than there, so that as many have room.) New memory, not what other jobs left: behind the last line
    // there have to be zeros.
    BroadcomV3D71Memory *lines = nil;
    for (NSUInteger length = MIN(buffer.length, 16u << 20) & ~(NSUInteger)15; lines == nil && length >= 1024; length = length / 4 & ~(NSUInteger)15) {
        lines = [BroadcomV3D71Memory memoryWithLength:length device:device];
        if (lines != nil) {
            const NSInteger least = wholeOf(state, "_logLevel");
            *(struct v3dc_log *)lines.contents = (struct v3dc_log){sizeof(struct v3dc_log), (uint32_t)length, least > 0 && least < 6 ? (uint32_t)least : 0, 0};
        }
    }
    return lines;
}

void BroadcomV3D71TellLines(id<MTLLogState> state, BroadcomV3D71Memory *lines, BroadcomV3D71Memory *code)
{
    struct v3dc_log *head = lines.contents;
    const struct v3dc_log left = *head;
    head->bytes = (uint32_t)lines.length; // (where the next dispatch stops: a function that found this place may have written there)
    if (left.used == sizeof(left) && left.lost == 0) {
        return;
    }
    // The memory is the program's too, as all is that its functions reach: the size that counts is the memory's own
    BroadcomV3D71PutLines(state, lines.contents, lines.length, code.contents, code.length, (uint32_t)code.gpuAddress);
    memset(head + 1, 0, MIN((NSUInteger)left.used, lines.length) - MIN(sizeof(left), (NSUInteger)left.used));
    head->used = sizeof(left);
    head->lost = 0;
}

static void putBytes(uint8_t *ring, uint32_t size, uint32_t *at, const void *bytes, uint32_t length)
{
    const uint32_t first = MIN(length, size - *at);
    memcpy(ring + *at, bytes, first);
    memcpy(ring, (const uint8_t *)bytes + first, length - first);
    *at = (*at + length) % size;
}

unsigned BroadcomV3D71PutLines(id<MTLLogState> state, const uint8_t *log, NSUInteger length, const uint8_t *code, NSUInteger codeLength, uint32_t address)
{
    id<MTLBuffer> buffer = ivarOf(state, "_logBuffer");
    struct Ring *ring = buffer.contents;
    struct v3dc_log head;
    if (ring == NULL || length < sizeof(head) || ring->size != buffer.length || ring->size < 1024) {
        return 0;
    }
    memcpy(&head, log, sizeof(head));
    uint8_t *bytes = (uint8_t *)(ring + 1);
    const uint32_t size = ring->size - (uint32_t)sizeof(*ring), used = (uint32_t)MIN(MIN(head.used, head.bytes), length);
    uint32_t lost = head.lost;
    unsigned lines = 0;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT; // command buffers of several queues may have one log
    os_unfair_lock_lock(&lock);
    uint32_t end = atomic_load(&ring->end);
    if (end >= size || atomic_load(&ring->start) >= size) { // a function's own stores came there: writing on would be somewhere else in the program's memory
        os_unfair_lock_unlock(&lock);
        return 0;
    }
    for (uint32_t at = sizeof(head); at + 4 <= used;) {
        uint32_t where;
        memcpy(&where, log + at, 4);
        struct v3dc_print print;
        if (where - address > codeLength || codeLength - (where - address) < sizeof(print)) {
            break; // where a line began that had no room; or, by the program's own stores, there is anything
        }
        memcpy(&print, code + (where - address), sizeof(print));
        const uint8_t *texts = code + (where - address) + sizeof(print);
        if (print.mark != V3DC_PRINT_MARK || print.bytes > used - at - 4 || print.text_bytes > codeLength - (where - address) - sizeof(print)
            || print.text_bytes == 0 || texts[print.text_bytes - 1] != 0) {
            break;
        }
        const struct Message message = {.bytes = (uint32_t)sizeof(message) + print.text_bytes + print.bytes, .numbers = print.bytes, .kind = print.kind,
                                        .unnamed = print.texts == 1, .ready = 1};
        const uint32_t start = atomic_load(&ring->start), waits = (end + size - start) % size;
        if (message.bytes < size - waits) { // (full to the last byte would be empty)
            putBytes(bytes, size, &end, &message, sizeof(message));
            putBytes(bytes, size, &end, texts, print.text_bytes);
            putBytes(bytes, size, &end, log + at + 4, print.bytes);
            atomic_store(&ring->end, end);
        } else {
            lost++;
        }
        lines++;
        at += 4 + (print.bytes + 3) / 4 * 4;
    }
    atomic_fetch_add(&ring->lost, lost); // Metal says how many in the system's log
    os_unfair_lock_unlock(&lock);
    return lines;
}
