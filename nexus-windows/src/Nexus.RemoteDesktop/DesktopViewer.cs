using System.Net;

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
    volatile bool interrupted;
    long nextHello;
    long lastVideo;

    public event Action<string>? Status;
    public event Action? Picture;
    public bool Interrupted => interrupted;

    public bool HasRecentVideo(int milliseconds) => lastVideo != 0 && Environment.TickCount64 - Volatile.Read(ref lastVideo) < milliseconds;

    public void Open(string hostAddress, ushort port)
    {
        Close();
        if (!IPAddress.TryParse(hostAddress, out var address))
        {
            throw new DesktopException("The computer address could not be used.");
        }

        var opened = new DesktopSocket();
        opened.Bind();
        socket = opened;
        host = new IPEndPoint(address, port);
        running = true;
        accepted = false;
        interrupted = false;
        lastVideo = 0;
        nextHello = Environment.TickCount64;
        opened.Send(new DesktopPacket { Kind = DesktopPacketKind.Hello }, host);
    }

    public void Attach(IntPtr window) => picture.Attach(window);

    public void Resize(int width, int height) => picture.Resize(width, height);

    public void Pump()
    {
        if (!running || socket is null)
        {
            return;
        }

        if (!accepted && Environment.TickCount64 >= nextHello)
        {
            Send(new DesktopPacket { Kind = DesktopPacketKind.Hello });
            nextHello = Environment.TickCount64 + 500;
        }

        var buffer = new byte[2048];
        while (socket.TryReceive(buffer, out var packet, out _) && packet is not null)
        {
            Receive(packet);
        }
    }

    public void Move(double viewX, double viewY, double viewWidth, double viewHeight)
    {
        if (frameWidth <= 0 || frameHeight <= 0)
        {
            return;
        }

        var point = DesktopPointer.FramePosition(viewX, viewY, viewWidth, viewHeight, frameWidth, frameHeight);
        Send(new DesktopPacket { Kind = DesktopPacketKind.MouseMove, FrameId = NextSequence(), Width = point.X, Height = point.Y });
    }

    public void Button(byte button, bool down, double viewX, double viewY, double viewWidth, double viewHeight)
    {
        if (frameWidth <= 0 || frameHeight <= 0)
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
        Send(new DesktopPacket
        {
            Kind = DesktopPacketKind.Key,
            FrameId = NextSequence(),
            Payload = new byte[] { (byte)(code >> 8), (byte)code, (byte)(down ? 1 : 0) },
        });
    }

    public void Scroll(short delta)
    {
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

    void Receive(DesktopPacket packet)
    {
        switch (packet.Kind)
        {
            case DesktopPacketKind.Accept:
                accepted = true;
                Status?.Invoke("Connected.");
                break;
            case DesktopPacketKind.Reject:
                if (accepted)
                {
                    Interrupt();
                }
                else
                {
                    Status?.Invoke("The other computer declined the screen.");
                }

                break;
            case DesktopPacketKind.Video:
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

                if (frame.IsPicture)
                {
                    if (picture.ShowJpeg(frame.Payload))
                    {
                        Picture?.Invoke();
                    }

                    return;
                }

                if (assembler.ReplacedUnfinishedFrame && !frame.IsKeyframe)
                {
                    RequestKeyframe();
                }

                if (!picture.Show(frame))
                {
                    if (picture.NeedsGpuTexture)
                    {
                        Status?.Invoke("This PC has no hardware HEVC decoder.");
                        return;
                    }

                    RequestKeyframe();
                    return;
                }

                Picture?.Invoke();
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
