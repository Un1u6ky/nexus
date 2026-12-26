using Nexus.Calls;
using Nexus.Protocol;
using Xunit;

namespace Nexus.Calls.Tests;

public class CallsTests
{
    static string Json(object value) => FeatureWire.Encode(value);

    static CallsModel Model(List<string> sent, List<Action>? later = null) => new()
    {
        Send = sent.Add,
        After = (_, action) =>
        {
            if (later is not null) later.Add(action);
        },
    };

    static string RequestId(string json) => FeatureWire.Envelope(json)?.RequestId ?? "";

    [Fact]
    public void TelLinkKeepsItsNumber() => Assert.Equal("+31 20 555", CallDial.Clean("tel:+31%2020%20555"));

    [Fact]
    public void WrittenNumberStaysAsWritten() => Assert.Equal("+1 (555) 010-0199", CallDial.Clean("+1 (555) 010-0199"));

    [Fact]
    public void WordsAreNotANumber() => Assert.Null(CallDial.Clean("call me"));

    [Fact]
    public void QueryIsDropped() => Assert.Equal("112", CallDial.Clean("tel:112?x=1"));

    [Fact]
    public void DialRoundTrips()
    {
        var json = FeatureWire.Encode(new CallDial { Number = "112", Name = "Emergency" });
        var back = FeatureWire.Decode<CallDial>(json);
        Assert.Equal("112", back?.Number);
        Assert.Equal("Emergency", back?.Name);
        Assert.Contains("\"kind\":\"dial\"", json);
    }

    [Fact]
    public void IncomingDialBecomesTelLink() => Assert.Equal("tel:+3120555", CallsModel.TelLink(new CallDial { Number = "+31 20 555" }));

    [Fact]
    public void RecentKeepsThirty()
    {
        var model = new CallsModel();
        for (var index = 0; index < 40; index++)
        {
            model.Dialed(new CallDial { Number = index.ToString() }, "iPhone");
        }

        Assert.Equal(30, model.Recent.Count);
        Assert.Equal("39", model.Recent[0].Number);
    }

    [Fact]
    public void LegacyDialDoesNotWaitForAReply()
    {
        var sent = new List<string>();
        var model = Model(sent);
        model.Dialed(new CallDial { Number = "112" }, "iPhone");
        var json = Assert.Single(sent);
        Assert.Null(FeatureWire.Decode<CallDial>(json)?.RequestId);
        Assert.Equal("Check the phone to continue.", model.Status);
    }

    [Fact]
    public void DialWithExtensionWaitsForResultAndError()
    {
        var sent = new List<string>();
        var model = Model(sent);
        var dial = new CallDial { Number = "112", Name = "Emergency" };
        model.Dialed(dial, "iPhone", replies: true);
        var json = Assert.Single(sent);
        var requestId = RequestId(json);
        Assert.NotEmpty(requestId);
        Assert.Equal(requestId, FeatureWire.Decode<CallDial>(json)?.RequestId);
        Assert.Equal("Waiting for the phone…", model.Status);

        model.Receive(Json(new { feature = "calls", kind = "result", requestId, ok = true }));
        Assert.Equal("Request accepted on the phone.", model.Status);

        model.Dialed(new CallDial { Number = "113" }, "iPhone", replies: true);
        var second = RequestId(sent[^1]);
        model.Receive(Json(new { feature = "calls", kind = "error", requestId = second, reason = "disabled" }));
        Assert.Equal("Sharing is off on the phone.", model.Status);
    }

    [Fact]
    public void RequestTimesOutAfterFifteenSeconds()
    {
        var sent = new List<string>();
        var later = new List<Action>();
        var model = Model(sent, later);
        model.Dialed(new CallDial { Number = "112" }, "iPhone", replies: true);
        Assert.Single(later);
        later[0]();
        Assert.Equal("The phone did not respond.", model.Status);
    }

    [Fact]
    public void HistoryPagesMergeAndStopAtTheSameCursor()
    {
        var sent = new List<string>();
        var model = Model(sent);
        model.Load();
        var first = Assert.Single(sent);
        var requestId = RequestId(first);
        model.Receive(Json(new
        {
            feature = "calls",
            kind = "history",
            requestId,
            cursor = "c1",
            items = new[]
            {
                new HistoryItem("a", "112", "Emergency", "outgoing", false, 2000, 12, null),
                new HistoryItem("b", "+3120", "Anna", "incoming", true, 1000, 0, "SIM 1"),
            },
        }));

        Assert.True(model.Requested);
        Assert.False(model.Loading);
        Assert.Equal("c1", model.Cursor);
        Assert.Equal(new[] { "a", "b" }, model.History.Select(item => item.Id));
        Assert.True(model.History[1].Missed);

        sent.Clear();
        model.Load(true);
        var second = Assert.Single(sent);
        var secondRequest = FeatureWire.Decode<HistoryRequest>(second);
        Assert.Equal("c1", secondRequest?.Cursor);
        var secondId = RequestId(second);
        model.Receive(Json(new
        {
            feature = "calls",
            kind = "history",
            requestId = secondId,
            cursor = "c1",
            items = new[] { new HistoryItem("c", "911", null, "incoming", false, 500, 3, null) },
        }));
        Assert.Null(model.Cursor);
        Assert.Equal(3, model.History.Count);
    }

    [Fact]
    public void ResetReplacesHistoryAndClearDeletesTheFile()
    {
        var file = Path.Combine(Path.GetTempPath(), $"nexus-calls-{Guid.NewGuid():N}.json");
        try
        {
            var sent = new List<string>();
            var model = new CallsModel(file) { Send = sent.Add, After = (_, _) => { } };
            model.Dialed(new CallDial { Number = "112" }, "iPhone");
            model.Load();
            model.Receive(Json(new
            {
                feature = "calls",
                kind = "history",
                requestId = RequestId(sent[^1]),
                items = new[] { new HistoryItem("old", "112", null, "outgoing", false, 1000, 0, null) },
            }));
            Assert.True(File.Exists(file));

            sent.Clear();
            var loaded = new CallsModel(file) { Send = sent.Add, After = (_, _) => { } };
            Assert.Single(loaded.Recent);
            Assert.Single(loaded.History);

            loaded.Load();
            var requestId = RequestId(Assert.Single(sent));
            loaded.Receive(Json(new
            {
                feature = "calls",
                kind = "history",
                requestId,
                reset = true,
                items = new[] { new HistoryItem("new", "911", null, "incoming", true, 3000, 0, null) },
            }));
            Assert.Equal("new", Assert.Single(loaded.History).Id);

            loaded.Clear();
            Assert.Empty(loaded.Recent);
            Assert.Empty(loaded.History);
            Assert.False(File.Exists(file));
        }
        finally
        {
            CallsModel.Delete(file);
        }
    }

    [Fact]
    public void StateEventsUpdateTheLiveCallAndClearOnlyTheMatchingCall()
    {
        var model = new CallsModel();
        model.Receive(Json(new
        {
            feature = "calls",
            kind = "ringing",
            callId = "c1",
            state = "ringing",
            direction = "incoming",
            number = "+3120555",
            name = "Anna",
            app = "Phone",
            since = 1700000000000,
            actions = new[] { "answer", "decline" },
        }));
        Assert.Equal("ringing", model.Current?.State);
        Assert.True(model.Current!.Can("answer"));
        Assert.True(model.Current.Can("decline"));
        Assert.False(model.Current.Can("end"));

        model.Receive(Json(new
        {
            feature = "calls",
            kind = "ended",
            callId = "someone-else",
            state = "ended",
            direction = "incoming",
            number = "",
            since = 1,
            actions = Array.Empty<string>(),
        }));
        Assert.Equal("c1", model.Current?.CallId);

        model.Receive(Json(new
        {
            feature = "calls",
            kind = "state",
            callId = "c1",
            state = "active",
            direction = "incoming",
            number = "+3120555",
            since = 1700000000000,
            actions = new[] { "end", "mute", "hold", "keypad" },
        }));
        Assert.Equal("active", model.Current?.State);
        Assert.True(model.Current!.Can("keypad"));

        model.Receive(Json(new
        {
            feature = "calls",
            kind = "ended",
            callId = "c1",
            state = "ended",
            direction = "incoming",
            number = "+3120555",
            since = 1700000000000,
            actions = Array.Empty<string>(),
        }));
        Assert.Null(model.Current);
    }

    [Fact]
    public void RingingEventMustCarryRingingStateAndKnownActions()
    {
        var model = new CallsModel();
        model.Receive(Json(new
        {
            feature = "calls",
            kind = "ringing",
            callId = "c1",
            state = "active",
            direction = "incoming",
            number = "",
            since = 1,
            actions = new[] { "answer" },
        }));
        Assert.Null(model.Current);
        model.Receive(Json(new
        {
            feature = "calls",
            kind = "state",
            callId = "c1",
            state = "ringing",
            direction = "incoming",
            number = "",
            since = 1,
            actions = new[] { "dial" },
        }));
        Assert.Null(model.Current);
    }

    [Fact]
    public void CommandsOnlySendAvailableValidActions()
    {
        var sent = new List<string>();
        var model = Model(sent);
        var call = new PhoneCall("c1", "ringing", "incoming", "+3120", "Anna", "Phone", 1700000000000, new[] { "answer", "decline" });
        model.Receive(Json(new
        {
            feature = "calls",
            kind = "ringing",
            callId = call.CallId,
            state = call.State,
            direction = call.Direction,
            number = call.Number,
            name = call.Name,
            app = call.App,
            since = call.Since,
            actions = call.Actions,
        }));
        sent.Clear();
        model.Command(model.Current!, "end");
        model.Command(model.Current!, "answer", "unexpected");
        Assert.Empty(sent);
        model.Command(model.Current!, "answer");
        var json = Assert.Single(sent);
        var request = FeatureWire.Decode<CommandRequest>(json);
        Assert.Equal("command", FeatureWire.Envelope(json)?.Kind);
        Assert.Equal("answer", request?.Action);
        Assert.Equal("c1", request?.CallId);
        Assert.DoesNotContain("\"value\"", json);
        var id = RequestId(json);
        model.Receive(Json(new { feature = "calls", kind = "result", requestId = id, ok = true }));
        Assert.Equal("Request accepted on the phone.", model.Status);
    }

    [Fact]
    public void KeypadAndMuteValidateTheirValues()
    {
        var sent = new List<string>();
        var model = Model(sent);
        model.Receive(Json(new
        {
            feature = "calls",
            kind = "state",
            callId = "c1",
            state = "active",
            direction = "outgoing",
            number = "+3120",
            since = 1700000000000,
            actions = new[] { "end", "mute", "hold", "keypad" },
        }));
        sent.Clear();
        model.Command(model.Current!, "keypad", "**");
        model.Command(model.Current!, "keypad", "A1");
        model.Command(model.Current!, "mute");
        Assert.Empty(sent);
        model.Command(model.Current!, "keypad", "A");
        Assert.Contains("\"value\":\"A\"", Assert.Single(sent));
        sent.Clear();
        model.Command(model.Current!, "mute", "true");
        var json = Assert.Single(sent);
        Assert.Contains("\"value\":\"true\"", json);
        model.Receive(Json(new { feature = "calls", kind = "result", requestId = RequestId(json), ok = true }));
        Assert.True(model.Muted);
    }

    [Fact]
    public void OldNotificationPostsFeedTheLiveCardWithoutControls()
    {
        var model = new CallsModel();
        model.Notification(Json(new NotificationPost { Id = "n1", App = "Phone", Title = "Anna", Body = "Incoming call", Time = 10 }), "iPhone");
        Assert.Equal("ringing", model.Current?.State);
        Assert.Empty(model.Current!.Actions);
        Assert.Equal(10_000, model.Current.Since);
        model.Notification(Json(new NotificationDismiss { Id = "n1" }));
        Assert.Null(model.Current);

        model.Notification(Json(new NotificationPost { Id = "n2", App = "Phone", Title = "Anna", Body = "Missed call", Time = 20 }), "iPhone");
        Assert.True(model.Recent[0].Missed);
        Assert.Equal("Anna", model.Recent[0].Name);
        Assert.Equal("iPhone", model.Recent[0].Phone);
    }

    [Fact]
    public void ExternalIphoneCallSetsAndClearsByItsId()
    {
        var model = new CallsModel();
        var call = new PhoneCall("ancs-42", "ringing", "incoming", "", "Anna", "Phone", 1700000000000,
            new[] { "answer", "decline" });
        model.SetExternalCall(call);
        Assert.Equal("ancs-42", model.Current?.CallId);
        Assert.True(model.Current!.Can("answer"));
        model.ClearExternalCall("ancs-1");
        Assert.NotNull(model.Current);
        model.ClearExternalCalls();
        Assert.Null(model.Current);

        model.SetExternalCall(new PhoneCall("bad", "ringing", "incoming", "", null, null, 1, new[] { "dial" }));
        Assert.Null(model.Current);
    }

    sealed class HistoryRequest
    {
        public string? Cursor { get; set; }
        public int Limit { get; set; }
    }

    sealed class CommandRequest
    {
        public string? CallId { get; set; }
        public string? Action { get; set; }
        public string? Value { get; set; }
    }
}
