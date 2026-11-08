using Nexus.Contacts;
using Nexus.Protocol;
using Xunit;

namespace Nexus.Contacts.Tests;

public class ContactsTests
{
    static readonly ContactItem Anna = new()
    {
        Id = "1",
        Name = "Anna de Vries",
        Org = "Acme",
        Phones = { new Labelled { Label = "mobile", Value = "+31 (20) 555-0100" } },
        Emails = { new Labelled { Label = "work", Value = "anna@example.com" } },
    };

    static readonly ContactItem Bob = new() { Id = "2", Name = "Bob" };

    [Fact]
    public void FilterByNameDigitsAndEmail()
    {
        var items = new[] { Anna, Bob };
        Assert.Single(ContactSearch.Filter(items, "anna vries"));
        Assert.Single(ContactSearch.Filter(items, "205550100"));
        Assert.Single(ContactSearch.Filter(items, "example.com"));
        Assert.Equal(2, ContactSearch.Filter(items, " ").Count);
        Assert.Empty(ContactSearch.Filter(items, "zed"));
    }

    [Fact]
    public void PagesAreReadUntilTheTotal()
    {
        var sent = new List<string>();
        var phone = Guid.NewGuid();
        var model = new ContactsBrowserModel { Send = (json, _) => sent.Add(json), After = (_, _) => { } };
        model.Load(phone);
        var first = FeatureWire.Decode<ListRequest>(sent[^1])!;
        model.Receive(FeatureWire.Encode(new ContactItems { RequestId = first.RequestId, Total = 2, Offset = 0, Items = { Bob } }), phone);
        Assert.True(model.Loading);
        var second = FeatureWire.Decode<ListRequest>(sent[^1])!;
        Assert.Equal(1, second.Offset);
        model.Receive(FeatureWire.Encode(new ContactItems { RequestId = second.RequestId, Total = 2, Offset = 1, Items = { Anna } }), phone);
        Assert.False(model.Loading);
        Assert.Equal(new[] { "Anna de Vries", "Bob" }, model.Items.Select(item => item.Name));
    }
}
