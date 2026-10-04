using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

public sealed class DesktopAdvertiser : IDisposable
{
    RegisterCallback? callback;
    GCHandle callbackHandle;
    IntPtr instance;
    IntPtr request;
    DnsCancel cancel;
    bool registered;

    public void Publish(string name, Guid id, ushort port)
    {
        Stop();
        var label = Sanitize(name);
        var serviceName = $"{label}._nexusrd._udp.local";
        var host = $"{label}.local";
        var keys = new[] { "id", "name" };
        var values = new[] { id.ToString(), name };
        var keyPointers = AllocStrings(keys);
        var valuePointers = AllocStrings(values);
        try
        {
            instance = DnsServiceConstructInstance(serviceName, host, IntPtr.Zero, IntPtr.Zero, port, 0, 0, 2, keyPointers, valuePointers);
        }
        finally
        {
            FreeStrings(keyPointers);
            FreeStrings(valuePointers);
        }

        if (instance == IntPtr.Zero)
        {
            throw new DesktopException("The screen could not be announced on the local network.");
        }

        callback = OnComplete;
        callbackHandle = GCHandle.Alloc(callback);
        request = Marshal.AllocHGlobal(48);
        Marshal.WriteInt32(request, 0, 1);
        Marshal.WriteInt32(request, 4, 0);
        Marshal.WriteIntPtr(request, 8, instance);
        Marshal.WriteIntPtr(request, 16, Marshal.GetFunctionPointerForDelegate(callback));
        Marshal.WriteIntPtr(request, 24, IntPtr.Zero);
        Marshal.WriteIntPtr(request, 32, IntPtr.Zero);
        Marshal.WriteInt32(request, 40, 0);
        var status = DnsServiceRegister(request, ref cancel);
        if (status != 0 && status != 9506)
        {
            Stop();
            throw new DesktopException("The screen could not be announced on the local network.");
        }

        registered = true;
    }

    public void Stop()
    {
        if (registered && request != IntPtr.Zero)
        {
            DnsServiceDeRegister(request, ref cancel);
            registered = false;
        }

        if (request != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(request);
            request = IntPtr.Zero;
        }

        if (instance != IntPtr.Zero)
        {
            DnsServiceFreeInstance(instance);
            instance = IntPtr.Zero;
        }

        if (callbackHandle.IsAllocated)
        {
            callbackHandle.Free();
        }

        callback = null;
    }

    public void Dispose() => Stop();

    static void OnComplete(int status, IntPtr context, IntPtr instance)
    {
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
