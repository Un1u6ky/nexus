#pragma once

#include <string>
#include <vector>

namespace nexus {

// The Wayland session to sign in to next, for a person now in an X11 session, from the session
// they use (AccountsService "Session": ubuntu, gnome-xorg…) and the session files in
// /usr/share/wayland-sessions without ".desktop". Empty when there is none to offer.
// Ubuntu's own "ubuntu" follows GDM, which picks Xorg with the NVIDIA driver; "ubuntu-wayland"
// asks for Wayland outright.
std::string waylandSessionFor(const std::string& current, const std::vector<std::string>& waylandSessions);

}
