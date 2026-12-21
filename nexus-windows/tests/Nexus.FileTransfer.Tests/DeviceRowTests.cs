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

    [Fact]
    public void AConfirmedDeviceLeavesWaitingAtOnce()
    {
        var rotating = Guid.NewGuid();
        var own = Guid.NewGuid();
        var held = new Dictionary<Guid, (NearbyDevice Device, DateTimeOffset Seen)>();
        var now = DateTimeOffset.UnixEpoch;
        var waiting = Sample(rotating, "192.168.1.10", TrustState.Unknown);
        Assert.Single(DeviceRows.Keep(new[] { waiting }, held, now));

        // Confirmed: the core lists it under its own id, and the rotating one is gone.
        var after = DeviceRows.Keep(new[] { Sample(own, "192.168.1.10") }, held, now.AddSeconds(1));
        Assert.Equal(own, Assert.Single(after).DeviceId);

        // Another device that only drops out for a moment is still held.
        var other = Sample(Guid.NewGuid(), "192.168.1.11", TrustState.Unknown, "Other Mac");
        DeviceRows.Keep(new[] { other, Sample(own, "192.168.1.10") }, held, now.AddSeconds(2));
        Assert.Equal(2, DeviceRows.Keep(new[] { Sample(own, "192.168.1.10") }, held, now.AddSeconds(3)).Length);
    }

    [Fact]
    public void BluetoothNeedsConfirmationBeforeDirectFileTransfer()
    {
        var pending = Sample(Guid.NewGuid(), null, TrustState.Unknown);
        Assert.True(pending.CanTryDirect);
        Assert.True(Sample(Guid.NewGuid(), null, platform: DevicePlatform.Linux).CanTryDirect);
        Assert.True(Sample(Guid.NewGuid(), null, platform: DevicePlatform.Windows).CanTryDirect);
        Assert.False(Sample(Guid.NewGuid(), null, TrustState.Unknown, platform: DevicePlatform.Windows).CanTryDirect);
        Assert.False(Sample(Guid.NewGuid(), "192.168.1.1", platform: DevicePlatform.Windows).CanTryDirect);
        Assert.True(Sample(Guid.NewGuid(), null, platform: DevicePlatform.Ios).CanTryDirect);
        Assert.False(Sample(Guid.NewGuid(), null, TrustState.Unknown, platform: DevicePlatform.Ios).CanTryDirect);
        Assert.True(Sample(Guid.NewGuid(), null, platform: DevicePlatform.Android).CanTryDirect);
        Assert.False(Sample(Guid.NewGuid(), null, TrustState.Unknown, platform: DevicePlatform.Android).CanTryDirect);
        Assert.False(Sample(Guid.NewGuid(), "192.168.1.1", platform: DevicePlatform.Android).CanTryDirect);
        Assert.False(pending.CanSendFiles);
        Assert.True(Sample(Guid.NewGuid(), null).CanSendFiles);
        Assert.False(Sample(Guid.NewGuid(), null, TrustState.Blocked).CanTryDirect);
        Assert.False(Sample(Guid.NewGuid(), "192.168.1.1").CanTryDirect);
    }

    static NearbyDevice Sample(Guid id, string? host, TrustState trust = TrustState.Trusted, string name = "Mac", DevicePlatform platform = DevicePlatform.Macos) => new()
    {
        DeviceId = id,
        DeviceName = name,
        Platform = platform,
        ProtocolVersion = 1,
        PublicKeyX963 = Array.Empty<byte>(),
        Capabilities = new[] { Capability.FileTransfer },
        Transports = new HashSet<TransportKind> { host == null ? TransportKind.Bluetooth : TransportKind.LocalNetwork },
        Lan = host == null ? null : new LanService
        {
            Name = "Mac",
            Type = "_nexus._tcp",
            Domain = "local.",
            Host = host,
            Port = 1,
        },
        Trust = trust,
        LastSeen = DateTimeOffset.UnixEpoch,
        Online = true,
    };
}
