namespace Nexus.SharedPointer;

/// Where the other computer stands next to this screen. Automatic lets the pointer leave by either side;
/// Left or Right lets it leave only by that side, so the other edge stays a plain screen edge.
public enum PointerSide
{
    Automatic,
    Left,
    Right,
}

public static class PointerSides
{
    /// True when the pointer may cross to the other computer by the left edge (<paramref name="leftEdge"/>) or the right one.
    public static bool Allows(this PointerSide side, bool leftEdge) => side switch
    {
        PointerSide.Left => leftEdge,
        PointerSide.Right => !leftEdge,
        _ => true,
    };

    /// The stored form, kept between runs.
    public static string Wire(this PointerSide side) => side switch
    {
        PointerSide.Left => "left",
        PointerSide.Right => "right",
        _ => "automatic",
    };

    public static PointerSide Parse(string? text) => text?.Trim() switch
    {
        "left" => PointerSide.Left,
        "right" => PointerSide.Right,
        _ => PointerSide.Automatic,
    };

    /// The side as the other computer sees it: this one on its left is it on this one's right.
    public static PointerSide Mirrored(this PointerSide side) => side switch
    {
        PointerSide.Left => PointerSide.Right,
        PointerSide.Right => PointerSide.Left,
        _ => PointerSide.Automatic,
    };
}

/// Where the other computer stands, with when the person chose it (seconds since 1970, 0 before anyone chose),
/// so the two computers agree. Each sends its choice to the computer the pointer goes to in its presence message,
/// even while the shared pointer is off; the later one wins on both, mirrored.
public readonly record struct PointerPlace(PointerSide Side, uint Stamp)
{
    /// The other computer keeps this one on <paramref name="side"/>, chosen at <paramref name="stamp"/>. A later choice than ours is taken, mirrored.
    public PointerPlace? Heard(PointerSide side, uint stamp) => stamp > Stamp ? new PointerPlace(side.Mirrored(), stamp) : null;

    public static uint Now() => (uint)Math.Clamp(DateTimeOffset.UtcNow.ToUnixTimeSeconds(), 0, uint.MaxValue);
}
