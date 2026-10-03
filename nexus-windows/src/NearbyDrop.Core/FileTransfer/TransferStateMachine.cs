using System.Security.Cryptography;
using NearbyDrop.Protocol;

namespace NearbyDrop.FileTransfer;

public static class FileHasher
{
    public static byte[] Sha256(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 64 * 1024, FileOptions.SequentialScan);
        return Sha256(stream);
    }

    public static byte[] Sha256(Stream stream)
    {
        using var hasher = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        var buffer = new byte[ProtocolConstants.MaxChunkData];
        while (true)
        {
            var read = stream.Read(buffer, 0, buffer.Length);
            if (read == 0)
            {
                break;
            }

            hasher.AppendData(buffer, 0, read);
        }

        return hasher.GetHashAndReset();
    }

    public static byte[] Sha256(ReadOnlySpan<byte> data) => SHA256.HashData(data);
}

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

public enum TransferEvent
{
    Request,
    MetadataReady,
    Accept,
    Reject,
    StartBytes,
    BytesFinished,
    HashOk,
    HashFailed,
    Cancel,
    Fail,
}

public enum TransferDirection
{
    Outgoing,
    Incoming,
}

public struct TransferStateMachine
{
    public TransferStateMachine()
    {
        Phase = TransferPhase.Idle;
    }

    public TransferPhase Phase { get; private set; }

    public void Apply(TransferEvent transferEvent) => Phase = Transition(Phase, transferEvent);

    public static TransferPhase Transition(TransferPhase phase, TransferEvent transferEvent) => (phase, transferEvent) switch
    {
        (TransferPhase.Idle, TransferEvent.Request) => TransferPhase.Requested,
        (TransferPhase.Requested, TransferEvent.MetadataReady) => TransferPhase.WaitingForAcceptance,
        (TransferPhase.WaitingForAcceptance, TransferEvent.Accept) => TransferPhase.Accepted,
        (TransferPhase.WaitingForAcceptance, TransferEvent.Reject) => TransferPhase.Rejected,
        (TransferPhase.Accepted, TransferEvent.StartBytes) => TransferPhase.Transferring,
        (TransferPhase.Transferring, TransferEvent.BytesFinished) => TransferPhase.Verifying,
        (TransferPhase.Verifying, TransferEvent.HashOk) => TransferPhase.Completed,
        (TransferPhase.Verifying, TransferEvent.HashFailed) => TransferPhase.Failed,
        (TransferPhase.Requested or TransferPhase.WaitingForAcceptance or TransferPhase.Accepted or TransferPhase.Transferring or TransferPhase.Verifying, TransferEvent.Cancel) => TransferPhase.Cancelled,
        (TransferPhase.Idle or TransferPhase.Requested or TransferPhase.WaitingForAcceptance or TransferPhase.Accepted or TransferPhase.Transferring or TransferPhase.Verifying, TransferEvent.Fail) => TransferPhase.Failed,
        _ => throw NearbyException.InvalidState($"{phase} + {transferEvent}"),
    };
}

public sealed class TransferSnapshot
{
    public required Guid Id { get; init; }
    public required string PeerName { get; init; }
    public required TransferDirection Direction { get; init; }
    public required string FileName { get; set; }
    public long BytesDone { get; set; }
    public long BytesTotal { get; init; }
    public TransferPhase Phase { get; set; }
    public double SpeedBytesPerSecond { get; set; }
    public double? EtaSeconds { get; set; }
    public string StatusText { get; set; } = "";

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
