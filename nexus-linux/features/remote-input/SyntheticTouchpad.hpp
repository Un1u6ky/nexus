#pragma once

#include "PinchSpan.hpp"

#include <cstddef>

struct input_event;

namespace nexus {

class SyntheticTouchpad {
public:
    SyntheticTouchpad();
    ~SyntheticTouchpad();
    SyntheticTouchpad(const SyntheticTouchpad&) = delete;
    SyntheticTouchpad& operator=(const SyntheticTouchpad&) = delete;

    bool available() const { return fd_ >= 0; }
    bool pinching() const { return pinching_; }
    void pinch(double scale);
    void endPinch();

private:
    static int openDevice();
    bool send(const input_event* events, std::size_t count);
    bool sendContacts(int span, bool begin);
    void closeDevice();

    int fd_ = -1;
    PinchSpan span_;
    bool pinching_ = false;
    bool contactsDown_ = false;
};

}
