using Xunit;
using NearbyDrop.LocalNetworkDiscovery;
using NearbyDrop.Identity;
using NearbyDrop.FileTransfer;
using NearbyDrop.Logging;
using NearbyDrop.Pairing;
using NearbyDrop.Protocol;
using NearbyDrop.Session;
using NearbyDrop.BluetoothDiscovery;

namespace NearbyDrop.Tests;

public class FrameCodecTests
{
    [Fact]
    public void RoundTripAndSplitReads()
    {
        var message = new ProtocolMessage.Error(new ErrorMessage { Code = "protocol", Message = "nope" });
        var encoded = FrameCodec.Encode(message);
        var reader = new FrameReader();
        IReadOnlyList<Frame> frames = Array.Empty<Frame>();
        foreach (var one in encoded)
        {
            frames = reader.Append(new[] { one });
        }

        Assert.Single(frames);
        Assert.Equal(message, FrameCodec.Decode(frames[0]));
    }

    [Fact]
    public void TwoFramesInOneBuffer()
    {
        var first = FrameCodec.Encode(new ProtocolMessage.Cancel(new CancelMessage { TransferId = WireUuid.Format(Guid.NewGuid()), Reason = "user" }));
        var second = FrameCodec.Encode(new ProtocolMessage.Error(new ErrorMessage { Code = "timeout", Message = "timed out" }));
        var combined = first.Concat(second).ToArray();
        var frames = new FrameReader().Append(combined);
        Assert.Equal(2, frames.Count);
        Assert.Equal(MessageType.Cancel, frames[0].Type);
        Assert.Equal(MessageType.Error, frames[1].Type);
    }

    [Fact]
    public void BadMagic()
    {
        var junk = "NOPE"u8.ToArray().Concat(new byte[8]).ToArray();
        var error = Assert.Throws<ProtocolException>(() => new FrameReader().Append(junk));
        Assert.Equal(ProtocolErrorKind.BadMagic, error.Kind);
    }

    [Fact]
    public void UnsupportedVersion()
    {
        var frame = new byte[12];
        "NX01"u8.CopyTo(frame);
        frame[4] = 9;
        var error = Assert.Throws<ProtocolException>(() => new FrameReader().Append(frame));
        Assert.Equal(ProtocolErrorKind.UnsupportedVersion, error.Kind);
        Assert.Equal((byte)9, error.Version);
    }

    [Fact]
    public void OversizedControlPayloadIsRejectedBeforeTheBody()
    {
        var frame = new byte[12];
        "NX01"u8.CopyTo(frame);
        frame[4] = 1;
        System.Buffers.Binary.BinaryPrimitives.WriteUInt16BigEndian(frame.AsSpan(5), (ushort)MessageType.Error);
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(frame.AsSpan(8), (uint)(ProtocolConstants.MaxControlPayload + 1));
        var error = Assert.Throws<ProtocolException>(() => new FrameReader().Append(frame));
        Assert.Equal(ProtocolErrorKind.PayloadTooLarge, error.Kind);
        Assert.Equal(ProtocolConstants.MaxControlPayload + 1, error.Size);
    }

    [Fact]
    public void UnknownType()
    {
        var frame = new byte[12];
        "NX01"u8.CopyTo(frame);
        frame[4] = 1;
        System.Buffers.Binary.BinaryPrimitives.WriteUInt16BigEndian(frame.AsSpan(5), 99);
        var error = Assert.Throws<ProtocolException>(() => new FrameReader().Append(frame));
        Assert.Equal(ProtocolErrorKind.UnexpectedType, error.Kind);
    }

    [Fact]
    public void FileChunkRoundTrip()
    {
        var chunk = new FileChunk(Guid.NewGuid(), 2, 65_536, Enumerable.Repeat((byte)7, 32).ToArray());
        var encoded = FrameCodec.Encode(new ProtocolMessage.FileChunkMessage(chunk));
        var frames = new FrameReader().Append(encoded);
        var decoded = FrameCodec.Decode(frames[0]);
        Assert.Equal(new ProtocolMessage.FileChunkMessage(chunk), decoded);
    }

    [Fact]
    public void ChunkTrailerIsMalformed()
    {
        var chunk = new FileChunk(Guid.NewGuid(), 0, 0, new byte[] { 1 });
        var payload = FrameCodec.EncodeChunk(chunk).Concat(new byte[] { 9 }).ToArray();
        Assert.Throws<ProtocolException>(() => FrameCodec.DecodeChunk(payload));
    }

    [Fact]
    public void MalformedJson()
    {
        var frame = FrameCodec.Encode(MessageType.Hello, 0, "{not-json"u8);
        var decoded = new FrameReader().Append(frame)[0];
        Assert.Throws<ProtocolException>(() => FrameCodec.Decode(decoded));
    }

    [Fact]
    public void IncompleteFrameWaits()
    {
        var encoded = FrameCodec.Encode(new ProtocolMessage.Error(new ErrorMessage { Code = "protocol", Message = "x" }));
        var reader = new FrameReader();
        Assert.Empty(reader.Append(encoded.AsSpan(0, 5)));
        Assert.Single(reader.Append(encoded.AsSpan(5)));
    }

    [Fact]
    public void UuidWireRoundTrip()
    {
        var id = Guid.NewGuid();
        Assert.Equal(id, WireUuid.FromBytes(WireUuid.GetBytes(id)));
        Assert.NotEqual(id.ToByteArray(), WireUuid.GetBytes(id));
    }
}

public class IdentityAndPairingTests
{
    [Fact]
    public void HelloSignatureVerifiesAndRejectsAChangedName()
    {
        using var identity = DeviceIdentity.GenerateEphemeral("Windows PC");
        var hello = identity.MakeHello();
        var peer = HelloVerifier.Verify(hello, identity.CertificateDer);
        Assert.Equal(identity.DeviceId, peer.DeviceId);
        Assert.Equal("windows", peer.Platform.ToWire());
        hello = new HelloMessage
        {
            DeviceId = hello.DeviceId,
            DeviceName = "Other",
            Platform = hello.Platform,
            ProtocolVersion = hello.ProtocolVersion,
            PublicKey = hello.PublicKey,
            Capabilities = hello.Capabilities,
            Nonce = hello.Nonce,
            CertificateFingerprint = hello.CertificateFingerprint,
            Signature = hello.Signature,
        };
        Assert.Throws<NearbyException>(() => HelloVerifier.Verify(hello, identity.CertificateDer));
    }

    [Fact]
    public void PairingTrustsTheKeyNotTheName()
    {
        var home = Path.Combine(Path.GetTempPath(), "nearbydrop-tests", Guid.NewGuid().ToString("N"));
        var store = new PairingStore(Path.Combine(home, "trust.json"));
        using var identity = DeviceIdentity.GenerateEphemeral("MacBook Pro");
        var fingerprint = identity.PublicKeyFingerprint;
        Assert.Equal(TrustState.Unknown, store.Evaluate(identity.DeviceId, fingerprint));
        store.Trust(new TrustedDeviceRecord
        {
            DeviceId = identity.DeviceId,
            DeviceName = "MacBook Pro",
            Platform = DevicePlatform.Macos,
            PublicKeyFingerprint = fingerprint,
            CertificateFingerprint = identity.CertificateFingerprint,
            State = TrustState.Trusted,
        });
        Assert.Equal(TrustState.Trusted, store.Evaluate(identity.DeviceId, fingerprint));
        using var rotated = DeviceIdentity.GenerateEphemeral("MacBook Pro", identity.DeviceId);
        Assert.Equal(TrustState.Unknown, store.Evaluate(identity.DeviceId, rotated.PublicKeyFingerprint));
        store.Block(identity.DeviceId, "MacBook Pro", DevicePlatform.Macos, fingerprint, identity.CertificateFingerprint);
        var reloaded = new PairingStore(Path.Combine(home, "trust.json"));
        Assert.Equal(TrustState.Blocked, reloaded.Evaluate(identity.DeviceId, fingerprint));
        reloaded.Remove(identity.DeviceId);
        Assert.Equal(TrustState.Unknown, new PairingStore(Path.Combine(home, "trust.json")).Evaluate(identity.DeviceId, fingerprint));
    }

    [Fact]
    public void PrivateKeyStaysOutOfLogsAndReloadsFromCredentialManager()
    {
        var home = Path.Combine(Path.GetTempPath(), "nearbydrop-tests", Guid.NewGuid().ToString("N"));
        var tag = "test-" + Guid.NewGuid().ToString("N");
        AppLog.Shared.Clear();
        try
        {
            Guid id;
            byte[] publicKey;
            using (var store = new IdentityStore(new Support.AppPaths(home), tag))
            {
                var lines = string.Join('\n', AppLog.Shared.Snapshot());
                Assert.Contains("Created device identity", lines, StringComparison.Ordinal);
                Assert.False(store.Identity.ContainsPrivateKeyMaterial(System.Text.Encoding.UTF8.GetBytes(lines)));
                id = store.Identity.DeviceId;
                publicKey = store.Identity.PublicKeyX963.ToArray();
            }

            using (var again = new IdentityStore(new Support.AppPaths(home), tag))
            {
                Assert.Equal(id, again.Identity.DeviceId);
                Assert.Equal(publicKey, again.Identity.PublicKeyX963);
            }
        }
        finally
        {
            IdentityStore.Delete(tag);
        }
    }
}

public class FileTransferTests
{
    [Theory]
    [InlineData("../../file.exe")]
    [InlineData("..\\file.exe")]
    [InlineData("..")]
    [InlineData(".")]
    [InlineData("CON")]
    [InlineData("con.txt")]
    [InlineData("COM1.txt")]
    [InlineData("NUL")]
    [InlineData("file:name")]
    [InlineData("bad\u0000name")]
    public void RejectsUnsafeNames(string name) => Assert.Null(FilenameSanitizer.Sanitize(name));

    [Fact]
    public void DestinationStaysInsideTheChosenDirectory()
    {
        var root = Path.Combine(Path.GetTempPath(), "nearbydrop-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        var path = FilenameSanitizer.Destination(root, "photo.jpg");
        Assert.StartsWith(root, path, StringComparison.OrdinalIgnoreCase);
        Assert.Equal("photo.jpg", Path.GetFileName(path));
    }

    [Fact]
    public void Sha256MatchesAKnownVector()
    {
        var hash = FileHasher.Sha256("abc"u8);
        Assert.Equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", Hex.Encode(hash));
    }

    [Fact]
    public void StateMachineRejectsABadTransition()
    {
        var machine = new TransferStateMachine();
        Assert.Throws<NearbyException>(() => machine.Apply(TransferEvent.Accept));
        machine.Apply(TransferEvent.Request);
        machine.Apply(TransferEvent.MetadataReady);
        machine.Apply(TransferEvent.Accept);
        machine.Apply(TransferEvent.StartBytes);
        machine.Apply(TransferEvent.Cancel);
        Assert.Equal(TransferPhase.Cancelled, machine.Phase);
    }

    [Fact]
    public async Task InterruptedReceiveDeletesThePartialFile()
    {
        var directory = Path.Combine(Path.GetTempPath(), "nearbydrop-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        using var sender = DeviceIdentity.GenerateEphemeral("Mac");
        var link = new ScriptedLink();
        var transferId = Guid.NewGuid();
        var payload = "hello nearby"u8.ToArray();
        var hash = Hex.Encode(FileHasher.Sha256(payload));
        link.Enqueue(new ProtocolMessage.TransferRequest(new TransferRequestMessage
        {
            TransferId = WireUuid.Format(transferId),
            FileCount = 1,
            TotalBytes = payload.Length,
        }));
        link.Enqueue(new ProtocolMessage.FileMetadata(new FileMetadataMessage
        {
            TransferId = WireUuid.Format(transferId),
            FileIndex = 0,
            Filename = "note.txt",
            Size = payload.Length,
            MimeType = "text/plain",
            Sha256 = hash,
            Kind = "file",
        }));
        link.Enqueue(new ProtocolMessage.FileChunkMessage(new FileChunk(transferId, 0, 0, payload.AsSpan(0, 4).ToArray())));
        link.Enqueue(new ProtocolMessage.Cancel(new CancelMessage { TransferId = WireUuid.Format(transferId), Reason = "user" }));
        var peer = new VerifiedPeer
        {
            DeviceId = sender.DeviceId,
            DeviceName = "Mac",
            Platform = DevicePlatform.Macos,
            PublicKeyX963 = sender.PublicKeyX963,
            PublicKeyFingerprint = sender.PublicKeyFingerprint,
            CertificateFingerprint = sender.CertificateFingerprint,
            Capabilities = new[] { Capability.FileTransfer },
        };
        await Assert.ThrowsAsync<NearbyException>(() => FileTransferSession.ReceiveAsync(
            link,
            peer,
            new CancelFlag(),
            _ => { },
            _ => Task.FromResult(new IncomingDecision { Accepted = true, Directory = directory })));
        Assert.Empty(Directory.GetFiles(directory));
    }

    [Fact]
    public void BlePresenceRoundTrip()
    {
        var id = Guid.NewGuid();
        var encoded = BleAdvertisement.EncodePresence(id, CapabilityBits.FileTransfer);
        var decoded = BleAdvertisement.DecodePresence(encoded);
        Assert.NotNull(decoded);
        Assert.Equal(id, decoded.Value.DeviceId);
        Assert.Equal(CapabilityBits.FileTransfer, decoded.Value.CapabilityBits);
    }
}

public class LoopbackTransferTests
{
    [Fact]
    public async Task TwoWindowsNodesTransferAFile()
    {
        var root = Path.Combine(Path.GetTempPath(), "nearbydrop-tests", Guid.NewGuid().ToString("N"));
        var downloads = Path.Combine(root, "downloads");
        Directory.CreateDirectory(downloads);
        var source = Path.Combine(root, "example.txt");
        await File.WriteAllTextAsync(source, "nearby drop loopback");
        var tagA = "loop-a-" + Guid.NewGuid().ToString("N");
        var tagB = "loop-b-" + Guid.NewGuid().ToString("N");
        await using var sender = NearbyNode.Create(Path.Combine(root, "a"), tagA);
        await using var receiver = NearbyNode.Create(Path.Combine(root, "b"), tagB);
        try
        {
            receiver.PairingHandler = _ => Task.FromResult(true);
            receiver.IncomingHandler = _ => Task.FromResult(new IncomingDecision { Accepted = true, Directory = downloads });
            await receiver.StartAsync(discover: false, loopbackOnly: true);
            await sender.StartAsync(discover: false, loopbackOnly: true);
            try
            {
                await sender.SendAsync(new[] { source }, "127.0.0.1", receiver.ListeningPort, loopbackOnly: true);
            }
            catch (Exception exception)
            {
                throw new InvalidOperationException(string.Join(Environment.NewLine, AppLog.Shared.Snapshot()) + Environment.NewLine + exception.Message, exception);
            }

            var saved = Path.Combine(downloads, "example.txt");
            Assert.True(File.Exists(saved));
            Assert.Equal(FileHasher.Sha256(source), FileHasher.Sha256(saved));
        }
        finally
        {
            IdentityStore.Delete(tagA);
            IdentityStore.Delete(tagB);
        }
    }
}

public class ServiceRecordAssemblerTests
{
    [Fact]
    public void AssemblesAddressFromTheBrowseRecords()
    {
        var assembler = new ServiceRecordAssembler();
        var instance = "Mac._nearbydrop._tcp.local";
        var host = "host.local";
        Assert.Empty(assembler.Observe(new ServiceRecord(12, false, "_nearbydrop._tcp.local", instance, null, 0, null, null)));
        Assert.Empty(assembler.Observe(new ServiceRecord(33, false, instance, null, host, 54721, null, null)));
        var text = new[] { "id=6bab5322-0fdf-4b60-a0c9-fb6d699a23f8", "os=macos", "ver=1", "port=54721" };
        var partial = assembler.Observe(new ServiceRecord(16, false, instance, null, null, 0, null, text));
        Assert.Equal(host, Assert.Single(partial).Host);
        var ready = assembler.Observe(new ServiceRecord(1, false, host, null, null, 0, "192.168.2.52", null));
        var service = Assert.Single(ready);
        Assert.Equal("192.168.2.52", service.Address);
        Assert.Equal(54721, service.Port);
        Assert.Equal("macos", service.Text["os"]);
    }
}

internal sealed class ScriptedLink : ITransferLink
{
    private readonly Queue<ProtocolMessage> incoming = new();
    private readonly List<ProtocolMessage> sent = new();

    public void Enqueue(ProtocolMessage message) => incoming.Enqueue(message);

    public IReadOnlyList<ProtocolMessage> Sent => sent;

    public Task SendAsync(ProtocolMessage message, CancellationToken cancellationToken = default)
    {
        sent.Add(message);
        return Task.CompletedTask;
    }

    public Task<ProtocolMessage> ReceiveAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
    {
        if (incoming.Count == 0)
        {
            throw NearbyException.Closed();
        }

        return Task.FromResult(incoming.Dequeue());
    }

    public void Close()
    {
    }
}
