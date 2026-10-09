using System.Collections.Concurrent;

namespace Nexus.RemoteDesktop;

static class DesktopLog
{
    const int Limit = 4096;
    static readonly BlockingCollection<string> pending = new(Limit);

    static DesktopLog()
    {
        var thread = new Thread(Drain)
        {
            IsBackground = true,
            Name = "nexus-desktop-log",
        };
        thread.Start();
    }

    public static void Line(string role, string name, string rest)
    {
        pending.TryAdd($"{DateTime.UtcNow:HH:mm:ss.fff} {role} {name} {rest}");
    }

    static void Drain()
    {
        StreamWriter? writer = null;
        foreach (var line in pending.GetConsumingEnumerable())
        {
            try
            {
                writer ??= new StreamWriter(Path.Combine(AppContext.BaseDirectory, "desktop.log"), append: true)
                {
                    AutoFlush = true,
                };
                writer.WriteLine(line);
            }
            catch (Exception)
            {
                try
                {
                    writer?.Dispose();
                }
                catch (Exception)
                {
                }

                writer = null;
            }
        }
    }
}
