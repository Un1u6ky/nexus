using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

sealed class DesktopWgc : IDisposable
{
    readonly object gate = new();
    IntPtr device;
    IntPtr monitor;
    IntPtr item;
    IntPtr pool;
    IntPtr session;
    IntPtr winrtDevice;
    int poolWidth;
    int poolHeight;
    bool active;
    IntPtr anchor;
    int anchorX;
    int anchorY;
    int anchorThread;
    int nudgePhase;
    bool anchorTried;
    int captureRate = 60;
    long nextNudge;
    long lastFrame;

    public bool Active
    {
        get
        {
            lock (gate)
            {
                return active;
            }
        }
    }

    public int Status { get; private set; } = unchecked((int)0xFFFFFFFF);

    public int ComposeStatus { get; private set; } = unchecked((int)0xFFFFFFFF);

    public int IntervalStatus { get; private set; } = unchecked((int)0xFFFFFFFF);

    public string Label
    {
        get
        {
            if (!active)
            {
                return "dxgi:" + unchecked((uint)Status).ToString("X8");
            }

            var label = anchor != IntPtr.Zero ? "wgc" : "wgc:" + unchecked((uint)ComposeStatus).ToString("X8");
            return IntervalStatus == 0 ? label : label + "/i" + unchecked((uint)IntervalStatus).ToString("X8");
        }
    }

    public void TryStart(IntPtr device, IntPtr monitor, int rate)
    {
        lock (gate)
        {
            this.device = device;
            this.monitor = monitor;
            captureRate = Math.Max(rate, 1);
            RoInitialize(1);
            Status = Start(monitor);
            active = Status >= 0 && session != IntPtr.Zero;
            lastFrame = active ? Stopwatch.GetTimestamp() : 0;
            if (!active)
            {
                ReleaseSession();
            }
        }
    }

    public bool Consume(Action<IntPtr> use)
    {
        IntPtr frame = IntPtr.Zero;
        IntPtr surface = IntPtr.Zero;
        IntPtr texture = IntPtr.Zero;
        lock (gate)
        {
            try
            {
                if (!active || pool == IntPtr.Zero)
                {
                    return false;
                }

                var hr = Call<TryFrameFn>(pool, 7)(pool, out frame);
                if (hr < 0 || frame == IntPtr.Zero)
                {
                    return false;
                }

                lastFrame = Stopwatch.GetTimestamp();

                if (Call<GetSizeFn>(frame, 8)(frame, out var content) >= 0 && (content.Width != poolWidth || content.Height != poolHeight) && content.Width >= 2 && content.Height >= 2)
                {
                    Call<RecreateFn>(pool, 6)(pool, winrtDevice, 87, 2, content);
                    poolWidth = content.Width;
                    poolHeight = content.Height;
                    return false;
                }

                hr = Call<GetOneFn>(frame, 6)(frame, out surface);
                if (hr < 0 || surface == IntPtr.Zero)
                {
                    return false;
                }

                var access = Com.Query(surface, new Guid("A9B3D012-3DF2-4EE3-B8D1-8695F457D3C1"));
                if (access == IntPtr.Zero)
                {
                    return false;
                }

                try
                {
                    var textureId = Mf.Texture2D;
                    hr = Call<GetInterfaceFn>(access, 3)(access, ref textureId, out texture);
                }
                finally
                {
                    Com.Release(access);
                }

                if (hr < 0 || texture == IntPtr.Zero)
                {
                    return false;
                }

                use(texture);
                return true;
            }
            finally
            {
                Com.Release(texture);
                Com.Release(surface);
                Com.Release(frame);
            }
        }
    }

    public void Dispose()
    {
        lock (gate)
        {
            active = false;
            ReleaseAll();
        }
    }

    int Start(IntPtr monitor)
    {
        if (monitor == IntPtr.Zero || device == IntPtr.Zero)
        {
            return unchecked((int)0x80070057);
        }

        var interopId = new Guid("3628E81B-3CAC-4C60-B7F4-23CE0E0C3356");
        var hr = Factory("Windows.Graphics.Capture.GraphicsCaptureItem", interopId, out var interop);
        if (hr < 0)
        {
            return hr;
        }

        try
        {
            var itemId = new Guid("79C3F95B-31F7-4EC2-A464-632EF5D30760");
            hr = Call<CreateForMonitorFn>(interop, 4)(interop, monitor, ref itemId, out item);
            if (hr < 0 || item == IntPtr.Zero)
            {
                return hr < 0 ? hr : unchecked((int)0x80004005);
            }

            hr = Call<GetSizeFn>(item, 7)(item, out var size);
            if (hr < 0 || size.Width < 2 || size.Height < 2)
            {
                return hr < 0 ? hr : unchecked((int)0x80070057);
            }

            poolWidth = size.Width;
            poolHeight = size.Height;
            var dxgiId = new Guid("54ec77fa-1377-44e6-8c32-88fd5f44c84c");
            var dxgi = Com.Query(device, dxgiId);
            if (dxgi == IntPtr.Zero)
            {
                return unchecked((int)0x80004002);
            }

            try
            {
                hr = CreateDirect3D11DeviceFromDXGIDevice(dxgi, out winrtDevice);
            }
            finally
            {
                Com.Release(dxgi);
            }

            if (hr < 0 || winrtDevice == IntPtr.Zero)
            {
                return hr < 0 ? hr : unchecked((int)0x80004005);
            }

            var staticsId = new Guid("589B103F-6BBC-5DF5-A991-02E28B3B66D5");
            hr = Factory("Windows.Graphics.Capture.Direct3D11CaptureFramePool", staticsId, out var statics);
            if (hr < 0)
            {
                return hr;
            }

            try
            {
                hr = Call<CreatePoolFn>(statics, 6)(statics, winrtDevice, 87, 2, size, out pool);
            }
            finally
            {
                Com.Release(statics);
            }

            if (hr < 0 || pool == IntPtr.Zero)
            {
                return hr < 0 ? hr : unchecked((int)0x80004005);
            }

            hr = Call<CreateSessionFn>(pool, 10)(pool, item, out session);
            if (hr < 0 || session == IntPtr.Zero)
            {
                return hr < 0 ? hr : unchecked((int)0x80004005);
            }

            Put(session, new Guid("2C39AE40-7D2E-5044-804E-8B6799D4CF9E"), 0);
            Put(session, new Guid("F2CDD966-22AE-5EA1-9596-3A289344C3BE"), 0);
            ApplyInterval(captureRate);
            return Call<HrFn>(session, 6)(session);
        }
        finally
        {
            Com.Release(interop);
        }
    }

    public void SetInterval(int rate)
    {
        lock (gate)
        {
            captureRate = Math.Max(rate, 1);
            ApplyInterval(captureRate);
        }
    }

    public bool Stale()
    {
        lock (gate)
        {
            if (!active || lastFrame == 0)
            {
                return false;
            }

            return Stopwatch.GetTimestamp() - lastFrame > Stopwatch.Frequency;
        }
    }

    public void Restart()
    {
        lock (gate)
        {
            ReleaseSession();
            active = false;
            if (monitor == IntPtr.Zero || device == IntPtr.Zero)
            {
                return;
            }

            Status = Start(monitor);
            active = Status >= 0 && session != IntPtr.Zero;
            lastFrame = Stopwatch.GetTimestamp();
            if (!active)
            {
                ReleaseSession();
            }
        }
    }

    public void EnsureAnchor(int x, int y)
    {
        if (anchorTried)
        {
            return;
        }

        anchorTried = true;
        anchorThread = Environment.CurrentManagedThreadId;
        ComposeStatus = OpenAnchor(x, y);
    }

    void ApplyInterval(int rate)
    {
        if (session == IntPtr.Zero)
        {
            return;
        }

        // One millisecond lets the compositor deliver on every refresh. The capture clock below keeps 60 or 120.
        // Matching the target interval lands the next frame a tick early, so only every second one is sent.
        var ticks = 10_000L;
        var iface = Com.Query(session, new Guid("67C0EA62-1F85-5061-925A-239BE0AC09CB"));
        if (iface == IntPtr.Zero)
        {
            IntervalStatus = unchecked((int)0x80004002);
            return;
        }

        try
        {
            IntervalStatus = Call<PutTimeFn>(iface, 7)(iface, ticks);
        }
        finally
        {
            Com.Release(iface);
        }
    }

    public void CloseAnchor()
    {
        if (anchor == IntPtr.Zero || Environment.CurrentManagedThreadId != anchorThread)
        {
            return;
        }

        DestroyWindow(anchor);
        anchor = IntPtr.Zero;
    }

    public void Nudge()
    {
        if (anchor == IntPtr.Zero || Environment.CurrentManagedThreadId != anchorThread)
        {
            return;
        }

        var now = Stopwatch.GetTimestamp();
        if (nextNudge != 0 && now < nextNudge)
        {
            return;
        }

        nextNudge = now + Stopwatch.Frequency / 30;
        nudgePhase ^= 1;
        // Move the pixel without changing z-order. Raising it above the taskbar on every nudge makes the bar jump.
        SetWindowPos(anchor, IntPtr.Zero, anchorX + nudgePhase, anchorY, 1, 1, 0x0415);
    }

    int OpenAnchor(int x, int y)
    {
        var proc = GetProcAddress(GetModuleHandle("user32.dll"), "DefWindowProcW");
        if (proc == IntPtr.Zero)
        {
            return Marshal.GetLastWin32Error();
        }

        anchorX = x;
        anchorY = y;
        if (TryWorkOrigin(out var left, out var top))
        {
            anchorX = left;
            anchorY = top;
        }

        var className = Marshal.StringToHGlobalUni("NexusCompose2");
        var klass = new WndClassEx
        {
            Proc = proc,
            Instance = GetModuleHandle(null),
            ClassName = className,
        };
        klass.Size = (uint)Marshal.SizeOf<WndClassEx>();
        var atom = RegisterClassEx(ref klass);
        var registered = atom != 0 || Marshal.GetLastWin32Error() == 1410;
        if (!registered)
        {
            var error = Marshal.GetLastWin32Error();
            Marshal.FreeHGlobal(className);
            return error == 0 ? unchecked((int)0x80004005) : error;
        }

        anchor = CreateWindowEx(0x080800A0, className, className, 0x80000000, anchorX, anchorY, 1, 1, IntPtr.Zero, IntPtr.Zero, klass.Instance, IntPtr.Zero);
        Marshal.FreeHGlobal(className);
        if (anchor == IntPtr.Zero)
        {
            var error = Marshal.GetLastWin32Error();
            return error == 0 ? unchecked((int)0x80004005) : error;
        }

        SetLayeredWindowAttributes(anchor, 0, 1, 2);
        ShowWindow(anchor, 4);
        return 0;
    }

    bool TryWorkOrigin(out int x, out int y)
    {
        x = 0;
        y = 0;
        if (monitor == IntPtr.Zero)
        {
            return false;
        }

        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        if (!GetMonitorInfo(monitor, ref info) || info.Work.Right <= info.Work.Left || info.Work.Bottom <= info.Work.Top)
        {
            return false;
        }

        x = info.Work.Left;
        y = info.Work.Top;
        return true;
    }

    void ReleaseAll()
    {
        if (anchor != IntPtr.Zero && Environment.CurrentManagedThreadId == anchorThread)
        {
            DestroyWindow(anchor);
            anchor = IntPtr.Zero;
        }

        ReleaseSession();
    }

    void ReleaseSession()
    {
        Close(session);
        Close(pool);
        Com.Release(ref session);
        Com.Release(ref pool);
        Com.Release(ref item);
        Com.Release(ref winrtDevice);
        poolWidth = 0;
        poolHeight = 0;
    }

    static void Put(IntPtr source, Guid iid, int value)
    {
        var iface = Com.Query(source, iid);
        if (iface == IntPtr.Zero)
        {
            return;
        }

        try
        {
            Call<PutBoolFn>(iface, 7)(iface, value);
        }
        finally
        {
            Com.Release(iface);
        }
    }

    static void Close(IntPtr source)
    {
        if (source == IntPtr.Zero)
        {
            return;
        }

        var closable = Com.Query(source, new Guid("30D5A829-7FA4-4026-83BB-D75BAE4EA99E"));
        if (closable == IntPtr.Zero)
        {
            return;
        }

        try
        {
            Call<HrFn>(closable, 6)(closable);
        }
        finally
        {
            Com.Release(closable);
        }
    }

    static int Factory(string className, Guid iid, out IntPtr factory)
    {
        var hr = WindowsCreateString(className, className.Length, out var name);
        if (hr < 0)
        {
            factory = IntPtr.Zero;
            return hr;
        }

        try
        {
            return RoGetActivationFactory(name, ref iid, out factory);
        }
        finally
        {
            WindowsDeleteString(name);
        }
    }

    static T Call<T>(IntPtr com, int slot) where T : Delegate
        => Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(com), slot * IntPtr.Size));

    [DllImport("combase.dll")]
    static extern int RoInitialize(int kind);

    [DllImport("combase.dll")]
    static extern int RoGetActivationFactory(IntPtr className, ref Guid iid, out IntPtr factory);

    [DllImport("combase.dll")]
    static extern int WindowsCreateString([MarshalAs(UnmanagedType.LPWStr)] string source, int length, out IntPtr result);

    [DllImport("combase.dll")]
    static extern int WindowsDeleteString(IntPtr value);

    [DllImport("d3d11.dll")]
    static extern int CreateDirect3D11DeviceFromDXGIDevice(IntPtr dxgiDevice, out IntPtr graphicsDevice);

    [StructLayout(LayoutKind.Sequential)]
    struct SizeInt32
    {
        public int Width;
        public int Height;
    }

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CreateForMonitorFn(IntPtr self, IntPtr monitor, ref Guid iid, out IntPtr item);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetSizeFn(IntPtr self, out SizeInt32 size);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CreatePoolFn(IntPtr self, IntPtr device, int format, int buffers, SizeInt32 size, out IntPtr pool);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int RecreateFn(IntPtr self, IntPtr device, int format, int buffers, SizeInt32 size);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CreateSessionFn(IntPtr self, IntPtr item, out IntPtr session);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int TryFrameFn(IntPtr self, out IntPtr frame);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetOneFn(IntPtr self, out IntPtr result);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetInterfaceFn(IntPtr self, ref Guid iid, out IntPtr result);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int PutBoolFn(IntPtr self, int value);

    delegate int PutTimeFn(IntPtr self, long ticks);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int HrFn(IntPtr self);

    [DllImport("user32.dll", EntryPoint = "RegisterClassExW", ExactSpelling = true, SetLastError = true)]
    static extern ushort RegisterClassEx(ref WndClassEx klass);

    [DllImport("user32.dll", EntryPoint = "CreateWindowExW", ExactSpelling = true, SetLastError = true)]
    static extern IntPtr CreateWindowEx(uint ex, IntPtr className, IntPtr windowName, uint style, int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);

    [DllImport("user32.dll")]
    static extern bool ShowWindow(IntPtr window, int command);

    [DllImport("user32.dll")]
    static extern bool DestroyWindow(IntPtr window);

    [DllImport("user32.dll")]
    static extern bool SetLayeredWindowAttributes(IntPtr window, uint colorKey, byte alpha, uint flags);

    [DllImport("user32.dll")]
    static extern bool SetWindowPos(IntPtr window, IntPtr insertAfter, int x, int y, int width, int height, uint flags);

    [DllImport("user32.dll", EntryPoint = "GetMonitorInfoW", ExactSpelling = true)]
    static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);

    [StructLayout(LayoutKind.Sequential)]
    struct MonitorInfo
    {
        public int Size;
        public Rect Monitor;
        public Rect Work;
        public uint Flags;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Rect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr GetModuleHandle(string? name);

    [DllImport("kernel32.dll", CharSet = CharSet.Ansi, ExactSpelling = true, SetLastError = true)]
    static extern IntPtr GetProcAddress(IntPtr module, string name);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WndClassEx
    {
        public uint Size;
        public uint Style;
        public IntPtr Proc;
        public int ClassExtra;
        public int WindowExtra;
        public IntPtr Instance;
        public IntPtr Icon;
        public IntPtr Cursor;
        public IntPtr Background;
        public IntPtr Menu;
        public IntPtr ClassName;
        public IntPtr SmallIcon;
    }
}
