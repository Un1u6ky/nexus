// /usr/lib/nexus/install-update: installs a Nexus package as root, through pkexec (polkit action
// local.nexus.update). It trusts nothing the app says: it reads the list, its signature, and the package into a
// folder only root can write, checks the signature with the release key built into the core, checks that the
// list is newer than this installed Nexus and names this file for this kind, checks the package's size and
// SHA-256, and only then runs the package manager. Otherwise any program of the user could install anything as
// root through it.
//
//   install-update <kind> <latest.json> <latest.json.sig> <package>
//
// Exit codes, read by Nexus: 0 installed, 2 the files did not pass the checks, 1 anything else.
#include "UpdatePlan.hpp"

#include "nexus.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef NEXUS_VERSION
#define NEXUS_VERSION "0"
#endif

namespace {

bool readFile(const std::string& path, std::string& out, std::size_t limit) {
    std::ifstream file(path, std::ios::binary);
    if (!file) {
        return false;
    }
    out.assign(std::istreambuf_iterator<char>(file), {});
    return out.size() <= limit;
}

bool copyFile(const std::string& from, const std::string& to) {
    std::ifstream in(from, std::ios::binary);
    std::ofstream out(to, std::ios::binary | std::ios::trunc);
    if (!in || !out) {
        return false;
    }
    out << in.rdbuf();
    return static_cast<bool>(out);
}

// The release file name from the offer JSON the core wrote: "file":{"name":"…".
std::string offeredName(const std::string& json) {
    const std::string key = "\"file\":{\"name\":\"";
    const auto at = json.find(key);
    if (at == std::string::npos) {
        return {};
    }
    const auto start = at + key.size();
    const auto end = json.find('"', start);
    return end == std::string::npos ? std::string() : json.substr(start, end - start);
}

int run(const std::string& kind, const std::string& package) {
    const pid_t child = fork();
    if (child == 0) {
        setenv("PATH", "/usr/sbin:/usr/bin:/sbin:/bin", 1);
        setenv("DEBIAN_FRONTEND", "noninteractive", 1);
        if (kind == "linux-deb") {
            execlp("apt-get", "apt-get", "install", "-y", package.c_str(), static_cast<char*>(nullptr));
        } else if (kind == "linux-rpm") {
            execlp("dnf", "dnf", "install", "-y", package.c_str(), static_cast<char*>(nullptr));
        } else if (kind == "linux-pacman") {
            execlp("pacman", "pacman", "-U", "--noconfirm", package.c_str(), static_cast<char*>(nullptr));
        }
        _exit(127);
    }
    int status = 0;
    if (child < 0 || waitpid(child, &status, 0) < 0) {
        return 1;
    }
    return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : 1;
}

}

int main(int argc, char** argv) {
    if (argc != 5) {
        std::cerr << "Usage: install-update <kind> <latest.json> <latest.json.sig> <package>\n";
        return 1;
    }
    const std::string kind = argv[1];
    if (nexus::packageCommand(kind).empty()) {
        std::cerr << "Unknown kind.\n";
        return 1;
    }
    umask(077);
    std::string manifest;
    std::string signature;
    if (!readFile(argv[2], manifest, 256 * 1024) || !readFile(argv[3], signature, 4096)) {
        return 2;
    }

    // The list must be signed, newer than this Nexus, and name a file of this kind.
    char* offer = nullptr;
    NexusResult checked = nexus_update_check(reinterpret_cast<const uint8_t*>(manifest.data()), manifest.size(),
        reinterpret_cast<const uint8_t*>(signature.data()), signature.size(), NEXUS_VERSION, kind.c_str(), &offer);
    if (checked.message) {
        std::cerr << checked.message << "\n";
        nexus_string_free(checked.message);
    }
    if (checked.status != NEXUS_OK || !offer) {
        return 2;
    }
    const std::string json = offer;
    nexus_string_free(offer);
    const std::string name = offeredName(json);
    if (json.find("\"available\":true") == std::string::npos || name.empty()) {
        std::cerr << "No newer package of this kind in the list.\n";
        return 2;
    }

    // The package into a folder only root writes, then checked there, so it cannot change after the check.
    char folder[] = "/var/tmp/nexus-update-XXXXXX";
    if (!mkdtemp(folder)) {
        return 1;
    }
    const std::string copy = std::string(folder) + "/" + name;
    int code = 2;
    if (copyFile(argv[4], copy)) {
        NexusResult verified = nexus_update_verify_file(reinterpret_cast<const uint8_t*>(manifest.data()), manifest.size(),
            reinterpret_cast<const uint8_t*>(signature.data()), signature.size(), name.c_str(), copy.c_str());
        if (verified.message) {
            std::cerr << verified.message << "\n";
            nexus_string_free(verified.message);
        }
        if (verified.status == NEXUS_OK) {
            chmod(folder, 0755);
            chmod(copy.c_str(), 0644);
            code = run(kind, copy);
        }
    } else {
        code = 1;
    }
    std::remove(copy.c_str());
    rmdir(folder);
    return code;
}
