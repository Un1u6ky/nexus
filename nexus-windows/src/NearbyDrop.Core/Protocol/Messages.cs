using System.Text.Json;
using System.Text.Json.Serialization;

namespace NearbyDrop.Protocol;

public static class ProtocolJson
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        PropertyNameCaseInsensitive = false,
    };

    public static byte[] Encode<T>(T value)
    {
        var data = JsonSerializer.SerializeToUtf8Bytes(value, Options);
        if (data.Length > ProtocolConstants.MaxControlPayload)
        {
            throw ProtocolException.PayloadTooLarge(data.Length);
        }

        return data;
    }

    public static T Decode<T>(ReadOnlySpan<byte> data)
    {
        if (data.Length > ProtocolConstants.MaxControlPayload)
        {
            throw ProtocolException.PayloadTooLarge(data.Length);
        }

        try
        {
            var value = JsonSerializer.Deserialize<T>(data, Options);
            if (value is null)
            {
                throw ProtocolException.Malformed("json");
            }

            return value;
        }
        catch (ProtocolException)
        {
            throw;
        }
        catch (JsonException)
        {
            throw ProtocolException.Malformed("json");
        }
    }
}

public sealed class HelloMessage
{
    public required string DeviceId { get; init; }
    public required string DeviceName { get; init; }
    public required string Platform { get; init; }
    public required int ProtocolVersion { get; init; }
    public required string PublicKey { get; init; }
    public required string[] Capabilities { get; init; }
    public required string Nonce { get; init; }
    public required string CertificateFingerprint { get; init; }
    public required string Signature { get; init; }
}

public sealed class PairRequestMessage
{
    public required string DeviceId { get; init; }
    public required string Nonce { get; init; }
    public required string Signature { get; init; }
}

public sealed class PairResponseMessage
{
    public required string DeviceId { get; init; }
    public required bool Accepted { get; init; }
    public required string Nonce { get; init; }
    public required string Signature { get; init; }
}

public sealed class DeviceInfoMessage
{
    public required string DeviceId { get; init; }
    public required string DeviceName { get; init; }
    public required string Platform { get; init; }
    public required int ProtocolVersion { get; init; }
    public required string PublicKey { get; init; }
    public required string[] Capabilities { get; init; }
}

public sealed class TransferRequestMessage
{
    public required string TransferId { get; init; }
    public required int FileCount { get; init; }
    public required long TotalBytes { get; init; }
}

public sealed class TransferDecisionMessage
{
    public required string TransferId { get; init; }
}

public sealed class FileMetadataMessage
{
    public required string TransferId { get; init; }
    public required int FileIndex { get; init; }
    public required string Filename { get; init; }
    public required long Size { get; init; }
    public required string MimeType { get; init; }
    public required string Sha256 { get; init; }
    public required string Kind { get; init; }
}

public sealed class TransferCompleteMessage
{
    public required string TransferId { get; init; }
}

public sealed class ErrorMessage
{
    public required string Code { get; init; }
    public required string Message { get; init; }
    public string? TransferId { get; init; }
}

public sealed class CancelMessage
{
    public required string TransferId { get; init; }
    public required string Reason { get; init; }
}

public sealed class FileChunk : IEquatable<FileChunk>
{
    public FileChunk(Guid transferId, uint fileIndex, ulong offset, byte[] data)
    {
        TransferId = transferId;
        FileIndex = fileIndex;
        Offset = offset;
        Data = data;
    }

    public Guid TransferId { get; }
    public uint FileIndex { get; }
    public ulong Offset { get; }
    public byte[] Data { get; }

    public bool Equals(FileChunk? other) =>
        other is not null
        && TransferId == other.TransferId
        && FileIndex == other.FileIndex
        && Offset == other.Offset
        && Data.AsSpan().SequenceEqual(other.Data);

    public override bool Equals(object? obj) => obj is FileChunk other && Equals(other);

    public override int GetHashCode() => HashCode.Combine(TransferId, FileIndex, Offset, Data.Length);
}

public abstract class ProtocolMessage : IEquatable<ProtocolMessage>
{
    public abstract MessageType Type { get; }
    public abstract bool Equals(ProtocolMessage? other);
    public override bool Equals(object? obj) => obj is ProtocolMessage other && Equals(other);
    public override int GetHashCode() => (int)Type;

    public sealed class Hello : ProtocolMessage
    {
        public Hello(HelloMessage body) => Body = body;
        public HelloMessage Body { get; }
        public override MessageType Type => MessageType.Hello;
        public override bool Equals(ProtocolMessage? other) => other is Hello hello && SameHello(Body, hello.Body);
    }

    public sealed class PairRequest : ProtocolMessage
    {
        public PairRequest(PairRequestMessage body) => Body = body;
        public PairRequestMessage Body { get; }
        public override MessageType Type => MessageType.PairRequest;
        public override bool Equals(ProtocolMessage? other) =>
            other is PairRequest value
            && value.Body.DeviceId == Body.DeviceId
            && value.Body.Nonce == Body.Nonce
            && value.Body.Signature == Body.Signature;
    }

    public sealed class PairResponse : ProtocolMessage
    {
        public PairResponse(PairResponseMessage body) => Body = body;
        public PairResponseMessage Body { get; }
        public override MessageType Type => MessageType.PairResponse;
        public override bool Equals(ProtocolMessage? other) =>
            other is PairResponse value
            && value.Body.DeviceId == Body.DeviceId
            && value.Body.Accepted == Body.Accepted
            && value.Body.Nonce == Body.Nonce
            && value.Body.Signature == Body.Signature;
    }

    public sealed class DeviceInfo : ProtocolMessage
    {
        public DeviceInfo(DeviceInfoMessage body) => Body = body;
        public DeviceInfoMessage Body { get; }
        public override MessageType Type => MessageType.DeviceInfo;
        public override bool Equals(ProtocolMessage? other) => other is DeviceInfo value && value.Body.DeviceId == Body.DeviceId;
    }

    public sealed class TransferRequest : ProtocolMessage
    {
        public TransferRequest(TransferRequestMessage body) => Body = body;
        public TransferRequestMessage Body { get; }
        public override MessageType Type => MessageType.TransferRequest;
        public override bool Equals(ProtocolMessage? other) =>
            other is TransferRequest value
            && value.Body.TransferId == Body.TransferId
            && value.Body.FileCount == Body.FileCount
            && value.Body.TotalBytes == Body.TotalBytes;
    }

    public sealed class TransferAccept : ProtocolMessage
    {
        public TransferAccept(TransferDecisionMessage body) => Body = body;
        public TransferDecisionMessage Body { get; }
        public override MessageType Type => MessageType.TransferAccept;
        public override bool Equals(ProtocolMessage? other) => other is TransferAccept value && value.Body.TransferId == Body.TransferId;
    }

    public sealed class TransferReject : ProtocolMessage
    {
        public TransferReject(TransferDecisionMessage body) => Body = body;
        public TransferDecisionMessage Body { get; }
        public override MessageType Type => MessageType.TransferReject;
        public override bool Equals(ProtocolMessage? other) => other is TransferReject value && value.Body.TransferId == Body.TransferId;
    }

    public sealed class FileMetadata : ProtocolMessage
    {
        public FileMetadata(FileMetadataMessage body) => Body = body;
        public FileMetadataMessage Body { get; }
        public override MessageType Type => MessageType.FileMetadata;
        public override bool Equals(ProtocolMessage? other) =>
            other is FileMetadata value
            && value.Body.TransferId == Body.TransferId
            && value.Body.FileIndex == Body.FileIndex
            && value.Body.Filename == Body.Filename
            && value.Body.Size == Body.Size
            && value.Body.Sha256 == Body.Sha256
            && value.Body.Kind == Body.Kind;
    }

    public sealed class FileChunkMessage : ProtocolMessage
    {
        public FileChunkMessage(FileChunk body) => Body = body;
        public FileChunk Body { get; }
        public override MessageType Type => MessageType.FileChunk;
        public override bool Equals(ProtocolMessage? other) => other is FileChunkMessage value && value.Body.Equals(Body);
        public override int GetHashCode() => Body.GetHashCode();
    }

    public sealed class TransferComplete : ProtocolMessage
    {
        public TransferComplete(TransferCompleteMessage body) => Body = body;
        public TransferCompleteMessage Body { get; }
        public override MessageType Type => MessageType.TransferComplete;
        public override bool Equals(ProtocolMessage? other) => other is TransferComplete value && value.Body.TransferId == Body.TransferId;
    }

    public sealed class Error : ProtocolMessage
    {
        public Error(ErrorMessage body) => Body = body;
        public ErrorMessage Body { get; }
        public override MessageType Type => MessageType.Error;
        public override bool Equals(ProtocolMessage? other) =>
            other is Error value && value.Body.Code == Body.Code && value.Body.Message == Body.Message && value.Body.TransferId == Body.TransferId;
    }

    public sealed class Cancel : ProtocolMessage
    {
        public Cancel(CancelMessage body) => Body = body;
        public CancelMessage Body { get; }
        public override MessageType Type => MessageType.Cancel;
        public override bool Equals(ProtocolMessage? other) =>
            other is Cancel value && value.Body.TransferId == Body.TransferId && value.Body.Reason == Body.Reason;
    }

    private static bool SameHello(HelloMessage left, HelloMessage right) =>
        left.DeviceId == right.DeviceId
        && left.DeviceName == right.DeviceName
        && left.Platform == right.Platform
        && left.ProtocolVersion == right.ProtocolVersion
        && left.PublicKey == right.PublicKey
        && left.Nonce == right.Nonce
        && left.CertificateFingerprint == right.CertificateFingerprint
        && left.Signature == right.Signature
        && left.Capabilities.AsSpan().SequenceEqual(right.Capabilities);
}
