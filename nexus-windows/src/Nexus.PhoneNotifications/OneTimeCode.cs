using System.Runtime.InteropServices;
using System.Text.RegularExpressions;

namespace Nexus.PhoneNotifications;

/// Finds the one-time code in a text message, so it can be pasted or copied without reading the whole message.
/// The same rule as on the Mac.
public static partial class OneTimeCode
{
    [GeneratedRegex(@"\b(code|otp|pin|passcode|password|verification)\b|код|парол|подтвержд", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Hint();

    /// Four to eight digits, or two groups of three. Not a part of a longer number, a date, a price, or a phone number.
    [GeneratedRegex(@"(?<![\d.,:/+$€£₽-])(\d{3}[ -]\d{3}|\d{4,8})(?![\d:/-]|[.,]\d|\s?(₽|руб|р\.|rub|usd|eur|\$|€|£))", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Digits();

    public static string? Find(string? text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return null;
        }

        var word = Hint().Match(text);
        if (!word.Success)
        {
            return null;
        }

        var found = Digits().Matches(text);
        if (found.Count == 0)
        {
            return null;
        }

        // "Your code is 123456" and "123456 is your code" are both common. The number after the word wins.
        var match = found.FirstOrDefault(item => item.Index >= word.Index) ?? found[0];
        return new string(match.Groups[1].Value.Where(char.IsDigit).ToArray());
    }
}

/// Types a code into the field that has the keyboard, the way AutoFill puts in a code from Messages.
public static class CodeEntry
{
    /// False when no other app's window has the keyboard: the code is then only copied.
    public static bool Type(string code)
    {
        var window = GetForegroundWindow();
        if (window == IntPtr.Zero || code.Length == 0)
        {
            return false;
        }

        GetWindowThreadProcessId(window, out var process);
        if (process == (uint)Environment.ProcessId)
        {
            return false;
        }

        var inputs = new Input[code.Length * 2];
        for (var index = 0; index < code.Length; index++)
        {
            inputs[index * 2] = new Input { Type = 1, Key = new KeyInput { Scan = code[index], Flags = Unicode } };
            inputs[index * 2 + 1] = new Input { Type = 1, Key = new KeyInput { Scan = code[index], Flags = Unicode | KeyUp } };
        }

        return SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>()) == inputs.Length;
    }

    const uint Unicode = 0x0004;
    const uint KeyUp = 0x0002;

    [StructLayout(LayoutKind.Explicit)]
    struct Input
    {
        [FieldOffset(0)] public uint Type;
        // The union starts at the pointer size, and is as large as its largest member, the mouse input.
        [FieldOffset(8)] public KeyInput Key;
        [FieldOffset(8)] MouseInput mouse;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct KeyInput
    {
        public ushort VirtualKey;
        public ushort Scan;
        public uint Flags;
        public uint Time;
        public IntPtr Extra;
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

    [DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);

    [DllImport("user32.dll")]
    static extern uint SendInput(uint count, Input[] inputs, int size);
}
