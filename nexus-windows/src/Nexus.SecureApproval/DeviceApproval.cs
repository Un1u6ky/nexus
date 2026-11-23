using Windows.Security.Credentials.UI;

namespace Nexus.SecureApproval;

public readonly record struct ApprovalDecision(bool Confirmed, string? Message);

public static class DeviceApproval
{
    public const string PasscodeMessage = "Set a device passcode before pairing a new device.";
    public const string RejectedMessage = "Pairing was not confirmed.";
    public const string NotSetUpMessage = "Windows Hello is not set up on this PC. Add a PIN in Settings › Accounts › Sign-in options, then allow again.";
    public const string PolicyMessage = "Windows Hello is turned off on this PC by its administrator, so pairing cannot be confirmed here.";
    public const string BusyMessage = "Windows Hello is busy. Try again in a moment.";
    public const string FailedMessage = "Windows Hello could not open on this PC.";

    /// <summary>
    /// Asks Windows Hello. An unpackaged desktop app has no CoreWindow, so the prompt is tied to
    /// <paramref name="window"/>: without it Windows 10 can answer at once without showing anything.
    /// </summary>
    public static async Task<ApprovalDecision> Confirm(string reason, IntPtr window)
    {
        try
        {
            var availability = await UserConsentVerifier.CheckAvailabilityAsync();
            if (availability != UserConsentVerifierAvailability.Available)
            {
                return Decide(availability, null);
            }

            var verified = window != IntPtr.Zero
                ? await UserConsentVerifierInterop.RequestVerificationForWindowAsync(window, reason)
                : await UserConsentVerifier.RequestVerificationAsync(reason);
            return Decide(availability, verified);
        }
        catch (Exception)
        {
            return new ApprovalDecision(false, FailedMessage);
        }
    }

    public static ApprovalDecision Decide(UserConsentVerifierAvailability availability, UserConsentVerificationResult? verified)
    {
        if (availability != UserConsentVerifierAvailability.Available)
        {
            return new ApprovalDecision(false, Unavailable(availability));
        }

        return verified switch
        {
            UserConsentVerificationResult.Verified => new ApprovalDecision(true, null),
            UserConsentVerificationResult.Canceled => new ApprovalDecision(false, null),
            UserConsentVerificationResult.NotConfiguredForUser => new ApprovalDecision(false, PasscodeMessage),
            UserConsentVerificationResult.DeviceNotPresent => new ApprovalDecision(false, NotSetUpMessage),
            UserConsentVerificationResult.DisabledByPolicy => new ApprovalDecision(false, PolicyMessage),
            UserConsentVerificationResult.DeviceBusy => new ApprovalDecision(false, BusyMessage),
            _ => new ApprovalDecision(false, RejectedMessage),
        };
    }

    static string Unavailable(UserConsentVerifierAvailability availability) => availability switch
    {
        UserConsentVerifierAvailability.NotConfiguredForUser => PasscodeMessage,
        UserConsentVerifierAvailability.DeviceNotPresent => NotSetUpMessage,
        UserConsentVerifierAvailability.DisabledByPolicy => PolicyMessage,
        UserConsentVerifierAvailability.DeviceBusy => BusyMessage,
        _ => RejectedMessage,
    };
}
