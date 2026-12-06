using System.Text.Json;
using Nexus.RemoteInput;
using Xunit;

namespace Nexus.RemoteInput.Tests;

public sealed class PhoneTrackpadTests
{
    readonly Guid first = Guid.NewGuid();
    readonly Guid second = Guid.NewGuid();
    readonly List<(int X, int Y)> motion = [];
    readonly List<(int X, int Y)> scroll = [];
    readonly List<(byte Button, bool Down)> buttons = [];
    readonly List<(byte Button, int Count)> clicks = [];
    readonly List<string> text = [];
    readonly List<ushort> keys = [];
    readonly GestureLog gestures = new();
    readonly Clock clock = new();
    readonly PhoneTrackpad trackpad;
    bool canRelease = true;

    public PhoneTrackpadTests()
    {
        trackpad = new PhoneTrackpad((x, y) => motion.Add((x, y)), (button, down) =>
        {
            buttons.Add((button, down));
            return down || canRelease;
        }, (button, count) => clicks.Add((button, count)), (x, y) => scroll.Add((x, y)),
            keys.Add, text.Add, gestures, clock);
    }

    [Fact]
    public void FractionalMovementAndWheelDeltasAccumulatePerPhone()
    {
        const string move = """{"kind":"move","dx":0.6,"dy":-0.6}""";
        trackpad.Receive(first, move);
        trackpad.Receive(second, move);
        trackpad.Receive(first, move);
        trackpad.Receive(first, """{"kind":"scroll","dx":0.75,"dy":0.75}""");
        trackpad.Receive(first, """{"kind":"scroll","dx":0.75,"dy":0.75}""");

        Assert.Equal([(0, 0), (0, 0), (1, -1)], motion);
        Assert.Equal([(1, -1), (2, -2)], scroll);
    }

    [Fact]
    public void ButtonsBelongToThePhoneThatPressedThem()
    {
        trackpad.Receive(first, """{"kind":"button","button":"middle","down":true}""");
        trackpad.Receive(second, """{"kind":"button","button":"middle","down":false}""");
        trackpad.Receive(second, """{"kind":"click","button":"middle","count":2}""");
        trackpad.Receive(second, """{"kind":"release"}""");
        Assert.Equal([((byte)2, true)], buttons);
        Assert.Empty(clicks);

        trackpad.Receive(first, """{"kind":"release"}""");
        trackpad.Receive(second, """{"kind":"click","button":"middle","count":2}""");
        Assert.Equal([((byte)2, true), ((byte)2, false)], buttons);
        Assert.Equal([((byte)2, 2)], clicks);
    }

    [Fact]
    public void IdleTimeoutOnlyReleasesTheIdlePhone()
    {
        trackpad.Receive(first, """{"kind":"button","button":"left","down":true}""");
        clock.Advance(1600);
        trackpad.Receive(second, """{"kind":"button","button":"right","down":true}""");
        trackpad.Tick();
        Assert.Equal([((byte)0, true), ((byte)1, true)], buttons);

        clock.Advance(400);
        trackpad.Tick();
        Assert.Equal([((byte)0, true), ((byte)1, true), ((byte)0, false)], buttons);

        trackpad.ReleaseWhere(peer => peer == second);
        Assert.Equal(((byte)1, false), buttons[^1]);
    }

    [Fact]
    public void AFailedReleaseIsRetriedBeforeAnotherPress()
    {
        const string press = """{"kind":"button","button":"left","down":true}""";
        trackpad.Receive(first, press);
        canRelease = false;
        trackpad.Release(first);
        trackpad.Receive(second, press);
        Assert.Equal([((byte)0, true), ((byte)0, false)], buttons);
        canRelease = true;
        trackpad.Tick();
        trackpad.Receive(second, press);
        Assert.Equal([((byte)0, true), ((byte)0, false), ((byte)0, false), ((byte)0, true)], buttons);
    }

    [Fact]
    public void RelaysUnicodeAndOnlyTheSupportedKeys()
    {
        trackpad.Receive(first, """{"kind":"text","text":"Привет 👋"}""");
        trackpad.Receive(first, """{"kind":"key","key":"enter"}""");
        trackpad.Receive(first, """{"kind":"key","key":"backspace"}""");
        trackpad.Receive(first, """{"kind":"key","key":"delete"}""");

        Assert.Equal(["Привет 👋"], text);
        Assert.Equal([(ushort)0x0D, (ushort)0x08], keys);
    }

    [Fact]
    public void PinchForwardsContinuousScaleAndReleasesItsOwnContacts()
    {
        trackpad.Receive(first, """{"kind":"magnify","scale":1.02}""");
        trackpad.Receive(second, """{"kind":"magnify","scale":1.2}""");
        trackpad.Receive(second, """{"kind":"magnify-end"}""");
        trackpad.Receive(first, """{"kind":"magnify","scale":0.97}""");
        Assert.Equal([1.02, 0.97], gestures.Scales);
        Assert.Equal(0, gestures.PinchesEnded);

        trackpad.Receive(first, """{"kind":"magnify-end"}""");
        Assert.Equal(1, gestures.PinchesEnded);
        trackpad.Receive(second, """{"kind":"magnify","scale":1.2}""");
        trackpad.Release(second);
        Assert.Equal(2, gestures.PinchesEnded);
    }

    [Fact]
    public void SwitcherRemainsOpenThroughStepsAndCommitsOnlyForItsOwner()
    {
        trackpad.Receive(first, """{"kind":"window-switch","action":"next"}""");
        trackpad.Receive(second, """{"kind":"window-switch","action":"previous"}""");
        trackpad.Receive(second, """{"kind":"window-switch","action":"commit"}""");
        trackpad.Receive(first, """{"kind":"window-switch","action":"previous"}""");
        Assert.Equal([(false, true), (true, false)], gestures.Selections);
        Assert.Empty(gestures.SwitchEndings);

        trackpad.Receive(first, """{"kind":"window-switch","action":"commit"}""");
        Assert.Equal([false], gestures.SwitchEndings);
    }

    [Fact]
    public void SwitcherHoldPreservesSelectionAndTimeoutCancelsIt()
    {
        trackpad.Receive(first, """{"kind":"window-switch","action":"next"}""");
        clock.Advance(1500);
        trackpad.Receive(first, """{"kind":"window-switch","action":"hold"}""");
        clock.Advance(1500);
        trackpad.Tick();
        Assert.Single(gestures.Selections);
        Assert.Empty(gestures.SwitchEndings);

        clock.Advance(500);
        trackpad.Tick();
        Assert.Equal([true], gestures.SwitchEndings);
    }

    [Fact]
    public void LegacySwipeSelectsAndCommitsInOneEvent()
    {
        trackpad.Receive(first, """{"kind":"space","direction":"next"}""");
        Assert.Equal([(false, true)], gestures.Selections);
        Assert.Equal([false], gestures.SwitchEndings);
    }

    [Fact]
    public void FailedSwitcherCleanupIsRetried()
    {
        trackpad.Receive(first, """{"kind":"window-switch","action":"next"}""");
        gestures.CanFinish = false;
        trackpad.Release(first);
        trackpad.Receive(second, """{"kind":"window-switch","action":"next"}""");
        Assert.Single(gestures.Selections);
        Assert.Equal([true], gestures.SwitchEndings);

        gestures.CanFinish = true;
        trackpad.Tick();
        trackpad.Receive(second, """{"kind":"window-switch","action":"next"}""");
        Assert.Equal([(false, true), (false, true)], gestures.Selections);
        Assert.Equal([true, true], gestures.SwitchEndings);
    }

    [Theory]
    [InlineData(true, 6)]
    [InlineData(false, 0)]
    public void AdvertisesOnlySupportedActions(bool enabled, int count)
    {
        using var json = JsonDocument.Parse(trackpad.State(enabled));
        Assert.Equal("remote-input", json.RootElement.GetProperty("feature").GetString());
        Assert.Equal("state", json.RootElement.GetProperty("kind").GetString());
        Assert.Equal(enabled, json.RootElement.GetProperty("enabled").GetBoolean());
        Assert.Equal(count, json.RootElement.GetProperty("actions").GetArrayLength());
        Assert.Equal(enabled, json.RootElement.GetProperty("spaces").GetBoolean());
        Assert.Equal(enabled, json.RootElement.GetProperty("magnify").GetBoolean());
        Assert.Equal(enabled, json.RootElement.GetProperty("windowSwitcher").GetBoolean());
    }

    [Fact]
    public void HostsWithoutNativePinchStillAdvertiseTheWindowSwitcher()
    {
        gestures.PinchAvailable = false;
        using var state = JsonDocument.Parse(trackpad.State(true));
        Assert.False(state.RootElement.GetProperty("magnify").GetBoolean());
        Assert.True(state.RootElement.GetProperty("windowSwitcher").GetBoolean());
    }

    sealed class GestureLog : ITrackpadGestures
    {
        public bool PinchAvailable { get; set; } = true;
        public List<double> Scales { get; } = [];
        public int PinchesEnded { get; private set; }
        public List<(bool Previous, bool Begin)> Selections { get; } = [];
        public List<bool> SwitchEndings { get; } = [];
        public bool CanFinish { get; set; } = true;

        public bool Pinch(double scale)
        {
            Scales.Add(scale);
            return true;
        }

        public void EndPinch() => PinchesEnded++;

        public bool SelectWindow(bool previous, bool begin)
        {
            Selections.Add((previous, begin));
            return true;
        }

        public bool FinishWindowSwitch(bool cancel)
        {
            SwitchEndings.Add(cancel);
            return CanFinish;
        }

        public void Dispose() { }
    }

    sealed class Clock : TimeProvider
    {
        long timestamp;
        public override long TimestampFrequency => 1000;
        public override long GetTimestamp() => timestamp;
        public void Advance(long milliseconds) => timestamp += milliseconds;
    }
}
