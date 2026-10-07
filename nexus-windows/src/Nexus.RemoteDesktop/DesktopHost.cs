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
    long lastFrameAt;
    long quietSince;
    long lastQuietLog;
    uint sessionId;
    uint frameId;
    uint lastMouse;
    bool running;
    Thread? receiveThread;
    Thread? captureThread;
    List<DesktopPeer> peers = new();

    public event Action<string>? Hello;

    public ushort Start(int framesPerSecond = 60)
    {
        DesktopLog.Reset();
        capture = new DesktopCapture(framesPerSecond);
        var port = socket.Bind();
        sessionId = (uint)Random.Shared.Next(1, int.MaxValue);
        running = true;
        receiveThread = new Thread(ReceiveLoop) { IsBackground = true, Name = "nexus-desktop-host" };
        captureThread = new Thread(CaptureLoop) { IsBackground = true, Name = "nexus-desktop-capture" };
        receiveThread.Start();
        captureThread.Start();
        return port;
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
        lock (gate)
        {
            address = pending;
            id = pendingId ?? PeerId(pending);
            destination = pending;
            pending = null;
            pendingId = null;
            session = sessionId;
        }

        if (address is not null)
        {
            allowed.Remember(id, address.Address);
            DesktopLog.Write($"allow {address.Address} {id}");
        }

        capture?.RequestKeyframe();
        if (address is not null)
        {
            DesktopLog.Write($"accept {address} session {session}");
            socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Accept, Session = session }, address);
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

        if (captureDone)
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
        var bufferSession = sessionId;
        while (running)
        {
            bool sending;
            lock (gate)
            {
                sending = destination is not null;
            }

            EncodedFrame? encoded;
            try
            {
                encoded = capture?.Grab(sending);
            }
            catch (Exception error)
            {
                DesktopLog.Write($"grab failed {error.GetType().Name}: {error.Message}");
                continue;
            }

            var now = Environment.TickCount64;
            if (encoded is null || capture is null || !running)
            {
                if (sending && encoded is null)
                {
                    if (quietSince == 0)
                    {
                        quietSince = now;
                    }
                    else if (now - quietSince >= 400 && now - lastQuietLog >= 1000)
                    {
                        lastQuietLog = now;
                        DesktopLog.Write($"quiet {now - quietSince}ms");
                    }
                }

                continue;
            }

            quietSince = 0;
            var gap = lastFrameAt == 0 ? 0 : now - lastFrameAt;
            lastFrameAt = now;

            IPEndPoint? address;
            uint id;
            lock (gate)
            {
                address = destination;
                id = frameId++;
            }

            if (address is null)
            {
                continue;
            }

            DesktopLog.Write($"frame {id} {encoded.Width}x{encoded.Height} key={encoded.Keyframe} bytes={encoded.Payload.Length} gap={gap}ms");
            var started = Environment.TickCount64;
            var sent = 0;
            try
            {
                var timestamp = (uint)DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                var packets = encoded.Picture
                    ? DesktopPacket.VideoPackets(bufferSession, id, timestamp, encoded.Width, encoded.Height, encoded.Keyframe, encoded.Payload, encoded.Picture)
                    : DesktopPacket.ProtectedVideoPackets(bufferSession, id, timestamp, encoded.Width, encoded.Height, encoded.Keyframe, encoded.Payload);
                for (var index = 0; index < packets.Length && running; index++)
                {
                    socket.Send(packets[index], address);
                    sent++;
                    if (index % 8 == 7)
                    {
                        Thread.Sleep(1);
                    }
                }

                DesktopLog.Write($"sent {id} {sent}/{packets.Length} key={encoded.Keyframe} {Environment.TickCount64 - started}ms");
            }
            catch (Exception error)
            {
                DesktopLog.Write($"send failed {id} {sent} {error.GetType().Name}: {error.Message}");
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

                Receive(packet, remote);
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
                uint session;
                Guid? caller = CallerId(packet.Payload);
                lock (gate)
                {
                    busy = destination is not null;
                    session = sessionId;
                    if (!busy)
                    {
                        pending = remote;
                        var peer = peers.FirstOrDefault(item => SameAddress(item.Host, remote.Address));
                        name = peer?.Name ?? "A computer";
                        pendingName = name;
                        pendingId = caller ?? peer?.Id;
                    }
                    else
                    {
                        name = pendingName;
                    }
                }

                if (busy)
                {
                    socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = session }, remote);
                }
                else if (allowed.Known(pendingId, remote.Address))
                {
                    DesktopLog.Write($"known {remote.Address} {pendingId}");
                    Allow();
                }
                else
                {
                    Hello?.Invoke(name);
                }

                break;
            case DesktopPacketKind.RequestKeyframe:
                DesktopLog.Write("viewer asked for a keyframe");
                capture?.RequestKeyframe();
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

    static Guid? CallerId(byte[] payload)
    {
        if (payload.Length == 0)
        {
            return null;
        }

        var text = Encoding.UTF8.GetString(payload);
        return Guid.TryParse(text, out var id) ? id : null;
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
        DesktopInput.Move((int)Math.Round(point.X), (int)Math.Round(point.Y));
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
                    DesktopInput.Key(virtualKey, packet.Payload[2] == 1);
                }

                break;
            case DesktopPacketKind.Scroll:
                if (packet.Payload.Length < 2)
                {
                    return;
                }

                var delta = (short)((packet.Payload[0] << 8) | packet.Payload[1]);
                DesktopInput.Scroll(delta);
                break;
        }
    }
}
