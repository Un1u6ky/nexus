#include "ThumbQueue.hpp"

#include <cstdlib>
#include <iostream>

namespace {

void expect(bool value, const char* what) {
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    using nexus::ThumbQueue;
    ThumbQueue queue;
    expect(queue.take().empty(), "nothing wanted, nothing asked");
    for (int index = 0; index < 30; ++index) {
        expect(queue.want("p" + std::to_string(index)), "a new photo joins the queue");
    }
    expect(!queue.want("p3"), "a photo is asked for once");
    const auto first = queue.take();
    expect(first.size() == ThumbQueue::kBatch && first.front() == "p6" && first.back() == "p29", "the newest wishes go first, in grid order");
    const auto second = queue.take();
    expect(second.size() == 6 && second.front() == "p0", "then the rest");
    expect(!queue.waiting(), "the queue is empty");

    queue.arrived("p29");
    queue.retry(first);
    expect(queue.take().size() == 23, "what did not arrive is asked for again");
    queue.retry(first);
    expect(queue.take().size() == 23, "and a third time");
    queue.retry(first);
    expect(queue.take().empty(), "but not a fourth");

    queue.want("late");
    queue.unwant("late");
    expect(!queue.waiting() && queue.want("late"), "a photo that left the screen gives up its place and may come back");
    queue.clear();
    expect(queue.want("p0"), "a cleared queue starts over");
    std::cout << "photo-library tests passed\n";
    return 0;
}
