import Foundation
import HeadsetWire
import IOBluetooth
import ObjectiveC.runtime

// IOBluetoothHandsFreeDevice normally opens the RFCOMM channel from its SDP query, but a
// custom SDP query can be cached separately and use a dynamic channel the stack is not listening on
// (seen on Android: SDP advertises 1 while HFP AG listens on 3). Keep the chosen channel in the
// object's private field before the framework opens the RFCOMM connection.
private enum RFCOMMOverride {
    static var channel: UInt8 = 0
}

private extension IOBluetoothHandsFreeDevice {
    @objc(nexus_openRFCOMMChannel)
    func nexus_openRFCOMMChannel() {
        if RFCOMMOverride.channel > 0 {
            setValue(NSNumber(value: RFCOMMOverride.channel), forKey: "deviceRFCOMMChannelID")
        }
        nexus_openRFCOMMChannel()
    }
}

private func installRFCOMMOverride() {
    let cls: AnyClass = IOBluetoothHandsFreeDevice.self
    guard let original = class_getInstanceMethod(cls, NSSelectorFromString("openRFCOMMChannel")),
          let replacement = class_getInstanceMethod(cls, NSSelectorFromString("nexus_openRFCOMMChannel")) else { return }
    method_exchangeImplementations(original, replacement)
}

// All Bluetooth operations and delegate callbacks run on the main run loop.
final class Headset: NSObject, IOBluetoothHandsFreeDeviceDelegate {
    private var phone: IOBluetoothHandsFreeDevice?
    private var state = HeadsetState()
    private var timeout: Timer?
    private var targetAddress: String?
    private var channels: [UInt8] = []
    private var nextChannel = 0

    private func paired() -> [IOBluetoothDevice] {
        var seen = Set<String>()
        var devices: [IOBluetoothDevice] = []
        for device in (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
            where device.isHandsFreeAudioGateway {
            guard let address = device.addressString, seen.insert(address).inserted else { continue }
            devices.append(device)
        }
        return devices
    }

    private func publish() {
        guard var data = try? JSONEncoder().encode(state) else { return }
        data.append(10)
        do { try FileHandle.standardOutput.write(contentsOf: data) }
        catch { shutdown() }
    }

    private func cleanupConnection() {
        timeout?.invalidate()
        timeout = nil
        phone?.delegate = nil
        if phone?.isSCOConnected() == true { phone?.transferAudioToPhone() }
        phone?.disconnect()
        phone = nil
    }

    private func disconnect() {
        cleanupConnection()
        targetAddress = nil
        channels = []
        nextChannel = 0
        let phones = state.phones
        state = HeadsetState()
        state.phones = phones
    }

    func shutdown() -> Never {
        disconnect()
        exit(0)
    }

    private func failed() {
        cleanupConnection()
        targetAddress = nil
        channels = []
        nextChannel = 0
        let phones = state.phones
        state = HeadsetState()
        state.phones = phones
        state.link = .failed
        publish()
    }

    /// Channels worth trying for this phone: the SDP-advertised HFP channel first, then free
    /// RFCOMM channels up to 15. Some Android builds advertise a stale HFP channel while the
    /// running HFP AG listens on the next free channel.
    private func candidateChannels(for device: IOBluetoothDevice) -> [UInt8] {
        func channel(_ record: IOBluetoothSDPServiceRecord) -> UInt8 {
            var value: BluetoothRFCOMMChannelID = 0
            return record.getRFCOMMChannelID(&value) == kIOReturnSuccess ? value : 0
        }
        var used = Set<UInt8>()
        for service in (device.services as? [IOBluetoothSDPServiceRecord]) ?? [] {
            let value = channel(service)
            if value > 0 { used.insert(value) }
        }
        var list: [UInt8] = []
        if let record = device.getServiceRecord(for: IOBluetoothSDPUUID(uuid16: 0x111f)) {
            let advertised = channel(record)
            if advertised > 0 { list.append(advertised) }
        }
        for value in UInt8(1)...UInt8(15) where !used.contains(value) && !list.contains(value) {
            list.append(value)
            if list.count >= 4 { break }
        }
        return list.isEmpty ? [1, 2, 3, 4] : list
    }

    private func beginAttempt() {
        guard let address = targetAddress, nextChannel < channels.count,
              let device = paired().first(where: { $0.addressString == address }) else {
            failed()
            return
        }
        cleanupConnection()
        RFCOMMOverride.channel = channels[nextChannel]
        nextChannel += 1
        guard let handsFree = IOBluetoothHandsFreeDevice(device: device, delegate: self) else {
            attemptFailed()
            return
        }
        phone = handsFree
        state.link = .connecting
        publish()
        timeout = .scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self, weak handsFree] _ in
            guard let self, let handsFree, self.phone === handsFree else { return }
            self.attemptFailed(handsFree)
        }
        handsFree.connect()
    }

    private func attemptFailed(_ failedPhone: IOBluetoothHandsFreeDevice? = nil) {
        if let failedPhone, failedPhone !== phone { return }
        timeout?.invalidate()
        timeout = nil
        if state.call != .idle || nextChannel >= channels.count {
            failed()
            return
        }
        beginAttempt()
    }

    func handle(_ command: HeadsetCommand) {
        switch command {
        case .refresh:
            state.phones = paired().map { HeadsetPhone(id: $0.addressString, name: $0.nameOrAddress) }
            publish()
        case .connect(let address):
            guard state.call == .idle else { return }
            disconnect()
            guard let device = paired().first(where: { $0.addressString == address }) else {
                failed()
                return
            }
            targetAddress = address
            channels = candidateChannels(for: device)
            nextChannel = 0
            beginAttempt()
        case .answer:
            if state.call == .incoming { phone?.acceptCall() }
        case .end:
            if state.call != .idle { phone?.endCall() }
        case .mute(let muted):
            guard state.audio else { return }
            phone?.isInputMuted = muted
            update()
        case .hold:
            if state.canHold && (state.call == .active || state.call == .held) { phone?.holdCall() }
        case .tone(let digit):
            if state.call == .active && digit.count == 1 && "0123456789*#".contains(digit) {
                phone?.sendDTMF(digit)
            }
        }
    }

    private func update() {
        guard let phone, state.link == .connected else { return }
        let previous = state.call
        let setup = phone.indicator(IOBluetoothHandsFreeIndicatorCallSetup)
        if phone.indicator(IOBluetoothHandsFreeIndicatorCallHeld) == 2 {
            state.call = .held
        } else if phone.indicator(IOBluetoothHandsFreeIndicatorCall) == 1 {
            state.call = .active
        } else if setup == 1 {
            state.call = .incoming
        } else if setup == 2 || setup == 3 {
            state.call = .outgoing
        } else {
            state.call = .idle
            state.caller = ""
            state.callerNumber = ""
        }
        state.audio = phone.isSCOConnected()
        state.muted = state.audio && phone.isInputMuted
        // macOS keeps HFP call audio on the phone for third-party apps; the helper only exposes
        // call controls and status here.
        state.audioFailed = false
        publish()
        if previous != state.call && state.call != .idle {
            phone.currentCallList()
        }
    }

    func handsFree(_ device: IOBluetoothHandsFree!, connected status: NSNumber!) {
        guard device === phone else { return }
        timeout?.invalidate()
        timeout = nil
        guard status?.intValue == 0 else {
            attemptFailed(phone)
            return
        }
        state.link = .connected
        state.canHold = device.deviceCallHoldModes & UInt32(IOBluetoothHandsFreeCallHoldModes.mode2.rawValue) != 0
        update()
    }

    func handsFree(_ device: IOBluetoothHandsFree!, disconnected status: NSNumber!) {
        if device === phone { attemptFailed(phone) }
    }

    func handsFree(_ device: IOBluetoothHandsFree!, scoConnectionOpened status: NSNumber!) {
        if device === phone { update() }
    }

    func handsFree(_ device: IOBluetoothHandsFree!, scoConnectionClosed status: NSNumber!) {
        if device === phone { update() }
    }

    func handsFree(_ device: IOBluetoothHandsFreeDevice!, isCallActive active: NSNumber!) {
        if device === phone { update() }
    }

    func handsFree(_ device: IOBluetoothHandsFreeDevice!, callSetupMode mode: NSNumber!) {
        if device === phone { update() }
    }

    func handsFree(_ device: IOBluetoothHandsFreeDevice!, callHoldState held: NSNumber!) {
        if device === phone { update() }
    }

    func handsFree(_ device: IOBluetoothHandsFreeDevice!, incomingCallFrom number: String!) {
        guard device === phone, state.call == .incoming, let number else { return }
        state.caller = number
        state.callerNumber = number
        publish()
    }

    func handsFree(_ device: IOBluetoothHandsFreeDevice!, currentCall call: [AnyHashable: Any]!) {
        guard device === phone, state.call != .idle, let call,
              let status = call[IOBluetoothHandsFreeCallStatus] as? NSNumber,
              status.intValue != 5 else { return }
        let name = (call[IOBluetoothHandsFreeCallName] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let number = (call[IOBluetoothHandsFreeCallNumber] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !number.isEmpty { state.callerNumber = number }
        if !name.isEmpty {
            state.caller = name
        } else if !number.isEmpty {
            state.caller = number
        }
        publish()
    }
}

signal(SIGPIPE, SIG_IGN)
installRFCOMMOverride()
let headset = Headset()
DispatchQueue.global().async {
    while let line = readLine() {
        guard let command = try? JSONDecoder().decode(HeadsetCommand.self, from: Data(line.utf8)) else { continue }
        DispatchQueue.main.async { headset.handle(command) }
    }
    // EOF also covers Nexus crashing or being force-quit. Never hang up the call.
    DispatchQueue.main.async { headset.shutdown() }
}
RunLoop.main.run()
