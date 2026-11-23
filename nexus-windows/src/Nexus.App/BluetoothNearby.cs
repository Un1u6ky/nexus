using System.Net.NetworkInformation;
using System.Net.Sockets;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Foundation;
using Windows.Security.Cryptography;
using Windows.Storage.Streams;
using Nexus.FindDevice;

namespace Nexus.App;

/// <summary>Radio only. The characteristic carries the device id. File bytes stay on TCP.</summary>
sealed class BluetoothNearby : IDisposable
{
    public static readonly Guid ServiceId = Guid.Parse("E7584E58-5553-426C-4500-4E6578757301");
    public static readonly Guid InfoId = Guid.Parse("E7584E58-5553-426C-4500-4E6578757302");
    public static readonly Guid FindId = Guid.Parse("E7584E58-5553-426C-4500-4E6578757303");
    const ushort CompanyId = 0x4E58;
    const byte Platform = 2;

    readonly NexusClient client;
    readonly HashSet<ulong> reading = new();
    readonly Dictionary<ulong, DateTimeOffset> lastGatt = new();
    readonly object radiosGate = new();
    readonly Dictionary<Guid, Radio> radios = new();
    readonly Dictionary<Guid, byte[]> pendingFind = new();
    readonly FindWrites findWrites = new();
    readonly HashSet<string> findSessions = new();
    readonly Dictionary<ulong, ConnectedRadio> links = new();
    readonly SemaphoreSlim writeGate = new(1, 1);
    BluetoothLEAdvertisementWatcher? watcher;
    GattServiceProvider? provider;
    GattLocalCharacteristic? infoCharacteristic;
    GattLocalCharacteristic? findCharacteristic;
    /// This PC's device id, only to skip its own advertisement. It is never advertised.
    Guid deviceId;
    readonly Guid fallbackPresence = Guid.NewGuid();
    string deviceName = "Nexus";
    bool reported;

    public Action<string>? OnDiagnostic { get; set; }
    public Action<byte[]>? OnFind { get; set; }
    /// A Nexus device's advertisement and its signal in dBm, for Lock when away.
    public Action<Guid, int>? OnSignal { get; set; }
    /// The trusted device behind an address that is not a Nexus advertisement: an iPhone paired for its
    /// notifications keeps advertising from its own address while Nexus on it is in the background.
    public Func<ulong, Guid?>? SignalOwner { get; set; }
    /// Scans without the once-a-minute pause while Lock when away follows a phone's signal.
    public bool WatchSignal { get; set; }
    Guid? noted;

    public void Ring(Guid id, byte[] packet)
    {
        Radio radio;
        lock (radiosGate)
        {
            pendingFind[id] = packet;
            if (!radios.TryGetValue(id, out radio))
            {
                // The device was not heard yet: look for it now instead of waiting for the next scan.
                Interlocked.Exchange(ref scanUntil, Environment.TickCount64 + (long)SearchFor.TotalMilliseconds);
                return;
            }
        }

        _ = WriteFind(radio, packet);
    }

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
        scanCancel = new CancellationTokenSource();
        _ = ScanCycle(scanCancel.Token);

        _ = PublishAsync();
    }

    // While this PC scans, its Bluetooth service does not answer: a Mac or a phone that connects to ring it
    // waits until the scan stops, and reads of other devices time out the same way. So scan in short bursts:
    // one every 20 seconds for the nearby list, and right away while this PC rings a device it has not heard
    // yet. Never while a Bluetooth read or write of our own is running. The core forgets a Bluetooth sighting
    // after 45 seconds, so a burst once a minute let a device drop off the list between two bursts.
    static readonly TimeSpan ScanOn = TimeSpan.FromSeconds(4);
    static readonly TimeSpan ScanEvery = TimeSpan.FromSeconds(20);
    static readonly TimeSpan SearchFor = TimeSpan.FromSeconds(20);
    static readonly TimeSpan AdvertiseEvery = TimeSpan.FromSeconds(30);
    CancellationTokenSource? scanCancel;
    int busy;
    long scanUntil;

    async Task ScanCycle(CancellationToken stop)
    {
        var lastScan = long.MinValue / 2;
        var lastAdvertise = Environment.TickCount64;
        while (!stop.IsCancellationRequested)
        {
            var now = Environment.TickCount64;
            var searching = Interlocked.Read(ref scanUntil) > now || WatchSignal;
            if (Volatile.Read(ref busy) == 0)
            {
                // Windows can drop the advertisement around a connection. A Mac or a phone then cannot find this PC.
                // Starting it again restarts the advertisement and breaks a connection that is being set up,
                // so do it rarely.
                if (now - lastAdvertise >= (long)AdvertiseEvery.TotalMilliseconds)
                {
                    lastAdvertise = now;
                    Advertise(true);
                }

                if (searching || now - lastScan >= (long)ScanEvery.TotalMilliseconds)
                {
                    lastScan = now;
                    SetScanning(true);
                    await Delay(ScanOn, stop);
                    SetScanning(false);
                    continue;
                }
            }

            await Delay(TimeSpan.FromSeconds(1), stop);
        }
    }

    static async Task Delay(TimeSpan span, CancellationToken stop)
    {
        try
        {
            await Task.Delay(span, stop);
        }
        catch (OperationCanceledException)
        {
        }
    }

    void SetScanning(bool on)
    {
        var current = watcher;
        if (current is null)
        {
            return;
        }

        try
        {
            if (on && current.Status != BluetoothLEAdvertisementWatcherStatus.Started)
            {
                current.Start();
            }
            else if (!on && current.Status == BluetoothLEAdvertisementWatcherStatus.Started)
            {
                current.Stop();
            }
        }
        catch (Exception exception)
        {
            Report($"Bluetooth scan failed: {exception.Message}");
        }
    }

    /// Stops the scan while a read or write of our own runs. The cycle starts it again afterwards.
    IDisposable Quiet()
    {
        if (Interlocked.Increment(ref busy) == 1)
        {
            Advertise(false);
        }

        SetScanning(false);
        return new Release(() =>
        {
            if (Interlocked.Decrement(ref busy) == 0)
            {
                Advertise(true);
            }
        });
    }

    void Advertise(bool on)
    {
        var current = provider;
        if (current is null)
        {
            return;
        }

        try
        {
            if (on)
            {
                // Throws when the service already advertises. AdvertisementStatus does not always say so.
                current.StartAdvertising(new GattServiceProviderAdvertisingParameters { IsConnectable = true, IsDiscoverable = true });
            }
            else
            {
                current.StopAdvertising();
            }
        }
        catch (Exception)
        {
        }
    }

    sealed class Release(Action done) : IDisposable
    {
        int once;

        public void Dispose()
        {
            if (Interlocked.Exchange(ref once, 1) == 0)
            {
                done();
            }
        }
    }

    public void Rename(Guid id, string name)
    {
        deviceId = id;
        deviceName = name;
        _ = PublishAsync();
    }

    public void Dispose()
    {
        scanCancel?.Cancel();
        watcher?.Stop();
        provider?.StopAdvertising();
        if (infoCharacteristic is not null)
        {
            infoCharacteristic.ReadRequested -= OnInfoRead;
        }

        if (findCharacteristic is not null)
        {
            findCharacteristic.WriteRequested -= OnFindWrite;
        }

        watcher = null;
        provider = null;
        infoCharacteristic = null;
        findCharacteristic = null;
        List<ConnectedRadio> open;
        lock (radiosGate)
        {
            open = links.Values.ToList();
            links.Clear();
        }

        foreach (var link in open)
        {
            link.Dispose();
        }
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
            };
            var info = await created.ServiceProvider.Service.CreateCharacteristicAsync(InfoId, parameters);
            info.Characteristic.ReadRequested += OnInfoRead;
            infoCharacteristic = info.Characteristic;
            var find = new GattLocalCharacteristicParameters
            {
                // Plain write. A 155-byte packet still arrives as a long write in parts with offsets.
                // ReliableWrites is an extended property and made Windows refuse the whole service.
                CharacteristicProperties = GattCharacteristicProperties.Write,
                WriteProtectionLevel = GattProtectionLevel.Plain,
            };
            var written = await created.ServiceProvider.Service.CreateCharacteristicAsync(FindId, find);
            written.Characteristic.WriteRequested += OnFindWrite;
            findCharacteristic = written.Characteristic;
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

    async void OnInfoRead(GattLocalCharacteristic sender, GattReadRequestedEventArgs args)
    {
        var deferral = args.GetDeferral();
        try
        {
            var request = await args.GetRequestAsync();
            if (request is null)
            {
                return;
            }

            var payload = Payload();
            var offset = (int)request.Offset;
            if (offset < 0 || offset > payload.Length)
            {
                request.RespondWithValue(Bytes(Array.Empty<byte>()));
                return;
            }

            var available = payload.Length - offset;
            var count = request.Length == 0 ? available : Math.Min(available, (int)request.Length);
            request.RespondWithValue(Bytes(payload.AsSpan(offset, count).ToArray()));
        }
        catch (Exception)
        {
        }
        finally
        {
            deferral.Complete();
        }
    }

    async void OnFindWrite(GattLocalCharacteristic sender, GattWriteRequestedEventArgs args)
    {
        var deferral = args.GetDeferral();
        try
        {
            var request = await args.GetRequestAsync();
            if (request is null)
            {
                return;
            }

            CryptographicBuffer.CopyToByteArray(request.Value, out byte[] chunk);
            var key = args.Session.DeviceId.Id;
            if (request.Offset == 0)
            {
                ForgetOnClose(args.Session, key);
            }

            var packet = findWrites.Write(key, request.Offset, chunk);

            request.Respond();
            if (packet is not null)
            {
                OnFind?.Invoke(packet);
            }
        }
        catch (Exception)
        {
        }
        finally
        {
            deferral.Complete();
        }
    }

    /// Drops a sender's half-written Find packet when its Bluetooth session closes.
    void ForgetOnClose(GattSession session, string key)
    {
        lock (findSessions)
        {
            if (!findSessions.Add(key))
            {
                return;
            }
        }

        void Closed(GattSession sender, GattSessionStatusChangedEventArgs change)
        {
            if (change.Status != GattSessionStatus.Closed)
            {
                return;
            }

            sender.SessionStatusChanged -= Closed;
            findWrites.Forget(key);
            lock (findSessions)
            {
                findSessions.Remove(key);
            }
        }

        session.SessionStatusChanged += Closed;
    }

    async Task WriteFind(Radio radio, byte[] packet)
    {
        await writeGate.WaitAsync();
        using var quiet = Quiet();
        try
        {
            ConnectedRadio? link = null;
            lock (radiosGate)
            {
                links.TryGetValue(radio.Address, out link);
            }

            if (link is not null && link.Device.ConnectionStatus == BluetoothConnectionStatus.Connected)
            {
                if (await SendFind(link.Characteristic, packet))
                {
                    return;
                }

                ForgetLink(radio.Address);
            }

            for (var attempt = 0; attempt < 3; attempt++)
            {
                if (await WriteFindOnce(radio, packet))
                {
                    return;
                }

                await Task.Delay(400);
            }

            // Phones and Macs change their address now and then. Search for the device again.
            Interlocked.Exchange(ref scanUntil, Environment.TickCount64 + (long)SearchFor.TotalMilliseconds);
        }
        finally
        {
            writeGate.Release();
        }
    }

    async Task<bool> WriteFindOnce(Radio radio, byte[] packet)
    {
        BluetoothLEDevice? device = null;
        var keep = false;
        try
        {
            device = await BluetoothLEDevice.FromBluetoothAddressAsync(radio.Address, radio.Type);
            if (device?.BluetoothDeviceId is not { } remote)
            {
                return false;
            }

            var session = await GattSession.FromDeviceIdAsync(remote);
            session.MaintainConnection = true;
            GattDeviceServicesResult? services = null;
            for (var attempt = 0; attempt < 3; attempt++)
            {
                services = await device.GetGattServicesForUuidAsync(ServiceId, BluetoothCacheMode.Uncached);
                if (services.Status == GattCommunicationStatus.Success && services.Services.Count > 0)
                {
                    break;
                }

                await Task.Delay(300);
            }

            if (services is null || services.Status != GattCommunicationStatus.Success || services.Services.Count == 0)
            {
                return false;
            }

            var characteristics = await services.Services[0].GetCharacteristicsForUuidAsync(FindId, BluetoothCacheMode.Uncached);
            if (characteristics.Status != GattCommunicationStatus.Success || characteristics.Characteristics.Count == 0)
            {
                return false;
            }

            await WaitForRoom(session, packet.Length + 3);
            var characteristic = characteristics.Characteristics[0];
            if (!await SendFind(characteristic, packet))
            {
                return false;
            }

            var address = radio.Address;
            device.ConnectionStatusChanged += (_, _) =>
            {
                try
                {
                    if (device.ConnectionStatus == BluetoothConnectionStatus.Connected)
                    {
                        return;
                    }
                }
                catch (Exception)
                {
                    return;
                }

                ForgetLink(address);
            };
            ForgetLink(address);
            lock (radiosGate)
            {
                links[address] = new ConnectedRadio(device, characteristic);
            }
            keep = true;
            return true;
        }
        catch (Exception)
        {
            return false;
        }
        finally
        {
            if (!keep)
            {
                device?.Dispose();
            }
        }
    }

    static async Task<bool> SendFind(GattCharacteristic characteristic, byte[] packet)
    {
        try
        {
            var written = await characteristic.WriteValueWithResultAsync(Bytes(packet), GattWriteOption.WriteWithResponse);
            if (written.Status == GattCommunicationStatus.Success)
            {
                return true;
            }
        }
        catch (Exception)
        {
        }

        try
        {
            var transaction = new GattReliableWriteTransaction();
            transaction.WriteValue(characteristic, Bytes(packet));
            return await transaction.CommitAsync() == GattCommunicationStatus.Success;
        }
        catch (Exception)
        {
            return false;
        }
    }

    void ForgetLink(ulong address)
    {
        ConnectedRadio? link;
        lock (radiosGate)
        {
            if (!links.Remove(address, out link))
            {
                return;
            }
        }

        link.Dispose();
    }

    sealed class ConnectedRadio : IDisposable
    {
        public BluetoothLEDevice Device { get; }
        public GattCharacteristic Characteristic { get; }

        public ConnectedRadio(BluetoothLEDevice device, GattCharacteristic characteristic)
        {
            Device = device;
            Characteristic = characteristic;
        }

        public void Dispose() => Device.Dispose();
    }

    static async Task WaitForRoom(GattSession session, int needed)
    {
        if (session.MaxPduSize >= needed)
        {
            return;
        }

        var ready = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        TypedEventHandler<GattSession, object> changed = (sender, _) =>
        {
            if (sender.MaxPduSize >= needed)
            {
                ready.TrySetResult();
            }
        };
        session.MaxPduSizeChanged += changed;
        try
        {
            if (session.MaxPduSize >= needed)
            {
                return;
            }

            await Task.WhenAny(ready.Task, Task.Delay(2000));
        }
        finally
        {
            session.MaxPduSizeChanged -= changed;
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
            var addressType = AddressType(args);
            noted = null;
            if (TryNote(data, args.Advertisement.LocalName, args.BluetoothAddress, addressType, out var pending))
            {
                NoteHeard(args.BluetoothAddress);
                ReportSignal(args);
                if (pending is not null)
                {
                    _ = WriteFind(new Radio(args.BluetoothAddress, addressType), pending);
                }

                return;
            }
        }

        // An iPhone cannot put Nexus's own data into its advertisement: it is recognized once, by reading
        // its Nexus service, and from then on every advertisement from that address is its signal, also
        // the ones iOS sends while Nexus is in the background. Without this an iPhone was never "heard".
        ReportSignal(args);

        if (!AdvertisesService(args))
        {
            return;
        }

        // Windows reports the advertisement and the scan response as two events. The advertisement alone
        // carries only the service, so without this check every phone was connected over GATT every few seconds.
        // On Android that connection shares the radio with Wi-Fi and stalled the camera stream for a second or more.
        if (RecentlyHeard(args.BluetoothAddress))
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

        _ = ReadAsync(args.BluetoothAddress, AddressType(args), args.Advertisement.LocalName);
    }

    async Task ReadAsync(ulong address, BluetoothAddressType addressType, string localName)
    {
        BluetoothLEDevice? device = null;
        byte[]? pending = null;
        using var quiet = Quiet();
        try
        {
            var limit = TimeSpan.FromSeconds(10);
            device = await BluetoothLEDevice.FromBluetoothAddressAsync(address, addressType).AsTask().WaitAsync(limit);
            if (device is null)
            {
                return;
            }

            var services = await device.GetGattServicesForUuidAsync(ServiceId, BluetoothCacheMode.Uncached).AsTask().WaitAsync(limit);
            if (services.Status != GattCommunicationStatus.Success || services.Services.Count == 0)
            {
                return;
            }

            var characteristics = await services.Services[0].GetCharacteristicsForUuidAsync(InfoId, BluetoothCacheMode.Uncached).AsTask().WaitAsync(limit);
            if (characteristics.Status != GattCommunicationStatus.Success || characteristics.Characteristics.Count == 0)
            {
                return;
            }

            var value = await characteristics.Characteristics[0].ReadValueAsync(BluetoothCacheMode.Uncached).AsTask().WaitAsync(limit);
            if (value.Status != GattCommunicationStatus.Success)
            {
                return;
            }

            CryptographicBuffer.CopyToByteArray(value.Value, out byte[] data);
            if (TryNote(data, localName, address, addressType, out pending))
            {
                NoteHeard(address);
            }
        }
        catch (Exception)
        {
        }
        finally
        {
            device?.Dispose();
            lock (reading)
            {
                reading.Remove(address);
            }
        }

        if (pending is not null)
        {
            await WriteFind(new Radio(address, addressType), pending);
        }
    }

    /// Tells Lock when away how strong a known Nexus device's advertisement was.
    void ReportSignal(BluetoothLEAdvertisementReceivedEventArgs args)
    {
        if (OnSignal is null || args.RawSignalStrengthInDBm is not (< 0 and > -127))
        {
            return;
        }

        Guid? owner = null;
        lock (radiosGate)
        {
            foreach (var radio in radios)
            {
                if (radio.Value.Address == args.BluetoothAddress)
                {
                    owner = radio.Key;
                    break;
                }
            }
        }

        owner ??= SignalOwner?.Invoke(args.BluetoothAddress);
        if (owner is Guid id)
        {
            OnSignal.Invoke(id, args.RawSignalStrengthInDBm);
        }
    }

    readonly Dictionary<Guid, string> names = new();
    readonly Dictionary<ulong, DateTimeOffset> heard = new();
    // A Mac or an iPhone advertises only the service, and its details come from a Bluetooth read. It is read
    // again once this is over, so with a burst every 20 seconds a read lands within 40 seconds, inside the
    // core's 45. Android puts the details into the advertisement itself and is never read.
    static readonly TimeSpan HeardFor = TimeSpan.FromSeconds(30);

    void NoteHeard(ulong address)
    {
        lock (heard)
        {
            heard[address] = DateTimeOffset.UtcNow;
        }
    }

    bool RecentlyHeard(ulong address)
    {
        lock (heard)
        {
            return heard.TryGetValue(address, out var at) && DateTimeOffset.UtcNow - at < HeardFor;
        }
    }

    /// A phone with Nexus in the background sends the short scan response, and its name does not fit.
    /// The last name it sent is kept. An empty name leaves the one the device list already has.
    string KnownName(Guid id, string? sent)
    {
        lock (names)
        {
            if (!string.IsNullOrWhiteSpace(sent))
            {
                names[id] = sent;
                return sent;
            }

            return names.TryGetValue(id, out var known) ? known : "";
        }
    }

    bool TryNote(byte[] data, string localName, ulong address, BluetoothAddressType addressType, out byte[]? pending)
    {
        pending = null;
        if (data.Length >= 2 && data[0] == 2 && data[1] is >= 1 and <= 5)
        {
            if (data.Length < 21)
            {
                return false;
            }

            var count = data[20];
            var body = 21 + count * 4;
            if (count > 8 || data.Length < body)
            {
                return false;
            }

            var id = client.ResolvePresence(Guid.Parse(Convert.ToHexString(data.AsSpan(2, 16))));
            if (id == deviceId)
            {
                return true;
            }

            noted = id;

            pending = Remember(id, address, addressType);

            var hosts = new List<string>();
            for (var index = 0; index < count; index++)
            {
                var offset = 21 + index * 4;
                hosts.Add($"{data[offset]}.{data[offset + 1]}.{data[offset + 2]}.{data[offset + 3]}");
            }

            var name = KnownName(id, data.Length > body
                ? System.Text.Encoding.UTF8.GetString(data, body, data.Length - body)
                : localName);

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

        if (data.Length < 17)
        {
            return false;
        }

        var legacyId = client.ResolvePresence(Guid.Parse(Convert.ToHexString(data.AsSpan(1, 16))));
        if (legacyId == deviceId)
        {
            return true;
        }

        noted = legacyId;

        pending = Remember(legacyId, address, addressType);

        var legacyName = KnownName(legacyId, data.Length > 17
            ? System.Text.Encoding.UTF8.GetString(data, 17, data.Length - 17)
            : localName);

        try
        {
            client.NoteNearby(legacyId, legacyName, PlatformName(data[0]), "");
        }
        catch (NexusException)
        {
        }

        return true;
    }

    /// The rotating id from the core, read fresh for every answer, so it follows the core's rotation.
    Guid Presence()
    {
        try
        {
            return client.PresenceId();
        }
        catch (NexusException)
        {
            return fallbackPresence;
        }
    }

    byte[] Payload()
    {
        var name = System.Text.Encoding.UTF8.GetBytes(deviceName);
        var ips = LocalIPv4();
        var payload = new byte[21 + ips.Count * 4 + name.Length];
        payload[0] = 2;
        payload[1] = Platform;
        Convert.FromHexString(Presence().ToString("N")).CopyTo(payload, 2);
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

    static BluetoothAddressType AddressType(BluetoothLEAdvertisementReceivedEventArgs args)
    {
        if (OperatingSystem.IsWindowsVersionAtLeast(10, 0, 19041))
        {
            return args.BluetoothAddressType;
        }

        return BluetoothAddressType.Public;
    }

    byte[]? Remember(Guid id, ulong address, BluetoothAddressType addressType)
    {
        if (address == 0)
        {
            return null;
        }

        lock (radiosGate)
        {
            radios[id] = new Radio(address, addressType);
            pendingFind.Remove(id, out var packet);
            return packet;
        }
    }

    readonly record struct Radio(ulong Address, BluetoothAddressType Type);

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
