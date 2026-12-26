using Nexus.Protocol;
using Nexus.Calls;

namespace Nexus.Messages;

public static class MessageDraft
{
    /// Recipients from a comma or semicolon separated field: phone numbers and email addresses.
    public static List<string> Recipients(string field) => field
        .Split(new[] { ',', ';', '\n' }, StringSplitOptions.RemoveEmptyEntries)
        .Select(item => item.Trim())
        .Select(item => item.Contains('@') ? (item.Length <= 128 ? item : null) : CallDial.Clean(item))
        .Where(item => !string.IsNullOrEmpty(item))
        .Select(item => item!)
        .ToList();

    /// The recipients and text from an sms: link, as other apps pass it.
    public static MessageCompose? Parse(string link)
    {
        if (!link.StartsWith("sms:", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        var raw = link[4..].Trim('/');
        var question = raw.IndexOf('?');
        var people = question >= 0 ? raw[..question] : raw;
        var body = "";
        if (question >= 0)
        {
            foreach (var pair in raw[(question + 1)..].Split('&'))
            {
                var equals = pair.IndexOf('=');
                if (equals > 0 && pair[..equals].Equals("body", StringComparison.OrdinalIgnoreCase))
                {
                    body = Unescape(pair[(equals + 1)..].Replace('+', ' '));
                }
            }
        }

        var recipients = Recipients(Unescape(people));
        return recipients.Count == 0 && body.Length == 0 ? null : MessageCompose.Make(recipients, body);
    }

    /// The sms: link Windows opens for a compose request from another computer.
    public static string Link(MessageCompose compose)
    {
        var link = "sms:" + string.Join(",", compose.Recipients);
        if (compose.Body.Length > 0)
        {
            link += "?body=" + Uri.EscapeDataString(compose.Body);
        }

        return link;
    }

    static string Unescape(string text)
    {
        try
        {
            return Uri.UnescapeDataString(text);
        }
        catch (Exception)
        {
            return text;
        }
    }
}

public sealed record SmsThread(string ThreadId, string Address, string? Name, string Body, long Time, int Unread);
public sealed record Sms(string MessageId, string Address, string Body, long Time, string Direction, string? State);
public sealed record Outgoing(string? ThreadId, Sms Message);

public sealed class MessagesModel : PhoneRequests
{
    const long MaxTimestamp = 253_402_300_799_999;
    sealed class Cache
    {
        public List<SmsThread> Threads { get; set; } = [];
        public Dictionary<string, List<Sms>> Conversations { get; set; } = new();
        public List<Outgoing> Outbox { get; set; } = [];
        public List<MessageCompose> Drafts { get; set; } = [];
    }

    sealed record Reply(string? ThreadId, string? MessageId, string? State, string? Reason, bool? Ok, string? Scope,
        string? Cursor, Sms? Message, bool Reset = false, string? Error = null);
    sealed record Page<T>(T[]? Items);
    readonly Cache cache;
    readonly string? file;
    string? threadsRequest, threadRequest;
    string? threadsCursorAsked, threadCursorAsked;
    bool refresh;

    public MessagesModel(string? file = null)
    {
        this.file = file;
        cache = Read<Cache>(file);
        cache.Threads ??= [];
        cache.Conversations ??= new();
        cache.Outbox ??= [];
        cache.Drafts ??= [];
        cache.Threads = cache.Threads.Where(ValidThread).DistinctBy(item => item.ThreadId)
            .OrderByDescending(item => item.Time).Take(2000).ToList();
        cache.Drafts = cache.Drafts.Where(item => item is { Recipients: not null, Body: not null }).Take(30).ToList();
        if (cache.Conversations != null)
        {
            foreach (var key in cache.Conversations.Keys.ToArray())
            {
                var items = cache.Conversations[key];
                cache.Conversations[key] = (items ?? []).Where(ValidSms)
                    .GroupBy(item => item.MessageId).Select(group => group.First())
                    .OrderByDescending(item => item.Time).Take(4000).ToList();
            }
        }
        var changed = false;
        for (var index = 0; index < cache.Outbox.Count; index++)
        {
            var item = cache.Outbox[index];
            if (item?.Message is null || !ValidStoredSms(item.Message))
            {
                cache.Outbox.RemoveAt(index--);
                changed = true;
                continue;
            }
            if (item.Message.State == "sending")
            {
                cache.Outbox[index] = item with { Message = item.Message with { State = "unknown" } };
                changed = true;
            }
        }
        if (cache.Outbox.Count > 500)
        {
            cache.Outbox.RemoveRange(0, cache.Outbox.Count - 500);
            changed = true;
        }
        if (changed) Save(file, cache);
    }

    public IReadOnlyList<MessageCompose> Drafts => cache.Drafts;
    public IReadOnlyList<SmsThread> Threads => cache.Threads;
    public IReadOnlyList<Outgoing> Outbox => cache.Outbox;
    public string? Cursor { get; private set; }
    public string? Before { get; private set; }
    public SmsThread? Selected { get; private set; }
    public bool Requested { get; private set; }
    public bool Available { get; private set; }
    public string? SyncStatus { get; private set; }
    public bool Loading => threadsRequest != null || threadRequest != null;
    public bool HasMoreThreads => Cursor is not null;
    public bool HasMoreMessages => Before is not null;
    public event Action? Incoming;
    public event Action<SmsThread, Sms>? IncomingSms;
    public string To { get; set; } = "";
    public string Body { get; set; } = "";

    public IEnumerable<Sms> Conversation()
    {
        var stored = Selected != null ? cache.Conversations.GetValueOrDefault(Selected.ThreadId) : null;
        return cache.Outbox.Where(x => Selected == null ? x.ThreadId == null :
                x.ThreadId == Selected.ThreadId || (x.ThreadId == null && x.Message.Address == Selected.Address))
            .Select(x => x.Message).Concat(stored ?? []).DistinctBy(x => x.MessageId).OrderBy(x => x.Time);
    }

    public void Fill(MessageCompose compose)
    {
        Select(null);
        To = string.Join(", ", compose.Recipients);
        Body = compose.Body;
        Notify();
    }

    public void Compose(MessageCompose compose, bool replies)
    {
        cache.Drafts = cache.Drafts.Prepend(compose).Take(30).ToList();
        compose.RequestId = replies ? FeatureWire.RequestId() : null;
        Save(file, cache);
        Body = "";
        Status = replies ? "Waiting for the phone…" : "Check the phone to continue.";
        if (compose.RequestId is string id)
        {
            Request(id, compose, error => Status = error, "compose");
        }
        else
        {
            Send?.Invoke(FeatureWire.Encode(compose));
            Notify();
        }
    }

    public static bool CanSend(string address, string body) => CallDial.Clean(address) == address && address.Length > 0
        && !address.Contains(',') && !address.Contains(';') && !string.IsNullOrWhiteSpace(body)
        && FeatureWire.Utf8Length(body) <= 4096;

    /// The status shown under an outgoing SMS. Only a delivery report makes it Delivered.
    public static string StateLabel(string? state) => state switch
    {
        "sending" => "Sending…",
        "sent" => "Sent",
        "delivered" => "Delivered",
        "failed" => "Not delivered",
        "unknown" => "Status unknown",
        _ => "",
    };

    public void SendSms(string address, string body)
    {
        if (!Available || !CanSend(address, body)) return;
        var threadId = Selected?.Address == address ? Selected.ThreadId : null;
        var requestId = FeatureWire.RequestId();
        cache.Outbox.Add(new Outgoing(threadId, new Sms(requestId, address, body, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), "outgoing", "sending")));
        if (cache.Outbox.Count > 500)
        {
            cache.Outbox.RemoveRange(0, cache.Outbox.Count - 500);
        }
        Body = "";
        Status = null;
        Save(file, cache);
        Request(requestId, new { feature = "messages", kind = "send", requestId, threadId, recipients = new[] { address }, body },
            error =>
            {
                Status = error;
                SetState(requestId, error == "The phone did not respond." ? "unknown" : "failed");
            }, "send");
    }

    public void Clear()
    {
        CancelPending();
        threadsRequest = threadRequest = threadsCursorAsked = threadCursorAsked = null;
        refresh = false;
        Requested = Available = false;
        Cursor = Before = null;
        Selected = null;
        To = Body = "";
        Status = SyncStatus = null;
        cache.Threads.Clear();
        cache.Conversations.Clear();
        cache.Outbox.Clear();
        cache.Drafts.Clear();
        if (file != null) Delete(file);
        Notify();
    }

    void SetState(string id, string state)
    {
        var index = cache.Outbox.FindIndex(x => x.Message.MessageId == id);
        if (index < 0) return;
        var item = cache.Outbox[index];
        if (item.Message.State is "delivered" or "failed" || item.Message.State == state) return;
        cache.Outbox[index] = item with { Message = item.Message with { State = state } };
        Save(file, cache);
    }

    public void Load(bool more = false)
    {
        if (threadsRequest != null)
        {
            if (!more) refresh = true;
            return;
        }
        Requested = true;
        SyncStatus = null;
        if (!more) Cursor = null;
        var asked = Cursor;
        threadsCursorAsked = asked;
        threadsRequest = FeatureWire.RequestId();
        Request(threadsRequest, new { feature = "messages", kind = "threads-request", requestId = threadsRequest, cursor = asked, limit = 50 },
            error =>
            {
                threadsRequest = null;
                threadsCursorAsked = null;
                Available = refresh = false;
                Select(null);
                SyncStatus = error;
            }, "threads");
    }

    public void Select(SmsThread? thread, bool more = false)
    {
        Complete(threadRequest);
        threadRequest = null;
        threadCursorAsked = null;
        if (!more) Before = null;
        if (thread != Selected)
        {
            To = thread?.Address ?? "";
            Body = "";
        }
        Selected = thread;
        if (thread == null || !Available)
        {
            Notify();
            return;
        }
        var asked = Before;
        threadRequest = FeatureWire.RequestId();
        threadCursorAsked = asked;
        Request(threadRequest, new { feature = "messages", kind = "thread-request", requestId = threadRequest,
            threadId = thread.ThreadId, before = asked, limit = 50 },
            error =>
            {
                threadRequest = null;
                threadCursorAsked = null;
                SyncStatus = error;
            }, "thread");
    }

    public override void Disconnect()
    {
        base.Disconnect();
        Requested = Available = false;
        threadsRequest = threadRequest = threadsCursorAsked = threadCursorAsked = null;
        refresh = false;
        Select(null);
    }

    public void Receive(string json)
    {
        if (FeatureWire.Envelope(json) is not { Feature: "messages" } envelope ||
            FeatureWire.Decode<Reply>(json) is not { } reply) return;
        var id = envelope.RequestId;
        switch (envelope.Kind)
        {
            case "error":
                if (id is null)
                {
                    Status = Reason(reply.Reason);
                    Notify();
                    return;
                }
                Fail(id, Reason(reply.Reason));
                return;
            case "changed" when reply.Scope == "threads":
                Load();
                if (Selected is { } selected) Select(selected);
                return;
            case "status" or "result" when reply.MessageId is { } messageId && ValidId(messageId)
                && reply.State is "sent" or "delivered" or "failed"
                && cache.Outbox.Any(x => x.Message.MessageId == messageId):
                Complete(messageId);
                if (id != null && id != messageId) Complete(id);
                SetState(messageId, reply.State!);
                Status = reply.State == "failed"
                    ? (reply.Error is { Length: > 0 } ? Reason(reply.Error) : "Not delivered.")
                    : null;
                break;
            case "result" when reply.Ok == false && id != null
                && cache.Outbox.Any(x => x.Message.MessageId == id):
                Complete(id);
                SetState(id, "failed");
                Status = Reason(reply.Error);
                break;
            case "result" when reply.Ok != null && id != null && id != threadRequest && id != threadsRequest
                && !cache.Outbox.Any(x => x.Message.MessageId == id) && Complete(id):
                Status = reply.Ok == true ? "Opened on the phone." : Reason(reply.Error);
                break;
            case "threads" when threadsRequest != null && id == threadsRequest:
                {
                    if (FeatureWire.Decode<Page<SmsThread>>(json)?.Items is not { Length: <= 200 } threads
                        || !threads.All(ValidThread) || !ValidCursor(reply.Cursor)
                        || envelope.RequestId is null || !Complete(envelope.RequestId))
                    {
                        return;
                    }
                    var asked = threadsCursorAsked;
                    threadsRequest = null;
                    threadsCursorAsked = null;
                    Available = true;
                    SyncStatus = null;
                    if (asked == null || reply.Reset) cache.Threads.Clear();
                    cache.Threads = threads.Concat(cache.Threads).DistinctBy(x => x.ThreadId)
                        .OrderByDescending(x => x.Time).Take(2000).ToList();
                    Cursor = cache.Threads.Count < 2000 && threads.Length > 0
                        && reply.Cursor is { Length: > 0 } next && next != asked ? next : null;
                    if (Selected is { } currentSelected
                        && cache.Threads.FirstOrDefault(item => item.ThreadId == currentSelected.ThreadId) is { } updated)
                    {
                        Selected = updated;
                    }
                    Save(file, cache);
                    if (refresh)
                    {
                        refresh = false;
                        Load();
                    }
                    break;
                }
            case "thread" when threadRequest != null && id == threadRequest && Selected is { } openThread:
                {
                    if (reply.ThreadId != openThread.ThreadId
                        || FeatureWire.Decode<Page<Sms>>(json)?.Items is not { Length: <= 200 } items
                        || !items.All(ValidSms) || !ValidCursor(reply.Cursor)
                        || envelope.RequestId is null || !Complete(envelope.RequestId))
                    {
                        return;
                    }
                    var asked = threadCursorAsked;
                    threadRequest = null;
                    threadCursorAsked = null;
                    if (asked == null || reply.Reset)
                    {
                        cache.Conversations.Remove(openThread.ThreadId);
                    }
                    var previous = cache.Conversations.GetValueOrDefault(openThread.ThreadId) ?? [];
                    var merged = items.Concat(previous).DistinctBy(x => x.MessageId)
                        .OrderByDescending(x => x.Time).Take(4000).ToList();
                    cache.Conversations[openThread.ThreadId] = merged;
                    Before = merged.Count < 4000 && items.Length > 0
                        && reply.Cursor is { Length: > 0 } next && next != asked ? next : null;
                    Save(file, cache);
                    break;
                }
            case "incoming" when reply.ThreadId is { } key && ValidId(key)
                && reply.Message is { Direction: "incoming" } sms && ValidSms(sms):
                {
                    if (!cache.Conversations.TryGetValue(key, out var messages))
                    {
                        cache.Conversations[key] = messages = [];
                    }
                    if (messages.Any(x => x.MessageId == sms.MessageId)) return;
                    messages.Add(sms);
                    if (messages.Count > 4000)
                    {
                        var keep = messages.OrderByDescending(x => x.Time).Take(4000).ToList();
                        cache.Conversations[key] = messages = keep;
                    }
                    var old = cache.Threads.FirstOrDefault(x => x.ThreadId == key);
                    if (old != null) cache.Threads.Remove(old);
                    var thread = new SmsThread(key, sms.Address, old?.Name, sms.Body, sms.Time, (old?.Unread ?? 0) + 1);
                    cache.Threads.Insert(0, thread);
                    if (cache.Threads.Count > 2000) cache.Threads.RemoveRange(2000, cache.Threads.Count - 2000);
                    Save(file, cache);
                    Incoming?.Invoke();
                    IncomingSms?.Invoke(thread, sms);
                    break;
                }
            default: return;
        }
        Notify();
    }

    static bool ValidId(string? text) => !string.IsNullOrEmpty(text)
        && FeatureWire.Utf8Length(text) <= 128 && !text.Any(char.IsControl);

    static bool Short(string? text, int max) => text is null || FeatureWire.Utf8Length(text) <= max;

    static bool Timestamp(long value) => value is >= 0 and <= MaxTimestamp;

    static bool ValidCursor(string? cursor) => cursor is null || ValidId(cursor);

    static bool ValidSms(Sms? item) => item is { Address: not null, Body: not null, Direction: "incoming" or "outgoing" }
        && ValidId(item.MessageId) && ValidId(item.Address) && Short(item.Body, 4096) && Timestamp(item.Time)
        && item.State is null or "sent" or "delivered" or "failed";

    static bool ValidStoredSms(Sms? item) => ValidSms(item is null ? null : item with
    {
        State = item.State is "sending" or "unknown" ? null : item.State,
    }) && item!.State is null or "sent" or "delivered" or "failed" or "sending" or "unknown";

    static bool ValidThread(SmsThread? item) => item is { Address: not null, Body: not null }
        && ValidId(item.ThreadId) && ValidId(item.Address) && Short(item.Name, 256)
        && Short(item.Body, 4096) && Timestamp(item.Time) && item.Unread >= 0;
}
