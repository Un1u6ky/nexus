#pragma once

#include "ApprovalResult.hpp"

#include <QObject>
#include <QString>

#include <functional>

namespace nexus {

// Asks polkit for the session password before a new device is allowed, like Windows Hello.
class DeviceApproval : public QObject {
    Q_OBJECT

public:
    using QObject::QObject;
    // `reason` is kept for the callers; polkit shows the message of its own action instead.
    void confirm(const QString& reason, std::function<void(ApprovalOutcome)> done);
};

}
