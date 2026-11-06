#include "ApprovalResult.hpp"

namespace nexus {

ApprovalOutcome approvalOutcome(bool authorized, bool dismissed, const std::string& error) {
    if (!error.empty()) {
        // Without the Nexus polkit action installed, the plain dialog is the approval.
        if (error.find("not registered") != std::string::npos || error.find("ServiceUnknown") != std::string::npos) {
            return ApprovalOutcome::NotConfigured;
        }
        if (error.find("Cancelled") != std::string::npos) {
            return ApprovalOutcome::Cancelled;
        }
        return ApprovalOutcome::Failed;
    }
    if (authorized) {
        return ApprovalOutcome::Verified;
    }
    return dismissed ? ApprovalOutcome::Cancelled : ApprovalOutcome::Failed;
}

std::string approvalMessage(ApprovalOutcome outcome) {
    switch (outcome) {
    case ApprovalOutcome::Verified:
    case ApprovalOutcome::Cancelled:
    case ApprovalOutcome::NotConfigured:
        return {};
    case ApprovalOutcome::Failed:
        return "Pairing was not confirmed.";
    }
    return {};
}

}
