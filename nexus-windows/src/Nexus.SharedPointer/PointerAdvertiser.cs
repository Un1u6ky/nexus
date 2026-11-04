using System.Runtime.InteropServices;

namespace Nexus.SharedPointer;

sealed class PointerAdvertiser : IDisposable
{
    readonly object gate = new();
    Registration? active;
    static readonly RegisterCallback CompleteCallback = OnComplete;

    public void Publish(string name, Guid id, int port)
    {
        lock (gate)
        {
            Release(active);
            active = null;
            var label = Sanitize(name);
            var keys = new[] { "id", "name" };
            var values = new[] { id.ToString(), name };
            var keyPointers = AllocStrings(keys);
            var valuePointers = AllocStrings(values);
            var registration = new Registration();
            try
            {
                registration.Instance = DnsServiceConstructInstance(
                    $"{label}._nexusptr._udp.local",
                    $"{label}.local",
                    IntPtr.Zero,
                    IntPtr.Zero,
                    (ushort)port,
                    0,
                    0,
                    2,
                    keyPointers,
                    valuePointers);
            }
            catch (Exception)
            {
                registration.Instance = IntPtr.Zero;
            }
            finally
            {
                FreeStrings(keyPointers);
                FreeStrings(valuePointers);
            }

            if (registration.Instance == IntPtr.Zero)
            {
                return;
            }

            registration.Callback = CompleteCallback;
            registration.Self = GCHandle.Alloc(registration);
            registration.Request = Marshal.AllocHGlobal(48);
            Marshal.WriteInt32(registration.Request, 0, 1);
            Marshal.WriteInt32(registration.Request, 4, 0);
            Marshal.WriteIntPtr(registration.Request, 8, registration.Instance);
            Marshal.WriteIntPtr(registration.Request, 16, Marshal.GetFunctionPointerForDelegate(registration.Callback));
            Marshal.WriteIntPtr(registration.Request, 24, GCHandle.ToIntPtr(registration.Self));
            Marshal.WriteIntPtr(registration.Request, 32, IntPtr.Zero);
            Marshal.WriteInt32(registration.Request, 40, 0);
            var status = DnsServiceRegister(registration.Request, registration.Cancel);
            if (status != 0 && status != 9506)
            {
                return;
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
            return;
        }

        DnsServiceDeRegister(registration.Request, registration.Cancel);
    }

    static void OnComplete(int status, IntPtr context, IntPtr instance)
    {
        try
        {
            if (context != IntPtr.Zero)
            {
                _ = GCHandle.FromIntPtr(context).Target;
            }
        }
        catch (Exception)
        {
        }
    }

    sealed class Registration
    {
        public RegisterCallback? Callback;
        public GCHandle Self;
        public IntPtr Instance;
        public IntPtr Request;
        public IntPtr Cancel = NewCancel();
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

    // DnsServiceBrowse, DnsServiceResolve and DnsServiceRegister keep the cancel pointer until the request ends.
    // It lives in unmanaged memory: a stack slot or a field of a managed object would be overwritten later.
    static IntPtr NewCancel()
    {
        var cancel = Marshal.AllocHGlobal(IntPtr.Size);
        Marshal.WriteIntPtr(cancel, IntPtr.Zero);
        return cancel;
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
    static extern int DnsServiceRegister(IntPtr request, IntPtr cancel);

    [DllImport("dnsapi.dll")]
    static extern int DnsServiceDeRegister(IntPtr request, IntPtr cancel);
}
