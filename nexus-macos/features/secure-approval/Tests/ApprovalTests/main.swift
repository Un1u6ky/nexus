import Foundation
import LocalAuthentication
import NexusSecureApproval

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

check(ApprovalDecision.cancelled(.userCancel), "the person can cancel")
check(ApprovalDecision.cancelled(.appCancel), "the app can cancel")
check(ApprovalDecision.cancelled(.systemCancel), "the system can cancel")
check(!ApprovalDecision.cancelled(.authenticationFailed), "a failed check is not a cancel")
check(!ApprovalDecision.cancelled(nil), "a missing error is not a cancel")

let allowed = ApprovalDecision.outcome(confirmed: true, cancelled: false)
check(allowed.ok && allowed.message == nil, "a confirmed pairing is allowed")
let cancelled = ApprovalDecision.outcome(confirmed: false, cancelled: true)
check(!cancelled.ok && cancelled.message == nil, "a cancelled pairing leaves no error")
let rejected = ApprovalDecision.outcome(confirmed: false, cancelled: false)
check(!rejected.ok && rejected.message == ApprovalDecision.rejectedMessage, "any other failure is reported")
check(ApprovalDecision.passcodeMessage == "Set a device passcode before pairing a new device.", "a Mac without a passcode explains why pairing stopped")

print("secure approval tests passed")
