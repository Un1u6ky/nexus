using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Nexus.PhoneNotifications;

namespace Nexus.App;

/// The Notifications page: the iPhone's own notifications over ANCS, as a list and as Windows toasts.
public sealed partial class MainWindow
{
    private readonly AncsClient ancs = new();
    private readonly PhoneNotificationList phoneNotifications = new();
    private readonly PhoneNotificationToasts phoneToasts = new();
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
        if (phoneSettings.DeviceId is { } saved)
        {
            iphones = new List<IphoneCandidate> { new(saved, phoneSettings.DeviceName ?? "iPhone", true) };
        }

        FillIphones();
        phoneToasts.Invoked += (uid, action) => DispatcherQueue.TryEnqueue(() => PhoneToastInvoked(uid, action));
        phoneToasts.Register();
        ancs.Posted += item => DispatcherQueue.TryEnqueue(() => PhonePosted(item));
        ancs.Removed += uid => DispatcherQueue.TryEnqueue(() => PhoneRemoved(uid));
        ancs.Cleared += () => DispatcherQueue.TryEnqueue(PhoneCleared);
        ancs.Changed += () => DispatcherQueue.TryEnqueue(RenderPhoneNotifications);
        if (phoneSettings.Enabled && phoneSettings.DeviceId is { } id)
        {
            ancs.Start(id);
        }

        _ = FindIphonesAsync(TimeSpan.Zero);
    }

    private void ClosePhoneNotifications()
    {
        ancs.Dispose();
        phoneToasts.Dispose();
    }

    private void RenderPhoneNotifications()
    {
        PhoneNotificationsStatus.Text = !phoneSettings.Enabled
            ? "Off. Turn it on to see the iPhone's notifications here."
            : phoneSettings.DeviceId is null
                ? "Pick the iPhone below."
                : ancs.Status;
        var chosen = PhonePicker.SelectedItem as IphoneCandidate;
        PhonePairButton.Visibility = chosen is { Paired: false } ? Visibility.Visible : Visibility.Collapsed;
        PhoneSearchButton.IsEnabled = !searchingIphones;
        PhonePairText.Text = phoneNote;
        PhonePairText.Visibility = string.IsNullOrEmpty(phoneNote) ? Visibility.Collapsed : Visibility.Visible;
        var items = phoneNotifications.Items;
        PhoneNotificationsEmpty.Visibility = items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        PhoneNotificationsClear.Visibility = items.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (shownPhoneVersion == phoneVersion)
        {
            return;
        }

        shownPhoneVersion = phoneVersion;
        PhoneNotificationCards.Children.Clear();
        foreach (var item in items)
        {
            PhoneNotificationCards.Children.Add(PhoneCard(item));
        }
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
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        });
        if (item.PositiveLabel is not null || item.NegativeLabel is not null)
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

        return new Border { Style = (Style)Application.Current.Resources["SettingsCard"], Child = panel };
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

        mode = "notifications";
        settingsOpen = false;
        AppWindow.Show();
        Activate();
        Render();
    }

    private async Task PerformPhoneActionAsync(uint uid, AncsAction action)
    {
        var error = await ancs.PerformAsync(uid, action);
        DispatcherQueue.TryEnqueue(() =>
        {
            phoneNote = error ?? "";
            RenderPhoneNotifications();
        });
    }

    private void PhonePosted(PhoneNotification item)
    {
        var fresh = phoneNotifications.Put(item);
        if (fresh && phoneSettings.ShowToasts)
        {
            phoneToasts.Show(item);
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
            phoneVersion++;
            RenderPhoneNotifications();
        }
    }

    private void PhoneCleared()
    {
        phoneNotifications.Clear();
        phoneToasts.RemoveAll();
        phoneVersion++;
        RenderPhoneNotifications();
    }

    private void ClearPhoneNotifications(object sender, RoutedEventArgs e) => PhoneCleared();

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
            phoneNote = "Searching… Open Settings › Bluetooth or Nexus on the iPhone.";
        }

        RenderPhoneNotifications();
        var found = await IphoneFinder.FindAsync(scan);
        searchingIphones = false;
        var list = found.ToList();
        if (phoneSettings.DeviceId is { } saved && list.All(item => item.Id != saved))
        {
            list.Insert(0, new IphoneCandidate(saved, phoneSettings.DeviceName ?? "iPhone", true));
        }

        iphones = list;
        if (scan > TimeSpan.Zero)
        {
            phoneNote = list.Any(item => !item.Paired)
                ? "Pick the iPhone and press Pair."
                : list.Any(item => item.LooksLikeIphone)
                    ? ""
                    : "No iPhone found. Open Settings › Bluetooth on the iPhone and search again, or pair it in Windows Bluetooth settings.";
        }

        FillIphones();
        RenderPhoneNotifications();
    }

    private void FillIphones()
    {
        syncingIphones = true;
        var keep = (PhonePicker.SelectedItem as IphoneCandidate)?.Id ?? phoneSettings.DeviceId;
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
