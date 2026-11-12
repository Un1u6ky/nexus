#pragma once

#include <map>
#include <set>
#include <string>
#include <vector>

namespace nexus {

// Which thumbnails to ask the phone for next. Photos that came into view are asked for a few at a
// time, the newest wishes first: after a scroll they are the ones on screen now. A thumbnail that
// did not arrive is asked for again, three times at most. The same rules as PhotoBrowserModel on Windows.
class ThumbQueue {
public:
    static constexpr std::size_t kBatch = 24;
    static constexpr int kTries = 3;

    // The photo came into view. True when it joined the queue.
    bool want(const std::string& id);
    // The photo left the screen before it was asked for: it gives up its place.
    void unwant(const std::string& id);
    // The next batch to ask for, in the order of the grid. Empty when nothing waits.
    std::vector<std::string> take();
    void arrived(const std::string& id);
    // Called a few seconds after a batch was asked for: what did not come goes back into the queue.
    void retry(const std::vector<std::string>& batch);
    bool waiting() const { return !pending_.empty(); }
    void clear();

private:
    std::vector<std::string> pending_;
    std::set<std::string> asked_;
    std::set<std::string> arrived_;
    std::map<std::string, int> tries_;
};

}
