using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text;
using ComDataObject = System.Runtime.InteropServices.ComTypes.IDataObject;
using DVASPECT = System.Runtime.InteropServices.ComTypes.DVASPECT;
using FORMATETC = System.Runtime.InteropServices.ComTypes.FORMATETC;
using STGMEDIUM = System.Runtime.InteropServices.ComTypes.STGMEDIUM;
using TYMED = System.Runtime.InteropServices.ComTypes.TYMED;

namespace Nexus.SharedPointer;

/// One STA thread with a message loop for the OLE drag work of Shared pointer.
/// Drop targets and DoDragDrop need OLE on a thread that pumps messages.
sealed class PointerOleThread
{
    const uint Wake = 0x8001;
    readonly ConcurrentQueue<Action> work = new();
    readonly Thread thread;
    readonly ManualResetEventSlim ready = new(false);
    uint threadId;

    public PointerOleThread()
    {
        thread = new Thread(Loop) { IsBackground = true, Name = "nexus.pointer.ole" };
        // OLE needs a single-threaded apartment, which only Windows has. The check also tells the analyzer that.
        if (OperatingSystem.IsWindows())
        {
            thread.SetApartmentState(ApartmentState.STA);
        }

        thread.Start();
        ready.Wait(2000);
    }

    public void Post(Action action)
    {
        work.Enqueue(action);
        PointerOleNative.PostThreadMessage(threadId, Wake, IntPtr.Zero, IntPtr.Zero);
    }

    void Loop()
    {
        PointerOleNative.OleInitialize(IntPtr.Zero);
        threadId = PointerOleNative.GetCurrentThreadId();
        PointerOleNative.PeekMessage(out _, IntPtr.Zero, 0, 0, 0);
        ready.Set();
        while (PointerOleNative.GetMessage(out var message, IntPtr.Zero, 0, 0) > 0)
        {
            if (message.Hwnd == IntPtr.Zero && message.Message == Wake)
            {
                Drain();
                continue;
            }

            PointerOleNative.TranslateMessage(ref message);
            PointerOleNative.DispatchMessage(ref message);
            Drain();
        }
    }

    void Drain()
    {
        while (work.TryDequeue(out var action))
        {
            try
            {
                action();
            }
            catch (Exception)
            {
            }
        }
    }
}

/// Nearly clear topmost windows for Shared pointer. A window at alpha 1 of 255 still takes the mouse and drops.
static class PointerOleWindows
{
    public const string ClassName = "NexusPointerOle";
    static readonly PointerOleNative.WndProc Proc = Dispatch;
    static readonly ConcurrentDictionary<IntPtr, Func<uint, IntPtr, IntPtr, bool>> Handlers = new();
    static bool registered;

    public static IntPtr Create(Func<uint, IntPtr, IntPtr, bool>? handler = null)
    {
        var instance = PointerOleNative.GetModuleHandle(null);
        if (!registered)
        {
            var cls = new PointerOleNative.WndClass
            {
                WindowProc = Marshal.GetFunctionPointerForDelegate(Proc),
                Instance = instance,
                Cursor = PointerOleNative.LoadCursor(IntPtr.Zero, 32512),
                ClassName = ClassName,
            };
            PointerOleNative.RegisterClass(ref cls);
            registered = true;
        }

        const uint layered = 0x00080000;
        const uint tool = 0x00000080;
        const uint topmost = 0x00000008;
        const uint noActivate = 0x08000000;
        const uint popup = 0x80000000;
        var window = PointerOleNative.CreateWindowEx(layered | tool | topmost | noActivate, ClassName, "", popup, 0, 0, 1, 1, IntPtr.Zero, IntPtr.Zero, instance, IntPtr.Zero);
        if (window != IntPtr.Zero)
        {
            PointerOleNative.SetLayeredWindowAttributes(window, 0, 1, 2);
            if (handler is not null)
            {
                Handlers[window] = handler;
            }
        }

        return window;
    }

    public static void Show(IntPtr window, int x, int y, int width, int height)
    {
        if (window == IntPtr.Zero)
        {
            return;
        }

        PointerOleNative.SetWindowPos(window, new IntPtr(-1), x, y, Math.Max(width, 1), Math.Max(height, 1), 0x0010 | 0x0040);
    }

    public static void Hide(IntPtr window)
    {
        if (window != IntPtr.Zero)
        {
            PointerOleNative.ShowWindow(window, 0);
        }
    }

    static IntPtr Dispatch(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == 0x0021)
        {
            // WM_MOUSEACTIVATE: take the click without taking focus from the app below.
            return new IntPtr(3);
        }

        if (Handlers.TryGetValue(hwnd, out var handler) && handler(msg, wParam, lParam))
        {
            return IntPtr.Zero;
        }

        return PointerOleNative.DefWindowProc(hwnd, msg, wParam, lParam);
    }
}

/// Thin windows along the left and right screen edges, shown while the left button is held here.
/// A file drag from Explorer that reaches the edge enters one of them, which hands over the real dragged
/// paths and refuses the drop. When the button comes up while the pointer is on the other computer,
/// the local drag ends over them and nothing moves on this PC.
public sealed class DropCatcher : PointerOle.IDropTarget
{
    readonly PointerOleThread thread;
    readonly object gate = new();
    IntPtr left;
    IntPtr right;
    IntPtr shield;
    string[] caught = Array.Empty<string>();
    int session;

    internal DropCatcher(PointerOleThread thread)
    {
        this.thread = thread;
        thread.Post(() =>
        {
            left = PointerOleWindows.Create();
            right = PointerOleWindows.Create();
            shield = PointerOleWindows.Create();
            PointerOle.RegisterDragDrop(left, this);
            PointerOle.RegisterDragDrop(right, this);
            PointerOle.RegisterDragDrop(shield, this);
        });
    }

    /// The left button went down here: forget the last drag and watch the edges.
    public void Arm(int x, int y, int width, int height)
    {
        lock (gate)
        {
            caught = Array.Empty<string>();
            session++;
        }

        thread.Post(() =>
        {
            PointerOleWindows.Show(left, x, y, 1, height);
            PointerOleWindows.Show(right, x + Math.Max(width - 1, 0), y, 1, height);
        });
    }

    public void Disarm(int delayMs = 0)
    {
        int mine;
        lock (gate)
        {
            mine = session;
        }

        void hide()
        {
            lock (gate)
            {
                if (mine != session)
                {
                    return;
                }
            }

            PointerOleWindows.Hide(left);
            PointerOleWindows.Hide(right);
        }

        if (delayMs <= 0)
        {
            thread.Post(hide);
            return;
        }

        _ = Task.Delay(delayMs).ContinueWith(_ => thread.Post(hide), TaskScheduler.Default);
    }

    /// Puts a window that refuses drops under x, y for a moment, so a drag released there ends without a drop.
    public void ShieldAt(int x, int y)
    {
        thread.Post(() => PointerOleWindows.Show(shield, x - 48, y - 48, 96, 96));
        _ = Task.Delay(600).ContinueWith(_ => thread.Post(() => PointerOleWindows.Hide(shield)), TaskScheduler.Default);
    }

    /// The paths of the file drag that touched an edge since the button went down.
    public string[] Caught()
    {
        lock (gate)
        {
            return caught;
        }
    }

    int PointerOle.IDropTarget.DragEnter(ComDataObject data, uint keys, PointerOle.PointL point, ref uint effect)
    {
        var paths = PointerOle.ReadFiles(data);
        if (paths.Length > 0)
        {
            lock (gate)
            {
                caught = paths;
            }
        }

        effect = 0;
        return 0;
    }

    int PointerOle.IDropTarget.DragOver(uint keys, PointerOle.PointL point, ref uint effect)
    {
        effect = 0;
        return 0;
    }

    int PointerOle.IDropTarget.DragLeave() => 0;

    int PointerOle.IDropTarget.Drop(ComDataObject data, uint keys, PointerOle.PointL point, ref uint effect)
    {
        effect = 0;
        return 0;
    }
}

/// Starts a real OLE drag with files that came from another computer, under the cursor that computer drives.
/// A small window goes under the cursor, the shared pointer presses the button in it, and the window runs
/// DoDragDrop. The cursor moves and the button up that follow carry the drag to whatever app is there.
public sealed class DropSource : PointerOle.IDropSource
{
    const uint ButtonDown = 0x0201;
    readonly PointerOleThread thread;
    IntPtr grip;
    string[]? pending;
    Action<bool>? ended;
    volatile bool cancel;
    volatile bool running;

    internal DropSource(PointerOleThread thread)
    {
        this.thread = thread;
        thread.Post(() => grip = PointerOleWindows.Create(OnMessage));
    }

    public bool Running => running;

    /// Shows the grip under x, y, then calls press so the shared pointer presses the button in it.
    public void Start(string[] paths, int x, int y, Action press, Action<bool> done)
    {
        thread.Post(() =>
        {
            pending = paths;
            ended = done;
            cancel = false;
            const int size = 48;
            PointerOleWindows.Show(grip, x - size / 2, y - size / 2, size, size);
            _ = Task.Delay(50).ContinueWith(_ => press(), TaskScheduler.Default);
            _ = Task.Delay(1500).ContinueWith(_ => thread.Post(() =>
            {
                if (pending is not null && !running)
                {
                    // The press never reached the grip.
                    pending = null;
                    PointerOleWindows.Hide(grip);
                    ended?.Invoke(false);
                }
            }), TaskScheduler.Default);
        });
    }

    /// Ends the drag without a drop. The next message in the drag loop sees it.
    public void Cancel()
    {
        cancel = true;
        thread.Post(() =>
        {
            if (pending is not null && !running)
            {
                pending = null;
                PointerOleWindows.Hide(grip);
                ended?.Invoke(false);
            }
        });
    }

    bool OnMessage(uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg != ButtonDown || pending is not { } paths)
        {
            return false;
        }

        pending = null;
        PointerOleWindows.Hide(grip);
        var data = PointerOle.FileData(paths);
        if (data == IntPtr.Zero)
        {
            ended?.Invoke(false);
            return true;
        }

        running = true;
        var dropped = false;
        try
        {
            // Copy only: the target never moves or deletes the stored files.
            var result = PointerOle.DoDragDrop(data, this, 1, out var effect);
            dropped = result == PointerOle.DropDone && effect != 0;
        }
        finally
        {
            running = false;
            Marshal.Release(data);
        }

        ended?.Invoke(dropped);
        return true;
    }

    int PointerOle.IDropSource.QueryContinueDrag(bool escape, uint keys)
    {
        if (escape || cancel)
        {
            return PointerOle.DropCancel;
        }

        return (keys & 0x0001) == 0 ? PointerOle.DropDone : 0;
    }

    int PointerOle.IDropSource.GiveFeedback(uint effect) => PointerOle.DefaultCursors;
}

/// Shared pointer drag pieces. Both start on one OLE thread.
public sealed class PointerDrops
{
    public PointerDrops()
    {
        var thread = new PointerOleThread();
        Catcher = new DropCatcher(thread);
        Source = new DropSource(thread);
    }

    public DropCatcher Catcher { get; }
    public DropSource Source { get; }
}

public static class PointerOle
{
    public const int DropDone = 0x00040100;
    public const int DropCancel = 0x00040101;
    public const int DefaultCursors = 0x00040102;

    [StructLayout(LayoutKind.Sequential)]
    public struct PointL
    {
        public int X;
        public int Y;
    }

    [ComImport]
    [Guid("00000122-0000-0000-C000-000000000046")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IDropTarget
    {
        [PreserveSig]
        int DragEnter([In, MarshalAs(UnmanagedType.Interface)] ComDataObject data, uint keys, PointL point, ref uint effect);

        [PreserveSig]
        int DragOver(uint keys, PointL point, ref uint effect);

        [PreserveSig]
        int DragLeave();

        [PreserveSig]
        int Drop([In, MarshalAs(UnmanagedType.Interface)] ComDataObject data, uint keys, PointL point, ref uint effect);
    }

    [ComImport]
    [Guid("00000121-0000-0000-C000-000000000046")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IDropSource
    {
        [PreserveSig]
        int QueryContinueDrag([MarshalAs(UnmanagedType.Bool)] bool escape, uint keys);

        [PreserveSig]
        int GiveFeedback(uint effect);
    }

    /// The file paths in a dragged data object, from CF_HDROP.
    public static string[] ReadFiles(ComDataObject data)
    {
        try
        {
            var format = new FORMATETC
            {
                cfFormat = 15,
                dwAspect = DVASPECT.DVASPECT_CONTENT,
                lindex = -1,
                tymed = TYMED.TYMED_HGLOBAL,
            };
            if (data.QueryGetData(ref format) != 0)
            {
                return Array.Empty<string>();
            }

            data.GetData(ref format, out var medium);
            if (medium.unionmember == IntPtr.Zero)
            {
                return Array.Empty<string>();
            }

            try
            {
                var count = DragQueryFile(medium.unionmember, 0xFFFFFFFF, null, 0);
                var paths = new List<string>((int)count);
                for (uint index = 0; index < count; index++)
                {
                    var length = (int)DragQueryFile(medium.unionmember, index, null, 0);
                    var buffer = new StringBuilder(length + 1);
                    DragQueryFile(medium.unionmember, index, buffer, buffer.Capacity);
                    var path = buffer.ToString();
                    if (!string.IsNullOrWhiteSpace(path))
                    {
                        paths.Add(path);
                    }
                }

                return paths.ToArray();
            }
            finally
            {
                ReleaseStgMedium(ref medium);
            }
        }
        catch (Exception)
        {
            return Array.Empty<string>();
        }
    }

    /// A shell data object for files in one folder, as Explorer makes it: CF_HDROP, shell IDs and file names.
    public static IntPtr FileData(string[] paths)
    {
        var folder = Path.GetDirectoryName(paths[0]);
        if (string.IsNullOrEmpty(folder) || SHParseDisplayName(folder, IntPtr.Zero, out var parent, 0, out _) != 0)
        {
            return IntPtr.Zero;
        }

        var items = new List<IntPtr>();
        try
        {
            foreach (var path in paths)
            {
                if (SHParseDisplayName(path, IntPtr.Zero, out var item, 0, out _) == 0)
                {
                    items.Add(item);
                }
            }

            if (items.Count == 0)
            {
                return IntPtr.Zero;
            }

            var children = items.Select(ILFindLastID).ToArray();
            var kind = typeof(ComDataObject).GUID;
            return SHCreateDataObject(parent, (uint)children.Length, children, IntPtr.Zero, ref kind, out var data) == 0 ? data : IntPtr.Zero;
        }
        finally
        {
            foreach (var item in items)
            {
                Marshal.FreeCoTaskMem(item);
            }

            Marshal.FreeCoTaskMem(parent);
        }
    }

    [DllImport("ole32.dll")]
    public static extern int RegisterDragDrop(IntPtr window, [MarshalAs(UnmanagedType.Interface)] IDropTarget target);

    [DllImport("ole32.dll")]
    public static extern int DoDragDrop(IntPtr data, [MarshalAs(UnmanagedType.Interface)] IDropSource source, uint allowed, out uint effect);

    [DllImport("ole32.dll")]
    static extern void ReleaseStgMedium(ref STGMEDIUM medium);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern uint DragQueryFile(IntPtr drop, uint index, StringBuilder? file, int length);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SHParseDisplayName(string name, IntPtr bind, out IntPtr pidl, uint wanted, out uint attributes);

    [DllImport("shell32.dll")]
    static extern IntPtr ILFindLastID(IntPtr pidl);

    [DllImport("shell32.dll")]
    static extern int SHCreateDataObject(IntPtr folder, uint count, IntPtr[] children, IntPtr inner, ref Guid kind, out IntPtr data);
}

static class PointerOleNative
{
    [StructLayout(LayoutKind.Sequential)]
    public struct Msg
    {
        public IntPtr Hwnd;
        public uint Message;
        public IntPtr WParam;
        public IntPtr LParam;
        public uint Time;
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct WndClass
    {
        public uint Style;
        public IntPtr WindowProc;
        public int ClassExtra;
        public int WindowExtra;
        public IntPtr Instance;
        public IntPtr Icon;
        public IntPtr Cursor;
        public IntPtr Background;
        public string? MenuName;
        public string ClassName;
    }

    public delegate IntPtr WndProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);

    [DllImport("ole32.dll")]
    public static extern int OleInitialize(IntPtr reserved);

    [DllImport("kernel32.dll")]
    public static extern uint GetCurrentThreadId();

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr GetModuleHandle(string? name);

    [DllImport("user32.dll")]
    public static extern bool PostThreadMessage(uint thread, uint msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern bool PeekMessage(out Msg message, IntPtr hwnd, uint min, uint max, uint remove);

    [DllImport("user32.dll")]
    public static extern int GetMessage(out Msg message, IntPtr hwnd, uint min, uint max);

    [DllImport("user32.dll")]
    public static extern bool TranslateMessage(ref Msg message);

    [DllImport("user32.dll")]
    public static extern IntPtr DispatchMessage(ref Msg message);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern ushort RegisterClass(ref WndClass cls);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr CreateWindowEx(uint exStyle, string cls, string name, uint style, int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);

    [DllImport("user32.dll")]
    public static extern IntPtr DefWindowProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern bool SetLayeredWindowAttributes(IntPtr hwnd, uint key, byte alpha, uint flags);

    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, uint flags);

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hwnd, int command);

    [DllImport("user32.dll")]
    public static extern IntPtr LoadCursor(IntPtr instance, int name);
}
