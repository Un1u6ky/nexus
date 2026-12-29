namespace Nexus.Direct;

/// One owner for both the GATT exchange and the lifetime of the resulting group.
/// Poll is called on the UI timer. Only an explicit action can request first trust.
public sealed class DirectService(NexusClient core, Func<Guid, bool, CancellationToken, Action, Task<DirectHotspot>> prepare)
{
    readonly object gate = new();
    readonly CancellationTokenSource stop = new();
    Task worker = Task.CompletedTask;
    TaskCompletionSource<Guid>? requested;
    Guid target;
    DateTime next;
    int cursor;

    public bool Busy
    {
        get { lock (gate) return !worker.IsCompleted; }
    }

    public void Poll(IReadOnlyList<Guid> nearby)
    {
        lock (gate)
        {
            if (!worker.IsCompleted || stop.IsCancellationRequested || nearby.Count == 0 || DateTime.UtcNow < next) return;
            next = DateTime.UtcNow.AddSeconds(10);
            requested = null;
            var id = nearby[cursor++ % nearby.Count];
            worker = Task.Run(() => RunAsync(id, false, null));
        }
    }

    public Task<Guid> Request(Guid id)
    {
        lock (gate)
        {
            if (stop.IsCancellationRequested) return Task.FromResult(Guid.Empty);
            if (core.DirectActive(id)) return Task.FromResult(id);
            if (!worker.IsCompleted && requested != null)
                return target == id ? requested.Task : Task.FromResult(Guid.Empty);
            var previous = worker;
            var result = requested = new(TaskCreationOptions.RunContinuationsAsynchronously);
            target = id;
            worker = Task.Run(async () =>
            {
                while (!previous.IsCompleted)
                {
                    if (stop.IsCancellationRequested || core.Devices().Any(d => core.DirectActive(d.Id)))
                    {
                        result.TrySetResult(core.DirectActive(id) ? id : Guid.Empty);
                        await previous;
                        return;
                    }
                    await Task.Delay(200);
                }
                if (stop.IsCancellationRequested) { result.TrySetResult(Guid.Empty); return; }
                if (core.DirectActive(id)) { result.TrySetResult(id); return; }
                await RunAsync(id, true, result);
            });
            return result.Task;
        }
    }

    async Task RunAsync(Guid id, bool manual, TaskCompletionSource<Guid>? ready)
    {
        try
        {
            using var attempt = CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
            attempt.CancelAfter(TimeSpan.FromSeconds(manual ? 100 : 9));
            if (!core.Devices().Any(d => d.Id == id && d.Bluetooth && !d.Lan && d.Trust != NexusTrust.Blocked)) return;
            await using var group = await prepare(id, manual, attempt.Token,
                () => attempt.CancelAfter(TimeSpan.FromSeconds(100)));
            try
            {
                stop.Token.ThrowIfCancellationRequested();
                using var pending = stop.Token.Register(() => core.CancelDirect(group.Attempt));
                var peer = core.OpenDirect(group.Attempt, group.Address);
                ready?.TrySetResult(peer);
                try
                {
                    while (!group.Stopped.IsCompleted && core.DirectActive(peer))
                        await Task.Delay(500, stop.Token);
                }
                finally { core.CloseDirect(peer); }
            }
            finally { core.CancelDirect(group.Attempt); }
        }
        catch (Exception) { /* Discovery is best effort. The explicit request reports failure below. */ }
        finally { ready?.TrySetResult(Guid.Empty); }
    }

    public Task StopAsync()
    {
        lock (gate)
        {
            stop.Cancel();
            return worker;
        }
    }
}
