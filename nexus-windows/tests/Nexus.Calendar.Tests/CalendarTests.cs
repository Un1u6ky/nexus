using Nexus.Calendar;
using Nexus.Protocol;
using Xunit;

namespace Nexus.Calendar.Tests;

public class CalendarTests
{
    [Fact]
    public void GroupsByDayInOrder()
    {
        var day = 86_400UL;
        var events = new[]
        {
            new CalendarEvent { Id = "b", Title = "Late", Start = 10 * day + 7200, End = 10 * day + 9000 },
            new CalendarEvent { Id = "c", Title = "Next day", Start = 11 * day + 3600, End = 11 * day + 7200 },
            new CalendarEvent { Id = "a", Title = "Early", Start = 10 * day + 3600, End = 10 * day + 5400 },
        };
        var groups = CalendarDays.Group(events, TimeZoneInfo.Utc);
        Assert.Equal(2, groups.Count);
        Assert.Equal(new[] { "Early", "Late" }, groups[0].Events.Select(item => item.Title));
        Assert.Equal("Next day", groups[1].Events[0].Title);
    }

    [Fact]
    public void RangeIsAtMostSixtyTwoDays()
    {
        var request = CalendarRequest.Make(DateTimeOffset.FromUnixTimeSeconds(0), 400);
        Assert.Equal(62UL * 86_400, request.To - request.From);
    }

    [Fact]
    public void ColourIsRead()
    {
        Assert.Equal(((byte)0x12, (byte)0x34, (byte)0x56), CalendarDays.Color("#123456"));
        Assert.Null(CalendarDays.Color("blue"));
    }

    [Fact]
    public void RepliesAddUpToTheTotal()
    {
        var sent = new List<string>();
        var phone = Guid.NewGuid();
        var model = new CalendarBrowserModel { Send = (json, _) => sent.Add(json), After = (_, _) => { } };
        model.Load(phone);
        var request = FeatureWire.Decode<CalendarRequest>(sent[0])!;
        Assert.Equal(14UL * 86_400, request.To - request.From);
        model.Receive(FeatureWire.Encode(new CalendarItems { RequestId = request.RequestId, Total = 2, Items = { new CalendarEvent { Id = "1", Title = "A" } } }), phone);
        Assert.True(model.Loading);
        model.Receive(FeatureWire.Encode(new CalendarItems { RequestId = request.RequestId, Total = 2, Items = { new CalendarEvent { Id = "2", Title = "B" } } }), phone);
        Assert.False(model.Loading);
        Assert.Equal(2, model.Events.Count);
        Assert.Contains("allDay", FeatureWire.Encode(model.Events[0]));
    }
}
