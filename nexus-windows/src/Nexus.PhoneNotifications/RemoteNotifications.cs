using Nexus.Protocol;

namespace Nexus.PhoneNotifications;

/// A notification that a trusted device shared over Nexus (an Android phone does that), not over ANCS.
/// PeerId is the device to send a reply to; CanReply says the phone's app takes a typed answer.
public sealed record ReceivedNotification(string Id, string PeerName, string App, string Title, string Body, DateTimeOffset Date, Guid PeerId = default, bool CanReply = false)
{
    /// A Windows toast tag is at most 64 characters, the id up to 128.
    public string Tag => "nexus-" + Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(PeerName + "\n" + Id)))[..32];

    public string Caption => string.IsNullOrEmpty(App) ? PeerName : $"{App} · {PeerName}";

    /// The one-time code in the text, when the message carries one.
    public string? Code => OneTimeCode.Find(Body) ?? OneTimeCode.Find(Title);
}

/// The notifications that came as feature messages: the newest first, at most 100. A chat posts each new
/// message under the same id, and each stays in the list until Clear; only the newest can be answered.
public sealed class RemoteNotificationList
{
    public const int Limit = 100;
    readonly List<ReceivedNotification> items = new();

    public IReadOnlyList<ReceivedNotification> Items => items;

    /// What happened to the last reply, in English: sent, or why the phone could not pass it on.
    public string? Note { get; set; }

    /// Applies a post or a dismiss. The answer is the new notification to show as a toast, or the one to
    /// take away (Removed), or nothing. An error from the phone about a reply goes to Note.
    public (ReceivedNotification? Posted, ReceivedNotification? Removed) Receive(string json, string from, Guid peerId = default)
    {
        if (FeatureWire.Envelope(json) is not { } envelope)
        {
            return (null, null);
        }

        if (envelope.Kind == "error")
        {
            if (FeatureWire.Decode<FeatureError>(json) is { } error && error.Reason.Length > 0)
            {
                Note = error.Reason;
            }

            return (null, null);
        }

        if (envelope.Kind == "dismiss")
        {
            if (FeatureWire.Decode<NotificationDismiss>(json) is not { } dismiss)
            {
                return (null, null);
            }

            // Read or cleared on the phone: its toast goes, the list keeps it, and it can no longer be answered.
            var gone = items.FirstOrDefault(item => item.Id == dismiss.Id && item.PeerName == from);
            for (var index = 0; index < items.Count; index++)
            {
                if (items[index].Id == dismiss.Id && items[index].PeerName == from)
                {
                    items[index] = items[index] with { CanReply = false };
                }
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
            DateTimeOffset.FromUnixTimeSeconds((long)Math.Min(post.Time, (ulong)DateTimeOffset.MaxValue.ToUnixTimeSeconds())),
            peerId,
            post.Reply == true && peerId != Guid.Empty);
        // The same text posted again only updates its entry, without a second toast.
        var repeated = items.FindIndex(old => old.Id == item.Id && old.PeerName == from && old.Title == item.Title && old.Body == item.Body);
        if (repeated >= 0)
        {
            items.RemoveAt(repeated);
        }

        for (var index = 0; index < items.Count; index++)
        {
            if (items[index].Id == item.Id && items[index].PeerName == from && items[index].CanReply)
            {
                items[index] = items[index] with { CanReply = false };
            }
        }

        items.Insert(0, item);
        if (items.Count > Limit)
        {
            items.RemoveRange(Limit, items.Count - Limit);
        }

        return (repeated >= 0 ? null : item, null);
    }

    public void Clear() => items.Clear();

    static string Cut(string text, int count) => text.Length <= count ? text : text[..count];
}
