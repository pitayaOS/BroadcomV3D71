// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Hidden.h
//  BroadcomV3D71MTLDriver
//
//  Draws that nobody can see, as a later one of the same job surely covers all their pixels with opaque colour (BroadcomV3D71Covered.h says which pixels those are). Core Animation fills a window's
//  face six times, one over the other, before anything is drawn on it. V3DHIDDEN=0, or the start argument v3dhidden=0: all of them are drawn. 2, for tools: a draw goes through windows also
//  where that costs more than it spares.
//
//  A draw of which nothing shows is left out: its primitives become commands that do nothing (NOP), and what it tells of the state stays for those after it. One of which a frame shows, as smooth edges
//  reach a pixel or two past what is covered, is drawn once for each side of that frame, through as many clip windows. If these were more than four, only the largest boxes over it count, as many as need
//  no more. The windows have no pixel in common, or a blended draw would come twice there; and none ends within a square of 2 x 2, which the GPU shades together: a function may go by the other three
//  (derivatives of what the tile holds, whether one is a helper). What is done with a draw's commands stands in BroadcomV3D71RenderPass.m (struct Put); here is only which. It is planned for every picture on
//  a slow processor: from the last draw to the first, with no more than a few boxes that are covered, so the time grows with the draws and not with their square.
//

#pragma once

#include "BroadcomV3D71Covered.h"

/// A draw of a job, in the order in which they are drawn
struct BroadcomV3D71Layer {
    const struct BroadcomV3D71Box *boxes; // what BroadcomV3D71Boxes() said of it; NULL: nobody asked, and it may reach all of its window
    uint8_t count;
    struct BroadcomV3D71Box window;
    bool whole;            // as a whole or not at all: its colours may depend on which pixels are drawn with one another, or on the GPU's count
    bool spares;           // it does nothing but give its pixels a colour, the first of the pass: so it may be left out where they are covered
    bool reads;            // it goes by what the tile holds, or that is not known: what is below it has to be right. (What covers may come after such a draw: only where that reads nothing is covered for those before it)
    bool unknown;          // something is drawn between it and the next of which nothing is known here
    uint16_t instructions; // for a pixel
};

/// What of a draw is not drawn
enum { kBroadcomV3D71MostWindows = 4 };
struct BroadcomV3D71Hidden {
    uint32_t draw;
    uint8_t windows;       // through how many it is drawn; 0: it is left out
    struct BroadcomV3D71Box at[kBroadcomV3D71MostWindows];
    uint32_t pixels;       // that the GPU need not colour for it, about; 0 also if it is not known how many these were
};

/// Which draws are hidden, from the last to the first: `most` at most, of which no more than `mostCut` go through windows. `anyway`: also where that costs more. Returns how many
uint32_t BroadcomV3D71Hides(const struct BroadcomV3D71Layer *layers, uint32_t count, bool anyway, struct BroadcomV3D71Hidden *hidden, uint32_t most, uint32_t mostCut);
