namespace Nexus.FindDevice;

// Times are monotonic milliseconds. A partial burst must not cost a whole cycle.
public sealed class ScanSchedule
{
    public static readonly TimeSpan Burst = TimeSpan.FromSeconds(4);
    long? lastComplete;
    long linuxUntil;

    public void HeardLinux(long now) => Interlocked.Exchange(ref linuxUntil, now + 90_000);

    public bool Due(long now, bool searching) =>
        searching || lastComplete is null ||
        now - lastComplete.Value >= (now < Interlocked.Read(ref linuxUntil) ? 8_000 : 20_000);

    public void Finish(long started, bool uninterrupted) =>
        lastComplete = uninterrupted ? started : null;
}
