import Foundation
import NexusCore
import NexusFeatureMenu

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

check(PlannedFeature.all.isEmpty, "every feature of the catalog has its own page, so nothing waits under Coming later")
check(
    PlannedFeature.all.allSatisfy { $0.menuTitle == "\($0.title) (not working)" },
    "every unfinished feature is marked not working in the list"
)
check(Set(PlannedFeature.all.map(\.id)).count == PlannedFeature.all.count, "each feature appears once")
let wire = FeatureWire.encode(HandoffOpen(url: "https://example.com/a"))
check(wire == #"{"feature":"handoff","kind":"open","url":"https://example.com/a"}"#, "a feature message has the shape the core checks: \(wire ?? "nil")")

let phone = UUID()
var permissions = DevicePermissions()
check(permissions.allows(.clipboard, phone) && permissions.allows(.remote, phone), "a new device may do everything")
permissions.set(.remote, phone, allowed: false)
check(!permissions.allows(.remote, phone) && permissions.allows(.clipboard, phone), "turning off the remote leaves the clipboard on")
check(DevicePermissions(stored: permissions.stored) == permissions, "the permissions read back as they were saved")
permissions.forget(phone)
check(permissions.allows(.remote, phone), "a removed device starts again with everything on")
check(DevicePermissions(stored: ["unknown": [phone.uuidString]]).allows(.remote, phone), "an unknown kind in the file is ignored")

let computer = UUID()
var computerPermissions = DevicePermissions()
computerPermissions.set(.pointer, computer, allowed: false)
computerPermissions.set(.links, computer, allowed: false)
check(!computerPermissions.allows(.pointer, computer) && !computerPermissions.allows(.links, computer) && computerPermissions.allows(.clipboard, computer), "a computer's pointer and links turn off on their own")
check(DevicePermissions(stored: computerPermissions.stored) == computerPermissions, "pointer and links read back as they were saved")

let phonePermissions = UUID()
var callsAndMessages = DevicePermissions()
callsAndMessages.set(.calls, phonePermissions, allowed: false)
check(!callsAndMessages.allows(.calls, phonePermissions) && callsAndMessages.allows(.messages, phonePermissions), "calls and messages turn off independently")
check(DevicePermissions(stored: callsAndMessages.stored) == callsAndMessages, "calls and messages read back as they were saved")
callsAndMessages.set(.messages, phonePermissions, allowed: false)
callsAndMessages.forget(phonePermissions)
check(callsAndMessages.allows(.calls, phonePermissions) && callsAndMessages.allows(.messages, phonePermissions), "a removed phone gets calls and messages back")

// The launch animation: once, only for a launch the user started by hand.
var splash = LaunchSplash()
check(splash.due(secondsSinceLaunch: 0.5, loginLaunch: false, sendLaunch: false), "a launch by hand opens with the animation")
check(!splash.due(secondsSinceLaunch: 0.5, loginLaunch: true, sendLaunch: false), "a login launch opens without the animation")
check(!splash.due(secondsSinceLaunch: 0.5, loginLaunch: false, sendLaunch: true), "a launch that only sends files opens without the animation")
check(!splash.due(secondsSinceLaunch: 60, loginLaunch: false, sendLaunch: false), "opening a Nexus that already runs shows no animation")
check(splash.take(secondsSinceLaunch: 0.5, loginLaunch: false, sendLaunch: false), "the first window of a launch by hand takes the animation")
check(!splash.take(secondsSinceLaunch: 0.6, loginLaunch: false, sendLaunch: false), "a window back from the Dock or reopened shows no animation")
var quiet = LaunchSplash()
check(!quiet.take(secondsSinceLaunch: 0.1, loginLaunch: true, sendLaunch: false) && !quiet.take(secondsSinceLaunch: 1, loginLaunch: false, sendLaunch: false), "the window opened after a login launch shows no animation")
check(LaunchSplash.Step.allCases.map { LaunchSplash.step(at: [0.1, 0.3, 0.6, 0.8, 1.0][$0.rawValue]) } == LaunchSplash.Step.allCases, "the steps follow the concept: 0-200, 200-500, 500-700, 700-900 ms, then the app")
check(LaunchSplash.progress(0, from: 0.2, to: 0.5) == 0 && LaunchSplash.progress(0.5, from: 0.2, to: 0.5) == 1 && LaunchSplash.progress(0.35, from: 0.2, to: 0.5) > 0.5, "a step eases out from 0 to 1")

let suite = "nexus-page-visibility-tests-\(UUID())"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
var visibility = PageVisibility(defaults: defaults)
check(AppSection.allCases.allSatisfy { visibility.shows($0) }, "every section starts visible")
check(AppArea.allCases.allSatisfy { visibility.shows($0) }, "every page starts visible")
visibility.setSection(.devices, enabled: false)
visibility.setPage(.devices, enabled: false)
visibility.setSection(.settings, enabled: false)
visibility.setPage(.settings, enabled: false)
check(visibility.shows(.devices as AppArea) && visibility.shows(.settings as AppArea), "devices and settings are pinned")

visibility.setPage(.remoteDesktop, enabled: false)
visibility.setPage(.sharedPointer, enabled: false)
visibility.setSection(.share, enabled: false)
visibility.setSection(.phone, enabled: false)
check(visibility.tabs(in: .screen).flatMap(\.areas) == [.virtualDisplay], "screen opens straight to the virtual display")
check(!visibility.shows(.fileTransfer), "a hidden section hides its pages")
check(visibility.shows(.remoteCamera), "hiding Phone no longer hides the camera, which moved to Media")
visibility.setSection(.media, enabled: false)
check(!visibility.shows(.remoteCamera) && !visibility.shows(.remoteAudio) && !visibility.shows(.mediaStreaming), "a hidden Media section also hides its device page shortcuts")
visibility.save(to: defaults)
visibility = PageVisibility(defaults: defaults)
check(visibility.tabs(in: .screen).flatMap(\.areas) == [.virtualDisplay], "a single visible page survives reloading preferences")
check(!visibility.shows(AppSection.share) && !visibility.shows(AppSection.phone) && !visibility.shows(AppSection.media), "hidden sections survive reloading preferences")
visibility.setSection(.media, enabled: true)

visibility.setSection(.screen, enabled: false)
visibility.setSection(.screen, enabled: true)
check(visibility.tabs(in: .screen).flatMap(\.areas) == [.virtualDisplay], "showing a section restores its page choices")
visibility.setPage(.virtualDisplay, enabled: false)
check(!visibility.shows(AppSection.screen), "a section with no visible pages is hidden")
visibility.setSection(.screen, enabled: true)
check(visibility.tabs(in: .screen).flatMap(\.areas) == [.remoteDesktop, .virtualDisplay, .sharedPointer], "turning an empty section on restores its pages")

visibility.setSection(.phone, enabled: true)
visibility.setPage(.photos, enabled: false)
let phoneTabs = visibility.tabs(in: .phone)
check(phoneTabs.map(\.title) == ["Notifications", "Calls & Messages", "Phone data"], "Phone no longer holds the camera, microphone, or sound")
check(phoneTabs.first { $0.title == "Phone data" }?.areas == [.contacts, .calendar], "nested tabs keep visible pages in order")
check(AppSection.of(.remoteCamera) == .media && AppSection.of(.remoteAudio) == .media && AppSection.of(.mediaStreaming) == .media, "camera, microphone, and sound belong to Media")
let mediaTabs = visibility.tabs(in: .media)
check(mediaTabs.map(\.title) == ["Sound", "Camera", "Microphone"], "Media tabs are sound, camera, microphone, in that order")
check(mediaTabs.flatMap(\.areas) == [.mediaStreaming, .remoteCamera, .remoteAudio], "each Media tab holds one page")
visibility.setPage(.remoteCamera, enabled: false)
check(visibility.tabs(in: .media).map(\.title) == ["Sound", "Microphone"], "media choices are independent")
check(!visibility.shows(.remoteCamera) && visibility.shows(.remoteAudio), "a hidden Media page drops its device card tile only")
visibility.setPage(.remoteAudio, enabled: false)
visibility.setPage(.mediaStreaming, enabled: false)
check(!visibility.shows(AppSection.media), "a section with no visible pages is hidden")
visibility.setSection(.media, enabled: true)
check(visibility.tabs(in: .media).flatMap(\.areas) == [.mediaStreaming, .remoteCamera, .remoteAudio], "turning an empty Media section on restores its pages")

print("feature list tests passed")
