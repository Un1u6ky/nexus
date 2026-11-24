import Foundation
@testable import NexusRemoteCamera

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

let accessUnit = Data([
    0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x01,
    0x00, 0x00, 0x01, 0x68, 0xCE,
    0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84,
])
let nals = AnnexB.units(accessUnit)
check(nals.count == 3, "a keyframe splits into parameter sets and one slice")
check(AnnexB.kind(nals[0]) == 7, "the first unit is SPS")
check(AnnexB.kind(nals[1]) == 8, "the second unit is PPS")
check(AnnexB.kind(nals[2]) == 5, "the third unit is an IDR slice")
check(nals[0] == Data([0x67, 0x42, 0x01]), "the start code is not part of the unit")
let trailingZero = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x00, 0x00, 0x00, 0x00, 0x01, 0x68])
let kept = AnnexB.units(trailingZero)
check(kept.count == 2 && kept[0] == Data([0x67, 0x00]), "a zero at the end of a unit stays in that unit")

let shortCode = Data([0x00, 0x00, 0x01, 0x41, 0x9A, 0x00, 0x00, 0x01, 0x41, 0x11])
let slices = AnnexB.units(shortCode)
check(slices.count == 2, "three-byte start codes separate two slices")
check(AnnexB.kind(slices[0]) == 1 && AnnexB.kind(slices[1]) == 1, "both units are non-IDR slices")

// The frames file lives in /tmp. A link planted there is never followed, and the file is this user's alone.
do {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-camera-test-\(UUID())")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let target = folder.appendingPathComponent("victim").path
    FileManager.default.createFile(atPath: target, contents: Data("keep".utf8))
    let link = folder.appendingPathComponent("link").path
    try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
    check(SystemCamera.ownFile(link) == nil, "a link in place of the frames file is refused")
    check((try? String(contentsOfFile: target, encoding: .utf8)) == "keep", "the file behind the link is left alone")
    let fresh = folder.appendingPathComponent("frames").path
    if let fd = SystemCamera.ownFile(fresh) { close(fd) } else { check(false, "a new frames file is created") }
    var info = stat()
    check(stat(fresh, &info) == 0 && info.st_mode & 0o777 == 0o600, "only this user can read the frames")
    chmod(fresh, 0o644)
    if let fd = SystemCamera.ownFile(fresh) { close(fd) }
    check(stat(fresh, &info) == 0 && info.st_mode & 0o777 == 0o600, "an older readable file is closed to others")
    try? FileManager.default.removeItem(atPath: folder.path)
}

check(ObsPlugin.status(bundled: nil, installed: Data([1])) == .notBundled, "a build without the OBS plug-in says so")
check(ObsPlugin.status(bundled: Data([1, 2]), installed: nil) == .notInstalled, "no plug-in in OBS yet")
check(ObsPlugin.status(bundled: Data([1, 2]), installed: Data([1, 3])) == .outdated, "a different plug-in in OBS is offered an update")
check(ObsPlugin.status(bundled: Data([1, 2]), installed: Data([1, 2])) == .installed, "the same plug-in counts as installed")
check(ObsPlugin.destination.path.hasSuffix("Library/Application Support/obs-studio/plugins/nexus-camera.plugin"), "the plug-in goes into this user's OBS plug-in folder")

print("remote camera tests passed")
