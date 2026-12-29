#pragma once

#include "DirectPolicy.hpp"
#include <QString>
#include <optional>
#include <atomic>
#include <functional>

namespace nexus::direct {

// One volatile NetworkManager connection. Only the active connection we created is released.
class DirectNetwork {
public:
    static AdapterOptions options();
    enum class Failure { Adapter, Activation, Address, Cancelled };
    Failure failure = Failure::Adapter;
    std::function<bool()> confirmSwitch;
    ~DirectNetwork();
    std::optional<Address> start(const QString& ssid, const QString& password,
                                 const std::optional<Address>& owner, const std::atomic_bool& stop);
private:
    QString active_;
    QString device_;
    QString previous_;
};

}
