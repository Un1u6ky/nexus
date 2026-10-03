namespace NearbyDrop.Logging;

public enum LogCategory
{
    Discovery,
    Pairing,
    Transport,
    Transfer,
    Error,
}

public static class LogCategoryNames
{
    public static string Label(this LogCategory category) => category switch
    {
        LogCategory.Discovery => "DISCOVERY",
        LogCategory.Pairing => "PAIRING",
        LogCategory.Transport => "TRANSPORT",
        LogCategory.Transfer => "TRANSFER",
        LogCategory.Error => "ERROR",
        _ => "ERROR",
    };
}

public sealed class AppLog
{
    public static readonly AppLog Shared = new();
    private readonly object gate = new();
    private readonly List<string> lines = new();
    private const int Limit = 400;

    public bool IsVerbose { get; set; }
    public Action<string>? OnAppend { get; set; }

    public void Log(LogCategory category, string message, bool verbose = false)
    {
        if (verbose && !IsVerbose)
        {
            return;
        }

        var line = $"[{category.Label()}] {message}";
        Action<string>? handler;
        lock (gate)
        {
            lines.Add(line);
            if (lines.Count > Limit)
            {
                lines.RemoveRange(0, lines.Count - Limit);
            }

            handler = OnAppend;
        }

        handler?.Invoke(line);
    }

    public IReadOnlyList<string> Snapshot()
    {
        lock (gate)
        {
            return lines.ToArray();
        }
    }

    public void Clear()
    {
        lock (gate)
        {
            lines.Clear();
        }
    }
}

public static class NdLog
{
    public static void Write(LogCategory category, string message, bool verbose = false) =>
        AppLog.Shared.Log(category, message, verbose);
}
