// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DGPU.h
//  BroadcomV3D71
//
//  Jobs on a GPU that is up, one at a time: compute, and the two halves of drawing.
//

#pragma once

#include "V3DCopy.h"
#include "V3DLineNotes.h"
#include "V3DPlatform.h"

/// Waits until V3DGPU::isFinished(done) or for `limit` microseconds.
typedef void (*V3DWaitFunction)(void *context, uint32_t done, uint32_t limit);
/// More memory for the binner's tile lists, which ran out: the GPU's address and the bytes of a piece. false: there is none.
typedef bool (*V3DOverflowFunction)(void *context, unsigned piece, uint32_t *address, uint32_t *bytes);

/// `groups` workgroups of 16 invocations, which one QPU runs at once.
struct V3DComputeJob {
    uint32_t code;          // GPU address of the program, 8-byte aligned. It has no shared memory.
    uint32_t threads;       // 2 or 4
    bool singleSegment;
    uint32_t uniforms;
    uint32_t groups;
};

/// The first half of drawing: which triangles touch which tile. All addresses are the GPU's.
struct V3DBinJob {
    uint32_t start, end;                // the command list; its end is past the last command
    uint32_t tileState;                 // 256 bytes a tile, 4 KiB aligned
    uint32_t tileLists, tileListsBytes; // where the tiles' lists go. There is no more when it is full.
};

/// What is known about a job that did not end well.
struct V3DFailure {
    uint64_t address;                   // a fault's
    uint32_t coreStatus, queueStatus;
};

/// What the handlers saw last, for a debugger that has halted a processor which does not leave them: reading the GPU's own registers from
/// there can end in a panic. Its address is the kext's symbol.
struct V3DLastInterrupts {
    uint32_t core, hub;     // the status registers as they were read
    uint32_t count;         // of interrupts that no job accounts for
    uint32_t inReset;       // of all that came during a reset
};
extern "C" V3DLastInterrupts v3dLastInterrupts;

class V3DGPU {
public:
    /// So many more than kInterruptsOfAJob for each job, and the line is given up (isStuck()). A job tells one to three.
    static constexpr uint32_t kMostInterrupts = 1000, kInterruptsOfAJob = 16;
    struct Configuration {
        V3DWords hub, core, sms;
        uint64_t pageTable, scratch;    // physical; scratch is a page that takes what goes to illegal addresses
        V3DWaitFunction wait;
        void *waitContext;
        V3DOverflowFunction overflow; // may be null: a binner that runs out of memory fails
        void *overflowContext;
        uint32_t mostInterrupts = kMostInterrupts;
        const uint32_t *changes = nullptr; // V3DTables::changes(); without it the translations are forgotten before every job
        V3DWords spare = {};    // the page at `scratch` for the processor, 4 KiB: recover() empties it
        /// Microseconds, or 0 for not at all: before a reset the interrupts are masked and cleared, the MMU lets go of its fault, all of that has arrived, and so long it rests. An interrupt line that
        /// stays up for good was the hub's, some milliseconds after a fault and its reset, and nearly only where another processor ran the handler: the reset may overtake the handler's last write.
        uint32_t rest = 0;
    };

    /// In `failure().coreStatus` after bin(): the binner ran out of memory for its tile lists.
    static constexpr uint32_t kBinnerFull = 1 << 2;
    /// The same, of a copy: the unit says that it is through, and nobody was told. No bit of the core's status.
    static constexpr uint32_t kCopyDone = 1u << 31;
    /// The most pieces of memory that a job's binner is given after its own
    static constexpr unsigned kMostOverflows = 4;

    void configure(const Configuration &configuration) { _c = configuration; }

    /// After power-up, or a reset: translation, caches, interrupts.
    IOReturn initialize();
    /// Gets a GPU back that has faulted or hangs. The page table lives in memory and stays. After an error nothing here may be used but
    /// recover(): the registers of a GPU that is still in its reset cannot be read, which is a bus error, which is a panic.
    IOReturn recover();
    /// recover() is at work or has failed. From any context: interrupt handlers do nothing then.
    bool isInReset() const { return __atomic_load_n(&_inReset, __ATOMIC_SEQ_CST); }
    /// There is no GPU that could be used: it did not start. Nothing here touches a register then, which would be a bus error, and as it never
    /// had a job or a table, it has nothing to forget. Before anything else, and before interrupts.
    void setAbsent(bool absent) { _absent = absent; }
    bool isAbsent() const { return _absent; }
    /// An interrupt came again and again without an end, and whatever the handler did the line stayed up: it is to be turned off. The job fails
    /// then, and recover() is needed. From any context.
    bool isStuck() const { return __atomic_load_n(&_stuck, __ATOMIC_SEQ_CST); }
    /// The core's line stays up although its status says nothing: seen on a V3D 7.1.10, whatever was masked and through every
    /// reset, while its jobs ended as they should. So the lines are to be turned off, and whoever waits calls look() now and then. Nothing fails.
    bool looksItself() const { return __atomic_load_n(&_looks, __ATOMIC_SEQ_CST); }
    /// What the handlers do, without an interrupt
    uint32_t look();
    /// Between jobs: the lines count again, and are to be turned on. If one is still up looksItself() is soon true again.
    void listenAgain();
    /// Without it nobody finds out why a line stays up. Before the first job. `readsMasks`: whether the core's register of its masks may be read.
    /// It was read on a 7.1.10 and on no other, and a register that is not there ends the machine.
    void askLinesBy(V3DLineFunction ask, void *context, bool readsMasks) { _askLine = ask; _askContext = context; _readsMasks = readsMasks; }
    /// Between jobs, while looksItself(): notes how things are, and does the least first and then more, but no reset, until the line is quiet.
    /// It takes some 20 ms at most, and all of it is as it was after that. Returns whether the line is quiet. In V3DLineNotes.cpp, as the next one.
    bool examineLine(V3DLineNotes *notes);
    /// Whether it is quiet now, after a reset or later; true if nobody can tell.
    bool examineAgain(V3DLineNotes *notes, bool afterReset);
    const V3DLineCalls &calls(V3DLineNotes::Line line) const { return _calls[line]; }
    /// Masks every interrupt: before handlers come, and before they go away.
    void silence();

    /// These run a job to its end and say how long the GPU took for it. After an error, recover():
    ///  - kIOReturnVMError: an address that is not mapped, or not writable, also if that was found only when what the job wrote left the
    ///    caches after it
    ///  - kIOReturnTimeout: it stood still for `limit` microseconds, or was not through after kMostLimits times as long. A done bit in `failure().coreStatus` means that the job finished and its interrupt
    ///    got lost, or that its list went on after it.
    ///  - kIOReturnNotResponding: caches or translations did not flush
    static constexpr uint32_t kMostLimits = 3;
    IOReturn compute(const V3DComputeJob &job, uint32_t limit, uint32_t *microseconds);
    /// The same with the registers' words as a program's compiler made them
    IOReturn compute(const uint32_t config[7], uint32_t limit, uint32_t *microseconds);
    /// Copies a picture with the unit for that, which is in the hub and tells its end there. The addresses are not looked at.
    IOReturn copy(const V3DCopy::Words &words, uint32_t limit, uint32_t *microseconds);
    IOReturn bin(const V3DBinJob &job, uint32_t limit, uint32_t *microseconds);
    /// Draws the tiles that bin() has sorted.
    IOReturn render(uint32_t start, uint32_t end, uint32_t limit, uint32_t *microseconds);
    /// bin() and render() in one: whoever sees the binner's end first starts the renderer, the interrupt's handler as well, so that the GPU does
    /// not wait for a thread to be woken between the two. `limit` is for each of them, as above. *renders: the renderer was started, so that what
    /// failed is its half. *binMicroseconds is known then, and *renderMicroseconds if all went well.
    IOReturn draw(const V3DBinJob &job, uint32_t start, uint32_t end, uint32_t limit, bool *renders, uint32_t *binMicroseconds,
                  uint32_t *renderMicroseconds);
    const V3DFailure &failure() const { return _failure; }
    /// A fault came after its job was over and told as done. The GPU needs recover() before the next job, which would fail.
    /// So does one that is stuck.
    /// The table that recover() loads. No register is written now: for a GPU that may be at work still.
    void willUseTable(uint64_t table) { _c.pageTable = table; }
    /// After a reset that a failed copy caused: the copy unit says what it said before its first copy since the start, and has told no end and no bad address
    /// since. Which bit says that it works is not known, so any other word counts as work.
    bool copyRests(uint32_t *status) const;
    bool hasFaulted() const { return __atomic_load_n(&_hubEvents, __ATOMIC_ACQUIRE) != 0 || isStuck(); }

    // For V3DMeasure only
    struct MemoryUnit { uint32_t words, control, table, spare; }; // its registers 0x1000, 0x1200, 0x1204, 0x1230
    MemoryUnit memoryUnit() const;
    struct ResetNotes {
        static constexpr unsigned kMost = 24;
        struct State { uint32_t microseconds, reset, power; } states[kMost]; // the power controller's words, whenever one has changed
        unsigned count;
        uint32_t microseconds; // for which it was looked
        MemoryUnit unit;       // right after the reset, before anything is written there
    };
    /// A reset that is watched for some milliseconds, then another one. Only between jobs, and recover() has to follow, as after an error.
    IOReturn resetAndWatch(ResetNotes *notes);
    /// Whether the memory unit says at once that it is at work: each of its two commands to forget is given, and its register read right after, one time after the other
    struct Signs { uint32_t words[4], control[4]; };
    Signs forgetAndLook();
    /// The hub's bits for the bad accesses since the last job began
    /// What the core and its queue for compute jobs say now, and which ends the handler has noted
    struct Now {
        uint32_t core, queue, events;
        bool computed; // the core says that a compute job is through, whether the handler has come or not
    };
    Now now() const;
    /// From now on a job whose time is over is asked for itself, and is right if it has ended without an interrupt. Not before the self-test, which has to find out whether interrupts come.
    void askAtTheEnd() { _asksAtTheEnd = true; }
    /// How many ends were found so, a binner's before its renderer among them. When such a half was through nobody knows, so its microseconds are told as 0.
    uint32_t lostEnds() const { return _lostEnds; }
    /// What the hub's interrupts say now, whether the handler has come or not
    uint32_t hubStatus() const { return _c.hub.read(0x50); }
    uint32_t faultKinds() const { return __atomic_load_n(&_hubEvents, __ATOMIC_ACQUIRE); }

    /// The next job is another program's: translates by the table at `table` from now on, also after a recover(). What the caches keep
    /// they keep by a program's addresses, so they are emptied first. Only between jobs. false: it does not answer, and needs recover().
    bool useTable(uint64_t table);
    /// Makes the GPU forget its copies of the page table. Only between jobs. false: it does not answer.
    bool forgetTranslations() { return flushTranslations(); }
    /// The same before a job, if a table has changed since the last time: the job finds it done. A unit that does not answer is so no fault of the job's.
    /// Before initialize(), which has to forget everything anyway, no register is touched.
    bool followTables();

    /// The two queues that run command lists, and what their status registers were seen to say
    enum Queue : unsigned { kBinner, kRenderer, kListQueues, kCompute = kListQueues, kCopy };
    struct QueueStatus {
        uint32_t during, after; // while a job ran, all bits seen; and last, once it was over
        uint32_t microseconds;  // from its interrupt until the queue stood still
        bool isChecked;         // a job whose queue does not stop is a failure
    };
    /// Whether a queue still runs after its job's interrupt can be read from its status, as far as is known: the bit is the one that
    /// Broadcom documents for the VideoCore IV. So it counts only if the self-test's jobs have shown it, set while they ran and clear
    /// after them: those are to run between learnQueues(true) and learnQueues(false).
    void learnQueues(bool learns);
    const QueueStatus &queueStatus(Queue queue) const { return _queues[queue]; }

    /// In interrupt context; whether the interrupt was the GPU's.
    bool handleCoreInterrupt();
    bool handleHubInterrupt();
    /// For V3DWaitFunction.
    bool isFinished(uint32_t done) const;
    /// Looks for the end of the job without sleeping, for `limit` microseconds at most: most jobs are over sooner than a thread is put to
    /// sleep and woken again. Returns isFinished(). If that is false the thread may sleep: an interrupt from now on finds isWatched() false.
    bool watch(uint32_t done, uint32_t limit);
    /// The whole of a V3DWaitFunction but for the sleeping: watch() for `watches` microseconds, then `sleep(microseconds)`, which an interrupt ends sooner, until the
    /// job is over or `limit` is. While looksItself() no interrupt comes, and this looks now and then: the longer it has waited the more rarely, from
    /// kShortestPause to kLongestPause microseconds.
    static constexpr uint32_t kShortestPause = 50, kLongestPause = 1000;
    template <typename Sleep>
    void
    waitAsleep(uint32_t done, uint32_t limit, uint32_t watches, Sleep sleep)
    {
        const uint64_t began = v3dUptimeMicroseconds();
        if (watch(done, limit < watches ? limit : watches)) {
            return;
        }
        while (!isFinished(done)) {
            const uint64_t spent = v3dUptimeMicroseconds() - began;
            if (spent >= limit) {
                return;
            }
            uint32_t pause = static_cast<uint32_t>(limit - spent);
            if (looksItself()) {
                const uint64_t eighth = spent / 8, wanted = eighth < kShortestPause ? kShortestPause : eighth < kLongestPause ? eighth : kLongestPause;
                pause = wanted < pause ? static_cast<uint32_t>(wanted) : pause;
            }
            sleep(pause);
            if (looksItself()) {
                look();
            }
        }
    }
    /// For the interrupt's handler, after handle...Interrupt(): a thread looks, and nobody has to be woken.
    bool isWatched() const { return __atomic_load_n(&_watched, __ATOMIC_SEQ_CST); }
    /// Likewise: whether a thread is to be woken. Not if one looks, nor if the job goes on by itself, from the binner to the renderer.
    bool hasToWake() const { return !isWatched() && isFinished(__atomic_load_n(&_awaited, __ATOMIC_SEQ_CST)); }

    /// How the threads waited for the GPU, since the last call
    struct Waits {
        uint32_t count, watched;    // watched: were over within watch()
        uint32_t lateMicroseconds;  // from the interrupts until the threads went on
        uint32_t flushes, flushMicroseconds; // times that the GPU was made to forget its translations, and how long that took in all
    };
    Waits takeWaits();

    /// What the interrupts' handlers met that should not be, since the last call
    struct Strange {
        uint32_t core, hub;     // status bits that nobody expects, which held a line
        uint32_t stuckWith;     // the status when a line did not go quiet
        uint32_t afterReset;    // the core's status right after resets
        uint32_t inReset;       // interrupts that came during resets
    };
    Strange takeStrange();
    /// One reset: the power controller's word (sms 0x000) around it. Its top bit stood in every start in which an interrupt line stayed up and somebody looked, and in no other
    /// (28 December 2026, 14 of 219 starts of a V3D 7.1.10). No reset takes it away, and nobody knows what it means: so it is noted when it comes.
    struct Reset {
        static constexpr uint32_t kTopBit = 1u << 31;
        uint32_t number;            // since the start
        uint32_t before, after;
        uint32_t atRest;            // and once more when all is set up and interrupts may come
        bool ended;                 // else the GPU did not come out of it, and nothing of it may be read
        uint32_t core, hub;         // the interrupts' status right before it: a job's end that nobody has answered may stand there. 0 after a reset that did not end
        uint32_t sinceInterrupt;    // microseconds from the last one that told something, or V3DLineNotes::kNever
        uint32_t interrupts;        // that came during it
        uint32_t rested;            // Configuration::rest, if it was kept
        /// It fits into a line of the log.
        void print(char *buffer, size_t bytes) const;
    };
    const Reset &lastReset() const { return _reset; }
    /// For a check on purpose: the handlers leave every interrupt as it is, so that a job's end holds the line without end.
    void ignoreInterrupts(bool ignores) { __atomic_store_n(&_ignores, ignores, __ATOMIC_SEQ_CST); }
    bool ignoresInterrupts() const { return __atomic_load_n(&_ignores, __ATOMIC_SEQ_CST); }
    /// For the interrupt's handler, which has to turn the line off: one came during a reset.
    void cameInReset();

    /// What programs and the binner wrote goes to memory. false: the GPU does not answer.
    bool cleanCaches();
    /// The same after bin(), for who wants to read the tiles' lists: what the binner's programs wrote may have a bad address that is found only now.
    IOReturn bringWhatWasSorted();

private:
    template <typename Start>
    IOReturn run(uint32_t done, Queue queue, uint32_t limit, uint32_t *microseconds, Start start);
    IOReturn finish(IOReturn result, Queue queue);
    bool flushTranslations();
    uint32_t changesNow() const;
    bool hasStopped(Queue queue);
    IOReturn tellFault();
    IOReturn tellLateFault();
    IOReturn tellTimeout(Queue queue);
    void wait(uint32_t done, uint32_t limit);
    uint32_t position(Queue queue) const;
    void waitWhileItMoves(uint32_t done, Queue queue, uint32_t limit, uint64_t began);
    /// How far draw() is, and who may start the renderer: whoever makes kStarting of kSorting does it, a handler or the thread
    enum Stage : uint32_t {
        kSeparate, // no draw(): bin(), render() or compute()
        kSorting,
        kHeld,     // the thread keeps the renderer from being started
        kStarting, // the binner is through. It stays so if a fault was found.
        kDrawing,
    };
    IOReturn sort(const V3DBinJob &job, uint32_t limit, uint32_t *microseconds, bool draws);
    IOReturn feed();
    Stage stage() const { return __atomic_load_n(&_stage, __ATOMIC_ACQUIRE); }
    bool step(Stage from, Stage to);
    void startRenderer();
    bool holdRenderer();
    void letRendererGo();
    void waitForHandlers();
    bool enterHandler();
    void leaveHandler();
    bool mayGoOn(const V3DWords &block);
    void cameForNothing();
    bool takeCore(uint32_t all);
    bool takeHub(uint32_t all);
    void expectInterrupts();
    bool askIfOver(uint32_t done, Queue queue, uint32_t limit);
    uint32_t taken() const;
    void unmask();
    bool isUp(V3DLineNotes *notes, V3DLineNotes::End tried);
    static void quiet(const V3DWords &block, uint32_t status, uint32_t *seen);
    void tellReset(const Reset &before) const;

    Configuration _c;
    V3DFailure _failure;
    // what the interrupts told
    uint32_t _coreEvents, _hubEvents;
    uint32_t _handlers; // interrupt handlers that are at the registers now
    bool _inReset;
    bool _absent;
    bool _translates; // the memory unit was started, since the last reset
    bool _copies; // the copy unit has a job: its end is expected
    bool _hasCopied;
    uint32_t _copyAtRest; // its status before the first copy
    bool _stuck, _looks;
    bool _ignores;
    uint32_t _interrupts; // that no job accounts for: expectInterrupts()
    uint32_t _causeless;  // likewise, and of those only the ones with nothing in the status
    bool _watched;
    Waits _waits;
    Strange _strange;
    Reset _reset;
    bool _asksAtTheEnd = false;
    uint32_t _lostEnds = 0;
    bool _askedSorting = false, _askedEnd = false; // of the job that runs: the end of draw()'s binner, or of the job, was found so
    bool _learns;
    QueueStatus _queues[kListQueues];
    uint32_t _seenChanges; // of the tables, before the GPU forgot its translations last
    unsigned _overflows; // pieces given to the binner of the job that runs
    uint64_t _eventTime;
    uint32_t _awaited;   // the events that the thread waits for
    uint64_t _began;     // the job that runs, or the binner of draw()
    // of draw(): the renderer's list, and when it was started
    Stage _stage;
    uint32_t _renderStart, _renderEnd;
    uint64_t _renderBegan;
    V3DLineCalls _calls[V3DLineNotes::kLines];
    V3DLineFunction _askLine;
    void *_askContext;
    bool _readsMasks;
};
