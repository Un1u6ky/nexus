using System.Globalization;
using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

public static class DesktopWindow
{
    const uint WmDestroy = 0x0002;
    const uint WmSize = 0x0005;
    const uint WmClose = 0x0010;
    const uint WmKeyDown = 0x0100;
    const uint WmKeyUp = 0x0101;
    const uint WmSysKeyDown = 0x0104;
    const uint WmSysKeyUp = 0x0105;
    const uint WmMouseMove = 0x0200;
    const uint WmLButtonDown = 0x0201;
    const uint WmLButtonUp = 0x0202;
    const uint WmLButtonDblClk = 0x0203;
    const uint WmRButtonDown = 0x0204;
    const uint WmRButtonUp = 0x0205;
    const uint WmRButtonDblClk = 0x0206;
    const uint WmMouseWheel = 0x020A;
    const uint WmQuit = 0x0012;
    static bool registered;
    static IntPtr className;
    static WndProc? proc;
    static DesktopViewer? active;
    static ScreenMirror? local;
    static readonly HashSet<ushort> SwallowUp = new();
    static DesktopDisplay? fullScreen;

    public static void ShowLocal(ScreenMirror session, string title)
    {
        var ready = new ManualResetEventSlim(false);
        var thread = new Thread(() => RunLocal(session, title, ready))
        {
            IsBackground = true,
            Name = "nexus-screen",
        };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        ready.Wait(TimeSpan.FromSeconds(2));
    }

    /// With `fullScreenOn` the picture covers that monitor with no frame, like a screen plugged into this PC.
    /// Ctrl+Alt+Shift+D closes it. That key is not sent to the other computer.
    public static void Show(DesktopViewer viewer, string title, DesktopDisplay? fullScreenOn = null)
    {
        fullScreen = fullScreenOn is { Width: > 0, Height: > 0 } ? fullScreenOn : null;
        var ready = new ManualResetEventSlim(false);
        var thread = new Thread(() => Run(viewer, title, ready))
        {
            IsBackground = true,
            Name = "nexus-desktop-view",
        };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        ready.Wait(TimeSpan.FromSeconds(2));
    }

    static void Run(DesktopViewer viewer, string title, ManualResetEventSlim ready)
    {
        var hwnd = IntPtr.Zero;
        var joined = Mf.JoinApartment();
        try
        {
            viewer.ArmWait();
            ready.Set();
            while (viewer.Running && !viewer.Accepted && !viewer.Interrupted)
            {
                viewer.Pump(null);
                if (!viewer.Incoming)
                {
                    viewer.Wait(20);
                }
            }

            if (!viewer.Running || !viewer.Accepted || viewer.Interrupted)
            {
                viewer.Close();
                if (ReferenceEquals(active, viewer))
                {
                    active = null;
                }

                return;
            }

            EnsureWindowClass();
            active = viewer;
            hwnd = OpenWindow(title);
            if (hwnd == IntPtr.Zero)
            {
                throw new DesktopException("The screen window could not be opened.");
            }

            viewer.Attach(hwnd);
            ShowWindow(hwnd, 5);
            SetForegroundWindow(hwnd);
            SetFocus(hwnd);
            ApplyTitle(hwnd, title);
            viewer.FrameRate += fps => ShowFrameRate(hwnd, title, fps);
            viewer.AskKeyframe();
            var closing = false;
            while (viewer.Running)
            {
                if (!DispatchQueued(viewer))
                {
                    return;
                }

                if (!viewer.Incoming)
                {
                    viewer.Wait(10);
                }

                if (!DispatchQueued(viewer))
                {
                    return;
                }

                viewer.Pump(() => DispatchQueued(viewer));
                if ((!viewer.Running || viewer.Interrupted) && !closing)
                {
                    closing = true;
                    viewer.ReleasePicture();
                    DestroyWindow(hwnd);
                }
            }
        }
        catch (Exception)
        {
            try
            {
                viewer.ReleasePicture();
            }
            catch (Exception)
            {
            }

            if (hwnd != IntPtr.Zero)
            {
                DestroyWindow(hwnd);
            }

            try
            {
                viewer.Close();
            }
            catch (Exception)
            {
            }

            if (ReferenceEquals(active, viewer))
            {
                active = null;
            }

            ready.Set();
        }
        finally
        {
            try
            {
                viewer.Close();
            }
            catch (Exception)
            {
            }

            if (ReferenceEquals(active, viewer))
            {
                active = null;
            }

            if (joined)
            {
                Mf.LeaveApartment();
            }
        }
    }

    static bool DispatchQueued(DesktopViewer viewer)
    {
        while (PeekMessage(out var message, IntPtr.Zero, 0, 0, 1))
        {
            if (message.Message == WmQuit)
            {
                viewer.Close();
                if (ReferenceEquals(active, viewer))
                {
                    active = null;
                }

                return false;
            }

            TranslateMessage(ref message);
            DispatchMessage(ref message);
        }

        return true;
    }

    static void RunLocal(ScreenMirror session, string title, ManualResetEventSlim ready)
    {
        EnsureWindowClass();
        active = null;
        local = session;
        var hwnd = OpenWindow(title);

        try
        {
            session.Attach(hwnd);
        }
        catch (DesktopException)
        {
            local = null;
            session.Dispose();
            ready.Set();
            return;
        }

        ShowWindow(hwnd, 5);
        ApplyTitle(hwnd, title);
        session.FrameRate += fps => ShowFrameRate(hwnd, title, fps);
        ready.Set();
        while (true)
        {
            while (PeekMessage(out var message, IntPtr.Zero, 0, 0, 1))
            {
                if (message.Message == WmQuit)
                {
                    session.Dispose();
                    if (ReferenceEquals(local, session))
                    {
                        local = null;
                    }

                    return;
                }

                TranslateMessage(ref message);
                DispatchMessage(ref message);
            }

            try
            {
                session.Publish();
            }
            catch (DesktopException)
            {
            }
        }
    }

    static void EnsureWindowClass()
    {
        proc ??= WindowProc;
        if (registered)
        {
            return;
        }

        className = Marshal.StringToHGlobalUni("NexusRemoteDesktop");
        var windowClass = Marshal.AllocHGlobal(80);
        try
        {
            for (var index = 0; index < 80; index++)
            {
                Marshal.WriteByte(windowClass, index, 0);
            }

            Marshal.WriteInt32(windowClass, 0, 80);
            Marshal.WriteIntPtr(windowClass, 8, Marshal.GetFunctionPointerForDelegate(proc));
            Marshal.WriteIntPtr(windowClass, 24, GetModuleHandle(null));
            Marshal.WriteIntPtr(windowClass, 40, LoadCursor(IntPtr.Zero, new IntPtr(32512)));
            Marshal.WriteIntPtr(windowClass, 64, className);
            registered = RegisterClassEx(windowClass) != 0;
        }
        finally
        {
            Marshal.FreeHGlobal(windowClass);
        }
    }

    static IntPtr OpenWindow(string title)
    {
        EnsureWindowClass();
        var windowName = Marshal.StringToHGlobalUni(string.IsNullOrWhiteSpace(title) ? "Remote Desktop" : title);
        try
        {
            var hwnd = fullScreen is { } screen
                // WS_POPUP on the whole monitor, topmost so the taskbar stays under it.
                ? CreateWindowEx(0x00000008, className, windowName, 0x80000000, screen.X, screen.Y, screen.Width, screen.Height, IntPtr.Zero, IntPtr.Zero, GetModuleHandle(null), IntPtr.Zero)
                : CreateWindowEx(0, className, windowName, 0x00CF0000, 80, 80, 1280, 720, IntPtr.Zero, IntPtr.Zero, GetModuleHandle(null), IntPtr.Zero);
            if (hwnd != IntPtr.Zero)
            {
                SetWindowText(hwnd, windowName);
            }

            return hwnd;
        }
        finally
        {
            Marshal.FreeHGlobal(windowName);
        }
    }

    static void ApplyTitle(IntPtr hwnd, string title)
    {
        if (hwnd == IntPtr.Zero)
        {
            return;
        }

        var windowName = Marshal.StringToHGlobalUni(string.IsNullOrWhiteSpace(title) ? "Remote Desktop" : title);
        try
        {
            SetWindowText(hwnd, windowName);
        }
        finally
        {
            Marshal.FreeHGlobal(windowName);
        }
    }

    static void ShowFrameRate(IntPtr hwnd, string title, int fps)
    {
        var label = string.IsNullOrWhiteSpace(title) ? "Remote Desktop" : title;
        ApplyTitle(hwnd, label + " · " + fps.ToString(CultureInfo.InvariantCulture) + " fps");
    }

    static IntPtr WindowProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam)
    {
        if (local is ScreenMirror session && hwnd == session.Window)
        {
            if (message == WmSize)
            {
                session.Resize(Math.Max(Lo(lParam), 2), Math.Max(Hi(lParam), 2));
                return IntPtr.Zero;
            }

            if (message == WmClose)
            {
                DestroyWindow(hwnd);
                return IntPtr.Zero;
            }

            if (message == WmDestroy)
            {
                PostQuitMessage(0);
                return IntPtr.Zero;
            }

            return DefWindowProc(hwnd, message, wParam, lParam);
        }

        var viewer = active;
        if (viewer is null)
        {
            return DefWindowProc(hwnd, message, wParam, lParam);
        }

        switch (message)
        {
            case WmMouseMove:
                Point(hwnd, lParam, out var x, out var y, out var width, out var height);
                viewer.Move(x, y, width, height);
                return IntPtr.Zero;
            case WmLButtonDown:
            case WmLButtonDblClk:
            case WmRButtonDown:
            case WmRButtonDblClk:
                SetCapture(hwnd);
                Point(hwnd, lParam, out x, out y, out width, out height);
                viewer.Button(message is WmRButtonDown or WmRButtonDblClk ? (byte)1 : (byte)0, true, x, y, width, height);
                return IntPtr.Zero;
            case WmLButtonUp:
            case WmRButtonUp:
                ReleaseCapture();
                Point(hwnd, lParam, out x, out y, out width, out height);
                viewer.Button(message == WmRButtonUp ? (byte)1 : (byte)0, false, x, y, width, height);
                return IntPtr.Zero;
            case WmMouseWheel:
                var delta = (short)((wParam.ToInt64() >> 16) & 0xFFFF);
                viewer.Scroll(delta);
                return IntPtr.Zero;
            case WmKeyDown:
            case WmKeyUp:
            case WmSysKeyDown:
            case WmSysKeyUp:
                var down = message is WmKeyDown or WmSysKeyDown;
                var repeat = (lParam.ToInt64() & (1L << 30)) != 0;
                if (fullScreen is not null && IsExitKey((ushort)(wParam.ToInt64() & 0xFFFF)))
                {
                    if (down)
                    {
                        // Ctrl, Alt and Shift already went to the other computer. Let them go there before closing.
                        ReleaseGesture(viewer, CurrentModifiers());
                        viewer.ReleasePicture();
                        DestroyWindow(hwnd);
                    }

                    return IntPtr.Zero;
                }

                TypeKey(viewer, SpecificKey((ushort)(wParam.ToInt64() & 0xFFFF), lParam), down, repeat);
                return IntPtr.Zero;
            case WmSize:
                viewer.Resize(Lo(lParam), Hi(lParam));
                return IntPtr.Zero;
            case WmClose:
                viewer.ReleasePicture();
                DestroyWindow(hwnd);
                return IntPtr.Zero;
            case WmDestroy:
                PostQuitMessage(0);
                return IntPtr.Zero;
        }

        return DefWindowProc(hwnd, message, wParam, lParam);
    }

    static bool IsExitKey(ushort virtualKey)
    {
        const byte wanted = MacKeys.Shift | MacKeys.Control | MacKeys.Option;
        return virtualKey == 0x44 && (CurrentModifiers() & (wanted | MacKeys.Command)) == wanted;
    }

    static void TypeKey(DesktopViewer viewer, ushort virtualKey, bool down, bool repeat)
    {
        if (!down && SwallowUp.Remove(virtualKey))
        {
            return;
        }

        if (down)
        {
            SwallowUp.Remove(virtualKey);
        }

        var modifiers = CurrentModifiers();
        if (down && !repeat && MacKeys.IsLanguageSwitch(virtualKey, modifiers))
        {
            ReleaseGesture(viewer, modifiers);
            RememberGesture(modifiers);
            viewer.Key(MacKeys.Language, true);
            viewer.Key(MacKeys.Language, false);
            return;
        }

        if (!MacKeys.TryVirtualKeyToMac(virtualKey, out var mac))
        {
            return;
        }

        viewer.Key(
            MacKeys.SwapCommandAndControl(mac),
            down,
            MacKeys.SwapCommandAndControl(down ? modifiers : CurrentModifiers()));
    }

    static void ReleaseGesture(DesktopViewer viewer, byte modifiers)
    {
        if ((modifiers & MacKeys.Shift) != 0)
        {
            viewer.Key(0x38, false);
        }

        if ((modifiers & MacKeys.Control) != 0)
        {
            viewer.Key(MacKeys.SwapCommandAndControl(0x3B), false);
        }

        if ((modifiers & MacKeys.Option) != 0)
        {
            viewer.Key(0x3A, false);
        }

        if ((modifiers & MacKeys.Command) != 0)
        {
            viewer.Key(MacKeys.SwapCommandAndControl(0x37), false);
        }
    }

    static void RememberGesture(byte modifiers)
    {
        if ((modifiers & MacKeys.Shift) != 0)
        {
            SwallowUp.Add(0x10);
            SwallowUp.Add(0xA0);
            SwallowUp.Add(0xA1);
        }

        if ((modifiers & MacKeys.Option) != 0)
        {
            SwallowUp.Add(0x12);
            SwallowUp.Add(0xA4);
            SwallowUp.Add(0xA5);
        }

        if ((modifiers & MacKeys.Command) != 0)
        {
            SwallowUp.Add(0x5B);
            SwallowUp.Add(0x5C);
        }
    }

    static byte CurrentModifiers()
    {
        byte mask = 0;
        if (Pressed(0x10) || Pressed(0xA0) || Pressed(0xA1))
        {
            mask |= MacKeys.Shift;
        }

        if (Pressed(0x11) || Pressed(0xA2) || Pressed(0xA3))
        {
            mask |= MacKeys.Control;
        }

        if (Pressed(0x12) || Pressed(0xA4) || Pressed(0xA5))
        {
            mask |= MacKeys.Option;
        }

        if (Pressed(0x5B) || Pressed(0x5C))
        {
            mask |= MacKeys.Command;
        }

        if ((GetKeyState(0x14) & 1) != 0)
        {
            mask |= MacKeys.Caps;
        }

        return mask;
    }

    static bool Pressed(int virtualKey) => (GetAsyncKeyState(virtualKey) & 0x8000) != 0;

    static ushort SpecificKey(ushort virtualKey, IntPtr lParam)
    {
        if (virtualKey is not (0x10 or 0x11 or 0x12))
        {
            return virtualKey;
        }

        var scan = (uint)((lParam.ToInt64() >> 16) & 0xFF);
        var mapped = MapVirtualKey(scan, 3);
        return mapped == 0 ? virtualKey : (ushort)mapped;
    }

    static void Point(IntPtr hwnd, IntPtr lParam, out int x, out int y, out int width, out int height)
    {
        x = (short)(lParam.ToInt64() & 0xFFFF);
        y = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
        GetClientRect(hwnd, out var rect);
        width = Math.Max(1, rect.Right - rect.Left);
        height = Math.Max(1, rect.Bottom - rect.Top);
    }

    static int Lo(IntPtr value) => (short)(value.ToInt64() & 0xFFFF);
    static int Hi(IntPtr value) => (short)((value.ToInt64() >> 16) & 0xFFFF);

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    delegate IntPtr WndProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    struct Msg
    {
        public IntPtr Hwnd;
        public uint Message;
        public IntPtr WParam;
        public IntPtr LParam;
        public uint Time;
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Rect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [DllImport("user32.dll", EntryPoint = "RegisterClassExW", ExactSpelling = true)]
    static extern ushort RegisterClassEx(IntPtr windowClass);

    [DllImport("user32.dll")]
    static extern bool PeekMessage(out Msg message, IntPtr hwnd, uint min, uint max, uint remove);

    [DllImport("user32.dll", EntryPoint = "CreateWindowExW", ExactSpelling = true)]
    static extern IntPtr CreateWindowEx(uint ex, IntPtr className, IntPtr windowName, uint style, int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);

    [DllImport("user32.dll", EntryPoint = "SetWindowTextW", ExactSpelling = true)]
    static extern bool SetWindowText(IntPtr hwnd, IntPtr text);

    [DllImport("user32.dll")]
    static extern bool ShowWindow(IntPtr hwnd, int command);

    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr hwnd);

    [DllImport("user32.dll")]
    static extern IntPtr SetFocus(IntPtr hwnd);

    [DllImport("user32.dll")]
    static extern IntPtr SetCapture(IntPtr hwnd);

    [DllImport("user32.dll")]
    static extern bool ReleaseCapture();

    [DllImport("user32.dll")]
    static extern short GetAsyncKeyState(int virtualKey);

    [DllImport("user32.dll")]
    static extern short GetKeyState(int virtualKey);

    [DllImport("user32.dll")]
    static extern uint MapVirtualKey(uint code, uint mapType);

    [DllImport("user32.dll")]
    static extern bool DestroyWindow(IntPtr hwnd);

    [DllImport("user32.dll")]
    static extern int GetMessage(out Msg message, IntPtr hwnd, uint min, uint max);

    [DllImport("user32.dll")]
    static extern bool TranslateMessage(ref Msg message);

    [DllImport("user32.dll")]
    static extern IntPtr DispatchMessage(ref Msg message);

    [DllImport("user32.dll")]
    static extern void PostQuitMessage(int code);

    [DllImport("user32.dll", EntryPoint = "DefWindowProcW", ExactSpelling = true)]
    static extern IntPtr DefWindowProc(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern bool GetClientRect(IntPtr hwnd, out Rect rect);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr LoadCursor(IntPtr instance, IntPtr cursor);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr GetModuleHandle(string? name);
}
