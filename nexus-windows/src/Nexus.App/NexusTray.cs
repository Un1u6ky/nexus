using System.Runtime.InteropServices;

namespace Nexus.App;

sealed class NexusTray : IDisposable
{
    const uint NimAdd = 0;
    const uint NimModify = 1;
    const uint NimDelete = 2;
    const uint Timer = 0x0113;
    const nuint RetryTimer = 1;
    const uint NifMessage = 1;
    const uint NifIcon = 2;
    const uint NifTip = 4;
    const int Callback = 0x8001;
    const int DoubleClick = 0x0203;
    const int RightClick = 0x0205;
    const uint StringItem = 0;
    const uint ReturnCommand = 0x0100;
    const uint ImageIcon = 1;
    const uint LoadFromFile = 0x0010;

    readonly Action open;
    readonly Action exit;
    readonly WndProc proc;
    readonly IntPtr window;
    readonly IntPtr icon;
    readonly uint taskbarCreated;
    bool disposed;
    bool shown;

    NexusTray(string iconPath, Action open, Action exit)
    {
        this.open = open;
        this.exit = exit;
        proc = WindowProc;
        var klass = new WindowClass
        {
            WndProc = proc,
            ClassName = "NexusTrayWindow",
        };
        RegisterClass(ref klass);
        // A hidden top-level window, not a message-only one: only top-level windows hear TaskbarCreated,
        // which Explorer sends when it starts again, and the icon has to be added anew then.
        window = CreateWindowEx(0, klass.ClassName, "", 0, 0, 0, 0, 0, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        if (window == IntPtr.Zero)
        {
            throw new InvalidOperationException("The tray window could not be created.");
        }

        taskbarCreated = RegisterWindowMessage("TaskbarCreated");
        // The portable app unpacks its files into a temporary folder that Windows may clean up; the icon
        // inside the exe is always there.
        icon = File.Exists(iconPath) ? LoadImage(IntPtr.Zero, iconPath, ImageIcon, 0, 0, LoadFromFile) : IntPtr.Zero;
        if (icon == IntPtr.Zero && Environment.ProcessPath is string exe)
        {
            ExtractIconEx(exe, 0, out var large, out icon, 1);
            if (large != IntPtr.Zero)
            {
                DestroyIcon(large);
            }
        }

        Show();
    }

    /// Adds the icon. At sign-in the taskbar may not be ready yet, so a failure is tried again every few seconds.
    void Show()
    {
        var data = Data();
        shown = Shell_NotifyIcon(NimAdd, ref data) || Shell_NotifyIcon(NimModify, ref data);
        if (shown)
        {
            KillTimer(window, RetryTimer);
        }
        else
        {
            SetTimer(window, RetryTimer, 3000, IntPtr.Zero);
        }
    }

    public static NexusTray? TryCreate(string iconPath, Action open, Action exit)
    {
        try
        {
            return new NexusTray(iconPath, open, exit);
        }
        catch (Exception)
        {
            return null;
        }
    }

    public void Dispose()
    {
        if (disposed)
        {
            return;
        }

        disposed = true;
        KillTimer(window, RetryTimer);
        var data = Data();
        Shell_NotifyIcon(NimDelete, ref data);
        if (icon != IntPtr.Zero)
        {
            DestroyIcon(icon);
        }

        if (window != IntPtr.Zero)
        {
            DestroyWindow(window);
        }
    }

    NotifyData Data() => new()
    {
        Size = Marshal.SizeOf<NotifyData>(),
        Window = window,
        Id = 1,
        Flags = NifMessage | NifIcon | NifTip,
        Callback = Callback,
        Icon = icon,
        Tip = "Nexus",
    };

    IntPtr WindowProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam)
    {
        if (disposed)
        {
            return DefWindowProc(hwnd, message, wParam, lParam);
        }

        if (message == taskbarCreated && taskbarCreated != 0)
        {
            // Explorer started again (after a crash, an update, or a sign-in): its new taskbar has no icons.
            Show();
            return IntPtr.Zero;
        }

        if (message == Timer && wParam == (IntPtr)RetryTimer)
        {
            Show();
            return IntPtr.Zero;
        }

        if (message == Callback)
        {
            var click = lParam.ToInt32();
            if (click == DoubleClick)
            {
                open();
            }
            else if (click == RightClick)
            {
                ShowMenu(hwnd);
            }
        }

        return DefWindowProc(hwnd, message, wParam, lParam);
    }

    /// The devices Open Browser Tab On offers, and what to do when one is picked. The window fills them in.
    public Func<IReadOnlyList<(Guid Id, string Name)>>? BrowserTargets { get; set; }
    public Action<Guid>? SendBrowserTab { get; set; }

    void ShowMenu(IntPtr hwnd)
    {
        const uint popup = 0x10;
        const uint disabled = 0x2;
        var menu = CreatePopupMenu();
        AppendMenu(menu, StringItem, 1, Nexus.Localization.L.T("Open"));
        var targets = BrowserTargets?.Invoke() ?? Array.Empty<(Guid Id, string Name)>();
        var submenu = CreatePopupMenu();
        for (var index = 0; index < targets.Count; index++)
        {
            AppendMenu(submenu, StringItem, (nuint)(100 + index), targets[index].Name);
        }

        AppendMenu(menu, popup | (targets.Count == 0 ? disabled : 0), (nuint)submenu, Nexus.Localization.L.T("Open Browser Tab On"));
        AppendMenu(menu, StringItem, 2, Nexus.Localization.L.T("Exit"));
        GetCursorPos(out var point);
        SetForegroundWindow(hwnd);
        var command = TrackPopupMenu(menu, ReturnCommand, point.X, point.Y, 0, hwnd, IntPtr.Zero);
        DestroyMenu(menu);
        if (command == 1)
        {
            open();
        }
        else if (command == 2)
        {
            exit();
        }
        else if (command >= 100 && command - 100 < targets.Count)
        {
            SendBrowserTab?.Invoke(targets[command - 100].Id);
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WindowClass
    {
        public uint Style;
        public WndProc WndProc;
        public int ClassExtra;
        public int WindowExtra;
        public IntPtr Instance;
        public IntPtr Icon;
        public IntPtr Cursor;
        public IntPtr Background;
        public string MenuName;
        public string ClassName;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct NotifyData
    {
        public int Size;
        public IntPtr Window;
        public uint Id;
        public uint Flags;
        public uint Callback;
        public IntPtr Icon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string Tip;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Point
    {
        public int X;
        public int Y;
    }

    delegate IntPtr WndProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern ushort RegisterClass(ref WindowClass klass);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr CreateWindowEx(int exStyle, string className, string windowName, int style, int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);

    [DllImport("user32.dll")]
    static extern IntPtr DefWindowProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern bool DestroyWindow(IntPtr hwnd);

    [DllImport("user32.dll")]
    static extern bool DestroyIcon(IntPtr icon);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr LoadImage(IntPtr instance, string path, uint type, int width, int height, uint flags);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern bool Shell_NotifyIcon(uint message, ref NotifyData data);

    [DllImport("user32.dll")]
    static extern bool GetCursorPos(out Point point);

    [DllImport("user32.dll")]
    static extern IntPtr CreatePopupMenu();

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool AppendMenu(IntPtr menu, uint flags, nuint id, string text);

    [DllImport("user32.dll")]
    static extern int TrackPopupMenu(IntPtr menu, uint flags, int x, int y, int reserved, IntPtr window, IntPtr rect);

    [DllImport("user32.dll")]
    static extern bool DestroyMenu(IntPtr menu);

    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr window);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern uint RegisterWindowMessage(string name);

    [DllImport("user32.dll")]
    static extern nuint SetTimer(IntPtr window, nuint id, uint milliseconds, IntPtr callback);

    [DllImport("user32.dll")]
    static extern bool KillTimer(IntPtr window, nuint id);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern uint ExtractIconEx(string file, int index, out IntPtr large, out IntPtr small, uint count);
}
