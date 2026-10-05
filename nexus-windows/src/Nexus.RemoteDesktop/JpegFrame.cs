using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

static class JpegFrame
{
    static readonly Guid FactoryClass = new("cacaf262-9370-4615-a13b-9f5539da4c0a");
    static readonly Guid FactoryInterface = new("ec5ec8a9-c395-4314-9c77-54d7a935ff70");
    static readonly Guid Bgra = new("6fddc324-4e03-4bfe-b185-3d77768dc90f");

    static readonly Guid JpegContainer = new("19e4a5aa-5662-4fc5-a0c0-1758028e1057");

    public static byte[]? Encode(byte[] pixels, int width, int height, int stride, int outputWidth, int outputHeight)
    {
        if (width < 2 || height < 2 || outputWidth < 2 || outputHeight < 2 || stride < width * 4 || pixels.Length < stride * height)
        {
            return null;
        }

        CoInitializeEx(IntPtr.Zero, 0);
        var factoryId = FactoryClass;
        var factoryInterface = FactoryInterface;
        var created = CoCreateInstance(ref factoryId, IntPtr.Zero, 1, ref factoryInterface, out var factory);
        if (created < 0 || factory == IntPtr.Zero)
        {
            return null;
        }

        IntPtr stream = IntPtr.Zero;
        IntPtr encoder = IntPtr.Zero;
        IntPtr frame = IntPtr.Zero;
        IntPtr options = IntPtr.Zero;
        IntPtr bitmap = IntPtr.Zero;
        IntPtr scaler = IntPtr.Zero;
        var pinned = GCHandle.Alloc(pixels, GCHandleType.Pinned);
        try
        {
            var streamHr = CreateStreamOnHGlobal(IntPtr.Zero, true, out stream);
            if (streamHr < 0 || stream == IntPtr.Zero)
            {
                return null;
            }

            var container = JpegContainer;
            var encoderHr = Fn<CreateEncoder>(factory, 8)(factory, ref container, IntPtr.Zero, out encoder);
            if (encoderHr < 0 || encoder == IntPtr.Zero)
            {
                return null;
            }

            var initHr = Fn<InitEncoder>(encoder, 3)(encoder, stream, 2);
            if (initHr < 0)
            {
                return null;
            }

            var frameHr = Fn<NewFrame>(encoder, 10)(encoder, out frame, out options);
            if (frameHr < 0 || frame == IntPtr.Zero)
            {
                return null;
            }

            SetQuality(options, 0.55f);
            var frameInit = Fn<InitFrame>(frame, 3)(frame, options);
            if (frameInit < 0)
            {
                return null;
            }

            var sizeHr = Fn<SetSizeFn>(frame, 4)(frame, (uint)outputWidth, (uint)outputHeight);
            if (sizeHr < 0)
            {
                return null;
            }

            var frameFormat = Bgra;
            var formatHr = Fn<SetFormatFn>(frame, 6)(frame, ref frameFormat);
            if (formatHr < 0)
            {
                return null;
            }

            var sourceFormat = Bgra;
            var source = pinned.AddrOfPinnedObject();
            var memoryHr = Fn<CreateMemory>(factory, 20)(factory, (uint)width, (uint)height, ref sourceFormat, (uint)stride, (uint)pixels.Length, source, out bitmap);
            if (memoryHr < 0 || bitmap == IntPtr.Zero)
            {
                return null;
            }

            var picture = bitmap;
            if (outputWidth != width || outputHeight != height)
            {
                var scalerHr = Fn<CreateScaler>(factory, 11)(factory, out scaler);
                if (scalerHr < 0 || scaler == IntPtr.Zero)
                {
                    return null;
                }

                var scaleHr = Fn<InitScaler>(scaler, 8)(scaler, bitmap, (uint)outputWidth, (uint)outputHeight, 3);
                if (scaleHr < 0)
                {
                    return null;
                }

                picture = scaler;
            }

            var writeHr = Fn<WriteSourceFn>(frame, 11)(frame, picture, IntPtr.Zero);
            if (writeHr < 0)
            {
                return null;
            }

            var commitFrame = Fn<CommitFn>(frame, 12)(frame);
            var commitEncoder = commitFrame < 0 ? 0 : Fn<CommitFn>(encoder, 11)(encoder);
            if (commitFrame < 0 || commitEncoder < 0)
            {
                return null;
            }

            var seekHr = Fn<SeekFn>(stream, 5)(stream, 0, 0, IntPtr.Zero);
            if (seekHr < 0)
            {
                return null;
            }

            var stat = Marshal.AllocHGlobal(128);
            try
            {
                var statHr = Fn<StatFn>(stream, 12)(stream, stat, 1);
                if (statHr < 0)
                {
                    return null;
                }

                var size = Marshal.ReadInt64(stat, 16);
                if (size < 4 || size > int.MaxValue)
                {
                    return null;
                }

                var jpeg = new byte[size];
                var read = Marshal.AllocHGlobal(8);
                try
                {
                    var readHr = Fn<ReadFn>(stream, 3)(stream, jpeg, (uint)size, read);
                    if (readHr < 0 || Marshal.ReadInt32(read) < 4)
                    {
                        return null;
                    }
                }
                finally
                {
                    Marshal.FreeHGlobal(read);
                }

                if (jpeg[0] != 0xFF || jpeg[1] != 0xD8)
                {
                    return null;
                }

                return jpeg;
            }
            finally
            {
                Marshal.FreeHGlobal(stat);
            }
        }
        finally
        {
            pinned.Free();
            Release(scaler);
            Release(bitmap);
            Release(options);
            Release(frame);
            Release(encoder);
            Release(stream);
            Release(factory);
        }
    }

    static void SetQuality(IntPtr options, float quality)
    {
        if (options == IntPtr.Zero)
        {
            return;
        }

        var name = Marshal.StringToCoTaskMemUni("ImageQuality");
        var bag = new PropBag { Type = 1, Vt = 4, Name = name };
        var value = new Variant { Vt = 4, Float = quality };
        try
        {
            Fn<WriteBag>(options, 4)(options, 1, ref bag, ref value);
        }
        finally
        {
            Marshal.FreeCoTaskMem(name);
        }
    }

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
    delegate int CreateEncoder(IntPtr self, ref Guid format, IntPtr vendor, out IntPtr encoder);
    delegate int InitEncoder(IntPtr self, IntPtr stream, uint cache);
    delegate int NewFrame(IntPtr self, out IntPtr frame, out IntPtr options);
    delegate int InitFrame(IntPtr self, IntPtr options);
    delegate int SetSizeFn(IntPtr self, uint width, uint height);
    delegate int SetFormatFn(IntPtr self, ref Guid format);
    delegate int WriteSourceFn(IntPtr self, IntPtr source, IntPtr rect);
    delegate int CommitFn(IntPtr self);
    delegate int CreateMemory(IntPtr self, uint width, uint height, ref Guid format, uint stride, uint size, IntPtr buffer, out IntPtr bitmap);
    delegate int CreateScaler(IntPtr self, out IntPtr scaler);
    delegate int InitScaler(IntPtr self, IntPtr source, uint width, uint height, uint mode);
    delegate int SeekFn(IntPtr self, long move, uint origin, IntPtr position);
    delegate int StatFn(IntPtr self, IntPtr stat, uint flags);
    delegate int ReadFn(IntPtr self, byte[] buffer, uint size, IntPtr read);
    delegate int WriteBag(IntPtr self, uint count, ref PropBag bag, ref Variant value);

    [StructLayout(LayoutKind.Sequential)]
    struct PropBag
    {
        public uint Type;
        public ushort Vt;
        public ushort Clip;
        public uint Hint;
        public IntPtr Name;
        public Guid Clsid;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Variant
    {
        public ushort Vt;
        public ushort Reserved1;
        public ushort Reserved2;
        public ushort Reserved3;
        public float Float;
        public uint Tail;
    }

    [DllImport("ole32.dll")]
    static extern int CoInitializeEx(IntPtr reserved, uint coinit);

    [DllImport("ole32.dll")]
    static extern int CoCreateInstance(ref Guid clsid, IntPtr outer, uint context, ref Guid iid, out IntPtr instance);

    [DllImport("shlwapi.dll")]
    static extern IntPtr SHCreateMemStream(byte[] buffer, uint size);

    [DllImport("ole32.dll")]
    static extern int CreateStreamOnHGlobal(IntPtr global, bool deleteOnRelease, out IntPtr stream);
}
