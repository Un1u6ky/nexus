using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

public static class DesktopInput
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

    static byte applied;

    public static void Key(ushort virtualKey, bool down, byte modifiers = 0)
    {
        if (!Interactive())
        {
            return;
        }

        if (IsModifier(virtualKey))
        {
            applied = modifiers;
        }
        else
        {
            Sync(modifiers);
        }

        Send(virtualKey, down);
    }

    public static void NextLanguage()
    {
        if (!Interactive())
        {
            return;
        }

        Sync(0);
        SendMany((0x5B, true), (0x20, true), (0x20, false), (0x5B, false));
    }

    static bool IsModifier(ushort virtualKey) => virtualKey is 0x10 or 0x11 or 0x12 or 0x14 or 0x5B or 0x5C or 0xA0 or 0xA1 or 0xA2 or 0xA3 or 0xA4 or 0xA5;

    static void Sync(byte modifiers)
    {
        Hold(MacKeys.Shift, 0xA0, modifiers);
        Hold(MacKeys.Control, 0xA2, modifiers);
        Hold(MacKeys.Option, 0xA4, modifiers);
        Hold(MacKeys.Command, 0x5B, modifiers);
    }

    static void Hold(byte bit, ushort virtualKey, byte modifiers)
    {
        var want = (modifiers & bit) != 0;
        var have = (applied & bit) != 0;
        if (want == have)
        {
            return;
        }

        Send(virtualKey, want);
        applied = want ? (byte)(applied | bit) : (byte)(applied & ~bit);
    }

    static void Send(ushort virtualKey, bool down) => SendMany((virtualKey, down));

    static void SendMany(params (ushort VirtualKey, bool Down)[] keys)
    {
        var inputs = new Input[keys.Length];
        for (var index = 0; index < keys.Length; index++)
        {
            var (virtualKey, down) = keys[index];
            var flags = down ? 0u : KeyUp;
            if (Extended(virtualKey))
            {
                flags |= ExtendedKey;
            }

            inputs[index] = new Input
            {
                Type = Keyboard,
                Key = new KeyInput
                {
                    VirtualKey = virtualKey,
                    Scan = (ushort)MapVirtualKey(virtualKey, 0),
                    Flags = flags,
                },
            };
        }

        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>());
    }

    static bool Extended(ushort virtualKey) => virtualKey is 0x21 or 0x22 or 0x23 or 0x24 or 0x25 or 0x26 or 0x27 or 0x28 or 0x2D or 0x2E or 0x5B or 0x5C or 0x6F or 0xA3 or 0xA5;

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

    const uint ExtendedKey = 0x0001;

    [DllImport("user32.dll")]
    static extern uint SendInput(uint count, Input[] inputs, int size);

    [DllImport("user32.dll")]
    static extern uint MapVirtualKey(uint code, uint mapType);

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
