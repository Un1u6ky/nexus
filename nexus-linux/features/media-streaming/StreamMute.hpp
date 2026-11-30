#pragma once

#include <optional>

namespace nexus {

// "Mute this PC while the phone plays", as on Windows: Nexus mutes this computer while its sound plays on a phone
// and the switch is on, and gives back the earlier state when the switch goes off or the stream ends. PipeWire's
// monitor of the sink is taken before the volume, so the phone still gets the sound while the speakers are muted.
enum class MuteStep {
    None,
    Mute,
    Restore,
};

// `remembered` is the mute state saved when Nexus muted this computer, empty when Nexus has not muted it.
MuteStep nextMuteStep(bool playing, bool enabled, std::optional<bool> remembered);

}
