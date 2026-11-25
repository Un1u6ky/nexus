using System.Runtime.InteropServices;

namespace Nexus.RemoteAudio;

public static class SystemMicrophone
{
    const int Render = 0;
    const int Capture = 1;
    const int Active = 1;
    const int Communications = 2;

    static readonly Guid EnumeratorId = new("A95664D2-9614-4F35-A746-DE8DB63617E6");
    static readonly Guid EnumeratorClass = new("BCDE0395-E52F-467C-8E3D-C4579291692E");
    static readonly Guid AudioClientId = new("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2");
    static readonly Guid RenderClientId = new("F294ACFC-3146-4483-A7BF-ADDCA7C260E2");
    static readonly Guid FriendlyName = new("a45c254e-df1c-4efd-8020-67d146a850e0");
    static readonly object gate = new();

    static IntPtr enumerator;
    static IntPtr device;
    static IntPtr client;
    static IntPtr render;
    static string? previousCommunications;
    static bool opened;
    static byte[] stereo = [];

    public static string CaptureName { get; private set; } = "";

    public static bool IsOpen
    {
        get
        {
            lock (gate)
            {
                return opened;
            }
        }
    }

    public static bool Open()
    {
        lock (gate)
        {
            if (opened)
            {
                return true;
            }

            CoInitializeEx(IntPtr.Zero, 0);
            if (!EnsureEnumerator() || !TryRenderDevice(out device, out var renderName))
            {
                return false;
            }

            var audio = AudioClientId;
            if (Activate(device, ref audio, out client) < 0 || client == IntPtr.Zero)
            {
                CloseLocked();
                return false;
            }

            var format = new WaveFormat
            {
                Format = 1,
                Channels = 2,
                SamplesPerSecond = 48000,
                BitsPerSample = 16,
                BlockAlign = 4,
                AvgBytesPerSecond = 48000 * 4,
            };
            var formatPointer = Marshal.AllocHGlobal(Marshal.SizeOf<WaveFormat>());
            Marshal.StructureToPtr(format, formatPointer, false);
            try
            {
                if (Initialize(client, 0, 0x80000000, 1_000_000, 0, formatPointer) < 0)
                {
                    CloseLocked();
                    return false;
                }
            }
            finally
            {
                Marshal.FreeHGlobal(formatPointer);
            }

            var renderId = RenderClientId;
            if (GetService(client, ref renderId, out render) < 0 || render == IntPtr.Zero || Start(client) < 0)
            {
                CloseLocked();
                return false;
            }

            CaptureName = CaptureLabel(renderName);
            previousCommunications = DefaultCaptureId(Communications);
            if (CaptureId(CaptureName) is string capture && capture.Length > 0)
            {
                SetDefaultEndpoint(capture, Communications);
            }

            opened = true;
            return true;
        }
    }

    public static void Write(byte[] pcm)
    {
        var frames = pcm.Length / 2;
        if (frames == 0)
        {
            return;
        }

        lock (gate)
        {
            if (!opened || client == IntPtr.Zero || render == IntPtr.Zero)
            {
                return;
            }

            var buffer = BufferFrames(client);
            var padding = Padding(client);
            var available = (int)buffer - (int)padding;
            if (available <= 0)
            {
                return;
            }

            var take = Math.Min(frames, available);
            if (GetBuffer(render, (uint)take, out var data) < 0 || data == IntPtr.Zero)
            {
                return;
            }

            var bytes = take * 4;
            if (stereo.Length < bytes)
            {
                stereo = new byte[bytes];
            }

            var source = 0;
            var dest = 0;
            for (var index = 0; index < take; index++)
            {
                var low = pcm[source++];
                var high = pcm[source++];
                stereo[dest++] = low;
                stereo[dest++] = high;
                stereo[dest++] = low;
                stereo[dest++] = high;
            }

            Marshal.Copy(stereo, 0, data, bytes);
            ReleaseBuffer(render, (uint)take);
        }
    }

    public static void Close()
    {
        lock (gate)
        {
            CloseLocked();
        }
    }

    static void CloseLocked()
    {
        if (previousCommunications is not null)
        {
            SetDefaultEndpoint(previousCommunications, Communications);
            previousCommunications = null;
        }

        if (client != IntPtr.Zero)
        {
            Stop(client);
        }

        Release(ref render);
        Release(ref client);
        Release(ref device);
        opened = false;
        CaptureName = "";
    }

    /// Whether a virtual microphone (Virtual Audio Cable, VB-CABLE, or VoiceMeeter) is installed, for the
    /// Install button under the phone microphone and in Settings.
    public static bool CableInstalled()
    {
        lock (gate)
        {
            if (opened)
            {
                return true;
            }

            CoInitializeEx(IntPtr.Zero, 0);
            if (!EnsureEnumerator() || !TryRenderDevice(out var found, out _))
            {
                return false;
            }

            Release(found);
            return true;
        }
    }

    /// Where a virtual microphone is downloaded from: VB-CABLE by VB-Audio, free to use. Nexus has no microphone
    /// driver of its own on Windows and ships none of VB-Audio's.
    public const string CablePage = "https://vb-audio.com/Cable/";

    static bool TryRenderDevice(out IntPtr found, out string name)
    {
        found = IntPtr.Zero;
        name = "";
        if (EnumEndpoints(Render, out var collection) < 0 || collection == IntPtr.Zero)
        {
            return false;
        }

        try
        {
            var count = Count(collection);
            for (uint index = 0; index < count; index++)
            {
                if (Item(collection, index, out var candidate) < 0 || candidate == IntPtr.Zero)
                {
                    continue;
                }

                var label = Friendly(candidate);
                if (IsVirtualRender(label))
                {
                    found = candidate;
                    name = label;
                    return true;
                }

                Release(candidate);
            }
        }
        finally
        {
            Release(collection);
        }

        return false;
    }

    static bool IsVirtualRender(string name)
    {
        return name.Contains("Virtual Audio Cable", StringComparison.OrdinalIgnoreCase)
            || name.Contains("CABLE Input", StringComparison.OrdinalIgnoreCase)
            || name.Contains("VoiceMeeter Input", StringComparison.OrdinalIgnoreCase);
    }

    static string CaptureLabel(string renderName)
    {
        if (renderName.Contains("CABLE Input", StringComparison.OrdinalIgnoreCase))
        {
            return "CABLE Output";
        }

        if (EnumEndpoints(Capture, out var collection) < 0 || collection == IntPtr.Zero)
        {
            return renderName;
        }

        try
        {
            var count = Count(collection);
            for (uint index = 0; index < count; index++)
            {
                if (Item(collection, index, out var candidate) < 0 || candidate == IntPtr.Zero)
                {
                    continue;
                }

                var label = Friendly(candidate);
                Release(candidate);
                if (label.Equals(renderName, StringComparison.OrdinalIgnoreCase)
                    || (renderName.Contains("Virtual Audio Cable", StringComparison.OrdinalIgnoreCase) && label.Contains("Virtual Audio Cable", StringComparison.OrdinalIgnoreCase)))
                {
                    return label;
                }
            }
        }
        finally
        {
            Release(collection);
        }

        return renderName;
    }

    static string? CaptureId(string friendly)
    {
        if (EnumEndpoints(Capture, out var collection) < 0 || collection == IntPtr.Zero)
        {
            return null;
        }

        try
        {
            var count = Count(collection);
            for (uint index = 0; index < count; index++)
            {
                if (Item(collection, index, out var candidate) < 0 || candidate == IntPtr.Zero)
                {
                    continue;
                }

                var label = Friendly(candidate);
                if (label.Equals(friendly, StringComparison.OrdinalIgnoreCase))
                {
                    var id = Id(candidate);
                    Release(candidate);
                    return id;
                }

                Release(candidate);
            }
        }
        finally
        {
            Release(collection);
        }

        return null;
    }

    static string? DefaultCaptureId(int role)
    {
        if (!EnsureEnumerator() || DefaultEndpoint(Capture, role, out var endpoint) < 0 || endpoint == IntPtr.Zero)
        {
            return null;
        }

        try
        {
            return Id(endpoint);
        }
        finally
        {
            Release(endpoint);
        }
    }

    static bool EnsureEnumerator()
    {
        if (enumerator != IntPtr.Zero)
        {
            return true;
        }

        var classId = EnumeratorClass;
        var interfaceId = EnumeratorId;
        return CoCreateInstance(ref classId, IntPtr.Zero, 1, ref interfaceId, out enumerator) >= 0 && enumerator != IntPtr.Zero;
    }

    static string Friendly(IntPtr endpoint)
    {
        if (OpenStore(endpoint, out var store) < 0 || store == IntPtr.Zero)
        {
            return "";
        }

        try
        {
            var key = new PropertyKey { FormatId = FriendlyName, PropertyId = 14 };
            if (GetValue(store, ref key, out var variant) < 0)
            {
                return "";
            }

            try
            {
                var kind = Marshal.ReadInt16(variant);
                var text = Marshal.ReadIntPtr(variant, 8);
                return kind == 31 && text != IntPtr.Zero ? Marshal.PtrToStringUni(text) ?? "" : "";
            }
            finally
            {
                PropVariantClear(variant);
                Marshal.FreeHGlobal(variant);
            }
        }
        finally
        {
            Release(store);
        }
    }

    static string? Id(IntPtr endpoint)
    {
        var slot = Read(endpoint, 5);
        var fn = Marshal.GetDelegateForFunctionPointer<GetIdFn>(slot);
        if (fn(endpoint, out var id) < 0 || id == IntPtr.Zero)
        {
            return null;
        }

        var text = Marshal.PtrToStringUni(id);
        Marshal.FreeCoTaskMem(id);
        return text;
    }

    static void SetDefaultEndpoint(string deviceId, int role)
    {
        var classId = new Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9");
        var interfaceId = new Guid("f8679f50-850a-41cf-9c72-430f290290c8");
        if (CoCreateInstance(ref classId, IntPtr.Zero, 1, ref interfaceId, out var policy) < 0 || policy == IntPtr.Zero)
        {
            return;
        }

        try
        {
            var slot = Read(policy, 13);
            var fn = Marshal.GetDelegateForFunctionPointer<SetDefaultFn>(slot);
            fn(policy, deviceId, role);
        }
        finally
        {
            Release(policy);
        }
    }

    static int EnumEndpoints(int flow, out IntPtr collection)
    {
        var slot = Read(enumerator, 3);
        var fn = Marshal.GetDelegateForFunctionPointer<EnumFn>(slot);
        return fn(enumerator, flow, Active, out collection);
    }

    static int DefaultEndpoint(int flow, int role, out IntPtr endpoint)
    {
        var slot = Read(enumerator, 4);
        var fn = Marshal.GetDelegateForFunctionPointer<DefaultFn>(slot);
        return fn(enumerator, flow, role, out endpoint);
    }

    static uint Count(IntPtr collection)
    {
        var slot = Read(collection, 3);
        var fn = Marshal.GetDelegateForFunctionPointer<CountFn>(slot);
        return fn(collection, out var count) < 0 ? 0 : count;
    }

    static int Item(IntPtr collection, uint index, out IntPtr endpoint)
    {
        var slot = Read(collection, 4);
        var fn = Marshal.GetDelegateForFunctionPointer<ItemFn>(slot);
        return fn(collection, index, out endpoint);
    }

    static int Activate(IntPtr endpoint, ref Guid iid, out IntPtr instance)
    {
        var slot = Read(endpoint, 3);
        var fn = Marshal.GetDelegateForFunctionPointer<ActivateFn>(slot);
        return fn(endpoint, ref iid, 23, IntPtr.Zero, out instance);
    }

    static int OpenStore(IntPtr endpoint, out IntPtr store)
    {
        var slot = Read(endpoint, 4);
        var fn = Marshal.GetDelegateForFunctionPointer<StoreFn>(slot);
        return fn(endpoint, 0, out store);
    }

    static int GetValue(IntPtr store, ref PropertyKey key, out IntPtr variant)
    {
        variant = Marshal.AllocHGlobal(24);
        for (var index = 0; index < 24; index++)
        {
            Marshal.WriteByte(variant, index, 0);
        }

        var slot = Read(store, 5);
        var fn = Marshal.GetDelegateForFunctionPointer<ValueFn>(slot);
        var hr = fn(store, ref key, variant);
        if (hr < 0)
        {
            Marshal.FreeHGlobal(variant);
            variant = IntPtr.Zero;
        }

        return hr;
    }

    static int Initialize(IntPtr audio, int share, uint flags, long duration, long period, IntPtr format)
    {
        var slot = Read(audio, 3);
        var fn = Marshal.GetDelegateForFunctionPointer<InitFn>(slot);
        return fn(audio, share, flags, duration, period, format, IntPtr.Zero);
    }

    static uint BufferFrames(IntPtr audio)
    {
        var slot = Read(audio, 4);
        var fn = Marshal.GetDelegateForFunctionPointer<BufferFn>(slot);
        return fn(audio, out var frames) < 0 ? 0 : frames;
    }

    static uint Padding(IntPtr audio)
    {
        var slot = Read(audio, 6);
        var fn = Marshal.GetDelegateForFunctionPointer<BufferFn>(slot);
        return fn(audio, out var frames) < 0 ? 0 : frames;
    }

    static int GetService(IntPtr audio, ref Guid iid, out IntPtr service)
    {
        var slot = Read(audio, 14);
        var fn = Marshal.GetDelegateForFunctionPointer<ServiceFn>(slot);
        return fn(audio, ref iid, out service);
    }

    static int Start(IntPtr audio)
    {
        var slot = Read(audio, 10);
        var fn = Marshal.GetDelegateForFunctionPointer<HrFn>(slot);
        return fn(audio);
    }

    static void Stop(IntPtr audio)
    {
        var slot = Read(audio, 11);
        var fn = Marshal.GetDelegateForFunctionPointer<HrFn>(slot);
        fn(audio);
    }

    static int GetBuffer(IntPtr audio, uint frames, out IntPtr data)
    {
        var slot = Read(audio, 3);
        var fn = Marshal.GetDelegateForFunctionPointer<GetBufferFn>(slot);
        return fn(audio, frames, out data);
    }

    static void ReleaseBuffer(IntPtr audio, uint frames)
    {
        var slot = Read(audio, 4);
        var fn = Marshal.GetDelegateForFunctionPointer<ReleaseFn>(slot);
        fn(audio, frames, 0);
    }

    static IntPtr Read(IntPtr unknown, int slot) => Marshal.ReadIntPtr(Marshal.ReadIntPtr(unknown), slot * IntPtr.Size);

    static void Release(IntPtr unknown)
    {
        if (unknown != IntPtr.Zero)
        {
            Marshal.Release(unknown);
        }
    }

    static void Release(ref IntPtr unknown)
    {
        Release(unknown);
        unknown = IntPtr.Zero;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct WaveFormat
    {
        public ushort Format;
        public ushort Channels;
        public uint SamplesPerSecond;
        public uint AvgBytesPerSecond;
        public ushort BlockAlign;
        public ushort BitsPerSample;
        public ushort Extra;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PropertyKey
    {
        public Guid FormatId;
        public int PropertyId;
    }

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int EnumFn(IntPtr self, int flow, uint state, out IntPtr collection);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int DefaultFn(IntPtr self, int flow, int role, out IntPtr endpoint);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CountFn(IntPtr self, out uint count);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int ItemFn(IntPtr self, uint index, out IntPtr endpoint);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int ActivateFn(IntPtr self, ref Guid iid, int context, IntPtr parameters, out IntPtr instance);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int StoreFn(IntPtr self, uint access, out IntPtr store);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int ValueFn(IntPtr self, ref PropertyKey key, IntPtr variant);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetIdFn(IntPtr self, out IntPtr id);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int InitFn(IntPtr self, int share, uint flags, long duration, long period, IntPtr format, IntPtr session);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int BufferFn(IntPtr self, out uint frames);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int ServiceFn(IntPtr self, ref Guid iid, out IntPtr service);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int HrFn(IntPtr self);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetBufferFn(IntPtr self, uint frames, out IntPtr data);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int ReleaseFn(IntPtr self, uint frames, uint flags);

    [UnmanagedFunctionPointer(CallingConvention.StdCall, CharSet = CharSet.Unicode)]
    delegate int SetDefaultFn(IntPtr self, string deviceId, int role);

    [DllImport("ole32.dll")]
    static extern int CoInitializeEx(IntPtr reserved, uint model);

    [DllImport("ole32.dll")]
    static extern int CoCreateInstance(ref Guid classId, IntPtr outer, uint context, ref Guid iid, out IntPtr instance);

    [DllImport("ole32.dll")]
    static extern int PropVariantClear(IntPtr variant);
}
