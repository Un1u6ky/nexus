using Nexus.LocalNetworkDiscovery;

namespace Nexus.Session;

public static class NetworkProfile
{
    public static string Describe()
    {
        var address = LanAddress.Select();
        var endpoint = address?.ToString() ?? "no LAN address";
        var category = TryCategory();
        if (category == "Public")
        {
            return $"Network profile: Public. LAN {endpoint}. Windows Firewall blocks inbound TCP until you allow Nexus. mDNS is already allowed. The firewall stays on.";
        }

        if (category is "Private" or "Domain")
        {
            return $"Network profile: {category}. LAN {endpoint}. The first inbound file transfer asks Windows Firewall for permission. The firewall stays on.";
        }

        return $"LAN {endpoint}. If a Windows Firewall prompt appears, allow Nexus. The firewall stays on.";
    }

    private static string? TryCategory()
    {
        try
        {
            var type = Type.GetTypeFromCLSID(new Guid("DCB00C01-570F-4A9B-8D69-199FDBA5723B"));
            if (type is null)
            {
                return null;
            }

            dynamic manager = Activator.CreateInstance(type)!;
            foreach (dynamic connection in manager.GetNetworkConnections())
            {
                dynamic network = connection.GetNetwork();
                int category = (int)network.GetCategory();
                return category switch
                {
                    0 => "Public",
                    1 => "Private",
                    2 => "Domain",
                    _ => null,
                };
            }
        }
        catch (Exception)
        {
            return null;
        }

        return null;
    }
}
