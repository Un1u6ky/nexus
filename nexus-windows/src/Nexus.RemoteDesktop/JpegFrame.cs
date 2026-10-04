using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

static class JpegFrame
{
    static readonly Guid FactoryClass = new("cacaf262-9370-4615-a13b-9f5539da4c0a");
    static readonly Guid FactoryInterface = new("ec5ec8a9-c395-4314-9c77-54d7a935ff70");
    static readonly Guid Bgra = new("6fddc324-4e03-4bfe-b185-3d77768dc90f");

    public static bool Decode(byte[] jpeg, out byte[] pixels, out int width, out int height)
    {
        pixels = Array.Empty<byte>();
        width = 0;
        height = 0;
        if (jpeg.Length < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8)
        {
            return false;
        }

        CoInitializeEx(IntPtr.Zero, 0);
        var factoryId = FactoryClass;
        var factoryInterface = FactoryInterface;
        if (CoCreateInstance(ref factoryId, IntPtr.Zero, 1, ref factoryInterface, out var factory) < 0 || factory == IntPtr.Zero)
        {
            return false;
        }

        var stream = SHCreateMemStream(jpeg, (uint)jpeg.Length);
        if (stream == IntPtr.Zero)
        {
            Release(factory);
            return false;
        }

        try
        {
            if (Fn<CreateDecoder>(factory, 4)(factory, stream, IntPtr.Zero, 0, out var decoder) < 0 || decoder == IntPtr.Zero)
            {
                return false;
            }

            try
            {
                if (Fn<GetFrame>(decoder, 13)(decoder, 0, out var frame) < 0 || frame == IntPtr.Zero)
                {
                    return false;
                }

                try
                {
                    if (Fn<CreateConverter>(factory, 10)(factory, out var converter) < 0 || converter == IntPtr.Zero)
                    {
                        return false;
                    }

                    try
                    {
                        var format = Bgra;
                        if (Fn<Initialize>(converter, 8)(converter, frame, ref format, 0, IntPtr.Zero, 0, 0) < 0)
                        {
                            return false;
                        }

                        if (Fn<GetSize>(converter, 3)(converter, out var pixelWidth, out var pixelHeight) < 0 || pixelWidth < 2 || pixelHeight < 2)
                        {
                            return false;
                        }

                        var stride = (int)pixelWidth * 4;
                        var buffer = new byte[stride * pixelHeight];
                        var pinned = GCHandle.Alloc(buffer, GCHandleType.Pinned);
                        try
                        {
                            if (Fn<CopyPixels>(converter, 7)(converter, IntPtr.Zero, (uint)stride, (uint)buffer.Length, pinned.AddrOfPinnedObject()) < 0)
                            {
                                return false;
                            }
                        }
                        finally
                        {
                            pinned.Free();
                        }

                        for (var index = 3; index < buffer.Length; index += 4)
                        {
                            buffer[index] = 255;
                        }

                        pixels = buffer;
                        width = (int)pixelWidth;
                        height = (int)pixelHeight;
                        return true;
                    }
                    finally
                    {
                        Release(converter);
                    }
                }
                finally
                {
                    Release(frame);
                }
            }
            finally
            {
                Release(decoder);
            }
        }
        finally
        {
            Release(stream);
            Release(factory);
        }
    }

    static void Release(IntPtr com)
    {
        if (com != IntPtr.Zero)
        {
            Fn<Rel>(com, 2)(com);
        }
    }

    static T Fn<T>(IntPtr com, int slot) where T : Delegate
        => Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(com), slot * IntPtr.Size));

    delegate uint Rel(IntPtr self);
    delegate int CreateDecoder(IntPtr self, IntPtr stream, IntPtr vendor, uint options, out IntPtr decoder);
    delegate int GetFrame(IntPtr self, uint index, out IntPtr frame);
    delegate int CreateConverter(IntPtr self, out IntPtr converter);
    delegate int Initialize(IntPtr self, IntPtr source, ref Guid format, uint dither, IntPtr palette, double alpha, uint translate);
    delegate int GetSize(IntPtr self, out uint width, out uint height);
    delegate int CopyPixels(IntPtr self, IntPtr rect, uint stride, uint size, IntPtr buffer);

    [DllImport("ole32.dll")]
    static extern int CoInitializeEx(IntPtr reserved, uint coinit);

    [DllImport("ole32.dll")]
    static extern int CoCreateInstance(ref Guid clsid, IntPtr outer, uint context, ref Guid iid, out IntPtr instance);

    [DllImport("shlwapi.dll")]
    static extern IntPtr SHCreateMemStream(byte[] buffer, uint size);
}
