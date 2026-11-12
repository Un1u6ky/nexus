#pragma once

#include <QString>

#include <optional>

namespace nexus {

// Runs a command from a trusted phone on this computer. The answer is what went wrong, in English,
// or an empty string. Nothing here needs a password: the session locks and sleeps through logind,
// the volume goes through WirePlumber, the media keys through MPRIS.
QString runDeviceAction(const QString& action, std::optional<double> value);
QString pressMediaKey(const QString& action);
QString lockThisComputer();

struct SystemVolume {
    std::optional<double> volume;
    std::optional<bool> muted;
};

SystemVolume readSystemVolume();

}
