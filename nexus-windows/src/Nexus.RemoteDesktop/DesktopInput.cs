using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

static class DesktopInput
{
    public static bool Interactive()
    {
        if (!Environment.UserInteractive)
        {
            return false;
        }

        return ProcessIdToSessionId((uint)Environment.ProcessId, out var session) && session != 0;
    }

    public static void Move(int x, int y)
    {
        if (!Interactive())
        {
            return;
        }

        SetCursorPos(x, y);
    }

    public static void Button(int x, int y, byte button, bool down)
    {
        if (!Interactive())
        {
            return;
        }

        SetCursorPos(x, y);
        var flags = button == 1
            ? (down ? MouseRightDown : MouseRightUp)
            : (down ? MouseLeftDown : MouseLeftUp);
        var input = new Input
        {
            Type = Mouse,
            Mouse = new MouseInput { Flags = flags },
        };
        SendInput(1, new[] { input }, Marshal.SizeOf<Input>());
    }

    public static void Key(ushort virtualKey, bool down)
    {
        if (!Interactive())
        {
            return;
        }

        var input = new Input
        {
            Type = Keyboard,
            Key = new KeyInput
            {
                VirtualKey = virtualKey,
                Flags = down ? 0 : KeyUp,
            },
        };
        SendInput(1, new[] { input }, Marshal.SizeOf<Input>());
    }

    public static void Scroll(short delta)
    {
        if (!Interactive() || delta == 0)
        {
            return;
        }

        var input = new Input
        {
            Type = Mouse,
            Mouse = new MouseInput { Flags = MouseWheel, Data = unchecked((uint)delta) },
        };
        SendInput(1, new[] { input }, Marshal.SizeOf<Input>());
    }

    const uint Mouse = 0;
    const uint Keyboard = 1;
    const uint MouseLeftDown = 0x0002;
    const uint MouseLeftUp = 0x0004;
    const uint MouseRightDown = 0x0008;
    const uint MouseRightUp = 0x0010;
    const uint MouseWheel = 0x0800;
    const uint KeyUp = 0x0002;

    [DllImport("user32.dll")]
    static extern bool SetCursorPos(int x, int y);

    [DllImport("user32.dll")]
    static extern uint SendInput(uint count, Input[] inputs, int size);

    [DllImport("kernel32.dll")]
    static extern bool ProcessIdToSessionId(uint processId, out uint sessionId);

    [StructLayout(LayoutKind.Sequential)]
    struct Input
    {
        public uint Type;
        public InputUnion Union;
        public MouseInput Mouse
        {
            get => Union.Mouse;
            set => Union.Mouse = value;
        }
        public KeyInput Key
        {
            get => Union.Key;
            set => Union.Key = value;
        }
    }

    [StructLayout(LayoutKind.Explicit)]
    struct InputUnion
    {
        [FieldOffset(0)] public MouseInput Mouse;
        [FieldOffset(0)] public KeyInput Key;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct MouseInput
    {
        public int X;
        public int Y;
        public uint Data;
        public uint Flags;
        public uint Time;
        public IntPtr Extra;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct KeyInput
    {
        public ushort VirtualKey;
        public ushort Scan;
        public uint Flags;
        public uint Time;
        public IntPtr Extra;
        readonly uint pad;
    }
}
