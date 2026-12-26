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
    FrameRateMeter frameRate;
    Guid? localId;
    Guid? peerId;
    byte[]? localPublic;
    byte[]? sessionKey;
    uint session;
    byte[] helloNonce = Array.Empty<byte>();
    /// The keys of the challenges this viewer answered, by session. The host's accept names the one it took.
    readonly Dictionary<uint, byte[]> offered = new();
    long lastHeard;
    long nextKeepalive;
    /// The core's key for one session with a trusted device and a context, or null when it is not trusted.
    Func<Guid, byte[], byte[]?>? agree;

    public event Action<string>? Status;
    public event Action? Picture;
    public event Action<int>? FrameRate;
    public bool Interrupted => interrupted;
    public bool Accepted => accepted;
    public bool Running => running;
    /// Set before AttachHeadless. Decodes without a window and hands each newest picture to this sink as NV12.
    public Action<byte[], int, int>? OnDecoded { get; set; }
    public bool Headless { get; private set; }

    public bool HasRecentVideo(int milliseconds) => lastVideo != 0 && Environment.TickCount64 - Volatile.Read(ref lastVideo) < milliseconds;

    public void SetIdentity(byte[]? publicKey, Func<Guid, byte[], byte[]?>? agreeWith)
    {
        lock (gate)
        {
            localPublic = publicKey is { Length: 65 } ? publicKey : null;
            agree = agreeWith;
        }
    }

    (int Width, int Height)? display;

    /// `requestDisplay` asks the host for a new virtual monitor of that many pixels instead of an existing screen.
    public void Open(string hostAddress, ushort port, Guid? caller = null, Guid? remoteId = null, (int Width, int Height)? requestDisplay = null)
    {
        Close();
        display = requestDisplay;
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
        sessionKey = null;
        session = 0;
        offered.Clear();
        helloNonce = DesktopHandshake.Nonce();
        opened.Send(HelloPacket(), host);
        nextHello = Environment.TickCount64 + 500;
    }

    public void Attach(IntPtr window) => picture.Attach(window);

    /// Uses no window: decoded frames go to OnDecoded instead of a swap chain.
    public void AttachHeadless()
    {
        Headless = true;
        picture.Headless = true;
        picture.OnDecoded = OnDecoded;
        picture.Attach(IntPtr.Zero);
    }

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

        var now = Environment.TickCount64;
        // Until the host accepts, the hello goes again (UDP may lose it). Accepted but silent for 5 seconds: the host
        // may have moved to a key whose accept was lost, and a new hello sorts it out.
        var lost = accepted && now - lastHeard >= 5000;
        if ((!accepted || lost) && now >= nextHello)
        {
            SendOpen(HelloPacket());
            nextHello = now + (lost ? 1000 : 500);
        }

        if (accepted && now >= nextKeepalive)
        {
            Send(new DesktopPacket { Kind = DesktopPacketKind.Keepalive });
            nextKeepalive = now + 2000;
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

        DropSupersededFrames(ready);
        for (var index = 0; index < ready.Count; index++)
        {
            releaseInput?.Invoke();
            if (!running)
            {
                return;
            }

            var frame = ready[index];
            var last = index == ready.Count - 1;
            if (!picture.HasWindow && !Headless)
            {
                continue;
            }

            if (!picture.Show(frame, last))
            {
                if (picture.NeedsGpuTexture)
                {
                    Status?.Invoke("This PC has no hardware HEVC decoder.");
                    return;
                }

                RequestKeyframe();
                return;
            }

            if (frame.IsKeyframe)
            {
                keyframeWaiting = false;
            }

            if (last && picture.Presented)
            {
                NotePresented();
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

    public void Key(ushort code, bool down, byte modifiers = 0)
    {
        if (!accepted)
        {
            return;
        }

        Send(new DesktopPacket
        {
            Kind = DesktopPacketKind.Key,
            FrameId = NextSequence(),
            Payload = new byte[] { (byte)(code >> 8), (byte)code, (byte)(down ? 1 : 0), modifiers },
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

    public void ReleasePicture()
    {
        picture.Dispose();
        picture = new DesktopPicture();
    }

    public void Close()
    {
        running = false;
        // Tell the host this viewer is gone, so a virtual monitor made for it is removed.
        if (socket is not null && host is not null)
        {
            try
            {
                socket.Send(new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = session }, host);
            }
            catch (Exception)
            {
            }
        }

        socket?.Dispose();
        socket = null;
        host = null;
        ReleasePicture();
    }

    public void Dispose() => Close();

    void Receive(DesktopPacket packet, List<AssembledFrame> ready, ref bool needKeyframe)
    {
        switch (packet.Kind)
        {
            case DesktopPacketKind.Challenge:
                AnswerChallenge(packet);
                return;
            case DesktopPacketKind.Accept:
            {
                // Sealed with the key of a challenge this viewer answered, for that session.
                if (!offered.TryGetValue(packet.Session, out var key) || DesktopGuard.Reveal(packet, key) is null)
                {
                    return;
                }

                var first = !accepted;
                sessionKey = key;
                session = packet.Session;
                accepted = true;
                lastHeard = Environment.TickCount64;
                nextKeepalive = lastHeard + 2000;
                naturalScroll = (packet.Flags & DesktopPacket.NaturalScrollFlag) != 0;
                if (first)
                {
                    Status?.Invoke("Connected.");
                }

                keyframeWaiting = false;
                RequestKeyframe();
                break;
            }
            case DesktopPacketKind.Keepalive:
                if (packet.Session == session && DesktopGuard.Reveal(packet, sessionKey) is not null)
                {
                    lastHeard = Environment.TickCount64;
                }

                break;
            case DesktopPacketKind.Reject:
                // An open reject: before a session any, after it only one for this session.
                if (accepted && packet.Session != session)
                {
                    return;
                }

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
                var revealed = packet.Session == session ? DesktopGuard.Reveal(packet, sessionKey) : null;
                if (revealed is null)
                {
                    return;
                }

                packet = revealed;
                lastHeard = Environment.TickCount64;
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
                if (frame is null)
                {
                    return;
                }

                if (assembler.ReplacedUnfinishedFrame && !frame.IsKeyframe)
                {
                    needKeyframe = true;
                }

                if (frame.IsKeyframe)
                {
                    ready.Clear();
                    needKeyframe = false;
                }

                ready.Add(frame);
                break;
        }
    }

    internal static void DropSupersededFrames(List<AssembledFrame> ready)
    {
        var start = 0;
        for (var index = 0; index < ready.Count; index++)
        {
            if (ready[index].IsKeyframe)
            {
                start = index;
            }
        }

        if (start > 0)
        {
            ready.RemoveRange(0, start);
        }
    }

    public void RemoteStopped() => Interrupt();

    void NotePresented()
    {
        var fps = frameRate.Advance(Environment.TickCount64);
        if (fps is int rate)
        {
            FrameRate?.Invoke(rate);
        }
    }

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

    /// The host answered the hello with its nonce. The core gives the session key only for a trusted host; the
    /// sealed answer proves this viewer holds it.
    void AnswerChallenge(DesktopPacket challenge)
    {
        if (challenge.Payload.Length != DesktopPacket.NonceSize || challenge.Session == 0 || peerId is not Guid remote)
        {
            return;
        }

        if (!offered.TryGetValue(challenge.Session, out var key))
        {
            key = agree?.Invoke(remote, DesktopHandshake.Context(helloNonce, challenge.Payload));
            if (key is not { Length: 32 })
            {
                return;
            }

            if (offered.Count >= 16)
            {
                offered.Clear();
            }

            offered[challenge.Session] = key;
        }

        SendOpen(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Answer, Session = challenge.Session }, key));
    }

    /// A rotating id and this session's nonce, never the device id or key: the host reads the id back through its core.
    DesktopPacket HelloPacket()
    {
        var payload = DesktopHandshake.Hello(localId ?? Guid.NewGuid(), helloNonce);
        if (display is { } size)
        {
            return new DesktopPacket
            {
                Kind = DesktopPacketKind.Hello,
                Flags = DesktopPacket.VirtualDisplayFlag,
                Width = (ushort)Math.Clamp(size.Width, 0, ushort.MaxValue),
                Height = (ushort)Math.Clamp(size.Height, 0, ushort.MaxValue),
                Payload = payload,
            };
        }

        return new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = payload };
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

        if (sessionKey is not { Length: 32 } key)
        {
            return;
        }

        socket.Send(DesktopGuard.Protect(DesktopGuard.WithSession(packet, session), key), host);
    }

    /// A packet that is already what goes on the wire: the hello, or an answer sealed with its own key.
    void SendOpen(DesktopPacket packet)
    {
        if (socket is null || host is null)
        {
            return;
        }

        socket.Send(packet, host);
    }
}
