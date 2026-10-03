using System.Security.Cryptography;
using NearbyDrop.Identity;
using NearbyDrop.FileTransfer;
using NearbyDrop.Logging;
using NearbyDrop.Pairing;
using NearbyDrop.Protocol;

namespace NearbyDrop.Session;

public static class HelloVerifier
{
    public static VerifiedPeer Verify(HelloMessage hello, byte[] tlsCertificateDer)
    {
        if (hello.ProtocolVersion != ProtocolConstants.Version)
        {
            throw NearbyException.Protocol("Unsupported protocol version");
        }

        if (string.IsNullOrEmpty(hello.DeviceName) || System.Text.Encoding.UTF8.GetByteCount(hello.DeviceName) > ProtocolConstants.MaxDeviceNameBytes)
        {
            throw NearbyException.Protocol("Device name is invalid");
        }

        if (!WireUuid.TryParse(hello.DeviceId, out var deviceId)
            || !DevicePlatforms.TryFromWire(hello.Platform, out var platform))
        {
            throw NearbyException.Identity();
        }

        byte[] publicKey;
        byte[] nonce;
        byte[] signature;
        byte[] claimedFingerprint;
        try
        {
            publicKey = Convert.FromBase64String(hello.PublicKey);
            nonce = Convert.FromBase64String(hello.Nonce);
            signature = Convert.FromBase64String(hello.Signature);
            claimedFingerprint = Hex.Decode(hello.CertificateFingerprint) ?? Array.Empty<byte>();
        }
        catch (FormatException)
        {
            throw NearbyException.Identity();
        }

        if (publicKey.Length != 65 || publicKey[0] != 0x04 || nonce.Length != 16 || signature.Length != 64 || claimedFingerprint.Length != 32)
        {
            throw NearbyException.Identity();
        }

        var actualFingerprint = Signatures.Fingerprint(tlsCertificateDer);
        if (!Bytes.FixedTimeEquals(claimedFingerprint, actualFingerprint))
        {
            throw NearbyException.Identity();
        }

        var capabilities = hello.Capabilities.Select(item => new Capability(item)).ToArray();
        var payload = Canonical.HelloBytes(
            deviceId,
            hello.DeviceName,
            platform,
            ProtocolConstants.Version,
            CapabilityBits.Pack(capabilities),
            publicKey,
            nonce,
            claimedFingerprint);
        if (!Signatures.Verify(publicKey, payload, signature))
        {
            throw NearbyException.Identity();
        }

        return new VerifiedPeer
        {
            DeviceId = deviceId,
            DeviceName = hello.DeviceName,
            Platform = platform,
            PublicKeyX963 = publicKey,
            PublicKeyFingerprint = Signatures.Fingerprint(publicKey),
            CertificateFingerprint = actualFingerprint,
            Capabilities = capabilities,
        };
    }

    public static byte[] VerifyPairRequest(PairRequestMessage request, VerifiedPeer peer)
    {
        if (!WireUuid.TryParse(request.DeviceId, out var id) || id != peer.DeviceId)
        {
            throw NearbyException.Identity();
        }

        byte[] nonce;
        byte[] signature;
        try
        {
            nonce = Convert.FromBase64String(request.Nonce);
            signature = Convert.FromBase64String(request.Signature);
        }
        catch (FormatException)
        {
            throw NearbyException.Identity();
        }

        if (nonce.Length != 16 || signature.Length != 64)
        {
            throw NearbyException.Identity();
        }

        var payload = Canonical.PairRequestBytes(peer.DeviceId, nonce);
        if (!Signatures.Verify(peer.PublicKeyX963, payload, signature))
        {
            throw NearbyException.Identity();
        }

        return nonce;
    }

    public static void VerifyPairResponse(PairResponseMessage response, VerifiedPeer peer, byte[] nonce)
    {
        if (!WireUuid.TryParse(response.DeviceId, out var id) || id != peer.DeviceId)
        {
            throw NearbyException.Identity();
        }

        byte[] echoed;
        byte[] signature;
        try
        {
            echoed = Convert.FromBase64String(response.Nonce);
            signature = Convert.FromBase64String(response.Signature);
        }
        catch (FormatException)
        {
            throw NearbyException.Identity();
        }

        if (!Bytes.FixedTimeEquals(echoed, nonce) || signature.Length != 64)
        {
            throw NearbyException.Identity();
        }

        var payload = Canonical.PairResponseBytes(peer.DeviceId, response.Accepted, nonce);
        if (!Signatures.Verify(peer.PublicKeyX963, payload, signature))
        {
            throw NearbyException.Identity();
        }
    }
}

public static class Handshake
{
    public static async Task<VerifiedPeer> InitiateAsync(
        ITransferLink channel,
        DeviceIdentity identity,
        PairingStore pairing,
        byte[] tlsCertificateDer,
        byte[]? expectedPublicKey,
        CancellationToken cancellationToken)
    {
        var peer = await ExchangeHelloAsync(channel, identity, tlsCertificateDer, cancellationToken);
        if (expectedPublicKey is not null && !expectedPublicKey.AsSpan().SequenceEqual(peer.PublicKeyX963))
        {
            throw NearbyException.Identity();
        }

        if (pairing.Evaluate(peer.DeviceId, peer.PublicKeyFingerprint) == TrustState.Blocked)
        {
            throw NearbyException.Blocked();
        }

        var nonce = Bytes.Random(16);
        await channel.SendAsync(new ProtocolMessage.PairRequest(identity.MakePairRequest(nonce)), cancellationToken);
        var incoming = await channel.ReceiveAsync(Timeouts.Pairing, cancellationToken);
        if (incoming is not ProtocolMessage.PairResponse response)
        {
            throw NearbyException.Protocol("Expected PAIR_RESPONSE");
        }

        HelloVerifier.VerifyPairResponse(response.Body, peer, nonce);
        if (!response.Body.Accepted)
        {
            NdLog.Write(LogCategory.Pairing, "Pairing rejected");
            throw NearbyException.Rejected();
        }

        if (pairing.Evaluate(peer.DeviceId, peer.PublicKeyFingerprint) == TrustState.Unknown)
        {
            pairing.Trust(Record(peer));
        }
        else
        {
            NdLog.Write(LogCategory.Pairing, "Device trusted");
        }

        return peer;
    }

    public static async Task<VerifiedPeer> RespondAsync(
        ITransferLink channel,
        DeviceIdentity identity,
        PairingStore pairing,
        byte[] tlsCertificateDer,
        Func<PairingPrompt, Task<bool>> prompt,
        CancellationToken cancellationToken)
    {
        var peer = await ExchangeHelloAsync(channel, identity, tlsCertificateDer, cancellationToken);
        var incoming = await channel.ReceiveAsync(Timeouts.Pairing, cancellationToken);
        if (incoming is not ProtocolMessage.PairRequest request)
        {
            throw NearbyException.Protocol("Expected PAIR_REQUEST");
        }

        var nonce = HelloVerifier.VerifyPairRequest(request.Body, peer);
        NdLog.Write(LogCategory.Pairing, "Pair request received");
        bool accepted;
        switch (pairing.Evaluate(peer.DeviceId, peer.PublicKeyFingerprint))
        {
            case TrustState.Trusted:
                accepted = true;
                NdLog.Write(LogCategory.Pairing, "Device trusted");
                break;
            case TrustState.Blocked:
                accepted = false;
                NdLog.Write(LogCategory.Pairing, "Device blocked");
                break;
            default:
                var allow = await prompt(new PairingPrompt
                {
                    DeviceId = peer.DeviceId,
                    DeviceName = peer.DeviceName,
                    Platform = peer.Platform.ToWire(),
                    FingerprintHex = Hex.Encode(peer.PublicKeyFingerprint),
                });
                if (allow)
                {
                    pairing.Trust(Record(peer));
                    accepted = true;
                }
                else
                {
                    pairing.Block(peer.DeviceId, peer.DeviceName, peer.Platform, peer.PublicKeyFingerprint, peer.CertificateFingerprint);
                    accepted = false;
                }

                break;
        }

        await channel.SendAsync(new ProtocolMessage.PairResponse(identity.MakePairResponse(accepted, nonce)), cancellationToken);
        if (!accepted)
        {
            throw NearbyException.Rejected();
        }

        return peer;
    }

    private static async Task<VerifiedPeer> ExchangeHelloAsync(
        ITransferLink channel,
        DeviceIdentity identity,
        byte[] tlsCertificateDer,
        CancellationToken cancellationToken)
    {
        await channel.SendAsync(new ProtocolMessage.Hello(identity.MakeHello()), cancellationToken);
        var incoming = await channel.ReceiveAsync(Timeouts.Handshake, cancellationToken);
        if (incoming is not ProtocolMessage.Hello hello)
        {
            throw NearbyException.Protocol("Expected HELLO");
        }

        var peer = HelloVerifier.Verify(hello.Body, tlsCertificateDer);
        if (peer.DeviceId == identity.DeviceId)
        {
            throw NearbyException.Identity();
        }

        NdLog.Write(LogCategory.Transport, $"Hello from {peer.DeviceName}");
        return peer;
    }

    private static TrustedDeviceRecord Record(VerifiedPeer peer) => new()
    {
        DeviceId = peer.DeviceId,
        DeviceName = peer.DeviceName,
        Platform = peer.Platform,
        PublicKeyFingerprint = peer.PublicKeyFingerprint,
        CertificateFingerprint = peer.CertificateFingerprint,
        State = TrustState.Trusted,
    };
}
