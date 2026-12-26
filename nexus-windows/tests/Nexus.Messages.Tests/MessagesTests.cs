using Nexus.Calls;
using Nexus.Messages;
using Nexus.Protocol;
using Xunit;

namespace Nexus.Messages.Tests;

public class MessagesTests
{
    static string Json(object value) => FeatureWire.Encode(value);

    static string RequestId(string json) => FeatureWire.Envelope(json)?.RequestId ?? "";

    static MessagesModel Model(List<string> sent, List<Action>? later = null, string? file = null) => new(file)
    {
        Send = sent.Add,
        After = (_, action) =>
        {
            if (later is not null) later.Add(action);
        },
    };

    static object ThreadsPage(string requestId, string? cursor, params SmsThread[] items) =>
        new { feature = "messages", kind = "threads", requestId, cursor, items };

    static object ThreadPage(string requestId, string threadId, string? cursor, params Sms[] items) =>
        new { feature = "messages", kind = "thread", requestId, threadId, cursor, items };

    static void LoadThreads(MessagesModel model, List<string> sent, params SmsThread[] threads)
    {
        model.Load();
        var request = Assert.Single(sent);
        model.Receive(Json(ThreadsPage(RequestId(request), null, threads)));
    }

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

    [Fact]
    public void ComposeSavesDraftsAndWaitsOnlyWithExtension()
    {
        var file = Path.Combine(Path.GetTempPath(), $"nexus-messages-{Guid.NewGuid():N}.json");
        try
        {
            var sent = new List<string>();
            var model = Model(sent, file: file);
            model.Compose(MessageCompose.Make(new[] { "+3120555" }, "On my way"), replies: false);
            var legacy = Assert.Single(sent);
            Assert.Equal("compose", FeatureWire.Envelope(legacy)?.Kind);
            Assert.Null(FeatureWire.Decode<MessageCompose>(legacy)?.RequestId);
            Assert.Equal("Check the phone to continue.", model.Status);
            Assert.Equal("", model.Body);

            var reloaded = Model(sent, file: file);
            var draft = Assert.Single(reloaded.Drafts);
            Assert.Equal("On my way", draft.Body);
            Assert.Equal(new[] { "+3120555" }, draft.Recipients);

            sent.Clear();
            reloaded.Compose(MessageCompose.Make(new[] { "+3120555" }, "Hello"), replies: true);
            var confirmed = Assert.Single(sent);
            var requestId = RequestId(confirmed);
            Assert.NotEmpty(requestId);
            Assert.Equal(requestId, FeatureWire.Decode<MessageCompose>(confirmed)?.RequestId);
            reloaded.Receive(Json(new { feature = "messages", kind = "result", requestId, ok = true }));
            Assert.Equal("Opened on the phone.", reloaded.Status);
        }
        finally
        {
            PhoneRequests.Delete(file);
        }
    }

    [Fact]
    public void ThreadsAndMessagesPageWithCursors()
    {
        var sent = new List<string>();
        var model = Model(sent);
        model.Load();
        var firstRequest = DecodeRequest(sent[^1]);
        Assert.Equal("threads-request", firstRequest.Kind);
        Assert.Null(firstRequest.Cursor);
        Assert.Equal(50, firstRequest.Limit);
        var requestId = RequestId(sent[^1]);
        model.Receive(Json(ThreadsPage(requestId, "c1",
            new SmsThread("7", "+3120", "Anna", "Hi", 2000, 2),
            new SmsThread("8", "+3160", null, "Yo", 1000, 0))));

        Assert.True(model.Available);
        Assert.Equal("c1", model.Cursor);
        Assert.Equal(new[] { "7", "8" }, model.Threads.Select(thread => thread.ThreadId));

        sent.Clear();
        model.Select(model.Threads[0]);
        var threadRequest = DecodeRequest(sent[^1]);
        Assert.Equal("thread-request", threadRequest.Kind);
        Assert.Equal("7", threadRequest.ThreadId);
        Assert.Null(threadRequest.Before);
        model.Receive(Json(ThreadPage(RequestId(sent[^1]), "7", "m1",
            new Sms("m2", "+3120", "Second", 2000, "incoming", null),
            new Sms("m1", "+3120", "First", 1000, "incoming", null))));
        Assert.Equal(new[] { "m1", "m2" }, model.Conversation().Select(sms => sms.MessageId));
        Assert.Equal("m1", model.Before);

        sent.Clear();
        model.Select(model.Selected, more: true);
        var olderRequest = DecodeRequest(sent[^1]);
        Assert.Equal("m1", olderRequest.Before);
        model.Receive(Json(ThreadPage(RequestId(sent[^1]), "7", null,
            new Sms("m0", "+3120", "Older", 500, "incoming", null))));
        Assert.Null(model.Before);
        Assert.Equal(new[] { "m0", "m1", "m2" }, model.Conversation().Select(sms => sms.MessageId));
    }

    [Fact]
    public void ThreadCursorMustMatchAndResetReplacesTheCache()
    {
        var sent = new List<string>();
        var model = Model(sent);
        model.Load();
        var requestId = RequestId(sent[^1]);
        model.Receive(Json(ThreadsPage(requestId, "same",
            new SmsThread("7", "+3120", "Anna", "Hi", 2000, 0))));

        sent.Clear();
        model.Load(true);
        var request = Assert.Single(sent);
        model.Receive(Json(ThreadsPage(RequestId(request), "same",
            new SmsThread("7", "+3120", "Anna", "Hi", 2000, 0))));
        Assert.Null(model.Cursor);

        sent.Clear();
        model.Load();
        model.Receive(Json(ThreadsPage(RequestId(sent[^1]), null,
            new SmsThread("9", "+3160", null, "Fresh", 3000, 0))));
        Assert.Equal(new[] { "9" }, model.Threads.Select(thread => thread.ThreadId));

        sent.Clear();
        model.Load();
        var reset = Assert.Single(sent);
        model.Receive(Json(new
        {
            feature = "messages",
            kind = "threads",
            requestId = RequestId(reset),
            reset = true,
            items = new[] { new SmsThread("10", "+3170", null, "New", 4000, 1) },
        }));
        Assert.Equal(new[] { "10" }, model.Threads.Select(thread => thread.ThreadId));
    }

    [Fact]
    public void BadPagesAndMessagesAreIgnored()
    {
        var sent = new List<string>();
        var model = Model(sent);
        model.Load();
        var requestId = RequestId(sent[^1]);
        model.Receive(Json(ThreadsPage(requestId, null,
            new SmsThread("7", "+3120", "Anna", new string('x', 4097), 2000, 0))));
        Assert.False(model.Available);
        Assert.Empty(model.Threads);

        model.Receive(Json(ThreadsPage(requestId, null, new SmsThread("7", "", null, "Hi", 2000, 0))));
        Assert.Empty(model.Threads);
        model.Receive(Json(ThreadsPage(requestId, null, new SmsThread("7", "+3120", null, "Hi", 2000, -1))));
        Assert.Empty(model.Threads);
    }

    [Fact]
    public void SendTracksSentDeliveredAndFailedHonestly()
    {
        var sent = new List<string>();
        var model = Model(sent);
        LoadThreads(model, sent, new SmsThread("7", "+3120", "Anna", "Hi", 2000, 0));
        model.Select(model.Threads[0]);
        model.Receive(Json(ThreadPage(RequestId(sent[^1]), "7", null,
            new Sms("m1", "+3120", "Hi", 1000, "incoming", null))));

        sent.Clear();
        model.Body = "Hello";
        model.SendSms("+3120", "Hello");
        var send = Assert.Single(sent);
        var envelope = FeatureWire.Envelope(send);
        Assert.Equal("send", envelope?.Kind);
        var requestId = RequestId(send);
        var request = FeatureWire.Decode<SendRequest>(send);
        Assert.Equal(new[] { "+3120" }, request?.Recipients);
        Assert.Equal("Hello", request?.Body);
        Assert.Equal("7", request?.ThreadId);
        Assert.Equal("sending", model.Outbox[^1].Message.State);
        Assert.Equal("", model.Body);

        model.Receive(Json(new { feature = "messages", kind = "status", messageId = requestId, state = "sent" }));
        Assert.Equal("sent", model.Outbox[^1].Message.State);
        model.Receive(Json(new { feature = "messages", kind = "status", messageId = requestId, state = "delivered" }));
        Assert.Equal("delivered", model.Outbox[^1].Message.State);
        model.Receive(Json(new { feature = "messages", kind = "status", messageId = requestId, state = "sent" }));
        Assert.Equal("delivered", model.Outbox[^1].Message.State);
        model.Receive(Json(new { feature = "messages", kind = "status", messageId = requestId, state = "failed", error = "permission" }));
        Assert.Equal("delivered", model.Outbox[^1].Message.State);

        var messages = model.Conversation().ToList();
        Assert.Equal("Hello", messages[^1].Body);
        Assert.Equal("outgoing", messages[^1].Direction);
        Assert.Equal("delivered", messages[^1].State);
    }

    [Fact]
    public void SendFailureAndTimeoutAreDistinct()
    {
        var sent = new List<string>();
        var later = new List<Action>();
        var model = Model(sent, later);
        LoadThreads(model, sent);
        later.Clear();
        sent.Clear();
        model.SendSms("+3120", "Hello");
        var requestId = RequestId(sent[^1]);
        Assert.Single(later);
        model.Receive(Json(new { feature = "messages", kind = "error", requestId, reason = "disabled" }));
        Assert.Equal("failed", model.Outbox[^1].Message.State);
        Assert.Equal("Sharing is off on the phone.", model.Status);

        sent.Clear();
        later.Clear();
        model.SendSms("+3120", "Again");
        Assert.Single(later);
        later[0]();
        Assert.Equal("unknown", model.Outbox[^1].Message.State);
        Assert.Equal("The phone did not respond.", model.Status);
    }

    [Fact]
    public void IncomingAddsToTheThreadAndRaisesTheNoticeOnce()
    {
        var sent = new List<string>();
        var model = Model(sent);
        var notices = 0;
        model.Incoming += () => notices++;
        model.Receive(Json(new
        {
            feature = "messages",
            kind = "incoming",
            threadId = "7",
            message = new Sms("m1", "+3120", "Hi", 1000, "incoming", null),
        }));
        Assert.Equal(1, notices);
        var thread = Assert.Single(model.Threads);
        Assert.Equal(1, thread.Unread);
        Assert.Equal("Hi", thread.Body);
        Assert.Equal("+3120", thread.Address);

        model.Receive(Json(new
        {
            feature = "messages",
            kind = "incoming",
            threadId = "7",
            message = new Sms("m1", "+3120", "Hi", 1000, "incoming", null),
        }));
        Assert.Equal(1, notices);
        Assert.Equal(1, Assert.Single(model.Threads).Unread);

        model.Receive(Json(new
        {
            feature = "messages",
            kind = "incoming",
            threadId = "7",
            message = new Sms("m2", "+3120", "Again", 2000, "incoming", null),
        }));
        Assert.Equal(2, notices);
        Assert.Equal(2, Assert.Single(model.Threads).Unread);

        model.Receive(Json(new
        {
            feature = "messages",
            kind = "incoming",
            threadId = "7",
            message = new Sms("m3", "+3120", "Wrong way", 3000, "outgoing", null),
        }));
        Assert.Equal(2, notices);
    }

    [Fact]
    public void ReloadMarksUnsettledSendsUnknownAndClearDeletesFile()
    {
        var file = Path.Combine(Path.GetTempPath(), $"nexus-messages-{Guid.NewGuid():N}.json");
        try
        {
            var sent = new List<string>();
            var model = Model(sent, file: file);
            LoadThreads(model, sent);
            model.SendSms("+3120", "Hello");
            Assert.Equal("sending", model.Outbox[^1].Message.State);

            var reloaded = new MessagesModel(file);
            Assert.Equal("unknown", Assert.Single(reloaded.Outbox).Message.State);
            reloaded.Clear();
            Assert.Empty(reloaded.Outbox);
            Assert.False(File.Exists(file));

            reloaded.SendSms("+3120", "After clear");
            Assert.Empty(reloaded.Outbox);
        }
        finally
        {
            PhoneRequests.Delete(file);
        }
    }

    [Fact]
    public void StateLabelsMatchTheSpec()
    {
        Assert.Equal("Sending…", MessagesModel.StateLabel("sending"));
        Assert.Equal("Sent", MessagesModel.StateLabel("sent"));
        Assert.Equal("Delivered", MessagesModel.StateLabel("delivered"));
        Assert.Equal("Not delivered", MessagesModel.StateLabel("failed"));
        Assert.Equal("Status unknown", MessagesModel.StateLabel("unknown"));
        Assert.Equal("", MessagesModel.StateLabel(null));
    }

    [Fact]
    public void CanSendNeedsOnePhoneNumberAndText()
    {
        Assert.True(MessagesModel.CanSend("+31 20 555", "Hello"));
        Assert.False(MessagesModel.CanSend("+3120, +3160", "Hello"));
        Assert.False(MessagesModel.CanSend("anna@example.com", "Hello"));
        Assert.False(MessagesModel.CanSend("+3120", "  "));
        Assert.False(MessagesModel.CanSend("+3120", new string('x', 4097)));
        Assert.False(MessagesModel.CanSend(" +3120", "Hello"));
    }

    sealed class JsonRequest
    {
        public string? Kind { get; set; }
        public string? Cursor { get; set; }
        public string? Before { get; set; }
        public string? ThreadId { get; set; }
        public int Limit { get; set; }
    }

    static JsonRequest DecodeRequest(string json) => FeatureWire.Decode<JsonRequest>(json)!;

    sealed class SendRequest
    {
        public List<string> Recipients { get; set; } = new();
        public string? Body { get; set; }
        public string? ThreadId { get; set; }
    }
}
