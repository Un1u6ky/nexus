namespace Nexus.RemoteDesktop;

public sealed class DesktopComputer
{
    public required Guid Id { get; init; }
    public required string Name { get; init; }
    public string Host { get; init; } = "";
    public bool Online { get; init; }
    public bool Phone { get; init; }
}

public static class DesktopTarget
{
    public const ushort Port = 47623;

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

    static bool Ipv4(string host)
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
}
