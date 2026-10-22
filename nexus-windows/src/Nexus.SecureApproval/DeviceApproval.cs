using Windows.Security.Credentials.UI;

namespace Nexus.SecureApproval;

public readonly record struct ApprovalDecision(bool Confirmed, string? Message);

public static class DeviceApproval
{
    public const string PasscodeMessage = "Set a device passcode before pairing a new device.";
    public const string RejectedMessage = "Pairing was not confirmed.";

    public static async Task<ApprovalDecision> Confirm(string reason)
    {
        var availability = await UserConsentVerifier.CheckAvailabilityAsync();
        if (availability == UserConsentVerifierAvailability.NotConfiguredForUser)
        {
            return new ApprovalDecision(false, PasscodeMessage);
        }

        var verified = await UserConsentVerifier.RequestVerificationAsync(reason);
        if (verified == UserConsentVerificationResult.Verified)
        {
            return new ApprovalDecision(true, null);
        }

        if (verified == UserConsentVerificationResult.Canceled)
        {
            return new ApprovalDecision(false, null);
        }

        return new ApprovalDecision(false, RejectedMessage);
    }
}
