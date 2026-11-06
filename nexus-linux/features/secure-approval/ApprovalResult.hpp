#pragma once

#include <string>

namespace nexus {

enum class ApprovalOutcome {
    Verified,
    Cancelled,
    NotConfigured,
    Failed,
};

// The polkit answer, read the same way as Windows Hello and Touch ID results.
ApprovalOutcome approvalOutcome(bool authorized, bool dismissed, const std::string& error);
// The line under the pairing dialog. Empty when nothing needs saying.
std::string approvalMessage(ApprovalOutcome outcome);

}
