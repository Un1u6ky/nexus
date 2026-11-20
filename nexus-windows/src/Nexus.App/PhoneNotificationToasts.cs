using Nexus.Localization;
using Nexus.PhoneNotifications;
using Windows.Data.Xml.Dom;
using Windows.UI.Notifications;

namespace Nexus.App;

/// <summary>
/// Windows toasts for phone notifications. Buttons carry the ANCS uid and the action back to Nexus.
/// Classic Windows notifications under Nexus's own app id, so the installed app and the portable exe
/// show them without a package or the Windows App SDK runtime.
/// </summary>
sealed class PhoneNotificationToasts : IDisposable
{
    const string Group = "ancs";
    const string RemoteGroup = "nexus";
    ToastRegistration? registration;
    ToastNotifier? notifier;

    /// The toast or one of its buttons was clicked: uid, and the action or null for the toast itself. Comes on a background thread.
    public event Action<uint, AncsAction?>? Invoked;
    /// Paste or Copy was pressed on a notification that carries a one-time code: the code, and true for Paste.
    public event Action<string, bool>? CodeInvoked;
    /// Send was pressed under a phone's notification: the device, the notification id, and the typed text.
    public event Action<Guid, string, string>? ReplyInvoked;
    const string ReplyInput = "reply";

    public void Register()
    {
        if (notifier is not null)
        {
            return;
        }

        try
        {
            registration = new ToastRegistration(OnInvoked);
            registration.Register();
            notifier = ToastNotificationManager.CreateToastNotifier(ToastRegistration.AppId);
        }
        catch (Exception)
        {
            registration?.Dispose();
            registration = null;
            notifier = null;
        }
    }

    public void Show(PhoneNotification item)
    {
        var uid = item.Uid.ToString();
        var buttons = CodeButtons(item.Code);
        if (item.PositiveLabel is { } positive)
        {
            buttons.Add(new ToastButton(positive, new Dictionary<string, string> { ["ancs"] = uid, ["action"] = "positive" }));
        }

        if (item.NegativeLabel is { } negative)
        {
            buttons.Add(new ToastButton(negative, new Dictionary<string, string> { ["ancs"] = uid, ["action"] = "negative" }));
        }

        Show(
            ToastPayload.Xml(
                new Dictionary<string, string> { ["ancs"] = uid },
                [item.Code is { } code ? L.F("Code {0}", code) : item.Heading, item.Body],
                item.Code is null ? item.App : $"{item.Heading} · {item.App}",
                buttons,
                item.IsCall),
            item.Tag,
            Group);
    }

    /// A notification another device shared over Nexus. Clicking it opens the Notifications page.
    /// A message an Android app can answer gets a text box and Send: the text goes back to the phone.
    public void Show(ReceivedNotification item)
    {
        var buttons = CodeButtons(item.Code);
        if (item.CanReply)
        {
            buttons.Add(new ToastButton(
                L.T("Send"),
                new Dictionary<string, string> { ["reply"] = item.Id, ["peer"] = item.PeerId.ToString() },
                ReplyInput));
        }

        Show(
            ToastPayload.Xml(
                new Dictionary<string, string> { ["nexus"] = "notifications" },
                [item.Code is { } code ? L.F("Code {0}", code) : item.Title.Length > 0 ? item.Title : item.App, item.Body],
                item.Code is null || item.Title.Length == 0 ? item.Caption : $"{item.Title} · {item.Caption}",
                buttons,
                false,
                item.CanReply ? new ToastInput(ReplyInput, L.T("Reply")) : null),
            item.Tag,
            RemoteGroup);
    }

    void Show(string payload, string tag, string group)
    {
        if (notifier is null)
        {
            return;
        }

        try
        {
            var xml = new XmlDocument();
            xml.LoadXml(payload);
            notifier.Show(new ToastNotification(xml) { Tag = tag, Group = group });
        }
        catch (Exception)
        {
        }
    }

    /// A message with a one-time code shows the code as its title and offers to put it into the field
    /// that has the keyboard, or to copy it.
    static List<ToastButton> CodeButtons(string? code)
    {
        if (code is null)
        {
            return [];
        }

        return
        [
            new ToastButton(L.T("Paste"), new Dictionary<string, string> { ["code"] = code, ["do"] = "paste" }),
            new ToastButton(L.T("Copy"), new Dictionary<string, string> { ["code"] = code, ["do"] = "copy" }),
        ];
    }

    public void Remove(ReceivedNotification item) => Quiet(() => ToastNotificationManager.History.Remove(item.Tag, RemoteGroup, ToastRegistration.AppId));

    public void Remove(PhoneNotification item) => Quiet(() => ToastNotificationManager.History.Remove(item.Tag, Group, ToastRegistration.AppId));

    public void RemoveAll() => Quiet(() => ToastNotificationManager.History.RemoveGroup(Group, ToastRegistration.AppId));

    public void RemoveAllRemote() => Quiet(() => ToastNotificationManager.History.RemoveGroup(RemoteGroup, ToastRegistration.AppId));

    void Quiet(Action action)
    {
        if (notifier is null)
        {
            return;
        }

        try
        {
            action();
        }
        catch (Exception)
        {
        }
    }

    void OnInvoked(string text)
    {
        var arguments = ToastPayload.Parse(text);
        if (arguments.TryGetValue("reply", out var replyTo) && arguments.TryGetValue("peer", out var peer) && Guid.TryParse(peer, out var peerId))
        {
            if (arguments.TryGetValue("input." + ReplyInput, out var typed) && typed.Trim().Length > 0)
            {
                ReplyInvoked?.Invoke(peerId, replyTo, typed);
            }

            return;
        }

        if (arguments.TryGetValue("do", out var what) && arguments.TryGetValue("code", out var code))
        {
            CodeInvoked?.Invoke(code, what == "paste");
            return;
        }

        if (arguments.ContainsKey("nexus"))
        {
            Invoked?.Invoke(0, null);
            return;
        }

        if (!arguments.TryGetValue("ancs", out var value) || !uint.TryParse(value, out var uid))
        {
            return;
        }

        AncsAction? action = arguments.TryGetValue("action", out var name)
            ? name == "positive" ? AncsAction.Positive : AncsAction.Negative
            : null;
        Invoked?.Invoke(uid, action);
    }

    public void Dispose()
    {
        if (notifier is null)
        {
            return;
        }

        RemoveAll();
        RemoveAllRemote();
        registration?.Dispose();
        registration = null;
        notifier = null;
    }
}
