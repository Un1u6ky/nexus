import Foundation

public enum AppArea: String, CaseIterable, Identifiable {
    case devices = "Devices"
    case handoff = "Activity handoff"
    case mediaStreaming = "Sound on phone"
    case photos = "Photos"
    case contacts = "Contacts"
    case calendar = "Calendar"
    case callsMessages = "Calls & Messages"
    case notifications = "Notifications"
    case fileTransfer = "File transfer"
    case remoteDesktop = "Remote desktop"
    case virtualDisplay = "Virtual display"
    case clipboardSync = "Clipboard sync"
    case sharedPointer = "Shared pointer"
    case remoteCamera = "Remote camera"
    case remoteAudio = "Remote audio"
    case settings = "Settings"

    public var id: String { rawValue }
}

/// The six parts of the window. Each one but Devices and Settings has its pages as tabs in the toolbar.
public enum AppSection: String, CaseIterable, Hashable {
    case devices = "Devices"
    case share = "Share"
    case screen = "Screen"
    case phone = "Phone"
    case media = "Media"
    case settings = "Settings"

    public struct Tab {
        /// English, translated where it is drawn; also the key for the tab's last inner page.
        public let title: String
        public internal(set) var areas: [AppArea]
        /// False when the tab draws all its pages on one page, so no switch is shown inside it.
        public private(set) var inner = true
    }

    public var tabs: [Tab] {
        switch self {
        case .devices: return [Tab(title: "Devices", areas: [.devices])]
        case .share: return [
            Tab(title: "Files", areas: [.fileTransfer]),
            Tab(title: "Clipboard", areas: [.clipboardSync]),
            Tab(title: "Handoff", areas: [.handoff]),
        ]
        case .screen: return [
            Tab(title: "Remote desktop", areas: [.remoteDesktop]),
            Tab(title: "Display", areas: [.virtualDisplay]),
            Tab(title: "Pointer", areas: [.sharedPointer]),
        ]
        case .phone: return [
            Tab(title: "Notifications", areas: [.notifications]),
            Tab(title: "Calls & Messages", areas: [.callsMessages]),
            Tab(title: "Phone data", areas: [.photos, .contacts, .calendar]),
        ]
        case .media: return [
            Tab(title: "Sound", areas: [.mediaStreaming]),
            Tab(title: "Camera", areas: [.remoteCamera]),
            Tab(title: "Microphone", areas: [.remoteAudio]),
        ]
        case .settings: return [Tab(title: "Settings", areas: [.settings])]
        }
    }

    public static func of(_ area: AppArea) -> AppSection {
        allCases.first { $0.tabs.contains { $0.areas.contains(area) } } ?? .devices
    }
}

public extension AppArea {
    /// The name on the small switch inside a tab that holds more than one page.
    var innerTitle: String {
        switch self {
        case .remoteCamera: return "Camera"
        case .remoteAudio: return "Microphone"
        case .mediaStreaming: return "Sound"
        case .photos: return "Photos"
        case .contacts: return "Contacts"
        case .calendar: return "Calendar"
        default: return rawValue
        }
    }
}

/// The window saves only hidden items, so a fresh profile and any newly added page start visible.
public struct PageVisibility {
    private static let key = "Nexus.hiddenPages"
    private var hidden: Set<String>

    public init(defaults: UserDefaults = .standard) {
        hidden = Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(hidden.sorted(), forKey: Self.key)
    }

    public func sectionEnabled(_ section: AppSection) -> Bool {
        section == .devices || section == .settings || !hidden.contains("section." + section.rawValue)
    }

    public func pageEnabled(_ area: AppArea) -> Bool {
        area == .devices || area == .settings || !hidden.contains("page." + area.rawValue)
    }

    public func shows(_ section: AppSection) -> Bool {
        !tabs(in: section).isEmpty
    }

    public func shows(_ area: AppArea) -> Bool {
        sectionEnabled(AppSection.of(area)) && pageEnabled(area)
    }

    public func tabs(in section: AppSection) -> [AppSection.Tab] {
        guard sectionEnabled(section) else { return [] }
        return section.tabs.compactMap { tab in
            var visible = tab
            visible.areas = tab.areas.filter(pageEnabled)
            return visible.areas.isEmpty ? nil : visible
        }
    }

    public mutating func setSection(_ section: AppSection, enabled: Bool) {
        guard section != .devices, section != .settings else { return }
        set("section." + section.rawValue, enabled: enabled)
        if enabled, !shows(section) {
            for area in section.tabs.flatMap(\.areas) {
                setPage(area, enabled: true)
            }
        }
    }

    public mutating func setPage(_ area: AppArea, enabled: Bool) {
        guard area != .devices, area != .settings else { return }
        set("page." + area.rawValue, enabled: enabled)
    }

    private mutating func set(_ key: String, enabled: Bool) {
        if enabled {
            hidden.remove(key)
        } else {
            hidden.insert(key)
        }
    }
}
