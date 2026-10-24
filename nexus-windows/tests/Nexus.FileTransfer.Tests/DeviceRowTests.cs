using System.Collections.ObjectModel;
using Nexus.DeviceDiscovery;
using Nexus.Pairing;
using Nexus.Protocol;
using Xunit;

namespace Nexus.FileTransfer.Tests;

public class DeviceRowTests
{
    [Fact]
    public void ANewAddressDoesNotRemoveTheRow()
    {
        var id = Guid.NewGuid();
        var row = Sample(id, "192.168.1.10");
        var rows = new ObservableCollection<NearbyDevice> { row };
        DeviceRows.Apply(rows, new[] { Sample(id, "100.64.1.8") });
        Assert.Same(row, Assert.Single(rows));
        Assert.Equal("100.64.1.8", row.Lan?.Host);
    }

    [Fact]
    public void AShortGapKeepsTheDeviceOnTheList()
    {
        var id = Guid.NewGuid();
        var held = new Dictionary<Guid, (NearbyDevice Device, DateTimeOffset Seen)>();
        var now = DateTimeOffset.UnixEpoch;
        var first = DeviceRows.Keep(new[] { Sample(id, "192.168.1.10") }, held, now);
        Assert.Single(first);
        var during = DeviceRows.Keep(Array.Empty<NearbyDevice>(), held, now.AddSeconds(5));
        Assert.Equal(id, Assert.Single(during).DeviceId);
        var later = DeviceRows.Keep(Array.Empty<NearbyDevice>(), held, now.Add(DeviceRows.Hold));
        Assert.Empty(later);
    }

    static NearbyDevice Sample(Guid id, string host) => new()
    {
        DeviceId = id,
        DeviceName = "Mac",
        Platform = DevicePlatform.Macos,
        ProtocolVersion = 1,
        PublicKeyX963 = Array.Empty<byte>(),
        Capabilities = new[] { Capability.FileTransfer },
        Transports = new HashSet<TransportKind> { TransportKind.LocalNetwork },
        Lan = new LanService
        {
            Name = "Mac",
            Type = "_nexus._tcp",
            Domain = "local.",
            Host = host,
            Port = 1,
        },
        Trust = TrustState.Trusted,
        LastSeen = DateTimeOffset.UnixEpoch,
        Online = true,
    };
}
