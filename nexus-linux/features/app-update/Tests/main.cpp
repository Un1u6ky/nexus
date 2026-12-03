#include "UpdatePlan.hpp"

#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

namespace {

void expect(bool value, const char* what) {
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

std::string read(const std::string& path) {
    std::ifstream file(path);
    return std::string(std::istreambuf_iterator<char>(file), {});
}

}

int main() {
    using namespace nexus;
    expect(updateKind("/home/a/Nexus.AppImage", "/tmp/.mount_x/usr/bin/nexus", "") == "linux-appimage", "an AppImage updates itself");
    expect(updateKind("", "/usr/bin/nexus", "ID=ubuntu\nID_LIKE=debian\n") == "linux-deb", "Ubuntu takes the .deb");
    expect(updateKind("", "/usr/bin/nexus", "ID=\"fedora\"\n") == "linux-rpm", "Fedora takes the .rpm");
    expect(updateKind("", "/usr/bin/nexus", "ID=manjaro\nID_LIKE=arch\n") == "linux-pacman", "Manjaro takes the Arch package");
    expect(updateKind("", "/usr/bin/nexus", "ID=gentoo\n").empty(), "an unknown family updates by hand");
    expect(updateKind("", "/home/a/nexus/nexus-linux/app/Nexus", "ID=ubuntu\n").empty(), "a build from source updates by hand");

    expect(manualInstallCommand("linux-deb", "/tmp/it's.deb") == "sudo apt install '/tmp/it'\\''s.deb'", "the command quotes the path");
    expect(manualInstallCommand("linux-appimage", "/x").empty(), "an AppImage needs no command");
    expect(packageCommand("linux-pacman") == "pacman", "Arch installs with pacman");
    expect(packageCommand("macos-dmg").empty(), "no other kind reaches the package manager");

    char folder[] = "/tmp/nexus-update-XXXXXX";
    expect(mkdtemp(folder) != nullptr, "a temporary folder");
    const std::string target = std::string(folder) + "/Nexus-1.0-x86_64.AppImage";
    const std::string downloaded = target + ".update";
    std::ofstream(target) << "old";
    std::ofstream(downloaded) << "new";
    expect(swapAppImage(target, downloaded), "the AppImage swap works");
    expect(read(target) == "new", "the new AppImage is in place");
    struct stat info {};
    expect(stat(target.c_str(), &info) == 0 && (info.st_mode & 0111) != 0, "the new AppImage can run");
    expect(access(downloaded.c_str(), F_OK) != 0, "no download is left");
    expect(!swapAppImage(target, downloaded), "a missing download fails");
    expect(read(target) == "new", "a failed swap keeps the AppImage");
    std::remove(target.c_str());
    rmdir(folder);
    std::cout << "app-update tests passed\n";
    return 0;
}
