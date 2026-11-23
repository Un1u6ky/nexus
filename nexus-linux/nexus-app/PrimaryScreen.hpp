#pragma once

class QScreen;

namespace nexus {

// GNOME's primary monitor. Qt on Wayland calls the first output primary, which moved the shared pointer's
// edges and the remote desktop's default to another monitor; XWayland knows the real one.
QScreen* primaryScreen();

}
