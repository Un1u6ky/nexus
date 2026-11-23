using Nexus.Pairing;
using System.Collections.ObjectModel;

namespace Nexus.DeviceDiscovery;

public static class DeviceRows
{
    public static readonly TimeSpan Hold = TimeSpan.FromSeconds(12);

    public static NearbyDevice[] Keep(IReadOnlyList<NearbyDevice> found, Dictionary<Guid, (NearbyDevice Device, DateTimeOffset Seen)> held, DateTimeOffset now)
    {
        var byId = new Dictionary<Guid, NearbyDevice>();
        foreach (var device in found)
        {
            byId[device.DeviceId] = device;
            if (device.Online)
            {
                held[device.DeviceId] = (device, now);
            }
        }

        var drop = new List<Guid>();
        foreach (var (id, entry) in held)
        {
            var present = byId.TryGetValue(id, out var current);
            if (present && current!.Online)
            {
                continue;
            }

            if (present && current!.Trust != entry.Device.Trust)
            {
                drop.Add(id);
                continue;
            }

            // A device confirmed a moment ago shows up under its own id; the row it had under its rotating id
            // goes at once instead of waiting in Waiting for the hold.
            if (!present && entry.Device.Trust == TrustState.Unknown && found.Any(device => device.Online
                && device.Trust == TrustState.Trusted
                && device.Platform == entry.Device.Platform
                && string.Equals(device.DeviceName, entry.Device.DeviceName, StringComparison.Ordinal)))
            {
                drop.Add(id);
                continue;
            }

            if (now - entry.Seen < Hold)
            {
                byId[id] = entry.Device;
            }
            else
            {
                drop.Add(id);
            }
        }

        foreach (var id in drop)
        {
            held.Remove(id);
        }

        return byId.Values.OrderBy(device => device.DeviceId).ToArray();
    }

    public static void Apply(ObservableCollection<NearbyDevice> rows, IReadOnlyList<NearbyDevice> found)
    {
        var index = 0;
        foreach (var next in found)
        {
            var existing = -1;
            for (var cursor = index; cursor < rows.Count; cursor++)
            {
                if (rows[cursor].DeviceId == next.DeviceId)
                {
                    existing = cursor;
                    break;
                }
            }

            if (existing < 0)
            {
                rows.Insert(index, next);
            }
            else
            {
                if (existing != index)
                {
                    rows.Move(existing, index);
                }

                var current = rows[index];
                if (SameRow(current, next))
                {
                    CopyAddress(current, next);
                }
                else
                {
                    rows[index] = next;
                }
            }

            index++;
        }

        while (rows.Count > found.Count)
        {
            rows.RemoveAt(rows.Count - 1);
        }
    }

    static bool SameRow(NearbyDevice current, NearbyDevice next) =>
        current.DeviceId == next.DeviceId
        && current.DeviceName == next.DeviceName
        && current.Summary == next.Summary
        && current.Trust == next.Trust
        && current.Online == next.Online;

    static void CopyAddress(NearbyDevice current, NearbyDevice next)
    {
        if (current.Lan is null || next.Lan is null)
        {
            return;
        }

        current.Lan.Host = next.Lan.Host;
        current.Lan.Port = next.Lan.Port;
    }
}
