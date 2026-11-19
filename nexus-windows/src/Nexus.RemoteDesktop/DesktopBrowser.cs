using System.Net;
using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

public sealed class DesktopPeer
{
    public required Guid Id { get; init; }
    public required string Name { get; init; }
    public required string Host { get; init; }
    public required ushort Port { get; init; }
    /// "display" when the computer offers itself for a virtual display. Empty for a shared screen.
    public string Mode { get; init; } = "";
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
            if (!peers.TryGetValue(serviceName, out var tracked))
            {
                var label = InstanceLabel(serviceName);
                tracked = peers.FirstOrDefault(entry => string.Equals(InstanceLabel(entry.Key), label, StringComparison.OrdinalIgnoreCase) || string.Equals(entry.Value.Peer.Name, label, StringComparison.OrdinalIgnoreCase)).Value;
            }

            if (tracked is null)
            {
                return;
            }

            tracked.SeenAt = now;
            tracked.Failures = 0;
            tracked.Wave = Wave;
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

    /// True when this name is already listed with the same address and details.
    public bool Same(string serviceName, DesktopPeer peer)
    {
        lock (gate)
        {
            return peers.TryGetValue(serviceName, out var tracked)
                && tracked.Peer.Id == peer.Id
                && tracked.Peer.Name == peer.Name
                && tracked.Peer.Host == peer.Host
                && tracked.Peer.Port == peer.Port
                && tracked.Peer.Mode == peer.Mode;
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

    internal static string InstanceLabel(string value)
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

    /// Names that have not been touched for longer than age.
    public string[] Quiet(long now, long age)
    {
        lock (gate)
        {
            return peers.Where(entry => now - entry.Value.SeenAt > age).Select(entry => entry.Key).ToArray();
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
    // A computer that the browse has not named again for this long is asked once more.
    const long RecheckAfter = 8_000;
    // A computer that stayed quiet this long leaves the list.
    const long MaxQuiet = 20_000;
    // A name the browse reported that is not in the list is asked again this often, and given up after a while.
    const long RetryAfter = 30_000;
    const long GiveUpAfter = 600_000;

    readonly DesktopPeerTable table = new();
    readonly BrowseCallback browseCallback;
    readonly ResolveCallback resolveCallback;
    readonly object startGate = new();
    readonly object retireGate = new();
    readonly HashSet<string> resolving = new(StringComparer.OrdinalIgnoreCase);
    readonly Dictionary<string, Wanted> wanted = new(StringComparer.OrdinalIgnoreCase);
    GCHandle browseHandle;
    IntPtr request;
    IntPtr queryName;
    IntPtr cancel;
    Timer? refreshTimer;
    int alive;
    int sweeping;
    bool started;

    public DesktopBrowser()
    {
        browseCallback = OnBrowse;
        resolveCallback = OnResolve;
    }

    public Guid? SelfId { get; set; }
    /// Turns a rotating announced id into a trusted computer's id.
    public Func<Guid, Guid>? ResolvePresence { get; set; }
    public event Action<IReadOnlyList<DesktopPeer>>? PeersChanged;
    public event Action<string, long>? ServiceGone;
    public event Action<string, long>? ServiceFound;

    internal DesktopPeerTable Table => table;

    public void RefreshSeen() => Publish();

    public void Forget(Guid id)
    {
        var serviceName = table.ServiceName(id);
        if (!string.IsNullOrWhiteSpace(serviceName))
        {
            Unwant(serviceName);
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

    /// Opens the one browse. It stays open until Stop: the system reports computers that come and go through it.
    public void Start()
    {
        lock (startGate)
        {
            Interlocked.Exchange(ref alive, 1);
            if (!started)
            {
                browseHandle = GCHandle.Alloc(browseCallback);
                queryName = Marshal.StringToHGlobalUni("_nexusrd._udp.local");
                cancel = NewCancel();
                request = Marshal.AllocHGlobal(32);
                Marshal.WriteInt32(request, 0, 1);
                Marshal.WriteInt32(request, 4, 0);
                Marshal.WriteIntPtr(request, 8, queryName);
                Marshal.WriteIntPtr(request, 16, Marshal.GetFunctionPointerForDelegate(browseCallback));
                Marshal.WriteIntPtr(request, 24, IntPtr.Zero);
                var status = DnsServiceBrowse(request, cancel);
                if (status != 0 && status != 9506)
                {
                    // The browse never started, so the system holds none of this.
                    Interlocked.Exchange(ref alive, 0);
                    FreeBrowse(request, queryName, cancel, browseHandle);
                    request = IntPtr.Zero;
                    queryName = IntPtr.Zero;
                    cancel = IntPtr.Zero;
                    browseHandle = default;
                    return;
                }

                started = true;
                refreshTimer = new Timer(_ => DropQuiet(), null, TimeSpan.FromSeconds(4), TimeSpan.FromSeconds(4));
                return;
            }
        }

        Publish();
    }

    /// Cancels the one browse, once. Its callback may still be running, so its memory is freed later.
    public void Stop()
    {
        IntPtr oldRequest;
        IntPtr oldName;
        IntPtr oldCancel;
        GCHandle oldHandle;
        lock (startGate)
        {
            Interlocked.Exchange(ref alive, 0);
            refreshTimer?.Dispose();
            refreshTimer = null;
            if (!started)
            {
                return;
            }

            started = false;
            oldRequest = request;
            oldName = queryName;
            oldCancel = cancel;
            oldHandle = browseHandle;
            request = IntPtr.Zero;
            queryName = IntPtr.Zero;
            cancel = IntPtr.Zero;
            browseHandle = default;
        }

        try
        {
            DnsServiceBrowseCancel(oldCancel);
        }
        catch (Exception)
        {
        }

        _ = Task.Delay(TimeSpan.FromSeconds(30)).ContinueWith(_ => FreeBrowse(oldRequest, oldName, oldCancel, oldHandle));
    }

    static void FreeBrowse(IntPtr request, IntPtr queryName, IntPtr cancel, GCHandle handle)
    {
        Marshal.FreeHGlobal(request);
        Marshal.FreeHGlobal(queryName);
        Marshal.FreeHGlobal(cancel);
        if (handle.IsAllocated)
        {
            handle.Free();
        }
    }

    // The timer never touches the browse. It drops computers that went quiet and asks about a quiet name once.
    void DropQuiet()
    {
        if (Volatile.Read(ref alive) == 0 || Interlocked.Exchange(ref sweeping, 1) == 1)
        {
            return;
        }

        try
        {
            foreach (var name in Sweep(Environment.TickCount64))
            {
                if (Volatile.Read(ref alive) == 0)
                {
                    return;
                }

                Resolve(name, false);
            }
        }
        catch (Exception)
        {
            // The next tick tries again.
        }
        finally
        {
            Volatile.Write(ref sweeping, 0);
        }
    }

    /// Drops the computers that stayed quiet for too long and returns the names to ask about again.
    /// It makes no system call.
    internal string[] Sweep(long now)
    {
        var changed = table.Expire(now, MaxQuiet);
        var recheck = new List<string>(table.Quiet(now, RecheckAfter));
        var listed = new HashSet<string>(table.Names(), StringComparer.OrdinalIgnoreCase);
        lock (retireGate)
        {
            foreach (var entry in wanted.ToArray())
            {
                if (listed.Contains(entry.Key))
                {
                    entry.Value.Since = now;
                    entry.Value.Tried = now;
                }
                else if (now - entry.Value.Since > GiveUpAfter)
                {
                    wanted.Remove(entry.Key);
                }
                else if (now - entry.Value.Tried >= RetryAfter)
                {
                    entry.Value.Tried = now;
                    recheck.Add(entry.Key);
                }
            }
        }

        if (changed)
        {
            Publish();
        }

        return recheck.ToArray();
    }

    internal void Want(string serviceName, long now)
    {
        lock (retireGate)
        {
            if (wanted.TryGetValue(serviceName, out var known))
            {
                known.Since = now;
            }
            else
            {
                wanted[serviceName] = new Wanted { Since = now, Tried = now };
            }
        }
    }

    void Unwant(string token)
    {
        var label = DesktopPeerTable.InstanceLabel(token);
        lock (retireGate)
        {
            foreach (var name in wanted.Keys.ToArray())
            {
                if (string.Equals(name, token, StringComparison.OrdinalIgnoreCase)
                    || (label.Length > 0 && string.Equals(DesktopPeerTable.InstanceLabel(name), label, StringComparison.OrdinalIgnoreCase)))
                {
                    wanted.Remove(name);
                }
            }
        }
    }

    public void Dispose() => Stop();

    void OnBrowse(int status, IntPtr context, IntPtr record)
    {
        try
        {
            if (status is not (0 or 9506) || record == IntPtr.Zero || Volatile.Read(ref alive) == 0)
            {
                return;
            }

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
        finally
        {
            // The record list belongs to the callback.
            if (record != IntPtr.Zero)
            {
                try
                {
                    DnsRecordListFree(record, 1);
                }
                catch (Exception)
                {
                }
            }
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
            var now = Environment.TickCount64;
            if (removed)
            {
                // A resolve that is still running keeps its name in resolving until its callback runs.
                table.RemoveLoose(target, now);
                Unwant(target);
                if (!string.Equals(owner, target, StringComparison.OrdinalIgnoreCase))
                {
                    table.RemoveLoose(owner, now);
                    Unwant(owner);
                }
            }
            else
            {
                table.Allow(target);
                table.Touch(target, now);
                Want(target, now);
                Resolve(target, false);
            }
        }
    }

    void Resolve(string instanceName, bool watch)
    {
        if (string.IsNullOrWhiteSpace(instanceName))
        {
            return;
        }

        lock (retireGate)
        {
            if (!resolving.Add(instanceName))
            {
                return;
            }
        }

        var state = new ResolveState { Callback = resolveCallback, InstanceName = instanceName, Started = Environment.TickCount64, Watch = watch };
        state.Name = Marshal.StringToHGlobalUni(instanceName);
        state.Request = Marshal.AllocHGlobal(32);
        state.Handle = GCHandle.Alloc(state);
        Marshal.WriteInt32(state.Request, 0, 1);
        Marshal.WriteInt32(state.Request, 4, 0);
        Marshal.WriteIntPtr(state.Request, 8, state.Name);
        Marshal.WriteIntPtr(state.Request, 16, Marshal.GetFunctionPointerForDelegate(state.Callback));
        Marshal.WriteIntPtr(state.Request, 24, GCHandle.ToIntPtr(state.Handle));
        state.Cancel = NewCancel();
        var status = DnsServiceResolve(state.Request, state.Cancel);
        if (status != 0 && status != 9506)
        {
            lock (retireGate)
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


    sealed class Wanted
    {
        public long Since;
        public long Tried;
    }

    sealed class ResolveState
    {
        public ResolveCallback? Callback;
        public string InstanceName = "";
        public long Started;
        public bool Watch;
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
                var handle = GCHandle.FromIntPtr(context);
                state = handle.Target as ResolveState;
            }

            if (status != 0 || instance == IntPtr.Zero)
            {
                if (state is not null)
                {
                    lock (retireGate)
                    {
                        resolving.Remove(state.InstanceName);
                    }
                }

                if (state?.Watch == true && !string.IsNullOrWhiteSpace(state.InstanceName))
                {
                    ServiceGone?.Invoke(state.InstanceName, state.Started);
                }

                return;
            }

            var peer = ReadInstance(instance);
            if (peer is not null && ResolvePresence is { } resolve)
            {
                peer = new DesktopPeer { Id = resolve(peer.Id), Name = peer.Name, Host = peer.Host, Port = peer.Port, Mode = peer.Mode };
            }

            if (Volatile.Read(ref alive) == 0 || peer is null || (SelfId is Guid self && peer.Id == self))
            {
                if (state is not null)
                {
                    lock (retireGate)
                    {
                        resolving.Remove(state.InstanceName);
                        if (peer is not null)
                        {
                            // This computer's own screen is never listed, so it is not asked about again.
                            wanted.Remove(state.InstanceName);
                        }
                    }
                }

                return;
            }

            if (state?.Watch == true && !string.IsNullOrWhiteSpace(state.InstanceName))
            {
                ServiceFound?.Invoke(state.InstanceName, state.Started);
            }

            if (state is not null)
            {
                lock (retireGate)
                {
                    resolving.Remove(state.InstanceName);
                }
            }

            // A computer that answered a recheck with nothing new is only marked as seen: the window is not drawn again.
            var same = table.Same(state?.InstanceName ?? "", peer);
            if (table.Upsert(state?.InstanceName ?? "", peer, state?.Started ?? 0, Environment.TickCount64) && !same)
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
            // The resolved instance belongs to the callback.
            if (instance != IntPtr.Zero)
            {
                try
                {
                    DnsServiceFreeInstance(instance);
                }
                catch (Exception)
                {
                }
            }

            if (state is not null)
            {
                Retire(state);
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
        var mode = "";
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
            else if (key == "mode")
            {
                mode = value;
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
        return new DesktopPeer { Id = id, Name = name, Host = host, Port = port, Mode = mode };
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

    [DllImport("dnsapi.dll", CharSet = CharSet.Unicode)]
    static extern int DnsServiceBrowse(IntPtr request, IntPtr cancel);

    [DllImport("dnsapi.dll")]
    static extern int DnsServiceBrowseCancel(IntPtr cancel);

    [DllImport("dnsapi.dll")]
    static extern int DnsServiceResolve(IntPtr request, IntPtr cancel);

    [DllImport("dnsapi.dll")]
    static extern void DnsServiceFreeInstance(IntPtr instance);

    [DllImport("dnsapi.dll")]
    static extern void DnsRecordListFree(IntPtr record, int freeType);
}
