using System.Runtime.InteropServices;
using Nexus.Protocol;

namespace Nexus.Presence;

public static class PresenceRule
{
    /// Five minutes without a key or a mouse move count as idle.
    public static readonly TimeSpan IdleAfter = TimeSpan.FromMinutes(5);

    public static string State(bool locked, TimeSpan idle)
    {
        if (locked)
        {
            return PresenceKind.Locked;
        }

        return idle >= IdleAfter ? PresenceKind.Idle : PresenceKind.Active;
    }

    /// A device heard from gets this computer's state back when it was not told in the last half minute. Two
    /// computers that both answer stop after one round: the answer finds the state just sent.
    public static readonly TimeSpan AnswerAfter = TimeSpan.FromSeconds(30);

    public static bool Answers(DateTimeOffset? lastSent, DateTimeOffset now) =>
        lastSent is not { } sent || now - sent >= AnswerAfter;
}

/// Watches whether someone is at this PC: active, idle for five minutes, or locked.
public sealed class PresenceMonitor : IDisposable
{
    Timer? timer;

    public string State { get; private set; } = PresenceKind.Active;
    public ulong Since { get; private set; } = FeatureWire.Now();
    /// Called on a worker thread when the state changes.
    public event Action<PresenceState>? Changed;

    public PresenceState Current => new() { State = State, Since = Since };

    /// Time since the last key press or mouse move on this PC.
    public static TimeSpan Idle
    {
        get
        {
            var info = new LastInput { Size = (uint)Marshal.SizeOf<LastInput>() };
            if (!GetLastInputInfo(ref info))
            {
                return TimeSpan.Zero;
            }

            var since = unchecked((uint)Environment.TickCount - info.Time);
            return TimeSpan.FromMilliseconds(since);
        }
    }

    /// Whether the session shows the lock screen now.
    public static bool IsLocked => SessionLockFlag == 0;

    /// Whether Windows confirmed that the active session is unlocked.
    public static bool IsUnlocked => SessionLockFlag == 1;

    static int? SessionLockFlag
    {
        get
        {
            if (!WTSQuerySessionInformation(IntPtr.Zero, -1, 25, out var buffer, out var bytes) || buffer == IntPtr.Zero)
            {
                return null;
            }

            try
            {
                // WTSINFOEX: Level, then WTSINFOEX_LEVEL1 at offset 8 (it holds 64-bit times).
                // In level 1 the SessionFlags field follows SessionId and SessionState.
                return bytes >= 20 && Marshal.ReadInt32(buffer) == 1 ? Marshal.ReadInt32(buffer, 16) : null;
            }
            finally
            {
                WTSFreeMemory(buffer);
            }
        }
    }

    public void Start()
    {
        timer ??= new Timer(_ => Evaluate(), null, TimeSpan.Zero, TimeSpan.FromSeconds(2));
    }

    void Evaluate()
    {
        var next = PresenceRule.State(IsLocked, Idle);
        if (next == State)
        {
            return;
        }

        State = next;
        Since = FeatureWire.Now();
        Changed?.Invoke(Current);
    }

    public void Dispose()
    {
        timer?.Dispose();
        timer = null;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct LastInput
    {
        public uint Size;
        public uint Time;
    }

    [DllImport("user32.dll")]
    static extern bool GetLastInputInfo(ref LastInput info);

    [DllImport("wtsapi32.dll", CharSet = CharSet.Unicode, EntryPoint = "WTSQuerySessionInformationW")]
    static extern bool WTSQuerySessionInformation(IntPtr server, int session, int infoClass, out IntPtr buffer, out int bytes);

    [DllImport("wtsapi32.dll")]
    static extern void WTSFreeMemory(IntPtr memory);
}

/// What the other trusted devices last said about themselves.
public sealed class PresenceBook
{
    readonly Dictionary<Guid, PresenceState> states = new();

    public void Receive(string json, Guid from)
    {
        if (FeatureWire.Decode<PresenceState>(json) is { } state && PresenceKind.Label(state.State).Length > 0)
        {
            states[from] = state;
        }
    }

    public string? Label(Guid id) => states.TryGetValue(id, out var state) ? PresenceKind.Label(state.State) : null;
}

/// When to lock this PC because the chosen phone went away, as Dynamic Lock does: the phone's Bluetooth
/// signal is gone or weak for a while, and nobody has used the PC for half a minute.
public sealed record AwayRule
{
    /// A signal weaker than this counts as far. Close by is about -50 to -70 dBm.
    public double FarRssi { get; init; } = -85;
    /// Lock when the signal stayed far this long.
    public TimeSpan FarFor { get; init; } = TimeSpan.FromSeconds(25);
    /// Lock when the phone was not heard at all for this long.
    public TimeSpan GoneAfter { get; init; } = TimeSpan.FromSeconds(45);
    /// Never lock while someone is using the PC.
    public TimeSpan IdleAtLeast { get; init; } = TimeSpan.FromSeconds(30);
    /// A signal older than this is no longer shown, and the next one starts the average anew.
    public TimeSpan SignalFresh { get; init; } = TimeSpan.FromSeconds(10);
}

/// Follows one phone's signal and says when the PC should lock. It locks once, then waits until the phone
/// is heard again, so a phone that stays away does not lock the PC again right after you unlock it.
public sealed class AwayWatch
{
    DateTimeOffset? farSince;
    DateTimeOffset? signalAt;
    bool armed;

    public AwayRule Rule { get; init; } = new();
    public DateTimeOffset? LastHeard { get; private set; }
    /// The averaged signal, also an old one; SignalAt says whether it is still worth showing.
    public double? Signal { get; private set; }

    /// The averaged signal while it was heard within SignalFresh, else null.
    public double? SignalAt(DateTimeOffset now) =>
        signalAt is DateTimeOffset at && now - at <= Rule.SignalFresh ? Signal : null;

    /// The phone's advertisement was heard this strong, in dBm.
    public void Heard(int rssi, DateTimeOffset now)
    {
        double value = rssi;
        // After a pause the old average says nothing about where the phone is now, so it starts again.
        Signal = SignalAt(now) is double old ? old * 0.7 + value * 0.3 : value;
        signalAt = now;
        LastHeard = now;
        armed = true;
        if (Signal < Rule.FarRssi)
        {
            farSince ??= now;
        }
        else
        {
            farSince = null;
        }
    }

    /// The phone is connected some other way (an iPhone over ANCS or classic Bluetooth): it is near, but its signal is not known.
    public void Connected(DateTimeOffset now)
    {
        LastHeard = now;
        armed = true;
    }

    public bool ShouldLock(DateTimeOffset now, TimeSpan idle, bool locked)
    {
        if (!armed || locked || idle < Rule.IdleAtLeast)
        {
            return false;
        }

        var gone = LastHeard is DateTimeOffset heard && now - heard >= Rule.GoneAfter;
        var far = farSince is DateTimeOffset start && now - start >= Rule.FarFor;
        return gone || far;
    }

    public void Locked()
    {
        armed = false;
        farSince = null;
        Signal = null;
        signalAt = null;
    }

    public void Reset()
    {
        armed = false;
        farSince = null;
        Signal = null;
        signalAt = null;
        LastHeard = null;
    }
}
