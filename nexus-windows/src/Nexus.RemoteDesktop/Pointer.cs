namespace Nexus.RemoteDesktop;

public readonly record struct DesktopPoint(double X, double Y);

public readonly record struct DesktopRect(double X, double Y, double Width, double Height);

public static class DesktopPointer
{
    public static (ushort X, ushort Y) FramePosition(double viewX, double viewY, double viewWidth, double viewHeight, int frameWidth, int frameHeight)
    {
        if (viewWidth <= 0 || viewHeight <= 0 || frameWidth <= 0 || frameHeight <= 0)
        {
            return (0, 0);
        }

        var nx = Math.Min(Math.Max(viewX / viewWidth, 0), 1);
        var ny = Math.Min(Math.Max(viewY / viewHeight, 0), 1);
        var x = Math.Min((int)(nx * frameWidth), frameWidth - 1);
        var y = Math.Min((int)(ny * frameHeight), frameHeight - 1);
        return ((ushort)Math.Clamp(x, 0, ushort.MaxValue), (ushort)Math.Clamp(y, 0, ushort.MaxValue));
    }

    public static DesktopPoint DisplayPosition(ushort frameX, ushort frameY, int frameWidth, int frameHeight, DesktopRect display)
    {
        if (frameWidth <= 0 || frameHeight <= 0 || display.Width <= 0 || display.Height <= 0)
        {
            return new DesktopPoint(display.X, display.Y);
        }

        var nx = Math.Min(Math.Max(frameX / (double)frameWidth, 0), 1);
        var ny = Math.Min(Math.Max(frameY / (double)frameHeight, 0), 1);
        return new DesktopPoint(display.X + nx * display.Width, display.Y + ny * display.Height);
    }
}
