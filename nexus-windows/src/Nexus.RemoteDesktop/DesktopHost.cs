using System.Net;

namespace Nexus.RemoteDesktop;

public sealed class DesktopHost : IDisposable
{
    readonly object gate = new();
    readonly DesktopSocket socket = new();
    readonly HashSet<uint> applied = new();
    DesktopCapture? capture;
    IPEndPoint? destination;
    IPEndPoint? pending;
    string pendingName = "A computer";
    uint sessionId;
    uint frameId;
    uint lastMouse;
    bool running;
    Thread? receiveThread;
    Thread? captureThread;
    List<DesktopPeer> peers = new();

    public event Action<string>? Hello;

    public ushort Start()
    {
        DesktopLog.Reset();
        DesktopLog.Write("host starting");
        capture = new DesktopCapture();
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

    public void Allow()
    {
        IPEndPoint? address;
        uint session;
        lock (gate)
        {
            address = pending;
            destination = pending;
            pending = null;
            session = sessionId;
        }

        capture?.RequestKeyframe();
        if (address is not null)
        {
            DesktopLog.Write($"viewer {address} accepted, session {session}");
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
            catch (Exception exception)
            {
                DesktopLog.Write($"capture stopped: {exception.Message}");
                break;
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

            if (address is null)
            {
                continue;
            }

            try
            {
                var timestamp = (uint)DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                var packets = encoded.Picture
                    ? DesktopPacket.VideoPackets(bufferSession, id, timestamp, encoded.Width, encoded.Height, encoded.Keyframe, encoded.Payload, encoded.Picture)
                    : DesktopPacket.ProtectedVideoPackets(bufferSession, id, timestamp, encoded.Width, encoded.Height, encoded.Keyframe, encoded.Payload);
                var video = 0;
                var parity = 0;
                for (var index = 0; index < packets.Length && running; index++)
                {
                    if (packets[index].Kind == DesktopPacketKind.Parity)
                    {
                        parity++;
                    }
                    else
                    {
                        video++;
                    }

                    socket.Send(packets[index], address);
                    if (index % 8 == 7)
                    {
                        Thread.Sleep(1);
                    }
                }

                var annex = encoded.Payload.Length >= 4 && encoded.Payload[0] == 0 && encoded.Payload[1] == 0 && (encoded.Payload[2] == 1 || (encoded.Payload[2] == 0 && encoded.Payload[3] == 1));
                var kind = encoded.Picture ? "jpeg" : "hevc";
                DesktopLog.Write($"sent {kind} frame {id} to {address} {encoded.Width}x{encoded.Height} {encoded.Payload.Length} bytes key={encoded.Keyframe} video={video} parity={parity} annex={annex}");
            }
            catch (Exception exception)
            {
                DesktopLog.Write($"send stopped: {exception.Message}");
                break;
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
                lock (gate)
                {
                    busy = destination is not null;
                    session = sessionId;
                    if (!busy)
                    {
                        pending = remote;
                        name = peers.FirstOrDefault(peer => peer.Host == remote.Address.ToString())?.Name ?? "A computer";
                        pendingName = name;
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
                else
                {
                    Hello?.Invoke(name);
                }

                break;
            case DesktopPacketKind.RequestKeyframe:
                capture?.RequestKeyframe();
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
