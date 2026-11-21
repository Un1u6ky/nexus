#pragma once

#include <condition_variable>
#include <cstdint>
#include <functional>
#include <mutex>
#include <thread>
#include <vector>

namespace nexus {

// Threads that stay up between pictures, for colour conversion in bands. Starting eight threads
// for every picture cost more than the conversion they did, and made the time per picture uneven
// at 120 a second. The encoder and the viewer each keep one.
class BandPool {
public:
    explicit BandPool(int count) {
        for (int index = 0; index < count; ++index) {
            workers_.emplace_back([this, index] { work(index); });
        }
    }

    ~BandPool() {
        {
            std::lock_guard<std::mutex> guard(lock_);
            quit_ = true;
            ++round_;
        }
        wake_.notify_all();
        for (auto& worker : workers_) worker.join();
    }

    // Runs job(0) … job(count - 1), one on each thread, and comes back when all are done.
    void run(int count, const std::function<void(int)>& job) {
        std::unique_lock<std::mutex> guard(lock_);
        job_ = &job;
        count_ = count;
        left_ = count;
        ++round_;
        wake_.notify_all();
        done_.wait(guard, [this] { return left_ == 0; });
        job_ = nullptr;
    }

private:
    void work(int index) {
        std::uint64_t seen = 0;
        for (;;) {
            const std::function<void(int)>* job = nullptr;
            {
                std::unique_lock<std::mutex> guard(lock_);
                wake_.wait(guard, [&] { return round_ != seen; });
                seen = round_;
                if (quit_) {
                    return;
                }
                if (index >= count_) {
                    continue;
                }
                job = job_;
            }
            (*job)(index);
            std::lock_guard<std::mutex> guard(lock_);
            if (--left_ == 0) {
                done_.notify_one();
            }
        }
    }

    std::mutex lock_;
    std::condition_variable wake_;
    std::condition_variable done_;
    std::vector<std::thread> workers_;
    const std::function<void(int)>* job_ = nullptr;
    std::uint64_t round_ = 0;
    int count_ = 0;
    int left_ = 0;
    bool quit_ = false;
};

}
