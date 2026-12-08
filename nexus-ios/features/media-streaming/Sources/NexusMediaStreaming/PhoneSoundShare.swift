import AudioToolbox
import CoreMedia
import Foundation

/// What the app and its broadcast extension share through the app group: the Nexus data folder (identity
/// and trusted devices) and which computer the phone's sound goes to.
enum PhoneSoundShare {
    /// The app group this copy was signed with. Info.plist names group.<app bundle id> from the NEXUS_BUNDLE_ID
    /// build setting, but AltStore and Sideloadly sign the .ipa again under a new bundle id
    /// (local.nexus.ios.<team>) and rename the group with it. So the groups in the provisioning profile come
    /// first, and the one that iOS actually opens wins.
    static let group: String? = {
        let named = (Bundle.main.object(forInfoDictionaryKey: "NexusAppGroup") as? String).flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 }
        let candidates = groupCandidates(named: named, provisioned: provisionedGroups(), bundleID: Bundle.main.bundleIdentifier)
        return candidates.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
    }()

    /// The groups to try, best first: those in the profile that start with the Info.plist name, then the
    /// others in the profile, then group.<app bundle id> without the extension suffix, then the Info.plist name.
    static func groupCandidates(named: String?, provisioned: [String], bundleID: String?) -> [String] {
        var list: [String] = []
        func add(_ value: String?) {
            if let value, value.hasPrefix("group."), !value.contains("*"), !list.contains(value) { list.append(value) }
        }
        if let named {
            provisioned.filter { $0.hasPrefix(named) }.sorted { $0.count < $1.count }.forEach(add)
        }
        provisioned.forEach(add)
        if let bundleID {
            let suffix = [".broadcast", ".share"].first { bundleID.hasSuffix($0) } ?? ""
            add("group." + bundleID.dropLast(suffix.count))
        }
        add(named)
        return list
    }

    /// The app groups in this bundle's embedded.mobileprovision, or none when there is no profile.
    static func provisionedGroups(_ bundle: Bundle = .main) -> [String] {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return [] }
        return groups(inProfile: data)
    }

    /// Reads the application-groups entitlement out of a provisioning profile. The profile is a signed
    /// CMS blob with the plist inside it as plain text.
    static func groups(inProfile data: Data) -> [String] {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    static var container: URL? {
        guard let group else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    /// The Nexus data folder inside the app group, or nil when the app group was not signed in.
    static var dataDirectory: URL? {
        container?.appendingPathComponent("Nexus", isDirectory: true)
    }

    private static var defaults: UserDefaults? {
        group.flatMap { UserDefaults(suiteName: $0) }
    }

    struct Target: Equatable {
        var id: UUID
        var name: String
        var host: String
        var port: UInt16
    }

    static var target: Target? {
        get {
            guard let defaults, let raw = defaults.string(forKey: "soundTarget.id"), let id = UUID(uuidString: raw),
                  let host = defaults.string(forKey: "soundTarget.host"), !host.isEmpty else { return nil }
            let port = defaults.integer(forKey: "soundTarget.port")
            guard port > 0, port <= Int(UInt16.max) else { return nil }
            return Target(id: id, name: defaults.string(forKey: "soundTarget.name") ?? "Computer", host: host, port: UInt16(port))
        }
        set {
            guard let defaults else { return }
            if let newValue {
                defaults.set(newValue.id.uuidString, forKey: "soundTarget.id")
                defaults.set(newValue.name, forKey: "soundTarget.name")
                defaults.set(newValue.host, forKey: "soundTarget.host")
                defaults.set(Int(newValue.port), forKey: "soundTarget.port")
            } else {
                for key in ["soundTarget.id", "soundTarget.name", "soundTarget.host", "soundTarget.port"] {
                    defaults.removeObject(forKey: key)
                }
            }
        }
    }

    /// The name of this iPhone as Nexus knows it, so the extension opens the same identity under the same name.
    static var deviceName: String? {
        get { defaults?.string(forKey: "deviceName") }
        set { defaults?.set(newValue, forKey: "deviceName") }
    }

    /// The extension says here whether it is sending, so the app can show it.
    static var sendingSince: Date? {
        get { defaults?.object(forKey: "sendingSince") as? Date }
        set { defaults?.set(newValue, forKey: "sendingSince") }
    }

    /// The extension writes the time here every `beatEvery` seconds while it sends. iOS can end the
    /// extension without calling `broadcastFinished`, and then `sendingSince` stays set: a beat that
    /// stopped coming is how the app tells a broadcast that died from one that runs.
    static var sendingBeat: Date? {
        get { defaults?.object(forKey: "sendingBeat") as? Date }
        set { defaults?.set(newValue, forKey: "sendingBeat") }
    }

    static let beatEvery: TimeInterval = 2
    /// A broadcast with no beat for this long is over.
    static let beatExpires: TimeInterval = 8

    /// Whether the broadcast is sending at `now`, from the mark and the last beat the extension left.
    static func isSending(since: Date?, beat: Date?, now: Date) -> Bool {
        guard since != nil, let beat else { return false }
        return abs(now.timeIntervalSince(beat)) <= beatExpires
    }

    /// Whether the broadcast is sending now. A mark left by an extension that iOS ended is cleared here,
    /// so Nexus does not show a dead broadcast as running or keep the iPhone muted for it.
    static func sendingNow(_ now: Date = Date()) -> Bool {
        let since = sendingSince
        if isSending(since: since, beat: sendingBeat, now: now) { return true }
        if since != nil {
            sendingSince = nil
            sendingBeat = nil
        }
        return false
    }

    /// The extension marks the start, and the end, of sending. The beat is written first so the app
    /// never sees a mark without one.
    static func markSending(_ on: Bool) {
        sendingBeat = on ? Date() : nil
        sendingSince = on ? Date() : nil
        // The app hears this at once, so it mutes the iPhone, or brings the volume back, without waiting for its next look.
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(sendingChanged as CFString), nil, nil, true)
    }

    /// The name of the system-wide note the extension posts when it starts or stops sending.
    static var sendingChanged: String { (group ?? "local.nexus") + ".sending" }

    private static var sendingWatcher: (() -> Void)?

    /// Calls `changed` on the main thread each time the extension starts or stops sending.
    static func watchSending(_ changed: @escaping () -> Void) {
        let first = sendingWatcher == nil
        sendingWatcher = changed
        guard first else { return }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { PhoneSoundShare.sendingWatcher?() }
        }, sendingChanged as CFString, nil, .deliverImmediately)
    }

    /// The volume this iPhone had before Nexus muted it for a broadcast. It survives the app being closed,
    /// so the volume comes back the next time Nexus is on screen.
    static var volumeBeforeMute: Float? {
        get { (defaults?.object(forKey: "volumeBeforeMute") as? NSNumber)?.floatValue }
        set {
            if let newValue { defaults?.set(newValue, forKey: "volumeBeforeMute") } else { defaults?.removeObject(forKey: "volumeBeforeMute") }
        }
    }

    /// Moves the files of the old data folder into the app group the first time, so the device keeps its
    /// identity and its trusted devices.
    static func adopt(from old: URL) -> URL? {
        guard let shared = dataDirectory else { return nil }
        let manager = FileManager.default
        try? manager.createDirectory(at: shared, withIntermediateDirectories: true)
        let marker = shared.appendingPathComponent("identity.json")
        if !manager.fileExists(atPath: marker.path), let items = try? manager.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) {
            for item in items {
                let destination = shared.appendingPathComponent(item.lastPathComponent)
                if !manager.fileExists(atPath: destination.path) {
                    try? manager.copyItem(at: item, to: destination)
                }
            }
        }
        return shared
    }
}

/// ReplayKit hands over app sound in whatever layout the system chose: Int16 or Float32, big- or little-endian,
/// interleaved or not. The stream carries Int16 little-endian, interleaved, one or two channels.
enum PhoneSoundPack {
    struct Format: Equatable {
        var sampleRate: UInt32
        var channels: UInt16
    }

    /// The stream format for this source, or nil when the stream cannot carry it (the core takes 44.1 or 48 kHz).
    static func format(_ description: AudioStreamBasicDescription) -> Format? {
        let rate = UInt32(description.mSampleRate.rounded())
        guard rate == 44_100 || rate == 48_000, description.mChannelsPerFrame > 0 else { return nil }
        return Format(sampleRate: rate, channels: UInt16(min(2, description.mChannelsPerFrame)))
    }

    /// Converts raw sample bytes in the layout `description` names into Int16 LE interleaved, at most two channels.
    /// `planes` holds one buffer per channel when the source is not interleaved, otherwise one buffer.
    static func pack(_ planes: [Data], _ description: AudioStreamBasicDescription) -> Data {
        let float = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let bigEndian = description.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        let interleaved = description.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let bits = Int(description.mBitsPerChannel)
        let channels = Int(max(1, description.mChannelsPerFrame))
        let outChannels = min(2, channels)
        guard (float && bits == 32) || (!float && bits == 16), let first = planes.first else { return Data() }
        let width = bits / 8

        func sample(_ data: Data, _ index: Int) -> Int16 {
            let offset = index * width
            guard offset + width <= data.count else { return 0 }
            return data.withUnsafeBytes { raw in
                if float {
                    var bitsValue = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                    bitsValue = bigEndian ? UInt32(bigEndian: bitsValue) : UInt32(littleEndian: bitsValue)
                    let value = max(-1, min(1, Float(bitPattern: bitsValue)))
                    return Int16((value * 32767).rounded())
                }
                let value = raw.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                return bigEndian ? Int16(bigEndian: value) : Int16(littleEndian: value)
            }
        }

        let frames = interleaved ? first.count / (width * channels) : first.count / width
        var out = Data(count: frames * outChannels * 2)
        out.withUnsafeMutableBytes { raw in
            let target = raw.bindMemory(to: Int16.self)
            for frame in 0..<frames {
                for channel in 0..<outChannels {
                    let value: Int16
                    if interleaved {
                        value = sample(first, frame * channels + channel)
                    } else {
                        value = sample(planes[min(channel, planes.count - 1)], frame)
                    }
                    target[frame * outChannels + channel] = value.littleEndian
                }
            }
        }
        return out
    }

    /// The sound of one ReplayKit sample buffer, packed for the stream, with its format.
    static func pack(_ buffer: CMSampleBuffer) -> (Format, Data)? {
        guard let description = buffer.formatDescription?.audioStreamBasicDescription, let format = format(description) else { return nil }
        var planes: [Data] = []
        try? buffer.withAudioBufferList { list, _ in
            for audio in list {
                guard let bytes = audio.mData else { continue }
                planes.append(Data(bytes: bytes, count: Int(audio.mDataByteSize)))
            }
        }
        let packed = pack(planes, description)
        return packed.isEmpty ? nil : (format, packed)
    }
}
