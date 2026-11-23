using Windows.Security.Credentials.UI;
using Nexus.SecureApproval;
using Xunit;

namespace Nexus.SecureApproval.Tests;

public class ApprovalTests
{
    [Fact]
    public void AMissingPasscodeStopsPairing()
    {
        var decision = DeviceApproval.Decide(UserConsentVerifierAvailability.NotConfiguredForUser, UserConsentVerificationResult.Verified);
        Assert.False(decision.Confirmed);
        Assert.Equal(DeviceApproval.PasscodeMessage, decision.Message);
        Assert.Equal("Set a device passcode before pairing a new device.", DeviceApproval.PasscodeMessage);
    }

    [Fact]
    public void TheOutcomeMatchesTheOtherComputers()
    {
        var allowed = DeviceApproval.Decide(UserConsentVerifierAvailability.Available, UserConsentVerificationResult.Verified);
        Assert.True(allowed.Confirmed);
        Assert.Null(allowed.Message);

        var cancelled = DeviceApproval.Decide(UserConsentVerifierAvailability.Available, UserConsentVerificationResult.Canceled);
        Assert.False(cancelled.Confirmed);
        Assert.Null(cancelled.Message);

        var rejected = DeviceApproval.Decide(UserConsentVerifierAvailability.Available, UserConsentVerificationResult.RetriesExhausted);
        Assert.False(rejected.Confirmed);
        Assert.Equal(DeviceApproval.RejectedMessage, rejected.Message);

        var missing = DeviceApproval.Decide(UserConsentVerifierAvailability.Available, null);
        Assert.False(missing.Confirmed);
        Assert.Equal(DeviceApproval.RejectedMessage, missing.Message);
    }

    [Fact]
    public void AnUnavailableHelloSaysWhy()
    {
        var missing = DeviceApproval.Decide(UserConsentVerifierAvailability.DeviceNotPresent, null);
        Assert.False(missing.Confirmed);
        Assert.Equal(DeviceApproval.NotSetUpMessage, missing.Message);

        var policy = DeviceApproval.Decide(UserConsentVerifierAvailability.DisabledByPolicy, null);
        Assert.False(policy.Confirmed);
        Assert.Equal(DeviceApproval.PolicyMessage, policy.Message);

        var busy = DeviceApproval.Decide(UserConsentVerifierAvailability.DeviceBusy, null);
        Assert.False(busy.Confirmed);
        Assert.Equal(DeviceApproval.BusyMessage, busy.Message);

        var answered = DeviceApproval.Decide(UserConsentVerifierAvailability.Available, UserConsentVerificationResult.DeviceNotPresent);
        Assert.False(answered.Confirmed);
        Assert.Equal(DeviceApproval.NotSetUpMessage, answered.Message);
    }
}
