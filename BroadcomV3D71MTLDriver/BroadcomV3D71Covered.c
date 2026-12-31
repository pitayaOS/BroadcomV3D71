// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Covered.c
//  BroadcomV3D71MTLDriver
//
//  How V3D 7.1's instructions are packed was learned from Mesa's qpu_pack.c (MIT). An instruction has two halves, which add and multiply, and a signal that loads something.
//

#include "BroadcomV3D71Covered.h"
#include "pipeline.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

static uint32_t bits(uint64_t word, int low, int count)
{
    return (uint32_t)(word >> low) & ((1u << count) - 1);
}

enum Signal { kUniform = 2, kNamedUniform = 12, kSmallA = 14, kSmallB = 15, kReadsTile = 16, kReadsTileToo = 17, kFound = 24, kNamedFound = 25, kSmallC = 30, kSmallD = 31 };

/// Whether a signal names the register that it loads, in the place of the conditions
static bool names(uint32_t signal)
{
    return (signal >= 4 && signal <= 13) || signal == kReadsTile || signal == kReadsTileToo || signal == 20 || signal == 21 || (signal >= kNamedFound && signal <= 27);
}

/// Which half of an instruction, by the 7 bits of its conditions, does what it does in some lanes only. The other may write the tile in all of them beside it
static bool addsSometimes(uint32_t conditions)
{
    return conditions >> 4 == 2 || (conditions >> 6 != 0 && (conditions >> 2 & 3) == 0);
}

static bool multipliesSometimes(uint32_t conditions)
{
    return conditions >> 4 == 3 || conditions >> 6 != 0;
}

static bool isBranch(uint64_t word)
{
    return bits(word, 58, 6) == 0;
}

uint8_t BroadcomV3D71PixelsOf(const uint64_t *code, uint32_t instructions)
{
    uint8_t found = 0;
    for (uint32_t i = 0; i < instructions; i++) {
        const uint64_t word = code[i];
        if (isBranch(word)) {
            continue;
        }
        const uint32_t signal = bits(word, 53, 5);
        const uint32_t conditions = names(signal) ? 0 : bits(word, 46, 7);
        const bool addTile = bits(word, 44, 1) && (bits(word, 32, 6) == 7 || bits(word, 32, 6) == 8);
        const bool mulTile = bits(word, 45, 1) && (bits(word, 38, 6) == 7 || bits(word, 38, 6) == 8);
        // (setmsf: the samples that are left. The other: a write into the tile under a condition, which Mesa's compiler does not make)
        found |= (bits(word, 24, 8) == 186 && bits(word, 0, 6) == 6) || (addTile && addsSometimes(conditions)) || (mulTile && multipliesSometimes(conditions)) ? kBroadcomV3D71DropsSamples : 0;
        found |= signal == kReadsTile || signal == kReadsTileToo ? kBroadcomV3D71ReadsTile : 0;
    }
    return found;
}

bool BroadcomV3D71AsksItsGroup(const uint64_t *code, uint32_t instructions)
{
    for (uint32_t i = 0; i < instructions; i++) {
        const uint32_t adds = bits(code[i], 24, 8), other = bits(code[i], 0, 6);
        // eidx; ballot, bcastf, alleq and allfeq; shuffle
        if (!isBranch(code[i]) && ((adds == 187 && other == 2) || (adds == 188 && other >= 38 && other <= 41) || adds == 254)) {
            return true;
        }
    }
    return false;
}

/// Whether an instruction takes the next uniform: by its signal, or by a write into a register that goes on with one (TLBU, TMUAU, VPMU, SYNCU)
static bool takesUniform(uint64_t word)
{
    if (isBranch(word)) {
        return bits(word, 14, 1);
    }
    const uint32_t signal = bits(word, 53, 5);
    const uint64_t registers = 1ull << 8 | 1ull << 13 | 1ull << 15 | 1ull << 17, signals = 0x0c3c3ccc;
    return (signals >> signal & 1) != 0 || signal == kReadsTileToo || (bits(word, 44, 1) && (registers >> bits(word, 32, 6) & 1) != 0)
        || (bits(word, 45, 1) && (registers >> bits(word, 38, 6) & 1) != 0);
}

/// A read that begins with a word of its own names the attachment there, and how many numbers come: so many more reads go on with it. One that has none and goes on with nothing is of the
/// first attachment, a pixel of four 16-bit floats. (tile_reads_in() of the compiler asks the same of what it has just made, in builds with checks.)
uint8_t BroadcomV3D71TileReadsOf(const uint64_t *code, uint32_t instructions, const struct v3dc_uniform *uniforms, uint32_t count)
{
    uint8_t read = 0;
    uint32_t taken = 0, left = 0;
    for (uint32_t i = 0; i < instructions; i++) {
        const uint32_t signal = isBranch(code[i]) ? 0 : bits(code[i], 53, 5);
        const bool takes = takesUniform(code[i]);
        if (takes && taken >= count) {
            return 0xff;
        }
        if (signal == kReadsTile || signal == kReadsTileToo) {
            const uint32_t how = signal == kReadsTile ? 0xffffffff : uniforms[taken].kind == V3DC_CONSTANT ? uniforms[taken].value : 0;
            if (how >> 8 != 0xffffff) {
                return 0xff;
            }
            if (signal == kReadsTileToo || left == 0) {
                read |= (uint8_t)(1u << (7 - (how >> 3 & 7)));
                left = (how >> 6 == 0x3ffffff ? 1 + (how & 1) : 1 + (how & 3)) * (how & 4 ? 1 : 4);
            }
            left--;
        }
        taken += takes;
    }
    return taken == count ? read : 0xff;
}

#pragma mark A vertex program

struct Value {
    uint32_t word;
    bool known;
};

static const struct Value kUnknown = {0, false};

static float number(uint32_t word)
{
    float f;
    memcpy(&f, &word, sizeof(f));
    return f;
}

static struct Value known(uint32_t word)
{
    return (struct Value){word, true};
}

static struct Value ofNumber(float f)
{
    uint32_t word;
    memcpy(&word, &f, sizeof(word));
    return isfinite(f) ? known(word) : kUnknown;
}

/// An operand that is a float, as its two bits of the instruction change it
static struct Value taken(struct Value v, uint32_t how)
{
    __fp16 half;
    const uint16_t part = (uint16_t)(how == 3 ? v.word >> 16 : v.word);
    memcpy(&half, &part, sizeof(half));
    switch (how) {
    case 0: return (struct Value){v.word & 0x7fffffff, v.known};
    case 1: return v;
    default: return v.known ? ofNumber((float)half) : kUnknown;
    }
}

/// The 64 numbers that an instruction may hold itself
static struct Value small(uint32_t code)
{
    return known(code < 16 ? code : code < 32 ? code - 32 : code < 48 ? 0x3b800000 + ((code - 32) << 23) : 0);
}

enum { kMostRows = 64, kSorted = 6, kBefore = 4, kPlaces = kBefore + kBroadcomV3D71MostHanded, kMostAsked = 16 }; // `kSorted`: what the program for sorting hands on; `kBefore`: in the one for drawing, before what is for pixels

struct Machine {
    struct Value registers[64], places[kPlaces]; // `places`: the first words that the program hands on
    struct Value isZero, wasZero;                // the two flags of the one vertex: 0 or 1
    struct Value rest;                           // what multop leaves for umul24 after it: a product's upper part
    struct Value asked[kMostAsked];              // what lookups in memory have found, in their order, and how many of these were asked for and taken
    uint32_t asks, takes;
    bool puts;                                   // a word is there to be written into memory: the next lookup is a store
};

/// What a draw is made of lies in memory that the processor has no caches for, where a word takes as long as 64 bytes together. So it is read a line at a time, and each line once for
/// all vertices of the draw: nothing of it changes any more when it is looked at (-seesWhatIsCovered). The programs and their uniforms are read as a whole.
enum { kMostLines = 16, kLine = 64, kMostCopied = 256 };
struct Reading {
    BroadcomV3D71Look look;
    void *who;
    uint32_t lines[kMostLines]; // the address of the line in this place, and 1: it is there; 2: it is not to be seen as a whole; 0: none yet
    uint8_t bytes[kMostLines][kLine];
};

/// One of the two programs of a draw, and as many uniforms as it may load, one an instruction; fewer where the memory ends
struct Program {
    const uint64_t *code; // NULL: not to be seen
    const uint8_t *uniforms;
    uint32_t instructions, uniformBytes;
    uint64_t codeCopied[kMostCopied];
    uint32_t uniformsCopied[kMostCopied];
};

static bool readAt(struct Reading *r, uint32_t address, uint32_t bytes, void *to)
{
    const uint32_t line = address & ~(kLine - 1u), place = line / kLine % kMostLines;
    if (address - line + (uint64_t)bytes <= kLine) {
        if ((r->lines[place] & ~3u) != line || r->lines[place] == 0) {
            const uint8_t *from = r->look(r->who, line, kLine);
            r->lines[place] = line | (from != NULL ? 1 : 2);
            if (from != NULL) {
                memcpy(r->bytes[place], from, kLine);
            }
        }
        if ((r->lines[place] & 1) != 0) {
            memcpy(to, r->bytes[place] + (address - line), bytes);
            return true;
        }
    }
    const uint8_t *from = r->look(r->who, address, bytes);
    if (from == NULL) {
        return false;
    }
    memcpy(to, from, bytes);
    return true;
}

static void readProgram(struct Reading *r, uint32_t code, uint32_t instructions, uint32_t uniforms, struct Program *program)
{
    uint32_t bytes = 4 * instructions;
    const uint8_t *words = r->look(r->who, uniforms, bytes);
    while (words == NULL && bytes > 4) {
        bytes = bytes / 8 * 4;
        words = r->look(r->who, uniforms, bytes);
    }
    const uint8_t *from = words != NULL ? r->look(r->who, code & ~7u, 8 * instructions) : NULL;
    program->instructions = instructions;
    program->uniformBytes = bytes;
    program->code = (const uint64_t *)(const void *)from;
    program->uniforms = words;
    if (from != NULL && instructions <= kMostCopied) {
        program->code = memcpy(program->codeCopied, from, 8 * instructions);
        program->uniforms = memcpy(program->uniformsCopied, words, bytes);
    }
}

/// A lookup in memory at `address`, as `how` says: how many words wait. Only loads are followed. False: more wait than there is room for
static bool ask(struct Machine *m, struct Value address, struct Value how, struct Reading *r)
{
    if (!how.known || how.word >> 8 != 0xffffff || (how.word >> 3 & 15) != 15) {
        return false; // a texture, or it changes what is there
    }
    if (m->puts) {
        m->puts = false; // a store: nothing comes of it (and a pass that stores is not looked at)
        return true;
    }
    const uint32_t kind = how.word & 7, words = kind >= 2 && kind <= 4 ? kind : 1;
    uint32_t there[4];
    const bool seen = address.known && address.word % 4 == 0 && kind != 0 && kind != 1 && kind != 5 && kind != 6 && readAt(r, address.word, 4 * words, there);
    if (m->asks - m->takes + words > kMostAsked) {
        return false;
    }
    for (uint32_t k = 0; k < words; k++) {
        struct Value v = kUnknown;
        if (seen) {
            v = known(there[k]);
        }
        m->asked[m->asks++ % kMostAsked] = v;
    }
    return true;
}

/// What a register has after a write that a flag decides
static struct Value flagged(struct Value flag, uint32_t condition, struct Value fresh, struct Value old)
{
    return !flag.known ? kUnknown : (flag.word != 0) != ((condition & 2) != 0) ? fresh : old;
}

static void push(struct Machine *m, uint32_t kind, struct Value result)
{
    if (kind == 0) {
        return;
    }
    m->wasZero = m->isZero;
    m->isZero = !result.known || kind == 3 ? kUnknown : known(kind == 1 ? result.word == 0 : result.word >> 31);
}

/// Follows a program for one vertex. False: it does something that is not known here at all, a branch for one
static bool follow(const struct Program *program, struct Reading *r, const struct Value *rows, uint32_t rowCount, struct Machine *m)
{
    const uint64_t *const code = program->code;
    const uint8_t *const uniforms = program->uniforms;
    const uint32_t instructions = program->instructions, uniformBytes = program->uniformBytes;
    uint32_t uniform = 0;
    struct Value found = kUnknown; // where the next of the words is that it loads from an address
    memset(m, 0, sizeof(*m));
    m->rest = known(0);
    for (uint32_t i = 0; i < instructions; i++) {
        uint64_t word;
        memcpy(&word, code + i, sizeof(word));
        const uint32_t signal = bits(word, 53, 5), condition = bits(word, 46, 7), add = bits(word, 24, 8), mul = bits(word, 58, 6);
        // (also one with a tile's or a texture unit's own signals, 16 to 23, 26 and 27: some of them take a uniform)
        if (isBranch(word) || (!names(signal) && condition == 0x10) || (signal >= kReadsTile && signal <= 23) || signal == 26 || signal == 27) {
            return false;
        }
        const uint32_t from[4] = {bits(word, 6, 6), bits(word, 0, 6), bits(word, 18, 6), bits(word, 12, 6)};
        const struct Value a = signal == kSmallA ? small(from[0]) : m->registers[from[0]], b = signal == kSmallB ? small(from[1]) : m->registers[from[1]];
        const struct Value c = signal == kSmallC ? small(from[2]) : m->registers[from[2]], d = signal == kSmallD ? small(from[3]) : m->registers[from[3]];
        const bool both = a.known && b.known, others = c.known && d.known;
        // What the half that adds does
        struct Value sum = kUnknown;
        bool writes = true;
        const uint32_t waddr = bits(word, 32, 6), place = bits(word, 38, 6);
        const struct Value fa = taken(a, add >> 2 & 3), fb = taken(b, add & 3);
        if (add < 16) {
            sum = fa.known && fb.known ? ofNumber(number(fa.word) + number(fb.word)) : kUnknown;
        } else if (add >= 64 && add < 80) {
            sum = fa.known && fb.known ? ofNumber(number(fa.word) - number(fb.word)) : kUnknown;
        } else if (add == 187 && from[1] == 0) {
            writes = false; // nothing
        } else if (add == 190) {
            if (waddr != 0 || !a.known) {
                return false;
            }
            if (a.word < kPlaces) {
                m->places[a.word] = b;
            }
            writes = false;
        } else if (add == 188 && from[1] == 0 && !bits(word, 44, 1)) {
            sum = a.known && a.word < rowCount ? rows[a.word] : kUnknown;
        } else if (add == 188 && from[1] == 32) {
            sum = a.known ? ofNumber(1 / number(a.word)) : kUnknown; // (the GPU's differs in the last bits: seen() is for that)
        } else if (add == 245 && from[1] < 16 && (from[1] & 3) == 3) {
            const struct Value f = taken(a, from[1] >> 2);
            sum = f.known && fabsf(number(f.word)) < 1 << 30 ? known((uint32_t)(int32_t)lrintf(number(f.word))) : kUnknown;
        } else if (add == 246 && (from[1] == 32 || from[1] == 36)) {
            sum = a.known ? ofNumber(from[1] == 32 ? (float)(int32_t)a.word : (float)a.word) : kUnknown;
        } else if (add == 249 && from[1] == 3) {
            sum = a;
        } else if (add == 249 && (from[1] & 3) == 0 && from[1] < 16) {
            sum = taken(a, from[1] >> 2);
        } else if (both) {
            const uint32_t x = a.word, y = b.word;
            switch (add) {
            case 56: sum = known(x + y); break;
            case 60: sum = known(x - y); break;
            case 124: sum = known(x << (y & 31)); break;
            case 125: sum = known(x >> (y & 31)); break;
            case 181: sum = known(x & y); break;
            case 182: sum = known(x | y); break;
            case 183: sum = known(x ^ y); break;
            default: break;
            }
        }
        // And the half that multiplies
        struct Value product = kUnknown;
        const struct Value fc = taken(c, mul >> 2 & 3), fd = taken(d, mul & 3);
        bool writesToo = true;
        if (mul >= 16 && mul < 32) {
            product = fc.known && fd.known ? ofNumber(number(fc.word) * number(fd.word)) : kUnknown;
        } else if (mul == 14 && from[3] == 63) {
            writesToo = false;
        } else if (mul == 14 && from[3] == 3) {
            product = c;
        } else if (mul == 14 && (from[3] & 3) == 0 && from[3] < 16) {
            product = taken(c, from[3] >> 2);
        } else if (others && (mul == 1 || mul == 2)) {
            product = known(mul == 1 ? c.word + d.word : c.word - d.word);
        } else if (mul == 10) { // a whole product takes this, of the highest eight bits, and the next, of the 24 below them
            m->rest = product = others ? known(((c.word >> 24) * (d.word & 0xffffff) + (d.word >> 24) * (c.word & 0xffffff)) << 24) : kUnknown;
        } else if (mul == 3) {
            product = others && m->rest.known ? known((c.word & 0xffffff) * (d.word & 0xffffff) + m->rest.word) : kUnknown;
            m->rest = known(0);
        }
        // Conditions and flags
        uint32_t addWhen = 4, mulWhen = 4, addPush = 0, mulPush = 0;
        if (!names(signal) && condition != 0) {
            const uint32_t high = condition >> 4;
            if (condition < 4) {
                addPush = condition;
            } else if (condition < 16) {
                m->isZero = m->wasZero = kUnknown;
            } else if (high == 1) {
                mulPush = condition & 3;
                if (condition >= 0x14) {
                    m->isZero = m->wasZero = kUnknown;
                }
            } else if (high == 2) {
                addWhen = condition >> 2 & 3;
                mulPush = condition & 3;
            } else if (high == 3) {
                mulWhen = condition >> 2 & 3;
                addPush = condition & 3;
            } else {
                mulWhen = high & 3;
                if ((condition >> 2 & 3) == 0) {
                    addWhen = condition & 3;
                } else {
                    m->isZero = m->wasZero = kUnknown;
                }
            }
        }
        const struct Value flags[2] = {m->isZero, m->wasZero}, old[2] = {m->registers[waddr], m->registers[place]};
        for (int half = 0; half < 2; half++) {
            const bool magic = bits(word, half == 0 ? 44 : 45, 1), does = half == 0 ? writes : writesToo;
            const uint32_t to = half == 0 ? waddr : place, when = half == 0 ? addWhen : mulWhen;
            const struct Value result = half == 0 ? sum : product;
            if (!does || (magic && to == 6)) {
                // nowhere
            } else if (magic) {
                if (to == 9) {
                    found = when == 4 ? result : kUnknown;
                } else if (to == 11 && when == 4) {
                    m->puts = true;
                } else if ((to == 12 || to == 13) && when == 4) {
                    // (the second takes a uniform that says how; its order with one that the signal loads is not known here)
                    struct Value how = known(0xffffffff);
                    if (to == 13) {
                        if (signal == 2 || signal == 3 || signal == 6 || signal == 7 || (signal >= 10 && signal <= 13) || 4 * uniform + 4 > uniformBytes) {
                            return false;
                        }
                        memcpy(&how.word, uniforms + 4 * uniform++, 4);
                    }
                    if (!ask(m, result, how, r)) {
                        return false;
                    }
                } else {
                    return false;
                }
            } else {
                m->registers[to] = when == 4 ? result : flagged(flags[when & 1], when, result, old[half]);
            }
        }
        push(m, addPush, sum);
        push(m, mulPush, product);
        // What the signal loads: into the register that it names, or into the first
        const bool plain = signal == 2 || signal == 3 || signal == 6 || signal == 7 || signal == 10 || signal == 11;
        struct Value loaded = kUnknown;
        if (signal >= 4 && signal <= 7) {
            if (m->takes == m->asks) {
                return false;
            }
            loaded = m->asked[m->takes++ % kMostAsked];
        }
        bool loads = names(signal);
        uint32_t to = loads ? condition & 63 : 0;
        bool magic = loads && condition >> 6;
        if (plain && loads) { // two of them: what was asked for, and a uniform
            if (magic) {
                return false;
            }
            m->registers[to] = loaded;
            loaded = kUnknown;
            loads = false;
        }
        if (plain || signal == kNamedUniform || signal == 13) {
            if (4 * uniform + 4 <= uniformBytes) {
                memcpy(&loaded.word, uniforms + 4 * uniform, 4);
                loaded.known = true;
            }
            uniform++;
        } else if (signal == kFound || signal == kNamedFound) {
            loaded.known = found.known && readAt(r, found.word, 4, &loaded.word);
            if (!loaded.known) {
                loaded = kUnknown;
            }
            found.word += 4;
        }
        if (plain || signal == kFound) {
            m->registers[0] = loaded;
        } else if (loads && magic) {
            // Into nowhere: a word of a structure that nobody needs, which the program reads past. (By this the strip that Core Animation clears in its second colour was thought to be anywhere)
            if (to != 9 && to != 6) {
                return false;
            }
            found = to == 9 ? loaded : found;
        } else if (loads) {
            m->registers[to] = loaded;
        }
    }
    return true;
}

#pragma mark A draw

enum { kMostVertices = 64 }; // Core Animation draws a picture's nine parts with 54

/// A vertex: where it is before the division, and where the GPU puts it, in 64ths of a pixel from the viewport's middle
struct Corner {
    uint32_t number;
    float x, y, z, w;
    int32_t across, down;
    bool inside; // of what is seen: the GPU cuts nothing off a triangle of three such
};

/// Words of an attribute for a vertex, as the GPU puts them into its memory for vertices. False: it is of a kind that is not known here
static bool fetch(const uint8_t *entry, bool forSorting, uint32_t vertex, uint32_t instance, uint32_t baseInstance, struct Reading *r, struct Value *rows, uint32_t *count)
{
    uint32_t address, stride, last;
    memcpy(&address, entry, 4);
    memcpy(&stride, entry + 8, 4);
    memcpy(&last, entry + 12, 4);
    const uint32_t size = (entry[4] & 3) != 0 ? entry[4] & 3 : 4, type = entry[4] >> 2 & 7, wanted = forSorting ? entry[5] & 15 : entry[5] >> 4;
    const bool isSigned = entry[4] >> 5 & 1, normal = entry[4] >> 6 & 1, whole = entry[4] >> 7;
    const uint32_t divisor = entry[6] | (uint32_t)entry[7] << 8, index = divisor == 0 ? vertex : baseInstance + instance / divisor;
    if (wanted > 4 || *count + wanted > kMostRows) {
        return false;
    }
    if (wanted == 0) {
        return true;
    }
    const uint32_t bytes = type == 2 ? 4 : type == 1 || type == 5 ? 2 : type == 4 ? 1 : 0; // floats, halves, shorts, bytes
    const uint64_t at = address + (uint64_t)index * stride;
    uint8_t from[16];
    const bool there = bytes != 0 && (index <= last || stride == 0) && at + size * bytes <= UINT32_MAX && readAt(r, (uint32_t)at, size * bytes, from);
    for (uint32_t k = 0; k < wanted; k++) {
        struct Value v = kUnknown;
        if (there && k >= size) {
            v = known(k < 3 ? 0 : whole ? 1 : 0x3f800000);
        } else if (there && type == 2) {
            memcpy(&v.word, from + 4 * k, 4);
            v.known = true;
        } else if (there && type == 1) {
            __fp16 half;
            memcpy(&half, from + 2 * k, 2);
            v = ofNumber((float)half);
        } else if (there) {
            uint16_t raw = from[bytes * k];
            raw |= bytes == 2 ? (uint16_t)(from[2 * k + 1] << 8) : 0;
            const int32_t n = !isSigned ? raw : bytes == 2 ? (int16_t)raw : (int8_t)raw;
            const float most = (float)((1u << (8 * bytes - isSigned)) - 1);
            v = whole ? known((uint32_t)n) : ofNumber(normal ? fmaxf((float)n / most, -1) : (float)n);
        }
        rows[(*count)++] = v;
    }
    return true;
}

/// What comes in to one of the two programs of a draw, for a vertex of an instance: `count` rows
static bool comesIn(const struct BroadcomV3D71Reach *draw, const uint8_t *record, bool forSorting, uint32_t vertex, uint32_t instance, struct Reading *r, struct Value rows[kMostRows], uint32_t *countOut)
{
    uint32_t count = 0;
    const uint8_t own = forSorting ? draw->binOwn : draw->vertexOwn;
    if (own & 1) {
        rows[count++] = known(instance);
    }
    if (own & 2) {
        rows[count++] = known(draw->baseInstance);
    }
    if (own & 4) {
        rows[count++] = known(vertex);
    }
    for (uint32_t i = 0; i < draw->attributes; i++) {
        if (!fetch(record + 32 + 16 * i, forSorting, vertex, instance, draw->baseInstance, r, rows, &count)) {
            return false;
        }
    }
    *countOut = count;
    return true;
}

/// One of the two programs, for a vertex of the first instance
static bool runs(const struct BroadcomV3D71Reach *draw, const uint8_t *record, const struct Program *program, bool forSorting, uint32_t vertex, struct Reading *r, struct Machine *m)
{
    struct Value rows[kMostRows];
    uint32_t count;
    return comesIn(draw, record, forSorting, vertex, 0, r, rows, &count) && program->code != NULL && follow(program, r, rows, count, m);
}

/// Whether a place of a corner is within what is seen, from -w to w. One that is beyond by what the GPU's reciprocal may be wrong is cut off there; that moves it by less than a quarter of
/// a 64th of a pixel, so if it is near none of the middles between two of them it stays where it is, for both triangles that have it.
static bool seen(double at, double w, double half)
{
    const double place = at / w * half;
    return fabs(at) <= w * (1 - 0x1p-20) || (fabs(at) <= w * (1 + 0x1p-20) && fabs(place - rint(place)) < 0.125);
}

static bool cornerOf(const struct BroadcomV3D71Reach *draw, const uint8_t *record, const struct Program *programs, uint32_t vertex, struct Reading *r, struct Corner *corner)
{
    struct Machine sorting, drawing;
    if (!runs(draw, record, &programs[0], true, vertex, r, &sorting) || !runs(draw, record, &programs[1], false, vertex, r, &drawing)) {
        return false;
    }
    for (int i = 0; i < kSorted; i++) {
        if (!sorting.places[i].known) {
            return false;
        }
    }
    // the program for drawing has the same places, or what the GPU draws is not what it sorted
    if (!drawing.places[0].known || !drawing.places[1].known || drawing.places[0].word != sorting.places[4].word || drawing.places[1].word != sorting.places[5].word) {
        return false;
    }
    *corner = (struct Corner){.number = vertex, .x = number(sorting.places[0].word), .y = number(sorting.places[1].word), .z = number(sorting.places[2].word),
                              .w = number(sorting.places[3].word), .across = (int32_t)sorting.places[4].word, .down = (int32_t)sorting.places[5].word};
    // (beyond these the GPU has no numbers for a place)
    if (!isfinite(corner->x) || !isfinite(corner->y) || !isfinite(corner->z) || !(corner->w > 0x1p-20f) || !isfinite(corner->w) || abs(corner->across) > 1 << 24
        || abs(corner->down) > 1 << 24) {
        return false;
    }
    corner->inside = corner->z >= 0 && corner->z <= corner->w && seen(corner->x, corner->w, 32.0 * draw->port[2]) && seen(corner->y, corner->w, 32.0 * draw->port[3]);
    return true;
}

static bool same(const struct Corner *a, const struct Corner *b)
{
    return a->number == b->number || (a->x == b->x && a->y == b->y && a->z == b->z && a->w == b->w && a->across == b->across && a->down == b->down);
}

/// Of numbers in 64ths of a pixel: the first pixel all of whose samples, and a sixteenth of a pixel more, are past `edge`, and one past the last that has them before it. The one sample is
/// in the middle; the four are an eighth of a pixel from its edges at the nearest.
static int32_t firstPast(int64_t edge, bool samples4)
{
    const int64_t at = edge + 4 - (samples4 ? 8 : 32);
    return (int32_t)-(-at >> 6);
}

static int32_t endBefore(int64_t edge, bool samples4)
{
    return (int32_t)((edge - 4 - (samples4 ? 56 : 32)) >> 6) + 1;
}

/// The same the other way round: the first pixel that may have a sample past `edge`, and one past the last that may have one before it. A sixteenth of a pixel to the other side: a place that the GPU
/// had a little beside the one that is worked out here would change nothing. For an edge on a whole pixel, half a pixel from the nearest middle, both are that pixel
static int32_t mayBegin(int64_t edge, bool samples4)
{
    const int64_t at = edge - 4 - (samples4 ? 56 : 32);
    return (int32_t)-(-at >> 6);
}

static int32_t mayEnd(int64_t edge, bool samples4)
{
    return (int32_t)((edge + 4 - (samples4 ? 8 : 32)) >> 6) + 1;
}

struct Whole {
    int64_t left, top, right, bottom;
};

static struct Whole both(struct Whole a, struct Whole b)
{
    return (struct Whole){a.left > b.left ? a.left : b.left, a.top > b.top ? a.top : b.top, a.right < b.right ? a.right : b.right, a.bottom < b.bottom ? a.bottom : b.bottom};
}

static struct BroadcomV3D71Box boxOf(struct Whole w, uint8_t covers)
{
    return (struct BroadcomV3D71Box){(uint16_t)w.left, (uint16_t)w.top, (uint16_t)w.right, (uint16_t)w.bottom, covers, false};
}

/// Whether one triangle has all samples of these pixels, a sixteenth of a pixel within its edges. (What the GPU cuts off it, where it goes beyond what is seen, leaves what is within.)
static bool hasAll(const struct Corner *t, const int64_t *middle, struct Whole w, bool samples4)
{
    const int64_t low = samples4 ? 8 : 32, high = samples4 ? 56 : 32;
    const int64_t xs[2] = {64 * w.left + low, 64 * (w.right - 1) + high}, ys[2] = {64 * w.top + low, 64 * (w.bottom - 1) + high};
    int side = 0;
    for (int e = 0; e < 3; e++) {
        const struct Corner *a = &t[e], *b = &t[(e + 1) % 3];
        const int64_t dx = b->across - a->across, dy = b->down - a->down;
        const double length = hypot((double)dx, (double)dy);
        for (int k = 0; k < 4; k++) {
            const int64_t cross = dx * (ys[k / 2] - a->down - middle[1]) - dy * (xs[k % 2] - a->across - middle[0]);
            const int here = (double)cross >= 4 * length && length > 0 ? 1 : (double)cross <= -4 * length && length > 0 ? -1 : 0;
            if (here == 0 || (side != 0 && here != side)) {
                return false;
            }
            side = here;
        }
    }
    return true;
}

bool BroadcomV3D71Follows(const struct BroadcomV3D71Reach *draw)
{
    return draw->record != 0 && draw->instances <= 1 && draw->count >= 3 && draw->count <= kMostVertices;
}

uint32_t BroadcomV3D71Boxes(const struct BroadcomV3D71Reach *draw, BroadcomV3D71Look look, void *who, struct BroadcomV3D71Box *boxes, uint32_t most)
{
    const struct Whole window = {draw->left, draw->top, draw->right, draw->bottom};
    if (window.left >= window.right || window.top >= window.bottom) {
        return 0;
    }
    boxes[0] = boxOf(window, 0); // what is the answer wherever something is unknown
    const uint8_t *record = BroadcomV3D71Follows(draw) ? look(who, draw->record, 32 + 16u * draw->attributes) : NULL;
    if (record == NULL) {
        return 1;
    }
    // The viewport's middle, which the GPU has in 256ths of a pixel, in 64ths; one that is between them would round every place
    const double x = 64 * ((double)draw->port[0] + draw->port[2] / 2), y = 64 * ((double)draw->port[1] + draw->port[3] / 2);
    if (x != rint(x) || y != rint(y) || fabs(x) > 1 << 24 || fabs(y) > 1 << 24) {
        return 1;
    }
    const int64_t middle[2] = {(int64_t)x, (int64_t)y};
    struct Corner corners[kMostVertices];
    uint8_t recordCopied[32 + 16 * 16], indicesCopied[4 * kMostVertices];
    if (draw->attributes <= 16) {
        record = memcpy(recordCopied, record, 32 + 16u * draw->attributes);
    }
    const uint8_t *indices = NULL;
    if (draw->indexBytes != 0) {
        const uint64_t end = (uint64_t)draw->indices + (uint64_t)draw->count * draw->indexBytes;
        indices = end <= draw->indicesEnd ? look(who, draw->indices, draw->count * draw->indexBytes) : NULL;
        if (indices == NULL) {
            return 1;
        }
        indices = memcpy(indicesCopied, indices, draw->count * draw->indexBytes);
    }
    struct Reading reading;
    reading.look = look;
    reading.who = who;
    memset(reading.lines, 0, sizeof(reading.lines));
    struct Program programs[2]; // for sorting, for drawing
    for (uint32_t i = 0; i < 2; i++) {
        uint32_t words[2]; // where its instructions and its uniforms are
        memcpy(words, record + (i == 0 ? 24 : 16), 8);
        readProgram(&reading, words[0], i == 0 ? draw->binInstructions : draw->vertexInstructions, words[1], &programs[i]);
    }
    for (uint32_t i = 0; i < draw->count; i++) {
        uint32_t vertex = draw->first + i;
        if (indices != NULL) {
            vertex = 0;
            memcpy(&vertex, indices + i * draw->indexBytes, draw->indexBytes);
            if (vertex == (draw->indexBytes == 2 ? 0xffff : 0xffffffff)) {
                return 1; // a strip begins again there
            }
            vertex += (uint32_t)draw->baseVertex;
        }
        uint32_t k = 0;
        while (k < i && corners[k].number != vertex) {
            k++;
        }
        if (k < i) {
            corners[i] = corners[k];
        } else if (!cornerOf(draw, record, programs, vertex, &reading, &corners[i])) {
            return 1;
        }
    }
    // The pixels that the viewport has whole: beyond it the GPU cuts triangles off, also within a pixel
    const double portX[2] = {fmin(draw->port[0], (double)draw->port[0] + draw->port[2]), fmax(draw->port[0], (double)draw->port[0] + draw->port[2])};
    const double portY[2] = {fmin(draw->port[1], (double)draw->port[1] + draw->port[3]), fmax(draw->port[1], (double)draw->port[1] + draw->port[3])};
    const bool four = draw->samples4;
    const struct Whole port = {firstPast((int64_t)ceil(64 * portX[0]), four), firstPast((int64_t)ceil(64 * portY[0]), four), endBefore((int64_t)floor(64 * portX[1]), four),
                               endBefore((int64_t)floor(64 * portY[1]), four)};
    const uint32_t triangles = draw->strip ? draw->count - 2 : draw->count / 3;
    uint32_t count = 0;
    for (uint32_t i = 0; i < triangles;) {
        struct Corner t[6];
        const uint32_t here = triangles - i > 1 ? 2 : 1;
        for (uint32_t k = 0; k < here; k++) {
            for (uint32_t v = 0; v < 3; v++) {
                t[3 * k + v] = corners[draw->strip ? i + k + v : 3 * (i + k) + v];
            }
        }
        // Two triangles that are a rectangle: they have the two ends of one diagonal, the very same vertices, so that nothing is between them; and each has one more corner
        struct Whole covered = {0, 0, 0, 0};
        uint32_t used = 1;
        bool upright = false; // of which it is known to a sixteenth of a pixel where its sides are
        if (here == 2) {
            uint32_t alone[2] = {3, 3}, shared = 0, last = 0;
            for (uint32_t a = 0; a < 3; a++) {
                bool met = false;
                for (uint32_t b = 3; b < 6; b++) {
                    if (same(&t[a], &t[b])) {
                        met = true;
                        last |= 1u << (b - 3);
                    }
                }
                shared += met;
                alone[0] = met ? alone[0] : a;
            }
            alone[1] = last == 6 ? 0 : last == 5 ? 1 : last == 3 ? 2 : 3;
            if (shared == 2 && alone[0] < 3 && alone[1] < 3) {
                const struct Corner *p = &t[alone[0]], *q = &t[3 + alone[1]], *s = &t[(alone[0] + 1) % 3], *e = &t[(alone[0] + 2) % 3];
                const bool square = (p->across == s->across && p->down == e->down && q->across == e->across && q->down == s->down)
                    || (p->across == e->across && p->down == s->down && q->across == s->across && q->down == e->down);
                if (square && s->across != e->across && s->down != e->down) {
                    used = 2;
                    if (p->inside && q->inside && s->inside && e->inside) {
                        upright = !draw->lines;
                        const int32_t left = s->across < e->across ? s->across : e->across, right = s->across < e->across ? e->across : s->across;
                        const int32_t top = s->down < e->down ? s->down : e->down, bottom = s->down < e->down ? e->down : s->down;
                        covered = (struct Whole){firstPast(left + middle[0], four), firstPast(top + middle[1], four), endBefore(right + middle[0], four),
                                                 endBefore(bottom + middle[1], four)};
                        covered = both(both(covered, window), port);
                    }
                }
            }
        }
        if (used == 1) {
            // (a part of a frame that has no width or no height: it has a pixel's middle only if it lies on it)
            upright = !draw->lines && t[0].inside && t[1].inside && t[2].inside
                && ((t[0].across == t[1].across && t[0].across == t[2].across) || (t[0].down == t[1].down && t[0].down == t[2].down));
            const struct Whole all = both(window, port);
            const bool deep = t[0].z >= 0 && t[0].z <= t[0].w && t[1].z >= 0 && t[1].z <= t[1].w && t[2].z >= 0 && t[2].z <= t[2].w;
            const int32_t far = 1 << 18; // the GPU counts no further
            const bool near = abs(t[0].across) < far && abs(t[0].down) < far && abs(t[1].across) < far && abs(t[1].down) < far && abs(t[2].across) < far && abs(t[2].down) < far;
            if (deep && near && all.left < all.right && all.top < all.bottom && hasAll(t, middle, all, four)) {
                covered = all;
            }
        }
        // All that they may reach, and a pixel around it where it is not known better
        int32_t least[2] = {INT32_MAX, INT32_MAX}, greatest[2] = {INT32_MIN, INT32_MIN};
        for (uint32_t v = 0; v < 3 * used; v++) {
            const int32_t at[2] = {t[v].across, t[v].down};
            for (int k = 0; k < 2; k++) {
                least[k] = at[k] < least[k] ? at[k] : least[k];
                greatest[k] = at[k] > greatest[k] ? at[k] : greatest[k];
            }
        }
        const struct Whole around = upright
            ? (struct Whole){mayBegin(least[0] + middle[0], four), mayBegin(least[1] + middle[1], four), mayEnd(greatest[0] + middle[0], four), mayEnd(greatest[1] + middle[1], four)}
            : (struct Whole){((least[0] + middle[0]) >> 6) - 1, ((least[1] + middle[1]) >> 6) - 1, ((greatest[0] + middle[0]) >> 6) + 2, ((greatest[1] + middle[1]) >> 6) + 2};
        const struct Whole reached = both(around, window);
        const bool covers = draw->covers != 0 && covered.left < covered.right && covered.top < covered.bottom;
        if (count + 2 > most) {
            boxes[0] = boxOf(window, 0);
            return 1;
        }
        if (reached.left < reached.right && reached.top < reached.bottom) {
            boxes[count++] = boxOf(reached, 0);
            boxes[count - 1].drawn = covered.left < covered.right && covered.top < covered.bottom;
            if (covers) {
                boxes[count++] = boxOf(covered, draw->covers);
            }
        }
        i += used;
    }
    return count;
}

uint32_t BroadcomV3D71Vertices(const struct BroadcomV3D71Reach *draw, BroadcomV3D71Look look, void *who, struct BroadcomV3D71Vertex *vertices, uint32_t most)
{
    const uint8_t *record = draw->record != 0 && draw->count >= 3 && draw->instances != 0 && draw->count <= most && draw->instances <= most / draw->count && draw->attributes <= 16
        ? look(who, draw->record, 32 + 16u * draw->attributes) : NULL;
    if (record == NULL) {
        return 0;
    }
    uint8_t recordCopied[32 + 16 * 16];
    record = memcpy(recordCopied, record, 32 + 16u * draw->attributes);
    const uint8_t *indices = NULL;
    if (draw->indexBytes != 0) {
        const uint64_t end = (uint64_t)draw->indices + (uint64_t)draw->count * draw->indexBytes;
        indices = end <= draw->indicesEnd ? look(who, draw->indices, draw->count * draw->indexBytes) : NULL;
        if (indices == NULL) {
            return 0;
        }
    }
    struct Reading reading;
    reading.look = look;
    reading.who = who;
    memset(reading.lines, 0, sizeof(reading.lines));
    uint32_t words[2];
    memcpy(words, record + 16, 8);
    struct Program program;
    readProgram(&reading, words[0], draw->vertexInstructions, words[1], &program);
    if (program.code == NULL) {
        return 0;
    }
    // Programs without indices give a rectangle's two common vertices twice: the same comes out where the same goes in. The last few are kept for that
    enum { kLately = 6 };
    struct Value lately[kLately][kMostRows];
    uint32_t of[kLately], count = 0, lengths[kLately];
    memset(lengths, 0xff, sizeof(lengths)); // none yet
    for (uint32_t n = 0; n < draw->instances; n++) {
        for (uint32_t i = 0; i < draw->count; i++, count++) {
            uint32_t vertex = draw->first + i;
            if (indices != NULL) {
                vertex = 0;
                memcpy(&vertex, indices + i * draw->indexBytes, draw->indexBytes);
                if (vertex == (draw->indexBytes == 2 ? 0xffff : 0xffffffff)) {
                    return 0; // a strip begins again there
                }
                vertex += (uint32_t)draw->baseVertex;
            }
            struct Value rows[kMostRows];
            uint32_t length;
            memset(rows, 0, sizeof(rows));
            if (!comesIn(draw, record, false, vertex, n, &reading, rows, &length)) {
                return 0;
            }
            struct BroadcomV3D71Vertex *v = &vertices[count];
            uint32_t k = 0;
            while (k < kLately && (lengths[k] != length || memcmp(lately[k], rows, sizeof(rows)) != 0)) {
                k++;
            }
            if (k < kLately) {
                *v = vertices[of[k]];
                continue;
            }
            struct Machine m;
            if (!follow(&program, &reading, rows, length, &m)) {
                return 0;
            }
            // (the third word is the depth, which decides no place; the fourth 1 over w. Beyond these the GPU has no numbers for a place)
            const float over = number(m.places[3].word);
            v->across = (int32_t)m.places[0].word;
            v->down = (int32_t)m.places[1].word;
            v->over = over;
            if (!m.places[0].known || !m.places[1].known || !m.places[3].known || !(over > 0) || !isfinite(over) || abs(v->across) > 1 << 24 || abs(v->down) > 1 << 24) {
                return 0;
            }
            v->is = 0;
            for (uint32_t h = 0; h < kBroadcomV3D71MostHanded; h++) {
                const struct Value handed = m.places[kBefore + h];
                v->handed[h] = number(handed.word);
                v->is |= handed.known && isfinite(v->handed[h]) ? 1u << h : 0;
            }
            const uint32_t to = count % kLately;
            memcpy(lately[to], rows, sizeof(rows));
            lengths[to] = length;
            of[to] = count;
        }
    }
    return count;
}

bool BroadcomV3D71Covers(const struct BroadcomV3D71Box *boxes, uint32_t count, uint32_t attachment, struct BroadcomV3D71Box pixels)
{
    if (pixels.left >= pixels.right || pixels.top >= pixels.bottom) {
        return true;
    }
    for (uint32_t i = 0; i < count; i++) {
        const struct BroadcomV3D71Box *b = &boxes[i];
        if ((b->covers >> attachment & 1) == 0 || b->left >= pixels.right || b->right <= pixels.left || b->top >= pixels.bottom || b->bottom <= pixels.top) {
            continue;
        }
        // what this one leaves, in up to four pieces, is up to those after it
        const uint16_t top = b->top > pixels.top ? b->top : pixels.top, bottom = b->bottom < pixels.bottom ? b->bottom : pixels.bottom;
        const struct BroadcomV3D71Box left[4] = {{pixels.left, pixels.top, pixels.right, top, 0, false},
                                                 {pixels.left, bottom, pixels.right, pixels.bottom, 0, false},
                                                 {pixels.left, top, b->left > pixels.left ? b->left : pixels.left, bottom, 0, false},
                                                 {b->right < pixels.right ? b->right : pixels.right, top, pixels.right, bottom, 0, false}};
        for (int k = 0; k < 4; k++) {
            if (!BroadcomV3D71Covers(boxes + i + 1, count - i - 1, attachment, left[k])) {
                return false;
            }
        }
        return true;
    }
    return false;
}
