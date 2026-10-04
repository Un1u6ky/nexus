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
    IntPtr videoDevice;
    IntPtr videoContext;
    IntPtr processor;
    IntPtr processorEnum;
    int captureWidth = 2;
    int captureHeight = 2;
    int viewWidth = 1280;
    int viewHeight = 720;
    bool haveFrame;
    bool running;

    public IntPtr Window { get; private set; }

    public void Start() => Open();

    public void Stop() => Dispose();

    public void Open()
    {
        if (!TryPrimary(out var monitor))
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
        videoDevice = Com.Query(device, Mf.VideoDevice);
        videoContext = Com.Query(context, Mf.VideoContext);
        if (videoDevice == IntPtr.Zero || videoContext == IntPtr.Zero || output1 == IntPtr.Zero)
        {
            throw new DesktopException("This PC has no main display to share.");
        }

        duplication = Com.Duplicate(output1, device) ?? throw new DesktopException("This PC has no main display to share.");
        running = true;
    }

    public void Attach(IntPtr window)
    {
        Window = window;
        GetClientRect(window, out var rect);
        viewWidth = Math.Max(2, rect.Right - rect.Left);
        viewHeight = Math.Max(2, rect.Bottom - rect.Top);
        var factory = Mf.OpenFactory();
        try
        {
            swapChain = Com.CreateSwapChain(factory, device, window, (uint)viewWidth, (uint)viewHeight);
        }
        finally
        {
            Com.Release(factory);
        }
    }

    public void Resize(int width, int height)
    {
        if (width < 2 || height < 2 || swapChain == IntPtr.Zero)
        {
            return;
        }

        viewWidth = width;
        viewHeight = height;
        Com.Release(ref processor);
        Com.Release(ref processorEnum);
        Com.Resize(swapChain, (uint)width, (uint)height);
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
                Render(texture, captureWidth, captureHeight);
                haveFrame = true;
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

            if (acquired)
            {
                Com.ReleaseFrame(duplication);
            }

            Marshal.FreeHGlobal(info);
        }
    }

    public void Render(IntPtr texture, int width, int height)
    {
        if (texture == IntPtr.Zero || swapChain == IntPtr.Zero)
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
            if (processor == IntPtr.Zero)
            {
                var desc = new ContentDesc
                {
                    InputFpsNum = 60,
                    InputFpsDen = 1,
                    InputWidth = (uint)width,
                    InputHeight = (uint)height,
                    OutputFpsNum = 60,
                    OutputFpsDen = 1,
                    OutputWidth = (uint)viewWidth,
                    OutputHeight = (uint)viewHeight,
                };
                var pointer = Marshal.AllocHGlobal(Marshal.SizeOf<ContentDesc>());
                Marshal.StructureToPtr(desc, pointer, false);
                try
                {
                    processorEnum = Com.CreateEnumerator(videoDevice, pointer);
                    processor = Com.CreateProcessor(videoDevice, processorEnum);
                }
                finally
                {
                    Marshal.FreeHGlobal(pointer);
                }
            }

            var input = Com.CreateInputView(videoDevice, texture, processorEnum);
            var output = Com.CreateOutputView(videoDevice, target, processorEnum);
            try
            {
                var source = new DesktopCapture.Rect { Right = width, Bottom = height };
                var destination = new DesktopCapture.Rect { Right = viewWidth, Bottom = viewHeight };
                Com.SetRect(videoContext, 30, processor, 0, 1, source);
                Com.SetRect(videoContext, 31, processor, 0, 1, destination);
                Com.Blt(videoContext, processor, output, input);
                Com.Flush(context);
                Com.Present(swapChain);
            }
            finally
            {
                Com.Release(input);
                Com.Release(output);
            }
        }
        finally
        {
            Com.Release(target);
        }
    }

    public void Dispose()
    {
        running = false;
        Com.Release(ref duplication);
        Com.Release(ref processor);
        Com.Release(ref processorEnum);
        Com.Release(ref swapChain);
        Com.Release(ref videoContext);
        Com.Release(ref videoDevice);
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
    struct ContentDesc
    {
        public uint InputFrameFormat;
        public uint InputFpsNum;
        public uint InputFpsDen;
        public uint InputWidth;
        public uint InputHeight;
        public uint OutputFpsNum;
        public uint OutputFpsDen;
        public uint OutputWidth;
        public uint OutputHeight;
        public uint Usage;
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
    static extern bool GetClientRect(IntPtr window, out DesktopCapture.Rect rect);
}
