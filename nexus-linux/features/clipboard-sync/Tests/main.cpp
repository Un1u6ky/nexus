#include "ClipboardBoard.hpp"

#include <cstdlib>
#include <iostream>

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    nexus::ClipHistory history;
    history.add({false, "one", {}});
    history.add({false, "one", {}});
    expect(history.items().size() == 1, "a repeat of the newest copy is skipped");
    std::vector<std::string> dropped;
    history.add({true, {}, "/tmp/0.png"});
    for (int index = 0; index < 10; ++index) {
        const auto out = history.add({false, "text " + std::to_string(index), {}});
        dropped.insert(dropped.end(), out.begin(), out.end());
    }
    expect(history.items().size() == 10, "ten items at most");
    expect(history.items().front().text == "text 9", "newest first");
    expect(dropped.size() == 1 && dropped[0] == "/tmp/0.png", "an image that falls out gives back its file");

    nexus::ClipHistory saved;
    saved.add({false, "line\twith\ttabs\nand a line", {}, "Mac\tStudio", 1700});
    saved.add({true, {}, "/data/1.png"});
    const auto back = nexus::ClipHistory::read(saved.write());
    expect(back.size() == 2 && back[0].image && back[0].file == "/data/1.png", "image round trip");
    expect(back[1].text == "line\twith\ttabs\nand a line", "text round trip");

    expect(back[1].source == "Mac\tStudio" && back[1].time == 1700, "source and time round trip");
    const auto old = nexus::ClipHistory::read("text\told\\ncopy\n");
    expect(old.size() == 1 && old[0].text == "old\ncopy" && old[0].source.empty() && old[0].time == 0, "old history remains readable");
    expect(saved.remove(0) == std::vector<std::string>{"/data/1.png"}, "deleting a photo returns its file");
    expect(saved.items().size() == 1 && !saved.items()[0].image, "deleting a photo keeps the other entry");
    saved.add({true, {}, "/data/2.png"});
    expect(saved.clear() == std::vector<std::string>{"/data/2.png"} && saved.items().empty(), "clearing returns the remaining files");

    nexus::EchoGuard guard;
    guard.receivedText("from the Mac");
    expect(!guard.sendText("from the Mac"), "text from the network is not sent back");
    expect(guard.sendText("from the Mac"), "copying it again later is sent");
    expect(!guard.sendText(""), "empty text is not sent");
    guard.receivedImage(42);
    expect(!guard.sendImage(42), "photo from the network is not sent back");
    expect(guard.sendImage(43), "another photo is sent");

    const std::uint8_t bytes[] = {1, 2, 3};
    expect(nexus::hashBytes(bytes, 3) != nexus::hashBytes(bytes, 2), "hash follows the bytes");
    expect(nexus::imageFileName("/home/a/Photo.JPG") && !nexus::imageFileName("/home/a/notes.txt"), "image file names");
    expect(nexus::photoFile({"/home/a/Photo.JPG"}), "one picture file is a photo");
    expect(!nexus::photoFile({"/home/a/report.pdf"}) && !nexus::photoFile({"/home/a/a.png", "/home/a/b.png"}) && !nexus::photoFile({}), "other copied files are not a photo");
    expect(nexus::privateClipboard({"text/plain", "x-kde-passwordManagerHint"}), "a one-time code or a password is private");
    expect(!nexus::privateClipboard({"text/plain", "text/html"}), "an ordinary copy is not private");
    std::cout << checks << " checks passed\n";
    return 0;
}
