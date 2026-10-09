using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

namespace Nexus.ClipboardSync;

static class ClipboardFileImage
{
    const long MaxBytes = 200L * 1024 * 1024;

    public static byte[]? ToPng(string path)
    {
        try
        {
            var info = new FileInfo(path);
            if (!info.Exists || info.Length == 0 || info.Length > MaxBytes)
            {
                return null;
            }

            return Encode(path);
        }
        catch (Exception)
        {
            return null;
        }
    }

    static byte[]? Encode(string path)
    {
        var init = CoInitializeEx(IntPtr.Zero, 0);
        var owns = init == 0;
        IWICImagingFactory? factory = null;
        IWICBitmapDecoder? decoder = null;
        IWICBitmapFrameDecode? frame = null;
        IWICFormatConverter? converter = null;
        IWICBitmapEncoder? encoder = null;
        IWICBitmapFrameEncode? encoded = null;
        IStream? stream = null;
        try
        {
            var factoryId = new Guid("CACAF262-9370-4615-A13B-9F5539DA4C0A");
            var factoryInterface = new Guid("EC5EC8A9-C395-4314-9C77-54D7A935FF70");
            if (CoCreateInstance(ref factoryId, IntPtr.Zero, 1, ref factoryInterface, out factory) < 0 || factory is null)
            {
                return null;
            }

            if (factory.CreateDecoderFromFilename(path, IntPtr.Zero, 0x80000000, 0, out decoder) < 0 || decoder is null)
            {
                return null;
            }

            if (decoder.GetFrame(0, out frame) < 0 || frame is null)
            {
                return null;
            }

            if (factory.CreateFormatConverter(out converter) < 0 || converter is null)
            {
                return null;
            }

            var pixels = new Guid("6FDDC324-4E03-4BFE-B185-3D77768DC910");
            if (converter.Initialize(frame, ref pixels, 0, IntPtr.Zero, 0, 0) < 0)
            {
                return null;
            }

            if (converter.GetSize(out var width, out var height) < 0 || width == 0 || height == 0)
            {
                return null;
            }

            if (CreateStreamOnHGlobal(IntPtr.Zero, true, out stream) < 0 || stream is null)
            {
                return null;
            }

            var png = new Guid("1B7CFAF4-713F-473C-BBCD-6137425FAEAF");
            if (factory.CreateEncoder(ref png, IntPtr.Zero, out encoder) < 0 || encoder is null)
            {
                return null;
            }

            if (encoder.Initialize(stream, 2) < 0 || encoder.CreateNewFrame(out encoded, IntPtr.Zero) < 0 || encoded is null)
            {
                return null;
            }

            if (encoded.Initialize(IntPtr.Zero) < 0
                || encoded.SetSize(width, height) < 0
                || encoded.SetResolution(96, 96) < 0
                || encoded.SetPixelFormat(ref pixels) < 0
                || encoded.WriteSource(converter, IntPtr.Zero) < 0
                || encoded.Commit() < 0
                || encoder.Commit() < 0)
            {
                return null;
            }

            stream.Stat(out var stat, 1);
            if (stat.cbSize <= 0 || stat.cbSize > MaxBytes)
            {
                return null;
            }

            stream.Seek(0, 0, IntPtr.Zero);
            var bytes = new byte[stat.cbSize];
            stream.Read(bytes, bytes.Length, IntPtr.Zero);
            return bytes.Length >= 8 && bytes[0] == 137 && bytes[1] == 80 && bytes[2] == 78 && bytes[3] == 71
                ? bytes
                : null;
        }
        finally
        {
            Release(encoded);
            Release(encoder);
            Release(converter);
            Release(frame);
            Release(decoder);
            Release(factory);
            Release(stream);

            if (owns)
            {
                CoUninitialize();
            }
        }
    }

    static void Release(object? value)
    {
        if (value is not null)
        {
#pragma warning disable CA1416
            Marshal.ReleaseComObject(value);
#pragma warning restore CA1416
        }
    }

    [DllImport("ole32.dll")]
    static extern int CoInitializeEx(IntPtr reserved, uint apartment);

    [DllImport("ole32.dll")]
    static extern void CoUninitialize();

    [DllImport("ole32.dll")]
    static extern int CoCreateInstance(ref Guid clsid, IntPtr outer, uint context, ref Guid iid, out IWICImagingFactory factory);

    [DllImport("ole32.dll")]
    static extern int CreateStreamOnHGlobal(IntPtr memory, bool deleteOnRelease, out IStream stream);
}

[ComImport]
[Guid("EC5EC8A9-C395-4314-9C77-54D7A935FF70")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IWICImagingFactory
{
    [PreserveSig]
    int CreateDecoderFromFilename([MarshalAs(UnmanagedType.LPWStr)] string filename, IntPtr vendor, uint access, uint options, out IWICBitmapDecoder decoder);

    [PreserveSig]
    int CreateDecoderFromStream(IntPtr stream, IntPtr vendor, uint options, out IntPtr decoder);

    [PreserveSig]
    int CreateDecoderFromFileHandle(IntPtr file, IntPtr vendor, uint options, out IntPtr decoder);

    [PreserveSig]
    int CreateComponentInfo(ref Guid component, out IntPtr info);

    [PreserveSig]
    int CreateDecoder(ref Guid container, IntPtr vendor, out IntPtr decoder);

    [PreserveSig]
    int CreateEncoder(ref Guid container, IntPtr vendor, out IWICBitmapEncoder encoder);

    [PreserveSig]
    int CreatePalette(out IntPtr palette);

    [PreserveSig]
    int CreateFormatConverter(out IWICFormatConverter converter);
}

[ComImport]
[Guid("9EDDE9E7-8DEE-47EA-99DF-E6FAF2ED44BF")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IWICBitmapDecoder
{
    [PreserveSig]
    int QueryCapability(IntPtr stream, out uint capability);

    [PreserveSig]
    int Initialize(IntPtr stream, uint options);

    [PreserveSig]
    int GetContainerFormat(out Guid container);

    [PreserveSig]
    int GetDecoderInfo(out IntPtr info);

    [PreserveSig]
    int CopyPalette(IntPtr palette);

    [PreserveSig]
    int GetMetadataQueryReader(out IntPtr reader);

    [PreserveSig]
    int GetPreview(out IntPtr preview);

    [PreserveSig]
    int GetColorContexts(uint count, IntPtr contexts, out uint actual);

    [PreserveSig]
    int GetThumbnail(out IntPtr thumbnail);

    [PreserveSig]
    int GetFrameCount(out uint count);

    [PreserveSig]
    int GetFrame(uint index, out IWICBitmapFrameDecode frame);
}

[ComImport]
[Guid("3B16811B-6A43-4EC9-A813-3D930C13B940")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IWICBitmapFrameDecode
{
    [PreserveSig]
    int GetSize(out uint width, out uint height);

    [PreserveSig]
    int GetPixelFormat(out Guid format);

    [PreserveSig]
    int GetResolution(out double dpiX, out double dpiY);

    [PreserveSig]
    int CopyPalette(IntPtr palette);

    [PreserveSig]
    int CopyPixels(IntPtr rectangle, uint stride, uint size, IntPtr buffer);
}

[ComImport]
[Guid("00000301-A8F2-4877-BA0A-FD2B6645FB94")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IWICFormatConverter
{
    [PreserveSig]
    int GetSize(out uint width, out uint height);

    [PreserveSig]
    int GetPixelFormat(out Guid format);

    [PreserveSig]
    int GetResolution(out double dpiX, out double dpiY);

    [PreserveSig]
    int CopyPalette(IntPtr palette);

    [PreserveSig]
    int CopyPixels(IntPtr rectangle, uint stride, uint size, IntPtr buffer);

    [PreserveSig]
    int Initialize(IWICBitmapFrameDecode source, ref Guid format, int dither, IntPtr palette, double alpha, int translate);
}

[ComImport]
[Guid("00000103-A8F2-4877-BA0A-FD2B6645FB94")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IWICBitmapEncoder
{
    [PreserveSig]
    int Initialize(IStream stream, uint cache);

    [PreserveSig]
    int GetContainerFormat(out Guid container);

    [PreserveSig]
    int GetEncoderInfo(out IntPtr info);

    [PreserveSig]
    int SetColorContexts(uint count, IntPtr contexts);

    [PreserveSig]
    int SetPalette(IntPtr palette);

    [PreserveSig]
    int SetThumbnail(IntPtr thumbnail);

    [PreserveSig]
    int SetPreview(IntPtr preview);

    [PreserveSig]
    int CreateNewFrame(out IWICBitmapFrameEncode frame, IntPtr options);

    [PreserveSig]
    int Commit();
}

[ComImport]
[Guid("00000105-A8F2-4877-BA0A-FD2B6645FB94")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IWICBitmapFrameEncode
{
    [PreserveSig]
    int Initialize(IntPtr options);

    [PreserveSig]
    int SetSize(uint width, uint height);

    [PreserveSig]
    int SetResolution(double dpiX, double dpiY);

    [PreserveSig]
    int SetPixelFormat(ref Guid format);

    [PreserveSig]
    int SetColorContexts(uint count, IntPtr contexts);

    [PreserveSig]
    int SetPalette(IntPtr palette);

    [PreserveSig]
    int SetThumbnail(IntPtr thumbnail);

    [PreserveSig]
    int WritePixels(uint lines, uint stride, uint size, IntPtr pixels);

    [PreserveSig]
    int WriteSource(IWICFormatConverter source, IntPtr rectangle);

    [PreserveSig]
    int Commit();
}
