import Foundation

enum AppArea: String, CaseIterable, Identifiable {
    case devices = "Confirm devices"
    case fileTransfer = "File transfer"
    case clipboardSync = "Clipboard sync"
    case remoteCamera = "Remote camera"
    case remoteAudio = "Remote audio"
    case findDevice = "Find device"
    case device = "Device info"
    case handoff = "Links"
    case remote = "Remote"
    case inbox = "Inbox"

    var id: String { rawValue }
}

/// The tabs at the bottom of the screen. Each one shows one or a few pages.
enum AppTab: String, CaseIterable {
    case devices = "Devices"
    case share = "Share"
    case media = "Media"
    case remote = "Remote"

    init(_ area: AppArea) {
        switch area {
        // What computers sent is the history of a device, on the Devices tab.
        case .devices, .device, .findDevice, .inbox: self = .devices
        case .fileTransfer, .clipboardSync, .handoff: self = .share
        case .remoteCamera, .remoteAudio: self = .media
        case .remote: self = .remote
        }
    }

    var features: [AppFeature] {
        switch self {
        case .devices: return []
        case .share: return SharePage.allCases.map(\.feature)
        case .media: return [.camera, .microphone, .sound, .virtualDisplay]
        case .remote: return [.remoteControl, .trackpad]
        }
    }
}

enum AppFeature: String {
    case files = "Files"
    case clipboard = "Clipboard"
    case links = "Links"
    case camera = "Camera"
    case microphone = "Microphone"
    case sound = "Sound"
    case virtualDisplay = "Virtual display"
    case remoteControl = "Computer controls"
    case trackpad = "Trackpad"
}

/// The pages of the Share tab, switched by the picker or a swipe.
enum SharePage: String, CaseIterable, Identifiable {
    case files = "Files"
    case clipboard = "Clipboard"
    case links = "Links"

    var id: String { rawValue }

    init?(_ area: AppArea) {
        switch area {
        case .fileTransfer: self = .files
        case .clipboardSync: self = .clipboard
        case .handoff: self = .links
        default: return nil
        }
    }

    var area: AppArea {
        switch self {
        case .files: return .fileTransfer
        case .clipboard: return .clipboardSync
        case .links: return .handoff
        }
    }

    var feature: AppFeature {
        switch self {
        case .files: return .files
        case .clipboard: return .clipboard
        case .links: return .links
        }
    }
}

/// Only hidden tabs and features are saved. New features are visible by default.
struct PageVisibility {
    private static let key = "Nexus.hiddenPages"
    private var hidden: Set<String>

    init(defaults: UserDefaults = .standard) {
        hidden = Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(hidden.sorted(), forKey: Self.key)
    }

    func tabEnabled(_ tab: AppTab) -> Bool {
        tab == .devices || !hidden.contains("tab." + tab.rawValue)
    }

    func featureEnabled(_ feature: AppFeature) -> Bool {
        !hidden.contains("feature." + feature.rawValue)
    }

    func shows(_ tab: AppTab) -> Bool {
        tab == .devices || (tabEnabled(tab) && tab.features.contains(where: featureEnabled))
    }

    func shows(_ feature: AppFeature) -> Bool {
        featureEnabled(feature) && AppTab.allCases.contains { tabEnabled($0) && $0.features.contains(feature) }
    }

    var sharePages: [SharePage] {
        guard tabEnabled(.share) else { return [] }
        return SharePage.allCases.filter { featureEnabled($0.feature) }
    }

    func entry(for tab: AppTab) -> AppArea? {
        guard shows(tab) else { return nil }
        switch tab {
        case .devices: return .devices
        case .share: return sharePages.first?.area
        case .media: return .remoteCamera
        case .remote: return .remote
        }
    }

    func allows(_ area: AppArea) -> Bool {
        if let page = SharePage(area) {
            return sharePages.contains(page)
        }
        return shows(AppTab(area))
    }

    mutating func setTab(_ tab: AppTab, enabled: Bool) {
        guard tab != .devices else { return }
        set("tab." + tab.rawValue, enabled: enabled)
        if enabled, !shows(tab) {
            for feature in tab.features {
                setFeature(feature, enabled: true)
            }
        }
    }

    mutating func setFeature(_ feature: AppFeature, enabled: Bool) {
        set("feature." + feature.rawValue, enabled: enabled)
    }

    private mutating func set(_ key: String, enabled: Bool) {
        if enabled {
            hidden.remove(key)
        } else {
            hidden.insert(key)
        }
    }
}
