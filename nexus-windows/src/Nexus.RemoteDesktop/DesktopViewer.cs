using System.Net;
using System.Text;

namespace Nexus.RemoteDesktop;

public sealed class DesktopViewer : IDisposable
{
    readonly object gate = new();
    DesktopSocket? socket;
    IPEndPoint? host;
    FrameAssembler assembler = new();
    DesktopPicture picture = new();
    uint sequence;
    uint lastRecv = uint.MaxValue;
    uint lastReveal = uint.MaxValue;
    int frameWidth;
    int frameHeight;
    bool running;
    bool accepted;
    bool naturalScroll;
    volatile bool interrupted;
    long nextHello;
    long lastVideo;
    long keyframeRequestedAt;
    bool keyframeWaiting;
    Guid? localId;
    Guid? peerId;
    byte[]? localPublic;
    byte[]? sessionKey;
    Func<Guid, byte[], byte[]?>? agree;

    public event Action<string>? Status;
    public event Action? Picture;
    public bool Interrupted => interrupted;
    public bool Accepted => accepted;
    public bool Running => running;

    public bool HasRecentVideo(int milliseconds) => lastVideo != 0 && Environment.TickCount64 - Volatile.Read(ref lastVideo) < milliseconds;

    public void SetIdentity(byte[]? publicKey, Func<Guid, byte[], byte[]?>? agreeWith)
    {
        lock (gate)
        {
            localPublic = publicKey is { Length: 65 } ? publicKey : null;
            agree = agreeWith;
        }
    }

    public void Open(string hostAddress, ushort port, Guid? caller = null, Guid? remoteId = null)
    {
        Close();
        if (!IPAddress.TryParse(hostAddress, out var address))
        {
            throw new DesktopException("The computer address could not be used.");
        }

        localId = caller;
        peerId = remoteId;

        var opened = new DesktopSocket();
        opened.Bind();
        socket = opened;
        host = new IPEndPoint(address, port);
        running = true;
        accepted = false;
        naturalScroll = false;
        interrupted = false;
        lastVideo = 0;
        DesktopLog.Line("viewer", "hello", "key=0");
        opened.Send(HelloPacket(), host);
        nextHello = Environment.TickCount64 + 500;
    }

    public void Attach(IntPtr window) => picture.Attach(window);

    public void Resize(int width, int height) => picture.Resize(width, height);

    public bool Incoming => running && socket?.Incoming == true;

    public void ArmWait() => socket?.ArmWait();

    public void Wait(int milliseconds) => socket?.Wait(milliseconds);

    public void Pump(Action? releaseInput)
    {
        if (!running || socket is null)
        {
            return;
        }

        if (sessionKey is not { Length: 32 } && Environment.TickCount64 >= nextHello)
        {
            DesktopLog.Line("viewer", "hello", "key=0");
            Send(HelloPacket());
            nextHello = Environment.TickCount64 + 500;
        }

        var ready = new List<AssembledFrame>();
        var needKeyframe = false;
        var buffer = new byte[2048];
        while (running && socket.TryTake(buffer, out var packet, out _) && packet is not null)
        {
            Receive(packet, ready, ref needKeyframe);
        }

        socket.Rest();
        releaseInput?.Invoke();
        if (!running || ready.Count == 0)
        {
            return;
        }

        if (needKeyframe)
        {
            RequestKeyframe();
        }

        for (var index = 0; index < ready.Count; index++)
        {
            releaseInput?.Invoke();
            if (!running)
            {
                return;
            }

            var frame = ready[index];
            var last = index == ready.Count - 1;
            var shownKey = frame.IsKeyframe ? 1 : 0;
            if (!picture.HasWindow)
            {
                DesktopLog.Line("viewer", "drop", $"frame={frame.Id} key={shownKey} reason=window");
                continue;
            }

            if (frame.IsPicture)
            {
                if (last && picture.ShowJpeg(frame.Payload))
                {
                    DesktopLog.Line("viewer", "show", $"frame={frame.Id} key=0");
                    Picture?.Invoke();
                }

                continue;
            }

            if (!picture.Show(frame, last))
            {
                DesktopLog.Line("viewer", "drop", $"frame={frame.Id} key={shownKey} reason=decode");
                if (picture.NeedsGpuTexture)
                {
                    Status?.Invoke("This PC has no hardware HEVC decoder.");
                    return;
                }

                RequestKeyframe();
                return;
            }

            DesktopLog.Line("viewer", "show", $"frame={frame.Id} key={shownKey}");
            if (frame.IsKeyframe)
            {
                keyframeWaiting = false;
            }

            if (last)
            {
                Picture?.Invoke();
            }
        }
    }

    public void Move(double viewX, double viewY, double viewWidth, double viewHeight)
    {
        if (!accepted || frameWidth <= 0 || frameHeight <= 0)
        {
            return;
        }

        var point = DesktopPointer.FramePosition(viewX, viewY, viewWidth, viewHeight, frameWidth, frameHeight);
        Send(new DesktopPacket { Kind = DesktopPacketKind.MouseMove, FrameId = NextSequence(), Width = point.X, Height = point.Y });
    }

    public void Button(byte button, bool down, double viewX, double viewY, double viewWidth, double viewHeight)
    {
        if (!accepted || frameWidth <= 0 || frameHeight <= 0)
        {
            return;
        }

        var point = DesktopPointer.FramePosition(viewX, viewY, viewWidth, viewHeight, frameWidth, frameHeight);
        Send(new DesktopPacket
        {
            Kind = DesktopPacketKind.MouseButton,
            FrameId = NextSequence(),
            Width = point.X,
            Height = point.Y,
            Payload = new[] { button, (byte)(down ? 1 : 0) },
        });
    }

    public void Key(ushort code, bool down)
    {
        if (!accepted)
        {
            return;
        }

        Send(new DesktopPacket
        {
            Kind = DesktopPacketKind.Key,
            FrameId = NextSequence(),
            Payload = new byte[] { (byte)(code >> 8), (byte)code, (byte)(down ? 1 : 0) },
        });
    }

    public void Scroll(short delta)
    {
        if (!accepted)
        {
            return;
        }

        if (naturalScroll && delta != short.MinValue)
        {
            delta = (short)-delta;
        }

        var bits = (ushort)delta;
        Send(new DesktopPacket
        {
            Kind = DesktopPacketKind.Scroll,
            FrameId = NextSequence(),
            Payload = new byte[] { (byte)(bits >> 8), (byte)bits },
        });
    }

    public void Close()
    {
        running = false;
        socket?.Dispose();
        socket = null;
        host = null;
        picture.Dispose();
        picture = new DesktopPicture();
    }

    public void Dispose() => Close();

    void Receive(DesktopPacket packet, List<AssembledFrame> ready, ref bool needKeyframe)
    {
        switch (packet.Kind)
        {
            case DesktopPacketKind.Accept:
                accepted = true;
                naturalScroll = (packet.Flags & DesktopPacket.NaturalScrollFlag) != 0;
                var agreed = false;
                if (packet.Payload.Length == 65 && peerId is Guid remote)
                {
                    var secret = agree?.Invoke(remote, packet.Payload);
                    if (secret is { Length: 32 })
                    {
                        sessionKey = secret;
                        agreed = true;
                    }
                }

                DesktopLog.Line("viewer", "accept", "key=0 agreed=" + (agreed ? "1" : "0"));
                Status?.Invoke("Connected.");
                if (sessionKey is { Length: 32 })
                {
                    RequestKeyframe();
                }

                break;
            case DesktopPacketKind.Reject:
                if (accepted)
                {
                    Interrupt();
                }
                else
                {
                    running = false;
                    Status?.Invoke("The other computer declined the screen.");
                }

                break;
            case DesktopPacketKind.Video:
            case DesktopPacketKind.Parity:
            case DesktopPacketKind.Parity2:
                var revealed = DesktopGuard.Reveal(packet, sessionKey);
                if (revealed is null)
                {
                    if (packet.FrameId != lastReveal)
                    {
                        lastReveal = packet.FrameId;
                        DesktopLog.Line("viewer", "drop", $"frame={packet.FrameId} key={(packet.IsKeyframe ? 1 : 0)} reason=reveal");
                    }

                    return;
                }

                packet = revealed;
                if (packet.FrameId != lastRecv)
                {
                    lastRecv = packet.FrameId;
                    DesktopLog.Line("viewer", "recv", $"frame={packet.FrameId} key={(packet.IsKeyframe ? 1 : 0)}");
                }
                Volatile.Write(ref lastVideo, Environment.TickCount64);
                if (packet.Width != 0)
                {
                    frameWidth = packet.Width;
                }

                if (packet.Height != 0)
                {
                    frameHeight = packet.Height;
                }

                var frame = assembler.Ingest(packet);
                if (assembler.ReplacedUnfinishedFrame)
                {
                    DesktopLog.Line("viewer", "drop", $"frame={assembler.ReplacedId} key={(assembler.ReplacedKeyframe ? 1 : 0)} reason=replaced missing={assembler.ReplacedMissing}");
                }

                if (frame is null)
                {
                    return;
                }

                DesktopLog.Line("viewer", "frame", $"frame={frame.Id} key={(frame.IsKeyframe ? 1 : 0)} bytes={frame.Payload.Length}");

                if (assembler.ReplacedUnfinishedFrame && !frame.IsKeyframe)
                {
                    needKeyframe = true;
                }

                if (frame.IsPicture || frame.IsKeyframe)
                {
                    ready.Clear();
                    if (frame.IsKeyframe)
                    {
                        needKeyframe = false;
                    }
                }

                ready.Add(frame);
                break;
        }
    }

    public void RemoteStopped() => Interrupt();

    void Interrupt()
    {
        if (interrupted)
        {
            return;
        }

        interrupted = true;
        running = false;
        Status?.Invoke("The other computer stopped sharing.");
    }

    DesktopPacket HelloPacket()
    {
        var payload = new List<byte>();
        if (localId is Guid id)
        {
            payload.AddRange(Encoding.UTF8.GetBytes(id.ToString("D")));
        }

        if (localPublic is { Length: 65 })
        {
            payload.AddRange(localPublic);
        }

        return new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = payload.ToArray() };
    }

    public void AskKeyframe() => RequestKeyframe();

    void RequestKeyframe()
    {
        var now = Environment.TickCount64;
        if (keyframeWaiting && now - keyframeRequestedAt < 1000)
        {
            return;
        }

        keyframeWaiting = true;
        keyframeRequestedAt = now;
        DesktopLog.Line("viewer", "keyframe", "key=1");
        Send(new DesktopPacket { Kind = DesktopPacketKind.RequestKeyframe });
    }

    uint NextSequence()
    {
        lock (gate)
        {
            sequence++;
            return sequence;
        }
    }

    void Send(DesktopPacket packet)
    {
        if (socket is null || host is null)
        {
            return;
        }

        if (packet.Kind is not DesktopPacketKind.Hello && sessionKey is not { Length: 32 })
        {
            return;
        }

        socket.Send(DesktopGuard.Protect(packet, sessionKey), host);
    }
}
