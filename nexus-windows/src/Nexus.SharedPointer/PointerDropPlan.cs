namespace Nexus.SharedPointer;

/// What the receiving computer does with files dragged in from another computer.
/// The pointer packets and the files travel on different channels, so either may come first.
public sealed class PointerDropPlan
{
    public abstract record Action
    {
        /// Start a system drag with these files under the cursor.
        public sealed record Start(string[] Paths) : Action;

        /// The button came up over the target app: finish the drag there.
        public sealed record Drop : Action;

        /// The pointer went back before the drop: end the drag without dropping.
        public sealed record Cancel : Action;

        /// The button came up before the files arrived: keep them in the save folder.
        public sealed record Save(string[] Paths) : Action;
    }

    enum Phase
    {
        Idle,
        Held,
        Dragging,
        ReleasedEarly,
    }

    public const long EarlyLimitMs = 5000;

    Phase phase;
    Guid peer;
    Guid earlyPeer;
    string[]? earlyPaths;
    long earlyAt;

    public bool Dragging => phase == Phase.Dragging;

    /// The computer a drag is held or running for, if any.
    public Guid? Peer => phase is Phase.Held or Phase.Dragging ? peer : null;

    /// The pointer came in from from with the left button held over dragged files.
    public Action? Held(Guid from, long nowMs)
    {
        if (earlyPaths is { } paths && earlyPeer == from && nowMs - earlyAt <= EarlyLimitMs)
        {
            earlyPaths = null;
            phase = Phase.Dragging;
            peer = from;
            return new Action.Start(paths);
        }

        earlyPaths = null;
        phase = Phase.Held;
        peer = from;
        return null;
    }

    /// The dragged files from from are stored and can be handed to a drop.
    public Action? Ready(Guid from, string[] paths, long nowMs)
    {
        if (paths.Length == 0)
        {
            return null;
        }

        switch (phase)
        {
            case Phase.Held when peer == from:
                phase = Phase.Dragging;
                return new Action.Start(paths);
            case Phase.ReleasedEarly when peer == from:
                phase = Phase.Idle;
                return new Action.Save(paths);
            case Phase.Idle:
                earlyPeer = from;
                earlyPaths = paths;
                earlyAt = nowMs;
                return null;
            default:
                return null;
        }
    }

    /// The left button came up on from's side.
    public Action? Released(Guid from)
    {
        switch (phase)
        {
            case Phase.Dragging when peer == from:
                phase = Phase.Idle;
                return new Action.Drop();
            case Phase.Held when peer == from:
                phase = Phase.ReleasedEarly;
                return null;
            default:
                return null;
        }
    }

    /// The pointer went back to from.
    public Action? Left(Guid from)
    {
        switch (phase)
        {
            case Phase.Dragging when peer == from:
                phase = Phase.Idle;
                return new Action.Cancel();
            case Phase.Held when peer == from:
                phase = Phase.Idle;
                return null;
            default:
                return null;
        }
    }
}
