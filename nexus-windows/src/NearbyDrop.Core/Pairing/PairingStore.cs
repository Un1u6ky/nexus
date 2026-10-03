using System.Text.Json;
using NearbyDrop.Logging;
using NearbyDrop.Protocol;

namespace NearbyDrop.Pairing;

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

public sealed class PairingStore
{
    private readonly string filePath;
    private readonly object gate = new();
    private readonly Dictionary<Guid, TrustedDeviceRecord> records = new();

    public PairingStore(string filePath)
    {
        this.filePath = filePath;
        if (!File.Exists(filePath))
        {
            return;
        }

        try
        {
            var decoded = JsonSerializer.Deserialize<List<StoredRecord>>(File.ReadAllText(filePath), ProtocolJson.Options);
            if (decoded is null)
            {
                return;
            }

            foreach (var record in decoded)
            {
                if (record.State is not ("trusted" or "blocked"))
                {
                    continue;
                }

                if (!Guid.TryParse(record.DeviceId, out var id))
                {
                    continue;
                }

                var key = Convert.FromBase64String(record.PublicKeyFingerprint);
                var certificate = Convert.FromBase64String(record.CertificateFingerprint);
                if (!DevicePlatforms.TryFromWire(record.Platform, out var platform))
                {
                    continue;
                }

                records[id] = new TrustedDeviceRecord
                {
                    DeviceId = id,
                    DeviceName = record.DeviceName,
                    Platform = platform,
                    PublicKeyFingerprint = key,
                    CertificateFingerprint = certificate,
                    State = record.State == "trusted" ? TrustState.Trusted : TrustState.Blocked,
                    UpdatedAt = record.UpdatedAt,
                };
            }
        }
        catch (JsonException)
        {
            NdLog.Write(LogCategory.Error, "Trust file could not be read");
        }
    }

    public IReadOnlyList<TrustedDeviceRecord> All()
    {
        lock (gate)
        {
            return records.Values
                .OrderBy(record => record.DeviceName, StringComparer.OrdinalIgnoreCase)
                .ToArray();
        }
    }

    public TrustState Evaluate(Guid deviceId, ReadOnlySpan<byte> publicKeyFingerprint)
    {
        lock (gate)
        {
            if (!records.TryGetValue(deviceId, out var record))
            {
                return TrustState.Unknown;
            }

            if (!Bytes.FixedTimeEquals(record.PublicKeyFingerprint, publicKeyFingerprint))
            {
                return TrustState.Unknown;
            }

            return record.State;
        }
    }

    public void Trust(TrustedDeviceRecord record)
    {
        record.State = TrustState.Trusted;
        record.UpdatedAt = DateTimeOffset.UtcNow;
        Upsert(record);
        NdLog.Write(LogCategory.Pairing, "Device trusted");
    }

    public void Block(Guid deviceId, string deviceName, DevicePlatform platform, byte[] publicKeyFingerprint, byte[] certificateFingerprint)
    {
        Upsert(new TrustedDeviceRecord
        {
            DeviceId = deviceId,
            DeviceName = deviceName,
            Platform = platform,
            PublicKeyFingerprint = publicKeyFingerprint,
            CertificateFingerprint = certificateFingerprint,
            State = TrustState.Blocked,
        });
        NdLog.Write(LogCategory.Pairing, "Device blocked");
    }

    public void Remove(Guid deviceId)
    {
        List<TrustedDeviceRecord> snapshot;
        lock (gate)
        {
            records.Remove(deviceId);
            snapshot = records.Values.ToList();
        }

        Persist(snapshot);
    }

    private void Upsert(TrustedDeviceRecord record)
    {
        List<TrustedDeviceRecord> snapshot;
        lock (gate)
        {
            records[record.DeviceId] = record;
            snapshot = records.Values.ToList();
        }

        Persist(snapshot);
    }

    private void Persist(IReadOnlyList<TrustedDeviceRecord> snapshot)
    {
        var stored = snapshot.Select(record => new StoredRecord
        {
            DeviceId = WireUuid.Format(record.DeviceId),
            DeviceName = record.DeviceName,
            Platform = record.Platform.ToWire(),
            PublicKeyFingerprint = Convert.ToBase64String(record.PublicKeyFingerprint),
            CertificateFingerprint = Convert.ToBase64String(record.CertificateFingerprint),
            State = record.State == TrustState.Trusted ? "trusted" : "blocked",
            UpdatedAt = record.UpdatedAt,
        }).ToList();
        var directory = Path.GetDirectoryName(filePath);
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }

        File.WriteAllText(filePath, JsonSerializer.Serialize(stored, ProtocolJson.Options));
    }

    private sealed class StoredRecord
    {
        public string DeviceId { get; init; } = "";
        public string DeviceName { get; init; } = "";
        public string Platform { get; init; } = "";
        public string PublicKeyFingerprint { get; init; } = "";
        public string CertificateFingerprint { get; init; } = "";
        public string State { get; init; } = "";
        public DateTimeOffset UpdatedAt { get; init; }
    }
}
