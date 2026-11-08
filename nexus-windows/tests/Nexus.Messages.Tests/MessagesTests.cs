using Nexus.Messages;
using Nexus.Protocol;
using Xunit;

namespace Nexus.Messages.Tests;

public class MessagesTests
{
    [Fact]
    public void NumbersAndAddressesAreKept() =>
        Assert.Equal(new[] { "+31 20 555", "anna@example.com" }, MessageDraft.Recipients("+31 20 555, anna@example.com; nonsense"));

    [Fact]
    public void SmsLinkFillsTheMessage()
    {
        var sms = MessageDraft.Parse("sms:+3120555?body=On%20my%20way");
        Assert.Equal(new[] { "+3120555" }, sms?.Recipients);
        Assert.Equal("On my way", sms?.Body);
    }

    [Fact]
    public void OnlySmsLinksAreMessages() => Assert.Null(MessageDraft.Parse("https://example.com"));

    [Fact]
    public void AtMostTwentyRecipients() => Assert.Equal(20, MessageCompose.Make(Enumerable.Repeat("1", 30), "x").Recipients.Count);

    [Fact]
    public void ComposeBecomesAnSmsLink() =>
        Assert.Equal("sms:+3120555,anna@example.com?body=On%20my%20way", MessageDraft.Link(MessageCompose.Make(new[] { "+3120555", "anna@example.com" }, "On my way")));
}
