#include "XBridge.hpp"

#include <QGuiApplication>
#include <QMetaObject>
#include <QUrl>

#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>

#include <dlfcn.h>
#include <poll.h>
#include <unistd.h>

#include <chrono>
#include <map>
#include <optional>
#include <vector>

namespace nexus {

namespace {

constexpr const char* kPrivate = "x-kde-passwordManagerHint";
// Whole values above this go in INCR pieces, as ICCCM asks.
constexpr long kPiece = 256 * 1024;
constexpr std::size_t kLargest = 64u * 1024 * 1024;

std::int64_t nowMs() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

// XFixes from the runtime library: Ubuntu has it, but not always its headers.
struct XFixes {
    using Query = Bool (*)(Display*, int*, int*);
    using Select = void (*)(Display*, Window, Atom, unsigned long);
    Query query = nullptr;
    Select select = nullptr;
    int eventBase = 0;

    bool open(Display* display) {
        void* library = dlopen("libXfixes.so.3", RTLD_NOW | RTLD_LOCAL | RTLD_NODELETE);
        if (library == nullptr) {
            return false;
        }
        query = reinterpret_cast<Query>(dlsym(library, "XFixesQueryExtension"));
        select = reinterpret_cast<Select>(dlsym(library, "XFixesSelectSelectionInput"));
        int errorBase = 0;
        return query != nullptr && select != nullptr && query(display, &eventBase, &errorBase);
    }
};

// XRRMonitorInfo, laid out as in Xrandr.h.
struct MonitorInfo {
    Atom name;
    Bool primary;
    Bool automatic;
    int outputs;
    int x;
    int y;
    int width;
    int height;
    int widthMm;
    int heightMm;
    unsigned long* outputList;
};

// The primary monitor as XWayland knows it (GNOME's primary). Qt on Wayland calls the first output primary,
// which put the edges on the wrong monitor.
struct Primary {
    QString name;
    QRect area;
};

Primary primaryMonitor(Display* display) {
    // Xrandr hooks the display's close; unloading it before XCloseDisplay made the close jump into whatever
    // library was mapped there next, and Nexus crashed on quit. It stays loaded for as long as Nexus runs.
    void* library = dlopen("libXrandr.so.2", RTLD_NOW | RTLD_LOCAL | RTLD_NODELETE);
    if (library == nullptr) {
        return {};
    }
    using Get = MonitorInfo* (*)(Display*, Window, Bool, int*);
    using Free = void (*)(MonitorInfo*);
    const auto get = reinterpret_cast<Get>(dlsym(library, "XRRGetMonitors"));
    const auto release = reinterpret_cast<Free>(dlsym(library, "XRRFreeMonitors"));
    Primary found;
    int count = 0;
    if (get != nullptr && release != nullptr) {
        if (MonitorInfo* monitors = get(display, DefaultRootWindow(display), True, &count)) {
            for (int index = 0; index < count; ++index) {
                const QRect area(monitors[index].x, monitors[index].y, monitors[index].width, monitors[index].height);
                if (monitors[index].primary || !found.area.isValid()) {
                    char* name = XGetAtomName(display, monitors[index].name);
                    found = {name != nullptr ? QString::fromUtf8(name) : QString(), area};
                    if (name != nullptr) {
                        XFree(name);
                    }
                }
                if (monitors[index].primary) {
                    break;
                }
            }
            release(monitors);
        }
    }
    return found;
}

// XFixesSelectionNotifyEvent, laid out as in Xfixes.h.
struct SelectionOwnerEvent {
    int type;
    unsigned long serial;
    Bool sendEvent;
    Display* display;
    Window window;
    int subtype;
    Window owner;
    Atom selection;
    Time timestamp;
    Time selectionTimestamp;
};

// One value being handed to a requestor in INCR pieces.
struct Outgoing {
    Window requestor = 0;
    Atom property = 0;
    Atom type = 0;
    QByteArray bytes;
    long sent = 0;
};

}

struct XBridge::State {
    Display* display = nullptr;
    Window window = 0;
    Window edges[2] = {0, 0};
    int wake[2] = {-1, -1};
    std::atomic<bool> running{true};
    XFixes fixes;
    bool hasFixes = false;

    std::map<std::string, Atom> atoms;
    Atom atom(const char* name) {
        auto found = atoms.find(name);
        if (found != atoms.end()) {
            return found->second;
        }
        const Atom made = XInternAtom(display, name, False);
        atoms[name] = made;
        return made;
    }
    QString name(Atom atom) {
        char* text = XGetAtomName(display, atom);
        const QString out = text != nullptr ? QString::fromUtf8(text) : QString();
        if (text != nullptr) {
            XFree(text);
        }
        return out;
    }

    // Shared with the Qt thread.
    mutable std::mutex lock;
    Formats read;
    QStringList offered;
    bool owned = false;
    std::optional<Formats> wantOwn;
    std::optional<bool> wantEdges;
    QRect edgeArea;
    bool edgeLeft = true;
    bool edgeRight = true;
    QString primaryName;

    // X thread only.
    std::map<Atom, QByteArray> serving;
    Time ownedAt = CurrentTime;
    std::vector<Outgoing> outgoing;
    bool refetch = true;
    std::int64_t refetchAt = 0;
    Window lastOwner = 0;
    Window dragSource = 0;
    bool dragAsked = false;
    QStringList dragPaths;
};

XBridge* XBridge::instance() {
    static XBridge* bridge = [] () -> XBridge* {
        if (QGuiApplication::platformName() != "wayland" || qEnvironmentVariableIsEmpty("DISPLAY")) {
            return nullptr;
        }
        auto state = std::make_unique<State>();
        state->display = XOpenDisplay(nullptr);
        if (state->display == nullptr || ::pipe(state->wake) != 0) {
            return nullptr;
        }
        return new XBridge(std::move(state));
    }();
    return bridge;
}

XBridge::XBridge(std::unique_ptr<State> state) : QObject(QCoreApplication::instance()), state_(std::move(state)) {
    State& s = *state_;
    XSetWindowAttributes attributes{};
    attributes.event_mask = PropertyChangeMask;
    s.window = XCreateWindow(s.display, DefaultRootWindow(s.display), -10, -10, 1, 1, 0, CopyFromParent, InputOnly, CopyFromParent, CWEventMask, &attributes);
    s.hasFixes = s.fixes.open(s.display);
    s.primaryName = primaryMonitor(s.display).name;
    if (s.hasFixes) {
        s.fixes.select(s.display, DefaultRootWindow(s.display), s.atom("CLIPBOARD"), 1);
    }
    XFlush(s.display);
    thread_ = std::thread([this] { run(); });
}

XBridge::~XBridge() {
    state_->running = false;
    const char byte = 0;
    [[maybe_unused]] auto written = ::write(state_->wake[1], &byte, 1);
    if (thread_.joinable()) {
        thread_.join();
    }
    XCloseDisplay(state_->display);
    ::close(state_->wake[0]);
    ::close(state_->wake[1]);
}

XBridge::Formats XBridge::clipboard() const {
    std::lock_guard<std::mutex> guard(state_->lock);
    return state_->read;
}

QStringList XBridge::targets() const {
    std::lock_guard<std::mutex> guard(state_->lock);
    return state_->offered;
}

QString XBridge::primaryOutput() const {
    std::lock_guard<std::mutex> guard(state_->lock);
    return state_->primaryName;
}

bool XBridge::owns() const {
    std::lock_guard<std::mutex> guard(state_->lock);
    return state_->owned;
}

void XBridge::setClipboard(const Formats& formats) {
    {
        std::lock_guard<std::mutex> guard(state_->lock);
        state_->wantOwn = formats;
        state_->owned = !formats.isEmpty();
        // What Nexus puts there is what a read sees next; nothing, once it gives the clipboard up.
        state_->read = formats;
        state_->offered = formats.keys();
    }
    const char byte = 1;
    [[maybe_unused]] auto written = ::write(state_->wake[1], &byte, 1);
}

void XBridge::watchEdges(bool on, const QRect& area, bool left, bool right) {
    {
        std::lock_guard<std::mutex> guard(state_->lock);
        state_->wantEdges = on;
        state_->edgeArea = area;
        state_->edgeLeft = left;
        state_->edgeRight = right;
    }
    const char byte = 2;
    [[maybe_unused]] auto written = ::write(state_->wake[1], &byte, 1);
}

namespace {

// The whole value of `property` on our window, reading INCR pieces as they come.
std::optional<QByteArray> takeProperty(XBridge::State& s, Atom property, Atom* typeOut, std::int64_t deadline);

}

void XBridge::run() {
    State& s = *state_;
    Display* display = s.display;
    const Atom clipboard = s.atom("CLIPBOARD");
    const Atom targetsAtom = s.atom("TARGETS");
    const Atom timestampAtom = s.atom("TIMESTAMP");
    const Atom incr = s.atom("INCR");
    const Atom utf8 = s.atom("UTF8_STRING");
    const Atom stash = s.atom("NEXUS_SELECTION");
    const Atom dndStash = s.atom("NEXUS_DND");
    const Atom xdndEnter = s.atom("XdndEnter");
    const Atom xdndPosition = s.atom("XdndPosition");
    const Atom xdndStatus = s.atom("XdndStatus");
    const Atom xdndLeave = s.atom("XdndLeave");
    const Atom xdndDrop = s.atom("XdndDrop");
    const Atom xdndFinished = s.atom("XdndFinished");
    const Atom xdndSelection = s.atom("XdndSelection");
    const Atom uriList = s.atom("text/uri-list");

    // Asks the clipboard owner for one target and waits for it. Events for anything else stay queued.
    const auto convert = [&](Atom target, Atom* typeOut) -> std::optional<QByteArray> {
        XDeleteProperty(display, s.window, stash);
        XConvertSelection(display, clipboard, target, stash, s.window, CurrentTime);
        XFlush(display);
        const std::int64_t deadline = nowMs() + 1500;
        XEvent event;
        while (nowMs() < deadline) {
            if (XCheckTypedWindowEvent(display, s.window, SelectionNotify, &event)) {
                if (event.xselection.selection != clipboard) {
                    XPutBackEvent(display, &event);
                    pollfd waiting{ConnectionNumber(display), POLLIN, 0};
                    ::poll(&waiting, 1, 20);
                    continue;
                }
                if (event.xselection.property == None) {
                    return std::nullopt;
                }
                return takeProperty(s, stash, typeOut, deadline + 8000);
            }
            pollfd waiting{ConnectionNumber(display), POLLIN, 0};
            ::poll(&waiting, 1, static_cast<int>(std::max<std::int64_t>(1, deadline - nowMs())));
        }
        return std::nullopt;
    };

    const auto fetch = [&] {
        Atom type = None;
        const auto list = convert(targetsAtom, &type);
        Formats formats;
        QStringList offered;
        if (list && list->size() % sizeof(Atom) == 0) {
            const auto* atoms = reinterpret_cast<const Atom*>(list->constData());
            const std::size_t count = static_cast<std::size_t>(list->size()) / sizeof(Atom);
            bool hasUtf8 = false;
            bool hasPng = false;
            bool hasUris = false;
            bool hasPrivate = false;
            for (std::size_t index = 0; index < count; ++index) {
                const QString target = s.name(atoms[index]);
                offered << target;
                hasUtf8 = hasUtf8 || atoms[index] == utf8;
                hasPng = hasPng || target == "image/png";
                hasUris = hasUris || target == "text/uri-list";
                hasPrivate = hasPrivate || target == kPrivate;
            }
            if (auto text = convert(hasUtf8 ? utf8 : XA_STRING, &type); text && !text->isEmpty()) {
                formats.insert("text/plain", *text);
            }
            if (hasUris) {
                if (auto uris = convert(uriList, &type)) {
                    formats.insert("text/uri-list", *uris);
                }
            }
            if (hasPng) {
                if (auto png = convert(s.atom("image/png"), &type)) {
                    formats.insert("image/png", *png);
                }
            }
            if (hasPrivate) {
                formats.insert(kPrivate, convert(s.atom(kPrivate), &type).value_or(QByteArray("secret")));
            }
        }
        {
            std::lock_guard<std::mutex> guard(s.lock);
            if (s.owned) {
                return;
            }
            s.read = formats;
            s.offered = offered;
        }
        QMetaObject::invokeMethod(this, [this] { emit clipboardChanged(); }, Qt::QueuedConnection);
    };

    const auto own = [&](const Formats& formats) {
        s.serving.clear();
        for (auto it = formats.constBegin(); it != formats.constEnd(); ++it) {
            if (it.key() == "text/plain") {
                for (const char* name : {"UTF8_STRING", "text/plain;charset=utf-8", "text/plain", "STRING", "TEXT"}) {
                    s.serving[s.atom(name)] = it.value();
                }
            } else {
                s.serving[s.atom(it.key().toUtf8().constData())] = it.value();
            }
        }
        if (s.serving.empty()) {
            if (XGetSelectionOwner(display, clipboard) == s.window) {
                XSetSelectionOwner(display, clipboard, None, CurrentTime);
            }
            return;
        }
        // A timestamp from the server, as ICCCM asks: a zero-length append makes a PropertyNotify.
        XChangeProperty(display, s.window, stash, XA_STRING, 8, PropModeAppend, nullptr, 0);
        XFlush(display);
        XEvent stamp;
        XWindowEvent(display, s.window, PropertyChangeMask, &stamp);
        s.ownedAt = stamp.xproperty.time;
        XSetSelectionOwner(display, clipboard, s.window, s.ownedAt);
        if (XGetSelectionOwner(display, clipboard) != s.window) {
            std::lock_guard<std::mutex> guard(s.lock);
            s.owned = false;
        }
    };

    const auto answer = [&](const XSelectionRequestEvent& request) {
        XSelectionEvent reply{};
        reply.type = SelectionNotify;
        reply.display = display;
        reply.requestor = request.requestor;
        reply.selection = request.selection;
        reply.target = request.target;
        reply.time = request.time;
        reply.property = None;
        const Atom property = request.property != None ? request.property : request.target;
        if (request.selection == clipboard && !s.serving.empty()) {
            if (request.target == targetsAtom) {
                std::vector<Atom> list{targetsAtom, timestampAtom};
                for (const auto& [target, bytes] : s.serving) {
                    list.push_back(target);
                }
                XChangeProperty(display, request.requestor, property, XA_ATOM, 32, PropModeReplace,
                    reinterpret_cast<const unsigned char*>(list.data()), static_cast<int>(list.size()));
                reply.property = property;
            } else if (request.target == timestampAtom) {
                const long stamp = static_cast<long>(s.ownedAt);
                XChangeProperty(display, request.requestor, property, XA_INTEGER, 32, PropModeReplace, reinterpret_cast<const unsigned char*>(&stamp), 1);
                reply.property = property;
            } else if (auto found = s.serving.find(request.target); found != s.serving.end()) {
                const QByteArray& bytes = found->second;
                if (bytes.size() <= kPiece) {
                    XChangeProperty(display, request.requestor, property, request.target, 8, PropModeReplace,
                        reinterpret_cast<const unsigned char*>(bytes.constData()), static_cast<int>(bytes.size()));
                } else {
                    // Too large for one property: INCR, then a piece each time the requestor deletes the last.
                    XSelectInput(display, request.requestor, PropertyChangeMask);
                    const long size = static_cast<long>(bytes.size());
                    XChangeProperty(display, request.requestor, property, incr, 32, PropModeReplace, reinterpret_cast<const unsigned char*>(&size), 1);
                    s.outgoing.push_back({request.requestor, property, request.target, bytes, 0});
                }
                reply.property = property;
            }
        }
        XSendEvent(display, request.requestor, False, NoEventMask, reinterpret_cast<XEvent*>(&reply));
        XFlush(display);
    };

    const auto edges = [&](bool on) {
        for (Window& edge : s.edges) {
            if (edge != 0) {
                XDestroyWindow(display, edge);
                edge = 0;
            }
        }
        if (!on) {
            XFlush(display);
            return;
        }
        QRect area;
        bool wanted[2] = {true, true};
        {
            std::lock_guard<std::mutex> guard(s.lock);
            area = s.edgeArea;
            wanted[0] = s.edgeLeft;
            wanted[1] = s.edgeRight;
        }
        if (!area.isValid()) {
            area = primaryMonitor(display).area;
        }
        if (!area.isValid()) {
            area = QRect(0, 0, DisplayWidth(display, DefaultScreen(display)), DisplayHeight(display, DefaultScreen(display)));
        }
        const long version = 5;
        for (int side = 0; side < 2; ++side) {
            if (!wanted[side]) {
                continue;
            }
            // Made like the Qt window that did this on X: a transparent ARGB tooltip. Mutter hands a Wayland drag
            // only to an X window it draws, so an InputOnly window never heard of it.
            XVisualInfo visual{};
            const bool argb = XMatchVisualInfo(display, DefaultScreen(display), 32, TrueColor, &visual) != 0;
            XSetWindowAttributes attributes{};
            attributes.override_redirect = True;
            attributes.event_mask = NoEventMask;
            attributes.background_pixel = 0;
            attributes.border_pixel = 0;
            unsigned long mask = CWOverrideRedirect | CWEventMask | CWBackPixel | CWBorderPixel;
            if (argb) {
                attributes.colormap = XCreateColormap(display, DefaultRootWindow(display), visual.visual, AllocNone);
                mask |= CWColormap;
            }
            s.edges[side] = XCreateWindow(display, DefaultRootWindow(display), side == 0 ? area.left() : area.right(), area.top(), 1, static_cast<unsigned>(area.height()), 0,
                argb ? 32 : CopyFromParent, InputOutput, argb ? visual.visual : CopyFromParent, mask, &attributes);
            const Atom tooltip = s.atom("_NET_WM_WINDOW_TYPE_TOOLTIP");
            XChangeProperty(display, s.edges[side], s.atom("_NET_WM_WINDOW_TYPE"), XA_ATOM, 32, PropModeReplace, reinterpret_cast<const unsigned char*>(&tooltip), 1);
            XChangeProperty(display, s.edges[side], s.atom("XdndAware"), XA_ATOM, 32, PropModeReplace, reinterpret_cast<const unsigned char*>(&version), 1);
            XMapRaised(display, s.edges[side]);
        }
        XFlush(display);
    };

    const auto sendDnd = [&](Window to, Atom type, Window from, long l1, Atom action) {
        XClientMessageEvent message{};
        message.type = ClientMessage;
        message.display = display;
        message.window = to;
        message.message_type = type;
        message.format = 32;
        message.data.l[0] = static_cast<long>(from);
        message.data.l[1] = l1;
        message.data.l[4] = static_cast<long>(action);
        XSendEvent(display, to, False, NoEventMask, reinterpret_cast<XEvent*>(&message));
        XFlush(display);
    };

    const auto isEdge = [&](Window window) { return window != 0 && (window == s.edges[0] || window == s.edges[1]); };

    while (s.running) {
        while (XPending(display) > 0) {
            XEvent event;
            XNextEvent(display, &event);
            if (s.hasFixes && event.type == s.fixes.eventBase) {
                const auto& changed = *reinterpret_cast<const SelectionOwnerEvent*>(&event);
                if (changed.selection == clipboard && changed.owner != s.window) {
                    s.refetch = true;
                    // Give the new owner a moment to answer.
                    s.refetchAt = nowMs() + 60;
                }
                continue;
            }
            switch (event.type) {
            case SelectionRequest:
                answer(event.xselectionrequest);
                break;
            case SelectionClear:
                if (event.xselectionclear.selection == clipboard) {
                    s.serving.clear();
                    {
                        std::lock_guard<std::mutex> guard(s.lock);
                        s.owned = false;
                    }
                    s.refetch = true;
                    s.refetchAt = nowMs() + 60;
                }
                break;
            case PropertyNotify:
                if (event.xproperty.state == PropertyDelete) {
                    for (auto it = s.outgoing.begin(); it != s.outgoing.end(); ++it) {
                        if (it->requestor != event.xproperty.window || it->property != event.xproperty.atom) {
                            continue;
                        }
                        const long left = static_cast<long>(it->bytes.size()) - it->sent;
                        const long piece = std::min(left, kPiece);
                        XChangeProperty(display, it->requestor, it->property, it->type, 8, PropModeReplace,
                            reinterpret_cast<const unsigned char*>(it->bytes.constData() + it->sent), static_cast<int>(piece));
                        it->sent += piece;
                        XFlush(display);
                        if (piece == 0) {
                            s.outgoing.erase(it);
                        }
                        break;
                    }
                }
                break;
            case SelectionNotify:
                // The paths of a file dragged over an edge.
                if (event.xselection.selection == xdndSelection && event.xselection.property == dndStash) {
                    Atom type = None;
                    if (auto uris = takeProperty(s, dndStash, &type, nowMs() + 2000)) {
                        QStringList paths;
                        for (const QByteArray& line : uris->split('\n')) {
                            const QUrl url(QString::fromUtf8(line.trimmed()));
                            if (url.isLocalFile()) {
                                paths << url.toLocalFile();
                            }
                        }
                        if (!paths.isEmpty()) {
                            s.dragPaths = paths;
                            QMetaObject::invokeMethod(this, [this, paths] { emit edgeDragged(paths); }, Qt::QueuedConnection);
                        }
                    }
                }
                break;
            case ClientMessage: {
                const auto& message = event.xclient;
                if (!isEdge(message.window)) {
                    break;
                }
                const Window source = static_cast<Window>(message.data.l[0]);
                if (message.message_type == xdndEnter) {
                    s.dragSource = source;
                    s.dragPaths.clear();
                    // Ask for the paths at once: the pointer often crosses to the other computer before a single
                    // XdndPosition, and the crossing reads them right away.
                    s.dragAsked = true;
                    XConvertSelection(display, xdndSelection, uriList, dndStash, s.window, CurrentTime);
                    XFlush(display);
                    QMetaObject::invokeMethod(this, [this] { emit edgeEntered(); }, Qt::QueuedConnection);
                } else if (message.message_type == xdndPosition) {
                    // Nothing moves on this computer: only learn which files are on their way out.
                    // Taken as a copy while over the edge, as the Qt window on X did; the drop itself is refused.
                    sendDnd(source, xdndStatus, message.window, 1, s.atom("XdndActionCopy"));
                    if (!s.dragPaths.isEmpty()) {
                        // Still over the edge: the paths stay fresh, as with the Qt window on X.
                        const QStringList paths = s.dragPaths;
                        QMetaObject::invokeMethod(this, [this, paths] { emit edgeDragged(paths); }, Qt::QueuedConnection);
                    }
                    if (!s.dragAsked) {
                        s.dragAsked = true;
                        XConvertSelection(display, xdndSelection, uriList, dndStash, s.window, static_cast<Time>(message.data.l[3]));
                        XFlush(display);
                    }
                } else if (message.message_type == xdndLeave || message.message_type == xdndDrop) {
                    if (message.message_type == xdndDrop) {
                        sendDnd(source, xdndFinished, message.window, 0, None);
                    }
                    s.dragSource = 0;
                    QMetaObject::invokeMethod(this, [this] { emit edgeLeft(); }, Qt::QueuedConnection);
                }
                break;
            }
            default:
                break;
            }
        }

        std::optional<Formats> wantOwn;
        std::optional<bool> wantEdges;
        {
            std::lock_guard<std::mutex> guard(s.lock);
            wantOwn.swap(s.wantOwn);
            wantEdges.swap(s.wantEdges);
        }
        if (wantOwn) {
            own(*wantOwn);
        }
        if (wantEdges) {
            edges(*wantEdges);
        }
        if (!s.hasFixes) {
            // Without XFixes, a new owner is seen by asking now and then.
            const Window owner = XGetSelectionOwner(display, clipboard);
            if (owner != s.lastOwner && owner != s.window) {
                s.refetch = true;
            }
            s.lastOwner = owner;
        }
        bool ours = false;
        {
            std::lock_guard<std::mutex> guard(s.lock);
            ours = s.owned;
        }
        if (s.refetch && !ours && nowMs() >= s.refetchAt) {
            s.refetch = false;
            fetch();
            continue;
        }

        pollfd waiting[2] = {{ConnectionNumber(display), POLLIN, 0}, {s.wake[0], POLLIN, 0}};
        const int timeout = s.refetch ? 60 : (s.hasFixes ? 1000 : 500);
        if (XPending(display) == 0) {
            ::poll(waiting, 2, timeout);
        }
        if (waiting[1].revents & POLLIN) {
            char drain[16];
            [[maybe_unused]] auto got = ::read(s.wake[0], drain, sizeof drain);
        }
    }
    edges(false);
    if (XGetSelectionOwner(display, clipboard) == s.window) {
        XSetSelectionOwner(display, clipboard, None, CurrentTime);
    }
    XDestroyWindow(display, s.window);
    XFlush(display);
}

namespace {

std::optional<QByteArray> takeProperty(XBridge::State& s, Atom property, Atom* typeOut, std::int64_t deadline) {
    Display* display = s.display;
    const auto readAll = [&](Atom* type) -> std::optional<QByteArray> {
        QByteArray out;
        long offset = 0;
        while (true) {
            Atom actual = None;
            int format = 0;
            unsigned long count = 0;
            unsigned long after = 0;
            unsigned char* data = nullptr;
            if (XGetWindowProperty(display, s.window, property, offset, 1 << 20, False, AnyPropertyType, &actual, &format, &count, &after, &data) != Success) {
                return std::nullopt;
            }
            *type = actual;
            const std::size_t unit = format == 32 ? sizeof(long) : static_cast<std::size_t>(format / 8);
            if (data != nullptr) {
                if (format == 32) {
                    // Xlib hands 32-bit items as longs; ATOM lists stay as Atom (unsigned long) for the caller.
                    out.append(reinterpret_cast<const char*>(data), static_cast<qsizetype>(count * unit));
                } else {
                    out.append(reinterpret_cast<const char*>(data), static_cast<qsizetype>(count * unit));
                }
                XFree(data);
            }
            if (after == 0 || static_cast<std::size_t>(out.size()) > kLargest) {
                break;
            }
            offset += static_cast<long>(count * unit / 4);
        }
        return out;
    };

    Atom type = None;
    auto first = readAll(&type);
    XDeleteProperty(display, s.window, property);
    XFlush(display);
    if (!first) {
        return std::nullopt;
    }
    if (type != s.atom("INCR")) {
        if (typeOut != nullptr) {
            *typeOut = type;
        }
        return first;
    }
    // INCR: each new value is a piece, until an empty one.
    QByteArray whole;
    XEvent event;
    while (nowMs() < deadline) {
        if (!XCheckTypedWindowEvent(display, s.window, PropertyNotify, &event)) {
            pollfd waiting{ConnectionNumber(display), POLLIN, 0};
            ::poll(&waiting, 1, 50);
            continue;
        }
        if (event.xproperty.atom != property || event.xproperty.state != PropertyNewValue) {
            continue;
        }
        Atom pieceType = None;
        auto piece = readAll(&pieceType);
        XDeleteProperty(display, s.window, property);
        XFlush(display);
        if (!piece || piece->isEmpty()) {
            if (typeOut != nullptr) {
                *typeOut = pieceType;
            }
            return whole;
        }
        whole.append(*piece);
        if (static_cast<std::size_t>(whole.size()) > kLargest) {
            return std::nullopt;
        }
    }
    return std::nullopt;
}

}

}
