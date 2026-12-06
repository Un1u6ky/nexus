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
        SendMouse(ButtonFlags(button, down));
    }

    public static void MoveRelative(int dx, int dy)
    {
        if (dx != 0 || dy != 0)
        {
            SendMouse(MouseMove, x: dx, y: dy);
        }
    }

    public static bool PointerButton(byte button, bool down) => SendMouse(ButtonFlags(button, down));

    public static void Click(byte button, int count)
    {
        var inputs = new Input[count * 2];
        for (int i = 0; i < inputs.Length; i++)
        {
            inputs[i] = MouseEvent(ButtonFlags(button, i % 2 == 0));
        }

        var sent = SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>());
        if (sent % 2 != 0)
        {
            PointerButton(button, false);
        }
    }

    static uint ButtonFlags(byte button, bool down) => button switch
    {
        1 => down ? MouseRightDown : MouseRightUp,
        2 => down ? MouseMiddleDown : MouseMiddleUp,
        _ => down ? MouseLeftDown : MouseLeftUp,
    };

    public static void Wheel(int horizontal, int vertical)
    {
        if (vertical != 0)
        {
            SendMouse(MouseWheel, vertical);
        }

        if (horizontal != 0)
        {
            SendMouse(MouseHorizontalWheel, horizontal);
        }
    }

    public static void TapKey(ushort virtualKey) => SendMany((virtualKey, true), (virtualKey, false));

    public static bool SelectWindow(bool previous, bool begin)
    {
        if (IsDown(VkControl) || IsDown(0x5B) || IsDown(0x5C) ||
            (!previous && IsDown(VkShift)) || IsDown(VkAlt) == begin)
        {
            return false;
        }

        Input[] tab = [KeyEvent(0x09, true), KeyEvent(0x09, false)];
        if (begin)
        {
            tab = [KeyEvent(VkAlt, true), .. tab];
        }

        return SendChord(tab, previous ? [VkShift] : []);
    }

    public static bool FinishWindowSwitch(bool cancel)
    {
        if (cancel && IsDown(VkAlt))
        {
            TapKey(0x1B);
        }

        return SendChord([KeyEvent(VkAlt, false)]);
    }

    static bool SendChord(Input[] action, params ushort[] modifiers)
    {
        var pressed = modifiers.Where(key => !IsDown(key)).ToArray();
        var batch = pressed.Select(key => KeyEvent(key, true))
            .Concat(action)
            .Concat(pressed.Reverse().Select(key => KeyEvent(key, false)))
            .ToArray();
        var sent = SendInput((uint)batch.Length, batch, Marshal.SizeOf<Input>());
        if (sent > 0 && sent < batch.Length)
        {
            // Undo any key presses from the batch that were sent without their corresponding release.
            var held = batch.Take((int)sent)
                .Where(input => input.Type == Keyboard)
                .GroupBy(input => input.Key.VirtualKey)
                .Where(events => (events.Last().Key.Flags & KeyUp) == 0)
                .Select(events => KeyEvent(events.Key, false))
                .Reverse()
                .ToArray();
            if (held.Length > 0)
            {
                SendInput((uint)held.Length, held, Marshal.SizeOf<Input>());
            }
        }

        return sent == batch.Length;
    }

    static bool IsDown(ushort key) => GetAsyncKeyState(key) < 0;

    public static void TypeText(string text)
    {
        var inputs = new Input[text.Length * 2];
        for (int i = 0; i < text.Length; i++)
        {
            var key = new KeyInput { Scan = text[i], Flags = UnicodeKey };
            inputs[2 * i] = new Input { Type = Keyboard, Key = key };
            key.Flags |= KeyUp;
            inputs[2 * i + 1] = new Input { Type = Keyboard, Key = key };
        }

        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>());
    }

    static Input MouseEvent(uint flags, int data = 0, int x = 0, int y = 0) => new()
    {
        Type = Mouse,
        Mouse = new MouseInput { Flags = flags, Data = unchecked((uint)data), X = x, Y = y },
    };

    static bool SendMouse(uint flags, int data = 0, int x = 0, int y = 0)
    {
        return SendInput(1, new[] { MouseEvent(flags, data, x, y) }, Marshal.SizeOf<Input>()) == 1;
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
        var inputs = keys.Select(key => KeyEvent(key.VirtualKey, key.Down)).ToArray();
        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>());
    }

    static Input KeyEvent(ushort virtualKey, bool down)
    {
        var flags = down ? 0u : KeyUp;
        if (Extended(virtualKey))
        {
            flags |= ExtendedKey;
        }

        return new Input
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

    static bool Extended(ushort virtualKey) => virtualKey is 0x21 or 0x22 or 0x23 or 0x24 or 0x25 or 0x26 or 0x27 or 0x28 or 0x2D or 0x2E or 0x5B or 0x5C or 0x6F or 0xA3 or 0xA5;

    public static void Scroll(short delta)
    {
        if (!Interactive() || delta == 0)
        {
            return;
        }

        Wheel(0, delta);
    }

    const uint Mouse = 0;
    const uint Keyboard = 1;
    const uint MouseMove = 0x0001;
    const uint MouseLeftDown = 0x0002;
    const uint MouseLeftUp = 0x0004;
    const uint MouseRightDown = 0x0008;
    const uint MouseRightUp = 0x0010;
    const uint MouseMiddleDown = 0x0020;
    const uint MouseMiddleUp = 0x0040;
    const uint MouseWheel = 0x0800;
    const uint MouseHorizontalWheel = 0x1000;
    const uint KeyUp = 0x0002;
    const uint UnicodeKey = 0x0004;
    const ushort VkShift = 0x10;
    const ushort VkControl = 0x11;
    const ushort VkAlt = 0x12;

    [DllImport("user32.dll")]
    static extern short GetAsyncKeyState(int virtualKey);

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
