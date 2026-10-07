using System.Runtime.InteropServices;
using System.Text;

namespace Nexus.ClipboardSync;

public sealed class ClipboardPeer
{
    public required Guid Id { get; init; }
    public required string Name { get; init; }
}

/// Watches the Windows clipboard and writes Unicode text back into it.
/// Ctrl+C already fills the clipboard; this only notices that change.
public sealed class ClipboardBoard : IDisposable
{
    const uint CfUnicodeText = 13;
    const uint GmemMoveable = 0x0002;

    readonly object gate = new();
    System.Threading.Timer? timer;
    uint sequence;
    string? suppress;
    bool watching;
    bool disposed;

    public event Action<string>? LocalCopy;

    public string LastText { get; private set; } = "";

    public void SetWatching(bool on)
    {
        lock (gate)
        {
            watching = on;
            if (on)
            {
                sequence = GetClipboardSequenceNumber();
            }

            if (on && timer is null)
            {
                timer = new System.Threading.Timer(_ => Poll(), null, 400, 400);
            }
        }
    }

    public void Receive(string text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return;
        }

        lock (gate)
        {
            suppress = text;
            LastText = text;
        }

        Write(text);
        lock (gate)
        {
            sequence = GetClipboardSequenceNumber();
        }
    }

    public void Dispose()
    {
        lock (gate)
        {
            disposed = true;
            watching = false;
            timer?.Dispose();
            timer = null;
        }
    }

    void Poll()
    {
        string? copy = null;
        lock (gate)
        {
            if (disposed || !watching)
            {
                return;
            }

            var next = GetClipboardSequenceNumber();
            if (next == sequence)
            {
                return;
            }

            sequence = next;
            var text = Read();
            if (string.IsNullOrEmpty(text))
            {
                return;
            }

            if (suppress is not null && text == suppress)
            {
                suppress = null;
                return;
            }

            LastText = text;
            copy = text;
        }

        if (copy is not null)
        {
            try
            {
                LocalCopy?.Invoke(copy);
            }
            catch (Exception)
            {
            }
        }
    }

    static string? Read()
    {
        if (!OpenClipboard(IntPtr.Zero))
        {
            return null;
        }

        try
        {
            var handle = GetClipboardData(CfUnicodeText);
            if (handle == IntPtr.Zero)
            {
                return null;
            }

            var pointer = GlobalLock(handle);
            if (pointer == IntPtr.Zero)
            {
                return null;
            }

            try
            {
                return Marshal.PtrToStringUni(pointer);
            }
            finally
            {
                GlobalUnlock(handle);
            }
        }
        finally
        {
            CloseClipboard();
        }
    }

    static void Write(string text)
    {
        var bytes = Encoding.Unicode.GetBytes(text + "\0");
        for (var attempt = 0; attempt < 5; attempt++)
        {
            if (OpenClipboard(IntPtr.Zero))
            {
                var memory = IntPtr.Zero;
                try
                {
                    EmptyClipboard();
                    memory = GlobalAlloc(GmemMoveable, (UIntPtr)bytes.Length);
                    if (memory == IntPtr.Zero)
                    {
                        return;
                    }

                    var pointer = GlobalLock(memory);
                    if (pointer == IntPtr.Zero)
                    {
                        GlobalFree(memory);
                        return;
                    }

                    Marshal.Copy(bytes, 0, pointer, bytes.Length);
                    GlobalUnlock(memory);
                    if (SetClipboardData(CfUnicodeText, memory) == IntPtr.Zero)
                    {
                        GlobalFree(memory);
                    }

                    memory = IntPtr.Zero;
                    return;
                }
                finally
                {
                    if (memory != IntPtr.Zero)
                    {
                        GlobalFree(memory);
                    }

                    CloseClipboard();
                }
            }

            Thread.Sleep(20);
        }
    }

    [DllImport("user32.dll")]
    static extern bool OpenClipboard(IntPtr owner);

    [DllImport("user32.dll")]
    static extern bool CloseClipboard();

    [DllImport("user32.dll")]
    static extern bool EmptyClipboard();

    [DllImport("user32.dll")]
    static extern IntPtr GetClipboardData(uint format);

    [DllImport("user32.dll")]
    static extern IntPtr SetClipboardData(uint format, IntPtr memory);

    [DllImport("user32.dll")]
    static extern uint GetClipboardSequenceNumber();

    [DllImport("kernel32.dll")]
    static extern IntPtr GlobalLock(IntPtr memory);

    [DllImport("kernel32.dll")]
    static extern bool GlobalUnlock(IntPtr memory);

    [DllImport("kernel32.dll")]
    static extern IntPtr GlobalAlloc(uint flags, UIntPtr bytes);

    [DllImport("kernel32.dll")]
    static extern IntPtr GlobalFree(IntPtr memory);
}
