using NearbyDrop.Protocol;

namespace NearbyDrop.FileTransfer;

public static class FilenameSanitizer
{
    private static readonly HashSet<string> Reserved = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    };

    public static string? Sanitize(string raw)
    {
        if (raw.Contains('/') || raw.Contains('\\') || raw.Contains(':') || raw.Contains('\0'))
        {
            return null;
        }

        foreach (var scalar in raw)
        {
            if (scalar < 0x20 || scalar == 0x7F)
            {
                return null;
            }
        }

        var trimmed = raw.Trim();
        if (trimmed.Length == 0 || trimmed is "." or "..")
        {
            return null;
        }

        var name = trimmed;
        while (name.EndsWith('.') || name.EndsWith(' '))
        {
            name = name[..^1];
        }

        if (name.Length == 0 || name is "." or ".." || System.Text.Encoding.UTF8.GetByteCount(name) > 255)
        {
            return null;
        }

        var stem = Path.GetFileNameWithoutExtension(name);
        if (Reserved.Contains(stem))
        {
            return null;
        }

        return name;
    }

    public static string Destination(string directory, string filename)
    {
        var safe = Sanitize(filename) ?? throw NearbyException.InvalidFilename();
        var root = Path.GetFullPath(directory);
        var candidate = Path.GetFullPath(Path.Combine(root, safe));
        if (File.Exists(candidate))
        {
            var stem = Path.GetFileNameWithoutExtension(safe);
            var extension = Path.GetExtension(safe);
            var index = 2;
            while (true)
            {
                var next = extension.Length == 0 ? $"{stem} ({index})" : $"{stem} ({index}){extension}";
                candidate = Path.GetFullPath(Path.Combine(root, next));
                if (!File.Exists(candidate))
                {
                    break;
                }

                index++;
                if (index > 10_000)
                {
                    throw NearbyException.FileSystem("Could not choose a filename");
                }
            }
        }

        var prefix = root.EndsWith(Path.DirectorySeparatorChar) ? root : root + Path.DirectorySeparatorChar;
        if (!candidate.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
        {
            throw NearbyException.InvalidFilename();
        }

        return candidate;
    }
}
