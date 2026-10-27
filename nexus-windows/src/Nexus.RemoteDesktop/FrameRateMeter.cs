namespace Nexus.RemoteDesktop;

public struct FrameRateMeter
{
    long windowStart;
    int frames;
    bool started;

    public int? Advance(long nowMs)
    {
        frames++;
        if (!started)
        {
            started = true;
            windowStart = nowMs;
            return null;
        }

        var elapsed = nowMs - windowStart;
        if (elapsed < 1000)
        {
            return null;
        }

        var fps = (int)Math.Round(frames * 1000.0 / elapsed);
        frames = 0;
        windowStart = nowMs;
        return fps;
    }
}
