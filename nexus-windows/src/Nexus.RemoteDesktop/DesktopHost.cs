using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Text;

namespace Nexus.RemoteDesktop;

public sealed class DesktopHost : IDisposable
{
    readonly object gate = new();
    readonly DesktopSocket socket = new();
    readonly DesktopAllow allowed;
    readonly HashSet<uint> applied = new();
    DesktopCapture? capture;
    IPEndPoint? destination;
    /// The device that holds the screen now.
    Guid? viewer;
    IPEndPoint? pending;
    Guid? pendingId;
    string pendingName = "A computer";
    uint sessionId;
    uint frameId;
    uint lastMouse;
    bool running;
    readonly BlockingCollection<OutgoingFrame> outgoing = new();
    readonly PacketPacer pacer = new(Stopwatch.Frequency);
    Thread? receiveThread;
    Thread? captureThread;
    Thread? encodeThread;
    Thread? sendThread;
    List<DesktopPeer> peers = new();
    byte[]? localPublic;
    byte[]? sessionKey;
    Func<Guid, byte[], byte[]?>? agree;

    public event Action<string>? Hello;
    /// The viewer that holds the screen closed it. For a virtual display the monitor can go.
    public event Action? ViewerLeft;
    public event Action<string>? DisplayFailed;
    public event Action<string>? ViewerAccepted;

    /// Set for a virtual display host. Called with the viewer's screen in pixels and the frame rate,
    /// returns the new monitor. Capture starts only after it returns.
    public Func<int, int, int, DesktopDisplay>? DisplayRequested { get; set; }

    /// This computer's id, sent back to a viewer that probes the port.
    public Guid LocalId { get; set; }

    /// The rotating id sent back to a probe instead of LocalId.
    public Func<Guid?>? Presence { get; set; }

    /// Turns a probe's rotating id into the trusted viewer's id.
    public Func<Guid, Guid>? ResolvePresence { get; set; }
    (int Width, int Height)? pendingSize;
    int hostRate = 60;
    int preparing;
    readonly List<DesktopCapture> retired = new();

    public DesktopHost()
        : this(new DesktopAllow())
    {
    }

    internal DesktopHost(DesktopAllow allow)
    {
        allowed = allow;
    }

    /// Called whenever the trust list changes. A viewer that is no longer trusted (removed or blocked) loses the
    /// screen at once and is no longer let in without a question. Its next hello is refused: the core gives no
    /// key to a device it does not trust.
    public void KeepViewers(IReadOnlyCollection<Guid> trusted)
    {
        allowed.KeepOnly(trusted);
        IPEndPoint? gone = null;
        uint session;
        lock (gate)
        {
            session = sessionId;
            if (pendingId is Guid asking && !trusted.Contains(asking))
            {
                pending = null;
                pendingId = null;
            }

            if (viewer is Guid holding && !trusted.Contains(holding))
            {
                gone = destination;
                destination = null;
                viewer = null;
                sessionKey = null;
            }
        }

        if (gone is null)
        {
            return;
        }

        try
        {
            socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = session }, gone);
        }
        catch (Exception)
        {
        }

        if (DisplayRequested is not null)
        {
            RetireCapture();
            ViewerLeft?.Invoke();
        }
    }

    public ushort Start(int framesPerSecond = 60, DesktopDisplay? display = null, int outputWidth = 0, int outputHeight = 0)
    {
        hostRate = framesPerSecond >= 120 ? 120 : 60;
        capture = DisplayRequested is null ? new DesktopCapture(framesPerSecond, display, outputWidth, outputHeight) : null;
        var port = socket.Bind(DesktopTarget.Port);
        sessionId = (uint)Random.Shared.Next(1, int.MaxValue);
        running = true;
        receiveThread = new Thread(ReceiveLoop) { IsBackground = true, Name = "nexus-desktop-host" };
        captureThread = new Thread(CaptureLoop) { IsBackground = true, Name = "nexus-desktop-capture" };
        encodeThread = new Thread(EncodeLoop) { IsBackground = true, Name = "nexus-desktop-encode" };
        sendThread = new Thread(SendLoop) { IsBackground = true, Name = "nexus-desktop-send" };
        receiveThread.Start();
        captureThread.Start();
        encodeThread.Start();
        sendThread.Start();
        return port;
    }

    public void SetIdentity(byte[]? publicKey, Func<Guid, byte[], byte[]?>? agreeWith)
    {
        lock (gate)
        {
            localPublic = publicKey is { Length: 65 } ? publicKey : null;
            agree = agreeWith;
        }
    }

    public void SetPeers(IReadOnlyList<DesktopPeer> found)
    {
        lock (gate)
        {
            peers = found.ToList();
        }
    }

    public void SetFrameRate(int rate) => capture?.SetFrameRate(rate);

    public void Allow()
    {
        var provider = DisplayRequested;
        if (provider is null)
        {
            CompleteAllow();
            return;
        }

        (int Width, int Height) size;
        IPEndPoint? asking;
        lock (gate)
        {
            if (pendingSize is not { } wanted || pending is null)
            {
                return;
            }

            size = wanted;
            asking = pending;
        }

        if (Interlocked.Exchange(ref preparing, 1) == 1)
        {
            return;
        }

        ThreadPool.QueueUserWorkItem(_ =>
        {
            try
            {
                var current = capture;
                if (current is null || current.Width != size.Width || current.Height != size.Height)
                {
                    RetireCapture();
                    var display = provider(size.Width, size.Height, hostRate);
                    capture = new DesktopCapture(hostRate, display, size.Width, size.Height);
                }

                preparing = 0;
                CompleteAllow();
            }
            catch (Exception exception)
            {
                uint session;
                lock (gate)
                {
                    pending = null;
                    pendingId = null;
                    session = sessionId;
                }

                preparing = 0;
                try
                {
                    socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = session }, asking);
                }
                catch (Exception)
                {
                }

                DisplayFailed?.Invoke(exception is DesktopException desktop ? desktop.Message : exception.Message);
            }
        });
    }

    /// The capture threads may still hold the old capture for a moment, so it is closed a little later.
    void RetireCapture()
    {
        var old = capture;
        capture = null;
        if (old is null)
        {
            return;
        }

        old.Wake();
        lock (gate)
        {
            retired.Add(old);
        }

        ThreadPool.QueueUserWorkItem(_ =>
        {
            Thread.Sleep(2000);
            lock (gate)
            {
                if (!retired.Remove(old))
                {
                    return;
                }
            }

            try
            {
                old.Dispose();
            }
            catch (Exception)
            {
            }
        });
    }

    void CompleteAllow()
    {
        IPEndPoint? address;
        Guid? id;
        uint session;
        byte[] key;
        string name;
        lock (gate)
        {
            address = pending;
            id = pendingId ?? PeerId(pending);
            destination = pending;
            viewer = id;
            pending = null;
            pendingId = null;
            session = sessionId;
            key = localPublic ?? Array.Empty<byte>();
            name = pendingName;
        }

        if (address is not null)
        {
            allowed.Remember(id);
        }

        capture?.RequestKeyframe();
        if (address is not null)
        {
            socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Accept, Session = session, Payload = key }, address);
            ViewerAccepted?.Invoke(name);
        }
    }

    public void Reject()
    {
        IPEndPoint? address;
        uint session;
        lock (gate)
        {
            address = pending;
            pending = null;
            pendingId = null;
            session = sessionId;
        }

        if (address is not null)
        {
            socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = session }, address);
        }
    }

    public void Dispose()
    {
        running = false;
        capture?.Wake();
        IPEndPoint? ending;
        uint endingSession;
        lock (gate)
        {
            ending = destination ?? pending;
            endingSession = sessionId;
            destination = null;
            pending = null;
            viewer = null;
        }

        if (ending is not null)
        {
            try
            {
                socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = endingSession }, ending);
            }
            catch (Exception)
            {
            }
        }

        var captureDone = captureThread?.Join(TimeSpan.FromSeconds(5)) ?? true;
        var encodeDone = encodeThread?.Join(TimeSpan.FromSeconds(5)) ?? true;
        outgoing.CompleteAdding();
        var sendDone = sendThread?.Join(TimeSpan.FromSeconds(2)) ?? true;
        var receiveDone = receiveThread?.Join(TimeSpan.FromSeconds(2)) ?? true;
        if (receiveDone && sendDone)
        {
            try
            {
                socket.Dispose();
            }
            catch (Exception)
            {
            }
        }

        if (captureDone && encodeDone)
        {
            try
            {
                capture?.Dispose();
            }
            catch (Exception)
            {
            }

            capture = null;
            List<DesktopCapture> old;
            lock (gate)
            {
                old = retired.ToList();
                retired.Clear();
            }

            foreach (var item in old)
            {
                try
                {
                    item.Dispose();
                }
                catch (Exception)
                {
                }
            }
        }
    }

    void CaptureLoop()
    {
        while (running)
        {
            if (capture is null)
            {
                // A virtual display host has nothing to capture until a viewer asks for the monitor.
                Thread.Sleep(20);
                continue;
            }

            bool sending;
            lock (gate)
            {
                sending = destination is not null;
            }

            try
            {
                capture?.Grab(sending);
            }
            catch (Exception)
            {
            }

            try
            {
                PublishCursor();
            }
            catch (Exception)
            {
            }
        }

        try
        {
            capture?.ReleaseComposeAnchor();
        }
        catch (Exception)
        {
        }
    }

    void EncodeLoop()
    {
        var bufferSession = sessionId;
        while (running)
        {
            EncodedFrame? encoded;
            if (capture is null)
            {
                Thread.Sleep(20);
                continue;
            }

            try
            {
                encoded = capture?.EncodeNext();
            }
            catch (Exception)
            {
                continue;
            }

            if (encoded is null || capture is null || !running)
            {
                continue;
            }

            IPEndPoint? address;
            uint id;
            lock (gate)
            {
                address = destination;
                id = frameId++;
            }

            byte[]? key;
            lock (gate)
            {
                key = sessionKey;
            }

            if (address is null || key is not { Length: 32 })
            {
                continue;
            }

            try
            {
                outgoing.Add(new OutgoingFrame(encoded, address, bufferSession, id, (uint)DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), key));
            }
            catch (InvalidOperationException)
            {
            }
        }
    }

    void SendLoop()
    {
        foreach (var item in outgoing.GetConsumingEnumerable())
        {
            try
            {
                var packets = DesktopPacket.ProtectedVideoPackets(item.Session, item.Id, item.Timestamp, item.Frame.Width, item.Frame.Height, item.Frame.Keyframe, item.Frame.Payload);
                for (var index = 0; index < packets.Length; index++)
                {
                    PacketPacer.Wait(pacer.Next(Stopwatch.GetTimestamp()));
                    socket.Send(DesktopGuard.Protect(packets[index], item.Key), item.Address);
                }
            }
            catch (Exception)
            {
            }
        }
    }

    void ReceiveLoop()
    {
        var buffer = new byte[2048];
        while (running)
        {
            try
            {
                if (!socket.TryReceive(buffer, out var packet, out var remote) || packet is null || remote is null)
                {
                    continue;
                }

                var opened = DesktopGuard.Reveal(packet, SessionKey());
                if (opened is null)
                {
                    continue;
                }

                Receive(opened, remote);
            }
            catch (ObjectDisposedException)
            {
                break;
            }
            catch (Exception)
            {
                // One bad packet, or a list that changed under it, used to end this loop: the host then stopped
                // taking input and hellos until sharing was started again.
                if (!running)
                {
                    break;
                }
            }
        }
    }

    void Receive(DesktopPacket packet, IPEndPoint remote)
    {
        switch (packet.Kind)
        {
            case DesktopPacketKind.Hello:
                string name;
                bool busy;
                bool same;
                bool known;
                uint session;
                var trusted = false;
                Guid? caller = CallerId(packet.Payload);
                var peerKey = PeerPublic(packet.Payload);
                if (caller is Guid id && peerKey is not null)
                {
                    Func<Guid, byte[], byte[]?>? current;
                    lock (gate)
                    {
                        current = agree;
                    }

                    var secret = current?.Invoke(id, peerKey);
                    if (secret is { Length: 32 })
                    {
                        lock (gate)
                        {
                            sessionKey = secret;
                        }

                        trusted = true;
                    }
                }

                // A virtual display host takes only a hello that asks for a monitor and says how large.
                var wantsDisplay = (packet.Flags & DesktopPacket.VirtualDisplayFlag) != 0 && packet.Width >= 640 && packet.Height >= 480;
                if (DisplayRequested is not null && wantsDisplay)
                {
                    lock (gate)
                    {
                        pendingSize = (packet.Width & ~1, packet.Height & ~1);
                    }
                }

                // Only a trusted computer has a device key this PC agrees with. Anyone else is turned away without a prompt.
                if (!trusted || (DisplayRequested is not null && !wantsDisplay))
                {
                    lock (gate)
                    {
                        session = sessionId;
                    }

                    socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = session }, remote);
                    break;
                }

                lock (gate)
                {
                    same = destination is not null && destination.Address.Equals(remote.Address) && destination.Port == remote.Port;
                    busy = destination is not null;
                    session = sessionId;
                    var peer = peers.FirstOrDefault(item => SameAddress(item.Host, remote.Address));
                    name = peer?.Name ?? pendingName;
                    pendingId = caller ?? peer?.Id;
                    known = allowed.Known(pendingId);
                    if (!same && !(busy && !known))
                    {
                        pending = remote;
                        pendingName = name;
                    }
                }

                if (same)
                {
                    break;
                }

                if (busy && !known)
                {
                    socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = session }, remote);
                }
                else if (known)
                {
                    Allow();
                }
                else
                {
                    Hello?.Invoke(name);
                }

                break;
            case DesktopPacketKind.Probe:
                AnswerProbe(packet, remote);
                break;
            case DesktopPacketKind.Reject:
                // The viewer closed. Only the viewer that holds the screen can end it.
                if (!Accepted(remote))
                {
                    break;
                }

                lock (gate)
                {
                    destination = null;
                    viewer = null;
                }

                if (DisplayRequested is not null)
                {
                    RetireCapture();
                    ViewerLeft?.Invoke();
                }

                break;
            case DesktopPacketKind.RequestKeyframe:
                capture?.RequestKeyframeFromViewer();
                break;
            case DesktopPacketKind.MouseMove:
                if (!Accepted(remote) || !FrameAssembler.Newer(packet.FrameId, lastMouse))
                {
                    return;
                }

                lastMouse = packet.FrameId;
                Move(packet);
                break;
            case DesktopPacketKind.MouseButton:
            case DesktopPacketKind.Key:
            case DesktopPacketKind.Scroll:
                if (!Accepted(remote) || !Remember(packet.FrameId))
                {
                    return;
                }

                Apply(packet);
                break;
        }
    }

    Guid? PeerId(IPEndPoint? remote)
    {
        if (remote is null)
        {
            return null;
        }

        return peers.FirstOrDefault(item => SameAddress(item.Host, remote.Address))?.Id;
    }

    byte[]? SessionKey()
    {
        lock (gate)
        {
            return sessionKey;
        }
    }

    /// A trusted viewer that could not see mDNS, over a mesh network, asks whether this computer shares.
    /// The key is only checked here: the session key stays as it was until a hello.
    void AnswerProbe(DesktopPacket packet, IPEndPoint remote)
    {
        if (LocalId == Guid.Empty || CallerId(packet.Payload) is not Guid seen || PeerPublic(packet.Payload) is not { } peerKey)
        {
            return;
        }

        // The probe carries the viewer's rotating id and no key: the core knows the trusted viewer and its key.
        var caller = ResolvePresence?.Invoke(seen) ?? seen;

        Func<Guid, byte[], byte[]?>? current;
        lock (gate)
        {
            current = agree;
        }

        if (current?.Invoke(caller, peerKey) is not { Length: 32 })
        {
            return;
        }

        var mode = DisplayRequested is null ? "" : "display";
        socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Present, Payload = DesktopProbeMessage.Reply(Presence?.Invoke() ?? LocalId, mode) }, remote);
    }

    static Guid? CallerId(byte[] payload)
    {
        if (payload.Length < 36)
        {
            return null;
        }

        var text = Encoding.UTF8.GetString(payload, 0, 36);
        return Guid.TryParse(text, out var id) ? id : null;
    }

    static byte[]? PeerPublic(byte[] payload)
    {
        if (payload.Length < 101)
        {
            return null;
        }

        return payload[36..101];
    }

    static bool SameAddress(string host, IPAddress address)
    {
        return IPAddress.TryParse(host, out var parsed) && parsed.Equals(address);
    }

    bool Accepted(IPEndPoint remote)
    {
        lock (gate)
        {
            return destination is not null && destination.Address.Equals(remote.Address) && destination.Port == remote.Port;
        }
    }

    bool Remember(uint sequence)
    {
        lock (gate)
        {
            if (!applied.Add(sequence))
            {
                return false;
            }

            if (applied.Count > 128)
            {
                applied.RemoveWhere(item => FrameAssembler.Newer(sequence, unchecked(item + 64)) && sequence - item >= 128);
            }

            return true;
        }
    }

    void Move(DesktopPacket packet)
    {
        if (capture is null)
        {
            return;
        }

        var point = DesktopPointer.DisplayPosition(packet.Width, packet.Height, capture.Width, capture.Height, capture.Monitor);
        var x = (int)Math.Round(point.X);
        var y = (int)Math.Round(point.Y);
        capture.PlacePointer(x, y);
        DesktopInput.Move(x, y);
        PublishCursor();
    }

    void PublishCursor()
    {
        if (capture is null || !TrySession(out var session, out var address, out var key))
        {
            return;
        }

        var packets = capture.TakeCursor(session);
        for (var index = 0; index < packets.Length; index++)
        {
            socket.Send(DesktopGuard.Protect(packets[index], key), address);
        }
    }

    bool TrySession(out uint session, out IPEndPoint address, out byte[] key)
    {
        lock (gate)
        {
            session = sessionId;
            address = destination ?? new IPEndPoint(IPAddress.None, 0);
            key = sessionKey ?? Array.Empty<byte>();
            return destination is not null && sessionKey is { Length: 32 };
        }
    }

    void Apply(DesktopPacket packet)
    {
        if (capture is null)
        {
            return;
        }

        var point = DesktopPointer.DisplayPosition(packet.Width, packet.Height, capture.Width, capture.Height, capture.Monitor);
        var x = (int)Math.Round(point.X);
        var y = (int)Math.Round(point.Y);
        switch (packet.Kind)
        {
            case DesktopPacketKind.MouseButton:
            {
                var button = packet.Payload.Length > 0 ? packet.Payload[0] : (byte)0;
                var down = packet.Payload.Length > 1 && packet.Payload[1] == 1;
                capture.ExpectChange();
                DesktopInput.Button(x, y, button, down);
                break;
            }
            case DesktopPacketKind.Key:
            {
                if (packet.Payload.Length < 3)
                {
                    return;
                }

                var code = (ushort)((packet.Payload[0] << 8) | packet.Payload[1]);
                var down = packet.Payload[2] == 1;
                var modifiers = packet.Payload.Length >= 4 ? packet.Payload[3] : (byte)0;
                if (code == MacKeys.Language)
                {
                    if (down)
                    {
                        capture.ExpectChange();
                        DesktopInput.NextLanguage();
                    }

                    break;
                }

                code = MacKeys.SwapCommandAndControl(code);
                modifiers = MacKeys.SwapCommandAndControl(modifiers);
                if (MacKeys.TryMacToVirtualKey(code, out var virtualKey))
                {
                    capture.ExpectChange();
                    DesktopInput.Key(virtualKey, down, modifiers);
                }

                break;
            }
            case DesktopPacketKind.Scroll:
                if (packet.Payload.Length < 2)
                {
                    return;
                }

                var delta = (short)((packet.Payload[0] << 8) | packet.Payload[1]);
                capture.ExpectChange();
                DesktopInput.Scroll(delta);
                break;
        }
    }
}

sealed class OutgoingFrame
{
    public OutgoingFrame(EncodedFrame frame, IPEndPoint address, uint session, uint id, uint timestamp, byte[] key)
    {
        Frame = frame;
        Address = address;
        Session = session;
        Id = id;
        Timestamp = timestamp;
        Key = key;
    }

    public EncodedFrame Frame { get; }
    public IPEndPoint Address { get; }
    public uint Session { get; }
    public uint Id { get; }
    public uint Timestamp { get; }
    public byte[] Key { get; }
}
