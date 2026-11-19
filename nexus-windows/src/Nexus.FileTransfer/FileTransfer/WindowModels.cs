namespace Nexus.FileTransfer;

public enum TransferPhase
{
    Idle,
    Requested,
    WaitingForAcceptance,
    Accepted,
    Transferring,
    Verifying,
    Completed,
    Rejected,
    Failed,
    Cancelled,
}

public static class TransferPhases
{
    public static bool IsTerminal(this TransferPhase phase) => phase is
        TransferPhase.Completed or TransferPhase.Rejected or TransferPhase.Failed or TransferPhase.Cancelled;
}

public enum TransferDirection
{
    Outgoing,
    Incoming,
}

public sealed class TransferSnapshot
{
    public required Guid Id { get; init; }
    public required string PeerName { get; init; }
    public required TransferDirection Direction { get; set; }
    public required string FileName { get; set; }
    public long BytesDone { get; set; }
    public long BytesTotal { get; init; }
    public TransferPhase Phase { get; set; }
    public double SpeedBytesPerSecond { get; set; }
    public double? EtaSeconds { get; set; }
    public string StatusText { get; set; } = "";

    /// Where a received transfer was saved: the top-level files and folders.
    public IReadOnlyList<string> SavedPaths { get; set; } = Array.Empty<string>();

    /// A finished incoming transfer can be shown in Explorer.
    public bool CanReveal => Direction == TransferDirection.Incoming && Phase == TransferPhase.Completed && SavedPaths.Count > 0;

    public double Fraction
    {
        get
        {
            if (BytesTotal <= 0)
            {
                return Phase == TransferPhase.Completed ? 1 : 0;
            }

            return Math.Min(1, (double)BytesDone / BytesTotal);
        }
    }
}

public sealed class IncomingFile
{
    public required int Index { get; init; }
    public required string Filename { get; init; }
    public required long Size { get; init; }
    public required string MimeType { get; init; }
}

public sealed class IncomingOffer
{
    public required Guid TransferId { get; init; }
    public required string PeerName { get; init; }
    public required Guid PeerId { get; init; }
    public required IReadOnlyList<IncomingFile> Files { get; init; }
}

public sealed class IncomingDecision
{
    public required bool Accepted { get; init; }
    public string? Directory { get; init; }
}

public sealed class PairingPrompt
{
    public required Guid DeviceId { get; init; }
    public required string DeviceName { get; init; }
    public required string Platform { get; init; }
    public required string FingerprintHex { get; init; }
    /// Six digits, "123 456". The asking device shows the same code.
    public string Code { get; init; } = "";
}
