#include "SyntheticTouchpad.hpp"

#include <linux/uinput.h>

#include <array>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <iterator>
#include <sys/ioctl.h>
#include <unistd.h>

namespace nexus {
namespace {

constexpr int kCenterY = 1300;
constexpr int kUnitsPerMm = 40;

bool setAxis(int fd, unsigned short code, int max, int resolution = kUnitsPerMm) {
    uinput_abs_setup axis{};
    axis.code = code;
    axis.absinfo.maximum = max;
    axis.absinfo.resolution = resolution;
    return ioctl(fd, UI_ABS_SETUP, &axis) == 0;
}

input_event event(unsigned short type, unsigned short code, int value) {
    input_event result{};
    result.type = type;
    result.code = code;
    result.value = value;
    return result;
}

}

SyntheticTouchpad::SyntheticTouchpad() : fd_(openDevice()) {}

SyntheticTouchpad::~SyntheticTouchpad() {
    closeDevice();
}

int SyntheticTouchpad::openDevice() {
    const int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return -1;

    uinput_setup setup{};
    setup.id.bustype = BUS_VIRTUAL;
    setup.id.version = 1;
    std::strncpy(setup.name, "Nexus Virtual Touchpad", sizeof(setup.name) - 1);

    // Direct input would be recognized as a touchscreen. This device emits
    // material for touchpad gestures only, with no keyboard or mouse events.
    const bool made = ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_POINTER) == 0
        && ioctl(fd, UI_SET_EVBIT, EV_KEY) == 0
        && ioctl(fd, UI_SET_KEYBIT, BTN_TOUCH) == 0
        && ioctl(fd, UI_SET_KEYBIT, BTN_TOOL_FINGER) == 0
        && ioctl(fd, UI_SET_KEYBIT, BTN_TOOL_DOUBLETAP) == 0
        && ioctl(fd, UI_SET_KEYBIT, BTN_LEFT) == 0
        && ioctl(fd, UI_SET_EVBIT, EV_ABS) == 0
        && setAxis(fd, ABS_X, 4400)
        && setAxis(fd, ABS_Y, 2600)
        && setAxis(fd, ABS_MT_POSITION_X, 4400)
        && setAxis(fd, ABS_MT_POSITION_Y, 2600)
        && setAxis(fd, ABS_MT_SLOT, 1, 0)
        && setAxis(fd, ABS_MT_TRACKING_ID, 65535, 0)
        && ioctl(fd, UI_DEV_SETUP, &setup) == 0
        && ioctl(fd, UI_DEV_CREATE) == 0;
    if (made) return fd;

    close(fd);
    return -1;
}

bool SyntheticTouchpad::send(const input_event* events, std::size_t count) {
    const auto bytes = count * sizeof(*events);
    ssize_t written;
    do {
        written = write(fd_, events, bytes);
    } while (written < 0 && errno == EINTR);
    if (written == static_cast<ssize_t>(bytes)) return true;
    closeDevice();
    return false;
}

bool SyntheticTouchpad::sendContacts(int span, bool begin) {
    std::array<input_event, 14> events{};
    std::size_t count = 0;
    const auto add = [&](unsigned short type, unsigned short code, int value) {
        events[count++] = event(type, code, value);
    };
    const int left = PinchSpan::center - span / 2;
    const int right = left + span;
    if (begin) {
        add(EV_KEY, BTN_TOUCH, 1);
        add(EV_KEY, BTN_TOOL_DOUBLETAP, 1);
    }
    for (int slot = 0; slot < 2; ++slot) {
        add(EV_ABS, ABS_MT_SLOT, slot);
        if (begin) add(EV_ABS, ABS_MT_TRACKING_ID, slot + 1);
        add(EV_ABS, ABS_MT_POSITION_X, slot == 0 ? left : right);
        add(EV_ABS, ABS_MT_POSITION_Y, kCenterY);
    }
    add(EV_ABS, ABS_X, left);
    add(EV_ABS, ABS_Y, kCenterY);
    add(EV_SYN, SYN_REPORT, 0);
    return send(events.data(), count);
}

void SyntheticTouchpad::pinch(double scale) {
    if (!available()) return;
    pinching_ = true;
    const int span = span_.update(scale);
    if (span == 0) return;
    if (!contactsDown_) {
        const int offset = span > PinchSpan::neutral ? -400 : 400;
        // libinput first recognizes the pinch and then establishes its scale.
        // Settle at the neutral distance before applying the first phone delta.
        if (!sendContacts(PinchSpan::neutral + offset, true)) return;
        contactsDown_ = true;
        if (!sendContacts(PinchSpan::neutral, false)
            || !sendContacts((PinchSpan::neutral + span) / 2, false)) return;
    }
    sendContacts(span, false);
}

void SyntheticTouchpad::endPinch() {
    pinching_ = false;
    span_ = {};
    if (!contactsDown_) return;
    contactsDown_ = false;
    const input_event events[] = {
        event(EV_KEY, BTN_TOUCH, 0),
        event(EV_KEY, BTN_TOOL_DOUBLETAP, 0),
        event(EV_ABS, ABS_MT_SLOT, 0),
        event(EV_ABS, ABS_MT_TRACKING_ID, -1),
        event(EV_ABS, ABS_MT_SLOT, 1),
        event(EV_ABS, ABS_MT_TRACKING_ID, -1),
        event(EV_SYN, SYN_REPORT, 0),
    };
    send(events, std::size(events));
}

void SyntheticTouchpad::closeDevice() {
    if (fd_ >= 0) {
        ioctl(fd_, UI_DEV_DESTROY);
        close(fd_);
        fd_ = -1;
    }
    pinching_ = false;
    contactsDown_ = false;
    span_ = {};
}

}
