using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

readonly struct CursorUpdate
{
    public bool PositionChanged { get; init; }
    public bool ShapeChanged { get; init; }
    public bool Visible { get; init; }
    public int X { get; init; }
    public int Y { get; init; }
    public short HotX { get; init; }
    public short HotY { get; init; }
    public ushort Width { get; init; }
    public ushort Height { get; init; }
    public byte[]? Pixels { get; init; }
    public uint ShapeId { get; init; }
}

sealed class DesktopCursor : IDisposable
{
    const string Shader = """
        cbuffer Cursor : register(b0)
        {
            float2 origin;
            float2 size;
            float2 desktop;
            uint kind;
            uint pad;
        };
        Texture2D desktopTex : register(t0);
        Texture2D cursorTex : register(t1);
        SamplerState pointSamp : register(s0);
        struct V
        {
            float4 pos : SV_POSITION;
            float2 uv : TEXCOORD0;
        };
        V vs(uint id : SV_VertexID)
        {
            float2 corner[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
            float2 c = corner[id];
            float2 pixel = origin + c * size;
            V o;
            o.pos = float4(pixel.x / desktop.x * 2 - 1, 1 - pixel.y / desktop.y * 2, 0, 1);
            o.uv = c;
            return o;
        }
        float4 ps(V i) : SV_TARGET
        {
            float4 src = desktopTex.Load(int3(int2(i.pos.xy), 0));
            float4 cur = cursorTex.Sample(pointSamp, i.uv);
            if (kind == 1)
            {
                bool andMask = cur.r > 0.5;
                bool xorMask = cur.g > 0.5;
                if (!andMask && !xorMask) return float4(0, 0, 0, 1);
                if (!andMask && xorMask) return float4(1, 1, 1, 1);
                if (andMask && !xorMask) return float4(src.rgb, 1);
                return float4(1 - src.rgb, 1);
            }
            if (kind == 4)
            {
                if (cur.a > 0.5)
                {
                    uint3 screen = (uint3)round(src.rgb * 255);
                    uint3 mask = (uint3)round(cur.rgb * 255);
                    return float4((screen ^ mask) / 255.0, 1);
                }
                return float4(cur.rgb, 1);
            }
            return float4(lerp(src.rgb, cur.rgb, cur.a), 1);
        }
        """;

    IntPtr vertexShader;
    IntPtr pixelShader;
    IntPtr constants;
    IntPtr sampler;
    IntPtr rasterizer;
    IntPtr depth;
    IntPtr desktopView;
    IntPtr desktopTexture;
    IntPtr cursorTexture;
    IntPtr cursorView;
    byte[]? pixels;
    int cursorWidth;
    int cursorHeight;
    int hotX;
    int hotY;
    uint kind;
    bool visible;
    int pointerX;
    int pointerY;
    int drawnX = int.MinValue;
    int drawnY = int.MinValue;
    long placedAt;
    long lastMouseUpdate;
    long nextShape;
    IntPtr lastCursor;
    bool failed;
    readonly object state = new();
    bool positionDirty;
    bool shapeDirty;
    uint shapeSerial;

    public bool Pending => visible && pixels is not null && (pointerX != drawnX || pointerY != drawnY);

    /// The pointer is kept relative to the shared monitor, as DXGI and `Poll` report it and `Draw` uses it.
    /// `x` and `y` are desktop coordinates; `monitor` is where the shared monitor sits on the desktop.
    public void Place(int desktopX, int desktopY, DesktopRect monitor)
    {
        var x = desktopX - (int)monitor.X;
        var y = desktopY - (int)monitor.Y;
        lock (state)
        {
            if (pointerX != x || pointerY != y || !visible)
            {
                positionDirty = true;
            }

            pointerX = x;
            pointerY = y;
            visible = true;
            placedAt = Stopwatch.GetTimestamp();
        }
    }

    public void Poll(int originX, int originY, int width, int height)
    {
        var info = new CursorInfo { Size = Marshal.SizeOf<CursorInfo>() };
        if (!GetCursorInfo(ref info))
        {
            return;
        }

        byte[]? shape = null;
        var hotSpotX = 0;
        var hotSpotY = 0;
        var shapeWidth = 0;
        var shapeHeight = 0;
        var sample = false;
        lock (state)
        {
            sample = info.Cursor != lastCursor || pixels is null || Stopwatch.GetTimestamp() >= nextShape;
        }

        if (sample && info.Cursor != IntPtr.Zero)
        {
            shape = Raster(info.Cursor, out hotSpotX, out hotSpotY, out shapeWidth, out shapeHeight);
        }

        lock (state)
        {
            if (shape is not null)
            {
                lastCursor = info.Cursor;
                nextShape = Stopwatch.GetTimestamp() + Stopwatch.Frequency / 4;
                var same = pixels is not null && pixels.AsSpan().SequenceEqual(shape);
                if (!same || hotX != hotSpotX || hotY != hotSpotY || cursorWidth != shapeWidth || cursorHeight != shapeHeight)
                {
                    shapeDirty = true;
                    positionDirty = true;
                    shapeSerial++;
                }

                hotX = hotSpotX;
                hotY = hotSpotY;
                kind = 2;
                if (!same)
                {
                    pixels = shape;
                }

                if (cursorWidth != shapeWidth || cursorHeight != shapeHeight)
                {
                    Com.Release(ref cursorView);
                    Com.Release(ref cursorTexture);
                }

                cursorWidth = shapeWidth;
                cursorHeight = shapeHeight;
            }

            if (placedAt != 0 && Stopwatch.GetTimestamp() - placedAt < Stopwatch.Frequency / 5)
            {
                return;
            }

            var x = info.X - originX;
            var y = info.Y - originY;
            var shown = (info.Flags & 1) != 0 && x >= 0 && y >= 0 && x < width && y < height;
            if (visible != shown || pointerX != x || pointerY != y)
            {
                positionDirty = true;
            }

            visible = shown;
            pointerX = x;
            pointerY = y;
        }
    }

    static byte[]? Raster(IntPtr cursor, out int hotSpotX, out int hotSpotY, out int width, out int height)
    {
        hotSpotX = 0;
        hotSpotY = 0;
        width = 0;
        height = 0;
        if (!GetIconInfo(cursor, out var icon))
        {
            return null;
        }

        try
        {
            hotSpotX = icon.HotX;
            hotSpotY = icon.HotY;
            var bitmap = icon.Color != IntPtr.Zero ? icon.Color : icon.Mask;
            if (bitmap == IntPtr.Zero || GetObject(bitmap, Marshal.SizeOf<Bitmap>(), out var info) == 0 || info.Width < 1 || info.Height < 1)
            {
                return null;
            }

            width = info.Width;
            height = icon.Color != IntPtr.Zero ? info.Height : Math.Max(1, info.Height / 2);
            if (width > 256 || height > 256)
            {
                return null;
            }

            var header = new BitmapInfo
            {
                Size = Marshal.SizeOf<BitmapInfo>(),
                Width = width,
                Height = -height,
                Planes = 1,
                BitCount = 32,
            };
            var dc = CreateCompatibleDC(IntPtr.Zero);
            if (dc == IntPtr.Zero)
            {
                return null;
            }

            var bits = IntPtr.Zero;
            var dib = CreateDIBSection(dc, ref header, 0, out bits, IntPtr.Zero, 0);
            if (dib == IntPtr.Zero || bits == IntPtr.Zero)
            {
                DeleteDC(dc);
                if (dib != IntPtr.Zero)
                {
                    DeleteObject(dib);
                }

                return null;
            }

            var previous = SelectObject(dc, dib);
            try
            {
                if (!DrawIconEx(dc, 0, 0, cursor, width, height, 0, IntPtr.Zero, 3))
                {
                    return null;
                }

                var pixels = new byte[width * height * 4];
                Marshal.Copy(bits, pixels, 0, pixels.Length);
                var straight = false;
                var visiblePixel = false;
                for (var index = 0; index < pixels.Length; index += 4)
                {
                    var alpha = pixels[index + 3];
                    if (alpha == 0)
                    {
                        continue;
                    }

                    visiblePixel = true;
                    if (pixels[index] > alpha || pixels[index + 1] > alpha || pixels[index + 2] > alpha)
                    {
                        straight = true;
                        break;
                    }
                }

                if (!visiblePixel)
                {
                    return null;
                }

                if (!straight)
                {
                    for (var index = 0; index < pixels.Length; index += 4)
                    {
                        var alpha = pixels[index + 3];
                        if (alpha == 0 || alpha == 255)
                        {
                            continue;
                        }

                        pixels[index] = (byte)Math.Min(255, pixels[index] * 255 / alpha);
                        pixels[index + 1] = (byte)Math.Min(255, pixels[index + 1] * 255 / alpha);
                        pixels[index + 2] = (byte)Math.Min(255, pixels[index + 2] * 255 / alpha);
                    }
                }

                return pixels;
            }
            finally
            {
                SelectObject(dc, previous);
                DeleteObject(dib);
                DeleteDC(dc);
            }
        }
        finally
        {
            if (icon.Mask != IntPtr.Zero)
            {
                DeleteObject(icon.Mask);
            }

            if (icon.Color != IntPtr.Zero)
            {
                DeleteObject(icon.Color);
            }
        }
    }

    public CursorUpdate? Take(int frameWidth, int frameHeight, DesktopRect monitor)
    {
        lock (state)
        {
            if (!positionDirty && !shapeDirty)
            {
                return null;
            }

            var includeShape = shapeDirty && pixels is { Length: > 0 } && cursorWidth > 0 && cursorHeight > 0;
            var update = new CursorUpdate
            {
                PositionChanged = true,
                ShapeChanged = includeShape,
                Visible = visible,
                X = Scale(pointerX, monitor.Width, frameWidth),
                Y = Scale(pointerY, monitor.Height, frameHeight),
                HotX = (short)Math.Clamp(hotX, (int)short.MinValue, (int)short.MaxValue),
                HotY = (short)Math.Clamp(hotY, (int)short.MinValue, (int)short.MaxValue),
                Width = (ushort)Math.Clamp(cursorWidth, 0, ushort.MaxValue),
                Height = (ushort)Math.Clamp(cursorHeight, 0, ushort.MaxValue),
                Pixels = includeShape ? DisplayPixels() : null,
                ShapeId = shapeSerial,
            };
            positionDirty = false;
            shapeDirty = false;
            return update;
        }
    }

    public void Read(IntPtr duplication, IntPtr info)
    {
        lock (state)
        {
        var updated = Marshal.ReadInt64(info, 8);
        if (updated != 0 && updated != lastMouseUpdate)
        {
            lastMouseUpdate = updated;
            var shown = Marshal.ReadInt32(info, 36) != 0;
            var nextX = Marshal.ReadInt32(info, 28);
            var nextY = Marshal.ReadInt32(info, 32);
            if (placedAt == 0 || updated >= placedAt)
            {
                if (visible != shown || pointerX != nextX || pointerY != nextY)
                {
                    positionDirty = true;
                }

                visible = shown;
                pointerX = nextX;
                pointerY = nextY;
            }
        }

        var bytes = Marshal.ReadInt32(info, 44);
        if (bytes <= 0 || bytes > 1 << 20)
        {
            return;
        }

        var buffer = Marshal.AllocHGlobal(bytes);
        var shape = Marshal.AllocHGlobal(24);
        try
        {
            if (Fn<ShapeFn>(duplication, 11)(duplication, (uint)bytes, buffer, out _, shape) < 0)
            {
                return;
            }

            var type = (uint)Marshal.ReadInt32(shape, 0);
            var width = Marshal.ReadInt32(shape, 4);
            var height = Marshal.ReadInt32(shape, 8);
            var pitch = Marshal.ReadInt32(shape, 12);
            var nextHotX = Marshal.ReadInt32(shape, 16);
            var nextHotY = Marshal.ReadInt32(shape, 20);
            var packed = Pack(buffer, bytes, type, width, height, pitch);
            if (packed is null)
            {
                return;
            }

            var nextHeight = type == 1 ? height / 2 : height;
            var same = pixels is not null && pixels.AsSpan().SequenceEqual(packed);
            if (!same || hotX != nextHotX || hotY != nextHotY || cursorWidth != width || cursorHeight != nextHeight)
            {
                shapeDirty = true;
                positionDirty = true;
                shapeSerial++;
            }

            hotX = nextHotX;
            hotY = nextHotY;
            if (!same)
            {
                pixels = packed;
            }

            kind = type == 1 ? 1u : type == 4 ? 4u : 2u;
            if (cursorWidth != width || cursorHeight != nextHeight)
            {
                Com.Release(ref cursorView);
                Com.Release(ref cursorTexture);
            }

            cursorWidth = width;
            cursorHeight = nextHeight;
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
            Marshal.FreeHGlobal(shape);
        }
        }
    }

    byte[]? DisplayPixels()
    {
        if (pixels is null)
        {
            return null;
        }

        if (kind == 1)
        {
            var output = new byte[pixels.Length];
            for (var index = 0; index < pixels.Length; index += 4)
            {
                var xor = pixels[index + 1] != 0;
                var mask = pixels[index + 2] != 0;
                if (!mask && !xor)
                {
                    output[index + 3] = 255;
                }
                else if (!mask && xor)
                {
                    output[index] = 255;
                    output[index + 1] = 255;
                    output[index + 2] = 255;
                    output[index + 3] = 255;
                }
                else if (mask && xor)
                {
                    output[index] = 255;
                    output[index + 1] = 255;
                    output[index + 2] = 255;
                    output[index + 3] = 255;
                }
            }

            return output;
        }

        if (kind != 4)
        {
            return pixels;
        }

        var masked = (byte[])pixels.Clone();
        for (var index = 0; index < masked.Length; index += 4)
        {
            if (masked[index + 3] == 0)
            {
                masked[index + 3] = 255;
                continue;
            }

            masked[index] ^= 255;
            masked[index + 1] ^= 255;
            masked[index + 2] ^= 255;
            masked[index + 3] = 255;
        }

        return masked;
    }

    /// `pointer` is already relative to the monitor, so only the size is scaled.
    static int Scale(int pointer, double span, int frame)
    {
        if (span < 1 || frame < 1)
        {
            return 0;
        }

        return (int)Math.Round(pointer * frame / span);
    }

    public void Draw(IntPtr device, IntPtr context, IntPtr desktop, IntPtr target, int width, int height)
    {
        if (failed || !visible || pixels is null || cursorWidth < 1 || cursorHeight < 1 || desktop == IntPtr.Zero || target == IntPtr.Zero)
        {
            return;
        }

        try
        {
            EnsurePipeline(device);
            EnsureDesktop(device, desktop);
            EnsureCursor(device, context);
            var view = CreateView(device, target);
            try
            {
                var left = pointerX - hotX;
                var top = pointerY - hotY;
                var data = new CursorParams
                {
                    OriginX = left,
                    OriginY = top,
                    SizeX = cursorWidth,
                    SizeY = cursorHeight,
                    DesktopX = width,
                    DesktopY = height,
                    Kind = kind,
                };
                var constantsData = Marshal.AllocHGlobal(32);
                try
                {
                    Marshal.StructureToPtr(data, constantsData, false);
                    Fn<UpdateFn>(context, 48)(context, constants, 0, IntPtr.Zero, constantsData, 32, 0);
                }
                finally
                {
                    Marshal.FreeHGlobal(constantsData);
                }

                var viewport = Marshal.AllocHGlobal(24);
                Marshal.WriteInt32(viewport, 0, 0);
                Marshal.WriteInt32(viewport, 4, 0);
                Marshal.StructureToPtr((float)width, viewport + 8, false);
                Marshal.StructureToPtr((float)height, viewport + 12, false);
                Marshal.StructureToPtr(0f, viewport + 16, false);
                Marshal.StructureToPtr(1f, viewport + 20, false);
                var views = Marshal.AllocHGlobal(IntPtr.Size * 2);
                Marshal.WriteIntPtr(views, 0, desktopView);
                Marshal.WriteIntPtr(views, IntPtr.Size, cursorView);
                var targets = Marshal.AllocHGlobal(IntPtr.Size);
                Marshal.WriteIntPtr(targets, 0, view);
                var buffers = Marshal.AllocHGlobal(IntPtr.Size);
                Marshal.WriteIntPtr(buffers, 0, constants);
                var samplers = Marshal.AllocHGlobal(IntPtr.Size);
                Marshal.WriteIntPtr(samplers, 0, sampler);
                try
                {
                    Fn<SetOne>(context, 43)(context, rasterizer);
                    Fn<DepthFn>(context, 36)(context, depth, 0);
                    Fn<Viewports>(context, 44)(context, 1, viewport);
                    Fn<Targets>(context, 33)(context, 1, targets, IntPtr.Zero);
                    Fn<BlendFn>(context, 35)(context, IntPtr.Zero, IntPtr.Zero, uint.MaxValue);
                    Fn<SetOne>(context, 17)(context, IntPtr.Zero);
                    Fn<Topo>(context, 24)(context, 5);
                    Fn<ShaderFn>(context, 11)(context, vertexShader, IntPtr.Zero, 0);
                    Fn<ShaderFn>(context, 9)(context, pixelShader, IntPtr.Zero, 0);
                    Fn<Slots>(context, 7)(context, 0, 1, buffers);
                    Fn<Slots>(context, 16)(context, 0, 1, buffers);
                    Fn<Slots>(context, 8)(context, 0, 2, views);
                    Fn<Slots>(context, 10)(context, 0, 1, samplers);
                    Fn<DrawFn>(context, 13)(context, 4, 0);
                }
                finally
                {
                    Marshal.WriteIntPtr(views, 0, IntPtr.Zero);
                    Marshal.WriteIntPtr(views, IntPtr.Size, IntPtr.Zero);
                    Marshal.WriteIntPtr(targets, 0, IntPtr.Zero);
                    Fn<Slots>(context, 8)(context, 0, 2, views);
                    Fn<Targets>(context, 33)(context, 0, IntPtr.Zero, IntPtr.Zero);
                    Marshal.FreeHGlobal(viewport);
                    Marshal.FreeHGlobal(views);
                    Marshal.FreeHGlobal(targets);
                    Marshal.FreeHGlobal(buffers);
                    Marshal.FreeHGlobal(samplers);
                }
            }
            finally
            {
                Com.Release(view);
            }
        }
        catch (DesktopException)
        {
            failed = true;
        }
    }

    public void Dispose()
    {
        Com.Release(ref cursorView);
        Com.Release(ref cursorTexture);
        Com.Release(ref desktopView);
        Com.Release(ref depth);
        Com.Release(ref rasterizer);
        Com.Release(ref sampler);
        Com.Release(ref constants);
        Com.Release(ref pixelShader);
        Com.Release(ref vertexShader);
        desktopTexture = IntPtr.Zero;
        pixels = null;
    }

    void EnsurePipeline(IntPtr device)
    {
        if (vertexShader != IntPtr.Zero)
        {
            return;
        }

        vertexShader = Compile(device, "vs", "vs_4_0", 12);
        pixelShader = Compile(device, "ps", "ps_4_0", 15);
        constants = CreateBuffer(device);
        sampler = CreateSampler(device);
        rasterizer = CreateRasterizer(device);
        depth = CreateDepth(device);
    }

    void EnsureDesktop(IntPtr device, IntPtr desktop)
    {
        if (desktopView != IntPtr.Zero && desktopTexture == desktop)
        {
            return;
        }

        Com.Release(ref desktopView);
        desktopTexture = desktop;
        desktopView = CreateResourceView(device, desktop);
    }

    void EnsureCursor(IntPtr device, IntPtr context)
    {
        if (cursorTexture == IntPtr.Zero)
        {
            cursorTexture = Com.CreateColorTexture(device, cursorWidth, cursorHeight, 87);
            if (cursorTexture == IntPtr.Zero)
            {
                throw new DesktopException("The pointer could not be shown.");
            }

            cursorView = CreateResourceView(device, cursorTexture);
        }

        var data = Marshal.AllocHGlobal(pixels!.Length);
        try
        {
            Marshal.Copy(pixels, 0, data, pixels.Length);
            Fn<UpdateFn>(context, 48)(context, cursorTexture, 0, IntPtr.Zero, data, (uint)(cursorWidth * 4), 0);
        }
        finally
        {
            Marshal.FreeHGlobal(data);
        }
    }

    static IntPtr Compile(IntPtr device, string entry, string target, int slot) => Compile(device, Shader, entry, target, slot);

    static IntPtr Compile(IntPtr device, string shader, string entry, string target, int slot)
    {
        var source = System.Text.Encoding.ASCII.GetBytes(shader);
        if (D3DCompile(source, (IntPtr)source.Length, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, entry, target, 0, 0, out var code, out var errors) < 0)
        {
            var message = errors == IntPtr.Zero ? "The pointer could not be shown." : ReadBlob(errors);
            Com.Release(errors);
            throw new DesktopException(message);
        }

        try
        {
            var bytes = ReadBytes(code);
            var pinned = GCHandle.Alloc(bytes, GCHandleType.Pinned);
            try
            {
                if (Fn<CreateShader>(device, slot)(device, pinned.AddrOfPinnedObject(), (IntPtr)bytes.Length, IntPtr.Zero, out var compiled) < 0)
                {
                    throw new DesktopException("The pointer could not be shown.");
                }

                return compiled;
            }
            finally
            {
                pinned.Free();
            }
        }
        finally
        {
            Com.Release(code);
        }
    }

    static IntPtr CreateBuffer(IntPtr device)
    {
        return CreateBuffer(device, 32);
    }

    static IntPtr CreateBuffer(IntPtr device, int bytes)
    {
        var desc = Marshal.AllocHGlobal(24);
        for (var index = 0; index < 24; index++)
        {
            Marshal.WriteByte(desc, index, 0);
        }

        Marshal.WriteInt32(desc, 0, bytes);
        Marshal.WriteInt32(desc, 8, 4);
        try
        {
            if (Fn<CreateBuf>(device, 3)(device, desc, IntPtr.Zero, out var buffer) < 0)
            {
                throw new DesktopException("The pointer could not be shown.");
            }

            return buffer;
        }
        finally
        {
            Marshal.FreeHGlobal(desc);
        }
    }

    static IntPtr CreateSampler(IntPtr device)
    {
        var desc = Marshal.AllocHGlobal(52);
        for (var index = 0; index < 52; index++)
        {
            Marshal.WriteByte(desc, index, 0);
        }

        Marshal.WriteInt32(desc, 4, 3);
        Marshal.WriteInt32(desc, 8, 3);
        Marshal.WriteInt32(desc, 12, 3);
        Marshal.WriteInt32(desc, 24, 1);
        Marshal.StructureToPtr(float.MaxValue, desc + 48, false);
        try
        {
            if (Fn<CreateOne>(device, 23)(device, desc, out var state) < 0)
            {
                throw new DesktopException("The pointer could not be shown.");
            }

            return state;
        }
        finally
        {
            Marshal.FreeHGlobal(desc);
        }
    }

    static IntPtr CreateRasterizer(IntPtr device)
    {
        var desc = Marshal.AllocHGlobal(40);
        for (var index = 0; index < 40; index++)
        {
            Marshal.WriteByte(desc, index, 0);
        }

        Marshal.WriteInt32(desc, 0, 3);
        Marshal.WriteInt32(desc, 4, 1);
        Marshal.WriteInt32(desc, 24, 1);
        try
        {
            if (Fn<CreateOne>(device, 22)(device, desc, out var state) < 0)
            {
                throw new DesktopException("The pointer could not be shown.");
            }

            return state;
        }
        finally
        {
            Marshal.FreeHGlobal(desc);
        }
    }

    static IntPtr CreateDepth(IntPtr device)
    {
        var desc = Marshal.AllocHGlobal(52);
        for (var index = 0; index < 52; index++)
        {
            Marshal.WriteByte(desc, index, 0);
        }

        try
        {
            if (Fn<CreateOne>(device, 21)(device, desc, out var state) < 0)
            {
                throw new DesktopException("The pointer could not be shown.");
            }

            return state;
        }
        finally
        {
            Marshal.FreeHGlobal(desc);
        }
    }

    static IntPtr CreateResourceView(IntPtr device, IntPtr texture)
    {
        if (Fn<CreateResource>(device, 7)(device, texture, IntPtr.Zero, out var view) < 0)
        {
            throw new DesktopException("The pointer could not be shown.");
        }

        return view;
    }

    static IntPtr CreateView(IntPtr device, IntPtr texture)
    {
        if (Fn<CreateResource>(device, 9)(device, texture, IntPtr.Zero, out var view) < 0)
        {
            throw new DesktopException("The pointer could not be shown.");
        }

        return view;
    }

    static byte[]? Pack(IntPtr buffer, int bytes, uint type, int width, int height, int pitch)
    {
        if (width <= 0 || height <= 0 || width > 512 || height > 512 || pitch <= 0)
        {
            return null;
        }

        if (type == 1)
        {
            var rows = height / 2;
            if (rows <= 0 || pitch * height > bytes)
            {
                return null;
            }

            var pixels = new byte[width * rows * 4];
            for (var y = 0; y < rows; y++)
            {
                for (var x = 0; x < width; x++)
                {
                    var and = (Marshal.ReadByte(buffer, y * pitch + x / 8) >> (7 - (x % 8))) & 1;
                    var xor = (Marshal.ReadByte(buffer, (y + rows) * pitch + x / 8) >> (7 - (x % 8))) & 1;
                    var index = (y * width + x) * 4;
                    pixels[index + 1] = (byte)(xor == 0 ? 0 : 255);
                    pixels[index + 2] = (byte)(and == 0 ? 0 : 255);
                    pixels[index + 3] = 255;
                }
            }

            return pixels;
        }

        if (pitch * height > bytes)
        {
            return null;
        }

        var color = new byte[width * height * 4];
        for (var y = 0; y < height; y++)
        {
            Marshal.Copy(buffer + y * pitch, color, y * width * 4, width * 4);
        }

        return color;
    }

    static string ReadBlob(IntPtr blob)
    {
        var text = Marshal.PtrToStringAnsi(Fn<GetPtr>(blob, 3)(blob));
        return string.IsNullOrWhiteSpace(text) ? "The pointer could not be shown." : text;
    }

    static byte[] ReadBytes(IntPtr blob)
    {
        var size = (int)Fn<GetPtr>(blob, 4)(blob);
        var bytes = new byte[size];
        Marshal.Copy(Fn<GetPtr>(blob, 3)(blob), bytes, 0, size);
        return bytes;
    }

    static T Fn<T>(IntPtr com, int slot) where T : Delegate
        => Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(com), slot * IntPtr.Size));

    [StructLayout(LayoutKind.Sequential)]
    struct CursorParams
    {
        public float OriginX;
        public float OriginY;
        public float SizeX;
        public float SizeY;
        public float DesktopX;
        public float DesktopY;
        public uint Kind;
        public uint Pad;
    }

    delegate int ShapeFn(IntPtr self, uint size, IntPtr buffer, out uint required, IntPtr info);
    delegate int CreateShader(IntPtr self, IntPtr bytecode, IntPtr length, IntPtr linkage, out IntPtr shader);
    delegate int CreateBuf(IntPtr self, IntPtr desc, IntPtr initial, out IntPtr buffer);
    delegate int CreateOne(IntPtr self, IntPtr desc, out IntPtr state);
    delegate int CreateResource(IntPtr self, IntPtr resource, IntPtr desc, out IntPtr view);
    delegate int GetOne(IntPtr self, out IntPtr result);
    delegate void UpdateFn(IntPtr self, IntPtr resource, uint subresource, IntPtr box, IntPtr data, uint rowPitch, uint depthPitch);
    delegate void SetOne(IntPtr self, IntPtr state);
    delegate void DepthFn(IntPtr self, IntPtr state, uint stencil);
    delegate void Viewports(IntPtr self, uint count, IntPtr viewports);
    delegate void Targets(IntPtr self, uint count, IntPtr views, IntPtr depth);
    delegate void BlendFn(IntPtr self, IntPtr state, IntPtr factor, uint mask);
    delegate void Topo(IntPtr self, uint topology);
    delegate void ShaderFn(IntPtr self, IntPtr shader, IntPtr classes, uint count);
    delegate void Slots(IntPtr self, uint start, uint count, IntPtr items);
    delegate void DrawFn(IntPtr self, uint count, uint start);
    delegate IntPtr GetPtr(IntPtr self);

    [DllImport("user32.dll")]
    static extern bool GetCursorInfo(ref CursorInfo info);

    [DllImport("user32.dll")]
    static extern bool GetIconInfo(IntPtr icon, out IconInfo info);

    [DllImport("user32.dll")]
    static extern bool DrawIconEx(IntPtr dc, int x, int y, IntPtr icon, int width, int height, uint step, IntPtr brush, uint flags);

    [DllImport("gdi32.dll")]
    static extern IntPtr CreateCompatibleDC(IntPtr dc);

    [DllImport("gdi32.dll")]
    static extern bool DeleteDC(IntPtr dc);

    [DllImport("gdi32.dll")]
    static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);

    [DllImport("gdi32.dll")]
    static extern bool DeleteObject(IntPtr obj);

    [DllImport("gdi32.dll")]
    static extern int GetObject(IntPtr obj, int size, out Bitmap bitmap);

    [DllImport("gdi32.dll")]
    static extern IntPtr CreateDIBSection(IntPtr dc, ref BitmapInfo info, uint usage, out IntPtr bits, IntPtr section, uint offset);

    [StructLayout(LayoutKind.Sequential)]
    struct CursorInfo
    {
        public int Size;
        public int Flags;
        public IntPtr Cursor;
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct IconInfo
    {
        public int Icon;
        public int HotX;
        public int HotY;
        public IntPtr Mask;
        public IntPtr Color;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Bitmap
    {
        public int Type;
        public int Width;
        public int Height;
        public int WidthBytes;
        public short Planes;
        public short BitCount;
        public IntPtr Bits;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct BitmapInfo
    {
        public int Size;
        public int Width;
        public int Height;
        public short Planes;
        public short BitCount;
        public int Compression;
        public int ImageSize;
        public int XPels;
        public int YPels;
        public int Colors;
        public int Important;
    }

    [DllImport("d3dcompiler_47.dll", CharSet = CharSet.Ansi)]
    static extern int D3DCompile(byte[] source, IntPtr sourceSize, IntPtr name, IntPtr defines, IntPtr include, string entry, string profile, uint flags1, uint flags2, out IntPtr code, out IntPtr errors);
}
