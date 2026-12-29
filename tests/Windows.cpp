// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  Windows.cpp
//
//  Windows of WindowServer's and of programs' own, whose pictures come and go in any order: programs that attach, draw, look, change sizes and end while
//  WindowServer shows their pictures and closes the windows. Each picture is released once by each who held it, and nobody gets another program's.
//

#include "Held.h"
#include <cstdio>
#include <cstdlib>
#include <random>
#include <thread>
#include <vector>
#include "Model.h"
#include "V3DHandles.h"
#include "V3DWindows.h"

namespace {

constexpr int kPrograms = 5, kMakers = 2;
constexpr uint32_t kNumbers = 6;

struct Picture {
    std::atomic<int> references = 1;
    uint64_t life;        // of the program that made it
    V3DWindows::Size size;
};

struct Desk {
    V3DWindows all;
    std::atomic<int> pictures = 0;
    std::atomic<uint64_t> lives = 0;
    std::atomic<uint32_t> given = 0, taken = 0, shown = 0, ended = 0;

    static void hold(void *picture) { static_cast<Picture *>(picture)->references++; }
    void
    release(void *held)
    {
        Picture *picture = static_cast<Picture *>(held);
        if (picture != nullptr && --picture->references == 0) {
            pictures--;
            delete picture;
        }
    }
    void
    close(V3DWindows::Window *window)
    {
        for (void *picture : all.close(window).pictures) {
            release(picture);
        }
    }

    /// WindowServer, whose windows are for the first program that comes. BroadcomV3D71SurfaceClient
    void
    makes(uint32_t seed, uint32_t steps)
    {
        std::mt19937 random(seed);
        std::vector<V3DWindows::Window *> windows;
        for (uint32_t i = 0; i < steps; i++) {
            const uint32_t what = random() % 12;
            if (windows.empty() || (what == 0 && windows.size() < 4)) {
                V3DWindows::Window *window = all.open(nullptr);
                CHECK(window != nullptr && all.name(window, 1 + random() % kNumbers, 4) && all.shape(window, { 1 + random() % 3, 1 }));
                windows.push_back(window);
                continue;
            }
            const size_t at = random() % windows.size();
            if (what == 1) {
                close(windows[at]);
                windows.erase(windows.begin() + static_cast<long>(at));
            } else if (what == 2) {
                CHECK(all.shape(windows[at], { 1 + random() % 3, 1 }));
            } else if (Picture *picture = static_cast<Picture *>(all.copy(windows[at], random() % 2, hold))) {
                CHECK(picture->references > 0 && picture->size.width - 1 < 3);
                shown++;
                release(picture);
            }
        }
        for (V3DWindows::Window *window : windows) {
            close(window);
        }
    }

    /// A program, which ends now and then: another one is at the same address then. BroadcomV3D71UserClient
    void
    draws(const void *task, uint32_t seed, uint32_t steps)
    {
        std::mt19937 random(seed);
        uint64_t life = ++lives;
        V3DWindows::Window *own = nullptr; // one that it has opened for itself
        for (uint32_t i = 0; i < steps; i++) {
            const uint32_t what = random() % 40, number = 1 + random() % kNumbers, place = random() % 2;
            const V3DWindows::Size size = { 1 + random() % 3, 1 }, none = {};
            V3DWindows::State state;
            if (what == 0) {
                if (own != nullptr) {
                    close(own);
                    own = nullptr;
                }
                all.leave(&life);
                life = ++lives;
                ended++;
            } else if (what == 1 && own == nullptr) {
                own = all.open(task);
                CHECK(own != nullptr && all.name(own, number, 4) && all.shape(own, size));
            } else if (what < 10) {
                (void)all.attach(number, task, &life, random() % 2 ? &none : &size, &state);
            } else if (what < 25) {
                pictures++;
                Picture *picture = new Picture{ .life = life, .size = size };
                void *old = nullptr;
                const bool good = all.give(number, task, place, size, picture, &old);
                CHECK(good || old == nullptr);
                given += good;
                release(good ? old : picture);
            } else if (Picture *picture = static_cast<Picture *>(all.copy(number, task, place, hold))) {
                if (picture->life != life) {
                    printf("a program is given the picture that program %llu left in window %u\n", static_cast<unsigned long long>(picture->life), number);
                }
                CHECK(picture->life == life);
                taken++;
                release(picture);
            }
        }
        if (own != nullptr) {
            close(own);
        }
        all.leave(&life);
    }
};

} // namespace

void
aWindowsPicturesAreNobodyElses()
{
    const char *seed = getenv("HELDSEED"), *rounds = getenv("HELDROUNDS");
    const uint32_t first = seed != nullptr ? static_cast<uint32_t>(atoi(seed)) : 1, count = rounds != nullptr ? static_cast<uint32_t>(atoi(rounds)) : 2;
    for (uint32_t i = first; i < first + count; i++) {
        Model m; // for the memory that is counted
        Desk desk;
        static constexpr char kTasks[kPrograms] = {};
        CHECK(desk.all.allocateLock());
        std::vector<std::thread> threads;
        for (int n = 0; n < kMakers; n++) {
            threads.emplace_back([&, n] { desk.makes(i * 100 + static_cast<uint32_t>(n), 20000); });
        }
        for (int n = 0; n < kPrograms; n++) {
            threads.emplace_back([&, n] { desk.draws(&kTasks[n], i * 100 + 50 + static_cast<uint32_t>(n), 20000); });
        }
        for (std::thread &thread : threads) {
            thread.join();
        }
        desk.all.destroyLock();
        CHECK(desk.pictures == 0);
        printf("    order %u: %u pictures given, %u taken back, %u shown; %u programs ended\n", i, desk.given.load(), desk.taken.load(), desk.shown.load(), desk.ended.load());
    }
}

/// BroadcomV3D71UserClient::attachWindow() on one thread while discardAll() closes the connection on another: whichever is first, the window is free for the next program then.
void
aConnectionThatClosesKeepsNoWindow()
{
    struct Nothing {
        void retain() {}
        void release() {}
    };
    Model m; // for the memory that is counted
    V3DWindows all;
    CHECK(all.allocateLock());
    const V3DWindows::Size size = { 2, 1 }, none = {};
    V3DWindows::Window *window = all.open(nullptr);
    CHECK(window != nullptr && all.name(window, 1, 4) && all.shape(window, size));
    static constexpr char kTasks[2] = {};
    uint32_t attached = 0;
    for (int round = 0; round < 300; round++) {
        V3DHandles<Nothing> handles;
        CHECK(handles.allocate());
        std::atomic<int> ready = 0;
        bool had = false;
        std::thread attaches([&] {
            V3DWindows::State state;
            for (ready++; ready != 2;) {
            }
            had = handles.whileOpen([&] { return all.attach(1, &kTasks[0], &handles, &none, &state); });
        });
        for (ready++; ready != 2;) {
        }
        for (int i = 0; i < round % 30; i++) {
            std::this_thread::yield();
        }
        CHECK(!handles.closeAll([&] { all.leave(&handles); }, [](Nothing *) {}));
        attaches.join();
        attached += had;
        V3DWindows::State state;
        CHECK(!handles.whileOpen([&] { return all.attach(1, &kTasks[0], &handles, &none, &state); })); // a call that comes later still
        CHECK(all.attach(1, &kTasks[1], &size, &none, &state)); // the next program
        all.leave(&size);
        handles.destroy();
    }
    printf("    the call was first %u times of 300\n", attached);
    (void)all.close(window);
    all.destroyLock();
}
