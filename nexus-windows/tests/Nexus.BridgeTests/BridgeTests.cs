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
