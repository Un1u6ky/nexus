#pragma once

#include <functional>

class QWidget;

namespace nexus {

class Session;

// Settings › Uninstall Nexus: asks, closes the session, forgets the device key when asked, runs the one pkexec
// command, removes this user's part, and calls quit when Nexus should end. Nothing happens when the person cancels.
void showUninstall(QWidget* parent, Session* session, const std::function<void()>& quit);

}
