using System.Net.NetworkInformation;
using System.Net.Sockets;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Security.Cryptography;
using Windows.Storage.Streams;

namespace Nexus.App;

/// <summary>Radio only. The characteristic carries the device id. File bytes stay on TCP.</summary>
sealed class BluetoothNearby : IDisposable
{
    public static readonly Guid ServiceId = Guid.Parse("E7584E58-5553-426C-4500-4E6578757301");
    public static readonly Guid InfoId = Guid.Parse("E7584E58-5553-426C-4500-4E6578757302");
    const ushort CompanyId = 0x4E58;
    const byte Platform = 2;

    readonly NexusClient client;
    readonly HashSet<ulong> reading = new();
    readonly Dictionary<ulong, DateTimeOffset> lastGatt = new();
    BluetoothLEAdvertisementWatcher? watcher;
    BluetoothLEAdvertisementPublisher? publisher;
    GattServiceProvider? provider;
    Guid deviceId;
    string deviceName = "Nexus";
    bool reported;

    public Action<string>? OnDiagnostic { get; set; }

    public BluetoothNearby(NexusClient client)
    {
        this.client = client;
    }

    public void Start(Guid id, string name)
    {
        deviceId = id;
        deviceName = name;
        watcher = new BluetoothLEAdvertisementWatcher { ScanningMode = BluetoothLEScanningMode.Active };
        watcher.Received += OnReceived;
        try
        {
            watcher.Start();
        }
        catch (Exception exception)
        {
            Report($"Bluetooth scan failed: {exception.Message}");
        }

        PublishBeacon(extended: true);
        _ = PublishAsync();
    }

    public void Rename(Guid id, string name)
    {
        deviceId = id;
        deviceName = name;
        PublishBeacon(extended: true);
        _ = PublishAsync();
    }

    public void Dispose()
    {
        watcher?.Stop();
        publisher?.Stop();
        provider?.StopAdvertising();
        watcher = null;
        publisher = null;
        provider = null;
    }

    void PublishBeacon(bool extended)
    {
        try
        {
            publisher?.Stop();
            var next = new BluetoothLEAdvertisementPublisher();
            if (extended && OperatingSystem.IsWindowsVersionAtLeast(10, 0, 19041))
            {
                next.UseExtendedAdvertisement = true;
            }

            var payload = extended ? Payload() : CompactPayload();
            next.Advertisement.ManufacturerData.Add(new BluetoothLEManufacturerData
            {
                CompanyId = CompanyId,
                Data = Bytes(payload),
            });
            if (extended)
            {
                AddServiceUuid(next.Advertisement);
            }

            next.StatusChanged += (_, args) =>
            {
                if (args.Status != BluetoothLEAdvertisementPublisherStatus.Aborted)
                {
                    return;
                }

                if (extended)
                {
                    PublishBeacon(extended: false);
                    return;
                }

                Report($"Bluetooth advertise stopped ({args.Error}).");
            };
            next.Start();
            publisher = next;
        }
        catch (Exception exception)
        {
            if (extended)
            {
                PublishBeacon(extended: false);
                return;
            }

            Report($"Bluetooth advertise failed: {exception.Message}");
        }
    }

    static void AddServiceUuid(BluetoothLEAdvertisement advertisement)
    {
        try
        {
            var writer = new DataWriter();
            writer.WriteBytes(ServiceId.ToByteArray());
            advertisement.DataSections.Add(new BluetoothLEAdvertisementDataSection(0x07, writer.DetachBuffer()));
        }
        catch (Exception)
        {
        }
    }

    byte[] CompactPayload()
    {
        var payload = new byte[21];
        payload[0] = 2;
        payload[1] = Platform;
        Convert.FromHexString(deviceId.ToString("N")).CopyTo(payload, 2);
        var listen = client.ListeningPort;
        payload[18] = (byte)(listen >> 8);
        payload[19] = (byte)listen;
        return payload;
    }

    void Report(string message)
    {
        if (reported)
        {
            return;
        }

        reported = true;
        OnDiagnostic?.Invoke(message);
    }

    async Task PublishAsync()
    {
        try
        {
            provider?.StopAdvertising();
            var created = await GattServiceProvider.CreateAsync(ServiceId);
            var parameters = new GattLocalCharacteristicParameters
            {
                CharacteristicProperties = GattCharacteristicProperties.Read,
                ReadProtectionLevel = GattProtectionLevel.Plain,
                StaticValue = Bytes(Payload()),
            };
            await created.ServiceProvider.Service.CreateCharacteristicAsync(InfoId, parameters);
            created.ServiceProvider.StartAdvertising(new GattServiceProviderAdvertisingParameters
            {
                IsConnectable = true,
                IsDiscoverable = true,
            });
            provider = created.ServiceProvider;
        }
        catch (Exception exception)
        {
            Report($"Bluetooth service failed: {exception.Message}");
        }
    }

    void OnReceived(BluetoothLEAdvertisementWatcher sender, BluetoothLEAdvertisementReceivedEventArgs args)
    {
        foreach (var item in args.Advertisement.ManufacturerData)
        {
            if (item.CompanyId != CompanyId)
            {
                continue;
            }

            CryptographicBuffer.CopyToByteArray(item.Data, out byte[] data);
            if (TryNote(data, args.Advertisement.LocalName))
            {
                return;
            }
        }

        if (!AdvertisesService(args))
        {
            return;
        }

        lock (lastGatt)
        {
            if (lastGatt.TryGetValue(args.BluetoothAddress, out var seen) && DateTimeOffset.UtcNow - seen < TimeSpan.FromSeconds(4))
            {
                return;
            }

            lastGatt[args.BluetoothAddress] = DateTimeOffset.UtcNow;
        }

        lock (reading)
        {
            if (!reading.Add(args.BluetoothAddress))
            {
                return;
            }
        }

        _ = ReadAsync(args.BluetoothAddress, args.Advertisement.LocalName);
    }

    async Task ReadAsync(ulong address, string localName)
    {
        try
        {
            var device = await BluetoothLEDevice.FromBluetoothAddressAsync(address);
            if (device is null)
            {
                return;
            }

            var services = await device.GetGattServicesForUuidAsync(ServiceId);
            if (services.Status != GattCommunicationStatus.Success || services.Services.Count == 0)
            {
                return;
            }

            var characteristics = await services.Services[0].GetCharacteristicsForUuidAsync(InfoId);
            if (characteristics.Status != GattCommunicationStatus.Success || characteristics.Characteristics.Count == 0)
            {
                return;
            }

            var value = await characteristics.Characteristics[0].ReadValueAsync();
            if (value.Status != GattCommunicationStatus.Success)
            {
                return;
            }

            CryptographicBuffer.CopyToByteArray(value.Value, out byte[] data);
            TryNote(data, localName);
        }
        catch (Exception)
        {
        }
        finally
        {
            lock (reading)
            {
                reading.Remove(address);
            }
        }
    }

    bool TryNote(byte[] data, string localName)
    {
        if (data.Length >= 21 && data[0] == 2 && data[1] is >= 1 and <= 5)
        {
            var count = data[20];
            var body = 21 + count * 4;
            if (count <= 8 && data.Length >= body)
            {
                var id = Guid.Parse(Convert.ToHexString(data.AsSpan(2, 16)));
                if (id == deviceId)
                {
                    return true;
                }

                var hosts = new List<string>();
                for (var index = 0; index < count; index++)
                {
                    var offset = 21 + index * 4;
                    hosts.Add($"{data[offset]}.{data[offset + 1]}.{data[offset + 2]}.{data[offset + 3]}");
                }

                var name = data.Length > body
                    ? System.Text.Encoding.UTF8.GetString(data, body, data.Length - body)
                    : localName;
                if (string.IsNullOrWhiteSpace(name))
                {
                    name = "Nexus";
                }

                var listen = (ushort)((data[18] << 8) | data[19]);
                try
                {
                    client.NoteNearbyAt(id, name, PlatformName(data[1]), "", string.Join(",", hosts), listen, NearbySource.Bluetooth);
                }
                catch (NexusException)
                {
                }

                return true;
            }
        }

        if (data.Length < 17)
        {
            return false;
        }

        var legacyId = Guid.Parse(Convert.ToHexString(data.AsSpan(1, 16)));
        if (legacyId == deviceId)
        {
            return true;
        }

        var legacyName = data.Length > 17
            ? System.Text.Encoding.UTF8.GetString(data, 17, data.Length - 17)
            : localName;
        if (string.IsNullOrWhiteSpace(legacyName))
        {
            legacyName = "Nexus";
        }

        try
        {
            client.NoteNearby(legacyId, legacyName, PlatformName(data[0]), "");
        }
        catch (NexusException)
        {
        }

        return true;
    }

    byte[] Payload()
    {
        var name = System.Text.Encoding.UTF8.GetBytes(deviceName);
        var ips = LocalIPv4();
        var payload = new byte[21 + ips.Count * 4 + name.Length];
        payload[0] = 2;
        payload[1] = Platform;
        Convert.FromHexString(deviceId.ToString("N")).CopyTo(payload, 2);
        var listen = client.ListeningPort;
        payload[18] = (byte)(listen >> 8);
        payload[19] = (byte)listen;
        payload[20] = (byte)ips.Count;
        var offset = 21;
        foreach (var ip in ips)
        {
            ip.CopyTo(payload, offset);
            offset += 4;
        }

        name.CopyTo(payload, offset);
        return payload;
    }

    static List<byte[]> LocalIPv4()
    {
        var primary = new List<byte[]>();
        var extra = new List<byte[]>();
        foreach (var adapter in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (adapter.OperationalStatus != OperationalStatus.Up || adapter.NetworkInterfaceType == NetworkInterfaceType.Loopback)
            {
                continue;
            }

            var label = $"{adapter.Name} {adapter.Description}";
            foreach (var address in adapter.GetIPProperties().UnicastAddresses)
            {
                if (address.Address.AddressFamily != AddressFamily.InterNetwork)
                {
                    continue;
                }

                var bytes = address.Address.GetAddressBytes();
                if (!PublishAddress(label, bytes))
                {
                    continue;
                }

                if (OrdinaryNic(label) && PrivateLan(bytes))
                {
                    primary.Add(bytes);
                }
                else
                {
                    extra.Add(bytes);
                }
            }
        }

        primary.AddRange(extra);
        if (primary.Count > 8)
        {
            primary.RemoveRange(8, primary.Count - 8);
        }

        return primary;
    }

    static bool PublishAddress(string name, byte[] bytes)
    {
        if (!Routable(bytes) || JunkInterface(name))
        {
            return false;
        }

        if (MeshName(name))
        {
            return true;
        }

        if (Overlay(bytes) && (AnonymousTunnel(name) || name.Contains("nordlynx", StringComparison.OrdinalIgnoreCase) || OrdinaryNic(name)))
        {
            return true;
        }

        if (AnonymousTunnel(name) || ExitVpn(name))
        {
            return false;
        }

        return OrdinaryNic(name) && PrivateLan(bytes);
    }

    static bool Routable(byte[] bytes)
    {
        if (bytes.Length != 4)
        {
            return false;
        }

        var a = bytes[0];
        var b = bytes[1];
        if (a == 0 || a == 127 || a >= 224)
        {
            return false;
        }

        if (a == 169 && b == 254)
        {
            return false;
        }

        return !(a == 198 && (b == 18 || b == 19));
    }

    static bool Overlay(byte[] bytes)
    {
        var a = bytes[0];
        var b = bytes[1];
        if (a == 100 && b is >= 64 and <= 127)
        {
            return true;
        }

        return a is 25 or 26 or 7 or 9;
    }

    static bool PrivateLan(byte[] bytes)
    {
        var a = bytes[0];
        var b = bytes[1];
        if (a == 10)
        {
            return true;
        }

        if (a == 172 && b is >= 16 and <= 31)
        {
            return true;
        }

        return a == 192 && b == 168;
    }

    static bool JunkInterface(string name)
    {
        var text = name.ToLowerInvariant();
        if (text == "lo" || (text.StartsWith("lo", StringComparison.Ordinal) && text.Length > 2 && char.IsDigit(text[2])))
        {
            return true;
        }

        if (text == "ap" || (text.StartsWith("ap", StringComparison.Ordinal) && text.Length > 2 && char.IsDigit(text[2])))
        {
            return true;
        }

        string[] skip = ["awdl", "llw", "ipsec", "pdp_ip", "bridge", "gif", "stf", "vmnet", "anpi", "pktap"];
        if (skip.Any(prefix => text.StartsWith(prefix, StringComparison.Ordinal)))
        {
            return true;
        }

        string[] junk = ["docker", "hyper-v", "wsl", "vethernet", "vbox", "vmware"];
        return junk.Any(text.Contains);
    }

    static bool MeshName(string name)
    {
        var text = name.ToLowerInvariant();
        string[] mesh =
        [
            "tailscale", "headscale", "zerotier", "wireguard", "netbird", "hamachi", "radmin", "teamviewer",
            "easytier", "netmaker", "nebula", "tinc", "n2n", "freelan",
        ];
        if (mesh.Any(text.Contains))
        {
            return true;
        }

        if (text.StartsWith("wg", StringComparison.Ordinal) && text[2..].All(char.IsDigit))
        {
            return true;
        }

        if (!text.StartsWith("zt", StringComparison.Ordinal) || text.Length < 3)
        {
            return false;
        }

        return text[2..].All(char.IsAsciiHexDigit);
    }

    static bool AnonymousTunnel(string name)
    {
        var text = name.ToLowerInvariant();
        return text.Contains("utun") || text.Contains("wintun") || text.Contains("tun") || text.Contains("tap");
    }

    static bool ExitVpn(string name)
    {
        var text = name.ToLowerInvariant();
        return text.Contains("nordlynx") || text.Contains("cloudflare") || text.Contains("twingate") || text.Contains("warp");
    }

    static bool OrdinaryNic(string name)
    {
        return !JunkInterface(name) && !AnonymousTunnel(name) && !MeshName(name) && !ExitVpn(name);
    }

    static bool AdvertisesService(BluetoothLEAdvertisementReceivedEventArgs args)
    {
        if (args.Advertisement.ServiceUuids.Contains(ServiceId))
        {
            return true;
        }

        foreach (var section in args.Advertisement.DataSections)
        {
            if (section.DataType is not (0x06 or 0x07))
            {
                continue;
            }

            CryptographicBuffer.CopyToByteArray(section.Data, out byte[] bytes);
            for (var index = 0; index + 16 <= bytes.Length; index += 16)
            {
                if (new Guid(bytes.AsSpan(index, 16)) == ServiceId)
                {
                    return true;
                }
            }
        }

        return false;
    }

    static IBuffer Bytes(byte[] value) => CryptographicBuffer.CreateFromByteArray(value);

    static string PlatformName(byte code) => code switch
    {
        1 => "macos",
        2 => "windows",
        3 => "linux",
        4 => "ios",
        5 => "android",
        _ => "windows",
    };
}
