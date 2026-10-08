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
        int remoteHeight)
    {
        localWidth = Math.Max(localWidth, 1);
        localHeight = Math.Max(localHeight, 1);
        remoteWidth = Math.Max(remoteWidth, 1);
        remoteHeight = Math.Max(remoteHeight, 1);
        if (!spot.Remote)
        {
            var nextY = Clamp(spot.Y + dy, 0, localHeight - 1);
            var nextX = spot.X + dx;
            if (nextX >= localWidth)
            {
                return new PointerCross.Entered(new PointerSpot(
                    true,
                    Clamp(nextX - localWidth, 0, remoteWidth - 1),
                    Middle(remoteHeight)));
            }

            if (nextX < 0)
            {
                return new PointerCross.Entered(new PointerSpot(
                    true,
                    Clamp(remoteWidth + nextX, 0, remoteWidth - 1),
                    Middle(remoteHeight)));
            }

            return new PointerCross.Local(new PointerSpot(false, Clamp(nextX, 0, localWidth - 1), nextY));
        }

        var remoteY = Clamp(spot.Y + dy, 0, remoteHeight - 1);
        var remoteX = spot.X + dx;
        if (remoteX < 0)
        {
            return new PointerCross.Returned(new PointerSpot(
                false,
                Clamp(localWidth + remoteX, 0, localWidth - 1),
                Middle(localHeight)));
        }

        if (remoteX >= remoteWidth)
        {
            return new PointerCross.Returned(new PointerSpot(
                false,
                Clamp(remoteX - remoteWidth, 0, localWidth - 1),
                Middle(localHeight)));
        }

        return new PointerCross.Remote(new PointerSpot(true, Clamp(remoteX, 0, remoteWidth - 1), remoteY));
    }

    static int Clamp(int value, int low, int high) => Math.Min(Math.Max(value, low), Math.Max(low, high));

    static int Middle(int height) => Math.Max(height, 1) / 2;
}
