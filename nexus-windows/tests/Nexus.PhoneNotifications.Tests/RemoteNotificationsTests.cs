using Nexus.PhoneNotifications;
using Nexus.Protocol;
using Xunit;

namespace Nexus.PhoneNotifications.Tests;

public class RemoteNotificationsTests
{
    static string Post(string id, string title) => FeatureWire.Encode(NotificationPost.Make(id, "Mail", title, "Body", 1_700_000_000));

    [Fact]
    public void EachMessageOfAChatStaysAndARepeatOnlyUpdates()
    {
        var list = new RemoteNotificationList();
        Assert.NotNull(list.Receive(Post("1", "First"), "Pixel").Posted);
        Assert.NotNull(list.Receive(Post("1", "Again"), "Pixel").Posted);
        Assert.Equal(new[] { "Again", "First" }, list.Items.Select(item => item.Title));
        Assert.Equal("Mail · Pixel", list.Items[0].Caption);
        Assert.Null(list.Receive(Post("1", "Again"), "Pixel").Posted);
        Assert.Equal(2, list.Items.Count);
    }

    [Theory]
    [InlineData("Your verification code is 482913. Do not share it.", "482913")]
    [InlineData("123456 is your Nexus code", "123456")]
    [InlineData("Код подтверждения: 4821. Никому его не сообщайте.", "4821")]
    [InlineData("Покупка 2500 руб. Код: 907 114", "907114")]
    [InlineData("Пароль 55120 для входа, звонок с +79161234567", "55120")]
    [InlineData("Оплата 1500 ₽ прошла 10.11.2026 в 12:45", null)]
    [InlineData("Your code expires on 2026-11-10", null)]
    [InlineData("Meet at 1830 near the cafe", null)]
    public void TheOneTimeCodeIsFoundAsOnTheMac(string text, string? code) => Assert.Equal(code, OneTimeCode.Find(text));

    [Fact]
    public void ASharedMessageWithACodeCarriesIt()
    {
        var list = new RemoteNotificationList();
        var json = FeatureWire.Encode(NotificationPost.Make("7", "Messages", "Bank", "Код: 4821", 1_700_000_000));
        Assert.Equal("4821", list.Receive(json, "Pixel").Posted?.Code);
        Assert.Null(list.Receive(Post("8", "Hello"), "Pixel").Posted?.Code);
    }

    [Fact]
    public void TitleIsCut() => Assert.Equal(256, NotificationPost.Make("1", "", new string('a', 400), "", 0).Title.Length);

    [Fact]
    public void DismissTakesTheToastAndKeepsTheEntry()
    {
        var list = new RemoteNotificationList();
        list.Receive(Post("1", "First"), "Pixel");
        var (_, removed) = list.Receive(FeatureWire.Encode(new NotificationDismiss { Id = "1" }), "Pixel");
        Assert.NotNull(removed);
        Assert.Single(list.Items);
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
