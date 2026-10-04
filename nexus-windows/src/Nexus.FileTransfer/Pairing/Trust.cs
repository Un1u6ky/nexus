using Nexus.Protocol;

namespace Nexus.Pairing;

public enum TrustState
{
    Unknown,
    Trusted,
    Blocked,
}

public sealed class TrustedDeviceRecord
{
    public required Guid DeviceId { get; init; }
    public required string DeviceName { get; set; }
    public required DevicePlatform Platform { get; init; }
    public required byte[] PublicKeyFingerprint { get; init; }
    public required byte[] CertificateFingerprint { get; init; }
    public required TrustState State { get; set; }
    public DateTimeOffset UpdatedAt { get; set; } = DateTimeOffset.UtcNow;
}
