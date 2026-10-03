using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using NearbyDrop.Logging;
using NearbyDrop.Protocol;

namespace NearbyDrop.LocalNetworkDiscovery;

public sealed class DnsSdAdvertiser : IDisposable
{
    private readonly object gate = new();
    private IntPtr instance;
    private GCHandle callbackHandle;
    private DnsNative.RegisterCallback? callback;
    private DnsNative.RegisterRequest request;
    private bool registered;

    public void Publish(string deviceName, int port, IReadOnlyDictionary<string, string> text, IPAddress address)
    {
        Stop();
        var label = ServiceName.Label(deviceName);
        var instanceName = $"{label}.{ProtocolConstants.ServiceType}.{ProtocolConstants.ServiceDomain}";
        var host = $"{Environment.MachineName.Replace(' ', '-')}.local";
        var keys = text.Keys.ToArray();
        var values = text.Values.ToArray();
        var ipBytes = address.GetAddressBytes();
        var ipValue = BitConverter.ToUInt32(ipBytes, 0);
        var ipList = new uint[] { ipValue, 0 };
        var ipHandle = GCHandle.Alloc(ipList, GCHandleType.Pinned);
        try
        {
            instance = DnsNative.DnsServiceConstructInstance(
                instanceName,
                host,
                ipHandle.AddrOfPinnedObject(),
                IntPtr.Zero,
                (ushort)port,
                0,
                0,
                (uint)keys.Length,
                keys,
                values);
        }
        finally
        {
            ipHandle.Free();
        }

        if (instance == IntPtr.Zero)
        {
            throw new InvalidOperationException("DNS-SD could not build the service instance");
        }

        callback = (_, _, _) => { };
        callbackHandle = GCHandle.Alloc(callback);
        request = new DnsNative.RegisterRequest
        {
            Version = 1,
            InterfaceIndex = LanAddress.InterfaceIndex() ?? 0,
            Instance = instance,
            Callback = Marshal.GetFunctionPointerForDelegate(callback),
            Context = IntPtr.Zero,
            Credentials = IntPtr.Zero,
            UnicastEnabled = 0,
        };
        var status = DnsNative.DnsServiceRegister(ref request, IntPtr.Zero);
        if (status != 0 && status != DnsNative.RequestPending)
        {
            NdLog.Write(LogCategory.Error, $"mDNS publish failed ({status})");
            Stop();
            return;
        }

        registered = true;
        NdLog.Write(LogCategory.Discovery, $"Advertising {address}:{port}");
    }

    public void Stop()
    {
        lock (gate)
        {
            if (registered && instance != IntPtr.Zero && callback is not null)
            {
                request.Callback = Marshal.GetFunctionPointerForDelegate(callback);
                DnsNative.DnsServiceDeRegister(ref request, IntPtr.Zero);
            }

            if (instance != IntPtr.Zero)
            {
                DnsNative.DnsServiceFreeInstance(instance);
                instance = IntPtr.Zero;
            }

            if (callbackHandle.IsAllocated)
            {
                callbackHandle.Free();
            }

            callback = null;
            registered = false;
        }
    }

    public void Dispose() => Stop();
}

public sealed class DnsSdBrowser : IDisposable
{
    private readonly Action<DiscoveredService> onFound;
    private readonly Action<string> onLost;
    private readonly ServiceRecordAssembler assembler = new();
    private DnsNative.BrowseCallback? browseCallback;
    private GCHandle browseHandle;
    private IntPtr request;
    private IntPtr queryName;
    private DnsNative.Cancel cancel;
    private bool started;

    public DnsSdBrowser(Action<DiscoveredService> onFound, Action<string> onLost)
    {
        this.onFound = onFound;
        this.onLost = onLost;
    }

    public void Start(uint interfaceIndex)
    {
        Stop();
        browseCallback = OnBrowse;
        browseHandle = GCHandle.Alloc(browseCallback);
        queryName = Marshal.StringToHGlobalUni($"{ProtocolConstants.ServiceType}.{ProtocolConstants.ServiceDomain}");
        request = Marshal.AllocHGlobal(32);
        Marshal.WriteInt32(request, 0, 1);
        Marshal.WriteInt32(request, 4, unchecked((int)interfaceIndex));
        Marshal.WriteIntPtr(request, 8, queryName);
        Marshal.WriteIntPtr(request, 16, Marshal.GetFunctionPointerForDelegate(browseCallback));
        Marshal.WriteIntPtr(request, 24, IntPtr.Zero);
        var status = DnsNative.DnsServiceBrowse(request, ref cancel);
        if (status != 0 && status != DnsNative.RequestPending)
        {
            NdLog.Write(LogCategory.Error, $"mDNS browse failed ({status})");
            Stop();
            return;
        }

        started = true;
    }

    public void Stop()
    {
        if (started)
        {
            DnsNative.DnsServiceBrowseCancel(ref cancel);
            started = false;
        }

        if (request != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(request);
            request = IntPtr.Zero;
        }

        if (queryName != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(queryName);
            queryName = IntPtr.Zero;
        }

        if (browseHandle.IsAllocated)
        {
            browseHandle.Free();
        }

        browseCallback = null;
    }

    public void Dispose() => Stop();

    private void OnBrowse(int status, IntPtr context, IntPtr record)
    {
        if (status is not (0 or DnsNative.RequestPending) || record == IntPtr.Zero)
        {
            return;
        }

        try
        {
            var current = record;
            var guard = 0;
            while (current != IntPtr.Zero && guard++ < 32)
            {
                var next = Marshal.ReadIntPtr(current, 0);
                var parsed = ReadRecord(current);
                if (parsed.Removed)
                {
                    var lost = assembler.Remove(parsed);
                    if (!string.IsNullOrWhiteSpace(lost))
                    {
                        onLost(lost);
                    }
                }
                else
                {
                    foreach (var service in assembler.Observe(parsed))
                    {
                        onFound(service);
                    }
                }

                current = next;
            }
        }
        catch (Exception exception)
        {
            NdLog.Write(LogCategory.Error, $"mDNS record could not be read ({exception.Message})");
        }
    }

    private static ServiceRecord ReadRecord(IntPtr record)
    {
        var type = (ushort)Marshal.ReadInt16(record, 16);
        var removed = (Marshal.ReadInt32(record, 20) & 0x4) != 0;
        var owner = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 8)) ?? "";
        string? pointer = null;
        string? target = null;
        var port = 0;
        string? address = null;
        IReadOnlyList<string>? text = null;
        if (type == 12)
        {
            pointer = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 32));
        }
        else if (type == 33)
        {
            target = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 32));
            port = (ushort)Marshal.ReadInt16(record, 44);
        }
        else if (type == 16)
        {
            var count = Marshal.ReadInt32(record, 32);
            if (count is > 0 and < 32)
            {
                var values = new string[count];
                for (var index = 0; index < count; index++)
                {
                    values[index] = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 40 + (index * IntPtr.Size))) ?? "";
                }

                text = values;
            }
        }
        else if (type == 1)
        {
            var value = (uint)Marshal.ReadInt32(record, 32);
            if (value != 0)
            {
                address = new IPAddress(BitConverter.GetBytes(value)).ToString();
            }
        }

        return new ServiceRecord(type, removed, owner, pointer, target, port, address, text);
    }
}

public sealed class DiscoveredService
{
    public required string InstanceName { get; init; }
    public required string Host { get; init; }
    public required int Port { get; init; }
    public required IReadOnlyDictionary<string, string> Text { get; init; }
    public string? Address { get; init; }
}

public static class ServiceName
{
    public static string Label(string deviceName)
    {
        var cleaned = new string(deviceName.Select(character => character is '.' or '\\' or '/' ? '-' : character).ToArray());
        var label = WireText.TruncateUtf8(cleaned.Trim(), 63, "Windows");
        return string.IsNullOrWhiteSpace(label) ? "Windows" : label;
    }
}

internal static class DnsNative
{
    internal const int RequestPending = 9506;

    internal delegate void RegisterCallback(int status, IntPtr context, IntPtr instance);

    internal delegate void BrowseCallback(int status, IntPtr context, IntPtr record);

    internal delegate void ResolveCallback(int status, IntPtr context, IntPtr instance);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    internal struct RegisterRequest
    {
        public uint Version;
        public uint InterfaceIndex;
        public IntPtr Instance;
        public IntPtr Callback;
        public IntPtr Context;
        public IntPtr Credentials;
        public int UnicastEnabled;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    internal struct BrowseRequest
    {
        public uint Version;
        public uint InterfaceIndex;
        [MarshalAs(UnmanagedType.LPWStr)]
        public string QueryName;
        public IntPtr Callback;
        public IntPtr Context;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    internal struct ResolveRequest
    {
        public uint Version;
        public uint InterfaceIndex;
        [MarshalAs(UnmanagedType.LPWStr)]
        public string InstanceName;
        public IntPtr Callback;
        public IntPtr Context;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct Cancel
    {
        public IntPtr Reserved;
    }

    [DllImport("dnsapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    internal static extern IntPtr DnsServiceConstructInstance(
        string serviceName,
        string hostName,
        IntPtr ip4,
        IntPtr ip6,
        ushort port,
        ushort priority,
        ushort weight,
        uint propertyCount,
        [MarshalAs(UnmanagedType.LPArray, ArraySubType = UnmanagedType.LPWStr, SizeParamIndex = 7)] string[] keys,
        [MarshalAs(UnmanagedType.LPArray, ArraySubType = UnmanagedType.LPWStr, SizeParamIndex = 7)] string[] values);

    [DllImport("dnsapi.dll", ExactSpelling = true)]
    internal static extern void DnsServiceFreeInstance(IntPtr instance);

    [DllImport("dnsapi.dll", ExactSpelling = true)]
    internal static extern int DnsServiceRegister(ref RegisterRequest request, IntPtr cancel);

    [DllImport("dnsapi.dll", ExactSpelling = true)]
    internal static extern int DnsServiceDeRegister(ref RegisterRequest request, IntPtr cancel);

    [DllImport("dnsapi.dll", ExactSpelling = true)]
    internal static extern int DnsServiceBrowse(IntPtr request, ref Cancel cancel);

    [DllImport("dnsapi.dll", ExactSpelling = true)]
    internal static extern int DnsServiceBrowseCancel(ref Cancel cancel);

    [DllImport("dnsapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    internal static extern int DnsServiceResolve(ref ResolveRequest request, IntPtr cancel);

    internal static DiscoveredService? ReadInstance(IntPtr instance)
    {
        var name = Marshal.PtrToStringUni(Marshal.ReadIntPtr(instance, 0)) ?? "";
        var host = Marshal.PtrToStringUni(Marshal.ReadIntPtr(instance, 8)) ?? "";
        var ip4 = Marshal.ReadIntPtr(instance, 16);
        var port = (ushort)Marshal.ReadInt16(instance, 32);
        var count = Marshal.ReadInt32(instance, 40);
        var keys = Marshal.ReadIntPtr(instance, 48);
        var values = Marshal.ReadIntPtr(instance, 56);
        string? address = null;
        if (ip4 != IntPtr.Zero)
        {
            var value = (uint)Marshal.ReadInt32(ip4);
            if (value != 0)
            {
                address = new IPAddress(BitConverter.GetBytes(value)).ToString();
            }
        }

        var text = new Dictionary<string, string>(StringComparer.Ordinal);
        if (count > 0 && count < 64 && keys != IntPtr.Zero && values != IntPtr.Zero)
        {
            for (var index = 0; index < count; index++)
            {
                var key = Marshal.PtrToStringUni(Marshal.ReadIntPtr(keys, index * IntPtr.Size));
                var value = Marshal.PtrToStringUni(Marshal.ReadIntPtr(values, index * IntPtr.Size)) ?? "";
                if (!string.IsNullOrEmpty(key))
                {
                    text[key] = value;
                }
            }
        }

        if (port == 0 && text.TryGetValue("port", out var textPort) && int.TryParse(textPort, out var parsed))
        {
            port = (ushort)parsed;
        }

        return new DiscoveredService
        {
            InstanceName = name,
            Host = address ?? host.TrimEnd('.'),
            Port = port,
            Text = text,
            Address = address,
        };
    }
}
