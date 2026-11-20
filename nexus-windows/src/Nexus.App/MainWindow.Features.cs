using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Nexus.ActivityHandoff;
using Nexus.Calendar;
using Nexus.Contacts;
using Nexus.Localization;
using Nexus.Messages;
using Nexus.Protocol;
using Windows.Storage.Streams;

namespace Nexus.App;

/// The catalog pages that travel as feature messages, as on the Mac: Activity handoff, Remote control,
/// Calls & Messages, Sound on phone, and the phone's Photos, Contacts, and Calendar. The pages are built
/// in code once and refreshed in place, so a field keeps what is typed in it.
public sealed partial class MainWindow
{
    private FeatureHub hub = null!;
    private readonly Dictionary<string, FeaturePageBase> featurePages = new();
    private bool featureRenderQueued;

    private static readonly string[] FeatureModes = { "handoff", "remote", "calls", "sound", "photos", "contacts", "calendar" };

    private bool FeatureMode => FeatureModes.Contains(mode);

    private void LoadFeatures()
    {
        hub = new FeatureHub(model, DispatcherQueue);
        hub.Changed += RenderFeaturesSoon;
        hub.Handoff.Changed += RenderFeaturesSoon;
        hub.Calls.Changed += RenderFeaturesSoon;
        hub.Messages.Changed += RenderFeaturesSoon;
        hub.Remote.Changed += RenderFeaturesSoon;
        hub.Photos.Changed += RenderFeaturesSoon;
        hub.Contacts.Changed += RenderFeaturesSoon;
        hub.Calendar.Changed += RenderFeaturesSoon;
        hub.Streaming.Changed += RenderFeaturesSoon;
        hub.NotificationPosted += item =>
        {
            if (item.Code is { } code)
            {
                CodeArrived(code);
            }

            if (phoneSettings.ShowToasts)
            {
                phoneToasts.Show(item);
            }

            phoneVersion++;
            RenderPhoneNotifications();
        };
        hub.NotificationNoted += note =>
        {
            phoneNote = L.T(note);
            RenderPhoneNotifications();
            if (note == "Reply sent.")
            {
                // The line only confirms the send, so it goes away by itself.
                var shown = phoneNote;
                _ = Task.Delay(3000).ContinueWith(_ => DispatcherQueue.TryEnqueue(() =>
                {
                    if (phoneNote == shown)
                    {
                        phoneNote = "";
                        RenderPhoneNotifications();
                    }
                }));
            }
        };
        hub.NotificationRemoved += item =>
        {
            phoneToasts.Remove(item);
            phoneVersion++;
            RenderPhoneNotifications();
        };
        // An iPhone connected for its notifications, or over classic Bluetooth as Dynamic Lock uses it, is near
        // even when Nexus on it does not advertise.
        hub.ConnectedOtherwise = id => (ancs.Connected || classicIphone.Connected) && model.Trusted.Any(record => record.DeviceId == id && record.Platform == DevicePlatform.Ios);
        // The iPhone paired for its notifications is heard from its paired address, also while Nexus on it
        // is in the background and does not advertise the Nexus service.
        model.SignalOwner = address =>
            hub.Away.Phone is Guid phone
            && ancs.Address == address
            && model.Trusted.Any(record => record.DeviceId == phone && record.Platform == DevicePlatform.Ios)
                ? phone
                : null;
        if (tray is not null)
        {
            tray.BrowserTargets = () => hub.Peers(FeatureName.Handoff).Select(peer => (peer.Id, peer.Name)).ToList();
            tray.SendBrowserTab = id => DispatcherQueue.TryEnqueue(() => _ = SendBrowserTabAsync(id));
        }

        featurePages["handoff"] = new HandoffPage(this);
        featurePages["remote"] = new RemotePage(this);
        featurePages["calls"] = new CallsPage(this);
        featurePages["sound"] = new SoundPage(this);
        featurePages["photos"] = new PhotosPage(this);
        featurePages["contacts"] = new ContactsPage(this);
        featurePages["calendar"] = new CalendarPage(this);
        BuildSettingsExtra();
    }

    private void RenderFeaturesSoon()
    {
        if (featureRenderQueued)
        {
            return;
        }

        featureRenderQueued = true;
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            featureRenderQueued = false;
            RenderFeatures();
            RenderSettingsExtra();
            if (mode == "devices")
            {
                RenderTrust();
                UiText.Translate(DevicesPanel);
            }
        });
    }

    private void RenderFeatures()
    {
        var show = !settingsOpen && FeatureMode && featurePages.ContainsKey(mode);
        FeatureHost.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        if (!show)
        {
            return;
        }

        var page = featurePages[mode];
        if (FeatureHost.Children.Count != 1 || !ReferenceEquals(FeatureHost.Children[0], page.Root))
        {
            FeatureHost.Children.Clear();
            FeatureHost.Children.Add(page.Root);
            page.Shown();
        }

        page.Update();
        UiText.Translate(page.Root);
    }

    /// Opens a page from elsewhere, such as Message on a contact.
    private void ShowPage(string page)
    {
        mode = page;
        settingsOpen = false;
        Render();
    }

    private async Task SendBrowserTabAsync(Guid peer)
    {
        var tab = await Task.Run(BrowserTab.Read);
        var name = hub.Peers(FeatureName.Handoff).FirstOrDefault(item => item.Id == peer)?.Name;
        if (tab is null || name is null || HandoffRule.Message(tab) is not { } message)
        {
            hub.Handoff.Status = "Open a page in Edge, Chrome, or Firefox first.";
            RenderFeaturesSoon();
            return;
        }

        hub.Send(message, peer);
        hub.Handoff.Sent(message, name);
    }

    // Small builders shared by the pages

    private static TextBlock PageTitle(string text) => new()
    {
        Text = text,
        Style = (Style)Application.Current.Resources["TitleTextBlockStyle"],
        Margin = new Thickness(0, 0, 0, 4),
    };

    private static TextBlock Strong(string text) => new()
    {
        Text = text,
        Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
        Margin = new Thickness(0, 12, 0, 0),
        TextWrapping = TextWrapping.WrapWholeWords,
    };

    private static TextBlock Small(string text = "") => new()
    {
        Text = text,
        Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
        Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        TextWrapping = TextWrapping.WrapWholeWords,
    };

    private static Border Box(UIElement child) => new()
    {
        Style = (Style)Application.Current.Resources["SettingsCard"],
        Child = child,
    };

    private static Border ToggleCard(string title, string caption, ToggleSwitch toggle)
    {
        toggle.OnContent = "";
        toggle.OffContent = "";
        toggle.MinWidth = 0;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(toggle, title);
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        text.Children.Add(new TextBlock { Text = title, TextWrapping = TextWrapping.WrapWholeWords });
        if (caption.Length > 0)
        {
            text.Children.Add(Small(caption));
        }

        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(text);
        Grid.SetColumn(toggle, 1);
        row.Children.Add(toggle);
        return Box(row);
    }

    private static Button Accent(string text)
    {
        var button = new Button { Content = text, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
        return button;
    }

    private static ScrollViewer Scrolling(StackPanel content)
    {
        content.MaxWidth = 640;
        content.HorizontalAlignment = HorizontalAlignment.Stretch;
        content.Spacing = 8;
        return new ScrollViewer { Content = content, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    }

    private static string Clock(DateTimeOffset date)
    {
        var local = date.ToLocalTime();
        return local.Date == DateTime.Today ? local.ToString("t") : local.ToString("g");
    }

    private static async Task<BitmapImage?> Picture(byte[] bytes, int height)
    {
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(bytes.AsBuffer());
            stream.Seek(0);
            var image = new BitmapImage { DecodePixelHeight = height };
            await image.SetSourceAsync(stream);
            return image;
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// A list of devices to pick from. It keeps the pick while the list stays the same.
    private sealed class PeerPicker
    {
        string shown = "";
        bool filling;

        public ComboBox Box { get; } = new() { MinWidth = 260, PlaceholderText = "No device" };
        public event Action<Guid>? Picked;

        public PeerPicker(string header)
        {
            Box.Header = header;
            Box.SelectionChanged += (_, _) =>
            {
                if (!filling && Box.SelectedItem is ComboBoxItem { Tag: Guid id })
                {
                    Picked?.Invoke(id);
                }
            };
        }

        public Guid? Selected => (Box.SelectedItem as ComboBoxItem)?.Tag as Guid?;

        public void Sync(IReadOnlyList<FeaturePeer> peers, Guid? want)
        {
            var key = string.Join("|", peers.Select(peer => $"{peer.Id}{peer.Name}"));
            filling = true;
            if (key != shown)
            {
                shown = key;
                Box.Items.Clear();
                foreach (var peer in peers)
                {
                    Box.Items.Add(new ComboBoxItem { Content = peer.Name, Tag = peer.Id });
                }
            }

            var target = Box.Items.OfType<ComboBoxItem>().FirstOrDefault(item => item.Tag is Guid id && id == want)
                ?? Box.Items.OfType<ComboBoxItem>().FirstOrDefault(item => item.Tag is Guid id && id == Selected)
                ?? Box.Items.OfType<ComboBoxItem>().FirstOrDefault();
            if (!ReferenceEquals(Box.SelectedItem, target))
            {
                Box.SelectedItem = target;
            }

            filling = false;
        }
    }

    private abstract class FeaturePageBase(MainWindow window)
    {
        protected MainWindow Window { get; } = window;
        protected FeatureHub Hub => Window.hub;
        public abstract FrameworkElement Root { get; }
        public abstract void Update();
        public virtual void Shown() { }
    }

    // Activity handoff

    private sealed class HandoffPage : FeaturePageBase
    {
        readonly StackPanel content = new();
        readonly PeerPicker picker = new("Device");
        readonly TextBox draft = new() { PlaceholderText = "Link or text", AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MaxHeight = 120 };
        readonly TextBlock empty = Note("No trusted device takes links yet.");
        readonly StackPanel form = new() { Spacing = 8 };
        readonly TextBlock status = Small();
        readonly ToggleSwitch openLinks = new();
        readonly StackPanel recent = new() { Spacing = 8 };
        readonly Button sendButton = Accent("Open on Device");
        string recentShown = "-";
        Guid? target;

        public HandoffPage(MainWindow window) : base(window)
        {
            Root = Scrolling(content);
            content.Children.Add(PageTitle("Activity handoff"));
            content.Children.Add(Note("A link opens on the other device: in its browser, or as a call or message on a phone. Other text arrives on its clipboard."));
            content.Children.Add(Strong("Continue on another device"));
            var buttons = new Grid();
            var tab = new Button { Content = "Send Browser Tab" };
            tab.Click += async (_, _) =>
            {
                var read = await Task.Run(BrowserTab.Read);
                if (read is null)
                {
                    Hub.Handoff.Status = "Open a page in Edge, Chrome, or Firefox first.";
                    Update();
                    return;
                }

                draft.Text = read;
                SendDraft();
            };
            sendButton.HorizontalAlignment = HorizontalAlignment.Right;
            sendButton.Click += (_, _) => SendDraft();
            buttons.Children.Add(tab);
            buttons.Children.Add(sendButton);
            draft.TextChanged += (_, _) => sendButton.IsEnabled = draft.Text.Trim().Length > 0;
            sendButton.IsEnabled = false;
            picker.Picked += id => target = id;
            form.Children.Add(picker.Box);
            form.Children.Add(draft);
            form.Children.Add(buttons);
            var card = new StackPanel { Spacing = 8 };
            card.Children.Add(empty);
            card.Children.Add(form);
            content.Children.Add(Box(card));
            content.Children.Add(status);
            openLinks.IsOn = Hub.Handoff.OpenLinks;
            openLinks.Toggled += (_, _) => Hub.Handoff.OpenLinks = openLinks.IsOn;
            content.Children.Add(ToggleCard("Open links from trusted devices", "When this is off, a link from another device goes to the clipboard instead.", openLinks));
            content.Children.Add(Strong("Recent"));
            content.Children.Add(recent);
        }

        public override FrameworkElement Root { get; }

        void SendDraft()
        {
            var peers = Hub.Peers(FeatureName.Handoff);
            var peer = peers.FirstOrDefault(item => item.Id == picker.Selected) ?? peers.FirstOrDefault();
            if (peer is null || HandoffRule.Message(draft.Text) is not { } message)
            {
                return;
            }

            Hub.Send(message, peer.Id);
            Hub.Handoff.Sent(message, peer.Name);
            draft.Text = "";
        }

        public override void Update()
        {
            var peers = Hub.Peers(FeatureName.Handoff);
            picker.Sync(peers, target);
            empty.Visibility = peers.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            form.Visibility = peers.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
            status.Text = Hub.Handoff.Status ?? "";
            status.Visibility = string.IsNullOrEmpty(Hub.Handoff.Status) ? Visibility.Collapsed : Visibility.Visible;
            openLinks.IsOn = Hub.Handoff.OpenLinks;
            var history = Hub.Handoff.History;
            var key = history.Count == 0 ? "" : $"{history.Count}{history[0].Date.Ticks}";
            if (key == recentShown)
            {
                return;
            }

            recentShown = key;
            recent.Children.Clear();
            if (history.Count == 0)
            {
                recent.Children.Add(Note("Nothing sent or received yet."));
            }

            foreach (var item in history)
            {
                var text = new StackPanel { Spacing = 2 };
                text.Children.Add(new TextBlock { Text = item.Shown, TextWrapping = TextWrapping.Wrap, MaxLines = 2, TextTrimming = TextTrimming.CharacterEllipsis, IsTextSelectionEnabled = true });
                text.Children.Add(Small(L.F(item.Incoming ? "From {0} · {1}" : "To {0} · {1}", item.PeerName, Clock(item.Date))));
                var row = new Grid { ColumnSpacing = 12 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.Children.Add(text);
                if (item.Url is string url)
                {
                    var open = new Button { Content = "Open", VerticalAlignment = VerticalAlignment.Center };
                    open.Click += (_, _) => FeatureHub.Launch(url);
                    Grid.SetColumn(open, 1);
                    row.Children.Add(open);
                }

                recent.Children.Add(Box(row));
            }
        }
    }

    // Remote control

    private sealed class RemotePage : FeaturePageBase
    {
        readonly StackPanel content = new();
        readonly ToggleSwitch allowed = new();
        readonly StackPanel phones = new() { Spacing = 8 };
        readonly StackPanel recent = new() { Spacing = 8 };
        string shown = "";

        public RemotePage(MainWindow window) : base(window)
        {
            Root = Scrolling(content);
            content.Children.Add(PageTitle("Remote control"));
            content.Children.Add(Note("The Remote tab on a trusted iPhone or Android phone locks this PC, puts it or its display to sleep, sets the volume, and plays, pauses, or skips in whatever app is playing. The phone is the remote; nothing controls the phone."));
            allowed.IsOn = Hub.Remote.Allowed;
            allowed.Toggled += (_, _) => Hub.Remote.Allowed = allowed.IsOn;
            content.Children.Add(ToggleCard("Let trusted phones control this PC", "Windows asks for no permission for this.", allowed));
            content.Children.Add(Strong("Phones"));
            content.Children.Add(phones);
            content.Children.Add(Strong("Recent commands"));
            content.Children.Add(recent);
        }

        public override FrameworkElement Root { get; }

        public override void Update()
        {
            allowed.IsOn = Hub.Remote.Allowed;
            var list = Hub.Peers(FeatureName.DeviceControl, true);
            var key = string.Join("|", list.Select(peer => peer.Name)) + "#" + Hub.Remote.Recent.Count + (Hub.Remote.Recent.FirstOrDefault()?.Date.Ticks ?? 0);
            if (key == shown)
            {
                return;
            }

            shown = key;
            phones.Children.Clear();
            if (list.Count == 0)
            {
                phones.Children.Add(Note("No trusted phone with the remote is nearby."));
            }

            foreach (var phone in list)
            {
                phones.Children.Add(Box(new TextBlock { Text = phone.Name }));
            }

            recent.Children.Clear();
            if (Hub.Remote.Recent.Count == 0)
            {
                recent.Children.Add(Note("Nothing yet."));
            }

            foreach (var item in Hub.Remote.Recent)
            {
                var text = new StackPanel { Spacing = 2 };
                text.Children.Add(new TextBlock { Text = item.Action });
                if (item.Failure is string failure)
                {
                    text.Children.Add(new TextBlock { Text = failure, Foreground = (Brush)Application.Current.Resources["SystemFillColorCriticalBrush"], TextWrapping = TextWrapping.WrapWholeWords });
                }

                text.Children.Add(Small($"{item.PeerName} · {Clock(item.Date)}"));
                recent.Children.Add(Box(text));
            }
        }
    }

    // Calls & Messages

    private sealed class CallsPage : FeaturePageBase
    {
        readonly StackPanel content = new();
        readonly PeerPicker picker = new("Phone");
        readonly TextBox number = new() { PlaceholderText = "Phone number" };
        readonly Button call = Accent("Call");
        readonly TextBlock empty = Note("No trusted phone is nearby.");
        readonly StackPanel form = new() { Spacing = 8 };
        readonly TextBlock callStatus = Small();
        readonly StackPanel recent = new() { Spacing = 8 };
        readonly TextBox to = new() { Header = "To", PlaceholderText = "Number or email, comma between several" };
        readonly TextBox body = new() { Header = "Message", AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 80 };
        readonly TextBlock messageStatus = Small();
        readonly Button write = Accent("Write on Phone");
        string recentShown = "";

        public CallsPage(MainWindow window) : base(window)
        {
            Root = Scrolling(content);
            content.Children.Add(PageTitle("Calls & Messages"));
            content.Children.Add(Strong("Call from the phone"));
            var dialRow = new Grid { ColumnSpacing = 8 };
            dialRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            dialRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            dialRow.Children.Add(number);
            Grid.SetColumn(call, 1);
            dialRow.Children.Add(call);
            call.IsEnabled = false;
            number.TextChanged += (_, _) => call.IsEnabled = CallDial.Clean(number.Text) is not null;
            number.KeyDown += (_, args) =>
            {
                if (args.Key == Windows.System.VirtualKey.Enter)
                {
                    Call();
                }
            };
            call.Click += (_, _) => Call();
            picker.Picked += id => Hub.CallPhone = id;
            form.Children.Add(picker.Box);
            form.Children.Add(dialRow);
            form.Children.Add(callStatus);
            form.Children.Add(recent);
            var card = new StackPanel { Spacing = 8 };
            card.Children.Add(empty);
            card.Children.Add(form);
            content.Children.Add(Box(card));
            content.Children.Add(Small("The phone shows its own Call prompt or dialer and you tap Call there: Nexus places no call by itself, and iOS lets no app do it. Phone numbers clicked in other apps can open Nexus too: pick Nexus for tel: links in Windows Settings › Apps › Default apps."));
            content.Children.Add(Strong("Message from the phone"));
            var message = new StackPanel { Spacing = 8 };
            message.Children.Add(to);
            message.Children.Add(body);
            var sendRow = new Grid { ColumnSpacing = 8 };
            sendRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            sendRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            messageStatus.VerticalAlignment = VerticalAlignment.Center;
            sendRow.Children.Add(messageStatus);
            Grid.SetColumn(write, 1);
            sendRow.Children.Add(write);
            message.Children.Add(sendRow);
            to.TextChanged += (_, _) => { Hub.Messages.To = to.Text; Refresh(); };
            body.TextChanged += (_, _) => { Hub.Messages.Body = body.Text; Refresh(); };
            write.Click += (_, _) =>
            {
                if (Hub.Compose(to.Text, body.Text))
                {
                    body.Text = "";
                }
            };
            content.Children.Add(Box(message));
            content.Children.Add(Small("The phone opens the message ready to send and you tap Send: Nexus sends no SMS by itself, and on an iPhone no app can read SMS and iMessage."));
        }

        public override FrameworkElement Root { get; }

        void Call()
        {
            if (CallDial.Clean(number.Text) is not null && Hub.Dial(number.Text, null))
            {
                number.Text = "";
            }
        }

        void Refresh() => write.IsEnabled = Hub.Peers(FeatureName.Messages, true).Count > 0
            && (MessageDraft.Recipients(to.Text).Count > 0 || body.Text.Length > 0);

        public override void Update()
        {
            var phones = Hub.Peers(FeatureName.Calls, true);
            picker.Sync(phones, Hub.CallPhone);
            empty.Visibility = phones.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            form.Visibility = phones.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
            callStatus.Text = Hub.Calls.Status ?? "";
            callStatus.Visibility = Hub.Calls.Status is null ? Visibility.Collapsed : Visibility.Visible;
            if (to.FocusState == FocusState.Unfocused && to.Text != Hub.Messages.To)
            {
                to.Text = Hub.Messages.To;
            }

            if (body.FocusState == FocusState.Unfocused && body.Text != Hub.Messages.Body)
            {
                body.Text = Hub.Messages.Body;
            }

            messageStatus.Text = Hub.Messages.Status ?? "";
            Refresh();
            var key = $"{Hub.Calls.Recent.Count}{Hub.Calls.Recent.FirstOrDefault()?.Date.Ticks}";
            if (key == recentShown)
            {
                return;
            }

            recentShown = key;
            recent.Children.Clear();
            foreach (var item in Hub.Calls.Recent)
            {
                var text = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                text.Children.Add(new TextBlock { Text = item.Name ?? item.Number });
                text.Children.Add(Small((item.Name is null ? "" : item.Number + " · ") + $"{item.Phone} · {Clock(item.Date)}"));
                var again = new Button { Content = "Call Again", VerticalAlignment = VerticalAlignment.Center };
                var dialled = item;
                again.Click += (_, _) => Hub.Dial(dialled.Number, dialled.Name);
                var row = new Grid { ColumnSpacing = 12 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.Children.Add(text);
                Grid.SetColumn(again, 1);
                row.Children.Add(again);
                recent.Children.Add(row);
            }
        }

        /// Fills the To field, as Message on a contact does.
        public void Address(string recipient)
        {
            Hub.Messages.To = recipient;
            to.Text = recipient;
            body.Focus(FocusState.Programmatic);
        }
    }

    // Sound on phone

    private sealed class SoundPage : FeaturePageBase
    {
        readonly StackPanel content = new();
        readonly PeerPicker picker = new("Phone");
        readonly TextBlock empty = Note("No trusted phone is nearby.");
        readonly StackPanel form = new() { Spacing = 8 };
        readonly TextBlock playing = new() { VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.WrapWholeWords };
        readonly Button play = Accent("Play This PC's Sound");
        readonly Button stop = Accent("Stop");
        readonly TextBlock status = Small();
        readonly TextBlock hearing = new() { VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.WrapWholeWords };
        readonly Button stopHearing = new() { Content = "Stop" };
        readonly TextBlock hearingStatus = Small();
        readonly ToggleSwitch mute = new();

        public SoundPage(MainWindow window) : base(window)
        {
            Root = Scrolling(content);
            content.Children.Add(PageTitle("Sound on phone"));
            content.Children.Add(Strong("Sound on the phone"));
            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(playing);
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            buttons.Children.Add(play);
            buttons.Children.Add(stop);
            Grid.SetColumn(buttons, 1);
            row.Children.Add(buttons);
            play.Click += (_, _) =>
            {
                var phones = Hub.Peers(FeatureName.MediaStreaming, true);
                var phone = phones.FirstOrDefault(peer => peer.Id == picker.Selected) ?? phones.FirstOrDefault();
                if (phone is not null)
                {
                    Hub.Streaming.Phone = phone.Id;
                    Hub.Streaming.Start(phone.Id);
                }
            };
            stop.Click += (_, _) => Hub.Streaming.Stop();
            picker.Picked += id => Hub.Streaming.Phone = id;
            form.Children.Add(picker.Box);
            form.Children.Add(row);
            var card = new StackPanel { Spacing = 8 };
            card.Children.Add(empty);
            card.Children.Add(form);
            card.Children.Add(status);
            content.Children.Add(Box(card));
            content.Children.Add(Small("What this PC plays goes to the phone, so the phone and its headphones work as a speaker on the same network. On Windows 11 Nexus's own sounds stay here. The phone keeps playing in the background and shows play and pause on its lock screen."));
            content.Children.Add(Strong("Phone sound on this PC"));
            var hearRow = new Grid { ColumnSpacing = 8 };
            hearRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            hearRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            hearRow.Children.Add(hearing);
            Grid.SetColumn(stopHearing, 1);
            hearRow.Children.Add(stopHearing);
            stopHearing.Click += (_, _) => Hub.Streaming.StopHearing();
            var hearCard = new StackPanel { Spacing = 8 };
            hearCard.Children.Add(hearRow);
            hearCard.Children.Add(hearingStatus);
            content.Children.Add(Box(hearCard));
            content.Children.Add(Small("On an iPhone or an Android phone, open the Media tab in Nexus, pick this PC, and start sending. The sound of the phone's apps plays here. iOS keeps Apple Music, Netflix, and other protected sound out of it; Android sends only apps that allow it."));
            mute.IsOn = Hub.Streaming.MuteHere;
            mute.Toggled += (_, _) => Hub.Streaming.MuteHere = mute.IsOn;
            content.Children.Add(ToggleCard("Mute this PC while the phone plays", "The volume comes back when the stream stops.", mute));
        }

        public override FrameworkElement Root { get; }

        public override void Update()
        {
            var streaming = Hub.Streaming;
            var phones = Hub.Peers(FeatureName.MediaStreaming, true);
            picker.Sync(phones, streaming.Playing ?? streaming.Phone);
            picker.Box.IsEnabled = streaming.Playing is null;
            empty.Visibility = phones.Count == 0 && streaming.Playing is null ? Visibility.Visible : Visibility.Collapsed;
            form.Visibility = empty.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
            var name = phones.FirstOrDefault(peer => peer.Id == streaming.Playing)?.Name ?? L.T("the phone");
            playing.Text = streaming.Playing is null ? "" : L.F("Playing on {0}", name);
            play.Visibility = streaming.Playing is null ? Visibility.Visible : Visibility.Collapsed;
            stop.Visibility = streaming.Playing is null ? Visibility.Collapsed : Visibility.Visible;
            status.Text = streaming.Status ?? "";
            status.Visibility = string.IsNullOrEmpty(streaming.Status) ? Visibility.Collapsed : Visibility.Visible;
            hearing.Text = streaming.Hearing is string from ? L.F("Playing the sound of {0}", from) : L.T("Nothing is playing from a phone.");
            stopHearing.Visibility = streaming.Hearing is null ? Visibility.Collapsed : Visibility.Visible;
            hearingStatus.Text = streaming.HearingStatus ?? "";
            hearingStatus.Visibility = string.IsNullOrEmpty(streaming.HearingStatus) ? Visibility.Collapsed : Visibility.Visible;
            mute.IsOn = streaming.MuteHere;
        }
    }

    // Photos

    private sealed class PhotosPage : FeaturePageBase
    {
        readonly Grid root = new() { RowSpacing = 12 };
        readonly PeerPicker picker = new("Phone");
        readonly TextBlock counter = Small();
        readonly ProgressRing loading = new() { Width = 16, Height = 16, IsActive = false };
        readonly Button reload = new() { Content = "Reload" };
        readonly Button download = Accent("Download");
        readonly GridView grid = new() { SelectionMode = ListViewSelectionMode.Multiple, IsItemClickEnabled = false };
        readonly TextBlock empty = Note("Open Nexus on a trusted iPhone or Android phone to see its photos here.");
        readonly TextBlock status = new() { TextWrapping = TextWrapping.WrapWholeWords, HorizontalAlignment = HorizontalAlignment.Center };
        readonly Dictionary<string, Image> images = new();
        bool syncingSelection;
        ScrollViewer? scroller;

        public PhotosPage(MainWindow window) : base(window)
        {
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var header = new Grid { ColumnSpacing = 8 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var title = new StackPanel { Spacing = 8 };
            title.Children.Add(PageTitle("Photos"));
            title.Children.Add(picker.Box);
            header.Children.Add(title);
            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Bottom };
            actions.Children.Add(loading);
            counter.VerticalAlignment = VerticalAlignment.Center;
            actions.Children.Add(counter);
            actions.Children.Add(reload);
            actions.Children.Add(download);
            Grid.SetColumn(actions, 2);
            header.Children.Add(actions);
            root.Children.Add(header);
            Grid.SetRow(grid, 1);
            Grid.SetRow(empty, 1);
            root.Children.Add(grid);
            root.Children.Add(empty);
            Grid.SetRow(status, 2);
            root.Children.Add(status);
            picker.Picked += id => Open(id);
            reload.Click += (_, _) =>
            {
                Clear();
                Hub.Photos.Reload();
            };
            download.Click += (_, _) => Hub.Photos.Download();
            grid.SelectionChanged += (_, _) =>
            {
                if (syncingSelection)
                {
                    return;
                }

                Hub.Photos.Selection.Clear();
                foreach (var item in grid.SelectedItems.OfType<FrameworkElement>())
                {
                    if (item.Tag is string id)
                    {
                        Hub.Photos.Selection.Add(id);
                    }
                }

                Update();
            };
            grid.Loaded += (_, _) =>
            {
                scroller ??= FindScroller(grid);
                if (scroller is not null)
                {
                    scroller.ViewChanged += (_, _) =>
                    {
                        if (scroller.VerticalOffset >= scroller.ScrollableHeight - 400)
                        {
                            Hub.Photos.LoadMore();
                        }
                    };
                }
            };
            Hub.Photos.ItemsAdded += Added;
            Hub.Photos.ThumbArrived += async (id, bytes) =>
            {
                if (!images.TryGetValue(id, out var image))
                {
                    return;
                }

                // Decoded at the size the tile has on this screen, so a 4K monitor does not blur it and
                // a small one does not decode more than it shows.
                var scale = grid.XamlRoot?.RasterizationScale ?? 1;
                if (await Picture(bytes, (int)Math.Ceiling(110 * scale)) is { } picture)
                {
                    image.Source = picture;
                }
            };
        }

        public override FrameworkElement Root => root;

        public override void Shown()
        {
            var phones = Hub.Peers(FeatureName.Photos, true);
            if (Hub.Photos.Phone is null && phones.FirstOrDefault() is { } first)
            {
                Open(first.Id);
            }
        }

        void Open(Guid id)
        {
            if (Hub.Photos.Phone != id)
            {
                Clear();
            }

            Hub.Photos.Open(id);
        }

        void Clear()
        {
            images.Clear();
            grid.Items.Clear();
        }

        void Added(IReadOnlyList<PhotoItem> items)
        {
            foreach (var item in items)
            {
                var image = new Image { Stretch = Stretch.UniformToFill };
                images[item.Id] = image;
                var tile = new Grid
                {
                    Width = 110,
                    Height = 110,
                    Tag = item.Id,
                    CornerRadius = new CornerRadius(6),
                    Background = (Brush)Application.Current.Resources["ControlFillColorSecondaryBrush"],
                };
                tile.Children.Add(image);
                if (item.Kind == "video" && item.Duration is double duration)
                {
                    tile.Children.Add(new Border
                    {
                        Background = new SolidColorBrush(Windows.UI.Color.FromArgb(128, 0, 0, 0)),
                        CornerRadius = new CornerRadius(4),
                        Padding = new Thickness(4, 1, 4, 1),
                        Margin = new Thickness(4),
                        HorizontalAlignment = HorizontalAlignment.Right,
                        VerticalAlignment = VerticalAlignment.Bottom,
                        Child = new TextBlock { Text = TimeSpan.FromSeconds(duration).ToString(duration >= 3600 ? @"h\:mm\:ss" : @"m\:ss"), Foreground = new SolidColorBrush(Colors.White), FontSize = 11 },
                    });
                }

                ToolTipService.SetToolTip(tile, DateTimeOffset.FromUnixTimeSeconds((long)item.Created).ToLocalTime().ToString("g"));
                // The grid builds only the tiles near the screen. A thumbnail is asked for when its tile
                // comes up, so the photos in view are not kept waiting behind the whole page.
                var id = item.Id;
                tile.Loaded += (_, _) => Hub.Photos.Want(id);
                tile.Unloaded += (_, _) => Hub.Photos.Unwant(id);
                grid.Items.Add(tile);
            }
        }

        public override void Update()
        {
            var photos = Hub.Photos;
            var phones = Hub.Peers(FeatureName.Photos, true);
            picker.Sync(phones, photos.Phone);
            picker.Box.IsEnabled = phones.Count > 0;
            empty.Visibility = phones.Count == 0 && photos.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            loading.IsActive = photos.Loading;
            counter.Text = photos.Selection.Count == 0
                ? L.F("{0} of {1}", photos.Items.Count, photos.Total)
                : L.F("{0} selected", photos.Selection.Count);
            reload.IsEnabled = photos.Phone is not null;
            download.IsEnabled = photos.Selection.Count > 0;
            status.Text = photos.Status ?? "";
            status.Visibility = string.IsNullOrEmpty(photos.Status) ? Visibility.Collapsed : Visibility.Visible;
            if (photos.Selection.Count == 0 && grid.SelectedItems.Count > 0)
            {
                syncingSelection = true;
                grid.SelectedItems.Clear();
                syncingSelection = false;
            }
        }

        static ScrollViewer? FindScroller(DependencyObject node)
        {
            if (node is ScrollViewer viewer)
            {
                return viewer;
            }

            for (var index = 0; index < VisualTreeHelper.GetChildrenCount(node); index++)
            {
                if (FindScroller(VisualTreeHelper.GetChild(node, index)) is { } found)
                {
                    return found;
                }
            }

            return null;
        }
    }

    // Contacts

    private sealed class ContactsPage : FeaturePageBase
    {
        readonly Grid root = new() { RowSpacing = 12 };
        readonly PeerPicker picker = new("Phone");
        readonly TextBlock counter = Small();
        readonly ProgressRing loading = new() { Width = 16, Height = 16, IsActive = false };
        readonly Button refresh = new() { Content = "Refresh" };
        readonly TextBox search = new() { PlaceholderText = "Name, number, or email" };
        readonly StackPanel list = new() { Spacing = 8 };
        readonly TextBlock empty = Note("Open Nexus on a trusted iPhone or Android phone, turn on Contacts in its Settings, then press Refresh.");
        readonly TextBlock status = new() { TextWrapping = TextWrapping.WrapWholeWords, HorizontalAlignment = HorizontalAlignment.Center };
        string shown = "-";

        public ContactsPage(MainWindow window) : base(window)
        {
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var header = new Grid { ColumnSpacing = 8 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var title = new StackPanel { Spacing = 8 };
            title.Children.Add(PageTitle("Contacts"));
            title.Children.Add(picker.Box);
            header.Children.Add(title);
            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Bottom };
            actions.Children.Add(loading);
            counter.VerticalAlignment = VerticalAlignment.Center;
            actions.Children.Add(counter);
            actions.Children.Add(refresh);
            Grid.SetColumn(actions, 2);
            header.Children.Add(actions);
            root.Children.Add(header);
            Grid.SetRow(search, 1);
            root.Children.Add(search);
            var scroll = new ScrollViewer { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
            Grid.SetRow(scroll, 2);
            Grid.SetRow(empty, 2);
            root.Children.Add(scroll);
            root.Children.Add(empty);
            Grid.SetRow(status, 3);
            root.Children.Add(status);
            picker.Picked += id => Hub.Contacts.Load(id);
            refresh.Click += (_, _) =>
            {
                if ((picker.Selected ?? Hub.Peers(FeatureName.Contacts, true).FirstOrDefault()?.Id) is Guid id)
                {
                    Hub.Contacts.Load(id);
                }
            };
            search.TextChanged += (_, _) => Update();
        }

        public override FrameworkElement Root => root;

        public override void Update()
        {
            var contacts = Hub.Contacts;
            var phones = Hub.Peers(FeatureName.Contacts, true);
            picker.Sync(phones, contacts.Phone);
            picker.Box.IsEnabled = phones.Count > 0;
            refresh.IsEnabled = phones.Count > 0 && !contacts.Loading;
            loading.IsActive = contacts.Loading;
            counter.Text = contacts.Updated is DateTimeOffset updated ? L.F("{0} contacts · {1}", contacts.Items.Count, Clock(updated)) : "";
            empty.Visibility = contacts.Items.Count == 0 && !contacts.Loading ? Visibility.Visible : Visibility.Collapsed;
            status.Text = contacts.Status ?? "";
            status.Visibility = string.IsNullOrEmpty(contacts.Status) ? Visibility.Collapsed : Visibility.Visible;
            var key = $"{contacts.Items.Count}{contacts.Updated?.Ticks}|{search.Text}";
            if (key == shown)
            {
                return;
            }

            shown = key;
            list.Children.Clear();
            foreach (var item in ContactSearch.Filter(contacts.Items, search.Text).Take(500))
            {
                list.Children.Add(Card(item));
            }
        }

        Border Card(ContactItem item)
        {
            var panel = new StackPanel { Spacing = 4 };
            panel.Children.Add(new TextBlock { Text = item.Name, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextWrapping = TextWrapping.WrapWholeWords });
            if (!string.IsNullOrEmpty(item.Org))
            {
                panel.Children.Add(Small(item.Org));
            }

            foreach (var phone in item.Phones)
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(80) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var label = Small(phone.Label.Length == 0 ? "phone" : phone.Label);
                label.VerticalAlignment = VerticalAlignment.Center;
                row.Children.Add(label);
                var value = new TextBlock { Text = phone.Value, IsTextSelectionEnabled = true, VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(value, 1);
                row.Children.Add(value);
                var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
                var call = new Button { Content = new FontIcon { Glyph = "", FontSize = 14 }, Padding = new Thickness(8, 4, 8, 4) };
                ToolTipService.SetToolTip(call, "Call from the phone");
                var number = phone.Value;
                var name = item.Name;
                call.Click += (_, _) =>
                {
                    Hub.Dial(number, name);
                    Window.ShowPage("calls");
                };
                var message = new Button { Content = new FontIcon { Glyph = "", FontSize = 14 }, Padding = new Thickness(8, 4, 8, 4) };
                ToolTipService.SetToolTip(message, "Write a message on the phone");
                message.Click += (_, _) =>
                {
                    Window.ShowPage("calls");
                    (Window.featurePages["calls"] as CallsPage)?.Address(number);
                };
                buttons.Children.Add(call);
                buttons.Children.Add(message);
                Grid.SetColumn(buttons, 2);
                row.Children.Add(buttons);
                panel.Children.Add(row);
            }

            foreach (var email in item.Emails)
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(80) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.Children.Add(Small(email.Label.Length == 0 ? "email" : email.Label));
                var value = new TextBlock { Text = email.Value, IsTextSelectionEnabled = true };
                Grid.SetColumn(value, 1);
                row.Children.Add(value);
                panel.Children.Add(row);
            }

            return Box(panel);
        }
    }

    // Calendar

    private sealed class CalendarPage : FeaturePageBase
    {
        readonly Grid root = new() { RowSpacing = 12 };
        readonly PeerPicker picker = new("Phone");
        readonly TextBlock updatedText = Small();
        readonly ProgressRing loading = new() { Width = 16, Height = 16, IsActive = false };
        readonly Button refresh = new() { Content = "Refresh" };
        readonly StackPanel days = new() { Spacing = 8, MaxWidth = 720, HorizontalAlignment = HorizontalAlignment.Stretch };
        readonly TextBlock empty = Note("Open Nexus on a trusted iPhone or Android phone, turn on Calendar in its Settings, then press Refresh.");
        readonly TextBlock status = new() { TextWrapping = TextWrapping.WrapWholeWords, HorizontalAlignment = HorizontalAlignment.Center };
        string shown = "-";

        public CalendarPage(MainWindow window) : base(window)
        {
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var header = new Grid { ColumnSpacing = 8 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var title = new StackPanel { Spacing = 8 };
            title.Children.Add(PageTitle("Calendar"));
            title.Children.Add(picker.Box);
            header.Children.Add(title);
            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Bottom };
            actions.Children.Add(loading);
            updatedText.VerticalAlignment = VerticalAlignment.Center;
            actions.Children.Add(updatedText);
            actions.Children.Add(refresh);
            Grid.SetColumn(actions, 2);
            header.Children.Add(actions);
            root.Children.Add(header);
            var scroll = new ScrollViewer { Content = days, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
            Grid.SetRow(scroll, 1);
            Grid.SetRow(empty, 1);
            root.Children.Add(scroll);
            root.Children.Add(empty);
            Grid.SetRow(status, 2);
            root.Children.Add(status);
            picker.Picked += id => Hub.Calendar.Load(id);
            refresh.Click += (_, _) =>
            {
                if ((picker.Selected ?? Hub.Peers(FeatureName.Calendar, true).FirstOrDefault()?.Id) is Guid id)
                {
                    Hub.Calendar.Load(id);
                }
            };
        }

        public override FrameworkElement Root => root;

        public override void Shown()
        {
            if (Hub.Calendar.Events.Count == 0 && !Hub.Calendar.Loading
                && (Hub.Calendar.Phone ?? Hub.Peers(FeatureName.Calendar, true).FirstOrDefault()?.Id) is Guid id)
            {
                Hub.Calendar.Load(id);
            }
        }

        public override void Update()
        {
            var calendar = Hub.Calendar;
            var phones = Hub.Peers(FeatureName.Calendar, true);
            picker.Sync(phones, calendar.Phone);
            picker.Box.IsEnabled = phones.Count > 0;
            refresh.IsEnabled = phones.Count > 0 && !calendar.Loading;
            loading.IsActive = calendar.Loading;
            updatedText.Text = calendar.Updated is DateTimeOffset updated ? L.F("Updated {0}", Clock(updated)) : "";
            empty.Visibility = calendar.Events.Count == 0 && !calendar.Loading ? Visibility.Visible : Visibility.Collapsed;
            status.Text = calendar.Status ?? "";
            status.Visibility = string.IsNullOrEmpty(calendar.Status) ? Visibility.Collapsed : Visibility.Visible;
            var key = $"{calendar.Events.Count}{calendar.Updated?.Ticks}";
            if (key == shown)
            {
                return;
            }

            shown = key;
            days.Children.Clear();
            var culture = L.IsRussian ? new System.Globalization.CultureInfo("ru-RU") : System.Globalization.CultureInfo.CurrentCulture;
            foreach (var (day, events) in CalendarDays.Group(calendar.Events))
            {
                days.Children.Add(Strong(day.ToString("dddd, d MMMM", culture)));
                foreach (var item in events)
                {
                    days.Children.Add(Event(item));
                }
            }
        }

        static Border Event(CalendarEvent item)
        {
            var color = CalendarDays.Color(item.Color) is { } rgb
                ? new SolidColorBrush(Windows.UI.Color.FromArgb(255, rgb.R, rgb.G, rgb.B))
                : (Brush)Application.Current.Resources["AccentFillColorDefaultBrush"];
            var row = new Grid { ColumnSpacing = 10 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(4) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(new Border { Background = color, CornerRadius = new CornerRadius(2) });
            var text = new StackPanel { Spacing = 2 };
            text.Children.Add(new TextBlock { Text = item.Title.Length == 0 ? L.T("Untitled") : item.Title, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextWrapping = TextWrapping.WrapWholeWords });
            var start = DateTimeOffset.FromUnixTimeSeconds((long)item.Start).ToLocalTime();
            var end = DateTimeOffset.FromUnixTimeSeconds((long)Math.Max(item.Start, item.End)).ToLocalTime();
            text.Children.Add(Small(item.AllDay ? L.T("All day") : $"{start:t} – {end:t}"));
            if (!string.IsNullOrEmpty(item.Location))
            {
                text.Children.Add(Small(item.Location));
            }

            Grid.SetColumn(text, 1);
            row.Children.Add(text);
            if (!string.IsNullOrEmpty(item.Calendar))
            {
                var name = Small(item.Calendar);
                Grid.SetColumn(name, 2);
                row.Children.Add(name);
            }

            return Box(row);
        }
    }

    // Settings: language and Lock when away

    private readonly ComboBox languageBox = new() { MinWidth = 200 };
    private readonly TextBlock languageNote = Small();
    private readonly Button restartButton = new() { Content = "Restart Nexus", Visibility = Visibility.Collapsed };
    private readonly ToggleSwitch awayToggle = new();
    private readonly PeerPicker awayPicker = new("Phone");
    private readonly TextBlock awaySignal = Small();
    private bool syncingAway;

    private void BuildSettingsExtra()
    {
        SettingsExtra.Children.Add(Strong("Language"));
        languageBox.Items.Add(new ComboBoxItem { Content = "System", Tag = L.System });
        languageBox.Items.Add(new ComboBoxItem { Content = "English", Tag = L.English });
        // The language's own name, so it can be found in any language.
        languageBox.Items.Add(new ComboBoxItem { Content = "Русский", Tag = L.Russian });
        languageBox.SelectedItem = languageBox.Items.OfType<ComboBoxItem>().FirstOrDefault(item => (string)item.Tag == L.Choice);
        languageBox.SelectionChanged += (_, _) =>
        {
            if (languageBox.SelectedItem is ComboBoxItem { Tag: string choice })
            {
                L.Choose(choice);
                RenderSettingsExtra();
            }
        };
        restartButton.Click += (_, _) => Restart();
        var language = new StackPanel { Spacing = 8 };
        language.Children.Add(languageBox);
        language.Children.Add(languageNote);
        language.Children.Add(restartButton);
        SettingsExtra.Children.Add(Box(language));

        SettingsExtra.Children.Add(Strong("Lock when away"));
        awayToggle.IsOn = hub.Away.Enabled;
        awayToggle.Toggled += (_, _) =>
        {
            if (!syncingAway)
            {
                hub.SetAway(awayToggle.IsOn, awayPicker.Selected ?? hub.TrustedPhones().FirstOrDefault()?.Id);
            }
        };
        awayPicker.Picked += id =>
        {
            if (!syncingAway)
            {
                hub.SetAway(hub.Away.Enabled, id);
            }
        };
        var away = new StackPanel { Spacing = 8 };
        away.Children.Add(ToggleCard("Lock this PC when my phone goes away", "Like Dynamic Lock: the PC locks when the phone's Bluetooth is not heard for 45 seconds or stays weak for 25, and nobody has used the PC for 30 seconds. The phone is heard while Nexus is open on it, while an iPhone is connected on the Notifications page, or while it is connected to this PC over Bluetooth for calls or music.", awayToggle));
        away.Children.Add(awayPicker.Box);
        away.Children.Add(awaySignal);
        SettingsExtra.Children.Add(away);
        RenderSettingsExtra();
    }

    private void RenderSettingsExtra()
    {
        if (!settingsOpen)
        {
            return;
        }

        var changed = L.Choice != LaunchLanguage;
        languageNote.Text = changed ? L.T("Language changes after Nexus restarts.") : "";
        languageNote.Visibility = changed ? Visibility.Visible : Visibility.Collapsed;
        restartButton.Visibility = changed ? Visibility.Visible : Visibility.Collapsed;
        syncingAway = true;
        awayToggle.IsOn = hub.Away.Enabled;
        awayPicker.Sync(hub.TrustedPhones(), hub.Away.Phone);
        awayPicker.Box.IsEnabled = hub.Away.Enabled;
        syncingAway = false;
        awaySignal.Visibility = hub.Away.Enabled ? Visibility.Visible : Visibility.Collapsed;
        awaySignal.Text = hub.AwaySignal is double signal
            ? L.F("Signal: {0} dBm", Math.Round(signal))
            : hub.AwayLinked ? L.T("Connected over Bluetooth, no signal heard")
            : hub.AwayQuiet is int quiet ? L.F("Not heard for {0} s", quiet) : L.T("Not heard yet");
        UiText.Translate(SettingsExtra);
    }

    /// The language choice when Nexus started, to tell whether a restart is due.
    private static readonly string LaunchLanguage = L.Choice;

    private void Restart()
    {
        try
        {
            var exe = Environment.ProcessPath;
            if (exe is not null)
            {
                // The new process waits for this one to let go of the single-instance mutex.
                System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("cmd.exe", $"/c timeout /t 2 /nobreak >nul & start \"\" \"{exe}\"")
                {
                    CreateNoWindow = true,
                    UseShellExecute = false,
                })?.Dispose();
            }
        }
        catch (Exception)
        {
        }

        ExitFromTray();
    }
}
