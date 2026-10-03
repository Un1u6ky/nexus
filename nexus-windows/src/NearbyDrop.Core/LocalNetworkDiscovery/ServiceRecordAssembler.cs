namespace NearbyDrop.LocalNetworkDiscovery;

public readonly record struct ServiceRecord(
    ushort Type,
    bool Removed,
    string Owner,
    string? Pointer,
    string? Target,
    int Port,
    string? Address,
    IReadOnlyList<string>? Text);

public sealed class ServiceRecordAssembler
{
    private readonly Dictionary<string, Partial> services = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, string> addresses = new(StringComparer.OrdinalIgnoreCase);

    public IReadOnlyList<DiscoveredService> Observe(ServiceRecord record)
    {
        if (record.Removed)
        {
            return Array.Empty<DiscoveredService>();
        }

        if (record.Type == 1 && !string.IsNullOrWhiteSpace(record.Address))
        {
            addresses[Normalize(record.Owner)] = record.Address;
            return services.Values
                .Where(service => string.Equals(Normalize(service.HostName), Normalize(record.Owner), StringComparison.OrdinalIgnoreCase))
                .Select(Complete)
                .Where(service => service is not null)
                .Cast<DiscoveredService>()
                .ToArray();
        }

        var name = InstanceName(record);
        if (string.IsNullOrWhiteSpace(name))
        {
            return Array.Empty<DiscoveredService>();
        }

        if (!services.TryGetValue(name, out var service))
        {
            service = new Partial { InstanceName = name };
            services[name] = service;
        }

        if (record.Type == 33)
        {
            if (!string.IsNullOrWhiteSpace(record.Target))
            {
                service.HostName = record.Target;
            }

            if (record.Port > 0)
            {
                service.Port = record.Port;
            }
        }
        else if (record.Type == 16 && record.Text is not null)
        {
            foreach (var item in record.Text)
            {
                var split = item.Split('=', 2);
                if (split.Length == 2 && split[0].Length > 0)
                {
                    service.Text[split[0]] = split[1];
                }
            }
        }

        var completed = Complete(service);
        return completed is null ? Array.Empty<DiscoveredService>() : new[] { completed };
    }

    public string? Remove(ServiceRecord record)
    {
        if (!record.Removed)
        {
            return null;
        }

        var name = record.Type == 12 ? record.Pointer : record.Owner;
        if (string.IsNullOrWhiteSpace(name))
        {
            return null;
        }

        return services.Remove(name) ? name : null;
    }

    private DiscoveredService? Complete(Partial service)
    {
        if (service.Port <= 0 && service.Text.TryGetValue("port", out var textPort) && int.TryParse(textPort, out var parsed))
        {
            service.Port = parsed;
        }

        if (service.Port <= 0 || service.Text.Count == 0)
        {
            return null;
        }

        string? address = null;
        if (!string.IsNullOrWhiteSpace(service.HostName))
        {
            addresses.TryGetValue(Normalize(service.HostName), out address);
        }

        var host = address ?? service.HostName.TrimEnd('.');
        if (string.IsNullOrWhiteSpace(host))
        {
            return null;
        }

        return new DiscoveredService
        {
            InstanceName = service.InstanceName,
            Host = host,
            Port = service.Port,
            Text = new Dictionary<string, string>(service.Text, StringComparer.Ordinal),
            Address = address,
        };
    }

    private static string? InstanceName(ServiceRecord record)
    {
        if (record.Type == 12)
        {
            return record.Pointer;
        }

        if (record.Type is 33 or 16)
        {
            return record.Owner;
        }

        return null;
    }

    private static string Normalize(string name) => name.Trim().TrimEnd('.');

    private sealed class Partial
    {
        public required string InstanceName { get; init; }
        public string HostName { get; set; } = "";
        public int Port { get; set; }
        public Dictionary<string, string> Text { get; } = new(StringComparer.Ordinal);
    }
}
