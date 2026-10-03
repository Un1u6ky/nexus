using System.Buffers.Binary;

namespace NearbyDrop.Protocol;

public sealed class Frame
{
    public Frame(MessageType type, byte flags, byte[] payload)
    {
        Type = type;
        Flags = flags;
        Payload = payload;
    }

    public MessageType Type { get; }
    public byte Flags { get; }
    public byte[] Payload { get; }
}

public static class FrameCodec
{
    public static byte[] Encode(MessageType type, byte flags, ReadOnlySpan<byte> payload)
    {
        var limit = type == MessageType.FileChunk ? ProtocolConstants.MaxPayload : ProtocolConstants.MaxControlPayload;
        if (payload.Length > limit)
        {
            throw ProtocolException.PayloadTooLarge(payload.Length);
        }

        var frame = new byte[ProtocolConstants.HeaderLength + payload.Length];
        ProtocolConstants.Magic.CopyTo(frame);
        frame[4] = ProtocolConstants.Version;
        BinaryPrimitives.WriteUInt16BigEndian(frame.AsSpan(5), (ushort)type);
        frame[7] = flags;
        BinaryPrimitives.WriteUInt32BigEndian(frame.AsSpan(8), (uint)payload.Length);
        payload.CopyTo(frame.AsSpan(ProtocolConstants.HeaderLength));
        return frame;
    }

    public static byte[] Encode(ProtocolMessage message) => Encode(message.Type, 0, Payload(message));

    public static ProtocolMessage Decode(Frame frame) => Message(frame.Type, frame.Payload);

    public static byte[] Payload(ProtocolMessage message) => message switch
    {
        ProtocolMessage.Hello hello => ProtocolJson.Encode(hello.Body),
        ProtocolMessage.PairRequest request => ProtocolJson.Encode(request.Body),
        ProtocolMessage.PairResponse response => ProtocolJson.Encode(response.Body),
        ProtocolMessage.DeviceInfo info => ProtocolJson.Encode(info.Body),
        ProtocolMessage.TransferRequest request => ProtocolJson.Encode(request.Body),
        ProtocolMessage.TransferAccept accept => ProtocolJson.Encode(accept.Body),
        ProtocolMessage.TransferReject reject => ProtocolJson.Encode(reject.Body),
        ProtocolMessage.FileMetadata metadata => ProtocolJson.Encode(metadata.Body),
        ProtocolMessage.FileChunkMessage chunk => EncodeChunk(chunk.Body),
        ProtocolMessage.TransferComplete complete => ProtocolJson.Encode(complete.Body),
        ProtocolMessage.Error error => ProtocolJson.Encode(error.Body),
        ProtocolMessage.Cancel cancel => ProtocolJson.Encode(cancel.Body),
        _ => throw ProtocolException.UnexpectedType(),
    };

    public static ProtocolMessage Message(MessageType type, ReadOnlySpan<byte> payload) => type switch
    {
        MessageType.Hello => new ProtocolMessage.Hello(ProtocolJson.Decode<HelloMessage>(payload)),
        MessageType.PairRequest => new ProtocolMessage.PairRequest(ProtocolJson.Decode<PairRequestMessage>(payload)),
        MessageType.PairResponse => new ProtocolMessage.PairResponse(ProtocolJson.Decode<PairResponseMessage>(payload)),
        MessageType.DeviceInfo => new ProtocolMessage.DeviceInfo(ProtocolJson.Decode<DeviceInfoMessage>(payload)),
        MessageType.TransferRequest => new ProtocolMessage.TransferRequest(ProtocolJson.Decode<TransferRequestMessage>(payload)),
        MessageType.TransferAccept => new ProtocolMessage.TransferAccept(ProtocolJson.Decode<TransferDecisionMessage>(payload)),
        MessageType.TransferReject => new ProtocolMessage.TransferReject(ProtocolJson.Decode<TransferDecisionMessage>(payload)),
        MessageType.FileMetadata => new ProtocolMessage.FileMetadata(ProtocolJson.Decode<FileMetadataMessage>(payload)),
        MessageType.FileChunk => new ProtocolMessage.FileChunkMessage(DecodeChunk(payload)),
        MessageType.TransferComplete => new ProtocolMessage.TransferComplete(ProtocolJson.Decode<TransferCompleteMessage>(payload)),
        MessageType.Error => new ProtocolMessage.Error(ProtocolJson.Decode<ErrorMessage>(payload)),
        MessageType.Cancel => new ProtocolMessage.Cancel(ProtocolJson.Decode<CancelMessage>(payload)),
        _ => throw ProtocolException.UnexpectedType(),
    };

    public static byte[] EncodeChunk(FileChunk chunk)
    {
        if (chunk.Data.Length > ProtocolConstants.MaxChunkData)
        {
            throw ProtocolException.PayloadTooLarge(chunk.Data.Length);
        }

        var payload = new byte[ProtocolConstants.ChunkHeaderLength + chunk.Data.Length];
        WireUuid.GetBytes(chunk.TransferId).CopyTo(payload.AsSpan());
        BinaryPrimitives.WriteUInt32BigEndian(payload.AsSpan(16), chunk.FileIndex);
        BinaryPrimitives.WriteUInt64BigEndian(payload.AsSpan(20), chunk.Offset);
        BinaryPrimitives.WriteUInt32BigEndian(payload.AsSpan(28), (uint)chunk.Data.Length);
        chunk.Data.CopyTo(payload.AsSpan(32));
        return payload;
    }

    public static FileChunk DecodeChunk(ReadOnlySpan<byte> payload)
    {
        var reader = new WireReader(payload);
        var id = WireUuid.FromBytes(reader.Take(16));
        var fileIndex = reader.UInt32();
        var offset = reader.UInt64();
        var length = reader.UInt32();
        if (length > ProtocolConstants.MaxChunkData)
        {
            throw ProtocolException.PayloadTooLarge((int)length);
        }

        var data = reader.Take((int)length).ToArray();
        if (reader.Remaining != 0)
        {
            throw ProtocolException.Malformed("chunk trailer");
        }

        return new FileChunk(id, fileIndex, offset, data);
    }
}

public sealed class FrameReader
{
    private byte[] buffer = new byte[256];
    private int count;

    public IReadOnlyList<Frame> Append(ReadOnlySpan<byte> data)
    {
        if (data.IsEmpty)
        {
            return Array.Empty<Frame>();
        }

        Ensure(count + data.Length);
        data.CopyTo(buffer.AsSpan(count));
        count += data.Length;
        var frames = new List<Frame>();
        while (count >= ProtocolConstants.HeaderLength)
        {
            if (!buffer.AsSpan(0, 4).SequenceEqual(ProtocolConstants.Magic))
            {
                throw ProtocolException.BadMagic();
            }

            var version = buffer[4];
            if (version != ProtocolConstants.Version)
            {
                throw ProtocolException.UnsupportedVersion(version);
            }

            var typeValue = BinaryPrimitives.ReadUInt16BigEndian(buffer.AsSpan(5, 2));
            if (!Enum.IsDefined(typeof(MessageType), typeValue))
            {
                throw ProtocolException.UnexpectedType();
            }

            var type = (MessageType)typeValue;
            var flags = buffer[7];
            var length = checked((int)BinaryPrimitives.ReadUInt32BigEndian(buffer.AsSpan(8, 4)));
            var limit = type == MessageType.FileChunk ? ProtocolConstants.MaxPayload : ProtocolConstants.MaxControlPayload;
            if (length > limit)
            {
                throw ProtocolException.PayloadTooLarge(length);
            }

            var total = ProtocolConstants.HeaderLength + length;
            if (count < total)
            {
                break;
            }

            var payload = buffer.AsSpan(ProtocolConstants.HeaderLength, length).ToArray();
            Buffer.BlockCopy(buffer, total, buffer, 0, count - total);
            count -= total;
            frames.Add(new Frame(type, flags, payload));
        }

        return frames;
    }

    private void Ensure(int size)
    {
        if (buffer.Length >= size)
        {
            return;
        }

        var next = buffer.Length;
        while (next < size)
        {
            next *= 2;
        }

        Array.Resize(ref buffer, next);
    }
}
