using Nexus.PhotoLibrary;
using Nexus.Protocol;
using Xunit;

namespace Nexus.PhotoLibrary.Tests;

public class PhotoLibraryTests
{
    static PhotoBrowserModel Model(List<(string Json, Guid To)> sent) => new()
    {
        Send = (json, to) => sent.Add((json, to)),
        After = (_, _) => { },
    };

    [Fact]
    public void PageRoundTripsAndOnlyItsAnswerCounts()
    {
        var sent = new List<(string, Guid)>();
        var model = Model(sent);
        var phone = Guid.NewGuid();
        model.Open(phone);
        var request = FeatureWire.Decode<ListRequest>(sent[0].Item1)!;
        Assert.Equal(120, request.Limit);
        var page = new PhotoItems { RequestId = request.RequestId, Total = 2, Offset = 0, Items = { new PhotoItem { Id = "a", Kind = "photo" }, new PhotoItem { Id = "b", Kind = "video", Duration = 3 } } };
        model.Receive(FeatureWire.Encode(page), phone);
        Assert.Equal(2, model.Items.Count);
        page.RequestId = "other";
        page.Items[0].Id = "c";
        model.Receive(FeatureWire.Encode(page), phone);
        Assert.Equal(2, model.Items.Count);
        model.Receive(FeatureWire.Encode(page), Guid.NewGuid());
        Assert.Equal(2, model.Items.Count);
    }

    [Fact]
    public void ThumbIsBase64()
    {
        var thumb = new PhotoThumb { Id = "a", Jpeg = Convert.ToBase64String(new byte[] { 0xFF, 0xD8, 0xFF }) };
        var back = FeatureWire.Decode<PhotoThumb>(FeatureWire.Encode(thumb));
        Assert.Equal(new byte[] { 0xFF, 0xD8, 0xFF }, back?.Bytes());
    }

    [Fact]
    public void AtMostSixtyIds() => Assert.Equal(60, PhotoIdsRequest.Make("fetch", Enumerable.Range(0, 100).Select(index => index.ToString())).Ids.Count);

    [Fact]
    public void DownloadAsksInChunksAndExpectsTheFiles()
    {
        var sent = new List<(string Json, Guid To)>();
        var model = Model(sent);
        var phone = Guid.NewGuid();
        var expected = 0;
        model.ExpectFiles = (_, count) => expected = count;
        model.Open(phone);
        var request = FeatureWire.Decode<ListRequest>(sent[0].Json)!;
        var page = new PhotoItems { RequestId = request.RequestId, Total = 100 };
        page.Items.AddRange(Enumerable.Range(0, 100).Select(index => new PhotoItem { Id = "p" + index }));
        model.Receive(FeatureWire.Encode(page), phone);
        foreach (var item in model.Items)
        {
            model.Selection.Add(item.Id);
        }

        sent.Clear();
        Assert.Equal(100, model.Download());
        Assert.Equal(2, sent.Count);
        Assert.Equal(100, expected);
    }

    [Fact]
    public void MissingThumbIsAskedAgainAFewTimes()
    {
        var sent = new List<(string Json, Guid To)>();
        var later = new List<Action>();
        var model = new PhotoBrowserModel { Send = (json, to) => sent.Add((json, to)), After = (_, action) => later.Add(action) };
        var phone = Guid.NewGuid();
        model.Open(phone);
        void RunLater()
        {
            var due = later.ToList();
            later.Clear();
            foreach (var action in due)
            {
                action();
            }
        }

        List<string> Asked() => sent
            .Where(item => FeatureWire.Envelope(item.Json)?.Kind == "thumbs")
            .SelectMany(item => FeatureWire.Decode<PhotoIdsRequest>(item.Json)!.Ids)
            .ToList();

        later.Clear();
        model.Want("a");
        model.Want("b");
        RunLater(); // flush
        Assert.Equal(new[] { "a", "b" }, Asked());
        model.Receive(FeatureWire.Encode(new PhotoThumb { Id = "a", Jpeg = Convert.ToBase64String(new byte[] { 1 }) }), phone);
        sent.Clear();
        RunLater(); // the wait runs out: only b is missing
        RunLater(); // flush
        Assert.Equal(new[] { "b" }, Asked());
        for (var round = 0; round < 6; round++)
        {
            RunLater();
        }

        Assert.Equal(new[] { "b", "b" }, Asked());
    }

    [Fact]
    public void PhotosOnScreenNowAreAskedForFirst()
    {
        var sent = new List<(string Json, Guid To)>();
        var later = new List<Action>();
        var model = new PhotoBrowserModel { Send = (json, to) => sent.Add((json, to)), After = (_, action) => later.Add(action) };
        model.Open(Guid.NewGuid());
        sent.Clear();
        later.Clear();
        for (var index = 0; index < 30; index++)
        {
            model.Want($"p{index:00}");
        }

        model.Unwant("p29"); // scrolled away before it was asked for
        later[0]();
        var first = FeatureWire.Decode<PhotoIdsRequest>(sent.Single(item => FeatureWire.Envelope(item.Json)?.Kind == "thumbs").Json)!.Ids;
        Assert.Equal(24, first.Count);
        Assert.Equal("p05", first[0]);
        Assert.Equal("p28", first[^1]);
        sent.Clear();
        model.Want("p29"); // back in view: asked for again
        later[2](); // the next flush; later[1] is the wait for the first batch

        var rest = sent.Where(item => FeatureWire.Envelope(item.Json)?.Kind == "thumbs").SelectMany(item => FeatureWire.Decode<PhotoIdsRequest>(item.Json)!.Ids).ToList();
        Assert.Contains("p29", rest);
        Assert.Contains("p00", rest);
    }

    [Fact]
    public void ReloadAsksForThumbnailsAgainEvenIfAFlushWasLost()
    {
        var sent = new List<(string Json, Guid To)>();
        var later = new List<Action>();
        var model = new PhotoBrowserModel { Send = (json, to) => sent.Add((json, to)), After = (_, action) => later.Add(action) };
        var phone = Guid.NewGuid();
        model.Open(phone);
        model.Want("a");
        later.Clear(); // the planned flush never runs
        model.Reload();
        model.Want("a");
        foreach (var action in later.ToList())
        {
            action();
        }

        Assert.Contains(sent, item => FeatureWire.Envelope(item.Json)?.Kind == "thumbs");
    }

    [Fact]
    public void ErrorsAreExplained()
    {
        Assert.Contains("Share from this phone", PhotoBrowserModel.Explain("disabled"));
        Assert.Contains("Settings › Nexus › Photos", PhotoBrowserModel.Explain("denied"));
        Assert.Equal("Something else", PhotoBrowserModel.Explain("Something else"));
    }
}
