import Foundation
import NexusAppUpdate

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("nexus-update-\(UUID().uuidString)", isDirectory: true)
try! fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }

// The offer from the core reads with the field names of ffi.md.
let json = #"{"available":true,"version":"1.1","date":"2026-12-10","notes":"Fixes.","release_url":"https://github.com/Un1u6ky/nexus/releases/tag/v1.1","manual":false,"file":{"name":"Nexus-1.1.dmg","size":5,"sha256":"00","url":"https://github.com/Un1u6ky/nexus/releases/download/v1.1/Nexus-1.1.dmg"}}"#
let offer = try! JSONDecoder().decode(UpdateOffer.self, from: Data(json.utf8))
check(offer.available && offer.file?.name == "Nexus-1.1.dmg", "the offer and its file are read")

// The swap: wait for the old process, old app to the Trash, new app in place, staged copy gone.
func app(_ url: URL, _ marker: String) {
    let contents = url.appendingPathComponent("Contents", isDirectory: true)
    try! fm.createDirectory(at: contents, withIntermediateDirectories: true)
    try! marker.write(to: contents.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
}
let target = root.appendingPathComponent("Applications/Nexus.app", isDirectory: true)
let staged = root.appendingPathComponent("cache/Nexus.app", isDirectory: true)
let trash = root.appendingPathComponent("Trash", isDirectory: true)
app(target, "old")
app(staged, "new")
let script = root.appendingPathComponent("swap.sh")
try! AppUpdater.swapScript.write(to: script, atomically: true, encoding: .utf8)

let waiter = Process()
waiter.executableURL = URL(fileURLWithPath: "/bin/sleep")
waiter.arguments = ["0.5"]
try! waiter.run()
let swap = Process()
swap.executableURL = URL(fileURLWithPath: "/bin/sh")
swap.arguments = [script.path, String(waiter.processIdentifier), staged.path, target.path, trash.path, "none", ""]
let started = Date()
try! swap.run()
swap.waitUntilExit()
check(swap.terminationStatus == 0, "the swap script finishes")
check(Date().timeIntervalSince(started) >= 0.3, "the swap waits for the old Nexus to quit")
let marker = try? String(contentsOf: target.appendingPathComponent("Contents/marker"), encoding: .utf8)
check(marker == "new", "the new app is in place")
let trashed = (try? fm.contentsOfDirectory(atPath: trash.path)) ?? []
check(trashed.count == 1 && trashed[0].hasPrefix("Nexus ") && trashed[0].hasSuffix(".app"), "the old app is in the Trash")
check(!fm.fileExists(atPath: staged.path), "the staged copy is removed")
let leftovers = (try? fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)) ?? []
check(leftovers == ["Nexus.app"], "no temporary app is left next to Nexus")

// A missing staged app leaves the old one where it was.
let broken = Process()
broken.executableURL = URL(fileURLWithPath: "/bin/sh")
broken.arguments = [script.path, "999999", root.appendingPathComponent("missing.app").path, target.path, trash.path, "none", ""]
try! broken.run()
broken.waitUntilExit()
check(broken.terminationStatus != 0, "a failed swap reports it")
check((try? String(contentsOf: target.appendingPathComponent("Contents/marker"), encoding: .utf8)) == "new", "a failed swap keeps the app")

// An unsigned app must be rejected before attempting to open a disk image.
let unsignedUpdater = AppUpdater(appURL: target, currentVersion: "1.0")
do {
    _ = try unsignedUpdater.prepare(dmg: root.appendingPathComponent("missing.dmg"))
    check(false, "an unsigned app cannot update itself")
} catch {
    check(error as? UpdateError == .notSigned, "an unsigned app fails the signer check before mounting the image")
}

// Quoting for the administrator path.
check(AppUpdater.shellQuotedForTests("it's") == "'it'\\''s'", "single quotes are quoted for sh")

// Optionally exercise preparation with the release-signed universal app and its packaged disk image.
// swift run nexus-update-tests App/Nexus.app build/Nexus-<version>.dmg
let arguments = CommandLine.arguments
if arguments.count == 3 {
    let installed = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let image = root.appendingPathComponent("update.dmg")
    try fm.copyItem(at: URL(fileURLWithPath: arguments[2]), to: image)
    let updater = AppUpdater(appURL: installed, currentVersion: "1.0", workFolder: root)
    let prepared = try updater.prepare(dmg: image)
    check(fm.fileExists(atPath: prepared.path), "the signed universal app is ready to install")
}

print("update tests passed")
