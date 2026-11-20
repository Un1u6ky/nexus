using System.Text;
using Nexus.PhoneNotifications;
using Nexus.Protocol;
using Xunit;

namespace Nexus.PhoneNotifications.Tests;

public class AncsTests
{
    static byte[] Attribute(AncsAttribute id, string text)
    {
        var bytes = Encoding.UTF8.GetBytes(text);
        return new[] { (byte)id, (byte)(bytes.Length & 0xFF), (byte)(bytes.Length >> 8) }.Concat(bytes).ToArray();
    }

    static byte[] NotificationAnswer(uint uid, params (AncsAttribute Id, string Text)[] attributes)
    {
        var bytes = new List<byte> { 0 };
        bytes.AddRange(BitConverter.GetBytes(uid));
        foreach (var (id, text) in attributes)
        {
            bytes.AddRange(Attribute(id, text));
        }

        return bytes.ToArray();
    }

    static readonly (AncsAttribute, string)[] Call =
    {
        (AncsAttribute.AppIdentifier, "com.apple.mobilephone"),
        (AncsAttribute.Title, "Anna"),
        (AncsAttribute.Subtitle, ""),
        (AncsAttribute.Message, "Incoming call"),
        (AncsAttribute.Date, "20261108T143005"),
        (AncsAttribute.PositiveActionLabel, "Accept"),
        (AncsAttribute.NegativeActionLabel, "Decline"),
    };

    [Fact]
    public void TheServiceAndCharacteristicsAreApples()
    {
        Assert.Equal(Guid.Parse("7905F431-B5CE-4E99-A40F-4B1E122D00D0"), Ancs.Service);
        Assert.Equal(Guid.Parse("9FBF120D-6301-42D9-8C58-25E699A21DBD"), Ancs.NotificationSource);
        Assert.Equal(Guid.Parse("69D1D8F3-45E1-49A8-9821-9BBDFDAAD9D9"), Ancs.ControlPoint);
        Assert.Equal(Guid.Parse("22EAC6E9-24D6-4BB5-BE44-B36ACE7C7BFB"), Ancs.DataSource);
    }

    [Fact]
    public void ANotificationSourceEventIsEightBytes()
    {
        Assert.True(Ancs.TryParseEvent(new byte[] { 0, 0x18, 1, 1, 0x2A, 0x01, 0, 0 }, out var added));
        Assert.Equal(AncsEventKind.Added, added.Kind);
        Assert.Equal(AncsCategory.IncomingCall, added.Category);
        Assert.Equal(1, added.CategoryCount);
        Assert.Equal(0x12Au, added.Uid);
        Assert.True(added.Has(AncsEventFlags.PositiveAction));
        Assert.True(added.Has(AncsEventFlags.NegativeAction));
        Assert.False(added.Has(AncsEventFlags.Silent));

        Assert.True(Ancs.TryParseEvent(new byte[] { 2, 0x04, 4, 0, 7, 0, 0, 0 }, out var removed));
        Assert.Equal(AncsEventKind.Removed, removed.Kind);
        Assert.True(removed.Has(AncsEventFlags.PreExisting));

        Assert.False(Ancs.TryParseEvent(new byte[] { 0, 0, 0, 0, 1, 0, 0 }, out _));
        Assert.False(Ancs.TryParseEvent(new byte[] { 3, 0, 0, 0, 1, 0, 0, 0 }, out _));
    }

    [Fact]
    public void TitleSubtitleAndMessageCarryAMaximumLength()
    {
        var request = Ancs.GetNotificationAttributes(0x01020304, new[] { AncsAttribute.AppIdentifier, AncsAttribute.Title, AncsAttribute.Message, AncsAttribute.Date });
        Assert.Equal(new byte[] { 0, 4, 3, 2, 1, 0, 1, Ancs.TitleLength & 0xFF, Ancs.TitleLength >> 8, 3, Ancs.MessageLength & 0xFF, Ancs.MessageLength >> 8, 5 }, request);
    }

    [Fact]
    public void AppAndActionRequestsMatchTheSpecification()
    {
        Assert.Equal(new byte[] { 1, (byte)'a', (byte)'.', (byte)'b', 0, 0 }, Ancs.GetAppAttributes("a.b"));
        Assert.Equal(new byte[] { 2, 9, 0, 0, 0, 1 }, Ancs.PerformAction(9, AncsAction.Negative));
        Assert.Equal(new byte[] { 2, 9, 0, 0, 0, 0 }, Ancs.PerformAction(9, AncsAction.Positive));
    }

    [Fact]
    public void AnAnswerInOnePacketIsReadAtOnce()
    {
        var assembler = new AncsAssembler();
        assembler.ExpectNotification(Ancs.NotificationAttributes);
        var answer = assembler.Add(NotificationAnswer(5, Call));
        Assert.NotNull(answer);
        Assert.Equal(5u, answer!.Uid);
        Assert.Equal("Anna", answer.Get(AncsAttribute.Title));
        Assert.Equal("", answer.Get(AncsAttribute.Subtitle));
        Assert.Equal("com.apple.mobilephone", answer.Get(AncsAttribute.AppIdentifier));
        Assert.False(assembler.Waiting);
    }

    [Fact]
    public void AnAnswerSplitAcrossPacketsWaitsForTheLastOne()
    {
        var bytes = NotificationAnswer(77, Call);
        var assembler = new AncsAssembler();
        assembler.ExpectNotification(Ancs.NotificationAttributes);
        AncsResponse? answer = null;
        for (var at = 0; at < bytes.Length; at += 7)
        {
            Assert.Null(answer);
            answer = assembler.Add(bytes.AsSpan(at, Math.Min(7, bytes.Length - at)));
        }

        Assert.NotNull(answer);
        Assert.Equal(77u, answer!.Uid);
        Assert.Equal("Decline", answer.Get(AncsAttribute.NegativeActionLabel));
    }

    [Fact]
    public void APacketForAnotherCommandOrWithNothingAskedIsIgnored()
    {
        var assembler = new AncsAssembler();
        Assert.Null(assembler.Add(NotificationAnswer(1, Call)));
        assembler.ExpectApp();
        Assert.Null(assembler.Add(NotificationAnswer(1, Call)));
        Assert.True(assembler.Waiting);
    }

    [Fact]
    public void AnAppAnswerGivesTheDisplayName()
    {
        var bytes = new List<byte> { 1 };
        bytes.AddRange(Encoding.UTF8.GetBytes("com.apple.MobileSMS"));
        bytes.Add(0);
        bytes.AddRange(Attribute(AncsAttribute.AppIdentifier, "Messages"));
        var assembler = new AncsAssembler();
        assembler.ExpectApp();
        var answer = assembler.Add(bytes.Take(10).ToArray());
        Assert.Null(answer);
        answer = assembler.Add(bytes.Skip(10).ToArray());
        Assert.NotNull(answer);
        Assert.Equal("com.apple.MobileSMS", answer!.AppIdentifier);
        Assert.Equal("Messages", answer.Attributes[(byte)AncsAppAttribute.DisplayName]);
    }

    [Fact]
    public void TheDateIsLocalTime()
    {
        var date = Ancs.ParseDate("20261108T143005");
        Assert.NotNull(date);
        Assert.Equal(new DateTime(2026, 11, 8, 14, 30, 5), date!.Value.DateTime);
        Assert.Null(Ancs.ParseDate("yesterday"));
        Assert.Null(Ancs.ParseDate(""));
    }

    [Fact]
    public void ControlPointErrorsReadAsText()
    {
        Assert.Contains("does not have", Ancs.ErrorText(0xA2));
        Assert.Contains("0x05", Ancs.ErrorText(0x05));
    }

    [Fact]
    public void ACallKeepsTheiPhonesLabels()
    {
        Ancs.TryParseEvent(new byte[] { 0, 0x18, 1, 1, 5, 0, 0, 0 }, out var ancs);
        var assembler = new AncsAssembler();
        assembler.ExpectNotification(Ancs.NotificationAttributes);
        var item = PhoneNotification.From(ancs, assembler.Add(NotificationAnswer(5, Call))!, "Phone");
        Assert.True(item.IsCall);
        Assert.Equal("Phone", item.App);
        Assert.Equal("Anna", item.Heading);
        Assert.Equal("Incoming call", item.Body);
        Assert.Equal("Accept", item.PositiveLabel);
        Assert.Equal("Decline", item.NegativeLabel);
        Assert.Equal("ancs-5", item.Tag);
    }

    [Fact]
    public void MissingLabelsFallBackOnlyWhenTheFlagAllowsTheAction()
    {
        var response = new AncsResponse(AncsCommand.GetNotificationAttributes, 3, null, new Dictionary<byte, string>
        {
            [(byte)AncsAttribute.AppIdentifier] = "com.example.chat",
            [(byte)AncsAttribute.Subtitle] = "Team",
            [(byte)AncsAttribute.Message] = "Lunch?",
        });
        var negativeOnly = new AncsEvent(AncsEventKind.Added, AncsEventFlags.NegativeAction, AncsCategory.Social, 1, 3);
        var item = PhoneNotification.From(negativeOnly, response, "");
        Assert.Null(item.PositiveLabel);
        Assert.Equal("Clear", item.NegativeLabel);
        Assert.Equal("chat", item.App);
        Assert.Equal("chat", item.Heading);
        Assert.Equal("Team\nLunch?", item.Body);

        var call = new AncsEvent(AncsEventKind.Added, AncsEventFlags.PositiveAction | AncsEventFlags.NegativeAction, AncsCategory.IncomingCall, 1, 3);
        var ringing = PhoneNotification.From(call, response, "Phone");
        Assert.Equal("Answer", ringing.PositiveLabel);
        Assert.Equal("Decline", ringing.NegativeLabel);
    }

    [Fact]
    public void AnAppWithoutANameUsesTheLastPartOfItsIdentifier()
    {
        Assert.Equal("MobileSMS", PhoneNotification.AppFallback("com.apple.MobileSMS"));
        Assert.Equal("solo", PhoneNotification.AppFallback("solo"));
        Assert.Equal("iPhone", PhoneNotification.AppFallback(""));
    }
}

public class PhoneNotificationListTests
{
    static PhoneNotification Item(uint uid, int minutes, bool silent = false, bool preExisting = false, string title = "Hi") => new(
        uid, "com.example", "Example", title, "", "Body", new DateTimeOffset(2026, 11, 8, 12, 0, 0, TimeSpan.Zero).AddMinutes(minutes),
        AncsCategory.Social, silent, preExisting, null, "Clear");

    [Fact]
    public void ANewNotificationAsksForAToastAlsoWhenSilent()
    {
        var list = new PhoneNotificationList();
        Assert.True(list.Put(Item(1, 0)));
        Assert.False(list.Put(Item(1, 0, title: "Edited")));
        Assert.Equal("Edited", list.Items.Single().Title);
        Assert.True(list.Put(Item(2, 1, silent: true)));
        Assert.False(list.Put(Item(3, 2, preExisting: true)));
        Assert.Equal(3, list.Items.Count);
    }

    [Fact]
    public void ASharedNotificationSaysWhetherItTakesAReply()
    {
        var list = new RemoteNotificationList();
        var phone = Guid.NewGuid();
        var (posted, _) = list.Receive("{\"feature\":\"notifications\",\"kind\":\"post\",\"id\":\"n1\",\"app\":\"Chat\",\"title\":\"Anna\",\"body\":\"Hi\",\"time\":1,\"reply\":true}", "Redmi", phone);
        Assert.True(posted!.CanReply);
        Assert.Equal(phone, posted.PeerId);
        var (plain, _) = list.Receive("{\"feature\":\"notifications\",\"kind\":\"post\",\"id\":\"n2\",\"app\":\"Mail\",\"title\":\"Bob\",\"body\":\"Hi\",\"time\":1}", "Redmi", phone);
        Assert.False(plain!.CanReply);
        list.Receive("{\"feature\":\"notifications\",\"kind\":\"error\",\"reason\":\"This notification takes no reply.\"}", "Redmi", phone);
        Assert.Equal("This notification takes no reply.", list.Note);
        var reply = NotificationReply.Make("n1", new string('я', 3000));
        Assert.True(Encoding.UTF8.GetByteCount(reply.Text) <= 4096);
    }

    [Fact]
    public void TheNewestComesFirst()
    {
        var list = new PhoneNotificationList();
        list.Put(Item(1, 5));
        list.Put(Item(2, 1));
        list.Put(Item(3, 9));
        Assert.Equal(new uint[] { 3, 1, 2 }, list.Items.Select(item => item.Uid));
    }

    [Fact]
    public void TheListKeepsAtMostAHundred()
    {
        var list = new PhoneNotificationList();
        for (uint uid = 0; uid < 130; uid++)
        {
            list.Put(Item(uid, (int)uid));
        }

        Assert.Equal(PhoneNotificationList.Limit, list.Items.Count);
        Assert.Equal(129u, list.Items[0].Uid);
        Assert.Null(list.Find(0));
    }

    [Fact]
    public void RemoveAndClear()
    {
        var list = new PhoneNotificationList();
        list.Put(Item(1, 0));
        list.Put(Item(2, 1));
        Assert.True(list.Remove(1));
        Assert.False(list.Remove(1));
        Assert.NotNull(list.Find(2));
        list.Clear();
        Assert.Empty(list.Items);
    }
}

public class PhoneNotificationSettingsTests
{
    [Fact]
    public void SettingsSurviveARestart()
    {
        var path = Path.Combine(Path.GetTempPath(), $"nexus-phone-notifications-{Guid.NewGuid():N}.json");
        try
        {
            Assert.False(PhoneNotificationSettings.Load(path).Enabled);
            Assert.True(PhoneNotificationSettings.Load(path).ShowToasts);
            new PhoneNotificationSettings { Enabled = true, DeviceId = "BluetoothLE#BluetoothLE00:11", DeviceName = "Anna's iPhone", ShowToasts = false }.Save(path);
            var loaded = PhoneNotificationSettings.Load(path);
            Assert.True(loaded.Enabled);
            Assert.Equal("BluetoothLE#BluetoothLE00:11", loaded.DeviceId);
            Assert.Equal("Anna's iPhone", loaded.DeviceName);
            Assert.False(loaded.ShowToasts);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void ABrokenFileGivesTheDefaults()
    {
        var path = Path.Combine(Path.GetTempPath(), $"nexus-phone-notifications-{Guid.NewGuid():N}.json");
        File.WriteAllText(path, "{ not json");
        try
        {
            var loaded = PhoneNotificationSettings.Load(path);
            Assert.False(loaded.Enabled);
            Assert.Null(loaded.DeviceId);
        }
        finally
        {
            File.Delete(path);
        }
    }
}

public class IphoneFinderTests
{
    [Fact]
    public void iPhonesComeFirstAndAPairedEntryWins()
    {
        var ordered = IphoneFinder.Order(new[]
        {
            new IphoneCandidate("a", "Mouse", true),
            new IphoneCandidate("b", "Anna's iPhone", false),
            new IphoneCandidate("c", "Work iPad", true),
            new IphoneCandidate("b", "Anna's iPhone", true),
        });
        Assert.Equal(new[] { "b", "c", "a" }, ordered.Select(item => item.Id));
        Assert.True(ordered.Single(item => item.Id == "b").Paired);
        Assert.Equal("Mouse", ordered[2].ToString());
        Assert.Equal("Phone (not paired)", new IphoneCandidate("x", "Phone", false).ToString());
    }

    [Fact]
    public void ANameTellsAniPhone()
    {
        Assert.True(IphoneFinder.LooksLikeIphone("Daan's iPhone"));
        Assert.True(IphoneFinder.LooksLikeIphone("IPAD"));
        Assert.False(IphoneFinder.LooksLikeIphone("Galaxy S24"));
        Assert.False(IphoneFinder.LooksLikeIphone(null));
        var kept = IphoneFinder.Keep(
            new[]
            {
                new IphoneCandidate("a", "Redmi Note 9 Pro", true),
                new IphoneCandidate("b", "My phone", true),
                new IphoneCandidate("c", "iPhone", true),
            },
            name => name == "Redmi Note 9 Pro" || name == "iPhone").Select(item => item.Id).ToList();
        Assert.Equal(new[] { "b", "c" }, kept);
    }

    [Fact]
    public void AMacNearbyIsNotOffered()
    {
        // A Mac advertises the Nexus service without the platform data, under the name "Mac".
        Assert.False(IphoneFinder.Offered(false, "Mac", ""));
        Assert.False(IphoneFinder.Offered(false, "", "MacBook Pro"));
        Assert.True(IphoneFinder.Offered(false, "iPhone", ""));
        Assert.True(IphoneFinder.Offered(false, "", "Anna's iPad"));
        Assert.True(IphoneFinder.Offered(true, "Phone", ""));
    }
}
