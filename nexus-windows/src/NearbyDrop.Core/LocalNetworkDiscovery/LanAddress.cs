using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace NearbyDrop.LocalNetworkDiscovery;

public static class LanAddress
{
    public static IPAddress? Select()
    {
        IPAddress? fallback = null;
        foreach (var adapter in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (adapter.OperationalStatus != OperationalStatus.Up)
            {
                continue;
            }

            if (adapter.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel)
            {
                continue;
            }

            var description = $"{adapter.Name} {adapter.Description}";
            if (IsVirtual(description))
            {
                continue;
            }

            var properties = adapter.GetIPProperties();
            var hasGateway = properties.GatewayAddresses.Any(address =>
                address.Address.AddressFamily == AddressFamily.InterNetwork
                && !IPAddress.IsLoopback(address.Address)
                && !address.Address.Equals(IPAddress.Any));
            foreach (var unicast in properties.UnicastAddresses)
            {
                if (unicast.Address.AddressFamily != AddressFamily.InterNetwork)
                {
                    continue;
                }

                if (IPAddress.IsLoopback(unicast.Address) || IsApipa(unicast.Address))
                {
                    continue;
                }

                if (hasGateway || adapter.NetworkInterfaceType is NetworkInterfaceType.Ethernet or NetworkInterfaceType.Wireless80211)
                {
                    if (hasGateway)
                    {
                        return unicast.Address;
                    }

                    fallback ??= unicast.Address;
                }
            }
        }

        return fallback;
    }

    public static uint? InterfaceIndex()
    {
        var selected = Select();
        if (selected is null)
        {
            return null;
        }

        foreach (var adapter in NetworkInterface.GetAllNetworkInterfaces())
        {
            var match = adapter.GetIPProperties().UnicastAddresses
                .Any(address => address.Address.Equals(selected));
            if (!match)
            {
                continue;
            }

            var ipv4 = adapter.GetIPProperties().GetIPv4Properties();
            return ipv4 is null ? null : (uint)ipv4.Index;
        }

        return null;
    }

    public static bool IsVirtual(string description)
    {
        var text = description.ToLowerInvariant();
        string[] markers =
        [
            "hyper-v", "wsl", "tailscale", "radmin", "vpn", "virtual", "tunnel",
            "bluetooth", "loopback", "vethernet", "wireguard", "zerotier", "hamachi",
            "happ", "sockstunnel",
        ];
        return markers.Any(text.Contains);
    }

    public static bool IsApipa(IPAddress address)
    {
        var bytes = address.GetAddressBytes();
        return bytes.Length == 4 && bytes[0] == 169 && bytes[1] == 254;
    }
}
