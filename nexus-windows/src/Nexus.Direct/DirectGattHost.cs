using System.Threading.Channels;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Security.Cryptography;

namespace Nexus.Direct;

/// The Wi-Fi group owner can be a BLE central even when Windows cannot advertise.
public static class DirectGattHost
{
    static readonly Guid Service = new("E7584E58-5553-426C-4500-4E6578757305");
    internal static readonly Guid Exchange = new("E7584E58-5553-426C-4500-4E6578757306");

    // macOS can keep only the regular Nexus service in the advertisement while
    // exposing Direct through GATT on that same peripheral.
    static readonly Guid Nearby = new("E7584E58-5553-426C-4500-4E6578757301");

    public static bool AdvertisesNexus(BluetoothLEAdvertisement ad) => Contains(ad, Service) || Contains(ad, Nearby);

    static bool Contains(BluetoothLEAdvertisement ad, Guid uuid)
    {
        if (ad.ServiceUuids.Contains(uuid)) return true;
        foreach (var section in ad.DataSections)
        {
            if (section.DataType is not (0x06 or 0x07)) continue;
            CryptographicBuffer.CopyToByteArray(section.Data, out var bytes);
            for (var i = 0; i + 16 <= bytes.Length; i += 16)
            {
                if (new Guid(bytes.AsSpan(i, 16)) == uuid) return true;
            }
        }
        return false;
    }

    public static async Task<DirectHotspot> AcceptAsync(NexusClient core, Guid peer, CancellationToken cancel, bool userInitiated = false, Action? accepted = null)
    {
        var candidates = Channel.CreateBounded<BluetoothLEAdvertisementReceivedEventArgs>(16);
        var watcher = new BluetoothLEAdvertisementWatcher { ScanningMode = BluetoothLEScanningMode.Active };
        watcher.Received += (_, e) =>
        {
            if (AdvertisesNexus(e.Advertisement)) candidates.Writer.TryWrite(e);
        };
        watcher.Stopped += (_, e) => candidates.Writer.TryComplete(new InvalidOperationException($"BLE scan: {e.Error}"));
        watcher.Start();
        try
        {
            await foreach (var ad in candidates.Reader.ReadAllAsync(cancel))
            {
                cancel.ThrowIfCancellationRequested();
                using var device = await BluetoothLEDevice.FromBluetoothAddressAsync(ad.BluetoothAddress, ad.BluetoothAddressType).AsTask(cancel);
                if (device == null) continue;
                var hotspot = await ConnectAsync(core, peer, device, cancel, userInitiated, accepted);
                if (hotspot != null) return hotspot;
            }
            throw new InvalidOperationException("BLE scan stopped");
        }
        finally { watcher.Stop(); }
    }

    public static async Task<DirectHotspot?> ConnectAsync(NexusClient core, Guid peer, BluetoothLEDevice device, CancellationToken cancel, bool userInitiated, Action? accepted)
    {
        var platform = core.Trusted().FirstOrDefault(d => d.Id == peer && d.Trust == NexusTrust.Trusted).Platform;
        var windows = platform == "windows";
        if (windows && !userInitiated) return null;
        var serviceId = windows ? Nearby : Service;
        const BluetoothCacheMode fresh = BluetoothCacheMode.Uncached;
        // A live presence link can answer from its service table immediately.
        // Only the table is cacheable. Presence and proof values are always read live.
        var mode = device.ConnectionStatus == BluetoothConnectionStatus.Connected ? BluetoothCacheMode.Cached : fresh;
        var services = await device.GetGattServicesForUuidAsync(serviceId, mode).AsTask(cancel);
        if (mode != fresh && (services.Status != GattCommunicationStatus.Success || services.Services.Count == 0))
        {
            mode = fresh;
            services = await device.GetGattServicesForUuidAsync(serviceId, mode).AsTask(cancel);
        }
        // BlueZ can be busy with another connection even just after sending presence.
        // Retry only discovery, before any probe or consent request reaches the peer.
        if (userInitiated && platform == "linux" &&
            services.Status is GattCommunicationStatus.Unreachable or GattCommunicationStatus.ProtocolError)
        {
            foreach (var opened in services.Services) opened.Dispose();
            await Task.Delay(1500, cancel);
            services = await device.GetGattServicesForUuidAsync(serviceId, fresh).AsTask(cancel);
        }
        if (services.Status != GattCommunicationStatus.Success || services.Services.Count == 0) return null;
        try
        {
            var service = services.Services[0];
            await service.OpenAsync(GattSharingMode.SharedReadAndWrite).AsTask(cancel);
            var chars = await service.GetCharacteristicsForUuidAsync(Exchange, mode).AsTask(cancel);
            if (chars.Status != GattCommunicationStatus.Success || chars.Characteristics.Count == 0)
                throw new InvalidOperationException($"GATT characteristic: {chars.Status}");
            var channel = chars.Characteristics[0];
            var sighting = await channel.ReadValueAsync(fresh).AsTask(cancel);
            if (sighting.Status != GattCommunicationStatus.Success || sighting.Value.Length != 16) return null;
            CryptographicBuffer.CopyToByteArray(sighting.Value, out var bytes);
            var seen = new Guid(bytes, bigEndian: true);
            if (core.ResolvePresence(seen) != peer) return null;
            var name = System.Text.Encoding.UTF8.GetBytes(core.Identity().Name);
            var probe = new byte[] { userInitiated ? (byte)0x11 : (byte)0x10 };
            await WriteAsync(channel, [.. probe, .. core.PresenceId().ToByteArray(bigEndian: true), .. name.Take(windows ? 0 : 48)], cancel);
            var answer = await ReadAsync(channel, cancel);
            if (answer.Length != 1) throw new InvalidOperationException();
            if (answer[0] != 0) accepted?.Invoke();
            if (answer[0] is 2 or 3 && seen == peer && (userInitiated || answer[0] == 3))
                peer = await PairLoopAsync(core, seen, answer[0] == 2, channel, cancel);
            else if (answer[0] != 1 || seen == peer)
                throw new InvalidOperationException("Direct declined");

            if (core.Devices().Any(d => d.Id == peer && d.Lan)) throw new InvalidOperationException();
            var (attempt, packet) = core.BeginDirectHost(peer);
            try
            {
                for (var round = 0; round < 2; round++)
                {
                    await WriteAsync(channel, packet, cancel);
                    var input = await ReadAsync(channel, cancel);
                    while (input is [0x12])
                    {
                        await Task.Delay(300, cancel);
                        input = await ReadAsync(channel, cancel);
                    }
                    packet = core.DirectStep(attempt, input);
                }
                var (ssid, password) = core.DirectCredentials(attempt);
                var hotspot = await DirectHotspot.StartAsync(ssid, password, cancel);
                try
                {
                    hotspot.Attempt = attempt;
                    hotspot.Peer = peer;
                    if (windows)
                    {
                        // Keep both writes within the minimum ATT payload.
                        await WriteAsync(channel, [6, .. hotspot.Address], cancel);
                        await WriteAsync(channel, packet, cancel);
                    }
                    else await WriteAsync(channel, [.. packet, .. hotspot.Address], cancel);
                    attempt = Guid.Empty;
                    return hotspot;
                }
                catch
                {
                    await hotspot.DisposeAsync();
                    throw;
                }
            }
            finally { if (attempt != Guid.Empty) core.CancelDirect(attempt); }
        }
        finally
        {
            foreach (var service in services.Services) service.Dispose();
        }
    }

    /// Manual pairing (0x17) or trusted-only presence refresh (0x18) as the BLE central.
    public static async Task<Guid> PairAsync(NexusClient core, Guid peer, BluetoothLEDevice device, CancellationToken cancel, bool refresh = false)
    {
        const BluetoothCacheMode fresh = BluetoothCacheMode.Uncached;
        var services = await device.GetGattServicesForUuidAsync(Service, fresh).AsTask(cancel);
        if (services.Status != GattCommunicationStatus.Success || services.Services.Count == 0)
            services = await device.GetGattServicesForUuidAsync(Nearby, fresh).AsTask(cancel);
        if (services.Status != GattCommunicationStatus.Success || services.Services.Count == 0)
            throw new InvalidOperationException("pairing service");
        try
        {
            var service = services.Services[0];
            await service.OpenAsync(GattSharingMode.SharedReadAndWrite).AsTask(cancel);
            var chars = await service.GetCharacteristicsForUuidAsync(Exchange, fresh).AsTask(cancel);
            if (chars.Status != GattCommunicationStatus.Success || chars.Characteristics.Count == 0)
                throw new InvalidOperationException("pairing characteristic");
            var channel = chars.Characteristics[0];
            var sighting = await channel.ReadValueAsync(fresh).AsTask(cancel);
            if (sighting.Status != GattCommunicationStatus.Success || sighting.Value.Length != 16)
                throw new InvalidOperationException("pairing presence");
            CryptographicBuffer.CopyToByteArray(sighting.Value, out var bytes);
            var seen = new Guid(bytes, bigEndian: true);
            if (seen != peer && core.ResolvePresence(seen) != peer) throw new InvalidOperationException("pairing device");
            if (core.ResolvePresence(seen) != seen) throw new InvalidOperationException("pairing known");
            var probe = new byte[17];
            probe[0] = refresh ? (byte)0x18 : (byte)0x17;
            core.PresenceId().ToByteArray(bigEndian: true).CopyTo(probe, 1);
            await WriteAsync(channel, probe, cancel);
            var answer = await ReadAsync(channel, cancel);
            if (answer.Length != 1 || answer[0] != 0x02) throw new InvalidOperationException("pairing declined");
            return await PairLoopAsync(core, seen, true, channel, cancel, refresh);
        }
        finally
        {
            foreach (var service in services.Services) service.Dispose();
        }
    }

    static async Task<byte[]> ReadAsync(GattCharacteristic channel, CancellationToken cancel)
    {
        var value = await channel.ReadValueAsync(BluetoothCacheMode.Uncached).AsTask(cancel);
        if (value.Status != GattCommunicationStatus.Success) throw new InvalidOperationException();
        CryptographicBuffer.CopyToByteArray(value.Value, out var bytes);
        return bytes;
    }

    static async Task<Guid> PairLoopAsync(NexusClient core, Guid seen, bool outgoing, GattCharacteristic channel, CancellationToken cancel, bool refresh = false)
    {
        using var session = channel.Service.Session;
        var attempt = core.BeginDirectPair(seen, outgoing, refresh);
        try
        {
            byte[] input = [];
            Guid peer = Guid.Empty;
            bool remoteDone = false;
            while (true)
            {
                cancel.ThrowIfCancellationRequested();
                byte[] output = [];
                // ATT write opcode, handle and the 0x20 frame marker take four bytes.
                if (peer == Guid.Empty) (output, peer) = core.PairDirect(attempt, input, session.MaxPduSize - 4);
                if (remoteDone && peer != Guid.Empty) return peer;
                await WriteAsync(channel, [0x20, .. output], cancel);
                var reply = await ReadAsync(channel, cancel);
                remoteDone = reply is [0x21];
                if (!remoteDone && (reply.Length == 0 || reply[0] != 0x20)) throw new InvalidOperationException();
                input = reply[1..];
                if (peer != Guid.Empty && input.Length > 0) throw new InvalidOperationException();
                if (output.Length == 0 && input.Length == 0) await Task.Delay(100, cancel);
            }
        }
        finally { core.CancelDirect(attempt); }
    }

    static async Task WriteAsync(GattCharacteristic channel, byte[] packet, CancellationToken cancel)
    {
        var result = await channel.WriteValueWithResultAsync(CryptographicBuffer.CreateFromByteArray(packet),
            GattWriteOption.WriteWithResponse).AsTask(cancel);
        if (result.Status != GattCommunicationStatus.Success)
            throw new InvalidOperationException($"GATT write: {result.Status} ({result.ProtocolError})");
    }
}
