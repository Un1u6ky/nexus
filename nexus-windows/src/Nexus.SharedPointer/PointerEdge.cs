namespace Nexus.SharedPointer;

public readonly record struct PointerSpot(bool Remote, int X, int Y);

public abstract record PointerCross
{
    public sealed record Local(PointerSpot Spot) : PointerCross;
    public sealed record Entered(PointerSpot Spot) : PointerCross;
    public sealed record Remote(PointerSpot Spot) : PointerCross;
    public sealed record Returned(PointerSpot Spot) : PointerCross;
}

public static class PointerEdge
{
    public static PointerCross Step(
        PointerSpot spot,
        int dx,
        int dy,
        int localWidth,
        int localHeight,
        int remoteWidth,
        int remoteHeight,
        bool homeRight = false)
    {
        int kind = 0;
        int remote = 0;
        int x = 0;
        int y = 0;
        var status = PointerNative.Step(spot.Remote ? 1 : 0, spot.X, spot.Y, dx, dy, localWidth, localHeight, remoteWidth, remoteHeight, homeRight ? 1 : 0, ref kind, ref remote, ref x, ref y);
        var landed = new PointerSpot(remote != 0, x, y);
        if (status != 0)
        {
            return new PointerCross.Local(spot);
        }

        return kind switch
        {
            1 => new PointerCross.Entered(landed),
            2 => new PointerCross.Remote(landed),
            3 => new PointerCross.Returned(landed),
            _ => new PointerCross.Local(landed),
        };
    }
}
