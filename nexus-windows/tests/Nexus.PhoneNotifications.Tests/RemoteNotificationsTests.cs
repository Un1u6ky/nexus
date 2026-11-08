using Nexus.PhoneNotifications;
using Nexus.Protocol;
using Xunit;

namespace Nexus.PhoneNotifications.Tests;

public class RemoteNotificationsTests
{
    static string Post(string id, string title) => FeatureWire.Encode(NotificationPost.Make(id, "Mail", title, "Body", 1_700_000_000));

    [Fact]
    public void PostIsListedAndARepeatReplacesIt()
    {
        var list = new RemoteNotificationList();
        Assert.NotNull(list.Receive(Post("1", "First"), "Pixel").Posted);
        list.Receive(Post("1", "Again"), "Pixel");
        Assert.Single(list.Items);
        Assert.Equal("Again", list.Items[0].Title);
        Assert.Equal("Mail · Pixel", list.Items[0].Caption);
    }

    [Fact]
    public void TitleIsCut() => Assert.Equal(256, NotificationPost.Make("1", "", new string('a', 400), "", 0).Title.Length);

    [Fact]
    public void DismissRemovesIt()
    {
        var list = new RemoteNotificationList();
        list.Receive(Post("1", "First"), "Pixel");
        var (_, removed) = list.Receive(FeatureWire.Encode(new NotificationDismiss { Id = "1" }), "Pixel");
        Assert.NotNull(removed);
        Assert.Empty(list.Items);
    }

    [Fact]
    public void ListKeepsOneHundred()
    {
        var list = new RemoteNotificationList();
        for (var index = 0; index < 120; index++)
        {
            list.Receive(Post(index.ToString(), "N"), "Pixel");
        }

        Assert.Equal(RemoteNotificationList.Limit, list.Items.Count);
        Assert.Equal("119", list.Items[0].Id);
        Assert.True(list.Items[0].Tag.Length <= 64);
    }
}
