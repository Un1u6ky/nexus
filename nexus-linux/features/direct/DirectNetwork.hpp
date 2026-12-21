#pragma once

#include "DirectPolicy.hpp"
#include <QString>
#include <optional>
#include <atomic>

namespace nexus::direct {

// One volatile NetworkManager connection. Only the active connection we created is released.
class DirectNetwork {
public:
    ~DirectNetwork();
    std::optional<Address> start(const QString& ssid, const QString& password,
                                 const std::optional<Address>& owner, const std::atomic_bool& stop);
private:
    QString active_;
};

}
