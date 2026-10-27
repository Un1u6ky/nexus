using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

public interface IScreenCapturer : IDisposable
{
    void Start();
    void Stop();
}

public interface IFrameRenderer
{
    void Render(IntPtr texture, int width, int height);
}

public sealed class ScreenMirror : IScreenCapturer, IFrameRenderer
{
    IntPtr device;
    IntPtr context;
    IntPtr duplication;
    IntPtr output1;
    IntPtr swapChain;
    IntPtr frame;
    int frameWidth;
    int frameHeight;
    uint frameFormat;
    int captureWidth = 2;
    int captureHeight = 2;
    bool haveFrame;
    bool running;
    readonly DesktopCursor cursor = new();
    FrameRateMeter frameRate;

    public IntPtr Window { get; private set; }
    public event Action<int>? FrameRate;

    public void Start() => Open();

    public void Stop() => Dispose();

    public void Open(DesktopDisplay? display = null)
    {
        DesktopCapture.Rect monitor;
        if (display is { Width: > 0, Height: > 0 } chosen)
        {
            monitor = new DesktopCapture.Rect { Left = chosen.X, Top = chosen.Y, Right = chosen.X + chosen.Width, Bottom = chosen.Y + chosen.Height };
        }
        else if (!TryPrimary(out monitor))
        {
            throw new DesktopException("This PC has no main display to share.");
        }

        captureWidth = Math.Max(2, monitor.Right - monitor.Left);
        captureHeight = Math.Max(2, monitor.Bottom - monitor.Top);
        var factory = Mf.OpenFactory();
        try
        {
            device = DeviceFor(factory, monitor);
        }
        finally
        {
            Com.Release(factory);
        }

        context = Com.ImmediateContext(device);
        Com.Protect(device);
        if (output1 == IntPtr.Zero)
        {
            throw new DesktopException("This PC has no main display to share.");
        }

        duplication = Com.Duplicate(output1, device) ?? throw new DesktopException("This PC has no main display to share.");
        running = true;
    }

    public void Attach(IntPtr window)
    {
        Window = window;
        var factory = Mf.OpenFactory();
        try
        {
            swapChain = Com.CreateSwapChain(factory, device, window, (uint)captureWidth, (uint)captureHeight);
        }
        finally
        {
            Com.Release(factory);
        }

        SetWindowDisplayAffinity(window, 0x11);
    }

    public void Resize(int width, int height)
    {
    }

    public void Publish()
    {
        if (!running || duplication == IntPtr.Zero)
        {
            return;
        }

        var info = Marshal.AllocHGlobal(128);
        var acquired = false;
        IntPtr resource = IntPtr.Zero;
        try
        {
            var hr = Com.Acquire(duplication, haveFrame ? 16u : 1000u, info, out resource);
            if (hr == unchecked((int)0x887A0027))
            {
                return;
            }

            if (hr == unchecked((int)0x887A0026))
            {
                Com.Release(ref duplication);
                duplication = Com.Duplicate(output1, device) ?? IntPtr.Zero;
                return;
            }

            if (hr < 0 || resource == IntPtr.Zero)
            {
                return;
            }

            acquired = true;
            var texture = Com.Query(resource, Mf.Texture2D);
            if (texture == IntPtr.Zero)
            {
                return;
            }

            try
            {
                if (!Keep(texture))
                {
                    return;
                }

                cursor.Read(duplication, info);
            }
            finally
            {
                Com.Release(texture);
            }
        }
        finally
        {
            if (resource != IntPtr.Zero)
            {
                Com.Release(resource);
            }

            if (acquired && duplication != IntPtr.Zero)
            {
                Com.ReleaseFrame(duplication);
            }

            Marshal.FreeHGlobal(info);
        }

        if (frame != IntPtr.Zero)
        {
            Render(frame, captureWidth, captureHeight);
            haveFrame = true;
        }
    }

    bool Keep(IntPtr texture)
    {
        if (!Com.TextureSize(texture, out var width, out var height, out var format))
        {
            return false;
        }

        if (frame == IntPtr.Zero || frameWidth != width || frameHeight != height || frameFormat != format)
        {
            Com.Release(ref frame);
            frame = Com.CreateColorTexture(device, width, height, format);
            frameWidth = width;
            frameHeight = height;
            frameFormat = format;
        }

        if (frame == IntPtr.Zero)
        {
            return false;
        }

        Com.CopyResource(context, frame, texture);
        captureWidth = width;
        captureHeight = height;
        return true;
    }

    public void Render(IntPtr texture, int width, int height)
    {
        if (texture == IntPtr.Zero || swapChain == IntPtr.Zero || width < 2 || height < 2)
        {
            return;
        }

        var target = Com.BackBuffer(swapChain);
        if (target == IntPtr.Zero)
        {
            return;
        }

        try
        {
            Com.CopyResource(context, target, texture);
            try
            {
                cursor.Draw(device, context, texture, target, width, height);
            }
            catch (Exception)
            {
            }

            Com.Flush(context);
            Com.Present(swapChain);
            NotePresented();
        }
        finally
        {
            Com.Release(target);
        }
    }

    void NotePresented()
    {
        var fps = frameRate.Advance(Environment.TickCount64);
        if (fps is int rate)
        {
            FrameRate?.Invoke(rate);
        }
    }

    public void Dispose()
    {
        running = false;
        cursor.Dispose();
        Com.Release(ref duplication);
        Com.Release(ref frame);
        Com.Release(ref swapChain);
        Com.Release(ref context);
        Com.Release(ref output1);
        Com.Release(ref device);
    }

    IntPtr DeviceFor(IntPtr factory, DesktopCapture.Rect monitor)
    {
        for (uint adapterIndex = 0; adapterIndex < 8; adapterIndex++)
        {
            var adapter = Com.EnumAdapters(factory, adapterIndex);
            if (adapter == IntPtr.Zero)
            {
                break;
            }

            try
            {
                for (uint outputIndex = 0; outputIndex < 8; outputIndex++)
                {
                    var output = Com.EnumOutputs(adapter, outputIndex);
                    if (output == IntPtr.Zero)
                    {
                        break;
                    }

                    if (!Matches(output, monitor))
                    {
                        Com.Release(output);
                        continue;
                    }

                    output1 = Com.Query(output, Mf.Output1);
                    Com.Release(output);
                    if (output1 == IntPtr.Zero)
                    {
                        throw new DesktopException("This PC has no main display to share.");
                    }

                    return Mf.CreateDevice(adapter);
                }
            }
            finally
            {
                Com.Release(adapter);
            }
        }

        throw new DesktopException("This PC has no main display to share.");
    }

    static bool Matches(IntPtr output, DesktopCapture.Rect monitor)
    {
        var desc = Marshal.AllocHGlobal(128);
        try
        {
            if (Com.OutputDesc(output, desc) < 0)
            {
                return false;
            }

            return Marshal.ReadInt32(desc, 64) == monitor.Left
                && Marshal.ReadInt32(desc, 68) == monitor.Top
                && Marshal.ReadInt32(desc, 72) == monitor.Right
                && Marshal.ReadInt32(desc, 76) == monitor.Bottom;
        }
        finally
        {
            Marshal.FreeHGlobal(desc);
        }
    }

    static bool TryPrimary(out DesktopCapture.Rect monitor)
    {
        DesktopCapture.Rect found = default;
        var ok = false;
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (handle, _, _, _) =>
        {
            var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
            if (GetMonitorInfo(handle, ref info) && (info.Flags & 1) != 0)
            {
                found = info.Monitor;
                ok = true;
            }

            return true;
        }, IntPtr.Zero);
        monitor = found;
        return ok;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct MonitorInfo
    {
        public int Size;
        public DesktopCapture.Rect Monitor;
        public DesktopCapture.Rect Work;
        public uint Flags;
    }

    delegate bool MonitorProc(IntPtr monitor, IntPtr dc, IntPtr rect, IntPtr data);

    [DllImport("user32.dll")]
    static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonitorProc proc, IntPtr data);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);

    [DllImport("user32.dll")]
    static extern bool SetWindowDisplayAffinity(IntPtr window, uint affinity);
}
