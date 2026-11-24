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
}
