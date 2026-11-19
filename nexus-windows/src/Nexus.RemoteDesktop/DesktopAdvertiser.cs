using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

public sealed class DesktopAdvertiser : IDisposable
{
    readonly object gate = new();
    Registration? active;
    (string Name, Guid Id, ushort Port, string Mode)? current;
    static readonly RegisterCallback CompleteCallback = OnComplete;

    public void Publish(string name, Guid id, ushort port, string mode = "")
    {
        lock (gate)
        {
            Release(active);
            active = null;
            DesktopException? failure = null;
            for (var attempt = 0; attempt < 2; attempt++)
            {
                if (attempt > 0)
                {
                    Thread.Sleep(400);
                }

                try
                {
                    active = Register(name, id, port, mode);
                    current = (name, id, port, mode);
                    return;
                }
                catch (DesktopException exception)
                {
                    failure = exception;
                }
            }

            throw failure ?? new DesktopException("The screen could not be announced on the local network.");
        }
    }

    public void Stop()
    {
        lock (gate)
        {
            Release(active);
            active = null;
            current = null;
        }
    }

    /// Announces the same service under a new rotating id.
    public void Rotate(Guid id)
    {
        (string Name, Guid Id, ushort Port, string Mode) now;
        lock (gate)
        {
            if (current is not { } published || published.Id == id)
            {
                return;
            }

            now = published;
        }

        try
        {
            Publish(now.Name, id, now.Port, now.Mode);
        }
        catch (DesktopException)
        {
        }
    }

    public void Dispose() => Stop();

    static Registration Register(string name, Guid id, ushort port, string mode)
    {
        var label = Sanitize(name);
        var serviceName = $"{label}._nexusrd._udp.local";
        var host = $"{label}.local";
        var keys = string.IsNullOrEmpty(mode) ? new[] { "id", "name" } : new[] { "id", "name", "mode" };
        var values = string.IsNullOrEmpty(mode) ? new[] { id.ToString(), name } : new[] { id.ToString(), name, mode };
        var keyPointers = AllocStrings(keys);
        var valuePointers = AllocStrings(values);
        var registration = new Registration();
        try
        {
            registration.Instance = DnsServiceConstructInstance(serviceName, host, IntPtr.Zero, IntPtr.Zero, port, 0, 0, (uint)keys.Length, keyPointers, valuePointers);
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
            Free(registration);
            throw new DesktopException("The screen could not be announced on the local network.");
        }

        return registration;
    }

    static void Release(Registration? registration)
    {
        if (registration is null || registration.Request == IntPtr.Zero || registration.Released)
        {
            return;
        }

        registration.Released = true;
        registration.Done.Reset();
        var status = DnsServiceDeRegister(registration.Request, NewCancel());
        if ((status == 0 || status == 9506) && !registration.Done.Wait(TimeSpan.FromSeconds(2)))
        {
            // The system has not answered yet and will still call back with this request. It stays allocated.
            return;
        }

        Free(registration);
    }

    static void Free(Registration registration)
    {
        if (registration.Self.IsAllocated)
        {
            registration.Self.Free();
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
    }

    static void OnComplete(int status, IntPtr context, IntPtr instance)
    {
        try
        {
            if (context != IntPtr.Zero)
            {
                var registration = GCHandle.FromIntPtr(context).Target as Registration;
                registration?.Done.Set();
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
        public bool Released;
        public readonly ManualResetEventSlim Done = new(false);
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

    [DllImport("dnsapi.dll")]
    static extern void DnsServiceFreeInstance(IntPtr instance);
}
