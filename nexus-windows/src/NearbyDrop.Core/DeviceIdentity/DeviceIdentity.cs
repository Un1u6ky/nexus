using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using NearbyDrop.Logging;
using NearbyDrop.Protocol;
using NearbyDrop.Support;

namespace NearbyDrop.Identity;

public sealed class DeviceIdentity : IDisposable
{
    private readonly object gate = new();
    private string nameStorage;
    private readonly byte[] privateKeyPkcs8;

    private DeviceIdentity(Guid deviceId, string deviceName, ECDsa key, X509Certificate2 certificate, byte[] privateKeyPkcs8)
    {
        DeviceId = deviceId;
        Platform = DevicePlatform.Windows;
        ProtocolVersion = ProtocolConstants.Version;
        Key = key;
        Certificate = certificate;
        this.privateKeyPkcs8 = privateKeyPkcs8;
        PublicKeyX963 = Signatures.ExportX963(key);
        nameStorage = WireText.TruncateUtf8(deviceName, ProtocolConstants.MaxDeviceNameBytes, "Windows");
        Capabilities = new[] { Capability.FileTransfer };
    }

    public Guid DeviceId { get; }
    public DevicePlatform Platform { get; }
    public int ProtocolVersion { get; }
    public byte[] PublicKeyX963 { get; }
    public X509Certificate2 Certificate { get; }
    public ECDsa Key { get; }
    public IReadOnlyList<Capability> Capabilities { get; }

    public string DeviceName
    {
        get
        {
            lock (gate)
            {
                return nameStorage;
            }
        }
        set
        {
            lock (gate)
            {
                nameStorage = WireText.TruncateUtf8(value, ProtocolConstants.MaxDeviceNameBytes, "Windows");
            }
        }
    }

    public byte[] PublicKeyFingerprint => Signatures.Fingerprint(PublicKeyX963);

    public byte[] CertificateFingerprint => Signatures.Fingerprint(Certificate.RawData);

    public byte[] CertificateDer => Certificate.RawData;

    public static DeviceIdentity GenerateEphemeral(string name, Guid? deviceId = null)
    {
        var id = deviceId ?? Guid.NewGuid();
        var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var pkcs8 = key.ExportPkcs8PrivateKey();
        var certificate = IssueCertificate(key, id);
        return new DeviceIdentity(id, name, key, certificate, pkcs8);
    }

    public byte[] Sign(ReadOnlySpan<byte> data) => Signatures.Sign(Key, data);

    public HelloMessage MakeHello()
    {
        var nonce = Bytes.Random(16);
        var bits = CapabilityBits.Pack(Capabilities);
        var payload = Canonical.HelloBytes(
            DeviceId,
            DeviceName,
            Platform,
            ProtocolConstants.Version,
            bits,
            PublicKeyX963,
            nonce,
            CertificateFingerprint);
        var signature = Sign(payload);
        return new HelloMessage
        {
            DeviceId = WireUuid.Format(DeviceId),
            DeviceName = DeviceName,
            Platform = Platform.ToWire(),
            ProtocolVersion = ProtocolVersion,
            PublicKey = Convert.ToBase64String(PublicKeyX963),
            Capabilities = Capabilities.Select(item => item.RawValue).ToArray(),
            Nonce = Convert.ToBase64String(nonce),
            CertificateFingerprint = Hex.Encode(CertificateFingerprint),
            Signature = Convert.ToBase64String(signature),
        };
    }

    public PairRequestMessage MakePairRequest(byte[] nonce)
    {
        var payload = Canonical.PairRequestBytes(DeviceId, nonce);
        return new PairRequestMessage
        {
            DeviceId = WireUuid.Format(DeviceId),
            Nonce = Convert.ToBase64String(nonce),
            Signature = Convert.ToBase64String(Sign(payload)),
        };
    }

    public PairResponseMessage MakePairResponse(bool accepted, byte[] nonce)
    {
        var payload = Canonical.PairResponseBytes(DeviceId, accepted, nonce);
        return new PairResponseMessage
        {
            DeviceId = WireUuid.Format(DeviceId),
            Accepted = accepted,
            Nonce = Convert.ToBase64String(nonce),
            Signature = Convert.ToBase64String(Sign(payload)),
        };
    }

    public bool ContainsPrivateKeyMaterial(ReadOnlySpan<byte> data)
    {
        if (Contains(data, privateKeyPkcs8))
        {
            return true;
        }

        var parameters = Key.ExportParameters(true);
        return parameters.D is not null && Contains(data, parameters.D);
    }

    public static string CommonName(Guid deviceId) =>
        "nd-" + deviceId.ToString("N").ToLowerInvariant();

    public void Dispose()
    {
        Certificate.Dispose();
        Key.Dispose();
        CryptographicOperations.ZeroMemory(privateKeyPkcs8);
    }

    internal static DeviceIdentity FromParts(Guid deviceId, string deviceName, ECDsa key, X509Certificate2 certificate, byte[] privateKeyPkcs8) =>
        new(deviceId, deviceName, key, certificate, privateKeyPkcs8);

    internal static X509Certificate2 IssueCertificate(ECDsa key, Guid deviceId)
    {
        var name = new X500DistinguishedName($"CN={CommonName(deviceId)}");
        var request = new CertificateRequest(name, key, HashAlgorithmName.SHA256);
        request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, critical: true));
        var eku = new OidCollection
        {
            new Oid("1.3.6.1.5.5.7.3.1"),
            new Oid("1.3.6.1.5.5.7.3.2"),
        };
        request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(eku, critical: false));
        var issued = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddYears(10));
        return AttachKey(issued, key);
    }

    internal static X509Certificate2 AttachKey(X509Certificate2 certificate, ECDsa key)
    {
        var withKey = certificate.HasPrivateKey ? certificate : certificate.CopyWithPrivateKey(key);
        try
        {
            var pfx = withKey.Export(X509ContentType.Pfx);
            return new X509Certificate2(pfx, (string?)null, X509KeyStorageFlags.UserKeySet | X509KeyStorageFlags.Exportable);
        }
        finally
        {
            if (!ReferenceEquals(withKey, certificate))
            {
                withKey.Dispose();
            }
        }
    }

    private static bool Contains(ReadOnlySpan<byte> haystack, ReadOnlySpan<byte> needle)
    {
        if (needle.IsEmpty || haystack.Length < needle.Length)
        {
            return false;
        }

        for (var index = 0; index <= haystack.Length - needle.Length; index++)
        {
            if (haystack.Slice(index, needle.Length).SequenceEqual(needle))
            {
                return true;
            }
        }

        return false;
    }
}

internal sealed class IdentityMetadata
{
    public required string DeviceId { get; init; }
    public required string DeviceName { get; init; }
    public required string CertificateDer { get; init; }
}

public sealed class IdentityStore : IDisposable
{
    public IdentityStore(AppPaths paths, string keyTag)
    {
        Paths = paths;
        KeyTag = keyTag;
        paths.Ensure();
        Identity = LoadOrCreate();
    }

    public AppPaths Paths { get; }
    public string KeyTag { get; }
    public DeviceIdentity Identity { get; }

    public void Rename(string name)
    {
        Identity.DeviceName = name;
        WriteMetadata(Paths, Identity);
        NdLog.Write(LogCategory.Discovery, "Device name updated");
    }

    public void Dispose() => Identity.Dispose();

    public static void Delete(string keyTag) => CredentialVault.Delete(CredentialName(keyTag));

    private DeviceIdentity LoadOrCreate()
    {
        var metadata = ReadMetadata(Paths);
        var stored = CredentialVault.Read(CredentialName(KeyTag));
        if (metadata is not null
            && stored is not null
            && Guid.TryParse(metadata.DeviceId, out var deviceId))
        {
            try
            {
                var pkcs8 = CredentialVault.Unprotect(stored);
                var key = ECDsa.Create();
                key.ImportPkcs8PrivateKey(pkcs8, out _);
                var der = Convert.FromBase64String(metadata.CertificateDer);
                using var parsed = new X509Certificate2(der);
                var certificate = DeviceIdentity.AttachKey(parsed, key);
                return DeviceIdentity.FromParts(deviceId, metadata.DeviceName, key, certificate, pkcs8);
            }
            catch (Exception exception) when (exception is CryptographicException or FormatException)
            {
                NdLog.Write(LogCategory.Error, "Stored identity could not be read and will be replaced");
            }
        }

        Delete(KeyTag);
        var createdKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var createdPkcs8 = createdKey.ExportPkcs8PrivateKey();
        var createdId = Guid.NewGuid();
        var createdCertificate = DeviceIdentity.IssueCertificate(createdKey, createdId);
        var identity = DeviceIdentity.FromParts(
            createdId,
            Environment.MachineName,
            createdKey,
            createdCertificate,
            createdPkcs8);
        CredentialVault.Write(CredentialName(KeyTag), CredentialVault.Protect(createdPkcs8));
        WriteMetadata(Paths, identity);
        NdLog.Write(LogCategory.Pairing, "Created device identity");
        return identity;
    }

    private static IdentityMetadata? ReadMetadata(AppPaths paths)
    {
        if (!File.Exists(paths.IdentityFile))
        {
            return null;
        }

        var json = File.ReadAllText(paths.IdentityFile);
        return JsonSerializer.Deserialize<IdentityMetadata>(json, ProtocolJson.Options);
    }

    private static void WriteMetadata(AppPaths paths, DeviceIdentity identity)
    {
        var metadata = new IdentityMetadata
        {
            DeviceId = WireUuid.Format(identity.DeviceId),
            DeviceName = identity.DeviceName,
            CertificateDer = Convert.ToBase64String(identity.CertificateDer),
        };
        var json = JsonSerializer.Serialize(metadata, ProtocolJson.Options);
        paths.Ensure();
        File.WriteAllText(paths.IdentityFile, json);
    }

    private static string CredentialName(string keyTag) => $"NearbyDrop:identity:{keyTag}";
}
