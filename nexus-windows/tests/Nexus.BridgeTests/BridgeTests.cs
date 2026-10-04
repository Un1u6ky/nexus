using System.Collections.Concurrent;
using Nexus;
using Xunit;

namespace Nexus.BridgeTests;

public class BridgeTests
{
    [Fact]
    public void CoreLifetimeDiscoveryTransferAndCancel()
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
            Assert.Contains("file-transfer", nearby.Capabilities);

            var bad = Assert.Throws<NexusException>(() => client.SetRelay("not a relay"));
            Assert.Equal(4, bad.Status);
            Assert.DoesNotContain("panic", bad.UserMessage, StringComparison.OrdinalIgnoreCase);

            var peer = client.Connect("127.0.0.1", port);
            Assert.Equal(serverId.Id, peer);
            Wait(() => client.Devices().Any(device => device.Id == serverId.Id && device.Host == "127.0.0.1"));
            var listed = client.Devices().Single(device => device.Id == serverId.Id);
            Assert.Contains("file-transfer", listed.Capabilities);
            Assert.Equal(NexusTrust.Trusted, listed.Trust);
            Assert.True(listed.Online);
            Assert.Contains(client.Trusted(), row => row.Id == serverId.Id && row.Trust == NexusTrust.Trusted);
            Assert.Contains(seen, ev => ev is NexusEvent.DeviceFound);

            client.Rename("client-renamed");
            Assert.Equal(clientId.Id, client.Identity().Id);
            Assert.Equal("client-renamed", client.Identity().Name);

            var file = Path.Combine(root, "note.txt");
            File.WriteAllText(file, "nexus-payload");
            var hash = client.SendFile(file, peer);
            var saved = Path.Combine(root, "server", "in", "note.txt");
            Wait(() => File.Exists(saved));
            Assert.Equal("nexus-payload", File.ReadAllText(saved));
            Assert.False(string.IsNullOrEmpty(hash));
            Wait(() => seen.Any(ev => ev is NexusEvent.Progress));
            Wait(() => seen.Any(ev => ev is NexusEvent.Completed));

            var missing = Assert.Throws<NexusException>(() => client.SendFile(Path.Combine(root, "missing.bin"), peer));
            Assert.DoesNotContain("panic", missing.UserMessage, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain(root, missing.UserMessage, StringComparison.Ordinal);

            var blob = Path.Combine(root, "blob.bin");
            File.WriteAllBytes(blob, new byte[1024 * 1024]);
            client.Event += ev =>
            {
                if (ev is NexusEvent.Progress)
                {
                    client.Cancel();
                }
            };
            var cancelled = Assert.Throws<NexusException>(() => client.SendFile(blob, peer));
            Assert.DoesNotContain("panic", cancelled.UserMessage, StringComparison.OrdinalIgnoreCase);
            Assert.Empty(Directory.GetFiles(Path.Combine(root, "server", "in"), "*.partial"));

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
            client.Dispose();
            server.Dispose();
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
