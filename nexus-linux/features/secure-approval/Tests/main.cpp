#include "ApprovalResult.hpp"

#include <cstdlib>
#include <iostream>

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    using nexus::ApprovalOutcome;
    expect(nexus::approvalOutcome(true, false, "") == ApprovalOutcome::Verified, "authorized is verified");
    expect(nexus::approvalOutcome(false, true, "") == ApprovalOutcome::Cancelled, "a dismissed dialog is a cancel");
    expect(nexus::approvalOutcome(false, false, "") == ApprovalOutcome::Failed, "a refusal fails");
    expect(nexus::approvalOutcome(false, false, "org.freedesktop.PolicyKit1.Error.Failed Action local.nexus.pair is not registered") == ApprovalOutcome::NotConfigured, "no policy falls back to the dialog");
    expect(nexus::approvalOutcome(false, false, "org.freedesktop.PolicyKit1.Error.Cancelled") == ApprovalOutcome::Cancelled, "cancel error");
    expect(nexus::approvalMessage(ApprovalOutcome::Failed) == "Pairing was not confirmed.", "failure text");
    expect(nexus::approvalMessage(ApprovalOutcome::Cancelled).empty(), "a cancel says nothing");
    std::cout << checks << " checks passed\n";
    return 0;
}
