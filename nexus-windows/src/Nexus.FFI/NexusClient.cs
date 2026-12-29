using System.Runtime.InteropServices;

namespace Nexus;

public enum NexusTrust
{
    Unknown,
    Trusted,
    Blocked,
}

public enum NearbySource
{
    Lan = 1,
    Bluetooth = 2,
}

public sealed class NexusDevice
{
    public required Guid Id { get; init; }
    public required string Name { get; init; }
    public required string Platform { get; init; }
    public required string Host { get; init; }
    public required ushort Port { get; init; }
    public required string Fingerprint { get; init; }
    public required IReadOnlyList<string> Capabilities { get; init; }
    public required NexusTrust Trust { get; init; }
    public required bool Online { get; init; }
    public required bool Bluetooth { get; init; }
    public required bool Lan { get; init; }
}

/// <summary>Route and measured quality for one device.</summary>
public sealed class NexusConnectionQuality
{
    public required NexusClient.DirectRoute Route { get; init; }
    public required bool Direct { get; init; }
    public required bool Lan { get; init; }
    public required bool Bluetooth { get; init; }
    public required bool Online { get; init; }
    public required bool Session { get; init; }
    public required int RttMs { get; init; }
    public required int Resumes { get; init; }
    public required int ResumeFailures { get; init; }
}

public sealed class NexusTransfer
{
    public required Guid Id { get; init; }
    public required Guid PeerId { get; init; }
    public required string FileName { get; init; }
    public required ulong BytesDone { get; init; }
    public required ulong BytesTotal { get; init; }
    public required ulong SpeedBytesPerSecond { get; init; }
    public required long EtaMilliseconds { get; init; }
}

public abstract record NexusEvent
{
    public sealed record DeviceFound(Guid Id, string Name, string Platform) : NexusEvent;
    public sealed record DeviceLost(Guid Id) : NexusEvent;
    /// Another device asks to pair. Code is the six digits its screen shows too.
    public sealed record PairingRequested(Guid Id, string Name, string Platform, string Fingerprint, string Code) : NexusEvent;
    /// This PC asked to pair: show Code until the pairing completes or is rejected.
    public sealed record PairingCode(Guid Id, string Name, string Platform, string Code) : NexusEvent;
    public sealed record PairingCompleted(Guid Id) : NexusEvent;
    /// A pairing ended without trust. Hide the code.
    public sealed record PairingRejected(Guid Id) : NexusEvent;
    public sealed record TrustChanged(Guid Id, string State) : NexusEvent;
    public sealed record TransferRequested(Guid PeerId, Guid TransferId, string FileName, ulong Bytes) : NexusEvent;
    public sealed record Progress(NexusTransfer Transfer) : NexusEvent;
    /// Paths is where a received transfer was saved, one per top-level file or folder. Empty for a sent one.
    public sealed record Completed(Guid TransferId, string Sha256, string[] Paths) : NexusEvent;
    public sealed record Failed(Guid TransferId, string Message) : NexusEvent;
    public sealed record Cancelled(Guid TransferId) : NexusEvent;
    public sealed record Error(string Message) : NexusEvent;
    public sealed record Clipboard(Guid Id, string Text) : NexusEvent;
    public sealed record ClipboardImage(Guid Id, string Path) : NexusEvent;
    /// Files dragged over with Shared pointer are stored and can be dropped. Paths are the dragged items.
    /// A Find device packet came over the LAN. Open it like one from Bluetooth.
    public sealed record Find(Guid PeerId, byte[] Packet) : NexusEvent;
    public sealed record DragFiles(Guid PeerId, Guid DragId, string[] Paths) : NexusEvent;
    public sealed record DeviceStatusRequested(Guid Id) : NexusEvent;
    public sealed record DeviceStatus(Guid Id, string Model, string SystemName, string BatteryState, int BatteryPercent) : NexusEvent;
    /// A FEATURE_MESSAGE from a trusted device. Feature is the feature name, Json the checked body.
    public sealed record Feature(Guid PeerId, string Name, string Json) : NexusEvent;
    /// Nexus Web: a browser asked for the screen (JSON: start, stop, keyframe, quality, stats).
    public sealed record WebScreen(string Json) : NexusEvent;
    /// Nexus Web: a browser sent validated remote input (JSON).
    public sealed record WebInput(string Json) : NexusEvent;
    /// Nexus Web: a browser asked to accept or stop its camera and microphone (JSON).
    public sealed record WebMedia(string Json) : NexusEvent;
    /// Nexus Web: a browser asked to start or stop the computer's sound ("start" or "stop").
    public sealed record WebSound(string Action) : NexusEvent;
    public sealed record Other : NexusEvent;
}

public sealed class NexusException : Exception
{
    public int Status { get; }

    NexusException(int status, string message) : base(message)
    {
        Status = status;
    }

    public string UserMessage => Status switch
    {
        1 => "This feature is not available yet.",
        2 => "This device cannot do that.",
        3 => "Windows permission is required.",
        4 => Clean(Message, "That request was not valid."),
        5 => Clean(Message, "The transfer could not be completed."),
        _ => "The other device stopped the transfer.",
    };

    public static NexusException From(int status, string message) => new(status, message);

    static string Clean(string message, string fallback)
    {
        var lower = message.ToLowerInvariant();
        if (lower.Contains("panic") || lower.Contains("rust") || message.Contains('/') || message.Contains('\\'))
        {
            return fallback;
        }

        return string.IsNullOrEmpty(message) ? fallback : message;
    }
}

public abstract record NexusMedia
{
    /// Another device opened a camera/microphone session to this PC; `Device` is who opened it, when the
    /// core named it. Width/height/fps are in the Ready-shaped fields the core sends with Opened.
    public sealed record Opened(bool HasVideo, bool HasAudio, Guid? Device = null, uint MaxWidth = 0, uint MaxHeight = 0, uint MaxFps = 0) : NexusMedia;
    public sealed record Ready(uint Width, uint Height, uint Fps, uint SampleRate, uint Channels) : NexusMedia;
    public sealed record Video(ulong TimestampUs, bool Keyframe, byte[] Bytes) : NexusMedia;
    public sealed record Audio(ulong TimestampUs, byte[] Bytes) : NexusMedia;
    public sealed record Stopped : NexusMedia;
    /// The viewer dropped stale video and wants the next frame to be a keyframe.
    public sealed record KeyframeWanted : NexusMedia;
    /// Another device opened a sound stream to this PC (its computer sound or a phone's broadcast).
    public sealed record StreamOpened(uint SampleRate, uint Channels, Guid? Device = null) : NexusMedia;
    /// Int16 little-endian interleaved PCM of the sound stream.
    public sealed record StreamAudio(ulong TimestampUs, byte[] Bytes) : NexusMedia;
    /// The sound stream ended. Reason "stop" is a normal stop.
    public sealed record StreamStopped(string Reason) : NexusMedia;
}

public sealed class NexusClient : IDisposable
{
    readonly NexusCoreHandle handle;
    readonly NexusNative.EventCallback callback;
    readonly NexusNative.MediaCallback mediaCallback;
    readonly NexusNative.WebPolicyCallback webPolicyCallback;
    GCHandle self;
    GCHandle webPolicyBox;
    bool disposed;

    sealed class WebPolicyHolder
    {
        public Func<int, Guid, bool>? Policy;
    }

    public event Action<NexusEvent>? Event;
    public event Action<NexusMedia>? Media;

    public NexusClient(string dataDirectory, string deviceName, string saveDirectory, bool autoAcceptPairing, bool autoAcceptFiles, bool loopbackOnly)
    {
        callback = OnNative;
        mediaCallback = OnMedia;
        webPolicyCallback = OnWebPolicy;
        handle = new NexusCoreHandle();
        var created = NexusNative.Create(dataDirectory, deviceName, saveDirectory, autoAcceptPairing ? 1 : 0, autoAcceptFiles ? 1 : 0, loopbackOnly ? 1 : 0);
        if (created == IntPtr.Zero)
        {
            throw NexusException.From(5, "Nexus could not start.");
        }

        handle.Set(created);
        self = GCHandle.Alloc(this);
        NexusNative.SetCallback(handle.DangerousGetHandle(), callback, GCHandle.ToIntPtr(self));
        NexusNative.SetMediaCallback(handle.DangerousGetHandle(), mediaCallback, GCHandle.ToIntPtr(self));
    }

    public void SetListenPort(ushort port) => Check(NexusNative.SetListenPort(Handle, port));

    public ushort Start()
    {
        ushort port = 0;
        Check(NexusNative.Start(Handle, ref port));
        return port;
    }

    public void Stop() => Check(NexusNative.Stop(Handle));

    public ushort ListeningPort => NexusNative.Port(Handle);

    public byte[] PublicKey()
    {
        var key = new byte[65];
        Check(NexusNative.PublicKey(Handle, key));
        return key;
    }

    public byte[] Agree(byte[] peerPublic)
    {
        var secret = new byte[32];
        Check(NexusNative.Agree(Handle, peerPublic, (nuint)peerPublic.Length, secret));
        return secret;
    }

    public (Guid Id, string Name, string Fingerprint) Identity()
    {
        var text = Take(NexusNative.Identity(Handle, out var pointer), pointer);
        var parts = text.Split('\t');
        if (parts.Length < 3 || !Guid.TryParse(parts[0], out var id))
        {
            throw NexusException.From(5, "Nexus could not read this PC.");
        }

        return (id, parts[1], parts[2]);
    }

    public IReadOnlyList<NexusDevice> Devices()
    {
        var list = new NexusNative.PeerList();
        Check(NexusNative.Discover(Handle, ref list));
        try
        {
            var devices = new List<NexusDevice>();
            if (list.items == IntPtr.Zero || list.count == 0)
            {
                return devices;
            }

            var size = Marshal.SizeOf<NexusNative.Peer>();
            for (var index = 0; index < (int)list.count; index++)
            {
                var peer = Marshal.PtrToStructure<NexusNative.Peer>(list.items + index * size);
                devices.Add(new NexusDevice
                {
                    Id = NexusNative.ReadUuid(peer.device_id),
                    Name = NexusNative.Read(peer.name),
                    Platform = NexusNative.Read(peer.platform),
                    Host = NexusNative.Read(peer.host),
                    Port = peer.port,
                    Fingerprint = NexusNative.Read(peer.fingerprint),
                    Capabilities = NexusNative.Read(peer.capabilities).Split(',', StringSplitOptions.RemoveEmptyEntries),
                    Trust = peer.trust switch
                    {
                        1 => NexusTrust.Trusted,
                        2 => NexusTrust.Blocked,
                        _ => NexusTrust.Unknown,
                    },
                    Online = peer.online != 0,
                    Bluetooth = peer.bluetooth != 0,
                    Lan = peer.lan != 0,
                });
            }

            return devices;
        }
        finally
        {
            NexusNative.FreePeers(list);
        }
    }

    public IReadOnlyList<(Guid Id, string Name, string Fingerprint, NexusTrust Trust, string Platform)> Trusted()
    {
        var text = Take(NexusNative.Trusted(Handle, out var pointer), pointer);
        if (string.IsNullOrEmpty(text))
        {
            return Array.Empty<(Guid, string, string, NexusTrust, string)>();
        }

        var rows = new List<(Guid, string, string, NexusTrust, string)>();
        foreach (var line in text.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            var parts = line.Split('\t');
            if (parts.Length < 4 || !Guid.TryParse(parts[0], out var id))
            {
                continue;
            }

            var trust = parts[3] switch
            {
                "trusted" => NexusTrust.Trusted,
                "blocked" => NexusTrust.Blocked,
                _ => NexusTrust.Unknown,
            };
            var platform = parts.Length >= 5 ? parts[4] : "";
            rows.Add((id, parts[1], parts[2], trust, platform));
        }

        return rows;
    }

    public void NoteNearby(Guid id, string name, string platform, string fingerprint)
    {
        NoteNearbyAt(id, name, platform, fingerprint, "", 0, NearbySource.Bluetooth);
    }

    public void NoteNearbyAt(Guid id, string name, string platform, string fingerprint, string hosts, ushort listenPort, NearbySource source)
    {
        var device = NexusNative.WriteUuid(id);
        Check(NexusNative.NoteNearbyAt(Handle, ref device, name, platform, fingerprint, hosts, listenPort, (int)source));
    }

    /// The rotating id to announce instead of the device id. It changes every 15 minutes and with the
    /// network, so ask again before each announcement.
    public Guid PresenceId()
    {
        var peer = new NexusNative.Uuid();
        Check(NexusNative.PresenceId(Handle, ref peer));
        return NexusNative.ReadUuid(peer);
    }

    /// The trusted device behind an announced id. Anyone else's id comes back unchanged.
    public Guid ResolvePresence(Guid id)
    {
        var seen = NexusNative.WriteUuid(id);
        var peer = new NexusNative.Uuid();
        try
        {
            Check(NexusNative.ResolvePresence(Handle, ref seen, ref peer));
            return NexusNative.ReadUuid(peer);
        }
        catch (NexusException)
        {
            return id;
        }
    }

    /// The screen and pointer key with a trusted device, from the public key the core stored for it.
    public byte[] AgreeDevice(Guid id)
    {
        var device = NexusNative.WriteUuid(id);
        var secret = new byte[32];
        Check(NexusNative.AgreeDevice(Handle, ref device, secret));
        return secret;
    }

    /// The screen and pointer key with a device, only while the core trusts it with this public key.
    /// A blocked or removed device gets an exception, whatever the window's list says.
    public byte[] AgreeTrusted(Guid id, byte[] peerPublic)
    {
        var device = NexusNative.WriteUuid(id);
        var secret = new byte[32];
        Check(NexusNative.AgreeTrusted(Handle, ref device, peerPublic, (UIntPtr)peerPublic.Length, secret));
        return secret;
    }

    /// The key of one screen or pointer session with a trusted device: the core's HKDF of the pair key with
    /// `context`. A blocked or removed device gets an exception.
    public byte[] UdpKey(Guid id, byte[] context)
    {
        var device = NexusNative.WriteUuid(id);
        var secret = new byte[32];
        Check(NexusNative.UdpKey(Handle, ref device, context, (UIntPtr)context.Length, secret));
        return secret;
    }

    public Guid PresenceRefreshCandidate()
    {
        Check(NexusNative.PresenceRefreshCandidate(Handle, out var seen));
        return NexusNative.ReadUuid(seen);
    }

    public Guid BeginDirectPair(Guid id, bool outgoing, bool refresh = false)
    {
        var seen = NexusNative.WriteUuid(id);
        var mode = (refresh ? 2 : 0) + (outgoing ? 1 : 0);
        Check(NexusNative.DirectPairBegin(Handle, ref seen, mode, out var attempt));
        return NexusNative.ReadUuid(attempt);
    }

    public (byte[] Packet, Guid Peer) PairDirect(Guid id, byte[] input, int limit = 19)
    {
        var attempt = NexusNative.WriteUuid(id);
        var output = new byte[Math.Clamp(limit, 19, 128)];
        Check(NexusNative.DirectPairIoLimited(Handle, ref attempt, input, (nuint)input.Length, output, (nuint)output.Length, out var count, out var peer));
        return (output[..checked((int)count)], NexusNative.ReadUuid(peer));
    }

    public Guid OpenDirect(Guid id, byte[] address, byte[]? host = null)
    {
        if (address.Length != 4 || host is { Length: not 4 }) throw new ArgumentException(nameof(address));
        var attempt = NexusNative.WriteUuid(id);
        Check(NexusNative.DirectOpen(Handle, ref attempt, address, host ?? address, out var peer));
        return NexusNative.ReadUuid(peer);
    }

    public enum DirectRoute { Unavailable, Lan, Apple, Host, Join, JoinWindows, Connected }

    public DirectRoute DirectPlan(Guid id)
    {
        var peer = NexusNative.WriteUuid(id);
        return (DirectRoute)NexusNative.DirectPlan(Handle, ref peer);
    }

    public bool PollDirect(Guid id, bool busy)
    {
        var peer = NexusNative.WriteUuid(id);
        return NexusNative.DirectPoll(Handle, ref peer, busy ? 1 : 0) == 1;
    }

    public bool DirectActive(Guid id)
    {
        var peer = NexusNative.WriteUuid(id);
        return NexusNative.DirectActive(Handle, ref peer) == 1;
    }

    /// <summary>Route and measured quality for one device. Never blocks.</summary>
    public NexusConnectionQuality Quality(Guid id)
    {
        var peer = NexusNative.WriteUuid(id);
        Check(NexusNative.GetQuality(Handle, ref peer, out var quality));
        return FromQuality(quality);
    }

    /// <summary>Connects the session if needed and pings the device. Blocks; call off the UI thread.</summary>
    public NexusConnectionQuality MeasureQuality(Guid id)
    {
        var peer = NexusNative.WriteUuid(id);
        Check(NexusNative.MeasureQuality(Handle, ref peer, out var quality));
        return FromQuality(quality);
    }

    static NexusConnectionQuality FromQuality(NexusNative.Quality quality) => new()
    {
        Route = (DirectRoute)quality.route,
        Direct = quality.direct != 0,
        Lan = quality.lan != 0,
        Bluetooth = quality.bluetooth != 0,
        Online = quality.online != 0,
        Session = quality.session != 0,
        RttMs = quality.rtt_ms,
        Resumes = quality.resumes,
        ResumeFailures = quality.resume_failures,
    };

    public void CloseDirect(Guid id)
    {
        var peer = NexusNative.WriteUuid(id);
        NexusNative.DirectClose(Handle, ref peer);
    }

    public Guid BeginDirectClient(Guid id)
    {
        var peer = NexusNative.WriteUuid(id);
        Check(NexusNative.DirectBegin(Handle, ref peer, 0, out var attempt, new byte[17]));
        return NexusNative.ReadUuid(attempt);
    }

    public (Guid Attempt, byte[] Offer) BeginDirectHost(Guid id)
    {
        var peer = NexusNative.WriteUuid(id);
        var offer = new byte[17];
        Check(NexusNative.DirectBegin(Handle, ref peer, 1, out var attempt, offer));
        return (NexusNative.ReadUuid(attempt), offer);
    }

    public byte[] DirectStep(Guid id, byte[] packet)
    {
        var attempt = NexusNative.WriteUuid(id);
        var reply = new byte[17];
        Check(NexusNative.DirectStep(Handle, ref attempt, packet, (nuint)packet.Length, reply));
        return reply;
    }

    public (string Ssid, string Password) DirectCredentials(Guid id)
    {
        var attempt = NexusNative.WriteUuid(id);
        var ssid = new byte[33];
        var password = new byte[33];
        try
        {
            Check(NexusNative.DirectCredentials(Handle, ref attempt, ssid, password));
            return (System.Text.Encoding.ASCII.GetString(ssid).TrimEnd('\0'), System.Text.Encoding.ASCII.GetString(password, 0, 32));
        }
        finally
        {
            Array.Clear(ssid);
            Array.Clear(password);
        }
    }

    public void CancelDirect(Guid id)
    {
        var attempt = NexusNative.WriteUuid(id);
        NexusNative.DirectCancel(Handle, ref attempt);
    }

    public Guid ConnectDevice(Guid id)
    {
        var device = NexusNative.WriteUuid(id);
        var peer = new NexusNative.Uuid();
        Check(NexusNative.ConnectDevice(Handle, ref device, ref peer));
        return NexusNative.ReadUuid(peer);
    }

    public Guid Connect(string host, ushort port)
    {
        var peer = new NexusNative.Uuid();
        Check(NexusNative.Connect(Handle, host, port, ref peer));
        return NexusNative.ReadUuid(peer);
    }

    public void SetCapabilities(string names) => Check(NexusNative.SetCapabilities(Handle, names));

    public void RequestDeviceStatus(Guid peer)
    {
        var id = NexusNative.WriteUuid(peer);
        Check(NexusNative.RequestDeviceStatus(Handle, ref id));
    }

    public void ReplyDeviceStatus(Guid peer, string model, string system, int percent, string state)
    {
        var id = NexusNative.WriteUuid(peer);
        Check(NexusNative.ReplyDeviceStatus(Handle, ref id, model, system, percent, state));
    }

    public byte[] SealFind(bool play)
    {
        var packet = new byte[155];
        Check(NexusNative.FindSeal(Handle, play ? 1 : 0, packet, (nuint)packet.Length));
        return packet;
    }

    /// Sends a sealed Find device packet over the LAN session. Bluetooth sends the same packet on its own.
    public void SendFind(byte[] packet, Guid peer)
    {
        var id = NexusNative.WriteUuid(peer);
        Check(NexusNative.FindSend(Handle, ref id, packet, (nuint)packet.Length));
    }

    public bool OpenFind(byte[] packet)
    {
        Check(NexusNative.FindOpen(Handle, packet, (nuint)packet.Length, out var play));
        return play != 0;
    }

    /// Opens a Find packet and gives the trusted device that sealed it as well.
    public (bool Play, Guid Sender) OpenFindFrom(byte[] packet)
    {
        Check(NexusNative.FindOpenFrom(Handle, packet, (nuint)packet.Length, out var play, out var sender));
        return (play != 0, NexusNative.ReadUuid(sender));
    }

    public void SendClipboard(string text, Guid peer)
    {
        var id = NexusNative.WriteUuid(peer);
        Check(NexusNative.SendClipboard(Handle, ref id, text));
    }

    public void SendClipboardImage(byte[] png, Guid peer)
    {
        var id = NexusNative.WriteUuid(peer);
        Check(NexusNative.SendClipboardImage(Handle, ref id, png, (nuint)png.Length));
    }

    public string SendFile(string path, Guid peer)
    {
        var id = NexusNative.WriteUuid(peer);
        var result = NexusNative.SendFile(Handle, ref id, path, out var sha);
        return Take(result, sha);
    }

    /// Sends what was dragged across the screen edge with Shared pointer, in one transfer.
    public void SendDrag(IReadOnlyList<string> paths, Guid drag, Guid peer)
    {
        var id = NexusNative.WriteUuid(peer);
        var dragId = NexusNative.WriteUuid(drag);
        var strings = paths.Select(path => Marshal.StringToCoTaskMemUTF8(path)).ToArray();
        try
        {
            Check(NexusNative.SendDrag(Handle, ref id, ref dragId, strings, (nuint)strings.Length));
        }
        finally
        {
            foreach (var pointer in strings)
            {
                Marshal.FreeCoTaskMem(pointer);
            }
        }
    }

    public void Cancel() => NexusNative.Cancel(Handle);

    public void CancelTransfer(Guid id)
    {
        var transfer = NexusNative.WriteUuid(id);
        NexusNative.CancelTransfer(Handle, ref transfer);
    }

    public void DecidePairing(Guid device, bool accept)
    {
        var id = NexusNative.WriteUuid(device);
        Check(NexusNative.DecidePairing(Handle, ref id, accept ? 1 : 0));
    }

    public void DecideTransfer(Guid transfer, bool accept)
    {
        var id = NexusNative.WriteUuid(transfer);
        Check(NexusNative.DecideTransfer(Handle, ref id, accept ? 1 : 0));
    }

    public void Rename(string name) => Check(NexusNative.Rename(Handle, name));

    public void SetSaveDirectory(string path) => Check(NexusNative.SetSaveDir(Handle, path));

    public void RemoveTrust(Guid id)
    {
        var device = NexusNative.WriteUuid(id);
        Check(NexusNative.RemoveTrust(Handle, ref device));
    }

    public void Block(Guid id)
    {
        var device = NexusNative.WriteUuid(id);
        Check(NexusNative.Block(Handle, ref device));
    }

    public void OpenMedia(string host, ushort port, bool video, bool audio, ushort maxWidth, ushort maxHeight, ushort maxFps) =>
        Check(NexusNative.MediaOpen(Handle, host, port, video ? 1 : 0, audio ? 1 : 0, maxWidth, maxHeight, maxFps));

    public void StopMedia()
    {
        if (!disposed && !handle.IsInvalid)
        {
            NexusNative.MediaStop(Handle);
        }
    }

    /// Reports this PC's camera size and microphone format to the device that opened the session.
    public void MediaReady(ushort width, ushort height, ushort fps, uint sampleRate, ushort channels) =>
        Check(NexusNative.MediaReady(Handle, width, height, fps, sampleRate, channels));

    /// Sends one H.264 access unit (`video`) or one PCM block to the device that opened the session.
    public void MediaSend(bool video, ushort flags, ulong timestampUs, byte[] bytes) =>
        Check(NexusNative.MediaSend(Handle, video ? 1 : 0, flags, timestampUs, bytes, (nuint)bytes.Length));

    /// Sends one feature message. The core checks the JSON against the schema and both sides' capabilities.
    public void SendFeature(Guid peer, string json)
    {
        var id = NexusNative.WriteUuid(peer);
        Check(NexusNative.SendFeature(Handle, ref id, json));
    }

    /// Opens this PC's sound stream to another device. This side sends, the other plays.
    public void OpenStream(string host, ushort port, uint sampleRate, ushort channels) =>
        Check(NexusNative.StreamOpen(Handle, host, port, sampleRate, channels));

    /// Sends one block of Int16 interleaved PCM on the open sound stream.
    public void SendStream(ulong timestampUs, byte[] bytes, int length) =>
        Check(NexusNative.StreamSend(Handle, timestampUs, bytes, (nuint)length));

    public void StopStream()
    {
        if (!disposed && !handle.IsInvalid)
        {
            NexusNative.StreamStop(Handle);
        }
    }

    /// The local Nexus Web server. Off until the person turns it on; ports 0 keep the saved or default port.
    public void WebStart(ushort httpsPort = 0, ushort bootstrapPort = 0, bool advertise = true) =>
        Check(NexusNative.WebStart(Handle, httpsPort, bootstrapPort, advertise ? 1 : 0));

    public void WebAutostart() => Check(NexusNative.WebAutostart(Handle));

    public void WebStop() => Check(NexusNative.WebStop(Handle));

    /// The server state as JSON; empty when the core is closed.
    public string WebStatus() => TakePointer(NexusNative.WebStatus(Handle));

    public string WebRotateCode() => TakePointer(NexusNative.WebRotateCode(Handle));

    public void WebSetPermission(Guid id, string name, bool allowed)
    {
        var device = NexusNative.WriteUuid(id);
        Check(NexusNative.WebSetPermission(Handle, ref device, name, allowed ? 1 : 0));
    }

    public void WebDisconnect(Guid id)
    {
        var device = NexusNative.WriteUuid(id);
        Check(NexusNative.WebDisconnect(Handle, ref device));
    }

    public void WebRevoke(Guid id)
    {
        var device = NexusNative.WriteUuid(id);
        Check(NexusNative.WebRevoke(Handle, ref device));
    }

    /// Stops the browser camera/microphone source and browser sound from the native Nexus Web panel.
    public void WebStopBrowserMedia() => Check(NexusNative.WebStopBrowserMedia(Handle));

    /// Sends one compressed H.264 Annex-B screen frame to Nexus Web browser viewers.
    public void WebScreenFrame(byte[] bytes, ulong timestampUs, bool keyframe, ushort width, ushort height, ushort fps) =>
        Check(NexusNative.WebScreenFrame(Handle, bytes, (nuint)bytes.Length, timestampUs, keyframe ? 1 : 0, width, height, fps));

    /// One PCM block of the browser microphone: Int16 mono 48 kHz.
    public void WebMicrophone(ulong timestampUs, byte[] bytes) =>
        Check(NexusNative.WebMicrophone(Handle, timestampUs, bytes, (nuint)bytes.Length));

    /// One compressed H.264 Annex-B frame of the browser camera.
    public void WebCameraFrame(ulong timestampUs, bool keyframe, ushort width, ushort height, byte[] bytes) =>
        Check(NexusNative.WebCameraFrame(Handle, timestampUs, keyframe ? 1 : 0, width, height, bytes, (nuint)bytes.Length));

    /// One block of this PC's sound: Int16 stereo 48 kHz.
    public void WebSoundAudio(ulong timestampUs, byte[] bytes) =>
        Check(NexusNative.WebSoundAudio(Handle, timestampUs, bytes, (nuint)bytes.Length));

    /// Tells connected browsers why the screen or input could not start.
    public void WebReportError(string code, string message) =>
        Check(NexusNative.WebReportError(Handle, code, message));

    /// Installs the app's clipboard policy for Nexus Web. The callback may run on a core thread.
    public void WebSetPolicy(Func<int, Guid, bool>? policy)
    {
        if (disposed || handle.IsInvalid)
        {
            return;
        }

        NexusNative.WebSetPolicy(Handle, null, IntPtr.Zero);
        if (webPolicyBox.IsAllocated)
        {
            webPolicyBox.Free();
        }

        if (policy is null)
        {
            return;
        }

        webPolicyBox = GCHandle.Alloc(new WebPolicyHolder { Policy = policy });
        NexusNative.WebSetPolicy(Handle, webPolicyCallback, GCHandle.ToIntPtr(webPolicyBox));
    }

    int OnWebPolicy(IntPtr user, int kind, IntPtr device)
    {
        try
        {
            if (user == IntPtr.Zero || device == IntPtr.Zero)
            {
                return 0;
            }

            if (GCHandle.FromIntPtr(user).Target is not WebPolicyHolder holder || holder.Policy is null)
            {
                return 0;
            }

            var id = NexusNative.ReadUuid(Marshal.PtrToStructure<NexusNative.Uuid>(device));
            return holder.Policy(kind, id) ? 1 : 0;
        }
        catch (Exception)
        {
            return 0;
        }
    }

    public void Dispose()
    {
        if (disposed)
        {
            return;
        }

        disposed = true;
        if (!handle.IsInvalid)
        {
            NexusNative.SetMediaCallback(handle.DangerousGetHandle(), null, IntPtr.Zero);
            NexusNative.MediaStop(handle.DangerousGetHandle());
            NexusNative.StreamStop(handle.DangerousGetHandle());
            NexusNative.SetCallback(handle.DangerousGetHandle(), null, IntPtr.Zero);
            NexusNative.WebSetPolicy(handle.DangerousGetHandle(), null, IntPtr.Zero);
            var stopped = NexusNative.Stop(handle.DangerousGetHandle());
            if (stopped.message != IntPtr.Zero)
            {
                NexusNative.FreeString(stopped.message);
            }
        }

        handle.Dispose();
        if (webPolicyBox.IsAllocated)
        {
            webPolicyBox.Free();
        }
        if (self.IsAllocated)
        {
            self.Free();
        }

        GC.SuppressFinalize(this);
    }

    ~NexusClient() => Dispose();

    IntPtr Handle => handle.DangerousGetHandle();

    void OnNative(IntPtr eventPointer, IntPtr userData)
    {
        if (disposed || eventPointer == IntPtr.Zero)
        {
            return;
        }

        var native = Marshal.PtrToStructure<NexusNative.Event>(eventPointer);
        var device = NexusNative.ReadUuid(native.device_id);
        var transfer = NexusNative.ReadUuid(native.transfer_id);
        var name = NexusNative.Read(native.name);
        var platform = NexusNative.Read(native.platform);
        var fingerprint = NexusNative.Read(native.fingerprint);
        var sha = NexusNative.Read(native.sha256);
        var message = NexusNative.Read(native.message);
        NexusEvent managed = native.kind switch
        {
            1 => new NexusEvent.DeviceFound(device, name, platform),
            2 => new NexusEvent.Progress(new NexusTransfer
            {
                Id = transfer,
                PeerId = device,
                FileName = name,
                BytesDone = native.bytes_done,
                BytesTotal = native.bytes_total,
                SpeedBytesPerSecond = native.speed_bytes_per_second,
                EtaMilliseconds = native.eta_ms,
            }),
            3 => new NexusEvent.Completed(transfer, sha, message.Split('\n', StringSplitOptions.RemoveEmptyEntries)),
            4 => new NexusEvent.Failed(transfer, CleanMessage(message)),
            5 => new NexusEvent.PairingRequested(device, name, platform, fingerprint, message),
            6 => new NexusEvent.Error(CleanMessage(message)),
            8 => new NexusEvent.TransferRequested(device, transfer, name, native.bytes_total),
            9 => new NexusEvent.DeviceLost(device),
            10 => new NexusEvent.TrustChanged(device, message),
            11 => new NexusEvent.PairingCompleted(device),
            12 => new NexusEvent.Cancelled(transfer),
            13 => new NexusEvent.Clipboard(device, message),
            14 => new NexusEvent.ClipboardImage(device, message),
            15 => new NexusEvent.DeviceStatusRequested(device),
            18 => new NexusEvent.Find(device, Convert.FromHexString(message.Length % 2 == 0 ? message : "")),
            17 => new NexusEvent.DragFiles(device, transfer, message.Split('\n', StringSplitOptions.RemoveEmptyEntries)),
            16 => new NexusEvent.DeviceStatus(device, NexusNative.Read(native.model), NexusNative.Read(native.system_name), NexusNative.Read(native.battery_state), native.battery_percent),
            19 => new NexusEvent.Feature(device, name, message),
            20 => new NexusEvent.PairingCode(device, name, platform, message),
            21 => new NexusEvent.PairingRejected(device),
            22 => new NexusEvent.WebScreen(message),
            23 => new NexusEvent.WebInput(message),
            25 => new NexusEvent.WebMedia(message),
            26 => new NexusEvent.WebSound(message),
            _ => new NexusEvent.Other(),
        };
        try
        {
            Event?.Invoke(managed);
        }
        catch
        {
        }
    }

    void OnMedia(IntPtr eventPointer, IntPtr userData)
    {
        if (disposed || eventPointer == IntPtr.Zero)
        {
            return;
        }

        var native = Marshal.PtrToStructure<NexusNative.MediaC>(eventPointer);
        var bytes = Array.Empty<byte>();
        if (native.bytes != IntPtr.Zero && native.len > 0 && native.len <= int.MaxValue)
        {
            bytes = new byte[(int)native.len];
            Marshal.Copy(native.bytes, bytes, 0, bytes.Length);
        }

        static Guid? DeviceOf(byte[] bytes) => bytes.Length == 16 ? Guid.ParseExact(Convert.ToHexString(bytes), "N") : null;

        NexusMedia? managed = native.kind switch
        {
            1 => new NexusMedia.Opened((native.flags & 1) != 0, (native.flags & 2) != 0, DeviceOf(bytes), native.width, native.height, native.fps),
            2 => new NexusMedia.Ready(native.width, native.height, native.fps, native.sample_rate, native.channels),
            3 => new NexusMedia.Video(native.timestamp_us, (native.flags & 1) != 0, bytes),
            4 => new NexusMedia.Audio(native.timestamp_us, bytes),
            5 => new NexusMedia.Stopped(),
            6 => new NexusMedia.KeyframeWanted(),
            7 => new NexusMedia.StreamOpened(native.sample_rate, native.channels, DeviceOf(bytes)),
            8 => new NexusMedia.StreamAudio(native.timestamp_us, bytes),
            9 => new NexusMedia.StreamStopped(System.Text.Encoding.UTF8.GetString(bytes)),
            _ => null,
        };
        if (managed is null)
        {
            return;
        }
        try
        {
            Media?.Invoke(managed);
        }
        catch
        {
        }
    }

    static string CleanMessage(string message)
    {
        try
        {
            return NexusException.From(5, message).UserMessage;
        }
        catch
        {
            return "The transfer could not be completed.";
        }
    }

    static void Check(NexusNative.Result result)
    {
        var message = result.message == IntPtr.Zero ? "" : NexusNative.Read(result.message);
        if (result.message != IntPtr.Zero)
        {
            NexusNative.FreeString(result.message);
        }

        if (result.status != 0)
        {
            throw NexusException.From(result.status, message);
        }
    }

    static string TakePointer(IntPtr text)
    {
        if (text == IntPtr.Zero)
        {
            return "";
        }
        var value = NexusNative.Read(text);
        NexusNative.FreeString(text);
        return value;
    }

    static string Take(NexusNative.Result result, IntPtr text)
    {
        var message = result.message == IntPtr.Zero ? "" : NexusNative.Read(result.message);
        var value = text == IntPtr.Zero ? "" : NexusNative.Read(text);
        if (result.message != IntPtr.Zero)
        {
            NexusNative.FreeString(result.message);
        }

        if (text != IntPtr.Zero)
        {
            NexusNative.FreeString(text);
        }

        if (result.status != 0)
        {
            throw NexusException.From(result.status, message);
        }

        return value;
    }
}

sealed class NexusCoreHandle : SafeHandle
{
    public NexusCoreHandle() : base(IntPtr.Zero, true) { }

    public override bool IsInvalid => handle == IntPtr.Zero;

    public void Set(IntPtr value) => SetHandle(value);

    protected override bool ReleaseHandle()
    {
        NexusNative.Destroy(handle);
        return true;
    }
}

static class NexusNative
{
    const string Lib = "nexus_ffi";

    static NexusNative()
    {
        NativeLibrary.SetDllImportResolver(typeof(NexusNative).Assembly, Resolve);
    }

    /// Runs the static constructor, so the resolver is set before another class of this assembly calls the core.
    public static void EnsureResolver()
    {
    }

    static IntPtr Resolve(string library, System.Reflection.Assembly assembly, DllImportSearchPath? path)
    {
        if (library != Lib)
        {
            return IntPtr.Zero;
        }

#if DEBUG
        // Only a Debug build reads another core from this variable. In a release, any program of this user
        // that set it would have Nexus load its own DLL.
        var env = Environment.GetEnvironmentVariable("NEXUS_FFI_PATH");
        if (!string.IsNullOrEmpty(env) && NativeLibrary.TryLoad(env, out var fromEnv))
        {
            return fromEnv;
        }
#endif

        var file = OperatingSystem.IsWindows() ? "nexus_ffi.dll" : "libnexus_ffi.dylib";
        var beside = Path.Combine(AppContext.BaseDirectory, file);
        if (NativeLibrary.TryLoad(beside, out var loaded))
        {
            return loaded;
        }

        return IntPtr.Zero;
    }

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    public delegate void EventCallback(IntPtr eventPointer, IntPtr userData);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    public delegate void MediaCallback(IntPtr eventPointer, IntPtr userData);

    [StructLayout(LayoutKind.Explicit)]
    public struct MediaC
    {
        [FieldOffset(0)] public int kind;
        [FieldOffset(4)] public uint flags;
        [FieldOffset(8)] public ulong timestamp_us;
        [FieldOffset(16)] public uint width;
        [FieldOffset(20)] public uint height;
        [FieldOffset(24)] public uint fps;
        [FieldOffset(28)] public uint sample_rate;
        [FieldOffset(32)] public uint channels;
        [FieldOffset(40)] public IntPtr bytes;
        [FieldOffset(48)] public nuint len;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct Result
    {
        public int status;
        public IntPtr message;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    public struct Uuid
    {
        public byte B0, B1, B2, B3, B4, B5, B6, B7, B8, B9, B10, B11, B12, B13, B14, B15;
    }

    [StructLayout(LayoutKind.Explicit, Size = 144)]
    public struct Event
    {
        [FieldOffset(0)] public int kind;
        [FieldOffset(4)] public Uuid device_id;
        [FieldOffset(20)] public Uuid transfer_id;
        [FieldOffset(40)] public IntPtr name;
        [FieldOffset(48)] public IntPtr platform;
        [FieldOffset(56)] public IntPtr fingerprint;
        [FieldOffset(64)] public IntPtr sha256;
        [FieldOffset(72)] public IntPtr message;
        [FieldOffset(80)] public ulong bytes_done;
        [FieldOffset(88)] public ulong bytes_total;
        [FieldOffset(96)] public ulong speed_bytes_per_second;
        [FieldOffset(104)] public long eta_ms;
        [FieldOffset(112)] public IntPtr model;
        [FieldOffset(120)] public IntPtr system_name;
        [FieldOffset(128)] public IntPtr battery_state;
        [FieldOffset(136)] public int battery_percent;
    }

    [StructLayout(LayoutKind.Explicit, Size = 80)]
    public struct Peer
    {
        [FieldOffset(0)] public Uuid device_id;
        [FieldOffset(16)] public IntPtr name;
        [FieldOffset(24)] public IntPtr platform;
        [FieldOffset(32)] public IntPtr host;
        [FieldOffset(40)] public ushort port;
        [FieldOffset(48)] public IntPtr fingerprint;
        [FieldOffset(56)] public IntPtr capabilities;
        [FieldOffset(64)] public int trust;
        [FieldOffset(68)] public int online;
        [FieldOffset(72)] public int bluetooth;
        [FieldOffset(76)] public int lan;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PeerList
    {
        public IntPtr items;
        public nuint count;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct Quality
    {
        public int route;
        public int direct;
        public int lan;
        public int bluetooth;
        public int online;
        public int session;
        public int rtt_ms;
        public int resumes;
        public int resume_failures;
    }

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_core_create")]
    public static extern IntPtr Create([MarshalAs(UnmanagedType.LPUTF8Str)] string dataDir, [MarshalAs(UnmanagedType.LPUTF8Str)] string deviceName, [MarshalAs(UnmanagedType.LPUTF8Str)] string saveDir, int autoPair, int autoFiles, int loopback);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_core_destroy")]
    public static extern void Destroy(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_set_listen_port")]
    public static extern Result SetListenPort(IntPtr core, ushort port);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_core_start")]
    public static extern Result Start(IntPtr core, ref ushort port);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_core_stop")]
    public static extern Result Stop(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_core_listening_port")]
    public static extern ushort Port(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_set_event_callback")]
    public static extern void SetCallback(IntPtr core, EventCallback? callback, IntPtr userData);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_set_media_callback")]
    public static extern void SetMediaCallback(IntPtr core, MediaCallback? callback, IntPtr userData);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_media_open")]
    public static extern Result MediaOpen(IntPtr core, [MarshalAs(UnmanagedType.LPUTF8Str)] string host, ushort port, int video, int audio, ushort maxWidth, ushort maxHeight, ushort maxFps);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_media_stop")]
    public static extern void MediaStop(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_media_ready")]
    public static extern Result MediaReady(IntPtr core, ushort width, ushort height, ushort fps, uint sampleRate, ushort channels);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_media_send")]
    public static extern Result MediaSend(IntPtr core, int video, ushort flags, ulong timestampUs, byte[] bytes, nuint length);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_string_free")]
    public static extern void FreeString(IntPtr value);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_identity_text")]
    public static extern Result Identity(IntPtr core, out IntPtr text);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_device_public_key")]
    public static extern Result PublicKey(IntPtr core, byte[] key);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_agree")]
    public static extern Result Agree(IntPtr core, byte[] peer, nuint peerLength, byte[] key);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_agree_device")]
    public static extern Result AgreeDevice(IntPtr core, ref Uuid device, byte[] key);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_agree_trusted")]
    public static extern Result AgreeTrusted(IntPtr core, ref Uuid device, byte[] peer, UIntPtr peerLen, byte[] key);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_udp_key")]
    public static extern Result UdpKey(IntPtr core, ref Uuid device, byte[] context, UIntPtr contextLen, byte[] key);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_presence_refresh_candidate")]
    public static extern Result PresenceRefreshCandidate(IntPtr core, out Uuid seen);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_pair_begin")]
    public static extern Result DirectPairBegin(IntPtr core, ref Uuid seen, int outgoing, out Uuid attempt);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_pair_io")]
    public static extern Result DirectPairIo(IntPtr core, ref Uuid attempt, byte[] input, nuint length, [Out] byte[] output, out nuint count, out Uuid peer);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_pair_io_limited")]
    public static extern Result DirectPairIoLimited(IntPtr core, ref Uuid attempt, byte[] input, nuint length, [Out] byte[] output, nuint outputLength, out nuint count, out Uuid peer);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_open")]
    public static extern Result DirectOpen(IntPtr core, ref Uuid attempt, byte[] local, byte[] host, out Uuid peer);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_plan")]
    public static extern int DirectPlan(IntPtr core, ref Uuid peer);
    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_poll")]
    public static extern int DirectPoll(IntPtr core, ref Uuid peer, int busy);
    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_active")]
    public static extern int DirectActive(IntPtr core, ref Uuid peer);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_close")]
    public static extern void DirectClose(IntPtr core, ref Uuid peer);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_quality")]
    public static extern Result GetQuality(IntPtr core, ref Uuid peer, out Quality quality);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_quality_measure")]
    public static extern Result MeasureQuality(IntPtr core, ref Uuid peer, out Quality quality);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_begin")]
    public static extern Result DirectBegin(IntPtr core, ref Uuid peer, int host, out Uuid attempt, [Out] byte[] offer);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_step")]
    public static extern Result DirectStep(IntPtr core, ref Uuid attempt, byte[] packet, nuint length, [Out] byte[] reply);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_credentials")]
    public static extern Result DirectCredentials(IntPtr core, ref Uuid attempt, [Out] byte[] ssid, [Out] byte[] password);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_direct_cancel")]
    public static extern void DirectCancel(IntPtr core, ref Uuid attempt);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_presence_id")]
    public static extern Result PresenceId(IntPtr core, ref Uuid id);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_resolve_presence")]
    public static extern Result ResolvePresence(IntPtr core, ref Uuid seen, ref Uuid id);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_trusted_text")]
    public static extern Result Trusted(IntPtr core, out IntPtr text);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_discover")]
    public static extern Result Discover(IntPtr core, ref PeerList list);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_peer_list_free")]
    public static extern void FreePeers(PeerList list);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_note_nearby")]
    public static extern Result NoteNearby(IntPtr core, ref Uuid device, [MarshalAs(UnmanagedType.LPUTF8Str)] string name, [MarshalAs(UnmanagedType.LPUTF8Str)] string platform, [MarshalAs(UnmanagedType.LPUTF8Str)] string fingerprint);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_note_nearby_at")]
    public static extern Result NoteNearbyAt(IntPtr core, ref Uuid device, [MarshalAs(UnmanagedType.LPUTF8Str)] string name, [MarshalAs(UnmanagedType.LPUTF8Str)] string platform, [MarshalAs(UnmanagedType.LPUTF8Str)] string fingerprint, [MarshalAs(UnmanagedType.LPUTF8Str)] string hosts, ushort listenPort, int source);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_connect_device")]
    public static extern Result ConnectDevice(IntPtr core, ref Uuid device, ref Uuid peer);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_connect")]
    public static extern Result Connect(IntPtr core, [MarshalAs(UnmanagedType.LPUTF8Str)] string host, ushort port, ref Uuid peer);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_send_file")]
    public static extern Result SendFile(IntPtr core, ref Uuid peer, [MarshalAs(UnmanagedType.LPUTF8Str)] string path, out IntPtr sha);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_send_drag")]
    public static extern Result SendDrag(IntPtr core, ref Uuid peer, ref Uuid drag, IntPtr[] paths, nuint count);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_send_clipboard")]
    public static extern Result SendClipboard(IntPtr core, ref Uuid peer, [MarshalAs(UnmanagedType.LPUTF8Str)] string text);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_send_clipboard_image")]
    public static extern Result SendClipboardImage(IntPtr core, ref Uuid peer, byte[] bytes, nuint len);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_set_capabilities")]
    public static extern Result SetCapabilities(IntPtr core, [MarshalAs(UnmanagedType.LPUTF8Str)] string names);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_request_device_status")]
    public static extern Result RequestDeviceStatus(IntPtr core, ref Uuid peer);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_reply_device_status")]
    public static extern Result ReplyDeviceStatus(IntPtr core, ref Uuid peer, [MarshalAs(UnmanagedType.LPUTF8Str)] string model, [MarshalAs(UnmanagedType.LPUTF8Str)] string system, int percent, [MarshalAs(UnmanagedType.LPUTF8Str)] string state);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_find_seal")]
    public static extern Result FindSeal(IntPtr core, int play, byte[] packet, nuint length);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_find_send")]
    public static extern Result FindSend(IntPtr core, ref Uuid peer, byte[] packet, nuint length);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_find_open")]
    public static extern Result FindOpen(IntPtr core, byte[] packet, nuint length, out int play);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_find_open_from")]
    public static extern Result FindOpenFrom(IntPtr core, byte[] packet, nuint length, out int play, out Uuid sender);

    public delegate int WebPolicyCallback(IntPtr user, int kind, IntPtr device);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_set_policy")]
    public static extern void WebSetPolicy(IntPtr core, WebPolicyCallback? callback, IntPtr userData);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_start")]
    public static extern Result WebStart(IntPtr core, ushort httpsPort, ushort bootstrapPort, int advertise);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_autostart")]
    public static extern Result WebAutostart(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_stop")]
    public static extern Result WebStop(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_status")]
    public static extern IntPtr WebStatus(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_rotate_code")]
    public static extern IntPtr WebRotateCode(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_set_permission")]
    public static extern Result WebSetPermission(IntPtr core, ref Uuid device, [MarshalAs(UnmanagedType.LPUTF8Str)] string name, int allowed);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_disconnect")]
    public static extern Result WebDisconnect(IntPtr core, ref Uuid device);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_revoke")]
    public static extern Result WebRevoke(IntPtr core, ref Uuid device);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_stop_browser_media")]
    public static extern Result WebStopBrowserMedia(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_screen_frame")]
    public static extern Result WebScreenFrame(IntPtr core, byte[] data, nuint len, ulong timestampUs, int keyframe, ushort width, ushort height, ushort fps);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_microphone")]
    public static extern Result WebMicrophone(IntPtr core, ulong timestampUs, byte[] data, nuint len);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_camera_frame")]
    public static extern Result WebCameraFrame(IntPtr core, ulong timestampUs, int keyframe, ushort width, ushort height, byte[] data, nuint len);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_sound_audio")]
    public static extern Result WebSoundAudio(IntPtr core, ulong timestampUs, byte[] data, nuint len);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_web_report_error")]
    public static extern Result WebReportError(IntPtr core, [MarshalAs(UnmanagedType.LPUTF8Str)] string code, [MarshalAs(UnmanagedType.LPUTF8Str)] string message);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_send_feature")]
    public static extern Result SendFeature(IntPtr core, ref Uuid peer, [MarshalAs(UnmanagedType.LPUTF8Str)] string json);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_stream_open")]
    public static extern Result StreamOpen(IntPtr core, [MarshalAs(UnmanagedType.LPUTF8Str)] string host, ushort port, uint sampleRate, ushort channels);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_stream_send")]
    public static extern Result StreamSend(IntPtr core, ulong timestampUs, byte[] bytes, nuint len);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_stream_stop")]
    public static extern void StreamStop(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_cancel")]
    public static extern void Cancel(IntPtr core);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_cancel_transfer")]
    public static extern void CancelTransfer(IntPtr core, ref Uuid transfer);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_decide_pairing")]
    public static extern Result DecidePairing(IntPtr core, ref Uuid device, int accept);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_decide_transfer")]
    public static extern Result DecideTransfer(IntPtr core, ref Uuid transfer, int accept);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_rename")]
    public static extern Result Rename(IntPtr core, [MarshalAs(UnmanagedType.LPUTF8Str)] string name);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_set_save_dir")]
    public static extern Result SetSaveDir(IntPtr core, [MarshalAs(UnmanagedType.LPUTF8Str)] string path);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_remove_trust")]
    public static extern Result RemoveTrust(IntPtr core, ref Uuid device);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_block")]
    public static extern Result Block(IntPtr core, ref Uuid device);

    public static string Read(IntPtr pointer) => pointer == IntPtr.Zero ? "" : Marshal.PtrToStringUTF8(pointer) ?? "";

    public static Guid ReadUuid(Uuid value)
    {
        var bytes = new[]
        {
            value.B0, value.B1, value.B2, value.B3, value.B4, value.B5, value.B6, value.B7,
            value.B8, value.B9, value.B10, value.B11, value.B12, value.B13, value.B14, value.B15,
        };
        return Guid.Parse(Convert.ToHexString(bytes).Insert(8, "-").Insert(13, "-").Insert(18, "-").Insert(23, "-"));
    }

    public static Uuid WriteUuid(Guid id)
    {
        var bytes = Convert.FromHexString(id.ToString("N"));
        return new Uuid
        {
            B0 = bytes[0], B1 = bytes[1], B2 = bytes[2], B3 = bytes[3],
            B4 = bytes[4], B5 = bytes[5], B6 = bytes[6], B7 = bytes[7],
            B8 = bytes[8], B9 = bytes[9], B10 = bytes[10], B11 = bytes[11],
            B12 = bytes[12], B13 = bytes[13], B14 = bytes[14], B15 = bytes[15],
        };
    }
}
