#pragma once

#include "canvas.h"

// What stands in the cover's square while the visualizer runs (chosen in the Mac app).
enum CoverKind { COVER_ART, COVER_1113, COVER_GLOBE, COVER_SENTIA, COVER_KINDS };

// A spinning wireframe in glow indices (0 dark .. GLOW_LEVELS - 1 bright), filling [x0, x0 + w) x
// [y0, y0 + h); nearer edges brighter, a punch on each beat.
void drawLogo(int kind, Canvas& c, int x0, int y0, int w, int h, float spin, float tilt, float punch);
