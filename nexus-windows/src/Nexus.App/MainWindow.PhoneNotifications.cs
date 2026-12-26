using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Nexus.Calls;
using Nexus.ClipboardSync;
using Nexus.Localization;
using Nexus.Pairing;
using Nexus.PhoneNotifications;
using Nexus.Protocol;

namespace Nexus.App;

/// The Notifications page: the iPhone's own notifications over ANCS, as a list and as Windows toasts.
public sealed partial class MainWindow
{
    private readonly AncsClient ancs = new();
    /// A classic Bluetooth link to a paired iPhone, for Lock when away.
    private readonly ClassicIphoneLink classicIphone = new();
    private readonly PhoneNotificationList phoneNotifications = new();
    private readonly PhoneNotificationToasts phoneToasts = new();
    private readonly CodeClipboard codeClipboard = new();
    private readonly Dictionary<uint, Guid> ancsCallOwners = new();
    private PhoneNotificationSettings phoneSettings = new();
    private List<IphoneCandidate> iphones = new();
    private bool syncingIphones;
    private bool searchingIphones;
    private string phoneNote = "";
    private int phoneVersion;
    private int shownPhoneVersion = -1;

    private void LoadPhoneNotifications()
    {
        phoneSettings = PhoneNotificationSettings.Load();
        PhoneNotificationsEnabled.IsOn = phoneSettings.Enabled;
        PhoneToastsEnabled.IsOn = phoneSettings.ShowToasts;
        PhoneCopyCodes.IsOn = phoneSettings.CopyCodes;
        if (phoneSettings.DeviceId is { } saved)
        {
            iphones = new List<IphoneCandidate> { new(saved, phoneSettings.DeviceName ?? "iPhone", true) };
        }

        FillIphones();
        phoneToasts.Invoked += (uid, action) => DispatcherQueue.TryEnqueue(() => PhoneToastInvoked(uid, action));
        phoneToasts.CodeInvoked += (code, paste) => DispatcherQueue.TryEnqueue(() => UseCode(code, paste));
        phoneToasts.ReplyInvoked += (peer, id, text) => DispatcherQueue.TryEnqueue(() => hub.Reply(peer, id, text));
        phoneToasts.Register();
        ancs.Posted += item => DispatcherQueue.TryEnqueue(() => PhonePosted(item));
        ancs.Removed += uid => DispatcherQueue.TryEnqueue(() => PhoneRemoved(uid));
        ancs.Cleared += () => DispatcherQueue.TryEnqueue(PhoneCleared);
        ancs.Changed += () => DispatcherQueue.TryEnqueue(RenderPhoneNotifications);
        // The chosen pairing is missing: the paired list is read again, so an iPhone paired anew is taken up
        // without a restart.
        ancs.NotPaired += () => DispatcherQueue.TryEnqueue(() => _ = FindIphonesAsync(TimeSpan.Zero));
        if (phoneSettings.Enabled && phoneSettings.DeviceId is { } id)
        {
            ancs.Start(id);
        }

        _ = FindIphonesAsync(TimeSpan.Zero);
        classicIphone.Start();
    }

    private void ClosePhoneNotifications()
    {
        classicIphone.Dispose();
        ancs.Dispose();
        phoneToasts.Dispose();
        codeClipboard.Dispose();
    }

    private void PhoneCopyCodesToggled(object sender, RoutedEventArgs e)
    {
        if (!windowReady)
        {
            return;
        }

        phoneSettings.CopyCodes = PhoneCopyCodes.IsOn;
        phoneSettings.Save();
    }

    /// A new notification with a one-time code: the code goes to the clipboard at once, unless that is off.
    private void CodeArrived(string code)
    {
        if (phoneSettings.CopyCodes)
        {
            UseCode(code, false, true);
        }
    }

    private void RenderPhoneNotifications()
    {
        RenderQuietSettings();
        PhoneNotificationsStatus.Text = !phoneSettings.Enabled
            ? "Off. Turn it on to see the iPhone's notifications here."
            : phoneSettings.DeviceId is null
                ? "Pick the iPhone below."
                : ancs.Status;
        var androids = hub.Peers(FeatureName.Notifications, true).Where(peer => peer.Platform == DevicePlatform.Android).Select(peer => peer.Name).ToList();
        AndroidNotificationsStatus.Text = androids.Count == 0
            ? L.T("No trusted Android phone is nearby.")
            : L.F("Nearby: {0}", string.Join(", ", androids));
        var chosen = PhonePicker.SelectedItem as IphoneCandidate;
        PhonePairButton.Visibility = chosen is { Paired: false } ? Visibility.Visible : Visibility.Collapsed;
        PhoneSearchButton.IsEnabled = !searchingIphones;
        PhonePairText.Text = phoneNote;
        PhonePairText.Visibility = string.IsNullOrEmpty(phoneNote) ? Visibility.Collapsed : Visibility.Visible;
        var items = phoneNotifications.Items;
        var shared = hub.Notifications.Items;
        var count = items.Count + shared.Count;
        PhoneNotificationsEmpty.Visibility = count == 0 ? Visibility.Visible : Visibility.Collapsed;
        PhoneNotificationsClear.Visibility = count == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (shownPhoneVersion == phoneVersion)
        {
            return;
        }

        shownPhoneVersion = phoneVersion;
        PhoneNotificationCards.Children.Clear();
        // The iPhone's own (ANCS) and those a device shared over Nexus, newest first.
        var cards = items.Select(item => (item.Date, Card: PhoneCard(item)))
            .Concat(shared.Select(item => (item.Date, Card: SharedCard(item))))
            .OrderByDescending(entry => entry.Date);
        foreach (var entry in cards)
        {
            PhoneNotificationCards.Children.Add(entry.Card);
        }

        UiText.Translate(PhoneNotificationCards);
    }

    private Border PhoneCard(PhoneNotification item)
    {
        var panel = new StackPanel { Spacing = 4 };
        panel.Children.Add(new TextBlock
        {
            Text = item.Heading,
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
            TextWrapping = TextWrapping.WrapWholeWords,
        });
        if (!string.IsNullOrWhiteSpace(item.Body))
        {
            panel.Children.Add(new TextBlock { Text = item.Body, TextWrapping = TextWrapping.WrapWholeWords, MaxLines = 6, TextTrimming = TextTrimming.CharacterEllipsis });
        }

        var local = item.Date.ToLocalTime();
        var when = local.Date == DateTime.Today ? local.ToString("t") : local.ToString("g");
        panel.Children.Add(new TextBlock
        {
            Text = $"{item.App} · {when}",
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush"),
        });
        var allowCall = !item.IsCall || AncsOwner() is not Guid callOwner
            || hub.Permissions.Allows(DevicePermissions.Kind.Calls, callOwner);
        if (allowCall && (item.PositiveLabel is not null || item.NegativeLabel is not null))
        {
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 4, 0, 0) };
            if (item.PositiveLabel is { } positive)
            {
                var button = new Button { Content = positive, Tag = (item.Uid, AncsAction.Positive) };
                if (item.IsCall)
                {
                    button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
                }

                button.Click += PhoneActionClicked;
                buttons.Children.Add(button);
            }

            if (item.NegativeLabel is { } negative)
            {
                var button = new Button { Content = negative, Tag = (item.Uid, AncsAction.Negative) };
                button.Click += PhoneActionClicked;
                buttons.Children.Add(button);
            }

            panel.Children.Add(buttons);
        }

        if (item.Code is { } code)
        {
            panel.Children.Add(CodeButton(code));
        }

        return new Border { Style = (Style)Application.Current.Resources["SettingsCard"], Child = panel };
    }

    /// A text box and Send under a message the phone's app can answer. The text goes back to the phone.
    private Grid ReplyRow(ReceivedNotification item)
    {
        var row = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 4, 0, 0) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var box = new TextBox { PlaceholderText = L.T("Reply"), AcceptsReturn = false };
        var send = new Button { Content = L.T("Send"), IsEnabled = false };
        Grid.SetColumn(send, 1);
        void Send()
        {
            var text = box.Text.Trim();
            if (text.Length == 0)
            {
                return;
            }

            hub.Reply(item.PeerId, item.Id, text);
            box.Text = "";
        }

        box.TextChanged += (_, _) => send.IsEnabled = box.Text.Trim().Length > 0;
        box.KeyDown += (_, args) =>
        {
            if (args.Key == Windows.System.VirtualKey.Enter)
            {
                args.Handled = true;
                Send();
            }
        };
        send.Click += (_, _) => Send();
        row.Children.Add(box);
        row.Children.Add(send);
        return row;
    }

    private Border SharedCard(ReceivedNotification item)
    {
        var panel = new StackPanel { Spacing = 4 };
        panel.Children.Add(new TextBlock
        {
            Text = item.Title.Length > 0 ? item.Title : item.App,
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
            TextWrapping = TextWrapping.WrapWholeWords,
        });
        if (!string.IsNullOrWhiteSpace(item.Body))
        {
            panel.Children.Add(new TextBlock { Text = item.Body, TextWrapping = TextWrapping.WrapWholeWords, MaxLines = 6, TextTrimming = TextTrimming.CharacterEllipsis });
        }

        var local = item.Date.ToLocalTime();
        var when = local.Date == DateTime.Today ? local.ToString("t") : local.ToString("g");
        panel.Children.Add(new TextBlock
        {
            Text = $"{item.Caption} · {when}",
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush"),
        });
        if (item.Code is { } code)
        {
            panel.Children.Add(CodeButton(code));
        }

        if (item.CanReply)
        {
            panel.Children.Add(ReplyRow(item));
        }

        return new Border { Style = (Style)Application.Current.Resources["SettingsCard"], Child = panel };
    }

    /// Paste or Copy on a notification with a one-time code. The code always goes to the clipboard; Paste
    /// also types it into the field that has the keyboard, once the notification has let go of it. The code
    /// stays out of the clipboard history and clipboard sync; one copied on its own arrival
    /// (<paramref name="arrived"/>) gives the clipboard back after two minutes.
    private async void UseCode(string code, bool paste, bool arrived = false)
    {
        try
        {
            codeClipboard.Copy(code, arrived);
        }
        catch (Exception)
        {
        }

        if (!paste)
        {
            return;
        }

        await Task.Delay(350);
        if (!CodeEntry.Type(code))
        {
            phoneNote = "The code is copied. Paste it with Ctrl+V.";
            RenderPhoneNotifications();
        }
    }

    /// The Copy button a card gets when its message carries a one-time code.
    private Button CodeButton(string code)
    {
        var button = new Button { Content = L.F("Copy {0}", code), Margin = new Thickness(0, 4, 0, 0) };
        button.Click += (_, _) => UseCode(code, false);
        return button;
    }

    private void PhoneActionClicked(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: ValueTuple<uint, AncsAction> chosen })
        {
            _ = PerformPhoneActionAsync(chosen.Item1, chosen.Item2);
        }
    }

    private void PhoneToastInvoked(uint uid, AncsAction? action)
    {
        if (action is { } chosen)
        {
            _ = PerformPhoneActionAsync(uid, chosen);
            return;
        }

        Go("notifications");
        AppWindow.Show();
        Activate();
    }

    private async Task PerformPhoneActionAsync(uint uid, AncsAction action)
    {
        if (phoneNotifications.Find(uid) is { IsCall: true } && AncsOwner() is Guid callOwner
            && !hub.Permissions.Allows(DevicePermissions.Kind.Calls, callOwner))
        {
            return;
        }

        var error = await ancs.PerformAsync(uid, action);
        DispatcherQueue.TryEnqueue(() =>
        {
            phoneNote = error ?? "";
            RenderPhoneNotifications();
        });
    }

    /// The trusted iPhone whose notifications come over Bluetooth: the one with the paired iPhone's name, or
    /// the only trusted iPhone. Null when it cannot be told, and then nothing is held back.
    private Guid? AncsOwner()
    {
        var iphones = model.Trusted.Where(record => record.State == TrustState.Trusted && record.Platform == DevicePlatform.Ios).ToList();
        var named = iphones.Where(record => string.Equals(record.DeviceName, phoneSettings.DeviceName, StringComparison.CurrentCultureIgnoreCase)).ToList();
        return named.Count == 1 ? named[0].DeviceId : iphones.Count == 1 ? iphones[0].DeviceId : null;
    }

    private void PhonePosted(PhoneNotification item)
    {
        var owner = AncsOwner();
        // Notifications on this PC is off on that iPhone's page: its notifications are not shown here.
        if (owner is Guid ownerId && !hub.Permissions.Allows(DevicePermissions.Kind.Notifications, ownerId))
        {
            return;
        }

        var old = phoneNotifications.Find(item.Uid);
        var allowCall = !item.IsCall || owner is not Guid callOwner
            || hub.Permissions.Allows(DevicePermissions.Kind.Calls, callOwner);
        var fresh = phoneNotifications.Put(item);
        // The code is ready to paste before the notification is read, as on the Mac.
        if (fresh && item.Code is { } code)
        {
            CodeArrived(code);
        }

        if (fresh && phoneSettings.ShowToasts)
        {
            phoneToasts.Show(allowCall ? item : item with { PositiveLabel = null, NegativeLabel = null });
        }

        if (old is { IsCall: true } && !item.IsCall && ancsCallOwners.Remove(item.Uid, out var previousOwner))
        {
            hub.CallsFor(previousOwner).ClearExternalCall($"ancs-{item.Uid}");
        }

        if (owner is Guid phoneId && hub.Permissions.Allows(DevicePermissions.Kind.Calls, phoneId))
        {
            if (item.IsCall && allowCall)
            {
                var heading = item.Heading;
                var clean = CallDial.Clean(heading);
                var isNumber = clean is not null && clean == heading.Trim();
                var actions = new List<string>();
                if (!string.IsNullOrWhiteSpace(item.PositiveLabel)) actions.Add("answer");
                if (!string.IsNullOrWhiteSpace(item.NegativeLabel)) actions.Add("decline");
                var since = Math.Clamp(item.Date.ToUnixTimeMilliseconds(), 0, 253_402_300_799_999);
                var call = new PhoneCall(
                    $"ancs-{item.Uid}",
                    "ringing",
                    "incoming",
                    isNumber ? heading.Trim() : "",
                    isNumber || string.IsNullOrWhiteSpace(heading) ? null : heading,
                    string.IsNullOrWhiteSpace(item.App) ? null : item.App,
                    since,
                    actions.ToArray());
                ancsCallOwners[item.Uid] = phoneId;
                hub.CallsFor(phoneId).SetExternalCall(call);
            }
            else if (item.Category == AncsCategory.MissedCall && (fresh || old is null || !old.IsCall))
            {
                var heading = item.Heading;
                var clean = CallDial.Clean(heading);
                var isNumber = clean is not null && clean == heading.Trim();
                var phoneName = model.Trusted.FirstOrDefault(record => record.DeviceId == phoneId)?.DeviceName ?? "iPhone";
                hub.CallsFor(phoneId).Remember(new DialRecord(
                    isNumber ? heading.Trim() : "",
                    isNumber || string.IsNullOrWhiteSpace(heading) ? null : heading,
                    phoneName,
                    item.Date,
                    true));
            }
        }

        phoneVersion++;
        RenderPhoneNotifications();
    }

    private void PhoneRemoved(uint uid)
    {
        if (phoneNotifications.Find(uid) is { } item)
        {
            phoneNotifications.Remove(uid);
            phoneToasts.Remove(item);
            if (ancsCallOwners.Remove(uid, out var owner))
            {
                hub.CallsFor(owner).ClearExternalCall($"ancs-{uid}");
            }
            phoneVersion++;
            RenderPhoneNotifications();
        }
    }

    private void PhoneCleared()
    {
        foreach (var (uid, owner) in ancsCallOwners)
        {
            hub.CallsFor(owner).ClearExternalCall($"ancs-{uid}");
        }
        ancsCallOwners.Clear();
        phoneNotifications.Clear();
        phoneToasts.RemoveAll();
        phoneVersion++;
        RenderPhoneNotifications();
    }

    private void ClearPhoneNotifications(object sender, RoutedEventArgs e)
    {
        hub.Notifications.Clear();
        phoneToasts.RemoveAllRemote();
        PhoneCleared();
    }

    private void PhoneNotificationsToggled(object sender, RoutedEventArgs e)
    {
        if (!windowReady)
        {
            return;
        }

        phoneSettings.Enabled = PhoneNotificationsEnabled.IsOn;
        phoneSettings.Save();
        RestartAncs();
    }

    private void PhoneToastsToggled(object sender, RoutedEventArgs e)
    {
        if (!windowReady)
        {
            return;
        }

        phoneSettings.ShowToasts = PhoneToastsEnabled.IsOn;
        phoneSettings.Save();
        if (!phoneSettings.ShowToasts)
        {
            phoneToasts.RemoveAll();
        }
    }

    private void RestartAncs()
    {
        if (phoneSettings.Enabled && phoneSettings.DeviceId is { } id)
        {
            if (ancs.DeviceId != id)
            {
                ancs.Start(id);
            }
        }
        else
        {
            ancs.Stop();
            PhoneCleared();
        }

        RenderPhoneNotifications();
    }

    private void PhonePicked(object sender, SelectionChangedEventArgs e)
    {
        if (syncingIphones || !windowReady)
        {
            return;
        }

        phoneNote = "";
        if (PhonePicker.SelectedItem is IphoneCandidate { Paired: true } chosen && chosen.Id != phoneSettings.DeviceId)
        {
            phoneSettings.DeviceId = chosen.Id;
            phoneSettings.DeviceName = chosen.Name;
            phoneSettings.Save();
            ancs.Stop();
            PhoneCleared();
            RestartAncs();
        }

        RenderPhoneNotifications();
    }

    private void SearchIphones(object sender, RoutedEventArgs e) => _ = FindIphonesAsync(TimeSpan.FromSeconds(8));

    private async Task FindIphonesAsync(TimeSpan scan)
    {
        if (searchingIphones)
        {
            return;
        }

        searchingIphones = scan > TimeSpan.Zero;
        if (searchingIphones)
        {
            phoneNote = "Searching… Open Nexus on the iPhone and keep it on screen.";
        }

        RenderPhoneNotifications();
        // A trusted Android phone or computer advertises the same Nexus service and may be paired with
        // Windows too; it is not an iPhone to read notifications from.
        var others = model.Trusted
            .Where(record => record.Platform != DevicePlatform.Ios)
            .Select(record => record.DeviceName)
            .ToHashSet(StringComparer.CurrentCultureIgnoreCase);
        var found = await IphoneFinder.FindAsync(scan, others.Contains);
        searchingIphones = false;
        var list = found.ToList();
        if (scan == TimeSpan.Zero)
        {
            // A reading of the paired list keeps the iPhones the last Search found, so one can still be paired.
            list = IphoneFinder.Order(list.Concat(iphones.Where(item => !item.Paired && item.Id != phoneSettings.DeviceId))).ToList();
        }

        if (phoneSettings.DeviceId is { } saved && list.All(item => item.Id != saved || !item.Paired))
        {
            // Windows no longer has the pairing (it was removed, or the iPhone was paired again under a new
            // address). Another paired iPhone takes its place. Otherwise the old one is not offered: its
            // address was the iPhone's private one of that time, so pairing it again cannot work. Search
            // finds the iPhone under its address of now.
            var other = list.Where(item => item.Paired && item.LooksLikeIphone).ToList();
            if (other.Count == 1)
            {
                phoneSettings.DeviceId = other[0].Id;
                phoneSettings.DeviceName = other[0].Name;
                phoneSettings.Save();
                RestartAncs();
            }
            else if (scan == TimeSpan.Zero && !list.Any(item => !item.Paired))
            {
                phoneNote = "The pairing with this iPhone is gone. Open Nexus on the iPhone, press Search, then pick it and press Pair.";
            }
        }

        iphones = list;
        if (scan > TimeSpan.Zero)
        {
            phoneNote = list.Any(item => !item.Paired)
                ? "Pick the iPhone and press Pair."
                : list.Any(item => item.LooksLikeIphone)
                    ? ""
                    : "No iPhone found. Open Nexus on the iPhone, keep it on screen, and search again.";
        }

        FillIphones();
        RenderPhoneNotifications();
    }

    private void FillIphones()
    {
        syncingIphones = true;
        var selected = (PhonePicker.SelectedItem as IphoneCandidate)?.Id;
        var keep = selected is not null && iphones.Any(item => item.Id == selected) ? selected : phoneSettings.DeviceId;
        PhonePicker.ItemsSource = iphones;
        PhonePicker.SelectedItem = iphones.FirstOrDefault(item => item.Id == keep);
        syncingIphones = false;
    }

    private async void PairIphone(object sender, RoutedEventArgs e)
    {
        if (PhonePicker.SelectedItem is not IphoneCandidate { Paired: false } chosen)
        {
            return;
        }

        PhonePairButton.IsEnabled = false;
        phoneNote = "Pairing… Confirm on the iPhone.";
        RenderPhoneNotifications();
        var error = await IphoneFinder.PairAsync(chosen.Id, pin => DispatcherQueue.TryEnqueue(() =>
        {
            phoneNote = $"Check that the iPhone shows {pin}, then confirm there.";
            RenderPhoneNotifications();
        }));
        PhonePairButton.IsEnabled = true;
        if (error is not null)
        {
            phoneNote = error;
            RenderPhoneNotifications();
            return;
        }

        phoneNote = "Paired. Allow notifications on the iPhone when it asks.";
        var paired = chosen with { Paired = true };
        iphones = iphones.Select(item => item.Id == chosen.Id ? paired : item).ToList();
        phoneSettings.DeviceId = paired.Id;
        phoneSettings.DeviceName = paired.Name;
        phoneSettings.Enabled = true;
        phoneSettings.Save();
        PhoneNotificationsEnabled.IsOn = true;
        FillIphones();
        ancs.Stop();
        RestartAncs();
    }

    private async void OpenBluetoothSettings(object sender, RoutedEventArgs e)
    {
        try
        {
            await Windows.System.Launcher.LaunchUriAsync(new Uri("ms-settings:bluetooth"));
        }
        catch (Exception)
        {
        }
    }
}
