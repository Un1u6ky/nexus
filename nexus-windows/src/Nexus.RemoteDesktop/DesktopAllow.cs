namespace Nexus.RemoteDesktop;

sealed class DesktopAllow
{
    readonly object gate = new();
    readonly HashSet<Guid> ids = new();
    readonly string path;

    public DesktopAllow()
        : this(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "desktop-allow.txt"))
    {
    }

    internal DesktopAllow(string file)
    {
        path = file;
        Load();
    }

    /// A viewer the person allowed once, by its device id. An address alone is no longer enough: another device can
    /// take that address on the network, and the old file kept addresses of devices removed long ago.
    public bool Known(Guid? id)
    {
        lock (gate)
        {
            return id is Guid known && ids.Contains(known);
        }
    }

    public void Remember(Guid? id)
    {
        lock (gate)
        {
            if (id is Guid known && ids.Add(known))
            {
                Save();
            }
        }
    }

    /// Forgets every viewer that is not in `trusted`: a removed or blocked device asks again, and is refused.
    public void KeepOnly(IReadOnlyCollection<Guid> trusted)
    {
        lock (gate)
        {
            if (ids.RemoveWhere(id => !trusted.Contains(id)) > 0)
            {
                Save();
            }
        }
    }

    void Load()
    {
        if (!File.Exists(path))
        {
            return;
        }

        foreach (var line in File.ReadAllLines(path))
        {
            var text = line.Trim();
            // Lines "ip <address>" from older builds are ignored.
            if (text.StartsWith("id ", StringComparison.Ordinal) && Guid.TryParse(text[3..], out var id))
            {
                ids.Add(id);
            }
        }
    }

    void Save()
    {
        var directory = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }

        var lines = new List<string>();
        foreach (var id in ids)
        {
            lines.Add($"id {id:D}");
        }

        File.WriteAllLines(path, lines);
    }
}
