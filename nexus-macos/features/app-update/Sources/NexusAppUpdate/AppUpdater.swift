import Foundation
import NexusFFI
import Security

public struct UpdateFile: Decodable, Equatable, Sendable {
    public let name: String
    public let size: Int64
    public let sha256: String
    public let url: URL
}

/// What Check for updates found, as the core read it from the signed latest.json.
public struct UpdateOffer: Decodable, Equatable, Sendable {
    public let available: Bool
    public let version: String
    public let date: String
    public let notes: String
    public let releaseURL: URL
    public let manual: Bool
    public let file: UpdateFile?

    enum CodingKeys: String, CodingKey {
        case available, version, date, notes, manual, file
        case releaseURL = "release_url"
    }
}

/// A failure in words for the window. The message is English and is translated where it is shown.
public struct UpdateError: Error, Equatable, Sendable {
    public let message: String

    public static let noNetwork = UpdateError(message: "Could not reach GitHub. Check the internet connection and try again.")
    public static let badList = UpdateError(message: "The update list could not be read.")
    public static let noList = UpdateError(message: "The newest Nexus release has no update list yet.")
    public static let badImage = UpdateError(message: "The downloaded disk image could not be opened.")
    public static let notSigned = UpdateError(message: "This copy of Nexus is not signed with the Nexus Release certificate, so it cannot update itself. Install the new version by hand.")
    public static let otherSigner = UpdateError(message: "The new Nexus is not signed with the same certificate as this one. It was not installed.")
    public static let noPermission = UpdateError(message: "Nexus could not replace itself. Permission was not given.")
}

/// Settings › About › Check for updates and Update. Nexus goes to the internet only from these two buttons:
/// nothing here runs at launch or on a timer. Only github.com is asked, with a plain GET and the User-Agent "Nexus".
///
/// Update downloads the .dmg, checks it against the signed list, mounts it without showing it, copies Nexus.app
/// out, and checks that the copy is signed with the same certificate as the running app: a different signature
/// would lose Accessibility and Screen Recording. A script then waits for Nexus to quit, moves the old app to the
/// Trash, puts the new one in its place, and opens it. An app that only an administrator can replace (installed
/// from the .pkg) asks for the password once.
public final class AppUpdater: @unchecked Sendable {
    /// Both architectures update from Nexus-<version>.dmg.
    public static let kind = "macos-dmg"

    private let appURL: URL
    private let currentVersion: String
    private let session: URLSession
    private let workFolder: URL
    private var manifest: Data?
    private var signature: Data?

    public init(appURL: URL = Bundle.main.bundleURL, currentVersion: String, workFolder: URL? = nil, session: URLSession? = nil) {
        self.appURL = appURL
        self.currentVersion = currentVersion
        self.workFolder = workFolder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nexus/update", isDirectory: true)
        self.session = session ?? Self.makeSession()
    }

    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": "Nexus"]
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }

    // MARK: Check

    public func check() async throws -> UpdateOffer {
        let json = try await small(NexusUpdateCore.manifestURL)
        let sig = try await small(NexusUpdateCore.signatureURL)
        let text: Data
        do {
            text = try NexusUpdateCore.check(manifest: json, signature: sig, current: currentVersion, kind: Self.kind)
        } catch let failure as NexusUpdateCore.Failure {
            throw UpdateError(message: failure.message)
        }
        manifest = json
        signature = sig
        guard let offer = try? JSONDecoder().decode(UpdateOffer.self, from: text) else { throw UpdateError.badList }
        return offer
    }

    private func small(_ url: URL) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            throw UpdateError.noNetwork
        }
        guard let http = response as? HTTPURLResponse else { throw UpdateError.noNetwork }
        // GitHub answers, but the newest release carries no latest.json.
        if http.statusCode == 404 { throw UpdateError.noList }
        guard (200..<300).contains(http.statusCode) else { throw UpdateError.noNetwork }
        guard data.count <= 256 * 1024 else { throw UpdateError.badList }
        return data
    }

    // MARK: Download

    /// Downloads the .dmg with progress from 0 to 1 and checks it against the signed list. A file that does not
    /// match is deleted.
    public func download(_ offer: UpdateOffer, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let file = offer.file, let manifest, let signature else { throw UpdateError.badList }
        try? FileManager.default.removeItem(at: workFolder)
        try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: true)
        let target = workFolder.appendingPathComponent(file.name)
        let downloaded: URL = try await withCheckedThrowingContinuation { continuation in
            let task = session.downloadTask(with: file.url) { location, response, error in
                guard error == nil, let location, let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    continuation.resume(throwing: UpdateError.noNetwork)
                    return
                }
                do {
                    try FileManager.default.moveItem(at: location, to: target)
                    continuation.resume(returning: target)
                } catch {
                    continuation.resume(throwing: UpdateError.noNetwork)
                }
            }
            let observation = task.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) }
            objc_setAssociatedObject(task, &Self.observationKey, observation, .OBJC_ASSOCIATION_RETAIN)
            task.resume()
        }
        do {
            try NexusUpdateCore.verifyFile(manifest: manifest, signature: signature, name: file.name, path: downloaded.path)
        } catch let failure as NexusUpdateCore.Failure {
            try? FileManager.default.removeItem(at: downloaded)
            throw UpdateError(message: failure.message)
        }
        return downloaded
    }

    nonisolated(unsafe) private static var observationKey = 0

    // MARK: Prepare

    /// Mounts the checked .dmg without showing it in Finder, copies Nexus.app into the work folder, ejects the
    /// image, and checks the copy's signature against the running app's certificate.
    public func prepare(dmg: URL) throws -> URL {
        let signer = try Self.signer(of: appURL)
        let mount = try Self.attach(dmg)
        defer { Self.detach(mount) }
        let source = mount.appendingPathComponent("Nexus.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: source.path) else { throw UpdateError.badImage }
        let staged = workFolder.appendingPathComponent("Nexus.app", isDirectory: true)
        try? FileManager.default.removeItem(at: staged)
        guard Self.run("/usr/bin/ditto", [source.path, staged.path]) == 0 else { throw UpdateError.badImage }
        try? FileManager.default.removeItem(at: dmg)
        try Self.verify(app: staged, expectedSigner: signer)
        return staged
    }

    private struct Signer: Equatable {
        let identifier: String
        let leafCertificate: Data
    }

    private static func signer(of url: URL) throws -> Signer {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code, let signer = signingIdentity(of: code)
        else { throw UpdateError.notSigned }
        return signer
    }

    private static func signingIdentity(of code: SecStaticCode) -> Signer? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any],
              let identifier = values[kSecCodeInfoIdentifier as String] as? String,
              let certificates = values[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first
        else { return nil }
        return Signer(identifier: identifier, leafCertificate: SecCertificateCopyData(leaf) as Data)
    }

    private static func verify(app: URL, expectedSigner: Signer) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code
        else { throw UpdateError.otherSigner }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard let architectures = Bundle(url: app)?.executableArchitectures,
              architectures.count == 2,
              Set(architectures.map(\.int32Value)) == Set([CPU_TYPE_ARM64, CPU_TYPE_X86_64]),
              SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
        else { throw UpdateError.otherSigner }

        // Valid code signatures may belong to different signers. Compare both slices with the running app.
        for architecture in ["arm64", "x86_64"] {
            var slice: SecStaticCode?
            let attributes = [kSecCodeAttributeArchitecture as String: architecture] as CFDictionary
            guard SecStaticCodeCreateWithPathAndAttributes(app as CFURL, [], attributes, &slice) == errSecSuccess,
                  let slice, signingIdentity(of: slice) == expectedSigner
            else { throw UpdateError.otherSigner }
        }
    }

    private static func attach(_ dmg: URL) throws -> URL {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["attach", "-nobrowse", "-readonly", "-noautoopen", "-noverify", "-plist", dmg.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw UpdateError.badImage }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let point = entities.compactMap({ $0["mount-point"] as? String }).first
        else { throw UpdateError.badImage }
        return URL(fileURLWithPath: point, isDirectory: true)
    }

    private static func detach(_ mount: URL) {
        if run("/usr/bin/hdiutil", ["detach", mount.path, "-quiet"]) != 0 {
            _ = run("/usr/bin/hdiutil", ["detach", mount.path, "-quiet", "-force"])
        }
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    // MARK: Install

    /// True when the folder of the running app is writable by this user. Otherwise Install asks for the
    /// administrator password once.
    public var needsAdministrator: Bool {
        let fm = FileManager.default
        return !fm.isWritableFile(atPath: appURL.deletingLastPathComponent().path) || !fm.isWritableFile(atPath: appURL.path)
    }

    /// Starts the swap script for the staged app and returns; the caller quits Nexus right after.
    public func install(staged: URL) throws {
        let script = workFolder.appendingPathComponent("swap.sh")
        try Self.swapScript.write(to: script, atomically: true, encoding: .utf8)
        let trash = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        let arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), staged.path, appURL.path, trash.path, "open", String(getuid())]
        if needsAdministrator {
            let command = (["/usr/bin/nohup", "/bin/sh"] + arguments).map(Self.shellQuoted).joined(separator: " ") + " >/dev/null 2>&1 &"
            let source = "do shell script \"\(Self.appleScriptEscaped(command))\" with administrator privileges"
            guard Self.run("/usr/bin/osascript", ["-e", source]) == 0 else { throw UpdateError.noPermission }
        } else {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = arguments
            do { try process.run() } catch { throw UpdateError.noPermission }
        }
    }

    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func shellQuotedForTests(_ text: String) -> String { shellQuoted(text) }

    static func appleScriptEscaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Arguments: pid to wait for, staged app, target app, Trash folder, "open" or "none", the user's uid.
    /// The new app is copied next to the target first, so the swap itself is two renames on one volume. If the
    /// second rename fails, the old app goes back. The microphone cleanup agent waits 45 seconds before it looks
    /// at the app path, far longer than this gap.
    public static let swapScript = """
    #!/bin/sh
    pid=$1; staged=$2; target=$3; trash=$4; launch=$5; uid=$6
    i=0
    while kill -0 "$pid" 2>/dev/null && [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done
    parent=$(dirname "$target")
    next="$parent/.Nexus-update-$$.app"
    rm -rf "$next"
    /usr/bin/ditto "$staged" "$next" || exit 1
    mkdir -p "$trash"
    old="$trash/Nexus $(date +%Y%m%d-%H%M%S).app"
    if [ -e "$target" ]; then
        mv "$target" "$old" || { rm -rf "$next"; exit 1; }
    fi
    if ! mv "$next" "$target"; then
        [ -e "$old" ] && mv "$old" "$target"
        rm -rf "$next"
        exit 1
    fi
    rm -rf "$staged"
    if [ "$launch" = open ]; then
        if [ "$(id -u)" = 0 ] && [ -n "$uid" ] && [ "$uid" != 0 ]; then
            /bin/launchctl asuser "$uid" /usr/bin/open "$target"
        else
            /usr/bin/open "$target"
        fi
    fi
    """
}
