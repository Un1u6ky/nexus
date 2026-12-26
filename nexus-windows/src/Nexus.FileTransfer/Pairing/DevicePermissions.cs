using System.Text.Json;

namespace Nexus.Pairing;

/// What this PC lets one confirmed device do, set on the device's page. Everything is on until turned off,
/// so only the turned-off devices are kept. This PC checks it on its own side: a device that is off gets no
/// clipboard from here, and its clipboard, remote commands, notifications, links, and pointer are dropped here.
public sealed class DevicePermissions
{
    public enum Kind
    {
        Clipboard,
        Remote,
        Notifications,
        /// A computer's links open in the browser here; off, they go to the clipboard.
        Links,
        /// The shared pointer goes to the computer and comes from it.
        Pointer,
        Calls,
        Messages,
    }

    readonly Dictionary<Kind, HashSet<Guid>> off = new();
    readonly object gate = new();

    public bool Allows(Kind kind, Guid id)
    {
        lock (gate)
        {
            return !(off.TryGetValue(kind, out var ids) && ids.Contains(id));
        }
    }

    public void Set(Kind kind, Guid id, bool allowed)
    {
        lock (gate)
        {
            if (!off.TryGetValue(kind, out var ids))
            {
                ids = new HashSet<Guid>();
                off[kind] = ids;
            }

            if (allowed)
            {
                ids.Remove(id);
            }
            else
            {
                ids.Add(id);
            }
        }
    }

    /// A removed device starts again with everything on when it is added back.
    public void Forget(Guid id)
    {
        lock (gate)
        {
            foreach (var ids in off.Values)
            {
                ids.Remove(id);
            }
        }
    }

    static string Key(Kind kind) => kind.ToString().ToLowerInvariant();

    /// The stored form: the kind's name and the ids that are off, as on the Mac.
    public string Serialize()
    {
        lock (gate)
        {
            var stored = off
                .Where(pair => pair.Value.Count > 0)
                .ToDictionary(pair => Key(pair.Key), pair => pair.Value.Select(id => id.ToString()).Order(StringComparer.Ordinal).ToArray());
            return JsonSerializer.Serialize(stored);
        }
    }

    public static DevicePermissions Parse(string? json)
    {
        var permissions = new DevicePermissions();
        if (string.IsNullOrWhiteSpace(json))
        {
            return permissions;
        }

        try
        {
            var stored = JsonSerializer.Deserialize<Dictionary<string, string[]>>(json) ?? new();
            foreach (var (key, ids) in stored)
            {
                var kind = Enum.GetValues<Kind>().Cast<Kind?>().FirstOrDefault(item => Key(item!.Value) == key);
                if (kind is null)
                {
                    continue;
                }

                foreach (var text in ids)
                {
                    if (Guid.TryParse(text, out var id))
                    {
                        permissions.Set(kind.Value, id, false);
                    }
                }
            }
        }
        catch (JsonException)
        {
        }

        return permissions;
    }

    public static DevicePermissions Load(string path)
    {
        try
        {
            return File.Exists(path) ? Parse(File.ReadAllText(path)) : new DevicePermissions();
        }
        catch (Exception)
        {
            return new DevicePermissions();
        }
    }

    public void Save(string path)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, Serialize());
        }
        catch (Exception)
        {
        }
    }
}
