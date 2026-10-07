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
    Guid? localId;

    public event Action<string>? Status;
    public event Action? Picture;
    public bool Interrupted => interrupted;
    public bool Accepted => accepted;
    public bool Running => running;

    public bool HasRecentVideo(int milliseconds) => lastVideo != 0 && Environment.TickCount64 - Volatile.Read(ref lastVideo) < milliseconds;

    public void Open(string hostAddress, ushort port, Guid? caller = null)
    {
        Close();
        if (!IPAddress.TryParse(hostAddress, out var address))
        {
            throw new DesktopException("The computer address could not be used.");
        }

        localId = caller;

        var opened = new DesktopSocket();
        opened.Bind();
        socket = opened;
        host = new IPEndPoint(address, port);
        running = true;
        accepted = false;
        naturalScroll = false;
        interrupted = false;
        lastVideo = 0;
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

        if (!accepted && Environment.TickCount64 >= nextHello)
        {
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
            if (!picture.HasWindow)
            {
                continue;
            }

            if (frame.IsPicture)
            {
                if (last && picture.ShowJpeg(frame.Payload))
                {
                    Picture?.Invoke();
                }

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
                Status?.Invoke("Connected.");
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
        var payload = localId is Guid id ? Encoding.UTF8.GetBytes(id.ToString("D")) : Array.Empty<byte>();
        return new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = payload };
    }

    public void AskKeyframe() => RequestKeyframe();

    void RequestKeyframe() => Send(new DesktopPacket { Kind = DesktopPacketKind.RequestKeyframe });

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

        socket.Send(packet, host);
    }
}
