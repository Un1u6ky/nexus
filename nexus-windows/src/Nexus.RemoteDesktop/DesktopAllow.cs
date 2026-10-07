using System.Net;

namespace Nexus.RemoteDesktop;

sealed class DesktopAllow
{
    readonly object gate = new();
    readonly HashSet<Guid> ids = new();
    readonly HashSet<string> addresses = new();
    readonly string path;

    public DesktopAllow()
    {
        var directory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus");
        path = Path.Combine(directory, "desktop-allow.txt");
        Load();
    }

    public bool Known(Guid? id, IPAddress address)
    {
        lock (gate)
        {
            if (id is Guid known && ids.Contains(known))
            {
                return true;
            }

            return addresses.Contains(address.ToString());
        }
    }

    public void Remember(Guid? id, IPAddress address)
    {
        var changed = false;
        lock (gate)
        {
            if (addresses.Add(address.ToString()))
            {
                changed = true;
            }

            if (id is Guid known && ids.Add(known))
            {
                changed = true;
            }

            if (changed)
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
            if (text.StartsWith("id ", StringComparison.Ordinal) && Guid.TryParse(text[3..], out var id))
            {
                ids.Add(id);
            }
            else if (text.StartsWith("ip ", StringComparison.Ordinal) && IPAddress.TryParse(text[3..], out var address))
            {
                addresses.Add(address.ToString());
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

        foreach (var address in addresses)
        {
            lines.Add($"ip {address}");
        }

        File.WriteAllLines(path, lines);
    }
}
