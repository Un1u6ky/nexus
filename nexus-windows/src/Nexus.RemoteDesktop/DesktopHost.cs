using System.Net;
using System.Text;

namespace Nexus.RemoteDesktop;

public sealed class DesktopHost : IDisposable
{
    readonly object gate = new();
    readonly DesktopSocket socket = new();
    readonly DesktopAllow allowed = new();
    readonly HashSet<uint> applied = new();
    DesktopCapture? capture;
    IPEndPoint? destination;
    IPEndPoint? pending;
    Guid? pendingId;
    string pendingName = "A computer";
    uint sessionId;
    uint frameId;
    uint lastMouse;
    uint lastReveal = uint.MaxValue;
    bool running;
    Thread? receiveThread;
    Thread? captureThread;
    Thread? encodeThread;
    List<DesktopPeer> peers = new();
    byte[]? localPublic;
    byte[]? sessionKey;
    Func<Guid, byte[], byte[]?>? agree;

    public event Action<string>? Hello;

    public ushort Start(int framesPerSecond = 60)
    {
        capture = new DesktopCapture(framesPerSecond);
        var port = socket.Bind();
        sessionId = (uint)Random.Shared.Next(1, int.MaxValue);
        running = true;
        receiveThread = new Thread(ReceiveLoop) { IsBackground = true, Name = "nexus-desktop-host" };
        captureThread = new Thread(CaptureLoop) { IsBackground = true, Name = "nexus-desktop-capture" };
        encodeThread = new Thread(EncodeLoop) { IsBackground = true, Name = "nexus-desktop-encode" };
        receiveThread.Start();
        captureThread.Start();
        encodeThread.Start();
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
        IPEndPoint? address;
        Guid? id;
        uint session;
        byte[] key;
        lock (gate)
        {
            address = pending;
            id = pendingId ?? PeerId(pending);
            destination = pending;
            pending = null;
            pendingId = null;
            session = sessionId;
            key = localPublic ?? Array.Empty<byte>();
        }

        if (address is not null)
        {
            allowed.Remember(id, address.Address);
        }

        capture?.RequestKeyframe();
        if (address is not null)
        {
            DesktopLog.Line("host", "accept", "key=0");
            socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Accept, Session = session, Payload = key }, address);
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
        var receiveDone = receiveThread?.Join(TimeSpan.FromSeconds(2)) ?? true;
        if (receiveDone)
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
        }
    }

    void CaptureLoop()
    {
        while (running)
        {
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
        }
    }

    void EncodeLoop()
    {
        var bufferSession = sessionId;
        while (running)
        {
            EncodedFrame? encoded;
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

            var keyBit = encoded.Keyframe ? 1 : 0;
            DesktopLog.Line("host", "encode", $"frame={id} key={keyBit} bytes={encoded.Payload.Length} w={encoded.Width} h={encoded.Height}");
            if (address is null || key is not { Length: 32 })
            {
                DesktopLog.Line("host", "drop", $"frame={id} key={keyBit} reason=no-key");
                continue;
            }

            try
            {
                var timestamp = (uint)DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                var packets = encoded.Picture
                    ? DesktopPacket.VideoPackets(bufferSession, id, timestamp, encoded.Width, encoded.Height, encoded.Keyframe, encoded.Payload, encoded.Picture)
                    : DesktopPacket.ProtectedVideoPackets(bufferSession, id, timestamp, encoded.Width, encoded.Height, encoded.Keyframe, encoded.Payload);
                for (var index = 0; index < packets.Length && running; index++)
                {
                    socket.Send(DesktopGuard.Protect(packets[index], key), address);
                }

                DesktopLog.Line("host", "send", $"frame={id} key={keyBit} packets={packets.Length} to={address}");
            }
            catch (Exception)
            {
                DesktopLog.Line("host", "drop", $"frame={id} key={keyBit} reason=socket");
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
                    if (packet.Kind == DesktopPacketKind.RequestKeyframe)
                    {
                        DesktopLog.Line("host", "drop", "key=1 reason=reveal");
                    }
                    else if (packet.Kind is DesktopPacketKind.Video or DesktopPacketKind.Parity or DesktopPacketKind.Parity2 && packet.FrameId != lastReveal)
                    {
                        lastReveal = packet.FrameId;
                        DesktopLog.Line("host", "drop", $"frame={packet.FrameId} key={(packet.IsKeyframe ? 1 : 0)} reason=reveal");
                    }

                    continue;
                }

                Receive(opened, remote);
            }
            catch (Exception)
            {
                break;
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
                DesktopLog.Line("host", "hello", "key=0");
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

                        DesktopLog.Line("host", "agree", "key=0");
                    }
                    else
                    {
                        DesktopLog.Line("host", "drop", "key=0 reason=agree");
                    }
                }

                lock (gate)
                {
                    same = destination is not null && destination.Address.Equals(remote.Address) && destination.Port == remote.Port;
                    busy = destination is not null;
                    session = sessionId;
                    var peer = peers.FirstOrDefault(item => SameAddress(item.Host, remote.Address));
                    name = peer?.Name ?? pendingName;
                    pendingId = caller ?? peer?.Id;
                    known = allowed.Known(pendingId, remote.Address);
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
            case DesktopPacketKind.RequestKeyframe:
                if (capture?.RequestKeyframeFromViewer() == true)
                {
                    DesktopLog.Line("host", "keyframe", "key=1");
                }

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
                var button = packet.Payload.Length > 0 ? packet.Payload[0] : (byte)0;
                var down = packet.Payload.Length > 1 && packet.Payload[1] == 1;
                capture.ExpectChange();
                DesktopInput.Button(x, y, button, down);
                break;
            case DesktopPacketKind.Key:
                if (packet.Payload.Length < 3)
                {
                    return;
                }

                var code = (ushort)((packet.Payload[0] << 8) | packet.Payload[1]);
                if (MacKeys.TryMacToVirtualKey(code, out var virtualKey))
                {
                    capture.ExpectChange();
                    DesktopInput.Key(virtualKey, packet.Payload[2] == 1);
                }

                break;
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
