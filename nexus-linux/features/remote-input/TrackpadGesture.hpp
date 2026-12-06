#pragma once

#include <functional>

namespace nexus {

enum class TrackpadKey { Meta, Control, PageUp, PageDown, Left, Right, Enter, Backspace };
enum class WorkspaceKeys { Gnome, Plasma };

class TrackpadGesture {
public:
    using Key = std::function<void(TrackpadKey, bool)>;

    explicit TrackpadGesture(Key key);
    void switchWorkspace(WorkspaceKeys desktop, bool previous);

private:
    void tap(TrackpadKey key);

    Key key_;
};

}
