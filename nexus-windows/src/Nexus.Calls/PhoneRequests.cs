using System.Text.Json;
using Nexus.Protocol;

namespace Nexus.Calls;

/// One instance per feature and paired phone. Never match an answer across devices.
public abstract class PhoneRequests
{
    sealed record Pending(Action<string> Failure, string? Kind);

    readonly Dictionary<string, Pending> pending = new();
    public Action<string>? Send { get; set; }
    public Action<TimeSpan, Action>? After { get; set; } = (delay, action) => _ = Task.Delay(delay).ContinueWith(_ => action());
    public string? Status { get; protected set; }
    public event Action? Changed;
    public int Revision { get; private set; }

    protected void Notify()
    {
        Revision++;
        Changed?.Invoke();
    }

    protected void Request(string id, object message, Action<string> failure) => Request(id, message, failure, null);

    protected void Request(string id, object message, Action<string> failure, string? kind)
    {
        pending[id] = new Pending(failure, kind);
        After?.Invoke(TimeSpan.FromSeconds(15), () => Fail(id, "The phone did not respond."));
        Send?.Invoke(FeatureWire.Encode(message));
        Notify();
    }

    protected string? RequestKind(string? id) => id != null && pending.TryGetValue(id, out var item) ? item.Kind : null;

    protected bool Complete(string? id) => id != null && pending.Remove(id);

    protected void CancelPending() => pending.Clear();

    protected void Fail(string? id, string reason)
    {
        if (id != null && pending.Remove(id, out var item))
        {
            item.Failure(reason);
            Notify();
        }
    }

    public virtual void Disconnect()
    {
        foreach (var id in pending.Keys.ToArray())
        {
            Fail(id, "The phone did not respond.");
        }
    }

    protected static string Reason(string? reason) => reason switch
    {
        "permission" => "Grant permission on the phone.",
        "disabled" => "Sharing is off on the phone.",
        "unavailable" => "This action is unavailable on the phone.",
        _ => "The phone could not complete the request.",
    };

    protected static T Read<T>(string? file) where T : class, new()
    {
        try
        {
            if (file != null && File.Exists(file))
            {
                return JsonSerializer.Deserialize<T>(File.ReadAllText(file)) ?? new();
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or NotSupportedException)
        {
        }

        return new();
    }

    protected void Save<T>(string? file, T data)
    {
        if (file == null)
        {
            return;
        }

        try
        {
            var folder = Path.GetDirectoryName(file);
            if (!string.IsNullOrEmpty(folder))
            {
                Directory.CreateDirectory(folder);
            }

            File.WriteAllText(file + ".tmp", JsonSerializer.Serialize(data));
            File.Move(file + ".tmp", file, true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            Status = "Could not save the local copy.";
        }
    }

    public static void Delete(string file)
    {
        foreach (var path in new[] { file, file + ".tmp" })
        {
            try
            {
                File.Delete(path);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
            }
        }
    }
}
