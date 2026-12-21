namespace Nexus.RemoteDesktop;

public sealed class DesktopComputer
{
    public required Guid Id { get; init; }
    public required string Name { get; init; }
    public string Host { get; init; } = "";
    public bool Online { get; init; }
    public bool Phone { get; init; }
    public bool Tablet { get; init; }
}

public static class DesktopTarget
{
    public const ushort Port = 47623;

    public static bool AdmitsWithoutPrompt(bool known, bool mobile, bool tablet, bool virtualDisplay) =>
        virtualDisplay ? known || mobile : tablet || (!mobile && known);

    /// The file session already ranks a local address ahead of a mesh address.
    /// mDNS is only the fallback when that session has not named a host yet.
    public static string? Choose(string? sessionHost, string? mdnsHost, bool online, bool computer)
    {
        if (!online || !computer)
        {
            return null;
        }

        var session = Preferred(sessionHost);
        if (session is not null)
        {
            return session;
        }

        return Preferred(mdnsHost);
    }

    static string? Preferred(string? text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return null;
        }

        var parts = text.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        foreach (var part in parts)
        {
            if (Ipv4(part) && !Mesh(part))
            {
                return part;
            }
        }

        foreach (var part in parts)
        {
            if (Ipv4(part))
            {
                return part;
            }
        }

        return null;
    }

    internal static bool Ipv4(string host)
    {
        var octets = host.Split('.');
        if (octets.Length != 4)
        {
            return false;
        }

        foreach (var octet in octets)
        {
            if (!byte.TryParse(octet, out var value) || value.ToString() != octet)
            {
                return false;
            }
        }

        return true;
    }

    static bool Mesh(string host)
    {
        var octets = host.Split('.');
        if (octets.Length != 4 || !byte.TryParse(octets[0], out var first) || first != 100 || !byte.TryParse(octets[1], out var second))
        {
            return false;
        }

        return second is >= 64 and <= 127;
    }

    /// A computer is listed only while it is advertising the screen and is already trusted. The trusted list supplies the name.
    public static List<DesktopPeer> Visible(IReadOnlyList<DesktopPeer> discovered, IReadOnlyList<DesktopComputer> computers)
    {
        var listed = new List<DesktopPeer>();
        foreach (var peer in discovered)
        {
            var computer = computers.FirstOrDefault(item => item.Id == peer.Id);
            if (computer is null || computer.Phone)
            {
                continue;
            }

            var name = string.IsNullOrWhiteSpace(computer.Name) ? peer.Name : computer.Name;
            var host = peer.Host;
            if (computer.Online)
            {
                host = Choose(computer.Host, peer.Host, true, true) ?? peer.Host;
            }

            listed.Add(new DesktopPeer
            {
                Id = peer.Id,
                Name = name,
                Host = host,
                Port = peer.Port == 0 ? Port : peer.Port,
                Mode = peer.Mode,
            });
        }

        listed.Sort((left, right) => string.Compare(left.Name, right.Name, StringComparison.OrdinalIgnoreCase));
        return listed;
    }
}

/// The viewer's screen for a virtual display, fitted to 4K and to even numbers for the encoder.
public static class DisplaySize
{
    public const int MaxWidth = 3840;
    public const int MaxHeight = 2160;

    public static (int Width, int Height) Fit(int width, int height)
    {
        if (width <= 0 || height <= 0)
        {
            return (1920, 1080);
        }

        var scale = Math.Min(1.0, Math.Min(MaxWidth / (double)width, MaxHeight / (double)height));
        var fittedWidth = Math.Max(640, (int)Math.Round(width * scale) & ~1);
        var fittedHeight = Math.Max(480, (int)Math.Round(height * scale) & ~1);
        return (fittedWidth, fittedHeight);
    }
}

public readonly record struct DesktopDisplay(int X, int Y, int Width, int Height, bool Primary, string Name)
{
    public static DesktopDisplay Choose(IReadOnlyList<DesktopDisplay> displays, int index)
    {
        if (displays.Count == 0)
        {
            return new DesktopDisplay(0, 0, 0, 0, true, DesktopText.MonitorName(1, true));
        }

        if ((uint)index < (uint)displays.Count)
        {
            return displays[index];
        }

        foreach (var display in displays)
        {
            if (display.Primary)
            {
                return display;
            }
        }

        return displays[0];
    }
}

public readonly record struct DesktopResolution(int Width, int Height, string Label)
{
    /// Sizes that fit the selected screen. The largest is that screen, capped at 3840×2160.
    /// A 16:10 panel uses 1280×800, 1920×1200 and 2560×1600. A 16:9 screen uses 720p, 1080p, 2K and 4K.
    public static DesktopResolution[] Choices(int width, int height)
    {
        if (width < 2 || height < 2)
        {
            return Array.Empty<DesktopResolution>();
        }

        var screen = Capped(width, height);
        var longSide = Math.Max(screen.Width, screen.Height);
        var shortSide = Math.Min(screen.Width, screen.Height);
        var aspect = longSide / (double)Math.Max(shortSide, 1);
        var sizes = new List<(int Width, int Height)>();
        if (Math.Abs(aspect - 1.6) / 1.6 <= 0.08)
        {
            sizes.AddRange(Standard(new[] { (1280, 800), (1920, 1200), (2560, 1600), (3840, 2400) }, screen));
        }
        else if (Math.Abs(aspect - (16.0 / 9.0)) / (16.0 / 9.0) <= 0.08)
        {
            sizes.AddRange(Standard(new[] { (1280, 720), (1920, 1080), (2560, 1440), (3840, 2160) }, screen));
        }
        else
        {
            var sawMinimum = false;
            foreach (var step in new[] { 1280, 1920, 2560, 3840 })
            {
                if (step >= longSide)
                {
                    continue;
                }

                var size = Fitted(step, screen.Width, screen.Height);
                if (Math.Min(size.Width, size.Height) >= 720 && size.Width <= screen.Width && size.Height <= screen.Height)
                {
                    sizes.Add(size);
                    if (step == 1280)
                    {
                        sawMinimum = true;
                    }
                }
            }

            if (!sawMinimum && shortSide >= 720)
            {
                var floorLong = Math.Max(2, (int)Math.Round(720.0 * longSide / shortSide) & ~1);
                if (floorLong < longSide)
                {
                    var size = Fitted(floorLong, screen.Width, screen.Height);
                    if (Math.Min(size.Width, size.Height) >= 720)
                    {
                        sizes.Add(size);
                    }
                }
            }
        }

        sizes.Add((screen.Width, screen.Height));
        var unique = new List<(int Width, int Height)>();
        foreach (var size in sizes)
        {
            if (!unique.Exists(item => item.Width == size.Width && item.Height == size.Height))
            {
                unique.Add(size);
            }
        }

        unique.Sort((left, right) => (left.Width * left.Height).CompareTo(right.Width * right.Height));
        var choices = new DesktopResolution[unique.Count];
        for (var index = 0; index < unique.Count; index++)
        {
            var size = unique[index];
            choices[index] = new DesktopResolution(size.Width, size.Height, LabelFor(size.Width, size.Height));
        }

        return choices;
    }

    public static DesktopResolution Choose(IReadOnlyList<DesktopResolution> choices, int width, int height)
    {
        foreach (var choice in choices)
        {
            if (choice.Width == width && choice.Height == height)
            {
                return choice;
            }
        }

        return choices.Count == 0 ? new DesktopResolution(0, 0, "") : choices[choices.Count - 1];
    }

    static (int Width, int Height) Capped(int width, int height)
    {
        var scale = Math.Min(1.0, Math.Min(3840.0 / Math.Max(width, 1), 2160.0 / Math.Max(height, 1)));
        return (
            Math.Max(2, (int)Math.Round(width * scale) & ~1),
            Math.Max(2, (int)Math.Round(height * scale) & ~1));
    }

    static List<(int Width, int Height)> Standard((int Width, int Height)[] presets, (int Width, int Height) screen)
    {
        var landscape = screen.Width >= screen.Height;
        var sizes = new List<(int Width, int Height)>();
        foreach (var preset in presets)
        {
            var width = landscape ? preset.Width : preset.Height;
            var height = landscape ? preset.Height : preset.Width;
            if (width <= screen.Width && height <= screen.Height && Math.Min(width, height) >= 720)
            {
                sizes.Add((width, height));
            }
        }

        return sizes;
    }

    static (int Width, int Height) Fitted(int longSide, int screenWidth, int screenHeight)
    {
        if (screenWidth >= screenHeight)
        {
            var fittedWidth = Math.Max(2, longSide & ~1);
            var fittedHeight = Math.Max(2, (int)Math.Round(fittedWidth * (double)screenHeight / screenWidth) & ~1);
            return (fittedWidth, fittedHeight);
        }

        var height = Math.Max(2, longSide & ~1);
        var width = Math.Max(2, (int)Math.Round(height * (double)screenWidth / screenHeight) & ~1);
        return (width, height);
    }

    static string LabelFor(int width, int height)
    {
        var tier = Math.Max(width, height) switch
        {
            1280 => "720p",
            1920 => "1080p",
            2560 => "2K",
            3840 => "4K",
            _ => Math.Min(width, height) == 720 ? "720p" : null,
        };
        return tier is null ? width + "×" + height : tier + " · " + width + "×" + height;
    }
}
