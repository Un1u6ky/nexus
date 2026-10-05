using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

public sealed class DesktopAdvertiser : IDisposable
{
    readonly object gate = new();
    Registration? active;

    public void Publish(string name, Guid id, ushort port)
    {
        lock (gate)
        {
            Release(active);
            active = null;
            var label = Sanitize(name);
            var serviceName = $"{label}._nexusrd._udp.local";
            var host = $"{label}.local";
            var keys = new[] { "id", "name" };
            var values = new[] { id.ToString(), name };
            var keyPointers = AllocStrings(keys);
            var valuePointers = AllocStrings(values);
            var registration = new Registration();
            try
            {
                registration.Instance = DnsServiceConstructInstance(serviceName, host, IntPtr.Zero, IntPtr.Zero, port, 0, 0, 2, keyPointers, valuePointers);
            }
            finally
            {
                FreeStrings(keyPointers);
                FreeStrings(valuePointers);
            }

            if (registration.Instance == IntPtr.Zero)
            {
                throw new DesktopException("The screen could not be announced on the local network.");
            }

            registration.Callback = OnComplete;
            registration.CallbackHandle = GCHandle.Alloc(registration.Callback);
            registration.Self = GCHandle.Alloc(registration);
            registration.Request = Marshal.AllocHGlobal(48);
            Marshal.WriteInt32(registration.Request, 0, 1);
            Marshal.WriteInt32(registration.Request, 4, 0);
            Marshal.WriteIntPtr(registration.Request, 8, registration.Instance);
            Marshal.WriteIntPtr(registration.Request, 16, Marshal.GetFunctionPointerForDelegate(registration.Callback));
            Marshal.WriteIntPtr(registration.Request, 24, GCHandle.ToIntPtr(registration.Self));
            Marshal.WriteIntPtr(registration.Request, 32, IntPtr.Zero);
            Marshal.WriteInt32(registration.Request, 40, 0);
            var status = DnsServiceRegister(registration.Request, ref registration.Cancel);
            if (status != 0 && status != 9506)
            {
                Free(registration);
                throw new DesktopException("The screen could not be announced on the local network.");
            }

            active = registration;
        }
    }

    public void Stop()
    {
        lock (gate)
        {
            Release(active);
            active = null;
        }
    }

    public void Dispose() => Stop();

    static void Release(Registration? registration)
    {
        if (registration is null || registration.Request == IntPtr.Zero)
        {
            Free(registration);
            return;
        }

        Volatile.Write(ref registration.FreeAfter, 1);
        var code = DnsServiceDeRegister(registration.Request, ref registration.Cancel);
        if (code != 0 && code != 9506)
        {
            Free(registration);
        }
    }

    static void OnComplete(int status, IntPtr context, IntPtr instance)
    {
        Registration? registration = null;
        try
        {
            if (context != IntPtr.Zero)
            {
                registration = GCHandle.FromIntPtr(context).Target as Registration;
            }
        }
        catch (Exception)
        {
            return;
        }

        if (registration is null)
        {
            return;
        }

        var calls = Interlocked.Increment(ref registration.Calls);
        registration.Done.Set();
        var freeAfter = Volatile.Read(ref registration.FreeAfter);
        if (freeAfter > 0 && calls >= freeAfter)
        {
            Free(registration);
        }
    }

    static void Free(Registration? registration)
    {
        if (registration is null || Interlocked.Exchange(ref registration.Freed, 1) != 0)
        {
            return;
        }

        if (registration.Request != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(registration.Request);
            registration.Request = IntPtr.Zero;
        }

        if (registration.Instance != IntPtr.Zero)
        {
            DnsServiceFreeInstance(registration.Instance);
            registration.Instance = IntPtr.Zero;
        }

        if (registration.CallbackHandle.IsAllocated)
        {
            registration.CallbackHandle.Free();
        }

        if (registration.Self.IsAllocated)
        {
            registration.Self.Free();
        }

        registration.Callback = null;
        registration.Done.Set();
    }

    sealed class Registration
    {
        public RegisterCallback? Callback;
        public GCHandle CallbackHandle;
        public GCHandle Self;
        public IntPtr Instance;
        public IntPtr Request;
        public DnsCancel Cancel;
        public readonly ManualResetEventSlim Done = new(false);
        public int Calls;
        public int FreeAfter;
        public int Freed;
    }

    static string Sanitize(string name)
    {
        var cleaned = new string(name.Select(character => character is '.' or '\\' or '/' ? '-' : character).ToArray()).Trim();
        if (cleaned.Length > 63)
        {
            cleaned = cleaned[..63];
        }

        return string.IsNullOrWhiteSpace(cleaned) ? "Windows" : cleaned;
    }

    static IntPtr AllocStrings(string[] values)
    {
        var list = Marshal.AllocHGlobal(IntPtr.Size * values.Length);
        for (var index = 0; index < values.Length; index++)
        {
            Marshal.WriteIntPtr(list, index * IntPtr.Size, Marshal.StringToHGlobalUni(values[index]));
        }

        return list;
    }

    static void FreeStrings(IntPtr list)
    {
        Marshal.FreeHGlobal(Marshal.ReadIntPtr(list, 0));
        Marshal.FreeHGlobal(Marshal.ReadIntPtr(list, IntPtr.Size));
        Marshal.FreeHGlobal(list);
    }

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    delegate void RegisterCallback(int status, IntPtr context, IntPtr instance);

    [StructLayout(LayoutKind.Sequential)]
    struct DnsCancel
    {
        public IntPtr Reserved;
    }

    [DllImport("dnsapi.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr DnsServiceConstructInstance(
        string serviceName,
        string hostName,
        IntPtr ip4,
        IntPtr ip6,
        ushort port,
        ushort priority,
        ushort weight,
        uint propertyCount,
        IntPtr keys,
        IntPtr values);

    [DllImport("dnsapi.dll")]
    static extern void DnsServiceFreeInstance(IntPtr instance);

    [DllImport("dnsapi.dll")]
    static extern int DnsServiceRegister(IntPtr request, ref DnsCancel cancel);

    [DllImport("dnsapi.dll")]
    static extern int DnsServiceDeRegister(IntPtr request, ref DnsCancel cancel);
}
