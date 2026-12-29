// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  Model.h
//
//  A model of the GPU for the tests on the Mac: power, MMU, caches, queues and interrupts, strict where the hardware is. Touching the hub
//  or the core too early, or during a reset, stops the test, as it panics the board. A job runs while the driver waits for it. What it
//  writes stays in the cache until that is cleaned, and goes through the MMU only then. It knows what the self-test's program and scene do, without decoding them: so
//  it cannot tell whether a real GPU would draw the triangle.
//

#pragma once

#include <atomic>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <utility>
#include <vector>
#include "V3DGPU.h"
#include "V3DMemory.h"
#include "V3DStart.h"
#include "V3DScene.h"

struct Model {
    enum Block : uint32_t { kHub = 1, kCore, kSMS, kPM, kTable, kLastTable = kTable + 2, kCompute, kWork, kPicture, kList, kSpare, kScratch, kPrograms, kBlocks };
    static constexpr uint32_t kProgramsBytes = 2 << 20; // of kPrograms: memory of programs, for Held.cpp
    static constexpr unsigned kTables = kLastTable - kTable + 1; // fewer than the tests have programs
    /// "Physical" addresses, above 4 GiB as on a Pi with enough memory.
    static constexpr uint64_t kTablePhysical = 0x100400000, kScratchPhysical = 0x102000000;
    static uint64_t physical(Block block) { return 0x120000000ull + (static_cast<uint64_t>(block) << 24); }
    static V3DWords words(Block block) { return V3DWords(reinterpret_cast<void *>(static_cast<uintptr_t>(block) << 32)); }

    // what is wrong with it
    uint32_t coreIdent0 = 0x07443356;
    uint32_t smsStuckAt = 0;
    bool firmwareIsSilent = false, firmwareHasNoClock = false;
    unsigned busyFirmware = 0, failingPower = 0, wrongIdentities = 0; // the next so many times: no answer, no power, words of no GPU
    uint32_t patch = 7;  // or 10: the GPU of later Pi 5s, V3D 7.1.10, which has 3 slices and reads a draw's shader record otherwise
    bool noInterrupts = false, neverDone = false, wrongWord = false, noFaults = false, binnerIsFull = false;
    bool asksOn = false;           // the binner's question stands in the status again, whoever clears it, until there is memory
    unsigned binnerWantsMore = 0;  // times the binner asks for memory before it is done
    bool feedsBinner = false;     // the GPU is configured to give it pieces
    std::function<V3DSpace *()> borrower; // whose binner it is; none: the kext's own
    unsigned piecesGiven = 0;
    bool askedBefore = false;          // a binner asked and ended without an answer: it is told once more as soon as somebody listens
    uint32_t foundInSpare = 0;         // what binners found in the pieces, before they wrote there
    /// The binner's list and the renderer's: each takes `takes` microseconds, and is at another place every `moves` of them; 0: at the same one
    /// all the time
    struct Pace { uint64_t takes = 0, moves = 0; } lists[2];
    uint32_t loses = 0;                // bits of the core's status whose next interrupt does not come
    bool binnerFaults = false;         // and is through all the same
    bool hubIsLate = false;            // the handler for its fault comes only after the one for its end
    bool endsWithinHubHandler = false; // the binner's end comes while another processor is in the hub's handler, at its last register
    bool asksAtItsEnd = false;         // a binner asks for memory in the moment in which it is through without
    bool endsBeforeItsAnswer = false;  // a binner that asked is through before it is given any
    /// The kext's: how long a thread looks before it sleeps. A job is over only when it sleeps, or while it looks if `endsWhileWatched`.
    uint32_t watches = 30;
    bool endsWhileWatched = false;
    unsigned stuckFlushes = 0;         // the next flushes of the cache at a change of tables that never end
    uint32_t stainAt = ~0u, stain = 0;
    std::function<void()> beforeMeasuring; // for the tests of V3DMeasure: once the self-test has passed
    unsigned failingResets = 0;        // the next resets that never end
    bool interruptsInReset = false;    // interrupts come while a reset is under way
    uint32_t rest = 0;                 // V3DGPU::Configuration::rest
    uint32_t standsAtReset = 0;        // what the last reset met: the interrupts' status of both blocks, and what was not masked
    unsigned latchesAtReset = 0;       // from this reset on the top bit of the power controller's word stands, as it does when an interrupt line stays up
    bool smsLatched = false;
    bool strayInterrupts = false;      // the test calls the handlers at any time from another thread; all its jobs end
    /// Bits of the core's interrupt status that this driver has no name for: every reset leaves them standing, and nothing masked
    uint32_t strange = 0;
    uint32_t leaks = 0;                // bits of the core's status that hold its line whether they are masked or not
    bool leaksStay = false;            // and that cannot be cleared
    /// The core's line is up with nothing in the status, whatever is masked, until so many resets have been tried
    unsigned resetsUntilQuiet = 0;
    /// The same for either line, by V3DLineNotes::Line, until something is done or a time has come
    enum Hold { kFree, kUntilTime, kUntilCleared, kUntilLetGo, kWhileUnmasked, kForEver };
    struct Held { Hold hold = kFree; uint64_t time = 0; } held[2];
    uint32_t burst = 0;                // microseconds for which each reset leaves the core's line so
    bool hasMasks = true;              // the core's register 0x5c is there; else reading it ends the machine
    std::vector<unsigned> asked;       // the lines that somebody has turned on to see whether they are up
    bool isUp(unsigned line);
    /// V3DLineFunction, for V3DGPU::askLinesBy()
    static bool askLine(void *context, unsigned line, uint32_t microseconds);
    uint32_t mostServed = 0;           // the most interrupts that came one after the other
    bool queueStatusIsSilent = false;  // the bit that says that a list runs does not
    uint32_t listGoesOn = 0;           // microseconds that a list takes that has more in it after the end of its picture
    /// Instead of wait(): it has the job to run, on any thread.
    std::function<void(std::function<void()> job, uint32_t done)> waiting;
    std::function<void()> copying;     // while the copy unit has a job
    std::function<void()> statusRead;  // once, after the core's interrupt status was read
    bool copyHangs = false;
    std::function<uint32_t()> copyStatus; // what the unit's status says instead of 0
    bool copyIsNotTold = false;        // it comes to its end, which only the status says
    uint32_t copies = 0;               // that it has begun
    std::function<void()> program;     // what a compute job does instead of the self-test's program; it may use translate()
    std::vector<uint32_t> resetStates; // what the power controller's reset word says, look after look, after each reset; then 0
    unsigned looksAtReset = 0;
    uint32_t afterReset = 0;           // and the memory unit's control register
    uint32_t dead = 0;                 // settings of the memory unit that are there and do nothing
    bool hidesWrites = false;          // a write to a page that may only be read is stopped and not told

    // for Held.cpp
    std::function<void()> during;      // a list has begun, or goes on with the memory that it was given
    bool hangs = false;                // a job does its work and then never ends
    unsigned stuckForgets = 0;         // the next times that the memory unit is told to forget and stays at work, until a reset
    bool keepsWhatItReads = false;     // the cache gives a word that a job has read again, until it is emptied
    uint32_t spareMark = 0x5ec7e7;     // what a binner writes into the memory that it is given
    bool asleep = false;               // the thread waits as the kext's does, by V3DGPU::waitAsleep()
    std::function<bool()> wakes;       // then: whether it is woken at once, for nothing
    static std::atomic<int> allocations; // so many more come, and then one that fails. Negative: none does

    // what happened to it
    bool clocked = false, resetLineReleased = false, powered = false;
    std::atomic<bool> running = false;
    bool wedged = false, binned = false, resetFails = false;
    uint32_t smsPolls = 0, resets = 0, triedResets = 0, translationFlushes = 0;
    std::atomic<uint32_t> coreInterrupts = 0, hubInterrupts = 0;
    std::vector<uint32_t> pmWrites;
    std::atomic<uint64_t> microseconds = 0;
    std::vector<std::string> log;      // of v3dError(), which is not for several threads at once
    std::vector<std::string> details;  // of v3dDetail(), likewise
    std::map<uint32_t, uint32_t> translations; // the GPU's copies of entries, by page
    /// The other cache on that way, between the table in memory and the translations: words of the table as they were read. A translation is made from it, so that whoever empties the
    /// translations alone gets the old entry again.
    std::map<uint32_t, uint32_t> tableWords;
    void forgetsByItself() { translations.clear(); tableWords.clear(); } // the GPU may do that at any time
    unsigned tableChanges = 0;
    std::atomic<uint32_t> drawn = 0;   // lists that the renderer began
    std::atomic<uint32_t> startsAtOnce = 0; // lists that were started without a barrier right before
    std::atomic<uint32_t> startsUnsettled = 0; // sortings, kernels and copies that were started while the zeros over the last job's end might not have arrived: none, in any test
    std::atomic<uint32_t> accesses = 0;            // to the registers of the hub and the core
    bool leavesMemory = false;         // the test has not given back all: the model does not look for what was left
    bool cachesEmptied = false;        // since the last job
    bool slicesCleared = false;        // the caches in the slices, of programs, uniforms and textures, likewise
    /// Called for each entry that the GPU copies, and before it throws all of them away.
    std::function<void(uint32_t entry)> copied;
    std::function<void()> forgetting;
    /// Called when what was in the caches has been brought to memory.
    std::function<void()> brought;
    V3DGPU gpu = {};

    Model();
    ~Model();
    /// As the driver does it: clock, reset line, power.
    IOReturn powerUp();
    /// All of it as the kext does it, the identity too, with as many tries
    IOReturn start(V3DIdentity *identity, V3DStart::Report *report);
    /// The kext's tables and its own addresses. kSpare is what binners are lent, if `feedsBinner`.
    V3DMemory memory;
    V3DSpace *own;
    /// powerUp(), then the self-test's memory mapped and the GPU configured.
    void prepare();
    void configure();

    /// A word of a block, as it is
    std::atomic<uint32_t> &cell(Block block, uint32_t at);
    /// An entry of the table that the program has, as the GPU would find it; 0 also if it has no table
    uint32_t entry(const V3DSpace *space, uint32_t address);
    /// Where the GPU finds an address, or a fault
    bool translate(uint32_t address, bool write, uint64_t *physical);
    /// For a job: a word through the cache. false: a fault. What is stored finds its fault later, when the cache is cleaned.
    bool load(uint32_t address, uint32_t *value);
    void store(uint32_t address, uint32_t value) { _combined.push_back({ address, value }); _read.erase(address); }
    bool goesOn = false;               // a program goes on after a fault
    /// The binner comes to its end now: for a test that chooses the moment.
    void endSorting() { binned = true; raise(kCore, 1 << 1); }
    /// A bit in the status, and the handler for it, on this thread
    void raise(Block block, uint32_t bit);
    bool listens(Block block, uint32_t bit) { return (unmasked(block) & bit) != 0; }
    bool isBusy() const { return _job != nullptr; }
    /// The job that runs is over at this moment.
    void endNow() { std::exchange(_job, nullptr)(); }
    /// Called once, when the driver has the caches forget what they have read
    std::function<void()> emptied;
    /// Called for each word that is written to the core. true: the model does no more about it.
    std::function<bool(uint32_t at, uint32_t value)> takes;
    /// V3DGPU::Configuration's wait: runs the job that was started, if any, and the one that its end starts.
    void wait(uint32_t done, uint32_t limit);

    void tick();
    uint32_t read(Block block, uint32_t at);
    void write(Block block, uint32_t at, uint32_t value);
    static IOReturn firmware(void *context, uint32_t tag, uint32_t *words, uint32_t count);

private:
    std::unique_ptr<std::atomic<uint32_t>[]> _cells[kBlocks];
    std::atomic<uint32_t> _unmasked[2] = {}; // the hub's and the core's interrupts
    std::vector<std::pair<uint32_t, uint32_t>> _cache; // words that jobs wrote, by the GPU's address
    std::vector<std::pair<uint32_t, uint32_t>> _combined; // before that: what programs wrote stays with the texture unit until it is told to hand it on
    unsigned _wordsWork = 0, _translationsWork = 0; // so many reads yet show each of the two at work
    std::function<void()> _job;                  // started, and not run yet
    bool _serving = false, _powerFails = false, _starts = false;
    bool _lost = false; // the SoC's power manager pulled the reset line of the GPU while it was powered: it never comes back, as a V3D 7.1.10 does not
    std::atomic<bool> _asked = false;
    std::atomic<bool> _endWaits = false;                     // the binner's, for the hub's handler
    bool _hubWaits = false;                      // its handler has still to come
    unsigned _list = 2;                          // the list that runs, 0 or 1
    uint64_t _listBegan = 0;
    uint64_t _listEnds[2] = {};                  // when the binner's and the renderer's list is through

    std::atomic<uint32_t> &unmasked(Block block) { return _unmasked[block == kCore]; }
    void clearRegisters();
    void clean();
    uint32_t smsState(uint32_t busy);
    bool runJob(uint32_t limit);
    void serve();
    void sleep(uint32_t done, uint32_t limit);
    bool find(uint32_t address, bool write, Block *block, uint32_t *offset);
    std::map<uint32_t, uint32_t> _read; // words that the cache has, by the GPU's address, if it `keepsWhatItReads`
    void start(unsigned list, void (Model::*job)());
    void dispatch();
    void copyPicture();
    uint32_t _unit[13] = {}; // the copy unit's registers from 0x708 on, as they were when it was started
    bool moveByte(uint32_t address, bool write, uint8_t *byte);
    void bin();
    void moreForBinner();
    void render();
};

#define CHECK(condition) do { if (!(condition)) { checkFailed(__FILE__, __LINE__, #condition); } } while (0)
[[noreturn]] void checkFailed(const char *file, int line, const char *condition);
