using System.Net;
using System.Runtime.InteropServices;

namespace Nexus.SharedPointer;

sealed record PointerService(Guid Id, string Host);

sealed class PointerBrowser : IDisposable
{
    readonly object gate = new();
    readonly Dictionary<string, PointerService> peers = new(StringComparer.OrdinalIgnoreCase);
    readonly HashSet<string> resolving = new(StringComparer.OrdinalIgnoreCase);
    readonly BrowseCallback browseCallback;
    readonly ResolveCallback resolveCallback;
    GCHandle browseHandle;
    IntPtr request;
    IntPtr queryName;
    readonly IntPtr cancel = NewCancel();
    int alive;
    bool started;

    public PointerBrowser()
    {
        browseCallback = OnBrowse;
        resolveCallback = OnResolve;
    }

    public Guid? SelfId { get; set; }
    /// Turns a rotating announced id into a trusted computer's id.
    public Func<Guid, Guid>? ResolvePresence { get; set; }
    public event Action<IReadOnlyList<PointerService>>? Found;

    public void Start()
    {
        Interlocked.Exchange(ref alive, 1);
        if (started)
        {
            Publish();
            return;
        }

        if (!browseHandle.IsAllocated)
        {
            browseHandle = GCHandle.Alloc(browseCallback);
        }

        queryName = Marshal.StringToHGlobalUni("_nexusptr._udp.local");
        request = Marshal.AllocHGlobal(32);
        Marshal.WriteInt32(request, 0, 1);
        Marshal.WriteInt32(request, 4, 0);
        Marshal.WriteIntPtr(request, 8, queryName);
        Marshal.WriteIntPtr(request, 16, Marshal.GetFunctionPointerForDelegate(browseCallback));
        Marshal.WriteIntPtr(request, 24, IntPtr.Zero);
        var status = DnsServiceBrowse(request, cancel);
        if (status != 0 && status != 9506)
        {
            Interlocked.Exchange(ref alive, 0);
            return;
        }

        started = true;
    }

    public void Stop()
    {
        Interlocked.Exchange(ref alive, 0);
        try
        {
            Found?.Invoke(Array.Empty<PointerService>());
        }
        catch (Exception)
        {
        }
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

            if (Volatile.Read(ref alive) != 0)
            {
                Publish();
            }
        }
        catch (Exception)
        {
        }
    }

    void Read(IntPtr record)
    {
        var type = (ushort)Marshal.ReadInt16(record, 16);
        if (type != 12)
        {
            return;
        }

        var removed = (Marshal.ReadInt32(record, 20) & 0x4) != 0;
        var owner = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 8)) ?? "";
        var target = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 32)) ?? owner;
        if (removed)
        {
            lock (gate)
            {
                peers.Remove(target);
                resolving.Remove(target);
                if (!string.Equals(owner, target, StringComparison.OrdinalIgnoreCase))
                {
                    peers.Remove(owner);
                    resolving.Remove(owner);
                }
            }

            return;
        }

        if (string.IsNullOrWhiteSpace(target))
        {
            return;
        }

        Resolve(target);
    }

    void Resolve(string instanceName)
    {
        lock (gate)
        {
            if (!resolving.Add(instanceName))
            {
                return;
            }
        }

        var state = new ResolveState { Callback = resolveCallback, InstanceName = instanceName };
        state.Name = Marshal.StringToHGlobalUni(instanceName);
        state.Request = Marshal.AllocHGlobal(32);
        state.Handle = GCHandle.Alloc(state);
        Marshal.WriteInt32(state.Request, 0, 1);
        Marshal.WriteInt32(state.Request, 4, 0);
        Marshal.WriteIntPtr(state.Request, 8, state.Name);
        Marshal.WriteIntPtr(state.Request, 16, Marshal.GetFunctionPointerForDelegate(resolveCallback));
        Marshal.WriteIntPtr(state.Request, 24, GCHandle.ToIntPtr(state.Handle));
        state.Cancel = NewCancel();
        var status = DnsServiceResolve(state.Request, state.Cancel);
        if (status != 0 && status != 9506)
        {
            lock (gate)
            {
                resolving.Remove(instanceName);
            }

            Retire(state);
        }
    }

    static void Retire(ResolveState state)
    {
        // The callback has returned, but the system may still touch the request for a moment.
        _ = Task.Delay(TimeSpan.FromSeconds(30)).ContinueWith(_ =>
        {
            Marshal.FreeHGlobal(state.Name);
            Marshal.FreeHGlobal(state.Request);
            Marshal.FreeHGlobal(state.Cancel);
            if (state.Handle.IsAllocated)
            {
                state.Handle.Free();
            }
        });
    }

    // DnsServiceBrowse, DnsServiceResolve and DnsServiceRegister keep the cancel pointer until the request ends.
    // It lives in unmanaged memory: a stack slot or a field of a managed object would be overwritten later.
    static IntPtr NewCancel()
    {
        var cancel = Marshal.AllocHGlobal(IntPtr.Size);
        Marshal.WriteIntPtr(cancel, IntPtr.Zero);
        return cancel;
    }


    sealed class ResolveState
    {
        public ResolveCallback? Callback;
        public string InstanceName = "";
        public IntPtr Name;
        public IntPtr Request;
        public IntPtr Cancel;
        public GCHandle Handle;
    }

    void OnResolve(int status, IntPtr context, IntPtr instance)
    {
        ResolveState? state = null;
        try
        {
            if (context != IntPtr.Zero)
            {
                state = GCHandle.FromIntPtr(context).Target as ResolveState;
            }

            if (status != 0 || instance == IntPtr.Zero || state is null || string.IsNullOrWhiteSpace(state.InstanceName))
            {
                if (state is not null)
                {
                    lock (gate)
                    {
                        resolving.Remove(state.InstanceName);
                    }
                }

                return;
            }

            var service = ReadInstance(instance);
            if (service is not null && ResolvePresence is { } resolve)
            {
                service = service with { Id = resolve(service.Id) };
            }

            if (service is null || (SelfId is Guid self && service.Id == self))
            {
                return;
            }

            lock (gate)
            {
                peers[state.InstanceName] = service;
            }

            if (Volatile.Read(ref alive) != 0)
            {
                Publish();
            }
        }
        catch (Exception)
        {
        }
        finally
        {
            if (state is not null)
            {
                Retire(state);
            }
        }
    }

    static PointerService? ReadInstance(IntPtr instance)
    {
        var properties = (int)Marshal.ReadInt32(instance, 40);
        var keys = Marshal.ReadIntPtr(instance, 48);
        var values = Marshal.ReadIntPtr(instance, 56);
        string? idText = null;
        var count = Math.Clamp(properties, 0, 16);
        for (var index = 0; index < count; index++)
        {
            var key = Marshal.PtrToStringUni(Marshal.ReadIntPtr(keys, index * IntPtr.Size)) ?? "";
            var value = Marshal.PtrToStringUni(Marshal.ReadIntPtr(values, index * IntPtr.Size)) ?? "";
            if (key == "id")
            {
                idText = value;
            }
        }

        if (!Guid.TryParse(idText, out var id))
        {
            return null;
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

        return new PointerService(id, host);
    }

    void Publish()
    {
        PointerService[] found;
        lock (gate)
        {
            var byId = new Dictionary<Guid, PointerService>();
            foreach (var service in peers.Values)
            {
                byId[service.Id] = service;
            }

            found = byId.Values.ToArray();
        }

        try
        {
            Found?.Invoke(found);
        }
        catch (Exception)
        {
        }
    }

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    delegate void BrowseCallback(int status, IntPtr context, IntPtr record);

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    delegate void ResolveCallback(int status, IntPtr context, IntPtr instance);

    [DllImport("dnsapi.dll", CharSet = CharSet.Unicode)]
    static extern int DnsServiceBrowse(IntPtr request, IntPtr cancel);

    [DllImport("dnsapi.dll")]
    static extern int DnsServiceResolve(IntPtr request, IntPtr cancel);
}
