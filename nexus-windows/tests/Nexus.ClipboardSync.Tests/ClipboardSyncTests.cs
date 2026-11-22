using System.Collections.Concurrent;
using Nexus;
using Xunit;

namespace Nexus.ClipboardSync.Tests;

public class ClipboardSyncTests
{
    [Fact]
    public void AnArrivedCodeStaysPrivateAndGivesTheClipboardBack()
    {
        ClipboardBoard.Write("copied before");
        Assert.False(ClipboardBoard.HoldsHidden());
        using var codes = new CodeClipboard(TimeSpan.FromMilliseconds(300));
        codes.Copy("482913", putBackLater: true);
        Assert.Equal("482913", ClipboardBoard.Read());
        Assert.True(ClipboardBoard.HoldsHidden());
        // The timer runs late on a busy machine (a CI runner): wait for the old text up to 5 seconds.
        var waited = System.Diagnostics.Stopwatch.StartNew();
        while (ClipboardBoard.Read() != "copied before" && waited.Elapsed < TimeSpan.FromSeconds(5))
        {
            Thread.Sleep(50);
        }

        Assert.Equal("copied before", ClipboardBoard.Read());

        // Something copied in the meantime is left alone.
        codes.Copy("111222", putBackLater: true);
        ClipboardBoard.Write("copied after");
        Thread.Sleep(900);
        Assert.Equal("copied after", ClipboardBoard.Read());

        // A code copied by hand stays.
        codes.Copy("333444", putBackLater: false);
        Thread.Sleep(900);
        Assert.Equal("333444", ClipboardBoard.Read());
        ClipboardBoard.Clear();
    }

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

    [Fact]
    public void OnlyOneCopiedPictureFileIsAPhoto()
    {
        Assert.Equal(@"C:\a\Photo.JPG", ClipboardBoard.PhotoFile(new[] { @"C:\a\Photo.JPG" }));
        Assert.Null(ClipboardBoard.PhotoFile(new[] { @"C:\a\report.pdf" }));
        Assert.Null(ClipboardBoard.PhotoFile(new[] { @"C:\a\a.png", @"C:\a\b.png" }));
        Assert.Null(ClipboardBoard.PhotoFile(Array.Empty<string>()));
    }

    [Fact]
    public void ACopiedJpegOrPngFileBecomesPng()
    {
        var root = Path.Combine(Path.GetTempPath(), "nexus-clipboard-file-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            var jpeg = Path.Combine(root, "photo.jpg");
            File.WriteAllBytes(jpeg, Convert.FromBase64String(SampleJpeg));
            var png = ClipboardFileImage.ToPng(jpeg);
            Assert.NotNull(png);
            Assert.Equal(new byte[] { 137, 80, 78, 71 }, png!.Take(4));

            var pngFile = Path.Combine(root, "photo.png");
            File.WriteAllBytes(pngFile, png);
            var again = ClipboardFileImage.ToPng(pngFile);
            Assert.NotNull(again);
            Assert.Equal(new byte[] { 137, 80, 78, 71 }, again!.Take(4));

            var text = Path.Combine(root, "note.txt");
            File.WriteAllText(text, "hello");
            Assert.Null(ClipboardFileImage.ToPng(text));
            Assert.Null(ClipboardFileImage.ToPng(Path.Combine(root, "missing.jpeg")));
        }
        finally
        {
            try
            {
                Directory.Delete(root, true);
            }
            catch (IOException)
            {
            }
        }
    }

    const string SampleJpeg = "/9j/4AAQSkZJRgABAQEAYABgAAD/2wBDAAMCAgMCAgMDAwMEAwMEBQgFBQQEBQoHBwYIDAoMDAsKCwsNDhIQDQ4RDgsLEBYQERMUFRUVDA8XGBYUGBIUFRT/2wBDAQMEBAUEBQkFBQkUDQsNFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBT/wAARCAACAAIDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD4z8MeGNGuvDWkzTaTYzTSWkLvJJbIzMxQEkkjkk96KKK+Yn8b9T92w38CHovyR//Z";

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
