using Nexus.Protocol;

namespace Nexus.Calls;

/// A number this PC asked a phone to call.
public sealed record DialRecord(string Number, string? Name, string Phone, DateTimeOffset Date, bool Missed = false);

/// One entry of the phone's call log, newest first.
public sealed record HistoryItem(string Id, string Number, string? Name, string Direction, bool Missed, long Time, long Duration, string? Sim);

/// The live call state of a trusted phone. Actions lists what the phone can do with this call right now.
public sealed record PhoneCall(string CallId, string State, string Direction, string Number, string? Name, string? App,
    long Since, string[] Actions)
{
    public bool Can(string action) => Actions is not null && Actions.Contains(action) && action switch
    {
        "answer" or "decline" => State == "ringing",
        "hold" => State == "active",
        "resume" => State == "held",
        "mute" or "keypad" => State is "active" or "held",
        "end" => State is "active" or "held" or "dialing",
        "dial" => State is "ringing" or "dialing" or "active" or "held",
        _ => false,
    };
}

/// The recent numbers and call log of the Calls & Messages page. The phone shows its own Call prompt for
/// dial without the extension, so nothing is dialled without a tap there.
public sealed class CallsModel : PhoneRequests
{
    const long MaxTimestamp = 253_402_300_799_999;
    sealed class Cache
    {
        public List<DialRecord> Recent { get; set; } = [];
        public List<HistoryItem> History { get; set; } = [];
    }
    sealed record Reply(string? Reason, bool? Ok, string? Error, string? Cursor, HistoryItem[]? Items, bool Reset, string? Scope);
    readonly Cache cache;
    readonly string? file;
    readonly Dictionary<string, (string Action, string? Value)> commands = new();
    string? page;
    string? pageCursor;
    bool refresh;
    string? notificationID;

    public CallsModel(string? file = null)
    {
        this.file = file;
        cache = Read<Cache>(file);
        cache.Recent ??= [];
        cache.History ??= [];
        cache.Recent = cache.Recent.Where(item => item is { Number: not null, Phone: not null }).Take(30).ToList();
        cache.History = cache.History.Where(ValidHistory).DistinctBy(item => item.Id)
            .OrderByDescending(item => item.Time).Take(500).ToList();
    }

    public IReadOnlyList<DialRecord> Recent => cache.Recent;
    public IReadOnlyList<HistoryItem> History => cache.History;
    public string? Cursor { get; private set; }
    public string? HistoryStatus { get; private set; }
    public PhoneCall? Current { get; private set; }
    public bool Muted { get; private set; }
    public bool Loading => page != null;
    public bool Requested { get; private set; }
    /// Raised when Current changes, including when it becomes null.
    public event Action? LiveChanged;

    public void Dialed(CallDial dial, string phone, bool replies = false)
    {
        Remember(new DialRecord(dial.Number, dial.Name, phone, DateTimeOffset.Now));
        dial.RequestId = replies ? FeatureWire.RequestId() : null;
        Status = replies ? "Waiting for the phone…" : "Check the phone to continue.";
        if (dial.RequestId is string id)
        {
            Request(id, dial, error => Status = error, "dial");
        }
        else
        {
            Send?.Invoke(FeatureWire.Encode(dial));
            Notify();
        }
    }

    public void Remember(DialRecord item)
    {
        cache.Recent = cache.Recent.Prepend(item).Distinct().OrderByDescending(x => x.Date).Take(30).ToList();
        Save(file, cache);
        Notify();
    }

    public void Clear()
    {
        Complete(page);
        page = pageCursor = HistoryStatus = null;
        refresh = false;
        cache.Recent.Clear();
        cache.History.Clear();
        if (file != null) Delete(file);
        Notify();
    }

    public void Load(bool more = false)
    {
        if (Loading)
        {
            if (!more) refresh = true;
            return;
        }
        Requested = true;
        HistoryStatus = null;
        if (!more) Cursor = null;
        var asked = Cursor;
        pageCursor = asked;
        page = FeatureWire.RequestId();
        Request(page, new { feature = "calls", kind = "history-request", requestId = page, cursor = asked, limit = 100 },
            error =>
            {
                HistoryStatus = error;
                page = pageCursor = null;
                refresh = false;
            }, "history");
    }

    public void StateRequest() => Send?.Invoke(FeatureWire.Encode(new { feature = "calls", kind = "state-request" }));

    public void Command(PhoneCall call, string action, string? value = null)
    {
        if (Current is null || Current.CallId != call.CallId || !Current.Can(action)) return;
        if (!ValidCommand(action, value)) return;
        var requestId = FeatureWire.RequestId();
        Status = "Waiting for the phone…";
        commands[requestId] = (action, value);
        Request(requestId, new { feature = "calls", kind = "command", requestId, callId = call.CallId, action, value },
            error =>
            {
                commands.Remove(requestId);
                Status = error;
            }, "command");
    }

    public override void Disconnect()
    {
        base.Disconnect();
        Requested = false;
        var had = Current is not null;
        Current = null;
        Muted = false;
        notificationID = null;
        commands.Clear();
        if (had) LiveChanged?.Invoke();
        Notify();
    }

    public void Receive(string json)
    {
        if (FeatureWire.Envelope(json) is not { Feature: "calls" } envelope) return;
        if (envelope.Kind is "state" or "ringing" or "ended")
        {
            if (FeatureWire.Decode<PhoneCall>(json) is not { } call || !ValidCall(call, envelope.Kind)) return;
            if (call.State is "ended" or "idle")
            {
                if (call.State == "ended" && Current?.CallId != call.CallId) return;
                Current = null;
                Muted = false;
                notificationID = null;
                commands.Clear();
                LiveChanged?.Invoke();
                Notify();
                return;
            }
            var previous = Current;
            Current = call;
            if (previous?.CallId != call.CallId)
            {
                Muted = false;
                notificationID = null;
                commands.Clear();
            }
            LiveChanged?.Invoke();
            Notify();
            return;
        }
        if (FeatureWire.Decode<Reply>(json) is not { } reply) return;
        var id = envelope.RequestId;
        switch (envelope.Kind)
        {
            case "changed" when reply.Scope == "history" && Requested:
                Load();
                break;
            case "changed" when reply.Scope == "calls":
                StateRequest();
                break;
            case "error":
                if (id is null)
                {
                    Status = Reason(reply.Reason);
                    Notify();
                    break;
                }
                Fail(id, Reason(reply.Reason));
                break;
            case "result" when id != null && id != page && reply.Ok is bool ok:
                {
                    var kind = RequestKind(id);
                    if (!Complete(id)) break;
                    if (commands.Remove(id!, out var command) && kind == "command" && ok
                        && command.Action == "mute" && command.Value is "true" or "false")
                    {
                        var next = command.Value == "true";
                        if (Muted != next)
                        {
                            Muted = next;
                            LiveChanged?.Invoke();
                        }
                    }
                    Status = ok ? "Request accepted on the phone." : Reason(reply.Error);
                    Notify();
                    break;
                }
            case "history" when page != null && id == page && reply.Items is { Length: <= 200 } items
                && (reply.Cursor is null || ValidId(reply.Cursor))
                && items.All(ValidHistory) && Complete(id):
                {
                    var asked = pageCursor;
                    page = null;
                    pageCursor = null;
                    if (asked == null || reply.Reset) cache.History.Clear();
                    cache.History = items.Concat(cache.History).DistinctBy(x => x.Id)
                        .OrderByDescending(x => x.Time).Take(500).ToList();
                    Cursor = cache.History.Count < 500 && items.Length > 0
                        && reply.Cursor is { Length: > 0 } next && next != asked ? next : null;
                    HistoryStatus = null;
                    Save(file, cache);
                    Notify();
                    if (refresh)
                    {
                        refresh = false;
                        Load();
                    }
                    break;
                }
        }
    }

    /// Old notification posts have no call metadata or action IDs. Never infer controls from text.
    public void Notification(string json, string? phone = null)
    {
        if (FeatureWire.Envelope(json) is not { } envelope) return;
        if (envelope.Kind == "dismiss" && FeatureWire.Decode<NotificationDismiss>(json) is { } dismiss)
        {
            if (dismiss.Id == notificationID) DropNotification();
            return;
        }
        if (envelope.Kind != "post" || FeatureWire.Decode<NotificationPost>(json) is not { } post || post.Reply == true
            || post.Title is null || post.Body is null) return;
        var seconds = Math.Min(post.Time, (ulong)(MaxTimestamp / 1000));
        var time = (long)seconds * 1000;
        switch (post.Body.Trim().ToLowerInvariant())
        {
            case "missed call":
            case "пропущенный вызов":
            case "пропущенный звонок":
                if (notificationID == post.Id)
                {
                    notificationID = null;
                    Current = null;
                    Muted = false;
                    LiveChanged?.Invoke();
                }
                var number = CallDial.Clean(post.Title) == post.Title ? post.Title : "";
                Remember(new DialRecord(number, post.Title, phone ?? "", DateTimeOffset.FromUnixTimeMilliseconds(time), true));
                break;
            case "incoming call":
            case "входящий вызов":
            case "входящий звонок":
            case "ongoing call":
            case "текущий вызов":
                notificationID = post.Id;
                var active = post.Body.Trim().ToLowerInvariant() is "ongoing call" or "текущий вызов";
                Current = new PhoneCall(post.Id, active ? "active" : "ringing", "incoming", "", post.Title, post.App, time, []);
                LiveChanged?.Invoke();
                Notify();
                break;
        }
    }

    public void DropNotification()
    {
        if (notificationID is null) return;
        notificationID = null;
        Current = null;
        Muted = false;
        LiveChanged?.Invoke();
        Notify();
    }

    /// A call reported by an iPhone's ANCS notification, which has no calls-remote extension.
    public void SetExternalCall(PhoneCall call)
    {
        if (!ValidCall(call, "state")) return;
        var previous = Current;
        Current = call;
        if (previous?.CallId != call.CallId)
        {
            Muted = false;
            commands.Clear();
        }
        LiveChanged?.Invoke();
        Notify();
    }

    public void ClearExternalCall(string callId)
    {
        if (Current?.CallId != callId) return;
        Current = null;
        Muted = false;
        commands.Clear();
        LiveChanged?.Invoke();
        Notify();
    }

    public void ClearExternalCalls()
    {
        if (Current is null || !Current.CallId.StartsWith("ancs-", StringComparison.Ordinal)) return;
        Current = null;
        Muted = false;
        commands.Clear();
        LiveChanged?.Invoke();
        Notify();
    }

    /// The tel: link Windows opens for a dial request from another computer. Phone Link, or whichever
    /// app the person picked for tel: links, then places the call through the phone.
    public static string? TelLink(CallDial dial)
    {
        var number = new string(dial.Number.Where(c => !char.IsWhiteSpace(c)).ToArray());
        return CallDial.Clean(number) is null ? null : "tel:" + number;
    }

    static bool ValidId(string? text) => !string.IsNullOrEmpty(text)
        && FeatureWire.Utf8Length(text) <= 128 && !text.Any(char.IsControl);

    static bool Short(string? text, int max) => text is null || FeatureWire.Utf8Length(text) <= max;

    static bool Timestamp(long value) => value is >= 0 and <= MaxTimestamp;

    static bool NumberAllowed(string number) => number.Length > 0 && FeatureWire.Utf8Length(number) <= 64
        && number.Any(char.IsAsciiDigit)
        && number.All(c => c < 128 && (char.IsAsciiDigit(c) || " +-().*#,;".Contains(c)));

    static bool Caller(string? number) => number is not null && (number.Length == 0 || NumberAllowed(number));

    static bool ValidHistory(HistoryItem? item) => item is not null
        && ValidId(item.Id) && Caller(item.Number) && Short(item.Name, 256) && Short(item.Sim, 256)
        && item.Direction is "incoming" or "outgoing" && Timestamp(item.Time)
        && item.Duration is >= 0 and <= int.MaxValue;

    static bool ValidCall(PhoneCall call, string kind)
    {
        if (call is null || !ValidId(call.CallId) || !(call.State is "idle" or "ringing" or "dialing" or "active" or "held" or "ended")
            || (kind != "state" && call.State != kind) || !(call.Direction is "incoming" or "outgoing")
            || !Caller(call.Number) || !Short(call.Name, 256) || !Short(call.App, 256) || !Timestamp(call.Since)
            || call.Actions is null || call.Actions.Length > 7)
        {
            return false;
        }

        return call.Actions.All(action => action is "answer" or "decline" or "end" or "hold" or "resume" or "mute" or "keypad");
    }

    static bool ValidCommand(string action, string? value) => (action, value) switch
    {
        ("keypad", string key) => key.Length == 1 && "0123456789*#ABCD".Contains(key),
        ("mute", "true" or "false") => true,
        ("dial", string number) => NumberAllowed(number),
        ("answer" or "decline" or "end" or "hold" or "resume", null) => true,
        _ => false,
    };
}
