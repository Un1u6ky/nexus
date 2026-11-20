using System.Xml.Linq;
using Nexus.PhoneNotifications;
using Xunit;

namespace Nexus.PhoneNotifications.Tests;

public class ToastPayloadTests
{
    [Fact]
    public void ArgumentsSurviveSeparatorsAndCyrillic()
    {
        var values = new Dictionary<string, string> { ["code"] = "48 29&13=;", ["do"] = "paste", ["имя"] = "Код" };
        Assert.Equal(values, ToastPayload.Parse(ToastPayload.Arguments(values)));
    }

    [Fact]
    public void ParseOfNothingIsEmpty()
    {
        Assert.Empty(ToastPayload.Parse(null));
        Assert.Empty(ToastPayload.Parse(""));
    }

    [Fact]
    public void XmlCarriesTextAttributionButtonsAndCall()
    {
        var payload = ToastPayload.Xml(
            new Dictionary<string, string> { ["ancs"] = "7" },
            ["Mom <3", "", "Call & me"],
            "Phone",
            [new ToastButton("Answer", new Dictionary<string, string> { ["ancs"] = "7", ["action"] = "positive" })],
            true);
        var toast = XElement.Parse(payload);
        Assert.Equal("ancs=7", (string?)toast.Attribute("launch"));
        Assert.Equal("incomingCall", (string?)toast.Attribute("scenario"));
        var texts = toast.Descendants("text").ToList();
        Assert.Equal(["Mom <3", "Call & me", "Phone"], texts.Select(text => text.Value));
        Assert.Equal("attribution", (string?)texts[2].Attribute("placement"));
        var action = Assert.Single(toast.Descendants("action"));
        Assert.Equal("Answer", (string?)action.Attribute("content"));
        Assert.Equal("ancs=7&action=positive", (string?)action.Attribute("arguments"));
    }

    [Fact]
    public void AReplyBoxComesBeforeItsButton()
    {
        var toast = XElement.Parse(ToastPayload.Xml(
            new Dictionary<string, string> { ["nexus"] = "notifications" },
            ["Anna", "Hi"],
            "Chat · Redmi",
            [new ToastButton("Send", new Dictionary<string, string> { ["reply"] = "n1" }, "reply")],
            false,
            new ToastInput("reply", "Reply")));
        var actions = Assert.Single(toast.Descendants("actions")).Elements().ToList();
        Assert.Equal(["input", "action"], actions.Select(element => element.Name.LocalName));
        Assert.Equal("reply", (string?)actions[0].Attribute("id"));
        Assert.Equal("text", (string?)actions[0].Attribute("type"));
        Assert.Equal("reply", (string?)actions[1].Attribute("hint-inputId"));
    }

    [Fact]
    public void XmlWithoutButtonsHasNoActions()
    {
        var toast = XElement.Parse(ToastPayload.Xml(new Dictionary<string, string> { ["nexus"] = "notifications" }, ["Title"], null, [], false));
        Assert.Null(toast.Attribute("scenario"));
        Assert.Empty(toast.Descendants("actions"));
    }
}
