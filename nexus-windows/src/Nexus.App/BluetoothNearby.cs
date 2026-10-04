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
    BluetoothLEAdvertisementWatcher? watcher;
    GattServiceProvider? provider;
    Guid deviceId;
    string deviceName = "Nexus";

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
        watcher.Start();
        _ = PublishAsync();
    }

    public void Rename(Guid id, string name)
    {
        deviceId = id;
        deviceName = name;
        _ = PublishAsync();
    }

    public void Dispose()
    {
        watcher?.Stop();
        provider?.StopAdvertising();
        watcher = null;
        provider = null;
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
        catch (Exception)
        {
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

        if (!args.Advertisement.ServiceUuids.Contains(ServiceId))
        {
            return;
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
        if (data.Length < 17)
        {
            return false;
        }

        var id = Guid.Parse(Convert.ToHexString(data.AsSpan(1, 16)));
        if (id == deviceId)
        {
            return true;
        }

        var name = data.Length > 17
            ? System.Text.Encoding.UTF8.GetString(data, 17, data.Length - 17)
            : localName;
        if (string.IsNullOrWhiteSpace(name))
        {
            name = "Nexus";
        }

        try
        {
            client.NoteNearby(id, name, PlatformName(data[0]), "");
        }
        catch (NexusException)
        {
        }

        return true;
    }

    byte[] Payload()
    {
        var name = System.Text.Encoding.UTF8.GetBytes(deviceName);
        var payload = new byte[17 + name.Length];
        payload[0] = Platform;
        Convert.FromHexString(deviceId.ToString("N")).CopyTo(payload, 1);
        name.CopyTo(payload, 17);
        return payload;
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
