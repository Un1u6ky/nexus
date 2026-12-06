#include "TrackpadGesture.hpp"

#include <utility>

namespace nexus {

TrackpadGesture::TrackpadGesture(Key key) : key_(std::move(key)) {}

void TrackpadGesture::tap(TrackpadKey key) {
    key_(key, true);
    key_(key, false);
}

void TrackpadGesture::switchWorkspace(WorkspaceKeys desktop, bool previous) {
    key_(TrackpadKey::Meta, true);
    if (desktop == WorkspaceKeys::Plasma) {
        key_(TrackpadKey::Control, true);
        tap(previous ? TrackpadKey::Left : TrackpadKey::Right);
        key_(TrackpadKey::Control, false);
    } else {
        tap(previous ? TrackpadKey::PageUp : TrackpadKey::PageDown);
    }
    key_(TrackpadKey::Meta, false);
}

}
