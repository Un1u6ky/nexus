using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Nexus.ActivityHandoff;
using Nexus.Calendar;
using Nexus.Calls;
using Nexus.Contacts;
using Nexus.Localization;
using Nexus.Messages;
using Nexus.Pairing;
using Nexus.Protocol;
using Nexus.RemoteAudio;
using Windows.Storage.Streams;

namespace Nexus.App;

/// The catalog pages that travel as feature messages, as on the Mac: Activity handoff, Remote control,
/// Calls & Messages, Sound on phone, and the phone's Photos, Contacts, and Calendar. The pages are built
/// in code once and refreshed in place, so a field keeps what is typed in it.
public sealed partial class MainWindow
{
    private FeatureHub hub = null!;
    private RemotePage? remotePage;
    private readonly Dictionary<string, FeaturePageBase> featurePages = new();
    private bool featureRenderQueued;

    /// The pages built in code: Handoff and Calls fill the page, Photos, Contacts, and Calendar sit under Phone data.
    private static readonly string[] FeatureModes = { "handoff", "calls", "photos", "contacts", "calendar" };

    private bool FeatureMode => FeatureModes.Contains(mode);

    private void LoadFeatures()
    {
        hub = new FeatureHub(model, DispatcherQueue);
        HookCalls();
        hub.WebMediaOpen = (id, camera, microphone) => DispatcherQueue.TryEnqueue(() => phone.ReceiveWebMedia(id, camera, microphone));
        hub.WebMediaStop = id => DispatcherQueue.TryEnqueue(() => phone.StopWebMedia(id));
        model.WebPolicy = (kind, id) => kind switch
        {
            1 => model.WebClipboardEnabled && hub.Permissions.Allows(DevicePermissions.Kind.Clipboard, id),
            _ => true,
        };
        hub.Changed += RenderFeaturesSoon;
        hub.Handoff.Changed += RenderFeaturesSoon;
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
        featurePages["calls"] = new CallsPage(this);
        remotePage = new RemotePage(this);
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
            RenderQuietSettings();
            if (mode == "device")
            {
                RenderDevicePage();
            }
            else if (mode is "sound" or "camera" or "microphone")
            {
                RenderMedia();
            }
        });
    }

    private void RenderFeatures()
    {
        var show = FeatureMode && featurePages.ContainsKey(mode);
        var data = mode is "photos" or "contacts" or "calendar";
        FeatureHost.Visibility = show && !data ? Visibility.Visible : Visibility.Collapsed;
        if (settingsOpen && settingsPage == SettingsPage.Remote && remotePage is not null)
        {
            remotePage.Update();
        }

        if (!show)
        {
            return;
        }

        var page = featurePages[mode];
        var host = data ? DataHost : FeatureHost;
        if (host.Children.Count != 1 || !ReferenceEquals(host.Children[0], page.Root))
        {
            host.Children.Clear();
            host.Children.Add(page.Root);
            page.Shown();
        }

        page.Update();
        UiText.Translate(page.Root);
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
        Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush"),
        TextWrapping = TextWrapping.WrapWholeWords,
    };

    private static Border Box(UIElement child) => new()
    {
        Style = (Style)Application.Current.Resources["SettingsCard"],
        Child = child,
    };

    private static Border ToggleCard(string title, string caption, ToggleSwitch toggle)
    {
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
        var labeled = Labeled(toggle);
        Grid.SetColumn(labeled, 1);
        row.Children.Add(labeled);
        return Box(row);
    }

    private static Button Accent(string text)
    {
        var button = new Button { Content = text, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
        return button;
    }

    private static ScrollViewer Scrolling(StackPanel content)
    {
        content.HorizontalAlignment = HorizontalAlignment.Stretch;
        content.Spacing = 8;
        return new ScrollViewer { Content = content, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Padding = new Thickness(0, 0, 12, 24) };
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
        readonly TextBlock target = new() { Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextTrimming = TextTrimming.CharacterEllipsis };
        readonly TextBox draft = new() { PlaceholderText = "Link or text", AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MaxHeight = 120 };
        readonly TextBlock empty = Note("No trusted device takes links yet.");
        readonly StackPanel form = new() { Spacing = 8 };
        readonly TextBlock status = Small();
        readonly ToggleSwitch openLinks = new();
        readonly StackPanel recent = new() { Spacing = 8 };
        readonly Button sendButton = Accent("Open on Device");
        readonly Button clearHistory = new() { Content = "Clear all" };
        HandoffItem[]? recentShown;

        public HandoffPage(MainWindow window) : base(window)
        {
            Root = Scrolling(content);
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
            form.Children.Add(target);
            form.Children.Add(Small("A link opens on the other device. Other text goes to its clipboard."));
            form.Children.Add(draft);
            form.Children.Add(buttons);
            var card = new StackPanel { Spacing = 8 };
            card.Children.Add(empty);
            card.Children.Add(form);
            content.Children.Add(Box(card));
            content.Children.Add(status);
            openLinks.IsOn = Hub.Handoff.OpenLinks;
            openLinks.Toggled += (_, _) => Hub.Handoff.OpenLinks = openLinks.IsOn;
            content.Children.Add(ToggleCard("Open links right away", "When this is off, a link from another device goes to the clipboard instead.", openLinks));
            var historyHeader = new Grid { ColumnSpacing = 12 };
            historyHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            historyHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            historyHeader.Children.Add(Strong("Recent"));
            clearHistory.Click += (_, _) => Hub.Handoff.ClearHistory();
            Grid.SetColumn(clearHistory, 1);
            historyHeader.Children.Add(clearHistory);
            content.Children.Add(historyHeader);
            content.Children.Add(recent);
        }

        public override FrameworkElement Root { get; }

        /// The device in the Share menu, while it takes links.
        FeaturePeer? Peer() => Window.Chosen("share") is { } chosen ? Hub.Peers(FeatureName.Handoff).FirstOrDefault(item => item.Id == chosen.DeviceId) : null;

        void SendDraft()
        {
            var peer = Peer();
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
            var chosen = Window.Chosen("share");
            var peer = Peer();
            empty.Text = chosen is null
                ? L.T("No trusted device takes links yet.")
                : L.F("{0} cannot open links now. It takes them while it is on this network.", chosen.DeviceName);
            empty.Visibility = peer is null ? Visibility.Visible : Visibility.Collapsed;
            form.Visibility = peer is null ? Visibility.Collapsed : Visibility.Visible;
            target.Text = peer is null ? "" : L.F("Open on {0}", peer.Name);
            status.Text = Hub.Handoff.Status ?? "";
            status.Visibility = string.IsNullOrEmpty(Hub.Handoff.Status) ? Visibility.Collapsed : Visibility.Visible;
            openLinks.IsOn = Hub.Handoff.OpenLinks;
            var history = Hub.Handoff.History;
            clearHistory.IsEnabled = history.Count > 0;
            if (recentShown is not null && history.SequenceEqual(recentShown))
            {
                return;
            }

            recentShown = history.ToArray();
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
                var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(actions, 1);
                row.Children.Add(actions);
                if (HandoffOpen.Link(item.Shown) is { } url)
                {
                    var open = new Button { Content = "Open", VerticalAlignment = VerticalAlignment.Center };
                    open.Click += (_, _) => FeatureHub.Launch(url.OriginalString);
                    actions.Children.Add(open);
                }

                var copy = new Button { Content = L.T("Copy") };
                copy.Click += (_, _) => Hub.Handoff.CopyText?.Invoke(item.Shown);
                actions.Children.Add(copy);
                var delete = new Button { Content = L.T("Delete") };
                delete.Click += (_, _) => Hub.Handoff.Delete(item);
                actions.Children.Add(delete);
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
        readonly TextBlock recentTitle = Strong("Recent commands");
        string shown = "";

        public RemotePage(MainWindow window) : base(window)
        {
            Root = content;
            content.Spacing = 4;
            allowed.IsOn = Hub.Remote.Allowed;
            allowed.Toggled += (_, _) => Hub.Remote.Allowed = allowed.IsOn;
            content.Children.Add(ToggleCard("Let trusted phones control this PC", "The Remote tab on a trusted iPhone or Android phone locks this PC, puts it or its display to sleep, controls volume and playback, and lets the phone act as a mouse and keyboard.", allowed));
            content.Children.Add(phones);
            content.Children.Add(recentTitle);
            content.Children.Add(recent);
        }

        public override FrameworkElement Root { get; }

        public override void Update()
        {
            allowed.IsOn = Hub.Remote.Allowed;
            var list = Hub.Peers(FeatureName.DeviceControl, true);
            var key = string.Join("|", list.Select(peer => peer.Name + Window.hub.Permissions.Allows(Nexus.Pairing.DevicePermissions.Kind.Remote, peer.Id))) + "#" + Hub.Remote.Recent.Count + (Hub.Remote.Recent.FirstOrDefault()?.Date.Ticks ?? 0);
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
                phones.Children.Add(Box(new TextBlock { Text = Window.hub.Permissions.Allows(Nexus.Pairing.DevicePermissions.Kind.Remote, phone.Id) ? phone.Name : L.F("{0} · turned off on its page", phone.Name) }));
            }

            recent.Children.Clear();
            recentTitle.Visibility = Hub.Remote.Recent.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
            foreach (var item in Hub.Remote.Recent)
            {
                var text = new StackPanel { Spacing = 2 };
                text.Children.Add(new TextBlock { Text = item.Action });
                if (item.Failure is string failure)
                {
                    text.Children.Add(new TextBlock { Text = failure, Foreground = ThemeBrush.Get("SystemFillColorCriticalBrush"), TextWrapping = TextWrapping.WrapWholeWords });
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
        readonly TextBlock empty = Note("No trusted phone is nearby.");

        readonly StackPanel livePanel = new() { Spacing = 6 };
        readonly Border liveCard;
        readonly TextBlock liveCaller = new() { Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextWrapping = TextWrapping.WrapWholeWords };
        readonly TextBlock liveSource = Small();
        readonly TextBlock liveState = new();
        readonly TextBlock liveTimer = Small();
        readonly TextBlock liveStatus = Small();
        readonly StackPanel liveActions = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
        readonly Grid liveKeypad = new() { ColumnSpacing = 6, RowSpacing = 6, Visibility = Visibility.Collapsed };
        bool keypadOpen;
        string? liveCallId;
        string liveActionsShown = "";
        Guid? livePeer;
        PhoneCall? liveCurrent;
        CallsModel? liveCallsModel;

        readonly StackPanel callsGroup = new() { Spacing = 8 };
        readonly TextBox number = new() { PlaceholderText = "Phone number" };
        readonly Button call = Accent("Call");
        readonly StackPanel callForm = new() { Spacing = 8 };
        readonly TextBlock callsDisabledNote = Note("Calls are turned off for this phone on its page under Devices.");
        readonly TextBlock callsNote = Small("The call starts once you tap Call on the phone.");
        readonly TextBlock callStatus = Small();
        readonly StackPanel recent = new() { Spacing = 8 };
        readonly TextBlock recentEmpty = Note("Numbers you call from this PC show up here.");

        readonly StackPanel historyGroup = new() { Spacing = 8 };
        readonly StackPanel historyBody = new() { Spacing = 8, Visibility = Visibility.Collapsed };
        readonly Button historyCollapse = new() { Content = "Expand" };
        readonly Button clearHistory = new() { Content = "Clear history" };
        readonly Button loadMoreHistory = new() { Content = "Load more" };
        readonly TextBlock historyStatus = Small();
        readonly TextBlock historyEmpty = Note("No calls yet.");
        readonly StackPanel historyList = new() { Spacing = 8 };
        bool historyCollapsed = true;

        readonly StackPanel messagesGroup = new() { Spacing = 8 };
        readonly StackPanel messagesBody = new() { Spacing = 8, Visibility = Visibility.Collapsed };
        readonly Button messagesCollapse = new() { Content = "Expand" };
        bool messagesCollapsed = true;
        readonly TextBlock messagesPermissionNote = Note("Messages are turned off for this phone on its page under Devices.");
        readonly TextBlock messagesNote = Small("The message opens on the phone. Tap Send there.");
        readonly StackPanel syncPanel = new() { Spacing = 8 };
        readonly Button newMessage = new() { Content = "New message" };
        readonly Button refreshThreads = new() { Content = "Refresh" };
        readonly StackPanel threadsWrap = new() { Spacing = 8 };
        readonly StackPanel threadList = new() { Spacing = 6 };
        readonly TextBlock threadsEmpty = Note("No messages yet.");
        readonly Button loadMoreThreads = new() { Content = "Load more" };
        readonly StackPanel conversationPanel = new() { Spacing = 8 };
        readonly TextBlock conversationTitle = new() { Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        readonly Button backThreads = new() { Content = "Back" };
        readonly StackPanel bubbles = new() { Spacing = 6 };
        readonly Button loadOlder = new() { Content = "Load earlier messages" };
        readonly TextBox to = new() { Header = "To", PlaceholderText = "Number or email, comma between several" };
        readonly TextBox body = new() { Header = "Message", AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 80 };
        readonly TextBlock messageStatus = Small();
        readonly Button write = Accent("Send");
        readonly Border composeCard;
        readonly StackPanel draftsGroup = new() { Spacing = 4 };
        readonly StackPanel draftsList = new() { Spacing = 4 };

        Guid? phoneId;
        string phoneName = "";
        bool callsPeer, callsAllowed, callsExtended, messagesPeer, messagesAllowed, messagesSync;
        CallsModel? callsModel;
        MessagesModel? messagesModel;
        string loadedKey = "";
        string recentShown = "";
        string historyShown = "";
        string threadsShown = "";
        string conversationShown = "";
        string draftsShown = "";
        bool syncingText;
        Microsoft.UI.Dispatching.DispatcherQueueTimer? callClock;

        public CallsPage(MainWindow window) : base(window)
        {
            Root = Scrolling(content);

            livePanel.Children.Add(liveCaller);
            livePanel.Children.Add(liveSource);
            livePanel.Children.Add(liveState);
            livePanel.Children.Add(liveTimer);
            livePanel.Children.Add(liveStatus);
            livePanel.Children.Add(liveActions);
            for (var column = 0; column < 3; column++)
            {
                liveKeypad.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            }

            for (var row = 0; row < 4; row++)
            {
                liveKeypad.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            }

            var keys = new[] { "1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#" };
            for (var index = 0; index < keys.Length; index++)
            {
                var key = keys[index];
                var button = new Button { Content = key, Padding = new Thickness(8, 5, 8, 5), HorizontalAlignment = HorizontalAlignment.Stretch };
                button.Click += (_, _) => CallCommand("keypad", key);
                Grid.SetRow(button, index / 3);
                Grid.SetColumn(button, index % 3);
                liveKeypad.Children.Add(button);
            }

            livePanel.Children.Add(liveKeypad);
            liveCard = Box(livePanel);
            liveCard.Visibility = Visibility.Collapsed;
            content.Children.Add(liveCard);
            content.Children.Add(empty);

            content.Children.Add(callsGroup);
            callsGroup.Children.Add(Strong("Call from the phone"));
            callsGroup.Children.Add(callsDisabledNote);
            var dialRow = new Grid { ColumnSpacing = 8 };
            dialRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            dialRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            dialRow.Children.Add(number);
            Grid.SetColumn(call, 1);
            dialRow.Children.Add(call);
            call.IsEnabled = false;
            number.TextChanged += (_, _) => RefreshDialButton();
            number.KeyDown += (_, args) =>
            {
                if (args.Key == Windows.System.VirtualKey.Enter)
                {
                    Call();
                }
            };
            call.Click += (_, _) => Call();
            callForm.Children.Add(dialRow);
            callForm.Children.Add(callStatus);
            callForm.Children.Add(recentEmpty);
            callForm.Children.Add(recent);
            var callBox = new StackPanel { Spacing = 8 };
            callBox.Children.Add(callForm);
            callsGroup.Children.Add(Box(callBox));
            callsGroup.Children.Add(callsNote);

            content.Children.Add(historyGroup);
            var historyHeader = new Grid { ColumnSpacing = 8 };
            historyHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            historyHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            historyHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var historyTitle = Strong("Call history");
            historyTitle.VerticalAlignment = VerticalAlignment.Center;
            historyHeader.Children.Add(historyTitle);
            historyCollapse.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(historyCollapse, 1);
            historyHeader.Children.Add(historyCollapse);
            clearHistory.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(clearHistory, 2);
            historyHeader.Children.Add(clearHistory);
            historyGroup.Children.Add(historyHeader);
            historyBody.Children.Add(historyStatus);
            historyBody.Children.Add(historyEmpty);
            historyBody.Children.Add(historyList);
            historyBody.Children.Add(loadMoreHistory);
            historyGroup.Children.Add(historyBody);
            historyCollapse.Click += (_, _) =>
            {
                historyCollapsed = !historyCollapsed;
                historyCollapse.Content = L.T(historyCollapsed ? "Expand" : "Collapse");
                historyBody.Visibility = historyCollapsed ? Visibility.Collapsed : Visibility.Visible;
            };
            clearHistory.Click += (_, _) =>
            {
                if (callsAllowed && callsModel is not null)
                {
                    callsModel.Clear();
                }
            };
            loadMoreHistory.Click += (_, _) =>
            {
                if (callsAllowed && callsExtended && callsModel is not null && !callsModel.Loading)
                {
                    callsModel.Load(true);
                }
            };

            content.Children.Add(messagesGroup);
            var messagesTop = new Grid { ColumnSpacing = 8 };
            messagesTop.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            messagesTop.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var messagesTitle = Strong("Messages");
            messagesTitle.VerticalAlignment = VerticalAlignment.Center;
            messagesTop.Children.Add(messagesTitle);
            messagesCollapse.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(messagesCollapse, 1);
            messagesTop.Children.Add(messagesCollapse);
            messagesGroup.Children.Add(messagesTop);
            messagesBody.Children.Add(messagesPermissionNote);
            messagesBody.Children.Add(messagesNote);
            messagesBody.Children.Add(syncPanel);
            messagesGroup.Children.Add(messagesBody);
            messagesCollapse.Click += (_, _) =>
            {
                messagesCollapsed = !messagesCollapsed;
                messagesCollapse.Content = L.T(messagesCollapsed ? "Expand" : "Collapse");
                messagesBody.Visibility = messagesCollapsed ? Visibility.Collapsed : Visibility.Visible;
            };

            var messagesHeader = new Grid { ColumnSpacing = 8 };
            messagesHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            messagesHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var conversationsTitle = Strong("Conversations");
            conversationsTitle.VerticalAlignment = VerticalAlignment.Center;
            messagesHeader.Children.Add(conversationsTitle);
            var messageButtons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            messageButtons.Children.Add(newMessage);
            messageButtons.Children.Add(refreshThreads);
            Grid.SetColumn(messageButtons, 1);
            messagesHeader.Children.Add(messageButtons);
            syncPanel.Children.Add(messagesHeader);

            syncPanel.Children.Add(threadsWrap);
            threadsWrap.Children.Add(threadsEmpty);
            threadsWrap.Children.Add(threadList);
            threadsWrap.Children.Add(loadMoreThreads);

            syncPanel.Children.Add(conversationPanel);
            var conversationHeader = new Grid { ColumnSpacing = 8 };
            conversationHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            conversationHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            conversationHeader.Children.Add(conversationTitle);
            backThreads.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(backThreads, 1);
            conversationHeader.Children.Add(backThreads);
            conversationPanel.Children.Add(conversationHeader);
            conversationPanel.Children.Add(bubbles);
            conversationPanel.Children.Add(loadOlder);

            var composePanel = new StackPanel { Spacing = 8 };
            composePanel.Children.Add(to);
            composePanel.Children.Add(body);
            var sendRow = new Grid { ColumnSpacing = 8 };
            sendRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            sendRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            messageStatus.VerticalAlignment = VerticalAlignment.Center;
            sendRow.Children.Add(messageStatus);
            Grid.SetColumn(write, 1);
            sendRow.Children.Add(write);
            composePanel.Children.Add(sendRow);
            composeCard = Box(composePanel);
            composeCard.Visibility = Visibility.Collapsed;
            draftsGroup.Children.Add(Strong("Recent messages"));
            draftsGroup.Children.Add(draftsList);
            messagesBody.Children.Add(composeCard);
            messagesBody.Children.Add(draftsGroup);

            to.TextChanged += (_, _) =>
            {
                if (!syncingText && phoneId is Guid id)
                {
                    Hub.MessagesFor(id).To = to.Text;
                }
                RefreshComposeState();
            };
            body.TextChanged += (_, _) =>
            {
                if (!syncingText && phoneId is Guid id)
                {
                    Hub.MessagesFor(id).Body = body.Text;
                }
                RefreshComposeState();
            };
            write.Click += (_, _) => SendMessage();
            newMessage.Click += (_, _) =>
            {
                messagesModel?.Select(null);
            };
            refreshThreads.Click += (_, _) =>
            {
                if (messagesModel is not null)
                {
                    messagesModel.Load();
                    if (messagesModel.Selected is { } selected)
                    {
                        messagesModel.Select(selected);
                    }
                }
            };
            loadMoreThreads.Click += (_, _) => messagesModel?.Load(true);
            backThreads.Click += (_, _) => messagesModel?.Select(null);
            loadOlder.Click += (_, _) =>
            {
                if (messagesModel?.Selected is { } selected)
                {
                    messagesModel.Select(selected, more: true);
                }
            };

            callClock = window.DispatcherQueue.CreateTimer();
            callClock.Interval = TimeSpan.FromSeconds(1);
            callClock.Tick += (_, _) =>
            {
                if (liveCurrent is { } call && liveCard.Visibility == Visibility.Visible)
                {
                    liveTimer.Text = CallDuration(call);
                }
            };
            callClock.Start();

            content.Children.Add(Strong("Phone headset"));
            var headsetPanel = PhoneHeadsetPanel.Create(Hub.PhoneHeadset, window.OpenHeadsetDrivers);
            UiText.Translate(headsetPanel);
            content.Children.Add(headsetPanel);
        }

        public override FrameworkElement Root { get; }

        public override void Shown()
        {
            loadedKey = "";
        }

        void Call()
        {
            if (phoneId is not Guid id || !callsAllowed || !callsPeer || CallDial.Clean(number.Text) is null)
            {
                return;
            }

            if (Hub.Dial(number.Text, null))
            {
                number.Text = "";
            }
        }

        void RefreshDialButton() => call.IsEnabled = callsPeer && callsAllowed && CallDial.Clean(number.Text) is not null;

        void CallCommand(string action, string? value = null)
        {
            if (livePeer is not Guid peer || liveCallsModel?.Current is not { } call)
            {
                return;
            }

            Window.CallAction(peer, call, action, value);
        }

        void SendMessage()
        {
            if (phoneId is not Guid id || messagesModel is null || !messagesPeer || !messagesAllowed)
            {
                return;
            }

            if (messagesSync)
            {
                if (!messagesModel.Available)
                {
                    return;
                }

                var address = (messagesModel.Selected?.Address ?? to.Text).Trim();
                if (!MessagesModel.CanSend(address, body.Text))
                {
                    return;
                }

                messagesModel.SendSms(address, body.Text);
                body.Text = "";
            }
            else if (Hub.Compose(to.Text, body.Text))
            {
                body.Text = "";
            }
        }

        void RefreshComposeState()
        {
            if (phoneId is not Guid id || messagesModel is null || !messagesPeer || !messagesAllowed)
            {
                write.IsEnabled = false;
                return;
            }

            if (messagesSync)
            {
                write.Content = L.T("Send");
                var address = (messagesModel.Selected?.Address ?? to.Text).Trim();
                write.IsEnabled = messagesModel.Available && MessagesModel.CanSend(address, body.Text);
            }
            else
            {
                write.Content = L.T("Write on Phone");
                write.IsEnabled = Hub.Peers(FeatureName.Messages, true)
                    .Any(peer => peer.Id == id && Hub.Permissions.Allows(DevicePermissions.Kind.Messages, peer.Id))
                    && (MessageDraft.Recipients(to.Text).Count > 0 || body.Text.Length > 0);
            }
        }

        public override void Update()
        {
            // The phone in the Phone menu places the call and writes the message.
            var chosen = Window.Chosen("phone");
            var id = chosen?.DeviceId;
            var changedPhone = id != phoneId;
            phoneId = id;
            phoneName = chosen?.DeviceName ?? "";
            Hub.CallPhone = id;
            if (changedPhone)
            {
                loadedKey = "";
                recentShown = historyShown = threadsShown = conversationShown = draftsShown = liveActionsShown = "";
                liveCallId = null;
                keypadOpen = false;
            }

            callsPeer = id is Guid callsId && Hub.Peers(FeatureName.Calls, true).Any(peer => peer.Id == callsId);
            messagesPeer = id is Guid messagesId && Hub.Peers(FeatureName.Messages, true).Any(peer => peer.Id == messagesId);
            callsAllowed = id is Guid callsAllowedId && Hub.Permissions.Allows(DevicePermissions.Kind.Calls, callsAllowedId);
            messagesAllowed = id is Guid messagesAllowedId && Hub.Permissions.Allows(DevicePermissions.Kind.Messages, messagesAllowedId);
            callsExtended = callsPeer && callsAllowed && id is Guid callsExtendedId && Hub.HasFeature(callsExtendedId, FeatureName.CallsRemote);
            messagesSync = messagesPeer && messagesAllowed && id is Guid messagesSyncId && Hub.HasFeature(messagesSyncId, FeatureName.MessagesSync);
            callsModel = id is Guid callsModelId ? Hub.CallsFor(callsModelId) : null;
            messagesModel = id is Guid messagesModelId ? Hub.MessagesFor(messagesModelId) : null;

            var loadKey = $"{id}|{callsPeer}|{callsAllowed}|{callsExtended}|{messagesPeer}|{messagesAllowed}|{messagesSync}";
            if (loadKey != loadedKey)
            {
                loadedKey = loadKey;
                if (callsExtended && callsModel is not null)
                {
                    callsModel.StateRequest();
                    callsModel.Load();
                }

                if (messagesSync && messagesModel is not null)
                {
                    messagesModel.Load();
                }
            }

            var available = chosen is not null && (callsPeer || messagesPeer);
            empty.Text = chosen is null ? L.T("No trusted phone is nearby.") : L.T("The phone is not on this network.");
            empty.Visibility = available ? Visibility.Collapsed : Visibility.Visible;

            callsGroup.Visibility = callsPeer ? Visibility.Visible : Visibility.Collapsed;
            callsDisabledNote.Visibility = callsPeer && !callsAllowed ? Visibility.Visible : Visibility.Collapsed;
            callForm.Visibility = callsPeer && callsAllowed ? Visibility.Visible : Visibility.Collapsed;
            callsNote.Visibility = callsPeer && callsAllowed ? Visibility.Visible : Visibility.Collapsed;
            RefreshDialButton();
            callStatus.Text = callsAllowed ? callsModel?.Status ?? "" : "";
            callStatus.Visibility = callStatus.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            RenderRecent();
            UpdateLiveCard();
            if (liveCard.Visibility == Visibility.Visible)
            {
                empty.Visibility = Visibility.Collapsed;
            }

            historyGroup.Visibility = callsPeer && callsAllowed && callsExtended ? Visibility.Visible : Visibility.Collapsed;
            if (historyGroup.Visibility == Visibility.Visible)
            {
                RenderHistory();
            }

            messagesGroup.Visibility = messagesPeer ? Visibility.Visible : Visibility.Collapsed;
            messagesPermissionNote.Visibility = messagesPeer && !messagesAllowed ? Visibility.Visible : Visibility.Collapsed;
            messagesNote.Visibility = messagesPeer && messagesAllowed && !messagesSync ? Visibility.Visible : Visibility.Collapsed;
            syncPanel.Visibility = messagesSync ? Visibility.Visible : Visibility.Collapsed;
            composeCard.Visibility = messagesPeer && messagesAllowed ? Visibility.Visible : Visibility.Collapsed;
            if (messagesModel is not null)
            {
                if (to.FocusState == FocusState.Unfocused && to.Text != messagesModel.To)
                {
                    syncingText = true;
                    to.Text = messagesModel.To;
                    syncingText = false;
                }

                if (body.FocusState == FocusState.Unfocused && body.Text != messagesModel.Body)
                {
                    syncingText = true;
                    body.Text = messagesModel.Body;
                    syncingText = false;
                }
            }

            var selectedThread = messagesSync ? messagesModel?.Selected : null;
            to.Visibility = selectedThread is not null ? Visibility.Collapsed : Visibility.Visible;
            threadsWrap.Visibility = messagesSync && selectedThread is null ? Visibility.Visible : Visibility.Collapsed;
            conversationPanel.Visibility = messagesSync && selectedThread is not null ? Visibility.Visible : Visibility.Collapsed;
            if (messagesSync && messagesModel is not null)
            {
                RenderThreads();
                RenderConversation();
            }

            messageStatus.Text = messagesAllowed && messagesModel is not null
                ? string.Join(" · ", new[] { messagesModel.SyncStatus, messagesModel.Status }.Where(text => !string.IsNullOrEmpty(text)))
                : "";
            messageStatus.Visibility = messageStatus.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            RenderDrafts();
            RefreshComposeState();
        }

        void RenderRecent()
        {
            if (!callsAllowed || callsModel is null)
            {
                recent.Children.Clear();
                recentEmpty.Visibility = Visibility.Collapsed;
                recentShown = "";
                return;
            }

            var items = callsModel.Recent;
            var key = $"{phoneId}|{items.Count}|{items.FirstOrDefault()?.Number}|{items.FirstOrDefault()?.Name}|{items.FirstOrDefault()?.Date.Ticks}|{items.FirstOrDefault()?.Missed}|{items.LastOrDefault()?.Date.Ticks}";
            if (key == recentShown)
            {
                return;
            }

            recentShown = key;
            recent.Children.Clear();
            recentEmpty.Visibility = items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            foreach (var item in items)
            {
                var text = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                var title = item.Name ?? item.Number;
                text.Children.Add(new TextBlock { Text = title, TextWrapping = TextWrapping.WrapWholeWords });
                var detail = string.Join(" · ", new[] { item.Missed ? L.T("Missed call") : "", item.Name is null ? "" : item.Number, item.Phone, Clock(item.Date) }
                    .Where(part => part.Length > 0));
                text.Children.Add(Small(detail));
                var again = new Button { Content = L.T("Call Again"), VerticalAlignment = VerticalAlignment.Center };
                var dialled = item;
                again.Click += (_, _) =>
                {
                    if (callsAllowed && callsPeer)
                    {
                        Hub.Dial(dialled.Number, dialled.Name);
                    }
                };
                var row = new Grid { ColumnSpacing = 12 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.Children.Add(text);
                Grid.SetColumn(again, 1);
                row.Children.Add(again);
                recent.Children.Add(row);
            }
        }

        void UpdateLiveCard()
        {
            Guid? peer = null;
            var peerName = "";
            PhoneCall? call = null;
            CallsModel? model = null;
            if (callsAllowed && callsModel?.Current is { } selectedCall && phoneId is Guid selectedId)
            {
                peer = selectedId;
                peerName = phoneName;
                call = selectedCall;
                model = callsModel;
            }
            else if (Hub.ActiveCall() is { } active)
            {
                peer = active.Peer;
                peerName = active.Name;
                call = active.Call;
                model = Hub.CallsFor(active.Peer);
            }

            livePeer = peer;
            liveCurrent = call;
            liveCallsModel = model;
            if (call is null || model is null)
            {
                liveCard.Visibility = Visibility.Collapsed;
                liveCallId = null;
                liveActionsShown = "";
                keypadOpen = false;
                return;
            }

            liveCard.Visibility = Visibility.Visible;
            if (liveCallId != call.CallId)
            {
                liveCallId = call.CallId;
                keypadOpen = false;
                liveActionsShown = "";
            }

            liveCaller.Text = CallerName(call);
            var liveParts = new List<string>();
            if (!string.IsNullOrWhiteSpace(call.Name) && !string.IsNullOrWhiteSpace(call.Number))
            {
                liveParts.Add(call.Number);
            }

            if (!string.IsNullOrWhiteSpace(call.App))
            {
                liveParts.Add(call.App);
            }

            if (!string.IsNullOrWhiteSpace(peerName))
            {
                liveParts.Add(peerName);
            }

            liveSource.Text = string.Join(" · ", liveParts);
            liveState.Text = L.T(CallStateLabel(call));
            liveTimer.Text = CallDuration(call);
            liveTimer.Visibility = liveTimer.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            liveStatus.Text = model.Status ?? "";
            liveStatus.Visibility = liveStatus.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            var actionsKey = $"{call.CallId}|{call.State}|{call.Direction}|{string.Join(",", call.Actions)}|{model.Muted}|{keypadOpen}";
            if (actionsKey != liveActionsShown)
            {
                liveActionsShown = actionsKey;
                liveActions.Children.Clear();
                void Add(string label, Action clicked, bool accent = false)
                {
                    var button = new Button { Content = L.T(label) };
                    if (accent)
                    {
                        button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
                    }

                    button.Click += (_, _) => clicked();
                    liveActions.Children.Add(button);
                }

                if (call.Can("answer")) Add("Accept", () => CallCommand("answer"), true);
                if (call.Can("decline")) Add("Decline", () => CallCommand("decline"));
                if (call.Can("end")) Add("End", () => CallCommand("end"));
                if (call.Can("mute")) Add(model.Muted ? "Unmute" : "Mute", () => CallCommand("mute", (!model.Muted).ToString().ToLowerInvariant()));
                if (call.Can("hold")) Add("Hold", () => CallCommand("hold"));
                if (call.Can("resume")) Add("Resume", () => CallCommand("resume"));
                if (call.Can("keypad"))
                {
                    Add("Keypad", () =>
                    {
                        keypadOpen = !keypadOpen;
                        Update();
                    });
                }
            }

            liveKeypad.Visibility = keypadOpen && call.Can("keypad") ? Visibility.Visible : Visibility.Collapsed;
        }

        void RenderHistory()
        {
            if (callsModel is null)
            {
                return;
            }

            var items = callsModel.History;
            var key = $"{phoneId}|{items.Count}|{items.FirstOrDefault()?.Id}|{items.LastOrDefault()?.Id}|{items.FirstOrDefault()?.Missed}|{callsModel.HistoryStatus}|{callsModel.Loading}";
            historyStatus.Text = callsModel.Loading && callsModel.History.Count == 0 ? L.T("Loading…") : callsModel.HistoryStatus ?? "";
            historyStatus.Visibility = historyStatus.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            loadMoreHistory.Visibility = callsModel.Cursor is not null ? Visibility.Visible : Visibility.Collapsed;
            loadMoreHistory.IsEnabled = !callsModel.Loading;
            clearHistory.IsEnabled = items.Count > 0 || callsModel.Recent.Count > 0;
            if (key == historyShown)
            {
                return;
            }

            historyShown = key;
            historyList.Children.Clear();
            historyEmpty.Visibility = items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            foreach (var item in items)
            {
                var text = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                var title = string.IsNullOrWhiteSpace(item.Name) ? (item.Number.Length > 0 ? item.Number : L.T("Unknown caller")) : item.Name;
                var titleBlock = new TextBlock { Text = title, TextWrapping = TextWrapping.WrapWholeWords };
                if (item.Missed)
                {
                    titleBlock.Foreground = ThemeBrush.Get("SystemFillColorCriticalBrush");
                }

                text.Children.Add(titleBlock);
                var parts = new List<string>();
                if (item.Missed) parts.Add(L.T("Missed call"));
                else parts.Add(L.T(item.Direction == "incoming" ? "Incoming call" : "Outgoing call"));
                if (!string.IsNullOrWhiteSpace(item.Name) && item.Number.Length > 0) parts.Add(item.Number);
                if (item.Duration > 0) parts.Add(FormatDuration(item.Duration));
                if (!string.IsNullOrWhiteSpace(item.Sim)) parts.Add(item.Sim);
                var when = DateTimeOffset.FromUnixTimeMilliseconds(item.Time);
                parts.Add(Clock(when));
                text.Children.Add(Small(string.Join(" · ", parts)));
                var again = new Button { Content = L.T("Call Again"), VerticalAlignment = VerticalAlignment.Center };
                again.Click += (_, _) =>
                {
                    if (callsAllowed && callsPeer)
                    {
                        Hub.Dial(item.Number, item.Name);
                    }
                };
                var row = new Grid { ColumnSpacing = 12 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.Children.Add(text);
                Grid.SetColumn(again, 1);
                row.Children.Add(again);
                historyList.Children.Add(Box(row));
            }
        }

        void RenderThreads()
        {
            if (messagesModel is null)
            {
                return;
            }

            var selected = messagesModel.Selected?.ThreadId;
            var items = messagesModel.Threads;
            var key = $"{phoneId}|{messagesModel.Available}|{items.Count}|{items.FirstOrDefault()?.ThreadId}|{items.FirstOrDefault()?.Body}|{items.FirstOrDefault()?.Unread}|{items.LastOrDefault()?.ThreadId}|{selected}|{messagesModel.Cursor}|{messagesModel.Loading}";
            if (key == threadsShown)
            {
                return;
            }

            threadsShown = key;
            threadList.Children.Clear();
            threadsEmpty.Visibility = items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            loadMoreThreads.Visibility = messagesModel.Cursor is not null ? Visibility.Visible : Visibility.Collapsed;
            loadMoreThreads.IsEnabled = !messagesModel.Loading;
            foreach (var thread in items)
            {
                var text = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                var title = string.IsNullOrWhiteSpace(thread.Name) ? thread.Address : thread.Name;
                text.Children.Add(new TextBlock { Text = title, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextWrapping = TextWrapping.WrapWholeWords });
                var preview = string.IsNullOrWhiteSpace(thread.Name) ? thread.Body : $"{thread.Address} · {thread.Body}";
                text.Children.Add(new TextBlock { Text = preview, TextWrapping = TextWrapping.WrapWholeWords, MaxLines = 2, TextTrimming = TextTrimming.CharacterEllipsis, Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush") });
                var when = Small(Clock(DateTimeOffset.FromUnixTimeMilliseconds(thread.Time)));
                var unread = new TextBlock
                {
                    Text = thread.Unread > 0 ? thread.Unread.ToString() : "",
                    Foreground = ThemeBrush.Get("AccentTextFillColorPrimaryBrush"),
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    VerticalAlignment = VerticalAlignment.Top,
                    HorizontalAlignment = HorizontalAlignment.Right,
                };
                var right = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right };
                right.Children.Add(when);
                right.Children.Add(unread);
                var row = new Grid { ColumnSpacing = 12 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.Children.Add(text);
                Grid.SetColumn(right, 1);
                row.Children.Add(right);
                var button = new Button
                {
                    Content = row,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(12, 8, 12, 8),
                    Background = ThemeBrush.Get("CardBackgroundFillColorDefaultBrush"),
                    BorderBrush = ThemeBrush.Get("CardStrokeColorDefaultBrush"),
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(6),
                };
                var chosenThread = thread;
                button.Click += (_, _) =>
                {
                    if (messagesModel is not null && messagesAllowed)
                    {
                        messagesModel.Select(chosenThread);
                    }
                };
                threadList.Children.Add(button);
            }
        }

        void RenderConversation()
        {
            if (messagesModel is null || messagesModel.Selected is not { } selected)
            {
                conversationShown = "";
                bubbles.Children.Clear();
                return;
            }

            conversationTitle.Text = string.IsNullOrWhiteSpace(selected.Name) ? selected.Address : $"{selected.Name} · {selected.Address}";
            var items = messagesModel.Conversation().ToList();
            var key = $"{selected.ThreadId}|{items.Count}|{string.Join(",", items.Select(item => item.MessageId + ":" + item.State))}|{messagesModel.Before}|{messagesModel.Loading}"; // not UI
            loadOlder.Visibility = messagesModel.Before is not null ? Visibility.Visible : Visibility.Collapsed;
            loadOlder.IsEnabled = !messagesModel.Loading;
            if (key == conversationShown)
            {
                return;
            }

            conversationShown = key;
            bubbles.Children.Clear();
            foreach (var sms in items)
            {
                var outgoing = sms.Direction == "outgoing";
                var content = new StackPanel { Spacing = 2 };
                var text = new TextBlock { Text = sms.Body, TextWrapping = TextWrapping.WrapWholeWords, IsTextSelectionEnabled = true };
                content.Children.Add(text);
                var when = Clock(DateTimeOffset.FromUnixTimeMilliseconds(sms.Time));
                var status = outgoing ? L.T(MessagesModel.StateLabel(sms.State)) : "";
                var metaText = string.Join(" · ", new[] { when, status }.Where(part => part.Length > 0));
                var meta = new TextBlock
                {
                    Text = metaText,
                    Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
                    Foreground = outgoing ? ThemeBrush.Get("TextOnAccentFillColorPrimaryBrush") : ThemeBrush.Get("TextFillColorSecondaryBrush"),
                    TextWrapping = TextWrapping.WrapWholeWords,
                };
                content.Children.Add(meta);
                var bubble = new Border
                {
                    Child = content,
                    Padding = new Thickness(10, 6, 10, 6),
                    CornerRadius = new CornerRadius(8),
                    MaxWidth = 420,
                    HorizontalAlignment = outgoing ? HorizontalAlignment.Right : HorizontalAlignment.Left,
                    Background = outgoing ? ThemeBrush.Get("AccentFillColorDefaultBrush") : ThemeBrush.Get("CardBackgroundFillColorDefaultBrush"),
                };
                if (outgoing)
                {
                    text.Foreground = ThemeBrush.Get("TextOnAccentFillColorPrimaryBrush");
                }
                else
                {
                    bubble.BorderBrush = ThemeBrush.Get("CardStrokeColorDefaultBrush");
                    bubble.BorderThickness = new Thickness(1);
                }

                bubbles.Children.Add(bubble);
            }
        }

        void RenderDrafts()
        {
            var show = messagesPeer && messagesAllowed && !messagesSync && messagesModel is not null && messagesModel.Drafts.Count > 0;
            draftsGroup.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            if (!show || messagesModel is null)
            {
                return;
            }

            var drafts = messagesModel.Drafts;
            var key = $"{drafts.Count}|{drafts.FirstOrDefault()?.Body}|{string.Join(",", drafts.FirstOrDefault()?.Recipients ?? new List<string>())}";
            if (key == draftsShown)
            {
                return;
            }

            draftsShown = key;
            draftsList.Children.Clear();
            foreach (var draft in drafts.Take(10))
            {
                var text = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                var recipients = string.Join(", ", draft.Recipients);
                text.Children.Add(new TextBlock { Text = recipients, TextWrapping = TextWrapping.WrapWholeWords });
                if (!string.IsNullOrWhiteSpace(draft.Body))
                {
                    text.Children.Add(Small(draft.Body));
                }

                var again = new Button { Content = L.T("Write again"), VerticalAlignment = VerticalAlignment.Center };
                var chosen = draft;
                again.Click += (_, _) =>
                {
                    if (phoneId is not Guid id || messagesModel is null)
                    {
                        return;
                    }

                    var recipientsText = string.Join(", ", chosen.Recipients);
                    messagesModel.To = recipientsText;
                    messagesModel.Body = chosen.Body;
                    to.Text = recipientsText;
                    body.Text = chosen.Body;
                    body.Focus(FocusState.Programmatic);
                };
                var row = new Grid { ColumnSpacing = 12 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.Children.Add(text);
                Grid.SetColumn(again, 1);
                row.Children.Add(again);
                draftsList.Children.Add(Box(row));
            }
        }

        /// Fills the To field, as Message on a contact does.
        public void Address(string recipient)
        {
            if (phoneId is Guid id)
            {
                var model = Hub.MessagesFor(id);
                model.Select(null);
                model.To = recipient;
                model.Body = "";
            }

            syncingText = true;
            to.Text = recipient;
            body.Text = "";
            syncingText = false;
            Update();
            body.Focus(FocusState.Programmatic);
        }

        static string CallerName(PhoneCall call) => !string.IsNullOrWhiteSpace(call.Name)
            ? call.Name
            : !string.IsNullOrWhiteSpace(call.Number) ? call.Number : L.T("Unknown caller");

        static string CallStateLabel(PhoneCall call) => call.State switch
        {
            "ringing" => call.Direction == "outgoing" ? "Calling…" : "Incoming call",
            "dialing" => "Calling…",
            "active" => "Call active",
            "held" => "Call on hold",
            _ => "",
        };

        static string FormatDuration(long seconds)
        {
            if (seconds < 0)
            {
                return "";
            }

            var span = TimeSpan.FromSeconds(seconds);
            return span.TotalHours >= 1 ? span.ToString(@"h\:mm\:ss") : span.ToString(@"m\:ss");
        }

        static string CallDuration(PhoneCall call)
        {
            if (call.State is not ("active" or "held" or "dialing"))
            {
                return "";
            }

            if (call.Since <= 0)
            {
                return "0:00";
            }

            var elapsed = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() - call.Since;
            return FormatDuration(Math.Max(0, elapsed / 1000));
        }
    }

    // Sound on phone

    // Photos

    private sealed class PhotosPage : FeaturePageBase
    {
        readonly Grid root = new() { RowSpacing = 12 };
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

        /// The phone in the Phone menu, while it shares its photos.
        Guid? Phone() => Window.Chosen("phone") is { } chosen && Hub.Peers(FeatureName.Photos, true).Any(peer => peer.Id == chosen.DeviceId) ? chosen.DeviceId : null;

        public override void Shown()
        {
            if (Phone() is Guid id && Hub.Photos.Phone != id)
            {
                Open(id);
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
                    Background = ThemeBrush.Get("ControlFillColorSecondaryBrush"),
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
            var phone = Phone();
            if (phone is Guid id && photos.Phone != id)
            {
                Open(id);
            }

            empty.Visibility = phone is null && photos.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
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
            refresh.Click += (_, _) =>
            {
                if (Phone() is Guid id)
                {
                    Hub.Contacts.Load(id);
                }
            };
            search.TextChanged += (_, _) => Update();
        }

        public override FrameworkElement Root => root;

        Guid? Phone() => Window.Chosen("phone") is { } chosen && Hub.Peers(FeatureName.Contacts, true).Any(peer => peer.Id == chosen.DeviceId) ? chosen.DeviceId : null;

        public override void Shown()
        {
            if (Phone() is Guid id && Hub.Contacts.Phone != id && !Hub.Contacts.Loading)
            {
                Hub.Contacts.Load(id);
            }
        }

        public override void Update()
        {
            var contacts = Hub.Contacts;
            var phone = Phone();
            if (phone is Guid id && contacts.Phone is Guid current && current != id && !contacts.Loading)
            {
                contacts.Load(id);
            }

            refresh.IsEnabled = phone is not null && !contacts.Loading;
            loading.IsActive = contacts.Loading;
            counter.Text = contacts.Updated is DateTimeOffset updated ? L.F("{0} contacts · {1}", contacts.Items.Count, Clock(updated)) : "";
            empty.Visibility = contacts.Items.Count == 0 && !contacts.Loading ? Visibility.Visible : Visibility.Collapsed;
            status.Text = contacts.Status ?? "";
            status.Visibility = string.IsNullOrEmpty(contacts.Status) ? Visibility.Collapsed : Visibility.Visible;
            var showCalls = Window.shell.Destination("calls") is not null;
            var key = $"{contacts.Items.Count}{contacts.Updated?.Ticks}|{search.Text}|{showCalls}";
            if (key == shown)
            {
                return;
            }

            shown = key;
            list.Children.Clear();
            foreach (var item in ContactSearch.Filter(contacts.Items, search.Text).Take(500))
            {
                list.Children.Add(Card(item, showCalls));
            }
        }

        Border Card(ContactItem item, bool showCalls)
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
                if (!showCalls)
                {
                    panel.Children.Add(row);
                    continue;
                }

                var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
                var call = new Button { Content = new FontIcon { Glyph = "", FontSize = 14 }, Padding = new Thickness(8, 4, 8, 4) };
                ToolTipService.SetToolTip(call, "Call from the phone");
                var number = phone.Value;
                var name = item.Name;
                call.Click += (_, _) =>
                {
                    Hub.Dial(number, name);
                    Window.Go("calls");
                };
                var message = new Button { Content = new FontIcon { Glyph = "", FontSize = 14 }, Padding = new Thickness(8, 4, 8, 4) };
                ToolTipService.SetToolTip(message, "Write a message on the phone");
                message.Click += (_, _) =>
                {
                    Window.Go("calls");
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
        readonly TextBlock updatedText = Small();
        readonly ProgressRing loading = new() { Width = 16, Height = 16, IsActive = false };
        readonly Button refresh = new() { Content = "Refresh" };
        readonly StackPanel days = new() { Spacing = 8 };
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
            refresh.Click += (_, _) =>
            {
                if (Phone() is Guid id)
                {
                    Hub.Calendar.Load(id);
                }
            };
        }

        public override FrameworkElement Root => root;

        Guid? Phone() => Window.Chosen("phone") is { } chosen && Hub.Peers(FeatureName.Calendar, true).Any(peer => peer.Id == chosen.DeviceId) ? chosen.DeviceId : null;

        public override void Shown()
        {
            if (Phone() is Guid id && !Hub.Calendar.Loading && (Hub.Calendar.Events.Count == 0 || Hub.Calendar.Phone != id))
            {
                Hub.Calendar.Load(id);
            }
        }

        public override void Update()
        {
            var calendar = Hub.Calendar;
            var phone = Phone();
            if (phone is Guid id && calendar.Phone is Guid current && current != id && !calendar.Loading)
            {
                calendar.Load(id);
            }

            refresh.IsEnabled = phone is not null && !calendar.Loading;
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
                : ThemeBrush.Get("AccentFillColorDefaultBrush");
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

    private readonly ComboBox languageBox = new() { MinWidth = 130 };
    private readonly TextBlock languageNote = Small();
    private readonly Button restartButton = new() { Content = "Restart Nexus", Visibility = Visibility.Collapsed };
    private readonly ToggleSwitch awayToggle = new();
    private readonly PeerPicker awayPicker = new("Phone");
    private readonly TextBlock awaySignal = Small();
    private readonly StackPanel awayDetails = new() { Spacing = 4 };
    private bool syncingAway;

    private readonly TextBlock driverDisplayState = Small();
    private readonly Button driverDisplayButton = new();
    private readonly TextBlock driverCableState = Small();
    private readonly TextBlock driverHeadsetState = Small();
    private readonly Button driverHeadsetButton = new();
    private readonly Button driverHeadsetOpen = new() { Content = "Open Phone headset", Visibility = Visibility.Collapsed };

    private void BuildSettingsExtra()
    {
        languageBox.Items.Add(new ComboBoxItem { Content = L.T("System"), Tag = L.System });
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
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(languageBox, L.T("Language"));
        restartButton.Click += (_, _) => Restart();
        var languageControls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        languageControls.Children.Add(restartButton);
        languageControls.Children.Add(languageBox);
        var languageRow = SettingRow("Language", "", languageControls);
        languageRow.Style = (Style)Root.Resources["CompactSettingsRow"];
        SettingsLanguage.Children.Add(languageRow);
        ((StackPanel)((Grid)languageRow.Child).Children.OfType<StackPanel>().First()).Children.Add(languageNote);

        awayToggle.IsOn = hub.Away.Enabled;
        awayToggle.MinWidth = 0;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(awayToggle, L.T("Lock this PC when my phone goes away"));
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
        awayPicker.Box.Header = null;
        awayPicker.Box.MinWidth = 180;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(awayPicker.Box, L.T("Phone"));
        SettingsAway.Children.Add(SettingRow("Lock this PC when my phone goes away", "", awayToggle));
        awayDetails.Children.Add(SettingRow("Phone", "", awayPicker.Box));
        var signalDetails = new StackPanel { Spacing = 8 };
        signalDetails.Children.Add(awaySignal);
        signalDetails.Children.Add(Small(L.T("Like Dynamic Lock: the PC locks when the phone's Bluetooth is not heard for 45 seconds or stays weak for 25, and nobody has used the PC for 30 seconds. The phone is heard while Nexus is open on it, while an iPhone is connected on the Notifications page, or while it is connected to this PC over Bluetooth for calls or music.")));
        awayDetails.Children.Add(new Expander
        {
            Header = L.T("Bluetooth signal"),
            Content = signalDetails,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
        });
        SettingsAway.Children.Add(awayDetails);

        if (remotePage is not null)
        {
            SettingsRemote.Children.Add(remotePage.Root);
        }

        driverDisplayButton.Click += (_, _) => _ = display.InstallDriverAsync();
        var displayRow = SettingRow("Nexus display driver", "Adds a display of this PC that another computer shows. Windows asks for an administrator once.", driverDisplayButton, "\uE7F4");
        ((StackPanel)((Grid)displayRow.Child).Children.OfType<StackPanel>().First()).Children.Add(driverDisplayState);
        SettingsDrivers.Children.Add(displayRow);
        driverHeadsetButton.Click += async (_, _) => await hub.PhoneHeadset.InstallPackageAsync();
        driverHeadsetOpen.Click += (_, _) => Go("calls");
        var headsetRow = SettingRow("Phone headset", "Installs the Bluetooth calling package on this PC. Windows asks for an administrator once.", driverHeadsetButton, "\uE717");
        var headsetText = (StackPanel)((Grid)headsetRow.Child).Children.OfType<StackPanel>().First();
        headsetText.Children.Add(driverHeadsetState);
        headsetText.Children.Add(driverHeadsetOpen);
        SettingsDrivers.Children.Add(headsetRow);
        hub.PhoneHeadset.Changed += RenderHeadsetDriver;
        RenderHeadsetDriver();
        var cableRow = SettingRow("Virtual microphone", "The phone's microphone as an input for other apps. Nexus has no microphone driver of its own on Windows: install a virtual audio cable, and Nexus finds it.", null, "\uE720");
        ((StackPanel)((Grid)cableRow.Child).Children.OfType<StackPanel>().First()).Children.Add(driverCableState);
        SettingsDrivers.Children.Add(cableRow);
        BuildQuietSettings();
        BuildSettingsLinks();
        UiText.Translate(SettingsLanguage);
        UiText.Translate(SettingsAway);
        UiText.Translate(SettingsDrivers);
    }

    private void RenderSettingsExtra()
    {
        if (!settingsOpen)
        {
            return;
        }

        switch (settingsPage)
        {
            case null:
                var changed = L.Choice != LaunchLanguage;
                languageNote.Text = changed ? L.T("Language changes after Nexus restarts.") : "";
                languageNote.Visibility = changed ? Visibility.Visible : Visibility.Collapsed;
                restartButton.Visibility = changed ? Visibility.Visible : Visibility.Collapsed;
                remoteSummary.Text = L.T(hub.Remote.Allowed ? "On" : "Off");
                awaySummary.Text = hub.Away.Enabled
                    ? hub.TrustedPhones().FirstOrDefault(phone => phone.Id == hub.Away.Phone)?.Name ?? L.T("On")
                    : L.T("Off");
                break;
            case SettingsPage.Away:
                syncingAway = true;
                awayToggle.IsOn = hub.Away.Enabled;
                awayPicker.Sync(hub.TrustedPhones(), hub.Away.Phone);
                syncingAway = false;
                awayDetails.Visibility = hub.Away.Enabled ? Visibility.Visible : Visibility.Collapsed;
                awaySignal.Text = hub.AwaySignal is double signal
                    ? L.F("Signal: {0} dBm", Math.Round(signal))
                    : hub.AwayLinked ? L.T("Connected over Bluetooth, no signal heard")
                    : hub.AwayQuiet is int quiet ? L.F("Not heard for {0} s", quiet) : L.T("Not heard yet");
                break;
            case SettingsPage.Drivers:
                var displayReady = display.DriverInstalled && !display.DriverOutdated;
                driverDisplayState.Text = L.T(displayReady ? "Installed" : display.DriverOutdated ? "A newer driver is in this build." : "Not installed");
                driverDisplayButton.Content = L.T(display.Installing ? "Installing…" : display.DriverOutdated ? "Update" : "Install");
                driverDisplayButton.IsEnabled = !display.Installing;
                driverDisplayButton.Visibility = displayReady ? Visibility.Collapsed : Visibility.Visible;
                cableInstalled ??= SystemMicrophone.CableInstalled();
                driverCableState.Text = L.T(cableInstalled == true ? "Installed" : "Not installed");
                RenderHeadsetDriver();
                break;
            case SettingsPage.Remote when remotePage is not null:
                UiText.Translate(remotePage.Root);
                break;
        }
    }

    private void OpenHeadsetDrivers()
    {
        section = "settings";
        openDevice = null;
        ShowSettingsPage(SettingsPage.Drivers);
    }

    private void RenderHeadsetDriver()
    {
        var headset = hub.PhoneHeadset;
        var installed = headset.PackageInstalled;
        var installing = headset.InstallingPackage;
        driverHeadsetState.Text = L.T(installed ? "Installed" :
            headset.PackageInstallError ?? (headset.CanInstallPackage ? "Not installed" : "The phone headset package is missing from this build."));
        driverHeadsetButton.Content = L.T(installing ? "Installing…" : "Install");
        driverHeadsetButton.IsEnabled = !installing;
        driverHeadsetButton.Visibility = !installed && headset.CanInstallPackage ? Visibility.Visible : Visibility.Collapsed;
        driverHeadsetOpen.Visibility = installed && shell.Destination("calls") is not null ? Visibility.Visible : Visibility.Collapsed;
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
