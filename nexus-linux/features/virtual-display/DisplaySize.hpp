#pragma once

namespace nexus {

struct DisplaySize {
    int width = 0;
    int height = 0;
};

// The size of the new monitor for a viewer's screen in pixels: even numbers, at most 3840×2160,
// scaled down with the same shape when the screen is larger. Smaller than 640×480 is no monitor.
bool virtualDisplaySize(int screenWidth, int screenHeight, DisplaySize& out);

// The frame rate offered on the page: 120 from 120 up, else 60.
int virtualDisplayRate(int saved);

}
