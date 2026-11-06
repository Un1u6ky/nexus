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
    void confirm(const QString& reason, std::function<void(ApprovalOutcome)> done);
};

}
