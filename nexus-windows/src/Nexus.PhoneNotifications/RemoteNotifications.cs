using Nexus.Protocol;

namespace Nexus.PhoneNotifications;

/// A notification that a trusted device shared over Nexus (an Android phone does that), not over ANCS.
public sealed record ReceivedNotification(string Id, string PeerName, string App, string Title, string Body, DateTimeOffset Date)
{
    /// A Windows toast tag is at most 64 characters, the id up to 128.
    public string Tag => "nexus-" + Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(PeerName + "\n" + Id)))[..32];

    public string Caption => string.IsNullOrEmpty(App) ? PeerName : $"{App} · {PeerName}";

    /// The one-time code in the text, when the message carries one.
    public string? Code => OneTimeCode.Find(Body) ?? OneTimeCode.Find(Title);
}

/// The notifications that came as feature messages: the newest first, at most 100, one per id.
public sealed class RemoteNotificationList
{
    public const int Limit = 100;
    readonly List<ReceivedNotification> items = new();

    public IReadOnlyList<ReceivedNotification> Items => items;

    /// Applies a post or a dismiss. The answer is the new notification to show as a toast, or the one to
    /// take away (Removed), or nothing.
    public (ReceivedNotification? Posted, ReceivedNotification? Removed) Receive(string json, string from)
    {
        if (FeatureWire.Envelope(json) is not { } envelope)
        {
            return (null, null);
        }

        if (envelope.Kind == "dismiss")
        {
            if (FeatureWire.Decode<NotificationDismiss>(json) is not { } dismiss)
            {
                return (null, null);
            }

            var gone = items.FirstOrDefault(item => item.Id == dismiss.Id && item.PeerName == from);
            if (gone is not null)
            {
                items.Remove(gone);
            }

            return (null, gone);
        }

        if (envelope.Kind != "post" || FeatureWire.Decode<NotificationPost>(json) is not { } post)
        {
            return (null, null);
        }

        var item = new ReceivedNotification(
            post.Id,
            from,
            Cut(post.App, 128),
            Cut(post.Title, 256),
            Cut(post.Body, 4096),
            DateTimeOffset.FromUnixTimeSeconds((long)Math.Min(post.Time, (ulong)DateTimeOffset.MaxValue.ToUnixTimeSeconds())));
        items.RemoveAll(old => old.Id == item.Id && old.PeerName == from);
        items.Insert(0, item);
        if (items.Count > Limit)
        {
            items.RemoveRange(Limit, items.Count - Limit);
        }

        return (item, null);
    }

    public void Clear() => items.Clear();

    static string Cut(string text, int count) => text.Length <= count ? text : text[..count];
}
