using Nexus.Presence;
using Nexus.Protocol;
using Xunit;

namespace Nexus.Presence.Tests;

public class PresenceTests
{
    [Fact]
    public void Rules()
    {
        Assert.Equal(PresenceKind.Locked, PresenceRule.State(true, TimeSpan.Zero));
        Assert.Equal(PresenceKind.Active, PresenceRule.State(false, TimeSpan.FromSeconds(10)));
        Assert.Equal(PresenceKind.Idle, PresenceRule.State(false, TimeSpan.FromSeconds(301)));
    }

    [Fact]
    public void AStateHeardIsAnsweredOncePerHalfMinute()
    {
        var sent = DateTimeOffset.FromUnixTimeSeconds(1_000);
        Assert.True(PresenceRule.Answers(null, sent));
        Assert.False(PresenceRule.Answers(sent, sent.AddSeconds(5)));
        Assert.True(PresenceRule.Answers(sent, sent.AddSeconds(31)));
    }

    [Fact]
    public void BookKeepsTheLastKnownState()
    {
        var book = new PresenceBook();
        var id = Guid.NewGuid();
        book.Receive(FeatureWire.Encode(new PresenceState { State = PresenceKind.Background, Since = 1 }), id);
        Assert.Equal("In background", book.Label(id));
        book.Receive("{\"feature\":\"presence\",\"kind\":\"state\",\"state\":\"asleep\",\"since\":1}", id);
        Assert.Equal("In background", book.Label(id));
    }

    [Fact]
    public void ThePointerPlaceRidesInThePresenceMessage()
    {
        var plain = FeatureWire.Encode(new PresenceState { State = PresenceKind.Active, Since = 1 });
        Assert.DoesNotContain("pointer", plain);
        var placed = FeatureWire.Encode(new PresenceState { State = PresenceKind.Active, Since = 1, PointerSide = "left", PointerStamp = 1_796_000_000 });
        Assert.Contains("\"pointerSide\":\"left\"", placed);
        var back = FeatureWire.Decode<PresenceState>(placed)!;
        Assert.Equal("left", back.PointerSide);
        Assert.Equal(1_796_000_000u, back.PointerStamp);
        var book = new PresenceBook();
        var id = Guid.NewGuid();
        book.Receive(placed, id);
        Assert.NotNull(book.Label(id));
    }

    [Fact]
    public void AwayWatch()
    {
        var start = DateTimeOffset.FromUnixTimeSeconds(1_000);
        var watch = new AwayWatch();
        Assert.False(watch.ShouldLock(start.AddSeconds(600), TimeSpan.FromSeconds(600), false));
        watch.Heard(-55, start);
        Assert.False(watch.ShouldLock(start.AddSeconds(10), TimeSpan.FromSeconds(600), false));
        Assert.False(watch.ShouldLock(start.AddSeconds(60), TimeSpan.FromSeconds(5), false));
        Assert.True(watch.ShouldLock(start.AddSeconds(60), TimeSpan.FromSeconds(60), false));
        Assert.False(watch.ShouldLock(start.AddSeconds(60), TimeSpan.FromSeconds(60), true));
        watch.Locked();
        Assert.False(watch.ShouldLock(start.AddSeconds(600), TimeSpan.FromSeconds(600), false));
    }

    [Fact]
    public void WeakSignalLocksAndSteadySignalDoesNot()
    {
        var start = DateTimeOffset.FromUnixTimeSeconds(1_000);
        var far = new AwayWatch();
        var near = new AwayWatch();
        for (var second = 0; second < 40; second++)
        {
            far.Heard(-95, start.AddSeconds(second));
            near.Heard(second % 2 == 0 ? -60 : -70, start.AddSeconds(second));
        }

        Assert.True(far.ShouldLock(start.AddSeconds(40), TimeSpan.FromSeconds(60), false));
        Assert.False(near.ShouldLock(start.AddSeconds(40), TimeSpan.FromSeconds(60), false));
    }

    [Fact]
    public void ConnectionKeepsThePhoneNearWithoutMakingUpASignal()
    {
        var start = DateTimeOffset.FromUnixTimeSeconds(1_000);
        var watch = new AwayWatch();
        watch.Connected(start);
        Assert.Null(watch.SignalAt(start));
        watch.Connected(start.AddSeconds(40));
        Assert.False(watch.ShouldLock(start.AddSeconds(60), TimeSpan.FromSeconds(60), false));
        Assert.True(watch.ShouldLock(start.AddSeconds(85), TimeSpan.FromSeconds(60), false));
        watch.Heard(-70, start.AddSeconds(100));
        Assert.Equal(-70, watch.SignalAt(start.AddSeconds(105)));
        Assert.Null(watch.SignalAt(start.AddSeconds(111)));
        watch.Heard(-50, start.AddSeconds(200));
        Assert.Equal(-50, watch.SignalAt(start.AddSeconds(200)));
    }

    [Fact]
    public void IdleIsReadFromWindows() => Assert.True(PresenceMonitor.Idle >= TimeSpan.Zero);
}
