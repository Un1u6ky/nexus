using System.Net;
using System.Runtime.InteropServices;

namespace Nexus.SharedPointer;

sealed record PointerService(Guid Id, string Host);

sealed class PointerBrowser : IDisposable
{
    readonly object gate = new();
    readonly Dictionary<string, Seen> peers = new(StringComparer.OrdinalIgnoreCase);
    readonly BrowseCallback browseCallback;
    readonly ResolveCallback resolveCallback;
    GCHandle browseHandle;
    IntPtr request;
    IntPtr queryName;
    IntPtr retiredRequest;
    IntPtr retiredName;
    DnsCancel cancel;
    Timer? refresh;
    int alive;
    int generation;
    int closedGeneration;
    bool started;
    int wave;
    long dropAt;
    long nextSweep;

    public PointerBrowser()
    {
        browseCallback = OnBrowse;
        resolveCallback = OnResolve;
    }

    public Guid? SelfId { get; set; }
    public event Action<IReadOnlyList<PointerService>>? Found;

    public void Start()
    {
        Stop();
        if (!browseHandle.IsAllocated)
        {
            browseHandle = GCHandle.Alloc(browseCallback);
        }

        generation = 1;
        queryName = Marshal.StringToHGlobalUni("_nexusptr._udp.local");
        request = Marshal.AllocHGlobal(32);
        Marshal.WriteInt32(request, 0, 1);
        Marshal.WriteInt32(request, 4, 0);
        Marshal.WriteIntPtr(request, 8, queryName);
        Marshal.WriteIntPtr(request, 16, Marshal.GetFunctionPointerForDelegate(browseCallback));
        Marshal.WriteIntPtr(request, 24, new IntPtr(generation));
        var status = DnsServiceBrowse(request, ref cancel);
        if (status != 0 && status != 9506)
        {
            Stop();
            return;
        }

        started = true;
        Interlocked.Exchange(ref alive, 1);
        wave = 1;
        nextSweep = Environment.TickCount64 + 5000;
        refresh = new Timer(Refresh, null, TimeSpan.FromMilliseconds(400), TimeSpan.FromMilliseconds(400));
    }

    public void Stop()
    {
        Interlocked.Exchange(ref alive, 0);
        refresh?.Dispose();
        refresh = null;
        if (started)
        {
            DnsServiceBrowseCancel(ref cancel);
            started = false;
        }

        ReleaseRetired();
        retiredRequest = request;
        retiredName = queryName;
        request = IntPtr.Zero;
        queryName = IntPtr.Zero;

        lock (gate)
        {
            peers.Clear();
        }

        Publish();
    }

    public void Dispose() => Stop();

    void ReleaseRetired()
    {
        if (retiredRequest != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(retiredRequest);
            retiredRequest = IntPtr.Zero;
        }

        if (retiredName != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(retiredName);
            retiredName = IntPtr.Zero;
        }
    }

    void OnBrowse(int status, IntPtr context, IntPtr record)
    {
        if (Volatile.Read(ref alive) == 0 || status is not (0 or 9506) || record == IntPtr.Zero || context.ToInt64() != Volatile.Read(ref generation))
        {
            return;
        }

        var accept = context.ToInt64() != Volatile.Read(ref closedGeneration);
        try
        {
            var current = record;
            for (var guard = 0; current != IntPtr.Zero && guard < 64; guard++)
            {
                var next = Marshal.ReadIntPtr(current);
                Read(current, accept);
                current = next;
            }

            Publish();
        }
        catch (Exception)
        {
        }
    }

    void Read(IntPtr record, bool accept)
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
                if (!string.Equals(owner, target, StringComparison.OrdinalIgnoreCase))
                {
                    peers.Remove(owner);
                }
            }

            return;
        }

        if (!accept || string.IsNullOrWhiteSpace(target))
        {
            return;
        }

        lock (gate)
        {
            if (peers.TryGetValue(target, out var seen))
            {
                seen.Wave = wave;
            }
        }

        Resolve(target);
    }

    void Refresh(object? state)
    {
        if (Volatile.Read(ref alive) == 0)
        {
            return;
        }

        try
        {
            var now = Environment.TickCount64;
            var dropped = false;
            var start = false;
            lock (gate)
            {
                if (dropAt != 0 && now >= dropAt)
                {
                    dropAt = 0;
                    closedGeneration = generation;
                    nextSweep = now + 5000;
                    var stale = peers.Where(entry => entry.Value.Wave != wave).Select(entry => entry.Key).ToArray();
                    foreach (var name in stale)
                    {
                        peers.Remove(name);
                    }

                    dropped = stale.Length > 0;
                }
                else if (dropAt == 0 && now >= nextSweep)
                {
                    start = true;
                }
            }

            if (dropped)
            {
                Publish();
            }

            if (start)
            {
                BeginSweep();
            }
        }
        catch (Exception)
        {
        }
    }

    void BeginSweep()
    {
        if (Volatile.Read(ref alive) == 0)
        {
            return;
        }

        var sweep = Interlocked.Increment(ref generation);
        wave++;
        lock (gate)
        {
            dropAt = Environment.TickCount64 + 2000;
            closedGeneration = 0;
        }

        Restart(sweep);
    }

    void Restart(int sweep)
    {
        if (Volatile.Read(ref alive) == 0)
        {
            return;
        }

        if (started)
        {
            DnsServiceBrowseCancel(ref cancel);
            started = false;
        }

        ReleaseRetired();
        retiredRequest = request;
        retiredName = queryName;
        request = IntPtr.Zero;
        queryName = IntPtr.Zero;
        queryName = Marshal.StringToHGlobalUni("_nexusptr._udp.local");
        request = Marshal.AllocHGlobal(32);
        Marshal.WriteInt32(request, 0, 1);
        Marshal.WriteInt32(request, 4, 0);
        Marshal.WriteIntPtr(request, 8, queryName);
        Marshal.WriteIntPtr(request, 16, Marshal.GetFunctionPointerForDelegate(browseCallback));
        Marshal.WriteIntPtr(request, 24, new IntPtr(sweep));
        var status = DnsServiceBrowse(request, ref cancel);
        if (status == 0 || status == 9506)
        {
            started = true;
        }
    }

    void Resolve(string instanceName)
    {
        if (string.IsNullOrWhiteSpace(instanceName) || Volatile.Read(ref alive) == 0)
        {
            return;
        }

        var state = new ResolveState { Callback = resolveCallback, InstanceName = instanceName, Wave = wave };
        state.Name = Marshal.StringToHGlobalUni(instanceName);
        state.Request = Marshal.AllocHGlobal(32);
        state.Handle = GCHandle.Alloc(state);
        Marshal.WriteInt32(state.Request, 0, 1);
        Marshal.WriteInt32(state.Request, 4, 0);
        Marshal.WriteIntPtr(state.Request, 8, state.Name);
        Marshal.WriteIntPtr(state.Request, 16, Marshal.GetFunctionPointerForDelegate(resolveCallback));
        Marshal.WriteIntPtr(state.Request, 24, GCHandle.ToIntPtr(state.Handle));
        var cancelResolve = new DnsCancel();
        var status = DnsServiceResolve(state.Request, ref cancelResolve);
        if (status != 0 && status != 9506)
        {
            Free(state);
        }
    }

    sealed class ResolveState
    {
        public ResolveCallback? Callback;
        public string InstanceName = "";
        public int Wave;
        public IntPtr Name;
        public IntPtr Request;
        public GCHandle Handle;
    }

    sealed class Seen
    {
        public Seen(PointerService service, int wave)
        {
            Service = service;
            Wave = wave;
        }

        public PointerService Service { get; }
        public int Wave { get; set; }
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

            if (Volatile.Read(ref alive) == 0 || status != 0 || instance == IntPtr.Zero)
            {
                return;
            }

            var service = ReadInstance(instance);
            if (state is null || string.IsNullOrWhiteSpace(state.InstanceName) || service is null || (SelfId is Guid self && service.Id == self))
            {
                return;
            }

            lock (gate)
            {
                peers[state.InstanceName] = new Seen(service, state.Wave);
            }

            Publish();
        }
        catch (Exception)
        {
        }
        finally
        {
            Free(state);
        }
    }

    static void Free(ResolveState? state)
    {
        if (state is null)
        {
            return;
        }

        if (state.Name != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(state.Name);
            state.Name = IntPtr.Zero;
        }

        if (state.Request != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(state.Request);
            state.Request = IntPtr.Zero;
        }

        if (state.Handle.IsAllocated)
        {
            state.Handle.Free();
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
            foreach (var seen in peers.Values)
            {
                byId[seen.Service.Id] = seen.Service;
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
