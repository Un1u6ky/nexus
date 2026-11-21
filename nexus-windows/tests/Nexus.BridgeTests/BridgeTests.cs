using System.Collections.Concurrent;
using Nexus;
using Xunit;

namespace Nexus.BridgeTests;

public class BridgeTests
{
    [Fact]
    public void CoreStartsDiscoversAndTrusts()
    {
        var root = Path.Combine(Path.GetTempPath(), "nexus-bridge-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        var server = Client(root, "server");
        var client = Client(root, "client");
        var seen = new ConcurrentBag<NexusEvent>();
        server.Event += seen.Add;
        client.Event += seen.Add;
        try
        {
            var port = server.Start();
            Assert.NotEqual(0, port);
            Assert.NotEqual(0, client.Start());
            var serverId = server.Identity();
            var clientId = client.Identity();
            Assert.NotEqual(serverId.Id, clientId.Id);

            client.NoteNearby(serverId.Id, "server", "test", "");
            var nearby = client.Devices().Single(device => device.Id == serverId.Id);
            Assert.True(nearby.Bluetooth);
            Assert.Equal("", nearby.Host);
            // A Bluetooth sight alone claims no features: they are known once a session has run.
            Assert.Empty(nearby.Capabilities);

            var bad = Assert.Throws<NexusException>(() => client.Connect("", 1));
            Assert.Equal(4, bad.Status);
            Assert.DoesNotContain("panic", bad.UserMessage, StringComparison.OrdinalIgnoreCase);

            var peer = client.Connect("127.0.0.1", port);
            Assert.Equal(serverId.Id, peer);
            Wait(() => client.Devices().Any(device => device.Id == serverId.Id && device.Trust == NexusTrust.Trusted));
            var listed = client.Devices().Single(device => device.Id == serverId.Id);
            Assert.Equal("", listed.Host);
            Assert.False(listed.Lan);
            Assert.True(listed.Bluetooth);
            Assert.Contains("file-transfer", listed.Capabilities);
            Assert.Equal(NexusTrust.Trusted, listed.Trust);
            Assert.True(listed.Online);
            Assert.Contains(client.Trusted(), row => row.Id == serverId.Id && row.Trust == NexusTrust.Trusted);
            Assert.Contains(seen, ev => ev is NexusEvent.DeviceFound);

            client.Rename("client-renamed");
            Assert.Equal(clientId.Id, client.Identity().Id);
            Assert.Equal("client-renamed", client.Identity().Name);

            client.Block(serverId.Id);
            Assert.Contains(client.Trusted(), row => row.Id == serverId.Id && row.Trust == NexusTrust.Blocked);
            client.RemoveTrust(serverId.Id);
            Assert.DoesNotContain(client.Trusted(), row => row.Id == serverId.Id);

            client.Stop();
            server.Stop();
        }
        finally
        {
            client.Dispose();
            server.Dispose();
            try
            {
                Directory.Delete(root, true);
            }
            catch (IOException)
            {
            }
        }
    }

    /// The screen and pointer key goes only to a device the core trusts with the key it paired with (NX-004):
    /// the window's list also held blocked devices, and a blocked laptop kept getting the key.
    [Fact]
    public void TheScreenKeyGoesOnlyToATrustedDevice()
    {
        var root = Path.Combine(Path.GetTempPath(), "nexus-bridge-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        var host = Client(root, "host");
        var viewer = Client(root, "viewer");
        var stranger = Client(root, "stranger");
        try
        {
            var port = host.Start();
            viewer.Start();
            var viewerId = viewer.Identity().Id;
            Assert.Throws<NexusException>(() => host.AgreeTrusted(viewerId, viewer.PublicKey()));
            viewer.Connect("127.0.0.1", port);
            Wait(() => host.Trusted().Any(row => row.Id == viewerId && row.Trust == NexusTrust.Trusted));
            var key = host.AgreeTrusted(viewerId, viewer.PublicKey());
            Assert.Equal(viewer.Agree(host.PublicKey()), key);
            Assert.Throws<NexusException>(() => host.AgreeTrusted(viewerId, stranger.PublicKey()));
            var hostId = host.Identity().Id;
            Wait(() => viewer.Trusted().Any(row => row.Id == hostId && row.Trust == NexusTrust.Trusted));
            var context = new byte[] { 1, 2, 3, 4 };
            var session = host.UdpKey(viewerId, context);
            Assert.Equal(viewer.UdpKey(hostId, context), session);
            Assert.NotEqual(session, host.UdpKey(viewerId, new byte[] { 5 }));
            Assert.NotEqual(key, session);
            host.Block(viewerId);
            Assert.Throws<NexusException>(() => host.UdpKey(viewerId, context));
            Assert.Throws<NexusException>(() => host.AgreeTrusted(viewerId, viewer.PublicKey()));
            Assert.Throws<NexusException>(() => host.AgreeDevice(viewerId));
            host.Stop();
            viewer.Stop();
        }
        finally
        {
            stranger.Dispose();
            viewer.Dispose();
            host.Dispose();
            try
            {
                Directory.Delete(root, true);
            }
            catch (IOException)
            {
            }
        }
    }

    static NexusClient Client(string root, string name)
    {
        var data = Path.Combine(root, name);
        var save = Path.Combine(data, "in");
        Directory.CreateDirectory(save);
        return new NexusClient(data, name, save, true, true, true);
    }

    static void Wait(Func<bool> ready)
    {
        var until = DateTime.UtcNow.AddSeconds(8);
        while (DateTime.UtcNow < until)
        {
            if (ready())
            {
                return;
            }

            Thread.Sleep(20);
        }

        Assert.Fail("timed out");
    }
}
