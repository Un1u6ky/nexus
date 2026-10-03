namespace NearbyDrop.Protocol;

public enum ProtocolErrorKind
{
    BadMagic,
    UnsupportedVersion,
    PayloadTooLarge,
    Malformed,
    UnexpectedType,
}

public sealed class ProtocolException : Exception
{
    public ProtocolException(ProtocolErrorKind kind, string message, int? size = null, byte? version = null)
        : base(message)
    {
        Kind = kind;
        Size = size;
        Version = version;
    }

    public ProtocolErrorKind Kind { get; }
    public int? Size { get; }
    public byte? Version { get; }

    public static ProtocolException BadMagic() => new(ProtocolErrorKind.BadMagic, "Bad frame magic");

    public static ProtocolException UnsupportedVersion(byte version) =>
        new(ProtocolErrorKind.UnsupportedVersion, $"Unsupported version {version}", version: version);

    public static ProtocolException PayloadTooLarge(int size) =>
        new(ProtocolErrorKind.PayloadTooLarge, $"Payload is too large ({size})", size);

    public static ProtocolException Malformed(string detail) =>
        new(ProtocolErrorKind.Malformed, $"Malformed {detail}");

    public static ProtocolException UnexpectedType() =>
        new(ProtocolErrorKind.UnexpectedType, "Unexpected message type");
}

public enum NearbyError
{
    ProtocolViolation,
    IdentityMismatch,
    Blocked,
    Rejected,
    Timeout,
    Cancelled,
    BluetoothTransferUnsupported,
    NoLocalNetwork,
    Busy,
    HashMismatch,
    SizeMismatch,
    InvalidFilename,
    Unsupported,
    FileSystem,
    Closed,
    KeyStorage,
    Tls,
    InvalidState,
}

public sealed class NearbyException : Exception
{
    public NearbyException(NearbyError error, string message)
        : base(message)
    {
        Error = error;
    }

    public NearbyError Error { get; }

    public string WireCode => Error switch
    {
        NearbyError.HashMismatch => "hash_mismatch",
        NearbyError.SizeMismatch => "size_mismatch",
        NearbyError.InvalidFilename => "invalid_name",
        NearbyError.Timeout => "timeout",
        NearbyError.Busy => "busy",
        NearbyError.Unsupported => "unsupported",
        NearbyError.Cancelled => "transfer_cancelled",
        NearbyError.Blocked => "blocked",
        NearbyError.Rejected => "rejected",
        NearbyError.IdentityMismatch => "identity",
        _ => "protocol",
    };

    public static NearbyException Protocol(string message) => new(NearbyError.ProtocolViolation, message);
    public static NearbyException Identity() => new(NearbyError.IdentityMismatch, "Peer identity did not match");
    public static NearbyException Blocked() => new(NearbyError.Blocked, "Device is blocked");
    public static NearbyException Rejected() => new(NearbyError.Rejected, "Transfer was rejected");
    public static NearbyException Timeout() => new(NearbyError.Timeout, "Timed out");
    public static NearbyException Cancelled() => new(NearbyError.Cancelled, "Cancelled");
    public static NearbyException BluetoothTransfer() => new(NearbyError.BluetoothTransferUnsupported, "Bluetooth cannot carry files");
    public static NearbyException NoLocalNetwork() => new(NearbyError.NoLocalNetwork, "A shared local network is required to send files");
    public static NearbyException Busy() => new(NearbyError.Busy, "A transfer is already in progress");
    public static NearbyException HashMismatch() => new(NearbyError.HashMismatch, "File hash did not match");
    public static NearbyException SizeMismatch() => new(NearbyError.SizeMismatch, "File size did not match");
    public static NearbyException InvalidFilename() => new(NearbyError.InvalidFilename, "Filename is not allowed");
    public static NearbyException Unsupported(string message) => new(NearbyError.Unsupported, message);
    public static NearbyException FileSystem(string message) => new(NearbyError.FileSystem, message);
    public static NearbyException Closed() => new(NearbyError.Closed, "Connection closed");
    public static NearbyException KeyStorage(string message) => new(NearbyError.KeyStorage, message);
    public static NearbyException Tls(string message) => new(NearbyError.Tls, message);
    public static NearbyException InvalidState(string message) => new(NearbyError.InvalidState, message);
}
