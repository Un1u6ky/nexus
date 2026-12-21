using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Text;

namespace Nexus.RemoteDesktop;

public sealed class DesktopHost : IDisposable
{
    readonly object gate = new();
    readonly DesktopSocket socket;
    readonly DesktopAllow allowed;
    readonly InputWindow applied = new();
    DesktopCapture? capture;
    IPEndPoint? destination;
    /// The device that holds the screen now.
    Guid? viewer;
    IPEndPoint? pending;
    Guid? pendingId;
    byte[]? pendingKey;
    uint pendingSession;
    /// Hellos the host answered with a challenge, by viewer address. Nothing else changes until one is answered.
    readonly Dictionary<string, DesktopChallenge> challenges = new();
    long lastViewer;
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
    HashSet<Guid> phones = new();
    HashSet<Guid> tablets = new();
    byte[]? localPublic;
    byte[]? sessionKey;
    /// The core's key for one session with a trusted device and a context, or null when it is not trusted.
    Func<Guid, byte[], byte[]?>? agree;

    /// Milliseconds without a packet from the viewer before the host lets it go.
    internal long ViewerTimeout { get; set; } = 10_000;

    /// The trusted device that holds the screen now.
    internal Guid? CurrentViewer
    {
        get
        {
            lock (gate)
            {
                return viewer;
            }
        }
    }

    internal DesktopAllow Allowed => allowed;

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

    internal DesktopHost(DesktopAllow allow, DesktopSocket? bound = null)
    {
        allowed = allow;
        socket = bound ?? new DesktopSocket();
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
                pendingKey = null;
            }

            foreach (var slot in challenges.Where(item => !trusted.Contains(item.Value.Device)).Select(item => item.Key).ToList())
            {
                challenges.Remove(slot);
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

    /// Trusted mobile devices may join a new virtual monitor without a screen-sharing prompt.
    public void SetPhones(IEnumerable<Guid> ids, IEnumerable<Guid> tabletIds)
    {
        lock (gate)
        {
            phones = ids.ToHashSet();
            tablets = tabletIds.Where(phones.Contains).ToHashSet();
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
                    pendingKey = null;
                    session = pendingSession;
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
        IPEndPoint? previous = null;
        uint previousSession;
        Guid id;
        uint session;
        byte[] key;
        string name;
        lock (gate)
        {
            if (pending is null || pendingId is not Guid asking || pendingKey is not { Length: 32 } proven)
            {
                return;
            }

            address = pending;
            id = asking;
            key = proven;
            if (destination is not null && !SameEndPoint(destination, address))
            {
                previous = destination;
            }

            previousSession = sessionId;
            destination = address;
            viewer = id;
            sessionKey = key;
            sessionId = pendingSession;
            session = sessionId;
            lastViewer = Environment.TickCount64;
            lastMouse = 0;
            applied.Reset();
            pending = null;
            pendingId = null;
            pendingKey = null;
            name = pendingName;
        }

        allowed.Remember(id);
        if (previous is not null)
        {
            SendQuietly(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = previousSession }, previous);
        }

        capture?.RequestKeyframe();
        SendAccept(address, session, key);
        ViewerAccepted?.Invoke(name);
    }

    void SendAccept(IPEndPoint address, uint session, byte[] key)
    {
        var accept = new DesktopPacket { Kind = DesktopPacketKind.Accept, Session = session };
        SendQuietly(DesktopGuard.Protect(accept, key), address);
    }

    void SendQuietly(DesktopPacket packet, IPEndPoint address)
    {
        try
        {
            socket.Send(packet, address);
        }
        catch (Exception)
        {
        }
    }

    public void Reject()
    {
        IPEndPoint? address;
        uint session;
        lock (gate)
        {
            address = pending;
            session = pendingSession;
            pending = null;
            pendingId = null;
            pendingKey = null;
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
            pendingKey = null;
            viewer = null;
            sessionKey = null;
            challenges.Clear();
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
            uint bufferSession;
            byte[]? key;
            lock (gate)
            {
                address = destination;
                id = frameId++;
                bufferSession = sessionId;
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
                if (socket.TryReceive(buffer, out var packet, out var remote) && packet is not null && remote is not null)
                {
                    Receive(packet, remote);
                }

                DropSilentViewer();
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

    internal void Receive(DesktopPacket raw, IPEndPoint remote)
    {
        switch (raw.Kind)
        {
            case DesktopPacketKind.Hello:
                AnswerHello(raw, remote);
                return;
            case DesktopPacketKind.Answer:
                TakeAnswer(raw, remote);
                return;
            case DesktopPacketKind.Probe:
                AnswerProbe(raw, remote);
                return;
            case DesktopPacketKind.Reject:
                // The viewer closed. Only the viewer that holds the screen can end it, and only its own session.
                bool ended;
                lock (gate)
                {
                    ended = destination is not null && SameEndPoint(destination, remote) && raw.Session == sessionId;
                    if (ended)
                    {
                        destination = null;
                        viewer = null;
                        sessionKey = null;
                    }
                }

                if (ended && DisplayRequested is not null)
                {
                    RetireCapture();
                    ViewerLeft?.Invoke();
                }

                return;
            case DesktopPacketKind.Accept:
            case DesktopPacketKind.Challenge:
            case DesktopPacketKind.Present:
                return;
        }

        // Everything else is sealed with this session's key and comes from the viewer that holds the screen.
        byte[]? key;
        uint session;
        lock (gate)
        {
            if (destination is null || !SameEndPoint(destination, remote) || raw.Session != sessionId)
            {
                return;
            }

            key = sessionKey;
            session = sessionId;
        }

        if (DesktopGuard.Reveal(raw, key) is not { } packet || key is null)
        {
            return;
        }

        lock (gate)
        {
            lastViewer = Environment.TickCount64;
        }

        switch (packet.Kind)
        {
            case DesktopPacketKind.RequestKeyframe:
                capture?.RequestKeyframeFromViewer();
                break;
            case DesktopPacketKind.Keepalive:
                // Answered, so a viewer whose key went out of step hears silence and says hello again.
                SendQuietly(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Keepalive, Session = session }, key), remote);
                break;
            case DesktopPacketKind.MouseMove:
                if (!FrameAssembler.Newer(packet.FrameId, lastMouse))
                {
                    return;
                }

                lastMouse = packet.FrameId;
                Move(packet);
                break;
            case DesktopPacketKind.MouseButton:
            case DesktopPacketKind.Key:
            case DesktopPacketKind.Scroll:
                if (!Remember(packet.FrameId))
                {
                    return;
                }

                Apply(packet);
                break;
        }
    }

    /// An open hello names a rotating id and a nonce. The core says whether it is a trusted device and gives the key
    /// for this session; the host only answers with its own nonce. A recorded hello sent again changes nothing.
    void AnswerHello(DesktopPacket packet, IPEndPoint remote)
    {
        if (!DesktopHandshake.ReadHello(packet.Payload, out var seen, out var viewerNonce))
        {
            return;
        }

        var caller = ResolvePresence?.Invoke(seen) ?? seen;
        var hostNonce = DesktopHandshake.Nonce();
        Func<Guid, byte[], byte[]?>? current;
        lock (gate)
        {
            current = agree;
        }

        var key = current?.Invoke(caller, DesktopHandshake.Context(viewerNonce, hostNonce));
        // A virtual display host takes only a hello that asks for a monitor and says how large.
        var wantsDisplay = (packet.Flags & DesktopPacket.VirtualDisplayFlag) != 0 && packet.Width >= 640 && packet.Height >= 480;
        if (key is not { Length: 32 } || (DisplayRequested is not null && !wantsDisplay))
        {
            SendQuietly(new DesktopPacket { Kind = DesktopPacketKind.Reject }, remote);
            return;
        }

        (int Width, int Height)? size = DisplayRequested is not null ? (packet.Width & ~1, packet.Height & ~1) : null;
        var session = (uint)Random.Shared.NextInt64(1, uint.MaxValue);
        var now = Environment.TickCount64;
        var slot = Slot(remote);
        lock (gate)
        {
            foreach (var old in challenges.Where(item => now - item.Value.Made >= 10_000).Select(item => item.Key).ToList())
            {
                challenges.Remove(old);
            }

            if (challenges.Count >= 16 && !challenges.ContainsKey(slot))
            {
                return;
            }

            challenges[slot] = new DesktopChallenge(caller, session, key, size, now);
        }

        SendQuietly(new DesktopPacket { Kind = DesktopPacketKind.Challenge, Session = session, Payload = hostNonce }, remote);
    }

    /// The viewer sealed its answer with the session key: it holds the trusted device's key. Only now does the host
    /// ask the person, switch the key, or move the picture to this address.
    void TakeAnswer(DesktopPacket packet, IPEndPoint remote)
    {
        var slot = Slot(remote);
        DesktopChallenge challenge;
        lock (gate)
        {
            if (!challenges.TryGetValue(slot, out var found) || found.Session != packet.Session || Environment.TickCount64 - found.Made >= 10_000)
            {
                return;
            }

            challenge = found;
        }

        if (DesktopGuard.Reveal(packet, challenge.Key) is null)
        {
            return;
        }

        var outcome = AnswerOutcome.Wait;
        var name = "A computer";
        lock (gate)
        {
            challenges.Remove(slot);
            var mobile = phones.Contains(challenge.Device);
            // A proven trusted tablet may join an already shared desktop; ordinary phones automatically join virtual displays only.
            var known = DesktopTarget.AdmitsWithoutPrompt(allowed.Known(challenge.Device), mobile,
                tablets.Contains(challenge.Device), DisplayRequested is not null);
            if (destination is not null && SameEndPoint(destination, remote) && viewer == challenge.Device)
            {
                // The same viewer again, for example after its accept was lost: it moves to the new key.
                sessionKey = challenge.Key;
                sessionId = challenge.Session;
                lastViewer = Environment.TickCount64;
                lastMouse = 0;
                applied.Reset();
                outcome = AnswerOutcome.Again;
            }
            else if (destination is not null && !known)
            {
                outcome = AnswerOutcome.Busy;
            }
            else
            {
                if (challenge.Size is { } wanted)
                {
                    pendingSize = wanted;
                }

                var asked = pending is not null && SameEndPoint(pending, remote) && pendingId == challenge.Device;
                pending = remote;
                pendingId = challenge.Device;
                pendingKey = challenge.Key;
                pendingSession = challenge.Session;
                var peer = peers.FirstOrDefault(item => item.Id == challenge.Device)
                    ?? peers.FirstOrDefault(item => SameAddress(item.Host, remote.Address));
                name = peer?.Name ?? DesktopText.Translate("A computer");
                pendingName = name;
                outcome = known ? AnswerOutcome.Allow : asked ? AnswerOutcome.Wait : AnswerOutcome.Ask;
            }
        }

        switch (outcome)
        {
            case AnswerOutcome.Again:
                capture?.RequestKeyframe();
                SendAccept(remote, challenge.Session, challenge.Key);
                break;
            case AnswerOutcome.Busy:
                SendQuietly(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = challenge.Session }, remote);
                break;
            case AnswerOutcome.Allow:
                Allow();
                break;
            case AnswerOutcome.Ask:
                Hello?.Invoke(name);
                break;
        }
    }

    enum AnswerOutcome
    {
        Wait,
        Again,
        Busy,
        Allow,
        Ask,
    }

    /// A viewer that sent nothing for the timeout, not even its keepalive, is gone.
    internal void DropSilentViewer()
    {
        IPEndPoint? gone;
        uint session;
        lock (gate)
        {
            if (destination is null || Environment.TickCount64 - lastViewer <= ViewerTimeout)
            {
                return;
            }

            gone = destination;
            session = sessionId;
            destination = null;
            viewer = null;
            sessionKey = null;
        }

        SendQuietly(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = session }, gone);
        if (DisplayRequested is not null)
        {
            RetireCapture();
            ViewerLeft?.Invoke();
        }
    }

    static string Slot(IPEndPoint remote) => remote.Address + ":" + remote.Port;

    static bool SameEndPoint(IPEndPoint left, IPEndPoint right) => left.Address.Equals(right.Address) && left.Port == right.Port;

    /// A trusted viewer that could not see mDNS, over a mesh network, asks whether this computer shares.
    /// The probe carries the viewer's rotating id and no key: the core knows whether it is a trusted device.
    void AnswerProbe(DesktopPacket packet, IPEndPoint remote)
    {
        if (LocalId == Guid.Empty || CallerId(packet.Payload) is not Guid seen)
        {
            return;
        }

        var caller = ResolvePresence?.Invoke(seen) ?? seen;
        Func<Guid, byte[], byte[]?>? current;
        lock (gate)
        {
            current = agree;
        }

        if (current?.Invoke(caller, "NXRD-PROBE"u8.ToArray()) is not { Length: 32 })
        {
            return;
        }

        var mode = DisplayRequested is null ? "" : "display";
        SendQuietly(new DesktopPacket { Kind = DesktopPacketKind.Present, Payload = DesktopProbeMessage.Reply(Presence?.Invoke() ?? LocalId, mode) }, remote);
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

    static bool SameAddress(string host, IPAddress address)
    {
        return IPAddress.TryParse(host, out var parsed) && parsed.Equals(address);
    }

    bool Remember(uint sequence)
    {
        lock (gate)
        {
            return applied.Accept(sequence);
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

sealed record DesktopChallenge(Guid Device, uint Session, byte[] Key, (int Width, int Height)? Size, long Made);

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
