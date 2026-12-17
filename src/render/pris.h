#pragma once

#include <stdint.h>

#include "canvas.h"

// A cue from Pris, sent by Show Control (a "LMDP" packet, see net.cpp): a card at the foot of the
// screen with her unicorn, a headline and one short action, over whatever plays. It expires here
// at untilMs (at most 30 s on), whether or not the Mac is still there.
struct PrisCue {
    uint32_t id = 0;
    uint32_t startMs = 0, untilMs = 0;  // millis(); untilMs 0 = none
    char headline[41] = "";
    char action[97] = "";
};

// The first row the card takes this frame (sliding in and out), Canvas::H with none. Rows from
// there down are the card's, drawn in RGB332 whatever the scene's palettes.
int prisTop(const PrisCue& q, uint32_t ms);
void drawPris(Canvas& c, const PrisCue& q, uint32_t ms);
