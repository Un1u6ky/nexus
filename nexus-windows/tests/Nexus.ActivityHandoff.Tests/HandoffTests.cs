using Nexus.ActivityHandoff;
using Nexus.Protocol;
using Xunit;

namespace Nexus.ActivityHandoff.Tests;

public class HandoffTests
{
    [Fact]
    public void BareHostBecomesHttps() => Assert.Equal("https://example.com/page", HandoffRule.Message("example.com/page")?.Url);

    [Fact]
    public void WordsGoAsText() => Assert.Equal("hello there", HandoffRule.Message("hello there")?.Text);

    [Fact]
    public void EmptyFieldSendsNothing() => Assert.Null(HandoffRule.Message("   "));

    [Fact]
    public void FileLinkIsNeverSent() => Assert.Null(HandoffOpen.Link("file:///etc/hosts"));

    [Fact]
    public void TelIsALink() => Assert.NotNull(HandoffOpen.Link("tel:+31205550100"));

    [Fact]
    public void LinkKeepsItsWrittenForm() => Assert.Equal("https://example.com", HandoffRule.Message("https://example.com")?.Url);

    [Fact]
    public void LinkOpensWhenAllowedAndCopiesOtherwise()
    {
        var link = HandoffOpen.ForUrl("https://example.com");
        Assert.IsType<HandoffAction.Open>(HandoffRule.Action(link, true));
        Assert.Equal(new HandoffAction.Copy("https://example.com"), HandoffRule.Action(link, false));
        Assert.Equal(new HandoffAction.Copy("note"), HandoffRule.Action(HandoffOpen.ForText("note"), true));
        Assert.IsType<HandoffAction.Ignore>(HandoffRule.Action(HandoffOpen.ForUrl("javascript:alert(1)"), true));
    }

    [Fact]
    public void MessageRoundTripsWithoutEmptyFields()
    {
        var json = FeatureWire.Encode(HandoffOpen.ForUrl("https://example.com/a?b=c"));
        Assert.DoesNotContain("text", json);
        Assert.Contains("\"feature\":\"handoff\"", json);
        Assert.Contains("https://example.com/a?b=c", json);
        Assert.Equal("https://example.com/a?b=c", FeatureWire.Decode<HandoffOpen>(json)?.Url);
    }

    [Fact]
    public void ReceivedLinkOpensAndHistoryKeepsFive()
    {
        var folder = Path.Combine(Path.GetTempPath(), "nexus-handoff-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(folder);
        try
        {
            var model = new HandoffModel(folder);
            Uri? opened = null;
            model.OpenLink = url => opened = url;
            for (var index = 0; index < 7; index++)
            {
                model.Receive(FeatureWire.Encode(HandoffOpen.ForUrl("https://example.com/" + index)), "Phone");
            }

            model.Sent(HandoffOpen.ForText("a note"), "Mac");
            Assert.Equal("https://example.com/6", opened?.OriginalString);
            Assert.Equal(HandoffModel.HistoryLimit, model.History.Count);
            Assert.Equal(5, model.History.Count);
            Assert.Equal("a note", model.History[0].Shown);
            Assert.Equal("https://example.com/3", model.History[4].Shown);

            // The list is still there the next time Nexus opens, and the switch next to it keeps its value.
            model.OpenLinks = false;
            var again = new HandoffModel(folder);
            Assert.False(again.OpenLinks);
            Assert.Equal(model.History.Select(item => (item.PeerName, item.Incoming, item.Shown)), again.History.Select(item => (item.PeerName, item.Incoming, item.Shown)));
        }
        finally
        {
            Directory.Delete(folder, true);
        }
    }

    [Fact]
    public void ALinkFromADeviceWithLinksOffGoesToTheClipboard()
    {
        var folder = Path.Combine(Path.GetTempPath(), "nexus-handoff-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(folder);
        try
        {
            var model = new HandoffModel(folder);
            Uri? opened = null;
            string? copied = null;
            model.OpenLink = url => opened = url;
            model.CopyText = text => copied = text;
            model.Receive(FeatureWire.Encode(HandoffOpen.ForUrl("https://example.com/off")), "Mac", linksAllowed: false);
            Assert.Null(opened);
            Assert.Equal("https://example.com/off", copied);
        }
        finally
        {
            Directory.Delete(folder, true);
        }
    }
}
