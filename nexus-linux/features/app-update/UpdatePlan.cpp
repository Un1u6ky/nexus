#include "UpdatePlan.hpp"

#include <cstdio>
#include <sstream>
#include <sys/stat.h>

namespace nexus {

namespace {

// The value of KEY= in os-release, without quotes.
std::string field(const std::string& text, const std::string& key) {
    std::istringstream lines(text);
    std::string line;
    while (std::getline(lines, line)) {
        if (line.rfind(key + "=", 0) != 0) {
            continue;
        }
        std::string value = line.substr(key.size() + 1);
        if (value.size() >= 2 && (value.front() == '"' || value.front() == '\'') && value.back() == value.front()) {
            value = value.substr(1, value.size() - 2);
        }
        return value;
    }
    return {};
}

bool has(const std::string& words, const std::string& word) {
    return (" " + words + " ").find(" " + word + " ") != std::string::npos;
}

std::string quoted(const std::string& text) {
    std::string out = "'";
    for (char c : text) {
        out += c == '\'' ? std::string("'\\''") : std::string(1, c);
    }
    return out + "'";
}

}

std::string updateKind(const std::string& appImage, const std::string& executable, const std::string& osRelease) {
    if (!appImage.empty()) {
        return "linux-appimage";
    }
    if (executable != "/usr/bin/nexus") {
        return {};
    }
    const std::string family = field(osRelease, "ID") + " " + field(osRelease, "ID_LIKE");
    if (has(family, "debian") || has(family, "ubuntu")) {
        return "linux-deb";
    }
    if (has(family, "fedora") || has(family, "rhel")) {
        return "linux-rpm";
    }
    if (has(family, "arch")) {
        return "linux-pacman";
    }
    return {};
}

bool swapAppImage(const std::string& target, const std::string& downloaded) {
    if (chmod(downloaded.c_str(), 0755) != 0) {
        return false;
    }
    return std::rename(downloaded.c_str(), target.c_str()) == 0;
}

std::string manualInstallCommand(const std::string& kind, const std::string& path) {
    if (kind == "linux-deb") {
        return "sudo apt install " + quoted(path);
    }
    if (kind == "linux-rpm") {
        return "sudo dnf install " + quoted(path);
    }
    if (kind == "linux-pacman") {
        return "sudo pacman -U " + quoted(path);
    }
    return {};
}

std::string packageCommand(const std::string& kind) {
    if (kind == "linux-deb") {
        return "apt-get";
    }
    if (kind == "linux-rpm") {
        return "dnf";
    }
    if (kind == "linux-pacman") {
        return "pacman";
    }
    return {};
}

}
