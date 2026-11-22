using System.Collections.Concurrent;
using Nexus;
using Xunit;

namespace Nexus.FileTransfer.Tests;

public class FileTransferTests
{
    [Fact]
    public void AFileArrivesAndAMissingPathStaysHidden()
    {
        using var pair = Pair.Open();
        var seen = pair.Seen;
        var file = Path.Combine(pair.Root, "note.txt");
        File.WriteAllText(file, "nexus-payload");
        var hash = pair.Client.SendFile(file, pair.Peer);
        var saved = Path.Combine(pair.Root, "server", "in", "note.txt");
        Pair.Wait(() => File.Exists(saved));
        Assert.Equal("nexus-payload", File.ReadAllText(saved));
        Assert.False(string.IsNullOrEmpty(hash));
        Pair.Wait(() => seen.Any(ev => ev is NexusEvent.Progress));
        Pair.Wait(() => seen.Any(ev => ev is NexusEvent.Completed));

        var missing = Assert.Throws<NexusException>(() => pair.Client.SendFile(Path.Combine(pair.Root, "missing.bin"), pair.Peer));
        Assert.DoesNotContain("panic", missing.UserMessage, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(pair.Root, missing.UserMessage, StringComparison.Ordinal);
    }

    [Fact]
    public void CancellingDeletesThePartial()
    {
        using var pair = Pair.Open();
        var blob = Path.Combine(pair.Root, "blob.bin");
        // Large enough that a fast machine is still sending when the first progress event cancels it.
        File.WriteAllBytes(blob, new byte[64 * 1024 * 1024]);
        pair.Client.Event += ev =>
        {
            if (ev is NexusEvent.Progress)
            {
                pair.Client.Cancel();
            }
        };
        var cancelled = Assert.Throws<NexusException>(() => pair.Client.SendFile(blob, pair.Peer));
        Assert.DoesNotContain("panic", cancelled.UserMessage, StringComparison.OrdinalIgnoreCase);
        Assert.Empty(Directory.GetFiles(Path.Combine(pair.Root, "server", "in"), "*.partial"));
    }

    sealed class Pair : IDisposable
    {
        public required string Root { get; init; }
        public required NexusClient Server { get; init; }
        public required NexusClient Client { get; init; }
        public required Guid Peer { get; init; }
        public required ConcurrentBag<NexusEvent> Seen { get; init; }

        public static Pair Open()
        {
            var root = Path.Combine(Path.GetTempPath(), "nexus-transfer-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            var server = OpenClient(root, "server");
            var client = OpenClient(root, "client");
            var seen = new ConcurrentBag<NexusEvent>();
            server.Event += seen.Add;
            client.Event += seen.Add;
            var port = server.Start();
            client.Start();
            var peer = client.Connect("127.0.0.1", port);
            return new Pair
            {
                Root = root,
                Server = server,
                Client = client,
                Peer = peer,
                Seen = seen,
            };
        }

        public void Dispose()
        {
            Client.Dispose();
            Server.Dispose();
            try
            {
                Directory.Delete(Root, true);
            }
            catch (IOException)
            {
            }
        }

        static NexusClient OpenClient(string root, string name)
        {
            var data = Path.Combine(root, name);
            var save = Path.Combine(data, "in");
            Directory.CreateDirectory(save);
            return new NexusClient(data, name, save, true, true, true);
        }

        public static void Wait(Func<bool> ready)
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
}
