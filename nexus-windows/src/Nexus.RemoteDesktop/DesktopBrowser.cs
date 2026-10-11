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

sealed class TrackedPeer
{
    public TrackedPeer(DesktopPeer peer, long seenAt)
    {
        Peer = peer;
        SeenAt = seenAt;
    }

    public DesktopPeer Peer { get; }
    public long SeenAt { get; set; }
    public int Failures { get; set; }
    public int Wave { get; set; }
}

internal sealed class DesktopPeerTable
{
    readonly object gate = new();
    readonly Dictionary<string, TrackedPeer> peers = new(StringComparer.OrdinalIgnoreCase);
    readonly Dictionary<string, long> removedAt = new(StringComparer.OrdinalIgnoreCase);

    public int Wave { get; private set; }

    public void Advance() => Wave++;

    public void Allow(string serviceName)
    {
        if (string.IsNullOrWhiteSpace(serviceName))
        {
            return;
        }

        lock (gate)
        {
            removedAt.Remove(serviceName);
            var label = InstanceLabel(serviceName);
            if (label.Length == 0 || label.Contains("_nexusrd", StringComparison.OrdinalIgnoreCase) || label.Contains("_udp", StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            foreach (var name in removedAt.Keys.Where(name => string.Equals(InstanceLabel(name), label, StringComparison.OrdinalIgnoreCase)).ToArray())
            {
                removedAt.Remove(name);
            }
        }
    }

    public bool WasRemoved(string serviceName)
    {
        if (string.IsNullOrWhiteSpace(serviceName))
        {
            return false;
        }

        lock (gate)
        {
            if (removedAt.ContainsKey(serviceName))
            {
                return true;
            }

            var label = InstanceLabel(serviceName);
            if (label.Length == 0 || label.Contains("_nexusrd", StringComparison.OrdinalIgnoreCase) || label.Contains("_udp", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            return removedAt.Keys.Any(name => string.Equals(InstanceLabel(name), label, StringComparison.OrdinalIgnoreCase));
        }
    }

    public bool Forget(Guid id, long now)
    {
        lock (gate)
        {
            var changed = false;
            foreach (var entry in peers.ToArray())
            {
                if (entry.Value.Peer.Id != id)
                {
                    continue;
                }

                removedAt[entry.Key] = now;
                peers.Remove(entry.Key);
                changed = true;
            }

            return changed;
        }
    }

    public bool Retain(IReadOnlyCollection<string> live, long now)
    {
        lock (gate)
        {
            var changed = false;
            foreach (var entry in peers.ToArray())
            {
                if (Listed(entry.Key, live))
                {
                    continue;
                }

                removedAt[entry.Key] = now;
                peers.Remove(entry.Key);
                changed = true;
            }

            return changed;
        }
    }

    static bool Listed(string serviceName, IReadOnlyCollection<string> live)
    {
        foreach (var name in live)
        {
            if (string.Equals(serviceName, name, StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }

            var left = InstanceLabel(serviceName);
            var right = InstanceLabel(name);
            if (left.Length == 0 || left.Contains("_nexusrd", StringComparison.OrdinalIgnoreCase) || left.Contains("_udp", StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }

            if (string.Equals(left, right, StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
        }

        return false;
    }

    public void Touch(string serviceName, long now)
    {
        lock (gate)
        {
            if (peers.TryGetValue(serviceName, out var tracked))
            {
                tracked.SeenAt = now;
                tracked.Failures = 0;
                tracked.Wave = Wave;
            }
        }
    }

    public bool Upsert(string serviceName, DesktopPeer peer, long started, long now, int wave = 0)
    {
        if (string.IsNullOrWhiteSpace(serviceName))
        {
            return false;
        }

        lock (gate)
        {
            if (removedAt.TryGetValue(serviceName, out var removed) && started <= removed)
            {
                return false;
            }

            removedAt.Remove(serviceName);
            var seenWave = peers.TryGetValue(serviceName, out var current) ? Math.Max(current.Wave, wave) : wave;
            peers[serviceName] = new TrackedPeer(peer, now) { Wave = seenWave };
            return true;
        }
    }

    public bool NoteFailure(string serviceName)
    {
        if (string.IsNullOrWhiteSpace(serviceName))
        {
            return false;
        }

        lock (gate)
        {
            if (!peers.TryGetValue(serviceName, out var tracked))
            {
                return false;
            }

            tracked.Failures++;
            if (tracked.Failures < 2)
            {
                return false;
            }

            peers.Remove(serviceName);
            return true;
        }
    }

    public bool Miss(string serviceName, long started, long now)
    {
        if (string.IsNullOrWhiteSpace(serviceName))
        {
            return false;
        }

        lock (gate)
        {
            if (!peers.TryGetValue(serviceName, out var tracked) || tracked.SeenAt > started)
            {
                return false;
            }

            removedAt[serviceName] = now;
            return peers.Remove(serviceName);
        }
    }

    public bool Remove(string serviceName, long now)
    {
        if (string.IsNullOrWhiteSpace(serviceName))
        {
            return false;
        }

        lock (gate)
        {
            removedAt[serviceName] = now;
            return peers.Remove(serviceName);
        }
    }

    public bool DropStale()
    {
        lock (gate)
        {
            var stale = peers.Where(entry => entry.Value.Wave != Wave).Select(entry => entry.Key).ToArray();
            foreach (var name in stale)
            {
                peers.Remove(name);
            }

            return stale.Length > 0;
        }
    }

    public bool Dismiss(long now)
    {
        lock (gate)
        {
            var stale = peers.Where(entry => entry.Value.Wave != Wave).Select(entry => entry.Key).ToArray();
            foreach (var name in stale)
            {
                removedAt[name] = now;
                peers.Remove(name);
            }

            return stale.Length > 0;
        }
    }

    public bool RemoveLoose(string token, long now)
    {
        if (string.IsNullOrWhiteSpace(token))
        {
            return false;
        }

        var label = InstanceLabel(token);
        var changed = Remove(token, now);
        if (label.Length == 0 || label.Contains("_nexusrd", StringComparison.OrdinalIgnoreCase) || label.Contains("_udp", StringComparison.OrdinalIgnoreCase))
        {
            return changed;
        }

        lock (gate)
        {
            foreach (var entry in peers.ToArray())
            {
                if (string.Equals(InstanceLabel(entry.Key), label, StringComparison.OrdinalIgnoreCase) || string.Equals(entry.Value.Peer.Name, label, StringComparison.OrdinalIgnoreCase))
                {
                    removedAt[entry.Key] = now;
                    peers.Remove(entry.Key);
                    changed = true;
                }
            }
        }

        return changed;
    }

    static string InstanceLabel(string value)
    {
        var cut = value.IndexOf("._", StringComparison.Ordinal);
        return (cut > 0 ? value[..cut] : value).Trim().TrimEnd('.');
    }

    public bool Expire(long now, long maxAge)
    {
        lock (gate)
        {
            var stale = peers.Where(entry => now - entry.Value.SeenAt > maxAge).Select(entry => entry.Key).ToArray();
            foreach (var name in stale)
            {
                peers.Remove(name);
            }

            return stale.Length > 0;
        }
    }

    public void ForgetRemovals(long now, long maxAge)
    {
        lock (gate)
        {
            foreach (var name in removedAt.Where(entry => now - entry.Value > maxAge).Select(entry => entry.Key).ToArray())
            {
                removedAt.Remove(name);
            }
        }
    }

    public string? ServiceName(Guid id)
    {
        lock (gate)
        {
            foreach (var entry in peers)
            {
                if (entry.Value.Peer.Id == id)
                {
                    return entry.Key;
                }
            }
        }

        return null;
    }

    public string[] Names()
    {
        lock (gate)
        {
            return peers.Keys.ToArray();
        }
    }

    public DesktopPeer[] Snapshot()
    {
        lock (gate)
        {
            return peers.Values.Select(entry => entry.Peer).OrderBy(peer => peer.Name, StringComparer.OrdinalIgnoreCase).ToArray();
        }
    }

    public void Clear()
    {
        lock (gate)
        {
            peers.Clear();
            removedAt.Clear();
        }
    }
}

public sealed class DesktopBrowser : IDisposable
{
    readonly DesktopPeerTable table = new();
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
    long dropAt;
    long nextSweep;

    public DesktopBrowser()
    {
        browseCallback = OnBrowse;
        resolveCallback = OnResolve;
    }

    public Guid? SelfId { get; set; }
    public event Action<IReadOnlyList<DesktopPeer>>? PeersChanged;
    public event Action<string, long>? ServiceGone;
    public event Action<string, long>? ServiceFound;

    public void RefreshSeen() => BeginSweep();

    public void Forget(Guid id)
    {
        lock (table)
        {
            closedGeneration = generation;
        }

        if (table.Forget(id, Environment.TickCount64))
        {
            Publish();
        }
    }

    public string? ServiceName(Guid id) => table.ServiceName(id);

    public void Keep(Guid id)
    {
        var serviceName = table.ServiceName(id);
        if (!string.IsNullOrWhiteSpace(serviceName))
        {
            table.Touch(serviceName, Environment.TickCount64);
        }
    }

    public void Watch(string serviceName) => Resolve(serviceName, true);

    public void Start()
    {
        Stop();
        if (!browseHandle.IsAllocated)
        {
            browseHandle = GCHandle.Alloc(browseCallback);
        }
        generation = 1;
        queryName = Marshal.StringToHGlobalUni("_nexusrd._udp.local");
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
        table.Advance();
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

        ReleaseRetired();
        table.Clear();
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
        if (status is not (0 or 9506) || record == IntPtr.Zero || context.ToInt64() != Volatile.Read(ref generation))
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
            // A malformed record is ignored. The next browse callback refreshes the list.
        }
    }

    void Read(IntPtr record, bool accept)
    {
        var type = (ushort)Marshal.ReadInt16(record, 16);
        var removed = (Marshal.ReadInt32(record, 20) & 0x4) != 0;
        var owner = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 8)) ?? "";
        if (type == 12)
        {
            var target = Marshal.PtrToStringUni(Marshal.ReadIntPtr(record, 32)) ?? owner;
            var now = Environment.TickCount64;
            if (removed)
            {
                table.RemoveLoose(target, now);
                if (!string.Equals(owner, target, StringComparison.OrdinalIgnoreCase))
                {
                    table.RemoveLoose(owner, now);
                }
            }
            else if (accept)
            {
                table.Allow(target);
                table.Touch(target, now);
                Resolve(target, false);
            }
        }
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
            lock (table)
            {
                if (dropAt != 0 && now >= dropAt)
                {
                    dropAt = 0;
                    closedGeneration = generation;
                    nextSweep = now + 5000;
                    dropped = table.Dismiss(now);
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
            // A refresh failure leaves the current list in place until the next tick.
        }
    }

    void BeginSweep()
    {
        if (Volatile.Read(ref alive) == 0)
        {
            return;
        }

        var sweep = Interlocked.Increment(ref generation);
        table.Advance();
        lock (table)
        {
            dropAt = Environment.TickCount64 + 2000;
            closedGeneration = 0;
        }

        RestartBrowse(sweep);
    }

    void RestartBrowse(int sweep)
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
        queryName = Marshal.StringToHGlobalUni("_nexusrd._udp.local");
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

    void Resolve(string instanceName, bool watch)
    {
        if (string.IsNullOrWhiteSpace(instanceName) || Volatile.Read(ref alive) == 0)
        {
            return;
        }

        var state = new ResolveState { Callback = resolveCallback, InstanceName = instanceName, Started = Environment.TickCount64, Watch = watch, Wave = table.Wave };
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
        public string InstanceName = "";
        public long Started;
        public bool Watch;
        public int Wave;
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
                if (state?.Watch == true && !string.IsNullOrWhiteSpace(state.InstanceName))
                {
                    ServiceGone?.Invoke(state.InstanceName, state.Started);
                }

                return;
            }

            var peer = ReadInstance(instance);
            if (Volatile.Read(ref alive) == 0 || peer is null || (SelfId is Guid self && peer.Id == self))
            {
                return;
            }

            if (state?.Watch == true && !string.IsNullOrWhiteSpace(state.InstanceName))
            {
                ServiceFound?.Invoke(state.InstanceName, state.Started);
            }

            if (table.Upsert(state?.InstanceName ?? "", peer, state?.Started ?? 0, Environment.TickCount64, state?.Wave ?? 0))
            {
                Publish();
            }
        }
        catch (Exception)
        {
            // A bad resolve result is ignored. The next browse or refresh tries again.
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
        try
        {
            PeersChanged?.Invoke(table.Snapshot());
        }
        catch (Exception)
        {
            // The UI updates from the next browse callback.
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
