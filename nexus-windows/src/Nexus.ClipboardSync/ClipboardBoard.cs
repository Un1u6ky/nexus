using System.IO.Compression;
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
    const uint CfHdrop = 15;
    const uint GmemMoveable = 0x0002;
    static readonly HashSet<string> ImageExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "webp",
    };

    readonly object gate = new();
    System.Threading.Timer? timer;
    uint sequence;
    string? suppress;
    byte[]? suppressImage;
    bool watching;
    bool disposed;

    public event Action<string>? LocalCopy;
    public event Action<byte[]>? LocalImage;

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

    public void ReceiveImage(byte[] png)
    {
        if (png.Length == 0)
        {
            return;
        }

        lock (gate)
        {
            suppressImage = png;
        }

        try
        {
            WriteImage(png);
        }
        catch (Exception)
        {
        }

        lock (gate)
        {
            sequence = GetClipboardSequenceNumber();
        }
    }

    public void CatchUp()
    {
        lock (gate)
        {
            sequence = GetClipboardSequenceNumber();
            suppress = null;
            suppressImage = null;
        }
    }

    public void NoteClipboardWrite(Action write)
    {
        lock (gate)
        {
            write();
            sequence = GetClipboardSequenceNumber();
            suppress = null;
            suppressImage = null;
        }
    }

    void Poll()
    {
        try
        {
            PollOnce();
        }
        catch (Exception)
        {
        }
    }

    void PollOnce()
    {
        string? copy = null;
        byte[]? image = null;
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
            image = ReadImage();
            if (image is { Length: > 0 })
            {
                if (suppressImage is not null && image.AsSpan().SequenceEqual(suppressImage))
                {
                    suppressImage = null;
                    return;
                }

                suppressImage = null;
            }
            else
            {
                image = null;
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
        }

        if (image is not null)
        {
            try
            {
                LocalImage?.Invoke(image);
            }
            catch (Exception)
            {
            }
        }
        else if (copy is not null)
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

    static byte[]? ReadImage()
    {
        if (!OpenClipboard(IntPtr.Zero))
        {
            return null;
        }

        var open = true;
        try
        {
            var png = CopyFormat(PngFormat);
            if (png is { Length: > 0 })
            {
                return png;
            }

            var file = SingleImageFile();
            var dib = CopyFormat(8);
            CloseClipboard();
            open = false;
            if (file is not null)
            {
                var encoded = ClipboardFileImage.ToPng(file);
                if (encoded is { Length: > 0 })
                {
                    return encoded;
                }
            }

            return dib is null ? null : DibToPng(dib);
        }
        finally
        {
            if (open)
            {
                CloseClipboard();
            }
        }
    }

    static string? SingleImageFile()
    {
        var drop = GetClipboardData(CfHdrop);
        if (drop == IntPtr.Zero || DragQueryFile(drop, 0xFFFFFFFF, null, 0) != 1)
        {
            return null;
        }

        var length = (int)DragQueryFile(drop, 0, null, 0);
        if (length <= 0 || length > 32767)
        {
            return null;
        }

        var buffer = new StringBuilder(length + 1);
        if (DragQueryFile(drop, 0, buffer, buffer.Capacity) == 0)
        {
            return null;
        }

        var path = buffer.ToString();
        var extension = Path.GetExtension(path);
        if (extension.Length < 2 || !ImageExtensions.Contains(extension[1..]))
        {
            return null;
        }

        return path;
    }

    static byte[]? CopyFormat(uint format)
    {
        var handle = GetClipboardData(format);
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
            var size = GlobalSize(handle);
            if (size == UIntPtr.Zero || size.ToUInt64() > 200 * 1024 * 1024)
            {
                return null;
            }

            var bytes = new byte[size.ToUInt64()];
            Marshal.Copy(pointer, bytes, 0, bytes.Length);
            return bytes;
        }
        finally
        {
            GlobalUnlock(handle);
        }
    }

    static void WriteImage(byte[] png)
    {
        for (var attempt = 0; attempt < 5; attempt++)
        {
            if (!OpenClipboard(IntPtr.Zero))
            {
                Thread.Sleep(20);
                continue;
            }

            var memory = IntPtr.Zero;
            try
            {
                EmptyClipboard();
                memory = GlobalAlloc(GmemMoveable, (UIntPtr)png.Length);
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

                Marshal.Copy(png, 0, pointer, png.Length);
                GlobalUnlock(memory);
                if (SetClipboardData(PngFormat, memory) == IntPtr.Zero)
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
    }

    static readonly uint PngFormat = RegisterClipboardFormat("PNG");

    static byte[]? DibToPng(byte[] dib)
    {
        if (dib.Length < 40)
        {
            return null;
        }

        var header = BitConverter.ToInt32(dib, 0);
        var width = BitConverter.ToInt32(dib, 4);
        var height = BitConverter.ToInt32(dib, 8);
        var planes = BitConverter.ToInt16(dib, 12);
        var bits = BitConverter.ToInt16(dib, 14);
        var compression = BitConverter.ToInt32(dib, 16);
        if (header < 40 || planes != 1 || bits != 32 || compression != 0 || width <= 0 || width > 8000)
        {
            return null;
        }

        var topDown = height < 0;
        var rows = Math.Abs(height);
        if (rows is <= 0 or > 8000)
        {
            return null;
        }

        if (width > int.MaxValue / 4)
        {
            return null;
        }

        var stride = width * 4;
        var pixels = (long)header + (long)stride * rows;
        if (pixels < 0 || pixels > dib.Length)
        {
            return null;
        }

        using var raw = new MemoryStream();
        for (var y = 0; y < rows; y++)
        {
            var source = header + (topDown ? y : rows - 1 - y) * stride;
            raw.WriteByte(0);
            for (var x = 0; x < width; x++)
            {
                raw.WriteByte(dib[source + x * 4 + 2]);
                raw.WriteByte(dib[source + x * 4 + 1]);
                raw.WriteByte(dib[source + x * 4]);
            }
        }

        using var compressed = new MemoryStream();
        raw.Position = 0;
        using (var zlib = new ZLibStream(compressed, CompressionLevel.Fastest, leaveOpen: true))
        {
            raw.CopyTo(zlib);
        }

        var idat = compressed.ToArray();
        using var png = new MemoryStream();
        png.Write(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 });
        WriteChunk(png, "IHDR", PngHeader(width, rows));
        WriteChunk(png, "IDAT", idat);
        WriteChunk(png, "IEND", Array.Empty<byte>());
        return png.ToArray();
    }

    static byte[] PngHeader(int width, int height)
    {
        var bytes = new byte[13];
        WriteInt(bytes, 0, width);
        WriteInt(bytes, 4, height);
        bytes[8] = 8;
        bytes[9] = 2;
        return bytes;
    }

    static void WriteInt(byte[] bytes, int offset, int value)
    {
        WriteUInt(bytes, offset, (uint)value);
    }

    static void WriteUInt(byte[] bytes, int offset, uint value)
    {
        bytes[offset] = (byte)(value >> 24);
        bytes[offset + 1] = (byte)(value >> 16);
        bytes[offset + 2] = (byte)(value >> 8);
        bytes[offset + 3] = (byte)value;
    }

    static void WriteChunk(Stream stream, string name, byte[] data)
    {
        var length = new byte[4];
        WriteInt(length, 0, data.Length);
        stream.Write(length);
        var kind = Encoding.ASCII.GetBytes(name);
        stream.Write(kind);
        stream.Write(data);
        var crc = new byte[4];
        WriteUInt(crc, 0, Crc(kind, data));
        stream.Write(crc);
    }

    static uint Crc(byte[] kind, byte[] data)
    {
        var crc = 0xFFFFFFFFu;
        foreach (var part in new[] { kind, data })
        {
            foreach (var value in part)
            {
                crc ^= value;
                for (var bit = 0; bit < 8; bit++)
                {
                    crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB88320u : crc >> 1;
                }
            }
        }

        return ~crc;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern uint DragQueryFile(IntPtr drop, uint index, StringBuilder? path, int capacity);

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

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern uint RegisterClipboardFormat(string name);

    [DllImport("kernel32.dll")]
    static extern UIntPtr GlobalSize(IntPtr memory);

    [DllImport("kernel32.dll")]
    static extern IntPtr GlobalLock(IntPtr memory);

    [DllImport("kernel32.dll")]
    static extern bool GlobalUnlock(IntPtr memory);

    [DllImport("kernel32.dll")]
    static extern IntPtr GlobalAlloc(uint flags, UIntPtr bytes);

    [DllImport("kernel32.dll")]
    static extern IntPtr GlobalFree(IntPtr memory);
}
