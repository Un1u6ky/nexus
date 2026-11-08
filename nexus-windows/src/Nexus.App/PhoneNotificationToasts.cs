using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;
using Nexus.PhoneNotifications;

namespace Nexus.App;

/// <summary>Windows toasts for iPhone notifications. Buttons carry the ANCS uid and the action back to Nexus.</summary>
sealed class PhoneNotificationToasts : IDisposable
{
    const string Group = "ancs";
    const string RemoteGroup = "nexus";
    bool registered;

    /// The toast or one of its buttons was clicked: uid, and the action or null for the toast itself. Comes on a background thread.
    public event Action<uint, AncsAction?>? Invoked;

    public void Register()
    {
        if (registered)
        {
            return;
        }

        try
        {
            if (!AppNotificationManager.IsSupported())
            {
                return;
            }

            AppNotificationManager.Default.NotificationInvoked += OnInvoked;
            AppNotificationManager.Default.Register();
            registered = true;
        }
        catch (Exception)
        {
        }
    }

    public void Show(PhoneNotification item)
    {
        if (!registered)
        {
            return;
        }

        try
        {
            var builder = new AppNotificationBuilder()
                .AddArgument("ancs", item.Uid.ToString())
                .AddText(item.Heading)
                .SetAttributionText(item.App);
            if (!string.IsNullOrWhiteSpace(item.Body))
            {
                builder.AddText(item.Body);
            }

            if (item.IsCall)
            {
                builder.SetScenario(AppNotificationScenario.IncomingCall);
            }

            if (item.PositiveLabel is { } positive)
            {
                builder.AddButton(new AppNotificationButton(positive).AddArgument("ancs", item.Uid.ToString()).AddArgument("action", "positive"));
            }

            if (item.NegativeLabel is { } negative)
            {
                builder.AddButton(new AppNotificationButton(negative).AddArgument("ancs", item.Uid.ToString()).AddArgument("action", "negative"));
            }

            var toast = builder.BuildNotification();
            toast.Tag = item.Tag;
            toast.Group = Group;
            AppNotificationManager.Default.Show(toast);
        }
        catch (Exception)
        {
        }
    }

    /// A notification another device shared over Nexus. Clicking it opens the Notifications page.
    public void Show(ReceivedNotification item)
    {
        if (!registered)
        {
            return;
        }

        try
        {
            var builder = new AppNotificationBuilder()
                .AddArgument("nexus", "notifications")
                .AddText(item.Title.Length > 0 ? item.Title : item.App)
                .SetAttributionText(item.Caption);
            if (!string.IsNullOrWhiteSpace(item.Body))
            {
                builder.AddText(item.Body);
            }

            var toast = builder.BuildNotification();
            toast.Tag = item.Tag;
            toast.Group = RemoteGroup;
            AppNotificationManager.Default.Show(toast);
        }
        catch (Exception)
        {
        }
    }

    public void Remove(ReceivedNotification item)
    {
        if (registered)
        {
            _ = Quiet(AppNotificationManager.Default.RemoveByTagAndGroupAsync(item.Tag, RemoteGroup).AsTask());
        }
    }

    public void Remove(PhoneNotification item)
    {
        if (registered)
        {
            _ = Quiet(AppNotificationManager.Default.RemoveByTagAndGroupAsync(item.Tag, Group).AsTask());
        }
    }

    public void RemoveAll()
    {
        if (registered)
        {
            _ = Quiet(AppNotificationManager.Default.RemoveByGroupAsync(Group).AsTask());
        }
    }

    public void RemoveAllRemote()
    {
        if (registered)
        {
            _ = Quiet(AppNotificationManager.Default.RemoveByGroupAsync(RemoteGroup).AsTask());
        }
    }

    static async Task Quiet(Task task)
    {
        try
        {
            await task;
        }
        catch (Exception)
        {
        }
    }

    void OnInvoked(AppNotificationManager sender, AppNotificationActivatedEventArgs args)
    {
        if (args.Arguments.ContainsKey("nexus"))
        {
            Invoked?.Invoke(0, null);
            return;
        }

        if (!args.Arguments.TryGetValue("ancs", out var text) || !uint.TryParse(text, out var uid))
        {
            return;
        }

        AncsAction? action = args.Arguments.TryGetValue("action", out var name)
            ? name == "positive" ? AncsAction.Positive : AncsAction.Negative
            : null;
        Invoked?.Invoke(uid, action);
    }

    public void Dispose()
    {
        if (!registered)
        {
            return;
        }

        try
        {
            RemoveAll();
            RemoveAllRemote();
            AppNotificationManager.Default.NotificationInvoked -= OnInvoked;
            AppNotificationManager.Default.Unregister();
        }
        catch (Exception)
        {
        }

        registered = false;
    }
}
