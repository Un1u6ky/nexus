namespace Nexus.PhoneNotifications;

/// <summary>One iPhone notification as the window and the toast show it.</summary>
public sealed record PhoneNotification(
    uint Uid,
    string AppIdentifier,
    string App,
    string Title,
    string Subtitle,
    string Message,
    DateTimeOffset Date,
    AncsCategory Category,
    bool Silent,
    bool PreExisting,
    string? PositiveLabel,
    string? NegativeLabel)
{
    /// Unique per iPhone connection: ANCS numbers restart when the iPhone reboots.
    public string Tag => $"ancs-{Uid}";

    public bool IsCall => Category == AncsCategory.IncomingCall;

    /// The heading. A message with no title falls back to the app.
    public string Heading => !string.IsNullOrWhiteSpace(Title) ? Title : App;

    /// Message preceded by the subtitle when there is one.
    public string Body => string.IsNullOrWhiteSpace(Subtitle) ? Message : string.IsNullOrWhiteSpace(Message) ? Subtitle : $"{Subtitle}\n{Message}";

    /// The one-time code in the text, when the message carries one.
    public string? Code => IsCall ? null : OneTimeCode.Find(Message);

    /// A notification without its labels still gets them when its flags allow the action.
    public static PhoneNotification From(AncsEvent ancs, AncsResponse response, string app)
    {
        var appId = response.Get(AncsAttribute.AppIdentifier);
        string? Label(AncsAttribute attribute, AncsEventFlags flag, string call, string other)
        {
            if (!ancs.Has(flag))
            {
                return null;
            }

            var text = response.Get(attribute);
            return string.IsNullOrWhiteSpace(text) ? ancs.Category == AncsCategory.IncomingCall ? call : other : text;
        }

        return new PhoneNotification(
            ancs.Uid,
            appId,
            string.IsNullOrWhiteSpace(app) ? AppFallback(appId) : app,
            response.Get(AncsAttribute.Title),
            response.Get(AncsAttribute.Subtitle),
            response.Get(AncsAttribute.Message),
            Ancs.ParseDate(response.Get(AncsAttribute.Date)) ?? DateTimeOffset.Now,
            ancs.Category,
            ancs.Has(AncsEventFlags.Silent),
            ancs.Has(AncsEventFlags.PreExisting),
            Label(AncsAttribute.PositiveActionLabel, AncsEventFlags.PositiveAction, "Answer", "OK"),
            Label(AncsAttribute.NegativeActionLabel, AncsEventFlags.NegativeAction, "Decline", "Clear"));
    }

    /// "com.apple.MobileSMS" becomes "MobileSMS" when the iPhone gives no display name.
    public static string AppFallback(string appIdentifier)
    {
        if (string.IsNullOrWhiteSpace(appIdentifier))
        {
            return "iPhone";
        }

        var dot = appIdentifier.LastIndexOf('.');
        return dot >= 0 && dot < appIdentifier.Length - 1 ? appIdentifier[(dot + 1)..] : appIdentifier;
    }
}

/// <summary>The newest notifications first, at most <see cref="Limit"/>. Not thread-safe: the window owns it.</summary>
public sealed class PhoneNotificationList
{
    public const int Limit = 100;

    readonly List<PhoneNotification> items = new();

    public IReadOnlyList<PhoneNotification> Items => items;

    /// Adds or replaces by uid. Returns true when it should show a toast: new and not left over from before the connection.
    /// A notification the iPhone delivers silently (a Focus is on) pops up too: otherwise it was seen only inside Nexus.
    public bool Put(PhoneNotification notification)
    {
        var index = items.FindIndex(item => item.Uid == notification.Uid);
        var fresh = index < 0;
        if (!fresh)
        {
            items.RemoveAt(index);
        }

        items.Insert(0, notification);
        items.Sort((a, b) => b.Date.CompareTo(a.Date));
        if (items.Count > Limit)
        {
            items.RemoveRange(Limit, items.Count - Limit);
        }

        return fresh && !notification.PreExisting;
    }

    public PhoneNotification? Find(uint uid) => items.FirstOrDefault(item => item.Uid == uid);

    public bool Remove(uint uid) => items.RemoveAll(item => item.Uid == uid) > 0;

    /// The iPhone renumbers its notifications after a reconnect, so the old ones go.
    public void Clear() => items.Clear();
}
