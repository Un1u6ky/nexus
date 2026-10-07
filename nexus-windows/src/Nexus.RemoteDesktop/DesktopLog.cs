namespace Nexus.RemoteDesktop;

static class DesktopLog
{
    static readonly object gate = new();
    static readonly string path = Path.Combine(AppContext.BaseDirectory, "desktop-hevc.log");
    static string last = "";
    static long lastTicks;

    public static void Reset()
    {
        lock (gate)
        {
            last = "";
            lastTicks = 0;
            File.WriteAllText(path, "");
        }
    }

    public static void Write(string line)
    {
        var now = Environment.TickCount64;
        lock (gate)
        {
            if (line == last && now - lastTicks < 1000)
            {
                return;
            }

            last = line;
            lastTicks = now;
            File.AppendAllText(path, $"{DateTime.Now:HH:mm:ss.fff} {line}{Environment.NewLine}");
        }
    }
}
