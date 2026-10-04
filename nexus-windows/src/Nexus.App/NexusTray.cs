using System.Runtime.InteropServices;

namespace Nexus.App;

sealed class NexusTray : IDisposable
{
    const uint NimAdd = 0;
    const uint NimDelete = 2;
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
    bool disposed;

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
        window = CreateWindowEx(0, klass.ClassName, "", 0, 0, 0, 0, 0, new IntPtr(-3), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        icon = LoadImage(IntPtr.Zero, iconPath, ImageIcon, 0, 0, LoadFromFile);
        var data = Data();
        if (!Shell_NotifyIcon(NimAdd, ref data))
        {
            throw new InvalidOperationException("The tray icon could not be created.");
        }
    }

    public static NexusTray? TryCreate(string iconPath, Action open, Action exit)
    {
        if (!File.Exists(iconPath))
        {
            return null;
        }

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

    void ShowMenu(IntPtr hwnd)
    {
        var menu = CreatePopupMenu();
        AppendMenu(menu, StringItem, 1, "Open");
        AppendMenu(menu, StringItem, 2, "Exit");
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
}
