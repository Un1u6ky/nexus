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
    public void ReceivedLinkOpensAndHistoryKeepsFifty()
    {
        var model = new HandoffModel(Path.Combine(Path.GetTempPath(), "nexus-handoff-" + Guid.NewGuid().ToString("N")[..8]));
        Uri? opened = null;
        model.OpenLink = url => opened = url;
        Directory.CreateDirectory(Path.Combine(Path.GetTempPath()));
        for (var index = 0; index < 60; index++)
        {
            model.Receive(FeatureWire.Encode(HandoffOpen.ForUrl("https://example.com/" + index)), "Phone");
        }

        Assert.Equal("https://example.com/59", opened?.OriginalString);
        Assert.Equal(50, model.History.Count);
    }
}
