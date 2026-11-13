using Nexus.RemoteDesktop;
using Xunit;

namespace Nexus.RemoteDesktop.Tests;

/// Over Tailscale no mDNS arrives, so the viewer probes the file-session address.
public class ProbeTests
{
    [Fact]
    public void OnlyOnlineComputersWithAnAddressAreProbed()
    {
        var mesh = new DesktopComputer { Id = Guid.NewGuid(), Name = "Mac", Host = "100.64.1.8", Online = true };
        var phone = new DesktopComputer { Id = Guid.NewGuid(), Name = "Phone", Host = "100.64.1.9", Online = true, Phone = true };
        var away = new DesktopComputer { Id = Guid.NewGuid(), Name = "Away", Host = "100.64.1.10" };
        var targets = DesktopProbeMessage.Targets(new[] { mesh, phone, away });
        Assert.Single(targets);
        Assert.Equal((mesh.Id, "100.64.1.8"), targets[0]);
        var both = new DesktopComputer { Id = mesh.Id, Name = "Mac", Host = "192.168.1.10, 100.64.1.8", Online = true };
        Assert.Equal(2, DesktopProbeMessage.Targets(new[] { both }).Count);
    }

    [Fact]
    public void ProbeAndAnswerRoundTrip()
    {
        var id = Guid.NewGuid();
        var request = DesktopProbeMessage.Request(id, new byte[65]);
        Assert.Equal(101, request.Length);
        var packet = DesktopPacket.Decode(new DesktopPacket { Kind = DesktopPacketKind.Probe, Payload = request }.Encode());
        Assert.Equal(DesktopPacketKind.Probe, packet?.Kind);
        var answer = DesktopProbeMessage.Answer(DesktopProbeMessage.Reply(id, "display"));
        Assert.Equal(id, answer?.Id);
        Assert.Equal("display", answer?.Mode);
        Assert.Equal("", DesktopProbeMessage.Answer(DesktopProbeMessage.Reply(id, ""))?.Mode);
        Assert.Null(DesktopProbeMessage.Answer("short"u8.ToArray()));
        Assert.Equal(14, (int)DesktopPacketKind.Probe);
        Assert.Equal(15, (int)DesktopPacketKind.Present);
    }

    [Fact]
    public void AProbedComputerIsListedOnce()
    {
        var id = Guid.NewGuid();
        var computer = new DesktopComputer { Id = id, Name = "Mac", Host = "100.64.1.8", Online = true };
        var probed = new DesktopPeer { Id = id, Name = "", Host = "100.64.1.8", Port = DesktopTarget.Port };
        var listed = DesktopTarget.Visible(DesktopProbeMessage.Merge(Array.Empty<DesktopPeer>(), new[] { probed }), new[] { computer });
        Assert.Single(listed);
        Assert.Equal("Mac", listed[0].Name);
        Assert.Equal("100.64.1.8", listed[0].Host);
        var mdns = new DesktopPeer { Id = id, Name = "Mac", Host = "192.168.1.10", Port = DesktopTarget.Port };
        Assert.Single(DesktopProbeMessage.Merge(new[] { mdns }, new[] { probed }));
    }
}
