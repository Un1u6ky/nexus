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
    /// Send presence and receive Find notifications over the same Mac or iPhone connection.
    public static readonly Guid LinkId = Guid.Parse("E7584E58-5553-426C-4500-4E6578757304");
    const ushort CompanyId = 0x4E58;
    const byte Platform = 2;

    readonly NexusClient client;
    readonly HashSet<ulong> reading = new();
    readonly HashSet<ulong> pairing = new();
    /// What the last read of a device gave (a Mac, an iPhone): its address type, name, and the payload.
    readonly Dictionary<ulong, (BluetoothAddressType Type, string Name, byte[] Data)> readKnown = new();
    readonly Dictionary<ulong, DateTimeOffset> lastGatt = new();
    readonly object radiosGate = new();
    readonly Dictionary<Guid, Radio> radios = new();
    readonly Dictionary<Guid, byte[]> pendingFind = new();
    readonly Dictionary<Guid, (byte[] Packet, long Until)> pendingQuiet = new();
    readonly FindWrites findWrites = new();
    readonly HashSet<string> findSessions = new();
    readonly Dictionary<ulong, ConnectedRadio> links = new();
    // Borrowed from ReadAsync. That loop owns the service and its lifetime.
    readonly Dictionary<ulong, GattCharacteristic> macFind = new();
    readonly SemaphoreSlim writeGate = new(1, 1);
    BluetoothLEAdvertisementWatcher? watcher;
    public Nexus.Direct.DirectReceiver? DirectReceiver { get; set; }
    GattServiceProvider? provider;
    GattLocalCharacteristic? infoCharacteristic;
    GattLocalCharacteristic? findCharacteristic;
    GattLocalCharacteristic? linkCharacteristic;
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

    static readonly TimeSpan QuietFor = TimeSpan.FromMinutes(2);

    // Keep the latest quiet state until this phone receives it, across address changes and a short loss of range.
    public void SendQuiet(Guid id, byte[] packet)
    {
        Radio radio;
        lock (radiosGate)
        {
            pendingQuiet[id] = (packet, Environment.TickCount64 + (long)QuietFor.TotalMilliseconds);
            if (!radios.TryGetValue(id, out radio))
            {
                Interlocked.Exchange(ref scanUntil, Environment.TickCount64 + (long)SearchFor.TotalMilliseconds);
                return;
            }
        }
        _ = DeliverQuiet(radio, id, packet);
    }

    public void ClearQuiet()
    {
        lock (radiosGate) pendingQuiet.Clear();
    }

    async Task DeliverQuiet(Radio radio, Guid id, byte[] packet)
    {
        await writeGate.WaitAsync();
        using var quiet = Quiet();
        try
        {
            lock (radiosGate)
            {
                if (!pendingQuiet.TryGetValue(id, out var queued) || queued.Packet != packet) return;
                if (queued.Until < Environment.TickCount64)
                {
                    pendingQuiet.Remove(id);
                    return;
                }
            }
            var sent = await TryWriteFind(radio, packet);
            lock (radiosGate)
            {
                if (pendingQuiet.TryGetValue(id, out var latest) && latest.Packet == packet)
                {
                    if (sent) pendingQuiet.Remove(id);
                    else Interlocked.Exchange(ref scanUntil, Environment.TickCount64 + (long)SearchFor.TotalMilliseconds);
                }
            }
        }
        finally
        {
            writeGate.Release();
        }
    }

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

        _ = WriteFind(radio, packet, id);
    }

    public BluetoothNearby(NexusClient client)
    {
        this.client = client;
    }

    public async Task<Guid> PairAsync(Guid id, CancellationToken cancel, bool refresh = false)
    {
        Radio radio;
        lock (radiosGate)
        {
            if (!radios.TryGetValue(id, out radio)) throw new InvalidOperationException();
            if (!pairing.Add(radio.Address)) throw new InvalidOperationException();
        }
        try
        {
            using var quiet = Quiet();
            using var device = await BluetoothLEDevice.FromBluetoothAddressAsync(radio.Address, radio.Type).AsTask(cancel);
            if (device == null) throw new InvalidOperationException();
            var peer = await Nexus.Direct.DirectGattHost.PairAsync(client, id, device, cancel, refresh);
            lock (radiosGate) radios[peer] = radio;
            return peer;
        }
        finally
        {
            lock (radiosGate) pairing.Remove(radio.Address);
        }
    }

    public async Task<Nexus.Direct.DirectHotspot> PrepareDirectAsync(Guid id, bool manual, CancellationToken cancel, Action accepted)
    {
        Radio radio;
        lock (radiosGate)
        {
            if (!radios.TryGetValue(id, out radio)) throw new InvalidOperationException();
        }
        // Use the address from the ordinary scan. A second watcher keeps this
        // adapter from answering the Mac, especially during the pairing prompt.
        using var quiet = Quiet();
        using var device = await BluetoothLEDevice.FromBluetoothAddressAsync(radio.Address, radio.Type).AsTask(cancel);
        if (device == null) throw new InvalidOperationException();
        return await Nexus.Direct.DirectGattHost.ConnectAsync(client, id, device, cancel, manual, accepted)
            ?? throw new InvalidOperationException();
    }

    public void Start(Guid id, string name)
    {
        deviceId = id;
        deviceName = name;
        watcher = new BluetoothLEAdvertisementWatcher { ScanningMode = BluetoothLEScanningMode.Active };
        watcher.Received += OnReceived;
        scanCancel = new CancellationTokenSource();
        // Give a nearby Mac time to finish registering GATT on simultaneous launch.
        Interlocked.Exchange(ref scanUntil, Environment.TickCount64 + (long)SearchFor.TotalMilliseconds);
        _ = ScanCycle(scanCancel.Token);
    }

    // While this PC scans, its Bluetooth service does not answer: a Mac or a phone that connects to ring it
    // waits until the scan stops, and reads of other devices time out the same way. So scan in short bursts:
    // Linux rotates two advertisements and can go silent while connected. Listen more often
    // while it is nearby, still leaving gaps for incoming connections.
    readonly ScanSchedule scans = new();
    static readonly TimeSpan SearchFor = TimeSpan.FromSeconds(20);
    static readonly TimeSpan AdvertiseEvery = TimeSpan.FromSeconds(30);
    CancellationTokenSource? scanCancel;
    int busy;
    int pauseAdvertising;
    long scanUntil;

    async Task ScanCycle(CancellationToken stop)
    {
        // A Mac needs to learn the peripheral id of this PC before the PC
        // opens its own link. Windows may use different addresses in each role.
        await PublishAsync(stop);
        await Delay(ScanSchedule.Burst, stop);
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
                    bool linked;
                    lock (radiosGate) linked = macFind.Count != 0;
                    if (!linked && Volatile.Read(ref pauseAdvertising) == 0) Advertise(true);
                }

                if (scans.Due(now, searching))
                {
                    SetScanning(true);
                    await Delay(ScanSchedule.Burst, stop);
                    // Only the scan cycle starts the watcher. If Quiet stopped it,
                    // retry after the radio is free instead of waiting a whole cycle.
                    var stillScanning = SetScanning(false);
                    scans.Finish(now, stillScanning);
                    if (stop.IsCancellationRequested) return;
                    ReadKnownAgain();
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

    // Returns whether the watcher was running before the change.
    bool SetScanning(bool on)
    {
        var current = watcher;
        if (current is null)
        {
            return false;
        }

        try
        {
            var running = current.Status == BluetoothLEAdvertisementWatcherStatus.Started;
            if (on && !running && Volatile.Read(ref busy) == 0)
            {
                current.Start();
                if (Volatile.Read(ref busy) != 0) current.Stop();
            }
            else if (!on && running)
            {
                current.Stop();
            }
            return running;
        }
        catch (Exception exception)
        {
            Report($"Bluetooth scan failed: {exception.Message}");
            return false;
        }
    }

    /// Stops the scan while a read or write of our own runs. The cycle starts it again afterwards.
    IDisposable Quiet(bool pauseService = true)
    {
        Interlocked.Increment(ref busy);
        // Keep the address stable for the whole Mac link, including Direct
        // negotiation and reads from other nearby devices.
        lock (radiosGate) pauseService &= macFind.Count == 0;
        if (pauseService && Interlocked.Increment(ref pauseAdvertising) == 1)
        {
            Advertise(false);
        }

        SetScanning(false);
        return new Release(() =>
        {
            Interlocked.Decrement(ref busy);
            if (pauseService && Interlocked.Decrement(ref pauseAdvertising) == 0 && scanCancel?.IsCancellationRequested == false)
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
                current.StartAdvertising(new GattServiceProviderAdvertisingParameters
                {
                    IsConnectable = true,
                    IsDiscoverable = true,
                });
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
        // The info characteristic builds its value on each read, so the new name goes out with no new service.
        // Publishing again left the old service in the GATT table next to the new one: an iPhone read the first,
        // got "handle is invalid", and never showed this PC over BLE.
        deviceId = id;
        deviceName = name;
    }

    public void Dispose()
    {
        scanCancel?.Cancel();
        watcher?.Stop();
        Advertise(false);
        if (infoCharacteristic is not null)
        {
            infoCharacteristic.ReadRequested -= OnInfoRead;
        }

        if (findCharacteristic is not null)
        {
            findCharacteristic.WriteRequested -= OnFindWrite;
        }
        if (linkCharacteristic is not null)
        {
            linkCharacteristic.WriteRequested -= OnLinkWrite;
        }

        List<LinkedPhone> phones;
        lock (linkedPhones)
        {
            phones = linkedPhones.Values.ToList();
            linkedPhones.Clear();
        }

        foreach (var phone in phones)
        {
            phone.Dispose();
        }

        watcher = null;
        provider = null;
        infoCharacteristic = null;
        findCharacteristic = null;
        linkCharacteristic = null;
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

    async Task PublishAsync(CancellationToken stop)
    {
        if (provider is not null)
        {
            return;
        }

        try
        {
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
            if (stop.IsCancellationRequested) return;
            if (DirectReceiver is { } receiver)
            {
                try { await receiver.PublishAsync(created.ServiceProvider.Service); }
                catch (Exception) { /* Keep presence and Find available on limited adapters. */ }
            }
            if (stop.IsCancellationRequested) return;
            try
            {
                var link = await created.ServiceProvider.Service.CreateCharacteristicAsync(LinkId, find);
                if (!stop.IsCancellationRequested && link.Characteristic is { } characteristic)
                {
                    linkCharacteristic = characteristic;
                    characteristic.WriteRequested += OnLinkWrite;
                }
            }
            catch (Exception) { /* Link is optional. Keep Info, Find and Direct available. */ }
            if (stop.IsCancellationRequested) return;
            provider = created.ServiceProvider;
            if (Volatile.Read(ref pauseAdvertising) == 0) Advertise(true);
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

    async void OnLinkWrite(GattLocalCharacteristic sender, GattWriteRequestedEventArgs args)
    {
        var deferral = args.GetDeferral();
        try
        {
            var request = await args.GetRequestAsync();
            if (request is null) return;
            var origin = args.Session.DeviceId.Id;
            var offset = request.Offset;
            CryptographicBuffer.CopyToByteArray(request.Value, out byte[] data);
            request.Respond();
            if (offset != 0 || scanCancel is not { IsCancellationRequested: false } running ||
                LinuxPresence.Resolve(data, client.ResolvePresence) is not Guid peer || peer == deviceId) return;

            // The link can close before FromIdAsync completes. The record is already valid.
            scans.HeardLinux(Environment.TickCount64);
            var port = (ushort)((data[18] << 8) | data[19]);
            client.NoteNearbyAt(peer, KnownName(peer, ""), "linux", "", "", port, NearbySource.Bluetooth);

            // Keep the advertised address for Direct. The central may use a different address.
            Radio radio;
            lock (radiosGate) radios.TryGetValue(peer, out radio);
            if (radio.Address == 0)
            {
                using var device = await BluetoothLEDevice.FromIdAsync(origin).AsTask(running.Token)
                    .WaitAsync(TimeSpan.FromSeconds(3), running.Token);
                if (device is null || device.BluetoothAddress == 0) return;
                lock (radiosGate)
                {
                    if (!radios.TryGetValue(peer, out radio))
                        radios[peer] = radio = new Radio(device.BluetoothAddress, device.BluetoothAddressType);
                }
            }
            if (running.IsCancellationRequested) return;
            NoteHeard(radio.Address);
            lock (readKnown) readKnown[radio.Address] = (radio.Type, "", data);
        }
        catch (Exception) { /* A short-lived incoming link may already be closed. */ }
        finally { deferral.Complete(); }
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

    async Task WriteFind(Radio radio, byte[] packet, Guid? target = null)
    {
        await writeGate.WaitAsync();
        using var quiet = Quiet();
        try
        {
            if (target is Guid id)
            {
                lock (radiosGate)
                {
                    if (pendingFind.GetValueOrDefault(id) != packet) return;
                }
            }

            var sent = await TryWriteFind(radio, packet);
            if (sent && target is Guid peer)
            {
                lock (radiosGate)
                {
                    if (pendingFind.GetValueOrDefault(peer) == packet) pendingFind.Remove(peer);
                }
            }
            if (!sent)
            {
                // Phones and Macs change their address now and then. Search for the device again.
                Interlocked.Exchange(ref scanUntil, Environment.TickCount64 + (long)SearchFor.TotalMilliseconds);
            }
        }
        finally
        {
            writeGate.Release();
        }
    }

    async Task<bool> TryWriteFind(Radio radio, byte[] packet)
    {
        GattCharacteristic? mac;
        ConnectedRadio? link;
        lock (radiosGate)
        {
            macFind.TryGetValue(radio.Address, out mac);
            links.TryGetValue(radio.Address, out link);
        }

        if (mac != null && await SendFind(mac, packet)) return true;

        if (link is not null && link.Device.ConnectionStatus == BluetoothConnectionStatus.Connected)
        {
            if (await SendFind(link.Characteristic, packet))
            {
                return true;
            }

            ForgetLink(radio.Address);
        }

        for (var attempt = 0; attempt < 3; attempt++)
        {
            if (await WriteFindOnce(radio, packet))
            {
                return true;
            }

            await Task.Delay(400);
        }

        return false;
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
            // Linked already (a locked iPhone whose notifications Windows reads): its services come from the cache,
            // as a fresh search on that link timed out. Otherwise a fresh search, as before.
            var mode = device.ConnectionStatus == BluetoothConnectionStatus.Connected ? BluetoothCacheMode.Cached : BluetoothCacheMode.Uncached;
            for (var attempt = 0; attempt < 3; attempt++)
            {
                services = await device.GetGattServicesForUuidAsync(ServiceId, mode).AsTask().WaitAsync(TimeSpan.FromSeconds(10));
                if (services.Status == GattCommunicationStatus.Success && services.Services.Count > 0)
                {
                    break;
                }

                mode = BluetoothCacheMode.Uncached;
                await Task.Delay(300);
            }

            if (services is null || services.Status != GattCommunicationStatus.Success || services.Services.Count == 0)
            {
                return false;
            }

            await OpenShared(services.Services[0], TimeSpan.FromSeconds(10));
            var characteristics = await services.Services[0].GetCharacteristicsForUuidAsync(FindId, mode).AsTask().WaitAsync(TimeSpan.FromSeconds(10));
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
                if (PlatformCode(data) == LinuxPlatform)
                {
                    scans.HeardLinux(Environment.TickCount64);
                    lock (readKnown) readKnown[args.BluetoothAddress] = (addressType, args.Advertisement.LocalName, data);
                }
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

        if (!Nexus.Direct.DirectGattHost.AdvertisesNexus(args.Advertisement))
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

        StartRead(args.BluetoothAddress, AddressType(args), args.Advertisement.LocalName);
    }

    void StartRead(ulong address, BluetoothAddressType type, string name)
    {
        if (IsPairing(address)) return;
        lock (lastGatt)
        {
            if (lastGatt.TryGetValue(address, out var seen) && DateTimeOffset.UtcNow - seen < TimeSpan.FromSeconds(4))
            {
                return;
            }

            lastGatt[address] = DateTimeOffset.UtcNow;
        }

        lock (reading)
        {
            if (!reading.Add(address))
            {
                return;
            }
        }

        _ = ReadAsync(address, type, name);
    }

    async Task ReadAsync(ulong address, BluetoothAddressType addressType, string localName)
    {
        BluetoothLEDevice? device = null;
        IReadOnlyList<GattDeviceService>? opened = null;
        byte[]? pending = null;
        // Restarting the Windows advertisement can rotate its address. The Mac
        // then sees a second unknown peripheral and tries to connect back.
        var quiet = Quiet(pauseService: false);
        var stop = scanCancel?.Token ?? new CancellationToken(true);
        try
        {
            var limit = TimeSpan.FromSeconds(10);
            device = await BluetoothLEDevice.FromBluetoothAddressAsync(address, addressType).AsTask(stop).WaitAsync(limit, stop);
            if (device is null)
            {
                return;
            }

            // A device already linked here (an iPhone whose notifications Windows reads) never answered a fresh
            // service search while locked: it timed out, and the phone went offline here. Its services are known
            // from that link, so take them from the cache; only the value is read fresh.
            var mode = device.ConnectionStatus == BluetoothConnectionStatus.Connected ? BluetoothCacheMode.Cached : BluetoothCacheMode.Uncached;
            var services = await device.GetGattServicesForUuidAsync(ServiceId, mode).AsTask().WaitAsync(limit);
            if (mode == BluetoothCacheMode.Cached && (services.Status != GattCommunicationStatus.Success || services.Services.Count == 0))
            {
                mode = BluetoothCacheMode.Uncached;
                services = await device.GetGattServicesForUuidAsync(ServiceId, mode).AsTask().WaitAsync(limit);
            }

            if (services.Status != GattCommunicationStatus.Success || services.Services.Count == 0)
            {
                return;
            }

            opened = services.Services;
            await OpenShared(services.Services[0], limit);
            var characteristics = await services.Services[0].GetCharacteristicsForUuidAsync(InfoId, mode).AsTask().WaitAsync(limit);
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
            if (!stop.IsCancellationRequested && TryNote(data, localName, address, addressType, out pending))
            {
                if (PlatformCode(data) == LinuxPlatform) scans.HeardLinux(Environment.TickCount64);
                NoteHeard(address);
                lock (readKnown)
                {
                    readKnown[address] = (addressType, localName, data);
                }
                if (PlatformCode(data) == LinuxPlatform)
                {
                    // Return our rotating id before this link closes. Linux may be unable
                    // to connect to the address Windows uses as a central.
                    var link = await services.Services[0].GetCharacteristicsForUuidAsync(LinkId, mode)
                        .AsTask(stop).WaitAsync(limit, stop);
                    if (link.Status == GattCommunicationStatus.Success && link.Characteristics.Count > 0)
                    {
                        await link.Characteristics[0].WriteValueWithResultAsync(Bytes(Payload(compact: true)),
                            GattWriteOption.WriteWithResponse).AsTask(stop).WaitAsync(limit, stop);
                    }
                }
                else if (PlatformCode(data) == 1)
                {
                    // A Windows peripheral is not visible on every adapter.
                    // Send the rotating id back on this live link even on LAN.
                    // Refresh the properties once per connection. Windows can still cache the
                    // write-only Link from a previous Mac build after Nexus is upgraded.
                    var table = await services.Services[0].GetCharacteristicsAsync(BluetoothCacheMode.Uncached).AsTask(stop).WaitAsync(limit, stop);
                    if (table.Status == GattCommunicationStatus.Success &&
                        table.Characteristics.FirstOrDefault(c => c.Uuid == LinkId) is { } link)
                    {
                        // Keep this service alive between polls. Releasing it on
                        // each read forces Windows to rediscover the peripheral,
                        // which can take longer than a sighting lives.
                        var info = table.Characteristics.FirstOrDefault(c => c.Uuid == InfoId) ?? characteristics.Characteristics[0];
                        var find = table.Characteristics.FirstOrDefault(c => c.Uuid == FindId);
                        var pieces = new LinkFind();
                        void Notified(GattCharacteristic _, GattValueChangedEventArgs args) => OnLinkNotified(pieces, args);
                        bool notify = link.CharacteristicProperties.HasFlag(GattCharacteristicProperties.Notify);
                        using var session = services.Services[0].Session;
                        if (session.CanMaintainConnection) session.MaintainConnection = true;
                        try
                        {
                            if (find != null) lock (radiosGate) macFind[address] = find;
                            if (notify) link.ValueChanged += Notified;
                            bool subscribed = false;
                            while (!stop.IsCancellationRequested)
                            {
                                if (notify && !subscribed)
                                {
                                    try
                                    {
                                        var result = await link.WriteClientCharacteristicConfigurationDescriptorWithResultAsync(
                                            GattClientCharacteristicConfigurationDescriptorValue.Notify).AsTask(stop).WaitAsync(limit, stop);
                                        subscribed = result.Status == GattCommunicationStatus.Success;
                                    }
                                    catch (Exception) when (!stop.IsCancellationRequested)
                                    {
                                        // Keep sending presence even if this adapter cannot subscribe.
                                    }
                                }
                                var reply = await link.WriteValueWithResultAsync(Bytes(Payload()),
                                    GattWriteOption.WriteWithResponse).AsTask(stop).WaitAsync(limit, stop);
                                if (reply.Status != GattCommunicationStatus.Success) break;
                                quiet.Dispose();
                                if (pending != null)
                                {
                                    _ = WriteFind(new Radio(address, addressType), pending);
                                    pending = null;
                                }
                                await Task.Delay(TimeSpan.FromSeconds(12), stop);
                                while (IsPairing(address)) await Task.Delay(500, stop);
                                quiet = Quiet(pauseService: false);
                                var fresh = await info.ReadValueAsync(BluetoothCacheMode.Uncached).AsTask(stop).WaitAsync(limit, stop);
                                if (fresh.Status != GattCommunicationStatus.Success) break;
                                CryptographicBuffer.CopyToByteArray(fresh.Value, out var next);
                                if (PlatformCode(next) != 1 || !TryNote(next, localName, address, addressType, out pending)) break;
                                NoteHeard(address);
                                lock (readKnown) readKnown[address] = (addressType, localName, next);
                            }
                        }
                        finally
                        {
                            lock (radiosGate) macFind.Remove(address);
                            if (notify) link.ValueChanged -= Notified;
                            if (session.CanMaintainConnection) session.MaintainConnection = false;
                            if (!stop.IsCancellationRequested)
                                Interlocked.Exchange(ref scanUntil, Environment.TickCount64 + (long)SearchFor.TotalMilliseconds);
                        }
                    }
                }
            }
        }
        catch (Exception)
        {
        }
        finally
        {
            quiet.Dispose();
            // A service left to the GC stays open, and the link to a phone could not open it.
            foreach (var service in opened ?? [])
            {
                service.Dispose();
            }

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
    // An iPhone advertises only the service, and its details come from a Bluetooth read. It is read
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

    // A locked iPhone advertises only in Apple's background area, which Windows does not read, so it went offline
    // here 45 seconds after the lock and Find device could no longer ring it. Windows keeps a link to it for its
    // notifications (ANCS): while that link is up the phone is near, and the payload it gave last is noted again.
    // No new read: reads keep this PC quiet, and a fresh service search on that link timed out.
    static readonly TimeSpan NoteLinkedEvery = TimeSpan.FromSeconds(15);

    void ReadKnownAgain()
    {
        List<(ulong Address, BluetoothAddressType Type, string Name, byte[] Data)> due = new();
        lock (readKnown)
        {
            foreach (var (address, known) in readKnown)
            {
                if (!HeardWithin(address, NoteLinkedEvery))
                {
                    due.Add((address, known.Type, known.Name, known.Data));
                }
            }
        }

        foreach (var (address, type, name, data) in due)
        {
            if (PlatformCode(data) is 1 or LinuxPlatform)
            {
                // A cache hit cannot renew a desktop sighting. Read its current id
                // even when a scan missed the service advertisement.
                if (!HeardWithin(address, TimeSpan.FromSeconds(90)))
                {
                    lock (readKnown) readKnown.Remove(address);
                    continue;
                }
                StartRead(address, type, name);
            }
            else
            {
                _ = NoteIfLinked(address, type, name, data);
            }
        }

        // Only an iPhone needs the persistent notification link. An Android phone was asked every 20 seconds and never answered: this PC
        // stayed quiet for up to 10 seconds each time, and the phone took a minute to read it over Bluetooth.
        List<(ulong Address, BluetoothAddressType Type)> phones;
        lock (readKnown)
        {
            phones = readKnown
                .Where(entry => PlatformCode(entry.Value.Data) == IosPlatform)
                .Select(entry => (entry.Key, entry.Value.Type))
                .ToList();
        }

        foreach (var (address, type) in phones)
        {
            _ = ShareIfLinked(address, type);
        }
    }

    // An iPhone keeps a PC's Nexus service from an old table: Windows and Ubuntu on one PC share the adapter and
    // its key, not the table. Reading this PC's info or writing its Find failed there with "handle is invalid",
    // so the iPhone never showed this PC over Bluetooth and could not ring it without Wi-Fi. While the iPhone is
    // linked here (for its notifications), this PC writes its info into the phone's own service instead, and
    // subscribes there: the phone sends Find device as notifications on that link.
    sealed class LinkedPhone(BluetoothLEDevice device, GattCharacteristic link) : IDisposable
    {
        public BluetoothLEDevice Device { get; } = device;
        public GattCharacteristic Link { get; } = link;
        public LinkFind Pieces { get; } = new();

        public void Dispose()
        {
            try
            {
                Device.Dispose();
            }
            catch (Exception)
            {
            }
        }
    }

    readonly Dictionary<ulong, LinkedPhone> linkedPhones = new();
    readonly Dictionary<ulong, DateTimeOffset> noLink = new();
    readonly HashSet<ulong> sharing = new();
    /// A phone without the link characteristic (Android, an older Nexus) is asked again after this.
    static readonly TimeSpan NoLinkFor = TimeSpan.FromMinutes(5);

    bool IsPairing(ulong address)
    {
        lock (radiosGate) return pairing.Contains(address);
    }

    async Task ShareIfLinked(ulong address, BluetoothAddressType type)
    {
        if (IsPairing(address)) return;
        lock (linkedPhones)
        {
            if (noLink.TryGetValue(address, out var at) && DateTimeOffset.UtcNow - at < NoLinkFor)
            {
                return;
            }

            if (!sharing.Add(address))
            {
                return;
            }
        }

        LinkedPhone? phone = null;
        try
        {
            var limit = TimeSpan.FromSeconds(10);
            lock (linkedPhones)
            {
                linkedPhones.TryGetValue(address, out phone);
            }

            if (phone is not null && phone.Device.ConnectionStatus != BluetoothConnectionStatus.Connected)
            {
                DropLinked(address, phone);
                phone = null;
            }

            using var quiet = Quiet();
            if (phone is null)
            {
                var device = await BluetoothLEDevice.FromBluetoothAddressAsync(address, type).AsTask().WaitAsync(TimeSpan.FromSeconds(5));
                if (device is null)
                {
                    return;
                }

                if (device.ConnectionStatus != BluetoothConnectionStatus.Connected)
                {
                    device.Dispose();
                    return;
                }

                var link = await LinkCharacteristic(device, limit);
                if (link is null)
                {
                    device.Dispose();
                    lock (linkedPhones)
                    {
                        noLink[address] = DateTimeOffset.UtcNow;
                    }

                    return;
                }

                var created = new LinkedPhone(device, link);
                link.ValueChanged += (_, args) => OnLinkNotified(created.Pieces, args);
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
                    }

                    DropLinked(address, created);
                };
                lock (linkedPhones)
                {
                    linkedPhones[address] = created;
                }

                phone = created;
            }

            // Every time: the phone drops subscriptions when it publishes its service again (a new rotating id).
            var subscribed = await phone.Link.WriteClientCharacteristicConfigurationDescriptorWithResultAsync(
                GattClientCharacteristicConfigurationDescriptorValue.Notify).AsTask().WaitAsync(limit);
            var written = await phone.Link.WriteValueWithResultAsync(Bytes(Payload()), GattWriteOption.WriteWithResponse).AsTask().WaitAsync(limit);
            if (subscribed.Status != GattCommunicationStatus.Success || written.Status != GattCommunicationStatus.Success)
            {
                DropLinked(address, phone);
            }
        }
        catch (Exception)
        {
            if (phone is not null)
            {
                DropLinked(address, phone);
            }
            else
            {
                // A phone that never answered is asked again only after NoLinkFor, as one without the link.
                lock (linkedPhones)
                {
                    noLink[address] = DateTimeOffset.UtcNow;
                }
            }
        }
        finally
        {
            lock (linkedPhones)
            {
                sharing.Remove(address);
            }
        }
    }

    /// The phone's link characteristic, from the cache of the link first (a fresh search on it timed out).
    static async Task<GattCharacteristic?> LinkCharacteristic(BluetoothLEDevice device, TimeSpan limit)
    {
        foreach (var mode in new[] { BluetoothCacheMode.Cached, BluetoothCacheMode.Uncached })
        {
            var services = await device.GetGattServicesForUuidAsync(ServiceId, mode).AsTask().WaitAsync(limit);
            if (services.Status != GattCommunicationStatus.Success)
            {
                continue;
            }

            foreach (var service in services.Services)
            {
                await OpenShared(service, limit);
                var found = await service.GetCharacteristicsForUuidAsync(LinkId, mode).AsTask().WaitAsync(limit);
                if (found.Status == GattCommunicationStatus.Success && found.Characteristics.Count > 0)
                {
                    return found.Characteristics[0];
                }
            }
        }

        return null;
    }

    // A service opened without a sharing mode is held alone: the next read, Find write, or link to the same
    // phone got SharingViolation and then AccessDenied for its characteristics.
    static async Task<GattOpenStatus> OpenShared(GattDeviceService service, TimeSpan limit)
    {
        try
        {
            return await service.OpenAsync(GattSharingMode.SharedReadAndWrite).AsTask().WaitAsync(limit);
        }
        catch (Exception)
        {
            return GattOpenStatus.Unspecified;
        }
    }

    void DropLinked(ulong address, LinkedPhone phone)
    {
        lock (linkedPhones)
        {
            if (linkedPhones.TryGetValue(address, out var current) && ReferenceEquals(current, phone))
            {
                linkedPhones.Remove(address);
            }
        }

        phone.Dispose();
    }

    /// A Find packet from this Mac or iPhone subscription, in pieces.
    void OnLinkNotified(LinkFind pieces, GattValueChangedEventArgs args)
    {
        CryptographicBuffer.CopyToByteArray(args.CharacteristicValue, out byte[] piece);
        byte[]? packet;
        lock (pieces)
        {
            packet = pieces.Add(piece);
        }

        if (packet is not null)
        {
            OnFind?.Invoke(packet);
        }
    }

    async Task NoteIfLinked(ulong address, BluetoothAddressType type, string name, byte[] data)
    {
        try
        {
            using var device = await BluetoothLEDevice.FromBluetoothAddressAsync(address, type).AsTask().WaitAsync(TimeSpan.FromSeconds(5));
            if (device?.ConnectionStatus != BluetoothConnectionStatus.Connected)
            {
                return;
            }

            // The payload names a rotating id. Once the core no longer knows it as a confirmed device, it would
            // list a stranger: wait for a real read instead.
            var offset = data.Length >= 18 && data[0] == 2 ? 2 : 1;
            if (data.Length < offset + 16)
            {
                return;
            }

            var rotating = Guid.Parse(Convert.ToHexString(data.AsSpan(offset, 16)));
            if (client.ResolvePresence(rotating) == rotating)
            {
                return;
            }

            if (TryNote(data, name, address, type, out var pending))
            {
                NoteHeard(address);
                if (pending is not null)
                {
                    await WriteFind(new Radio(address, type), pending);
                }
            }
        }
        catch (Exception)
        {
        }
    }

    bool HeardWithin(ulong address, TimeSpan span)
    {
        lock (heard)
        {
            return heard.TryGetValue(address, out var at) && DateTimeOffset.UtcNow - at < span;
        }
    }

    bool RecentlyHeard(ulong address)
    {
        // Leave one missed scan of margin within the 45-second BLE lifetime.
        // A Mac needs the reply on every normal 20-second scan.
        lock (readKnown)
        {
            if (readKnown.TryGetValue(address, out var known) && PlatformCode(known.Data) is 1 or LinuxPlatform)
                return HeardWithin(address, TimeSpan.FromSeconds(15));
        }
        return HeardWithin(address, HeardFor);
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

    byte[] Payload(bool compact = false)
    {
        var name = compact ? Array.Empty<byte>() : System.Text.Encoding.UTF8.GetBytes(deviceName);
        var ips = compact ? new List<byte[]>() : LocalIPv4();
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

        var radio = new Radio(address, addressType);
        byte[]? packet;
        (byte[] Packet, long Until) quiet;
        lock (radiosGate)
        {
            radios[id] = radio;
            pendingFind.Remove(id, out packet);
            pendingQuiet.TryGetValue(id, out quiet);
        }
        if (quiet.Packet is not null) _ = DeliverQuiet(radio, id, quiet.Packet);
        return packet;
    }

    readonly record struct Radio(ulong Address, BluetoothAddressType Type);

    static IBuffer Bytes(byte[] value) => CryptographicBuffer.CreateFromByteArray(value);

    const byte LinuxPlatform = 3;
    const byte IosPlatform = 4;

    /// The platform code in a Nexus info record, in the current layout and in the legacy one, as TryNote reads it.
    static byte PlatformCode(byte[] data) =>
        data.Length >= 2 && data[0] == 2 && data[1] is >= 1 and <= 5 ? data[1]
        : data.Length > 0 ? data[0] : (byte)0;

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
