using System.Net;
using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

public sealed class DesktopPeer
{
    public required Guid Id { get; init; }
    public required string Name { get; init; }
    public required string Host { get; init; }
    public required ushort Port { get; init; }
}

public sealed class DesktopBrowser : IDisposable
{
    readonly Dictionary<string, DesktopPeer> peers = new(StringComparer.OrdinalIgnoreCase);
    BrowseCallback? browseCallback;
    GCHandle browseHandle;
    IntPtr request;
    IntPtr queryName;
    DnsCancel cancel;
    bool started;

    public Guid? SelfId { get; set; }
    public event Action<IReadOnlyList<DesktopPeer>>? PeersChanged;

    public void Start()
    {
        Stop();
        browseCallback = OnBrowse;
        browseHandle = GCHandle.Alloc(browseCallback);
        queryName = Marshal.StringToHGlobalUni("_nexusrd._udp.local");
        request = Marshal.AllocHGlobal(32);
        Marshal.WriteInt32(request, 0, 1);
        Marshal.WriteInt32(request, 4, 0);
        Marshal.WriteIntPtr(request, 8, queryName);
        Marshal.WriteIntPtr(request, 16, Marshal.GetFunctionPointerForDelegate(browseCallback));
        Marshal.WriteIntPtr(request, 24, IntPtr.Zero);
        var status = DnsServiceBrowse(request, ref cancel);
        if (status != 0 && status != 9506)
        {
            Stop();
            return;
        }

        started = true;
    }

    public void Stop()
    {
        if (started)
        {
            DnsServiceBrowseCancel(ref cancel);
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
        peers.Clear();
    }

    public void Dispose() => Stop();

    void OnBrowse(int status, IntPtr context, IntPtr record)
    {
        if (status is not (0 or 9506) || record == IntPtr.Zero)
        {
            return;
        }

        try
        {
            var current = record;
            for (var guard = 0; current != IntPtr.Zero && guard < 64; guard++)
            {
                var next = Marshal.ReadIntPtr(current);
                Read(current);
                current = next;
            }

            Publish();
        }
        catch (Exception)
        {
            // A malformed record is ignored. The next browse callback refreshes the list.
        }
    }

    void Read(IntPtr record)
    {
        var type = (ushort)Marshal.ReadInt16(record, 16);
        var removed = (Marshal.ReadInt32(record, 20) & 0x4) != 0;
        var owner = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 8)) ?? "";
        if (type == 12)
        {
            var target = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 32)) ?? owner;
            if (removed)
            {
                peers.Remove(target);
                peers.Remove(owner);
            }
            else
            {
                Resolve(target);
            }
        }
    }

    void Resolve(string instanceName)
    {
        var state = new ResolveState { Callback = OnResolve };
        state.Name = Marshal.StringToHGlobalUni(instanceName);
        state.Request = Marshal.AllocHGlobal(32);
        state.Handle = GCHandle.Alloc(state);
        Marshal.WriteInt32(state.Request, 0, 1);
        Marshal.WriteInt32(state.Request, 4, 0);
        Marshal.WriteIntPtr(state.Request, 8, state.Name);
        Marshal.WriteIntPtr(state.Request, 16, Marshal.GetFunctionPointerForDelegate(state.Callback));
        Marshal.WriteIntPtr(state.Request, 24, GCHandle.ToIntPtr(state.Handle));
        var cancelResolve = new DnsCancel();
        var status = DnsServiceResolve(state.Request, ref cancelResolve);
        if (status != 0 && status != 9506)
        {
            Marshal.FreeHGlobal(state.Name);
            Marshal.FreeHGlobal(state.Request);
            state.Handle.Free();
        }
    }

    sealed class ResolveState
    {
        public ResolveCallback? Callback;
        public IntPtr Name;
        public IntPtr Request;
        public GCHandle Handle;
    }

    void OnResolve(int status, IntPtr context, IntPtr instance)
    {
        ResolveState? state = null;
        try
        {
            if (context != IntPtr.Zero)
            {
                var handle = GCHandle.FromIntPtr(context);
                state = handle.Target as ResolveState;
            }

            if (status != 0 || instance == IntPtr.Zero)
            {
                return;
            }

            var peer = ReadInstance(instance);
            if (peer is null || (SelfId is Guid self && peer.Id == self))
            {
                return;
            }

            peers[peer.Name + peer.Host] = peer;
            Publish();
        }
        finally
        {
            if (state is not null)
            {
                if (state.Name != IntPtr.Zero)
                {
                    Marshal.FreeHGlobal(state.Name);
                }

                if (state.Request != IntPtr.Zero)
                {
                    Marshal.FreeHGlobal(state.Request);
                }

                if (state.Handle.IsAllocated)
                {
                    state.Handle.Free();
                }
            }
        }
    }

    static DesktopPeer? ReadInstance(IntPtr instance)
    {
        var properties = (int)Marshal.ReadInt32(instance, 40);
        var keys = Marshal.ReadIntPtr(instance, 48);
        var values = Marshal.ReadIntPtr(instance, 56);
        string? idText = null;
        string? name = null;
        var count = Math.Clamp(properties, 0, 16);
        for (var index = 0; index < count; index++)
        {
            var key = Marshal.PtrToStringUni(Marshal.ReadIntPtr(keys, index * IntPtr.Size)) ?? "";
            var value = Marshal.PtrToStringUni(Marshal.ReadIntPtr(values, index * IntPtr.Size)) ?? "";
            if (key == "id")
            {
                idText = value;
            }
            else if (key == "name")
            {
                name = value;
            }
        }

        var addressPointer = Marshal.ReadIntPtr(instance, 16);
        if (addressPointer == IntPtr.Zero)
        {
            return null;
        }

        var raw = unchecked((uint)Marshal.ReadInt32(addressPointer));
        if (raw == 0)
        {
            return null;
        }

        var host = new IPAddress(BitConverter.GetBytes(raw)).ToString();
        var port = (ushort)Marshal.ReadInt16(instance, 32);
        if (port == 0 || string.IsNullOrWhiteSpace(host))
        {
            return null;
        }

        var id = Guid.TryParse(idText, out var parsed) ? parsed : Guid.NewGuid();
        name ??= Marshal.PtrToStringUni(Marshal.ReadIntPtr(instance)) ?? host;
        return new DesktopPeer { Id = id, Name = name, Host = host, Port = port };
    }

    void Publish()
    {
        var found = peers.Values.OrderBy(peer => peer.Name, StringComparer.OrdinalIgnoreCase).ToArray();
        PeersChanged?.Invoke(found);
    }

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    delegate void BrowseCallback(int status, IntPtr context, IntPtr record);

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    delegate void ResolveCallback(int status, IntPtr context, IntPtr instance);

    [StructLayout(LayoutKind.Sequential)]
    struct DnsCancel
    {
        public IntPtr Reserved;
    }

    [DllImport("dnsapi.dll", CharSet = CharSet.Unicode)]
    static extern int DnsServiceBrowse(IntPtr request, ref DnsCancel cancel);

    [DllImport("dnsapi.dll")]
    static extern int DnsServiceBrowseCancel(ref DnsCancel cancel);

    [DllImport("dnsapi.dll")]
    static extern int DnsServiceResolve(IntPtr request, ref DnsCancel cancel);
}
