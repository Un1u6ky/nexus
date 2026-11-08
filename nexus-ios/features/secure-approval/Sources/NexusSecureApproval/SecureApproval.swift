import LocalAuthentication

enum ApprovalDecision {
    static let passcodeMessage = String(localized: "Set a device passcode before pairing a new device.")
    static let rejectedMessage = String(localized: "Pairing was not confirmed.")

    static func cancelled(_ code: LAError.Code?) -> Bool {
        code == .userCancel || code == .appCancel || code == .systemCancel
    }

    static func outcome(confirmed: Bool, cancelled: Bool) -> (ok: Bool, message: String?) {
        if confirmed { return (true, nil) }
        if cancelled { return (false, nil) }
        return (false, rejectedMessage)
    }
}

enum DeviceApproval {
    static func confirm(reason: String, done: @escaping (_ ok: Bool, _ message: String?) -> Void) {
        let context = LAContext()
        var probe: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &probe) else {
            DispatchQueue.main.async {
                done(false, ApprovalDecision.passcodeMessage)
            }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, error in
            let decision = ApprovalDecision.outcome(confirmed: ok, cancelled: ApprovalDecision.cancelled((error as? LAError)?.code))
            DispatchQueue.main.async {
                done(decision.ok, decision.message)
            }
        }
    }
}
