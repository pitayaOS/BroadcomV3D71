// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Same.c
//  BroadcomV3D71MTLDriver
//
//  A small reader of LLVM's bitstream, written from the description of the format (llvm.org/docs/BitCodeFormat.html) and from what LLVM's own
//  reader takes a record for. It knows the records that Metal's compiler writes into a module without notes for debuggers. See the header.
//
//  One rule holds everywhere: what is not understood in full ends the reading (fail()), and the caller takes the bytes. After that the reader
//  stands at the end of its bits and gives zeros, so every loop ends.
//
#include "BroadcomV3D71Same.h"
#include <CommonCrypto/CommonDigest.h>
#include <stdlib.h>
#include <string.h>

enum { // blocks
    kBlockInfo = 0, kModule = 8, kAttributes = 9, kAttributeGroups = 10, kConstants = 11, kFunction = 12, kIdentification = 13, kSymbols = 14,
    kMetadata = 15, kAttachments = 16, kTypes = 17, kBundleTags = 21, kMetadataKinds = 22, kStrings = 23, kLinkerSymbols = 25, kScopes = 26,
    kBlocks = 32
};
enum { // records of a module, of types, of constants, of metadata
    kVersion = 1, kTriple = 2, kLayout = 3, kSection = 5, kGlobal = 7, kFunctionHead = 8, kSymbolsOffset = 13, kSourceName = 16,
    kTypeCount = 1, kVoid = 2, kFloat = 3, kDouble = 4, kLabel = 5, kOpaque = 6, kInteger = 7, kPointer = 8, kHalf = 10, kArray = 11, kVector = 12,
    kMetadataType = 16, kStruct = 18, kStructName = 19, kNamedStruct = 20, kFunctionType = 21, kToken = 22, kBrainFloat = 23, kOpaquePointer = 25,
    kSetType = 1, kNull = 2, kUndefined = 3, kNumber = 4, kWideNumber = 5, kFloatNumber = 6, kAggregate = 7, kText = 8, kCText = 9, kCast = 11,
    kPlace = 12, kPlaceInBounds = 20, kData = 22, kPoison = 26,
    kValue = 2, kNode = 3, kName = 4, kDistinctNode = 5, kNamedNode = 10, kAttachment = 11, kTexts = 35, kGlobalAttachment = 36, kIndexOffset = 38, kIndex = 39
};
enum { // limits: a module beyond one is taken by its bytes
    kMostBytes = 64 << 20, kMostOfRecord = 1 << 20, kMostWords = 1 << 21, kMostRows = 1 << 18, kMostAbbreviations = 192, kMostPieces = 1536, kMostRaw = 8,
    kDepth = 128
};
enum { kNone = UINT32_MAX, kBlockHere = 1 << 16 }; // the second and a block's number: no record's code is that high

enum Form { kLiteral, kFixed, kVariable, kArrayOf, kChar6, kBlob };
struct Piece {
    uint64_t value; // the literal, or how many bits
    enum Form form;
};
struct Abbreviation {
    uint16_t first, count; // among the pieces
};
/// The block that is being read
struct Scope {
    uint32_t block, width;     // bits of an abbreviation's number
    uint64_t begin, end;       // bits
    uint16_t shared, sharedCount; // the abbreviations that BLOCKINFO gives it
    uint16_t own, ownCount;       // and its own, which are the last in the list
};
struct Record {
    uint32_t code, count;
    uint32_t first; // among the words
};
struct Type {
    struct Record record;
    uint32_t name, nameCount; // of a struct, among the words
    uint32_t number;          // in the order in which they are told, or kNone
};
struct Constant {
    struct Record record;
    uint32_t type, number;
};
struct Rows {
    void *rows;
    uint32_t count, room;
};

struct Reader {
    const uint8_t *bytes;
    uint64_t at, bits; // where it is, and how many there are
    bool bad;

    struct Piece pieces[kMostPieces];
    struct Abbreviation abbreviations[kMostAbbreviations];
    uint16_t pieceCount, abbreviationCount;
    struct Abbreviation given[kBlocks]; // by BLOCKINFO: which of the abbreviations are a block's
    bool informed;

    // the last record
    uint32_t code, count;
    uint64_t *numbers;
    uint32_t room;
    const uint8_t *blob;
    uint32_t blobBytes;

    // what the module says, kept until it is told
    uint64_t *words;
    uint32_t wordCount, wordRoom;
    struct Rows heads, types, constants, metadata, groups, bodies; // struct Record, Type, Constant, Record, Record, Scope
    struct Scope raw[kMostRaw];
    uint32_t rawCount;
    const uint8_t *strings; // the block of names
    uint32_t stringBytes;
    uint32_t globals, moduleValues, moduleConstants; // values: first the globals, then the constants
    uint32_t arguments, functionConstants, next;     // of the function that is being told: then its arguments, its constants, its instructions
    bool inside;
    uint32_t typesTold, constantsTold, functionConstantsTold;

    // what is left out
    const uint8_t *texts, *letters; // of the metadata's strings: their lengths, their letters
    uint32_t textCount, textBytes, letterBytes;
    uint32_t *textEnds;
    uint32_t sdk, sdkType; // the constant of "SDK Version" and its type, or kNone
    uint8_t *marks;        // of each of the metadata: enum Mark
    uint32_t noteCount;    // how many there are
    bool elsewhere;        // something else refers to what is left out

    CC_SHA256_CTX sum;
    uint32_t held;
    uint8_t hold[4096];
};

/// Of the metadata: a string that is left out; the node of "SDK Version" and its value; that of a library's digest, and a list of
/// such nodes; the node of a string of kLists, plus the list's number
enum Mark { kPlain, kLeftText, kFlagNode, kFlagValue, kDigestNode, kDigestList, kLeftNode };

/// The lists of metadata whose strings are left out, and how each has to begin
static const struct {
    const char *name, *begins;
} kLists[] = {{"llvm.ident", "Apple metal version "}, {"air.source_file_name", "/"}};
enum { kListCount = sizeof(kLists) / sizeof(kLists[0]) };

static void fail(struct Reader *r)
{
    r->bad = true;
    r->at = r->bits;
}

#pragma mark Bits

/// The next bits, 57 at least: seven bytes and more may be read behind the end, where this copy of the module has zeros
static inline uint64_t ahead(const struct Reader *r)
{
    uint64_t word;
    memcpy(&word, r->bytes + (r->at >> 3), sizeof(word));
    return word >> (r->at & 7);
}

static inline uint64_t fixed(struct Reader *r, uint32_t width) // (at most 32 bits)
{
    if (width > r->bits - r->at) {
        fail(r);
        return 0;
    }
    const uint64_t word = ahead(r) & ((1ull << width) - 1);
    r->at += width;
    return word;
}

/// Numbers of the same width, as many as each look at the bits gives
static void fixedNumbers(struct Reader *r, uint32_t width, uint64_t *to, uint64_t count)
{
    const uint64_t mask = (1ull << width) - 1, most = 57 / width;
    if (count > (r->bits - r->at) / width) {
        fail(r);
        return;
    }
    while (count != 0) {
        const uint64_t now = count < most ? count : most;
        uint64_t word = ahead(r);
        for (uint64_t i = 0; i < now; i++) {
            *to++ = word & mask;
            word >>= width;
        }
        r->at += now * width;
        count -= now;
    }
}

static uint64_t longer(struct Reader *r, uint32_t width)
{
    const uint64_t more = 1ull << (width - 1);
    uint64_t word = ahead(r), value = 0;
    uint32_t used = 0;
    for (uint32_t shift = 0;; shift += width - 1) {
        const uint64_t part = word & (more - 1);
        if (shift + width > 64 && (shift > 63 || (part << shift) >> shift != part)) {
            fail(r);
            return 0;
        }
        value |= part << shift;
        used += width;
        if ((word & more) == 0) {
            break;
        }
        word >>= width;
        if (used + width > 57) {
            if (used > r->bits - r->at) {
                break;
            }
            r->at += used;
            used = 0;
            word = ahead(r);
        }
    }
    if (used > r->bits - r->at) {
        fail(r);
        return 0;
    }
    r->at += used;
    return value;
}

/// A number of a variable number of bits: pieces of so many, whose last bit says whether another one follows
static inline uint64_t variable(struct Reader *r, uint32_t width)
{
    const uint64_t more = 1ull << (width - 1), word = ahead(r);
    if ((word & more) != 0 || width > r->bits - r->at) {
        return longer(r, width);
    }
    r->at += width;
    return word & (more - 1);
}

static void align(struct Reader *r)
{
    const uint64_t to = (r->at + 31) & ~31ull;
    if (to > r->bits) {
        fail(r);
    } else {
        r->at = to;
    }
}

/// Room for one more row
static void *row(struct Reader *r, struct Rows *list, size_t size)
{
    if (list->count == list->room) {
        const uint32_t room = list->room != 0 ? 2 * list->room : 64;
        void *rows = room <= kMostRows ? realloc(list->rows, room * size) : NULL;
        if (rows == NULL) {
            fail(r);
            return NULL;
        }
        list->rows = rows;
        list->room = room;
    }
    return (uint8_t *)list->rows + size * list->count++;
}

static bool roomFor(struct Reader *r, uint64_t numbers)
{
    if (numbers <= r->room) {
        return true;
    }
    uint64_t room = r->room != 0 ? r->room : 256;
    while (room < numbers) {
        room *= 2;
    }
    uint64_t *more = numbers <= kMostOfRecord ? realloc(r->numbers, room * sizeof(*more)) : NULL;
    if (more == NULL) {
        fail(r);
        return false;
    }
    r->numbers = more;
    r->room = (uint32_t)room;
    return true;
}

#pragma mark Blocks and records

static void defineAbbreviation(struct Reader *r)
{
    const uint64_t count = variable(r, 5);
    if (count == 0 || count > (uint64_t)(kMostPieces - r->pieceCount) || r->abbreviationCount == kMostAbbreviations) {
        fail(r);
        return;
    }
    struct Piece *p = &r->pieces[r->pieceCount];
    for (uint64_t i = 0; i < count && !r->bad; i++) {
        if (fixed(r, 1) != 0) {
            p[i] = (struct Piece){.form = kLiteral, .value = variable(r, 8)};
            continue;
        }
        const enum Form form = (enum Form)fixed(r, 3);
        const uint64_t width = form == kFixed || form == kVariable ? variable(r, 5) : 0;
        // An array has the form of its elements after it and ends the abbreviation with that, and so does a blob. (No width at all would let an array
        // of any length come out of no bits)
        const bool right = form == kFixed ? width >= 1 && width <= 32 : form == kVariable ? width >= 2 && width <= 32
            : form == kArrayOf ? i != 0 && i + 2 == count : form == kChar6 ? true : form == kBlob && i != 0 && i + 1 == count;
        const bool element = i != 0 && p[i - 1].form == kArrayOf;
        if (!right || (element && form == kBlob)) {
            fail(r);
            return;
        }
        p[i] = (struct Piece){.form = form, .value = width};
    }
    if (count >= 2 && p[count - 2].form == kArrayOf && p[count - 1].form == kLiteral) {
        fail(r); // (the same)
    }
    r->abbreviations[r->abbreviationCount++] = (struct Abbreviation){r->pieceCount, (uint16_t)count};
    r->pieceCount += (uint16_t)count;
}

static inline uint64_t scalar(struct Reader *r, const struct Piece *p)
{
    static const char letters[65] = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._";
    switch (p->form) {
    case kLiteral:
        return p->value;
    case kFixed:
        return fixed(r, (uint32_t)p->value);
    case kVariable:
        return variable(r, (uint32_t)p->value);
    case kChar6:
        return (uint8_t)letters[fixed(r, 6)];
    default:
        fail(r);
        return 0;
    }
}

/// The head of a block, after its abbreviation. The reader is at its first bit then
static struct Scope enter(struct Reader *r, uint64_t end)
{
    struct Scope s = {0};
    const uint64_t block = variable(r, 8), width = variable(r, 4);
    align(r);
    const uint64_t words = fixed(r, 32);
    if (r->bad || block >= kBlocks || width < 2 || width > 32 || r->at > end || words * 32 > end - r->at) {
        fail(r);
        return s;
    }
    s.block = (uint32_t)block;
    s.width = (uint32_t)width;
    s.begin = r->at;
    s.end = r->at + words * 32;
    return s;
}

/// To read a block that enter() has given
static void begin(struct Reader *r, struct Scope *s)
{
    r->at = s->begin;
    s->shared = r->given[s->block].first;
    s->sharedCount = r->given[s->block].count;
    s->own = r->abbreviationCount;
    s->ownCount = 0;
}

static void leave(struct Reader *r, struct Scope *s)
{
    if (s->ownCount != 0) { // the pieces of its own abbreviations are the last ones
        r->pieceCount = r->abbreviations[s->own].first;
        r->abbreviationCount = s->own;
    }
    align(r);
    if (r->at != s->end) {
        fail(r);
    }
}

enum Entry { kEnd, kBlock, kRecord };

/// The next thing in a block: its end, a block in it (whose head is still to be read), or a record in r->code, count and numbers. kEnd after a failure
static enum Entry following(struct Reader *r, struct Scope *s)
{
    for (;;) {
        const uint64_t id = fixed(r, s->width);
        if (r->bad || r->at > s->end) {
            fail(r);
            return kEnd;
        }
        if (id == 0) {
            leave(r, s);
            return kEnd;
        }
        if (id == 1) {
            return kBlock;
        }
        if (id == 2) {
            defineAbbreviation(r);
            s->ownCount++;
            continue;
        }
        r->blob = NULL;
        r->blobBytes = 0;
        if (id == 3) {
            const uint64_t code = variable(r, 6), count = variable(r, 6);
            if (code > UINT16_MAX || count > (s->end - r->at) / 6 || !roomFor(r, count)) {
                fail(r);
                return kEnd;
            }
            r->code = (uint32_t)code;
            r->count = (uint32_t)count;
            for (uint64_t i = 0; i < count; i++) {
                r->numbers[i] = variable(r, 6);
            }
            return r->bad ? kEnd : kRecord;
        }
        const uint64_t k = id - 4;
        if (k >= (uint64_t)s->sharedCount + s->ownCount) {
            fail(r);
            return kEnd;
        }
        const struct Abbreviation a = r->abbreviations[k < s->sharedCount ? s->shared + k : s->own + (k - s->sharedCount)];
        const struct Piece *p = &r->pieces[a.first];
        const uint64_t code = scalar(r, p);
        if (code > UINT16_MAX || !roomFor(r, a.count)) {
            fail(r);
            return kEnd;
        }
        r->code = (uint32_t)code;
        uint32_t count = 0;
        for (uint32_t i = 1; i < a.count; i++) {
            if (p[i].form == kArrayOf) {
                const uint64_t elements = variable(r, 6);
                if (elements > s->end - r->at || !roomFor(r, count + elements)) { // (each has a bit at least)
                    fail(r);
                    return kEnd;
                }
                uint64_t *const to = r->numbers + count;
                count += (uint32_t)elements;
                if (p[i + 1].form == kFixed) {
                    fixedNumbers(r, (uint32_t)p[i + 1].value, to, elements);
                } else {
                    for (uint64_t e = 0; e < elements; e++) {
                        to[e] = scalar(r, &p[i + 1]);
                    }
                }
                break;
            }
            if (p[i].form == kBlob) {
                const uint64_t length = variable(r, 6);
                align(r);
                if (r->bad || length * 8 > r->bits - r->at || length > kMostBytes) {
                    fail(r);
                    return kEnd;
                }
                r->blob = r->bytes + (r->at >> 3);
                r->blobBytes = (uint32_t)length;
                r->at += length * 8;
                align(r);
                break;
            }
            r->numbers[count++] = scalar(r, &p[i]);
        }
        r->count = count;
        if (r->bad || r->at > s->end) {
            fail(r);
            return kEnd;
        }
        return kRecord;
    }
}

/// The last record, kept
static struct Record keep(struct Reader *r)
{
    struct Record record = {.code = r->code, .count = r->count, .first = r->wordCount};
    if (r->count > r->wordRoom - r->wordCount) {
        uint64_t room = r->wordRoom != 0 ? r->wordRoom : 4096;
        while (room < (uint64_t)r->wordCount + r->count) {
            room *= 2;
        }
        uint64_t *more = room <= kMostWords ? realloc(r->words, room * sizeof(*more)) : NULL;
        if (more == NULL) {
            fail(r);
            record.count = 0;
            return record;
        }
        r->words = more;
        r->wordRoom = (uint32_t)room;
    }
    if (r->count != 0) {
        memcpy(r->words + r->wordCount, r->numbers, r->count * sizeof(uint64_t));
        r->wordCount += r->count;
    }
    return record;
}

#pragma mark Telling

static void flush(struct Reader *r)
{
    CC_SHA256_Update(&r->sum, r->hold, r->held);
    r->held = 0;
}

/// A number, in as many bytes as it needs: whoever read them in order could tell where each ends
static inline void tell(struct Reader *r, uint64_t number)
{
    if (r->held > sizeof(r->hold) - 10) {
        flush(r);
    }
    uint32_t held = r->held;
    while (number > 127) {
        r->hold[held++] = (uint8_t)(number | 128);
        number >>= 7;
    }
    r->hold[held++] = (uint8_t)number;
    r->held = held;
}

static void tellBytes(struct Reader *r, const uint8_t *bytes, size_t count)
{
    if (count > sizeof(r->hold) - r->held) {
        flush(r);
        if (count > sizeof(r->hold)) {
            CC_SHA256_Update(&r->sum, bytes, (CC_LONG)count);
            return;
        }
    }
    memcpy(r->hold + r->held, bytes, count);
    r->held += (uint32_t)count;
}

static void tellNumbers(struct Reader *r, const uint64_t *numbers, uint32_t count)
{
    uint32_t i = 0;
    while (i < count) { // letters mostly
        if (r->held > sizeof(r->hold) - 10) {
            flush(r);
        }
        uint32_t held = r->held;
        for (; i < count && numbers[i] < 128 && held < sizeof(r->hold); i++) {
            r->hold[held++] = (uint8_t)numbers[i];
        }
        r->held = held;
        if (i < count && numbers[i] > 127) {
            tell(r, numbers[i++]);
        }
    }
}

static struct Type *typeAt(struct Reader *r, uint64_t type)
{
    if (type >= r->types.count) {
        fail(r);
        return NULL;
    }
    return (struct Type *)r->types.rows + type;
}

/// A type by its number. One that is told for the first time has the next number, and what it is follows
static void tellType(struct Reader *r, uint64_t type, uint32_t depth)
{
    struct Type *t = typeAt(r, type);
    if (t == NULL) {
        return;
    }
    if (t->number != kNone) {
        tell(r, t->number);
        return;
    }
    if (depth == kDepth) {
        fail(r);
        return;
    }
    tell(r, t->number = r->typesTold++);
    const struct Record *record = &t->record;
    const uint64_t *n = r->words + record->first;
    tell(r, record->code);
    tell(r, record->count);
    uint32_t first = record->count, last = record->count; // which of the numbers are types
    switch (record->code) { // (readTypes() has let no other through, and none that is too short)
    case kPointer:
        first = 0;
        last = 1;
        break;
    case kArray:
    case kVector:
        first = 1;
        last = 2;
        break;
    case kNamedStruct:
    case kOpaque:
        tell(r, t->nameCount);
        tellNumbers(r, r->words + t->name, t->nameCount);
        first = record->code == kOpaque ? record->count : 1;
        break;
    case kStruct:
    case kFunctionType:
        first = 1;
        break;
    default:
        break;
    }
    for (uint32_t i = 0; i < record->count && !r->bad; i++) {
        if (i >= first && i < last) {
            tellType(r, n[i], depth + 1);
        } else {
            tell(r, n[i]);
        }
    }
}

/// A value by its place among all: a global; a constant of the module or the function, told where it is met first; an argument or what an instruction gives
static void tellValue(struct Reader *r, uint64_t value, uint32_t depth)
{
    enum { kGlobalValue, kModuleConstant, kFunctionConstant, kOther };
    if (value < r->globals) {
        tell(r, value << 2 | kGlobalValue);
        return;
    }
    const bool ofModule = value < r->moduleValues;
    if ((!ofModule && !r->inside) || value > UINT32_MAX || depth == kDepth) {
        fail(r);
        return;
    }
    const uint32_t constants = r->moduleValues + r->arguments, others = constants + r->functionConstants;
    if (!ofModule && (value < constants || value >= others)) {
        tell(r, (value < constants ? value - r->moduleValues : value - others + r->arguments) << 2 | kOther);
        return;
    }
    struct Constant *c = (struct Constant *)r->constants.rows + (ofModule ? value - r->globals : r->moduleConstants + (value - constants));
    const uint32_t kind = ofModule ? kModuleConstant : kFunctionConstant;
    if (c->number != kNone) {
        tell(r, (uint64_t)c->number << 2 | kind);
        return;
    }
    c->number = ofModule ? r->constantsTold++ : r->functionConstantsTold++;
    tell(r, (uint64_t)c->number << 2 | kind);
    const struct Record *record = &c->record;
    const uint64_t *n = r->words + record->first;
    const uint32_t count = record->count, limit = ofModule ? r->moduleValues : others; // (one of the module's knows nothing of a function's)
    tellType(r, c->type, 0);
    tell(r, record->code);
    tell(r, count);
#define VALUE(x) ((x) < limit ? tellValue(r, (x), depth + 1) : fail(r))
    switch (record->code) {
    case kNull:
    case kUndefined:
    case kPoison:
    case kNumber:
    case kWideNumber:
    case kFloatNumber:
    case kText:
    case kCText:
    case kData:
        tellNumbers(r, n, count);
        break;
    case kAggregate:
        for (uint32_t i = 0; i < count && !r->bad; i++) {
            VALUE(n[i]);
        }
        break;
    case kCast: // which, of what type, of what
        if (count < 3) {
            fail(r);
            break;
        }
        tell(r, n[0]);
        tellType(r, n[1], 0);
        VALUE(n[2]);
        tellNumbers(r, n + 3, count - 3);
        break;
    case kPlace: // of what type, if their number is odd; then each with its type before it
    case kPlaceInBounds:
        if (count < 2) {
            fail(r);
            break;
        }
        if (count % 2 != 0) {
            tellType(r, n[0], 0);
        }
        for (uint32_t i = count % 2; i < count && !r->bad; i += 2) {
            tellType(r, n[i], 0);
            VALUE(n[i + 1]);
        }
        break;
    default:
        fail(r);
    }
#undef VALUE
}

/// Something refers to one of the metadata: is it one that is left out?
static void refer(struct Reader *r, uint64_t note)
{
    r->elsewhere |= note < r->noteCount && r->marks[note] != kPlain;
}

/// One of the metadata by its number, which is the same for each macOS
static void tellNote(struct Reader *r, uint64_t note)
{
    refer(r, note);
    tell(r, note);
}

static void tellName(struct Reader *r, uint64_t at, uint64_t length)
{
    if (length != 0 && (at > r->stringBytes || length > r->stringBytes - at)) {
        fail(r);
        return;
    }
    tell(r, length);
    if (length != 0) {
        tellBytes(r, r->strings + at, length);
    }
}

#pragma mark The tables of a module

/// BLOCKINFO: abbreviations for the blocks that come. Each block's stand together
static void readInfo(struct Reader *r, struct Scope s)
{
    begin(r, &s);
    if (r->informed) {
        fail(r);
        return;
    }
    r->informed = true;
    uint32_t block = kNone;
    for (;;) {
        const uint64_t id = fixed(r, s.width);
        if (r->bad || r->at > s.end) {
            fail(r);
            return;
        }
        if (id == 0) {
            leave(r, &s); // (which has no abbreviations of its own: these stay)
            return;
        }
        if (id == 2 && block != kNone) {
            defineAbbreviation(r);
            r->given[block].count++;
        } else if (id == 3 && variable(r, 6) == 1 && variable(r, 6) == 1) { // from here on for that block
            const uint64_t of = variable(r, 6);
            if (of >= kBlocks || r->given[of].count != 0) {
                fail(r);
                return;
            }
            block = (uint32_t)of;
            r->given[block].first = r->abbreviationCount;
        } else {
            fail(r);
            return;
        }
    }
}

static void readTypes(struct Reader *r, struct Scope s)
{
    begin(r, &s);
    uint64_t said = 0;
    bool named = false;
    struct Record name = {0};
    for (enum Entry e; (e = following(r, &s)) != kEnd;) {
        const uint32_t count = r->count;
        bool right = e == kRecord && r->blob == NULL;
        switch (right ? r->code : 0) {
        case kTypeCount:
            right = right && count == 1 && r->types.count == 0;
            said = right ? r->numbers[0] : 0;
            break;
        case kStructName:
            right = right && !named;
            name = keep(r);
            named = true;
            break;
        case kVoid: case kFloat: case kDouble: case kLabel: case kHalf: case kMetadataType: case kToken: case kBrainFloat:
        case kInteger: case kPointer: case kOpaquePointer: case kArray: case kVector: case kStruct: case kNamedStruct: case kOpaque: case kFunctionType: {
            const uint32_t least = r->code == kArray || r->code == kVector || r->code == kFunctionType ? 2
                : r->code == kInteger || r->code == kPointer || r->code == kOpaquePointer || r->code == kStruct || r->code == kNamedStruct ? 1 : 0;
            struct Type *t = right && count >= least ? row(r, &r->types, sizeof(*t)) : NULL;
            if (t == NULL) {
                right = false;
                break;
            }
            const bool takes = r->code == kNamedStruct || r->code == kOpaque;
            *t = (struct Type){.record = keep(r), .number = kNone, .name = takes ? name.first : 0, .nameCount = takes && named ? name.count : 0};
            named = named && !takes;
            break;
        }
        default:
            right = false;
        }
        if (!right) {
            fail(r);
            return;
        }
    }
    if (named || said != r->types.count) {
        fail(r);
    }
}

/// The constants of the module or of a function, behind those that are there
static void readConstants(struct Reader *r, struct Scope s)
{
    begin(r, &s);
    uint64_t type = kNone;
    for (enum Entry e; (e = following(r, &s)) != kEnd;) {
        if (e != kRecord || r->blob != NULL || (r->code == kSetType && r->count != 1) || (r->code != kSetType && type == kNone)) {
            fail(r);
            return;
        }
        if (r->code == kSetType) {
            type = r->numbers[0];
            if (type >= r->types.count) {
                fail(r);
                return;
            }
            continue;
        }
        struct Constant *c = row(r, &r->constants, sizeof(*c));
        if (c != NULL) {
            *c = (struct Constant){.record = keep(r), .type = (uint32_t)type, .number = kNone};
        }
    }
}

/// Records that are told later, in their order
static void readRecords(struct Reader *r, struct Scope s, struct Rows *into)
{
    begin(r, &s);
    for (enum Entry e; (e = following(r, &s)) != kEnd;) {
        const bool texts = e == kRecord && into == &r->metadata && r->code == kTexts;
        if (e != kRecord || texts != (r->blob != NULL) || (texts && r->texts != NULL)) {
            fail(r);
            return;
        }
        if (texts) { // their number and where the letters begin; the lengths are before that
            if (r->count != 2 || r->numbers[1] > r->blobBytes || r->numbers[0] > r->numbers[1] * 8 / 6 || r->numbers[0] > kMostRows) {
                fail(r);
                return;
            }
            r->texts = r->blob;
            r->textCount = (uint32_t)r->numbers[0];
            r->textBytes = (uint32_t)r->numbers[1];
            r->letters = r->blob + r->textBytes;
            r->letterBytes = r->blobBytes - r->textBytes;
        }
        struct Record *record = row(r, into, sizeof(*record));
        if (record != NULL) {
            *record = keep(r);
        }
    }
}

static uint32_t wordAt(uint64_t bit)
{
    return bit % 32 == 0 && bit / 32 < UINT32_MAX ? (uint32_t)(bit / 32) : kNone;
}

/// All of the module but its functions' bodies, whose places are kept
static void readModule(struct Reader *r, struct Scope s)
{
    begin(r, &s);
    uint32_t seen = 0, version = 0, offset = kNone, symbolsAt = kNone;
    struct Scope symbols = {0};
    struct Rows places = {0}; // of the bodies' heads
    for (enum Entry e; (e = following(r, &s)) != kEnd;) {
        if (e == kBlock) {
            const uint32_t place = wordAt(r->at - s.width);
            const struct Scope b = enter(r, s.end);
            const bool body = b.block == kFunction, late = (seen & 1u << kFunction) != 0;
            // Each comes once but for the bodies, and after these comes nothing but the table that says where they are
            if (r->bad || (!body && (seen & 1u << b.block) != 0) || (late && !body && b.block != kSymbols) || (body && (seen & 1u << kSymbols) != 0)
                || (b.block == kBlockInfo && seen != 0)) {
                fail(r);
                break;
            }
            seen |= 1u << b.block;
            if (!body) { // its place among the records counts: LLVM's reader knows of a block only what it has met before
                struct Record *head = row(r, &r->heads, sizeof(*head));
                if (head != NULL) {
                    *head = (struct Record){.code = kBlockHere + b.block};
                }
            }
            switch (b.block) {
            case kBlockInfo:
                if (s.ownCount != 0) {
                    fail(r);
                }
                readInfo(r, b);
                s.own = r->abbreviationCount; // (the module's own come after these)
                break;
            case kTypes:
                readTypes(r, b);
                break;
            case kConstants:
                readConstants(r, b);
                break;
            case kMetadata:
                readRecords(r, b, &r->metadata);
                break;
            case kAttributeGroups:
                readRecords(r, b, &r->groups);
                break;
            case kFunction: {
                struct Scope *body = row(r, &r->bodies, sizeof(*body));
                uint32_t *at = row(r, &places, sizeof(*at));
                if (body != NULL && at != NULL) {
                    *body = b;
                    *at = place;
                }
                break;
            }
            case kSymbols:
                symbols = b;
                symbolsAt = place;
                break;
            case kAttributes:
            case kBundleTags:
            case kMetadataKinds:
            case kScopes:
                // Nothing in these refers to a type or a value, and a block begins and ends at a multiple of 32 bits: they are the same bytes wherever they stand
                if (r->given[b.block].count != 0 || r->rawCount == kMostRaw) {
                    fail(r);
                } else {
                    r->raw[r->rawCount++] = b;
                }
                break;
            default:
                fail(r);
            }
            if (!r->bad) {
                r->at = b.end;
            }
            continue;
        }
        bool right = r->blob == NULL && (seen & 1u << kFunction) == 0;
        switch (r->code) {
        case kVersion:
            right = right && version == 0 && r->count == 1 && r->numbers[0] == 2; // the strings apart, and values counted backwards
            version = 2;
            break;
        case kSymbolsOffset:
            right = right && offset == kNone && r->count == 1 && r->numbers[0] < kNone;
            offset = right ? (uint32_t)r->numbers[0] : 0;
            break;
        case kGlobal:
        case kFunctionHead:
            right = right && (seen & 1u << kConstants) == 0 && version == 2; // (constants are counted after them)
            r->globals++;
            break;
        case kTriple:
        case kLayout:
        case kSection:
        case kSourceName:
            break;
        default:
            right = false;
        }
        if (right && r->code != kSymbolsOffset) {
            struct Record *head = row(r, &r->heads, sizeof(*head));
            if (head != NULL) {
                *head = keep(r);
            }
        }
        if (!right) {
            fail(r);
            break;
        }
    }
    r->moduleConstants = r->constants.count;
    r->moduleValues = r->globals + r->moduleConstants;
    // The table says of each function that has a body where that is. LLVM's reader goes by it: so it has to say what the order says
    if (!r->bad && (version != 2 || offset != symbolsAt)) {
        fail(r);
    }
    uint32_t bodies = 0;
    if (!r->bad && symbolsAt != kNone) {
        const uint64_t end = r->at;
        const struct Record *heads = r->heads.rows;
        uint32_t value = 0, h = 0;
        begin(r, &symbols);
        for (enum Entry e; (e = following(r, &symbols)) != kEnd;) {
            for (; h < r->heads.count; h++) {
                if (heads[h].code == kFunctionHead && heads[h].count > 4 && r->words[heads[h].first + 4] == 0) {
                    break;
                }
                value += heads[h].code == kFunctionHead || heads[h].code == kGlobal;
            }
            if (e != kRecord || r->code != 3 || r->count != 2 || h == r->heads.count || bodies == r->bodies.count || r->numbers[0] != value
                || r->numbers[1] != ((uint32_t *)places.rows)[bodies]) {
                fail(r);
                break;
            }
            bodies++;
            h++;
            value++;
        }
        if (!r->bad) {
            r->at = end;
        }
    }
    uint32_t defined = 0;
    for (uint32_t h = 0; h < r->heads.count && !r->bad; h++) {
        const struct Record *head = (struct Record *)r->heads.rows + h;
        defined += head->code == kFunctionHead && head->count > 4 && r->words[head->first + 4] == 0;
    }
    if (bodies != r->bodies.count || bodies != defined) {
        fail(r);
    }
    free(places.rows);
}

#pragma mark What is left out

/// Where each string of the metadata ends among the letters
static void measureTexts(struct Reader *r)
{
    if (r->textCount == 0) {
        return;
    }
    r->textEnds = malloc((size_t)r->textCount * sizeof(uint32_t));
    if (r->textEnds == NULL) {
        fail(r);
        return;
    }
    // The lengths are bits again, of their own
    const uint8_t *const bytes = r->bytes;
    const uint64_t bits = r->bits;
    r->bytes = r->texts;
    r->bits = (uint64_t)r->textBytes * 8;
    r->at = 0;
    uint64_t end = 0;
    for (uint32_t i = 0; i < r->textCount && !r->bad; i++) {
        const uint64_t length = variable(r, 6);
        if (length > r->letterBytes - end) {
            fail(r);
            break;
        }
        r->textEnds[i] = (uint32_t)(end += length);
    }
    r->bytes = bytes;
    r->bits = r->at = bits;
    if (end != r->letterBytes) {
        fail(r);
    }
}

static bool textIs(const struct Reader *r, uint64_t text, const char *what, bool whole)
{
    const size_t length = strlen(what);
    if (text >= r->textCount) {
        return false;
    }
    const uint32_t from = text != 0 ? r->textEnds[text - 1] : 0, count = r->textEnds[text] - from;
    return (whole ? count == length : count > length) && memcmp(r->letters + from, what, length) == 0;
}

/// "0123...CDEF": 32 bytes as Metal writes them
static bool isDigest(const struct Reader *r, uint64_t text)
{
    if (text >= r->textCount) {
        return false;
    }
    const uint32_t from = text != 0 ? r->textEnds[text - 1] : 0;
    bool is = r->textEnds[text] - from == 64;
    for (uint32_t i = 0; i < 64 && is; i++) {
        const uint8_t c = r->letters[from + i];
        is = (c >= '0' && c <= '9') || (c >= 'A' && c <= 'F');
    }
    return is;
}

/// The words of a record as letters
static bool wordsAre(const struct Reader *r, const struct Record *record, const char *what)
{
    const size_t length = strlen(what);
    bool same = record->count == length;
    for (size_t i = 0; i < length && same; i++) {
        same = r->words[record->first + i] == (uint8_t)what[i];
    }
    return same;
}

/// Which of the metadata define one of their own number. The strings have the first numbers
static bool isNumbered(uint32_t code)
{
    return code == kValue || code == kNode || code == kDistinctNode;
}

/// Which of kLists it is, or none
static uint32_t listOf(const struct Reader *r, const struct Record *name)
{
    for (uint32_t k = 0; k < kListCount; k++) {
        if (wordsAre(r, name, kLists[k].name)) {
            return k;
        }
    }
    return kNone;
}

/// What is left out, if it is where Metal's compiler has it. If not, it counts as anything else does
static void findVersions(struct Reader *r)
{
    const struct Record *all = r->metadata.rows;
    const uint32_t count = r->metadata.count;
    r->sdk = r->sdkType = kNone;
    uint32_t *numbered = malloc(((size_t)count + 1) * sizeof(*numbered)), numberedCount = 0; // the records that have the numbers after the strings'
    if (numbered == NULL) {
        fail(r);
        return;
    }
    for (uint32_t i = 0; i < count; i++) {
        if (isNumbered(all[i].code)) {
            numbered[numberedCount++] = i;
        }
        if (all[i].code == kTexts && numberedCount != 0) {
            fail(r);
        }
    }
    r->noteCount = r->textCount + numberedCount;
    r->marks = calloc((size_t)r->noteCount + 1, 1);
    if (r->marks == NULL) {
        fail(r);
    }
    for (uint32_t i = 0; i < numberedCount && !r->bad; i++) { // !{!"air.module_signature", !"<the digest>"}
        const struct Record *node = &all[numbered[i]];
        const uint64_t *n = r->words + node->first;
        if (node->code == kNode && node->count == 2 && n[0] != 0 && n[1] != 0 && textIs(r, n[0] - 1, "air.module_signature", true) && isDigest(r, n[1] - 1)) {
            r->marks[r->textCount + i] = kDigestNode;
            r->marks[n[1] - 1] = kLeftText;
        }
    }
    for (uint32_t i = 0; i < numberedCount && !r->bad; i++) { // the first !{!"air.stitching_modules_signature", <what was made of them>, !{<such nodes>}}
        const struct Record *node = &all[numbered[i]];
        const uint64_t *n = r->words + node->first;
        if (node->code == kNode && node->count == 3 && n[0] != 0 && n[2] > r->textCount && n[2] - 1 < r->noteCount
            && textIs(r, n[0] - 1, "air.stitching_modules_signature", true)) {
            const struct Record *list = &all[numbered[n[2] - 1 - r->textCount]];
            bool is = list->code == kNode && list->count != 0;
            for (uint32_t k = 0; k < list->count && is; k++) {
                const uint64_t one = r->words[list->first + k];
                is = one != 0 && one - 1 < r->noteCount && r->marks[one - 1] == kDigestNode;
            }
            if (is) {
                r->marks[n[2] - 1] = kDigestList;
            }
            break; // (one list, or a module of many such nodes would take long)
        }
    }
#define NOTE(number) ((number) >= r->textCount && (number) < r->noteCount ? &all[numbered[(number) - r->textCount]] : NULL)
    uint32_t flags = 0, flag = kNone, value = kNone;
    for (uint32_t i = 0; i + 1 < count && !r->bad; i++) {
        if (all[i].code != kName || all[i + 1].code != kNamedNode) {
            continue;
        }
        const bool isFlags = wordsAre(r, &all[i], "llvm.module.flags");
        const uint32_t list = listOf(r, &all[i]);
        for (uint32_t k = 0; k < all[i + 1].count && (isFlags || list != kNone); k++) {
            const uint64_t number = r->words[all[i + 1].first + k];
            const struct Record *node = NOTE(number);
            if (node == NULL || node->code != kNode) {
                continue;
            }
            const uint64_t *n = r->words + node->first;
            if (list != kNone && node->count == 1 && n[0] != 0 && textIs(r, n[0] - 1, kLists[list].begins, false)) {
                r->marks[number] = (uint8_t)(kLeftNode + list);
                r->marks[n[0] - 1] = kLeftText;
            }
            if (isFlags && node->count == 3 && n[1] != 0 && n[2] != 0 && textIs(r, n[1] - 1, "SDK Version", true)) {
                flags++;
                const struct Record *note = NOTE(n[2] - 1);
                const uint64_t *v = note != NULL && note->code == kValue && note->count == 2 ? r->words + note->first : NULL;
                const struct Constant *c = v != NULL && v[1] >= r->globals && v[1] < r->moduleValues ? (struct Constant *)r->constants.rows + (v[1] - r->globals) : NULL;
                const struct Type *t = c != NULL && c->type == v[0] ? (struct Type *)r->types.rows + c->type : NULL; // (readConstants() has looked)
                const uint64_t *of = t != NULL && t->record.code == kArray ? r->words + t->record.first : NULL;
                const struct Type *element = of != NULL && of[1] < r->types.count ? (struct Type *)r->types.rows + of[1] : NULL;
                if (element != NULL && element->record.code == kInteger && r->words[element->record.first] == 32 && c->record.code == kData
                    && c->record.count == of[0] && of[0] >= 1 && of[0] <= 4) {
                    flag = (uint32_t)number;
                    value = (uint32_t)n[2] - 1;
                    r->sdk = (uint32_t)v[1];
                    r->sdkType = c->type;
                }
            }
        }
    }
#undef NOTE
    if (flags == 1 && flag != kNone && !r->bad) {
        r->marks[flag] = kFlagNode;
        r->marks[value] = kFlagValue;
    } else {
        r->sdk = r->sdkType = kNone;
    }
    free(numbered);
}

#pragma mark Telling a module

/// "air64_v28-apple-macosx26.5.0": the digits at the end are left out, if that word is the third
static void tellTriple(struct Reader *r, const uint64_t *n, uint32_t count)
{
    static const char word[] = "macosx";
    uint32_t dashes = 0, at = 0, end;
    while (at < count && dashes < 2) {
        dashes += n[at++] == '-';
    }
    bool is = dashes == 2 && count - at > sizeof(word) - 1;
    for (uint32_t i = 0; i < sizeof(word) - 1 && is; i++) {
        is = n[at + i] == (uint8_t)word[i];
    }
    at += sizeof(word) - 1;
    for (end = at; is && end < count && (n[end] == '.' || (n[end] >= '0' && n[end] <= '9')); end++) {
    }
    is = is && end > at && (end == count || n[end] == '-');
    tell(r, is);
    if (is) {
        tell(r, at);
        tellNumbers(r, n, at);
        tell(r, count - end);
        tellNumbers(r, n + end, count - end);
    } else {
        tell(r, count);
        tellNumbers(r, n, count);
    }
}

/// A value and one more, or 0 for none
static void tellMaybe(struct Reader *r, uint64_t number)
{
    tell(r, number != 0);
    if (number != 0) {
        tellValue(r, number - 1, 0);
    }
}

static void tellHead(struct Reader *r, const struct Record *head)
{
    const uint64_t *n = r->words + head->first;
    const uint32_t count = head->count;
    tell(r, head->code);
    if (head->code == kTriple) {
        tellTriple(r, n, count);
        return;
    }
    tell(r, count);
    if (head->code != kGlobal && head->code != kFunctionHead) {
        tellNumbers(r, n, count);
        return;
    }
    const bool function = head->code == kFunctionHead;
    const uint32_t partition = function ? 19 : 16; // a name too: where it is among the strings, and how long
    if (count < (function ? 10 : 8) || count == partition + 1) {
        fail(r);
        return;
    }
    tellName(r, n[0], n[1]);
    tellType(r, n[2], 0);
    for (uint32_t i = 3; i < count && !r->bad; i++) {
        if (i == partition) {
            tellName(r, n[i], n[i + 1]);
            i++;
        } else if (function ? i == 12 || i == 15 || i == 16 : i == 4) { // what stands before the code or behind it, and who deals with exceptions; what it holds at first
            tellMaybe(r, n[i]);
        } else {
            tell(r, n[i]);
        }
    }
}

/// Attributes of functions and arguments: some name a type
static void tellGroup(struct Reader *r, const struct Record *group)
{
    const uint64_t *n = r->words + group->first;
    const uint32_t count = group->count;
    if (group->code != 3 || count < 3) {
        fail(r);
        return;
    }
    tell(r, count);
    tellNumbers(r, n, 2);
    for (uint32_t i = 2; i < count && !r->bad; i++) {
        const uint64_t kind = n[i];
        tell(r, kind);
        if (kind == 0 || kind == 5 || kind == 1 || kind == 6) { // which; and its number or its type
            const uint32_t more = kind == 0 || kind == 5 ? 1 : 2;
            if (count - i <= more) {
                fail(r);
                return;
            }
            tell(r, n[i + 1]);
            if (kind == 1) {
                tell(r, n[i + 2]);
            } else if (kind == 6) {
                tellType(r, n[i + 2], 0);
            }
            i += more;
        } else if (kind == 3 || kind == 4) { // a word, or two, each with a 0 at its end
            for (uint64_t words = kind - 2; words != 0; words--) {
                do {
                    if (++i == count) {
                        fail(r);
                        return;
                    }
                    tell(r, n[i]);
                } while (n[i] != 0);
            }
        } else {
            fail(r);
        }
    }
}

static void tellTexts(struct Reader *r)
{
    uint32_t from = 0;
    tell(r, r->textCount);
    for (uint32_t i = 0; i < r->textCount; i++) {
        const uint32_t end = r->textEnds[i];
        const bool left = r->marks[i] == kLeftText;
        tell(r, left ? 0 : (uint64_t)(end - from) + 1);
        if (!left) {
            tellBytes(r, r->letters + from, end - from);
        }
        from = end;
    }
}

/// One of the metadata of the module or of a function. `number`: its own, if it has one
static void tellMetadata(struct Reader *r, uint32_t code, const uint64_t *n, uint32_t count, uint32_t number)
{
    const uint8_t mark = number < r->noteCount ? r->marks[number] : kPlain;
    tell(r, code);
    if (mark == kFlagValue) {
        tell(r, 0);
        return;
    }
    tell(r, count);
    switch (code) {
    case kValue:
        if (count != 2) {
            fail(r);
            return;
        }
        tellType(r, n[0], 0);
        tellValue(r, n[1], 0);
        break;
    case kNode:
    case kDistinctNode: {
        // What a function's settings were put into, and what functions were stitched together: no other node may name a digest's
        const bool signs = code == kNode && count != 0 && n[0] != 0, settings = signs && textIs(r, n[0] - 1, "air.linked_constants_signature", true);
        const bool stitched = signs && count == 3 && textIs(r, n[0] - 1, "air.stitching_modules_signature", true);
        for (uint32_t i = 0; i < count; i++) {
            const uint8_t named = n[i] != 0 && n[i] - 1 < r->noteCount ? r->marks[n[i] - 1] : kPlain;
            const bool own = mark >= kDigestList || (mark == kFlagNode && i == 2) || (mark == kDigestNode && i == 1)
                || (settings && i == 1 && named == kDigestNode) || (stitched && i == 2 && named == kDigestList);
            if (n[i] != 0 && !own) {
                refer(r, n[i] - 1);
            }
            tell(r, n[i]); // (0: none)
        }
        break;
    }
    case kGlobalAttachment: // of which global; then pairs: which kind, what
        if (count % 2 != 1) {
            fail(r);
            return;
        }
        tellValue(r, n[0], 0);
        for (uint32_t i = 1; i < count; i += 2) {
            tell(r, n[i]);
            tellNote(r, n[i + 1]);
        }
        break;
    default:
        fail(r);
    }
}

static void tellModuleMetadata(struct Reader *r)
{
    const struct Record *all = r->metadata.rows;
    uint32_t number = r->textCount;
    for (uint32_t i = 0; i < r->metadata.count && !r->bad; i++) {
        const uint64_t *n = r->words + all[i].first;
        const uint32_t code = all[i].code, count = all[i].count;
        if (code == kTexts) {
            tell(r, code);
            tellTexts(r);
        } else if (code == kIndexOffset || code == kIndex) {
            // Where the others are, for those who read a few of them. LLVM's reader goes by it in no module that it reads whole
        } else if (code == kName) { // and what has that name
            if (i + 1 == r->metadata.count || all[i + 1].code != kNamedNode) {
                fail(r);
                return;
            }
            const bool flags = wordsAre(r, &all[i], "llvm.module.flags");
            const uint32_t list = listOf(r, &all[i]);
            tell(r, code);
            tell(r, count);
            tellNumbers(r, n, count);
            i++;
            tell(r, all[i].count);
            for (uint32_t k = 0; k < all[i].count; k++) {
                const uint64_t note = r->words[all[i].first + k];
                const uint8_t mark = note < r->noteCount ? r->marks[note] : kPlain;
                const bool own = (flags && mark == kFlagNode) || (list != kNone && mark == kLeftNode + list);
                own ? tell(r, note) : tellNote(r, note);
            }
        } else {
            tellMetadata(r, code, n, count, isNumbered(code) ? number++ : kNone);
        }
    }
}

#pragma mark Telling a function

/// Of the instructions' numbers: v a value, whose type follows if it comes later; r a value alone; a a value counted from the beginning; t a type; n a number.
/// The last letter may have a * after it, for any number of them. NULL: tellInstruction() has it, or nobody
static const char *shapeOf(uint32_t code, uint32_t count)
{
    switch (code) {
    case 1: return "n";       // how many blocks
    case 2: return "vrnn*";   // two operands: which operation, flags
    case 3: return "vtnn*";   // a cast
    case 6: return "vv";      // an element
    case 7: return "vrv";     // an element put in
    case 8: return "vrv";     // elements in another order
    case 10: return count == 0 ? "" : "v"; // the end, with what comes back
    case 11: return count == 1 ? "n" : "nnr"; // a branch
    case 15: return "";       // nowhere
    case 19: return "ttan*";  // memory of its own
    case 20: return "vtnn";   // a load
    case 26: return "vnn*";   // a member
    case 27: return "vvnn*";  // a member put in
    case 28: return "vrnn*";  // a comparison
    case 29: return "vrvn*";  // one of two
    case 43: return "ntvv*";  // a place
    case 44: return "vvnn";   // a store
    case 56: return "vnn*";   // one operand
    case 58: return "v";      // freeze
    default: return NULL;
    }
}

/// The value that an operand means: they are counted backwards from the next one, in 32 bits
static uint32_t valueOf(struct Reader *r, uint64_t operand)
{
    if (operand > UINT32_MAX) {
        fail(r);
    }
    return r->next - (uint32_t)operand;
}

/// Operand `i`, and its type if that follows. What comes after it
static uint32_t tellOperand(struct Reader *r, uint32_t i)
{
    if (i >= r->count) {
        fail(r);
        return i;
    }
    const uint32_t value = valueOf(r, r->numbers[i++]);
    tellValue(r, value, 0);
    if (value >= r->next) {
        if (i >= r->count) {
            fail(r);
            return i;
        }
        tellType(r, r->numbers[i++], 0);
    }
    return i;
}

/// True: it gives a value
static bool tellCall(struct Reader *r)
{
    // attributes, how it is called, the flags for floats if a bit says so, the function's type if another does (it always does), the function, its arguments
    const uint64_t *n = r->numbers;
    const bool flags = r->count > 1 && (n[1] >> 17 & 1) != 0;
    uint32_t i = flags ? 3 : 2;
    const struct Type *type = r->count > i && (n[1] >> 15 & 1) != 0 ? typeAt(r, n[i]) : NULL;
    if (type == NULL || type->record.code != kFunctionType) {
        fail(r);
        return false;
    }
    tellNumbers(r, n, i);
    tellType(r, n[i++], 0);
    i = tellOperand(r, i);
    const uint64_t *of = r->words + type->record.first; // whether more may follow, what comes back, the arguments
    for (uint32_t k = 2; k < type->record.count && !r->bad; k++, i++) {
        const struct Type *t = typeAt(r, of[k]);
        if (t == NULL || i >= r->count) {
            fail(r);
        } else if (t->record.code == kMetadataType) {
            tellNote(r, valueOf(r, n[i]));
        } else if (t->record.code == kLabel) {
            tell(r, n[i]);
        } else {
            tellValue(r, valueOf(r, n[i]), 0);
        }
    }
    while (of[0] != 0 && i < r->count && !r->bad) {
        i = tellOperand(r, i);
    }
    const struct Type *back = typeAt(r, of[1]);
    if (i != r->count || back == NULL) {
        fail(r);
        return false;
    }
    return back->record.code != kVoid;
}

static bool tellInstruction(struct Reader *r)
{
    const uint64_t *n = r->numbers;
    const uint32_t code = r->code, count = r->count;
    tell(r, (uint64_t)code << 1);
    tell(r, count);
    if (code == 34) {
        return tellCall(r);
    }
    if (code == 12) { // a switch: its type, on what, where to if nothing fits; pairs: a constant, where to
        if (count < 3 || count % 2 != 1 || n[0] >= r->types.count) { // (an old form has a mark there that is no type)
            fail(r);
            return false;
        }
        tellType(r, n[0], 0);
        tellValue(r, valueOf(r, n[1]), 0);
        tell(r, n[2]);
        for (uint32_t i = 3; i < count && !r->bad; i += 2) {
            tellValue(r, n[i], 0);
            tell(r, n[i + 1]);
        }
        return false;
    }
    if (code == 16) { // a value for each way in: the type; pairs: a value, with its sign in the last bit, and from where; perhaps flags
        if (count == 0) {
            fail(r);
            return false;
        }
        tellType(r, n[0], 0);
        for (uint32_t i = 1; i + 1 < count && !r->bad; i += 2) {
            const uint64_t back = (n[i] & 1) == 0 ? n[i] >> 1 : 0 - (n[i] >> 1);
            if (n[i] >> 1 > INT32_MAX || n[i] == 1) {
                fail(r);
                return false;
            }
            tellValue(r, r->next - (uint32_t)back, 0);
            tell(r, n[i + 1]);
        }
        if (count % 2 == 0) {
            tell(r, n[count - 1]);
        }
        return true;
    }
    const char *shape = shapeOf(code, count);
    if (shape == NULL) {
        fail(r);
        return false;
    }
    uint32_t i = 0;
    while (*shape != 0 && !r->bad) {
        const bool any = shape[1] == '*';
        if (any && i == count) {
            shape += 2;
            continue;
        }
        if (i >= count) {
            fail(r);
            return false;
        }
        switch (*shape) {
        case 'v':
            i = tellOperand(r, i);
            break;
        case 'r':
            tellValue(r, valueOf(r, n[i++]), 0);
            break;
        case 'a':
            tellValue(r, n[i++], 0);
            break;
        case 't':
            tellType(r, n[i++], 0);
            break;
        default:
            tell(r, n[i++]);
        }
        shape += !any;
    }
    if (i != count) {
        fail(r);
    }
    return code != 1 && code != 10 && code != 11 && code != 15 && code != 44;
}

/// A block in a function that has records alone: names of its values, metadata, or what of these is at which instruction
static void tellInner(struct Reader *r, struct Scope s)
{
    begin(r, &s);
    for (enum Entry e; (e = following(r, &s)) != kEnd;) {
        const uint64_t *n = r->numbers;
        const uint32_t code = r->code, count = r->count;
        if (e != kRecord || code == 0) {
            fail(r);
            return;
        }
        if (s.block == kMetadata && code == kTexts) { // these are few, and nothing of them is left out
            if (r->blob == NULL || count != 2) {
                fail(r);
                return;
            }
            tell(r, code);
            tellNumbers(r, n, count);
            tell(r, r->blobBytes);
            tellBytes(r, r->blob, r->blobBytes);
            continue;
        }
        if (r->blob != NULL) {
            fail(r);
            return;
        }
        if (s.block == kMetadata) {
            if (!isNumbered(code)) {
                fail(r);
                return;
            }
            tellMetadata(r, code, n, count, kNone);
            continue;
        }
        tell(r, code);
        tell(r, count);
        if (s.block == kSymbols && (code == 1 || code == 2) && count != 0) { // a value or a block, and its name
            code == 1 ? tellValue(r, n[0], 0) : tell(r, n[0]);
            tellNumbers(r, n + 1, count - 1);
        } else if (s.block == kAttachments && code == kAttachment) { // at which instruction, if it is not the function's own; pairs: which kind, what
            if (count % 2 == 1) {
                tell(r, n[0]);
            }
            for (uint32_t i = count % 2; i < count; i += 2) {
                tell(r, n[i]);
                tellNote(r, n[i + 1]);
            }
        } else {
            fail(r);
        }
    }
    tell(r, 0);
}

static void tellBody(struct Reader *r, const struct Record *head, struct Scope s)
{
    const struct Type *type = typeAt(r, r->words[head->first + 2]);
    if (type == NULL || type->record.code != kFunctionType) {
        fail(r);
        return;
    }
    const uint32_t words = r->wordCount;
    r->inside = true;
    r->arguments = type->record.count - 2;
    r->functionConstants = r->functionConstantsTold = 0;
    r->next = r->moduleValues + r->arguments;
    bool started = false;
    uint32_t seen = 0;
    begin(r, &s);
    for (enum Entry e; (e = following(r, &s)) != kEnd;) {
        if (e == kRecord) {
            started |= r->code != 1;
            r->next += tellInstruction(r) && !r->bad;
            if (r->blob != NULL) {
                fail(r);
            }
            continue;
        }
        const struct Scope b = enter(r, s.end);
        const bool constants = b.block == kConstants;
        if (r->bad || (seen & 1u << b.block) != 0 || (constants && (started || seen != 0))) { // (all that names a value has to come after them)
            fail(r);
            break;
        }
        seen |= 1u << b.block;
        if (constants) {
            readConstants(r, b);
            r->functionConstants = r->constants.count - r->moduleConstants;
            r->next += r->functionConstants;
        } else if (b.block == kMetadata || b.block == kSymbols || b.block == kAttachments) {
            tell(r, (uint64_t)b.block << 1 | 1);
            tellInner(r, b);
        } else {
            fail(r);
        }
    }
    tell(r, 0);
    for (uint32_t i = 0; i < r->functionConstants && !r->bad; i++) { // those that nothing refers to
        if (((struct Constant *)r->constants.rows)[r->moduleConstants + i].number == kNone) {
            tellValue(r, r->moduleValues + r->arguments + i, 0);
        }
    }
    tell(r, 0);
    r->inside = false;
    r->constants.count = r->moduleConstants;
    r->wordCount = words;
}

static void tellModule(struct Reader *r)
{
    const struct Record *heads = r->heads.rows;
    tell(r, r->heads.count);
    for (uint32_t i = 0; i < r->heads.count && !r->bad; i++) {
        tellHead(r, &heads[i]);
    }
    tell(r, r->rawCount);
    for (uint32_t i = 0; i < r->rawCount; i++) {
        const struct Scope *s = &r->raw[i];
        tell(r, s->block);
        tell(r, s->width);
        tell(r, (s->end - s->begin) >> 3);
        tellBytes(r, r->bytes + (s->begin >> 3), (s->end - s->begin) >> 3);
    }
    tell(r, r->groups.count);
    for (uint32_t i = 0; i < r->groups.count && !r->bad; i++) {
        tellGroup(r, (struct Record *)r->groups.rows + i);
    }
    tellModuleMetadata(r);
    tell(r, 0);
    for (uint32_t i = 0, body = 0; i < r->heads.count && !r->bad; i++) {
        if (heads[i].code == kFunctionHead && r->words[heads[i].first + 4] == 0) {
            const struct Scope s = ((struct Scope *)r->bodies.rows)[body++]; // (as many as there are functions with one: readModule())
            tellBody(r, &heads[i], s);
        }
    }
    // What nothing refers to counts too, but for the version
    if (r->elsewhere) {
        tell(r, 1);
        for (uint32_t i = 0; i < r->textCount; i++) {
            const uint32_t from = i != 0 ? r->textEnds[i - 1] : 0;
            if (r->marks[i] == kLeftText) {
                tell(r, r->textEnds[i] - from);
                tellBytes(r, r->letters + from, r->textEnds[i] - from);
            }
        }
        if (r->sdk != kNone) {
            tellValue(r, r->sdk, 0);
        }
    }
    tell(r, 0);
    for (uint32_t i = 0; i < r->moduleConstants && !r->bad; i++) {
        if (((struct Constant *)r->constants.rows)[i].number == kNone && r->globals + i != r->sdk) {
            tellValue(r, r->globals + i, 0);
        }
    }
    tell(r, 0);
    for (uint32_t i = 0; i < r->types.count && !r->bad; i++) {
        if (((struct Type *)r->types.rows)[i].number == kNone && i != r->sdkType) {
            tellType(r, i, 0);
        }
    }
    tell(r, 0);
}

/// The blocks of the whole: who made it, the module, for linkers, the strings
static void readAll(struct Reader *r)
{
    struct Scope of[kBlocks] = {{0}};
    uint32_t seen = 0;
    while (!r->bad && r->at < r->bits) {
        const bool block = fixed(r, 2) == 1;
        const struct Scope s = block ? enter(r, r->bits) : (struct Scope){0};
        const bool known = s.block == kIdentification || s.block == kModule || s.block == kLinkerSymbols || s.block == kStrings;
        if (!block || !known || (seen & 1u << s.block) != 0 || (s.block == kModule && seen != 1u << kIdentification)) {
            fail(r);
            return;
        }
        seen |= 1u << s.block;
        of[s.block] = s;
        r->at = s.end;
    }
    if (r->bad || (seen & (1u << kModule | 1u << kStrings)) != (1u << kModule | 1u << kStrings)) {
        fail(r);
        return;
    }
    begin(r, &of[kIdentification]);
    for (enum Entry e; (e = following(r, &of[kIdentification])) != kEnd;) {
        if (e != kRecord || r->blob != NULL || (r->code != 1 && r->code != 2)) {
            fail(r);
            return;
        }
        tell(r, r->code);
        tell(r, r->count);
        tellNumbers(r, r->numbers, r->count);
    }
    tell(r, 0);
    begin(r, &of[kStrings]);
    for (enum Entry e; (e = following(r, &of[kStrings])) != kEnd;) {
        if (e != kRecord || r->code != 1 || r->blob == NULL || r->strings != NULL) {
            fail(r);
            return;
        }
        r->strings = r->blob;
        r->stringBytes = r->blobBytes;
    }
    readModule(r, of[kModule]);
    if (!r->bad) {
        measureTexts(r);
    }
    if (!r->bad) {
        findVersions(r);
    }
    if (!r->bad) {
        tellModule(r);
    }
}

/// The module in its wrapper, if it has one: that is five words, of which two say where the module is and how long. Zeros may follow, up to a multiple of 16 bytes
static bool unwrap(const uint8_t **bytes, size_t *count)
{
    uint32_t wrapper[5];
    if (*count < sizeof(wrapper)) {
        return false;
    }
    memcpy(wrapper, *bytes, sizeof(wrapper));
    if (wrapper[0] != 0x0b17c0de) {
        return true;
    }
    if (wrapper[1] != 0 || wrapper[2] != sizeof(wrapper) || wrapper[3] > *count - sizeof(wrapper) || *count - sizeof(wrapper) - wrapper[3] > 15 || wrapper[4] != UINT32_MAX) {
        return false;
    }
    for (size_t i = sizeof(wrapper) + wrapper[3]; i < *count; i++) {
        if ((*bytes)[i] != 0) {
            return false;
        }
    }
    *bytes += sizeof(wrapper);
    *count = wrapper[3];
    return true;
}

bool BroadcomV3D71Same(const void *bitcode, size_t bytes, uint8_t is[kBroadcomV3D71SameBytes])
{
    _Static_assert(kBroadcomV3D71SameBytes == CC_SHA256_DIGEST_LENGTH, "a digest");
    const uint8_t *module = bitcode;
    size_t count = bytes;
    bool read = false;
    struct Reader *r = bytes <= kMostBytes && unwrap(&module, &count) && count % 4 == 0 && count > 4 && memcmp(module, "BC\xc0\xde", 4) == 0 ? calloc(1, sizeof(*r)) : NULL;
    if (r != NULL) {
        uint8_t *copy = malloc(count + sizeof(uint64_t));
        if (copy != NULL) {
            memcpy(copy, module, count);
            memset(copy + count, 0, sizeof(uint64_t));
        }
        r->bytes = copy;
        r->bad = copy == NULL;
        r->bits = (uint64_t)count * 8;
        r->at = 32;
        CC_SHA256_Init(&r->sum);
        tellBytes(r, (const uint8_t *)"says", 4);
        if (!r->bad) {
            readAll(r);
        }
        read = !r->bad;
        if (read) {
            flush(r);
            CC_SHA256_Final(is, &r->sum);
        }
        free(copy);
        free(r->numbers);
        free(r->words);
        free(r->heads.rows);
        free(r->types.rows);
        free(r->constants.rows);
        free(r->metadata.rows);
        free(r->groups.rows);
        free(r->bodies.rows);
        free(r->textEnds);
        free(r->marks);
        free(r);
    }
    if (!read) {
        CC_SHA256_CTX sum;
        CC_SHA256_Init(&sum);
        CC_SHA256_Update(&sum, "bytes", 5);
        for (size_t done = 0; done < bytes;) {
            const size_t piece = bytes - done < 1u << 30 ? bytes - done : 1u << 30;
            CC_SHA256_Update(&sum, (const uint8_t *)bitcode + done, (CC_LONG)piece);
            done += piece;
        }
        CC_SHA256_Final(is, &sum);
    }
    return read;
}
