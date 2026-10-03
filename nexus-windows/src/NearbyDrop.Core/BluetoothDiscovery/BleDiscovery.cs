using NearbyDrop.DeviceDiscovery;
using NearbyDrop.Identity;
using NearbyDrop.Logging;
using NearbyDrop.Protocol;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Storage.Streams;

namespace NearbyDrop.BluetoothDiscovery;

public sealed class BleDiscovery : IDisposable
{
    private readonly DeviceIdentity identity;
    private readonly Guid serviceUuid = Guid.Parse(ProtocolConstants.BleServiceUuid);
    private readonly Guid infoUuid = Guid.Parse(ProtocolConstants.BleDeviceInfoUuid);
    private readonly object gate = new();
    private readonly Dictionary<Guid, DiscoveredPeer> peers = new();
    private readonly HashSet<ulong> reads = new();
    private BluetoothLEAdvertisementPublisher? publisher;
    private BluetoothLEAdvertisementWatcher? watcher;
    private GattServiceProvider? provider;

    public BleDiscovery(DeviceIdentity identity)
    {
        this.identity = identity;
    }

    public Action<IReadOnlyList<DiscoveredPeer>>? OnUpdate { get; set; }

    public async Task StartAsync()
    {
        try
        {
            var adapter = await BluetoothAdapter.GetDefaultAsync();
            if (adapter is null || !adapter.IsLowEnergySupported)
            {
                NdLog.Write(LogCategory.Discovery, "Bluetooth LE is unavailable");
                return;
            }

            if (adapter.IsPeripheralRoleSupported)
            {
                try
                {
                    await AdvertiseAsync();
                }
                catch (Exception exception)
                {
                    NdLog.Write(LogCategory.Error, $"Bluetooth advertising failed: {exception.Message}");
                }
            }
            else
            {
                NdLog.Write(LogCategory.Discovery, "Bluetooth peripheral role is unavailable");
            }

            if (adapter.IsCentralRoleSupported)
            {
                try
                {
                    Watch();
                }
                catch (Exception exception)
                {
                    NdLog.Write(LogCategory.Error, $"Bluetooth scan failed: {exception.Message}");
                }
            }
        }
        catch (Exception exception)
        {
            NdLog.Write(LogCategory.Error, $"Bluetooth discovery failed: {exception.Message}");
        }
    }

    public void Stop()
    {
        try
        {
            watcher?.Stop();
            publisher?.Stop();
            provider?.StopAdvertising();
        }
        catch (Exception exception)
        {
            NdLog.Write(LogCategory.Error, $"Bluetooth stop failed: {exception.Message}");
        }
    }

    public void Dispose() => Stop();

    private async Task AdvertiseAsync()
    {
        var result = await GattServiceProvider.CreateAsync(serviceUuid);
        if (result.Error != BluetoothError.Success)
        {
            NdLog.Write(LogCategory.Error, $"Bluetooth service failed: {result.Error}");
            return;
        }

        provider = result.ServiceProvider;
        var parameters = new GattLocalCharacteristicParameters
        {
            CharacteristicProperties = GattCharacteristicProperties.Read,
            ReadProtectionLevel = GattProtectionLevel.Plain,
            StaticValue = Bytes(BleAdvertisement.EncodeInfo(identity)),
        };
        var created = await provider.Service.CreateCharacteristicAsync(infoUuid, parameters);
        if (created.Error != BluetoothError.Success)
        {
            NdLog.Write(LogCategory.Error, $"Bluetooth characteristic failed: {created.Error}");
            return;
        }

        provider.StartAdvertising(new GattServiceProviderAdvertisingParameters
        {
            IsConnectable = true,
            IsDiscoverable = true,
        });
        try
        {
            publisher = new BluetoothLEAdvertisementPublisher();
            var writer = new DataWriter();
            writer.WriteBytes(serviceUuid.ToByteArray());
            writer.WriteBytes(BleAdvertisement.EncodePresence(identity.DeviceId, CapabilityBits.Pack(identity.Capabilities)));
            publisher.Advertisement.DataSections.Add(new BluetoothLEAdvertisementDataSection(0x21, writer.DetachBuffer()));
            publisher.Start();
        }
        catch (Exception exception)
        {
            publisher = null;
            NdLog.Write(LogCategory.Discovery, $"Bluetooth service data was not advertised: {exception.Message}");
        }

        NdLog.Write(LogCategory.Discovery, "Bluetooth advertising started");
    }

    private void Watch()
    {
        watcher = new BluetoothLEAdvertisementWatcher { ScanningMode = BluetoothLEScanningMode.Active };
        var filter = new BluetoothLEAdvertisementFilter();
        filter.Advertisement.ServiceUuids.Add(serviceUuid);
        watcher.AdvertisementFilter = filter;
        watcher.Received += OnReceived;
        watcher.Start();
        NdLog.Write(LogCategory.Discovery, "Bluetooth scan started", verbose: true);
    }

    private void OnReceived(BluetoothLEAdvertisementWatcher sender, BluetoothLEAdvertisementReceivedEventArgs args)
    {
        try
        {
            foreach (var section in args.Advertisement.DataSections)
            {
                if (section.DataType != 0x21)
                {
                    continue;
                }

                var raw = Read(section.Data);
                if (raw.Length < 16)
                {
                    continue;
                }

                var payload = raw.AsSpan(16);
                var presence = BleAdvertisement.DecodePresence(payload);
                if (presence is null || presence.Value.DeviceId == identity.DeviceId)
                {
                    continue;
                }

                Store(new DiscoveredPeer
                {
                    DeviceId = presence.Value.DeviceId,
                    DeviceName = string.IsNullOrWhiteSpace(args.Advertisement.LocalName) ? "Nearby device" : args.Advertisement.LocalName,
                    Platform = DevicePlatform.Macos,
                    ProtocolVersion = presence.Value.Version,
                    PublicKeyX963 = Array.Empty<byte>(),
                    Capabilities = CapabilityBits.Unpack(presence.Value.CapabilityBits).ToList(),
                    Transports = new HashSet<TransportKind> { TransportKind.Bluetooth },
                    Rssi = args.RawSignalStrengthInDBm,
                    LastSeen = DateTimeOffset.UtcNow,
                });
            }

            _ = ReadInfoAsync(args.BluetoothAddress);
        }
        catch (Exception exception)
        {
            NdLog.Write(LogCategory.Error, $"Bluetooth advertisement failed: {exception.Message}");
        }
    }

    private async Task ReadInfoAsync(ulong address)
    {
        lock (gate)
        {
            if (!reads.Add(address))
            {
                return;
            }
        }

        try
        {
            var device = await BluetoothLEDevice.FromBluetoothAddressAsync(address);
            if (device is null)
            {
                return;
            }

            var services = await device.GetGattServicesForUuidAsync(serviceUuid, BluetoothCacheMode.Uncached);
            var service = services.Services.FirstOrDefault();
            if (service is null)
            {
                return;
            }

            var characteristics = await service.GetCharacteristicsForUuidAsync(infoUuid, BluetoothCacheMode.Uncached);
            var characteristic = characteristics.Characteristics.FirstOrDefault();
            if (characteristic is null)
            {
                return;
            }

            var value = await characteristic.ReadValueAsync(BluetoothCacheMode.Uncached);
            if (value.Status != GattCommunicationStatus.Success)
            {
                return;
            }

            var peer = BleAdvertisement.DecodeInfo(Read(value.Value));
            if (peer is null || peer.DeviceId == identity.DeviceId)
            {
                return;
            }

            peer.Transports = new HashSet<TransportKind> { TransportKind.Bluetooth };
            peer.LastSeen = DateTimeOffset.UtcNow;
            Store(peer);
        }
        catch (Exception exception)
        {
            NdLog.Write(LogCategory.Discovery, $"Bluetooth read failed: {exception.Message}", verbose: true);
        }
    }

    private void Store(DiscoveredPeer peer)
    {
        lock (gate)
        {
            if (!peers.TryGetValue(peer.DeviceId, out var merged))
            {
                peers[peer.DeviceId] = peer;
            }
            else
            {
                if (!string.IsNullOrEmpty(peer.DeviceName))
                {
                    merged.DeviceName = peer.DeviceName;
                }

                if (peer.PublicKeyX963.Length > 0)
                {
                    merged.PublicKeyX963 = peer.PublicKeyX963;
                    merged.Platform = peer.Platform;
                }

                if (peer.Capabilities.Count > 0)
                {
                    merged.Capabilities = peer.Capabilities;
                }

                merged.Transports.Add(TransportKind.Bluetooth);
                merged.Rssi = peer.Rssi ?? merged.Rssi;
                merged.LastSeen = DateTimeOffset.UtcNow;
            }
        }

        DiscoveredPeer[] snapshot;
        lock (gate)
        {
            snapshot = peers.Values.ToArray();
        }

        OnUpdate?.Invoke(snapshot);
    }

    private static IBuffer Bytes(byte[] data)
    {
        var writer = new DataWriter();
        writer.WriteBytes(data);
        return writer.DetachBuffer();
    }

    private static byte[] Read(IBuffer buffer)
    {
        var reader = DataReader.FromBuffer(buffer);
        var data = new byte[reader.UnconsumedBufferLength];
        reader.ReadBytes(data);
        return data;
    }
}
