#include "StreamMute.hpp"

namespace nexus {

MuteStep nextMuteStep(bool playing, bool enabled, std::optional<bool> remembered) {
    if (playing && enabled && !remembered) {
        return MuteStep::Mute;
    }
    return remembered && !(playing && enabled) ? MuteStep::Restore : MuteStep::None;
}

}
