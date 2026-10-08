using System.Collections.Concurrent;
using Nexus;
using Xunit;

namespace Nexus.ClipboardSync.Tests;

public class ClipboardSyncTests
{
    [Fact]
    public void TextAndAPhotoArriveOnTheOtherComputer()
    {
        var root = Path.Combine(Path.GetTempPath(), "nexus-clipboard-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        var server = Client(root, "server");
        var client = Client(root, "client");
        var seen = new ConcurrentBag<NexusEvent>();
        server.Event += seen.Add;
        try
        {
            server.SetCapabilities("file-transfer,clipboard");
            client.SetCapabilities("file-transfer,clipboard");
            var port = server.Start();
            Assert.NotEqual(0, client.Start());
            var peer = client.Connect("127.0.0.1", port);
            Assert.Equal(server.Identity().Id, peer);

            client.SendClipboard("copied text", peer);
            Wait(() => seen.OfType<NexusEvent.Clipboard>().Any(item => item.Text == "copied text" && item.Id == client.Identity().Id));

            var png = new byte[] { 137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3, 4 };
            client.SendClipboardImage(png, peer);
            NexusEvent.ClipboardImage? image = null;
            Wait(() =>
            {
                image = seen.OfType<NexusEvent.ClipboardImage>().FirstOrDefault(item => item.Id == client.Identity().Id);
                return image is not null;
            });
            Assert.NotNull(image);
            Assert.Equal(png, File.ReadAllBytes(image!.Path));
            File.Delete(image.Path);

            var empty = Assert.Throws<NexusException>(() => client.SendClipboard("", peer));
            Assert.Equal(4, empty.Status);
            Assert.DoesNotContain("panic", empty.UserMessage, StringComparison.OrdinalIgnoreCase);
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

    [Fact]
    public void ACopyIsRefusedWhenTheOtherComputerDoesNotShareTheClipboard()
    {
        var root = Path.Combine(Path.GetTempPath(), "nexus-clipboard-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        var server = Client(root, "server");
        var client = Client(root, "client");
        try
        {
            client.SetCapabilities("file-transfer,clipboard");
            var port = server.Start();
            client.Start();
            var peer = client.Connect("127.0.0.1", port);
            var rejected = Assert.Throws<NexusException>(() => client.SendClipboard("nope", peer));
            Assert.Equal(4, rejected.Status);
            Assert.DoesNotContain("panic", rejected.UserMessage, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("rust", rejected.UserMessage, StringComparison.OrdinalIgnoreCase);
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
