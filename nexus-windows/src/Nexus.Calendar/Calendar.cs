using Nexus.Protocol;

namespace Nexus.Calendar;

public static class CalendarDays
{
    /// Events grouped by the local day they start on, in order.
    public static List<(DateTime Day, List<CalendarEvent> Events)> Group(IEnumerable<CalendarEvent> events, TimeZoneInfo? zone = null)
    {
        zone ??= TimeZoneInfo.Local;
        return events
            .OrderBy(item => item.Start)
            .ThenBy(item => item.Title, StringComparer.Ordinal)
            .GroupBy(item => TimeZoneInfo.ConvertTime(DateTimeOffset.FromUnixTimeSeconds((long)item.Start), zone).Date)
            .OrderBy(group => group.Key)
            .Select(group => (group.Key, group.ToList()))
            .ToList();
    }

    /// The colour of a calendar from #RRGGBB, or null.
    public static (byte R, byte G, byte B)? Color(string? hex)
    {
        if (hex is not { Length: 7 } || hex[0] != '#' || !int.TryParse(hex[1..], System.Globalization.NumberStyles.HexNumber, null, out var value))
        {
            return null;
        }

        return ((byte)((value >> 16) & 0xFF), (byte)((value >> 8) & 0xFF), (byte)(value & 0xFF));
    }
}

/// The phone's calendar for the next two weeks, read while Nexus is open on the phone.
public sealed class CalendarBrowserModel
{
    public const int Days = 14;
    readonly List<CalendarEvent> incoming = new();
    string? request;

    public Guid? Phone { get; private set; }
    public IReadOnlyList<CalendarEvent> Events { get; private set; } = Array.Empty<CalendarEvent>();
    public DateTimeOffset? Updated { get; private set; }
    public string? Status { get; set; }
    public bool Loading { get; private set; }
    public Action<string, Guid>? Send { get; set; }
    public Action<TimeSpan, Action> After { get; set; } = (delay, action) => _ = Task.Delay(delay).ContinueWith(_ => action());
    public event Action? Changed;

    public void Load(Guid phone)
    {
        // Another phone's events must not stay on screen as if they were this one's.
        if (Phone != phone)
        {
            Events = Array.Empty<CalendarEvent>();
            Updated = null;
            Status = null;
        }

        Phone = phone;
        var message = CalendarRequest.Make(new DateTimeOffset(DateTime.Today), Days);
        request = message.RequestId;
        incoming.Clear();
        Loading = true;
        Send?.Invoke(FeatureWire.Encode(message), phone);
        Changed?.Invoke();
        After(TimeSpan.FromSeconds(8), () =>
        {
            if (request != message.RequestId || !Loading)
            {
                return;
            }

            Loading = false;
            Status = "The phone did not answer. Open Nexus on the phone and keep it on screen.";
            Changed?.Invoke();
        });
    }

    public void Receive(string json, Guid from)
    {
        if (from != Phone || FeatureWire.Envelope(json) is not { } envelope)
        {
            return;
        }

        if (envelope.Kind == "error")
        {
            Loading = false;
            Status = FeatureWire.Decode<FeatureError>(json) is { } error ? Explain(error.Reason) : null;
            Changed?.Invoke();
            return;
        }

        if (envelope.Kind != "items" || FeatureWire.Decode<CalendarItems>(json) is not { } reply || reply.RequestId != request)
        {
            return;
        }

        incoming.AddRange(reply.Items);
        if (reply.Total is int total && incoming.Count < total)
        {
            return;
        }

        Loading = false;
        Events = incoming.ToList();
        Updated = DateTimeOffset.Now;
        Status = Events.Count == 0 ? $"No events in the next {Days} days." : null;
        Changed?.Invoke();
    }

    public static string Explain(string reason) => reason switch
    {
        "disabled" => "The calendar is not shared on the phone. Turn on Calendar in Nexus on the phone, under Settings › Share from this phone.",
        "denied" => "The phone has no access to Calendars. Allow it on an iPhone in Settings › Nexus › Calendars, on Android in Settings › Apps › Nexus › Permissions.",
        _ => reason,
    };
}
