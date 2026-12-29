using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Nexus.Battery;
using Nexus.DeviceContext;
using Nexus.DeviceDiscovery;
using Nexus.Localization;
using Nexus.Pairing;
using Nexus.Protocol;

namespace Nexus.App;

/// The Devices section: this PC, your devices as cards, Add device with the live search, and Blocked; and
/// the page of one device with Find, Files, its camera and microphone or its screen and pointer, and the
/// permissions this PC checks for it.
public sealed partial class MainWindow
{
    private readonly Border thisPcCard = new();
    private readonly Grid myDevicesGrid = new() { ColumnSpacing = 8, RowSpacing = 8 };
    private readonly TextBlock myDevicesEmpty = Small("Your confirmed devices show up here. Add one below.");
    private readonly Expander addExpander = new();
    private readonly StackPanel addList = new() { Spacing = 4 };
    private readonly TextBlock addCount = Small();
    private readonly Expander blockedExpander = new();
    private readonly StackPanel blockedList = new() { Spacing = 4 };
    private readonly TextBlock blockedCount = Small();
    private bool devicesBuilt;
    private bool wideDevices = true;
    private int waitingShown;
    private string thisPcShown = "";
    private string gridShown = "";
    // Not empty at first, so an empty list still draws its line once.
    private string addShown = "-";
    private string blockedShown = "-";
    private Microsoft.UI.Xaml.Media.Animation.Storyboard? scanStory;
    private readonly Grid scanMark = new() { Width = 40, Height = 40 };
    /// The search row stays put. Rebuilding it while the rings animate, which happens the moment a
    /// device starts waiting, makes WinUI fail fast.
    private StackPanel? addSearch;
    private bool scanArmed;
    private string devicePageShown = "";
    /// The Find tile of the open device page. Ringing and stopping change only this tile, so the
    /// page is not rebuilt and its permission switches do not flash.
    private Button? findTile;
    private TextBlock? findTileName;
    /// Connection details of the open device page, updated without rebuilding its permission switches.
    private TextBlock? qualityText;
    private TextBlock? qualityResumeText;
    private TextBlock? qualityErrorText;
    private Button? qualityButton;
    private DeviceFacts? localFacts;
    private DateTimeOffset localFactsRead;
    /// Devices this PC rings now with Find. Each comes back by itself after 20 seconds.
    private readonly Dictionary<Guid, DispatcherQueueTimer> ringing = new();

    private void BuildDevicesHome()
    {
        devicesBuilt = true;
        DevicesPanel.Children.Add(thisPcCard);
        DevicesPanel.Children.Add(GroupTitle("My devices"));
        DevicesPanel.Children.Add(myDevicesEmpty);
        DevicesPanel.Children.Add(myDevicesGrid);

        addExpander.Header = ExpanderHeader("", "Add device", addCount);
        addExpander.Content = addList;
        BuildScanMark();
        // The search animation runs only while Add device is open, so an idle window draws nothing.
        addExpander.Expanding += (_, _) => SyncScan(true);
        addExpander.Collapsed += (_, _) => SyncScan(false);
        DressExpander(addExpander);
        addExpander.Margin = new Thickness(0, 12, 0, 0);
        DevicesPanel.Children.Add(addExpander);

        blockedExpander.Header = ExpanderHeader("", "Blocked", blockedCount);
        blockedExpander.Content = blockedList;
        DressExpander(blockedExpander);
        DevicesPanel.Children.Add(blockedExpander);
        UiText.Translate(DevicesPanel);
    }

    /// The search mark of Add device: a network glyph with two rings that grow and fade, one after the other.
    private void BuildScanMark()
    {
        var accent = ThemeBrush.Get("AccentFillColorDefaultBrush");
        scanStory = new Microsoft.UI.Xaml.Media.Animation.Storyboard();
        for (var ring = 0; ring < 2; ring++)
        {
            var scale = new ScaleTransform { ScaleX = 0.6, ScaleY = 0.6 };
            var circle = new Ellipse
            {
                Width = 16,
                Height = 16,
                Stroke = accent,
                StrokeThickness = 1.5,
                Opacity = 0,
                RenderTransform = scale,
                RenderTransformOrigin = new Windows.Foundation.Point(0.5, 0.5),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            };
            scanMark.Children.Add(circle);
            var begin = TimeSpan.FromSeconds(0.9 * ring);
            void Animate(DependencyObject target, string property, double from, double to)
            {
                var animation = new Microsoft.UI.Xaml.Media.Animation.DoubleAnimation
                {
                    From = from,
                    To = to,
                    Duration = new Duration(TimeSpan.FromSeconds(1.8)),
                    BeginTime = begin,
                    RepeatBehavior = Microsoft.UI.Xaml.Media.Animation.RepeatBehavior.Forever,
                    EasingFunction = new Microsoft.UI.Xaml.Media.Animation.CubicEase { EasingMode = Microsoft.UI.Xaml.Media.Animation.EasingMode.EaseOut },
                };
                Microsoft.UI.Xaml.Media.Animation.Storyboard.SetTarget(animation, target);
                Microsoft.UI.Xaml.Media.Animation.Storyboard.SetTargetProperty(animation, property);
                scanStory.Children.Add(animation);
            }

            Animate(scale, "ScaleX", 0.6, 2.2);
            Animate(scale, "ScaleY", 0.6, 2.2);
            Animate(circle, "Opacity", 0.7, 0);
        }

        scanMark.Children.Add(new FontIcon
        {
            Glyph = "\uE701",
            FontSize = 16,
            Foreground = ThemeBrush.Get("AccentTextFillColorPrimaryBrush"),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        });
    }

    private static void DressExpander(Expander expander)
    {
        expander.HorizontalAlignment = HorizontalAlignment.Stretch;
        expander.HorizontalContentAlignment = HorizontalAlignment.Stretch;
    }

    private static Grid ExpanderHeader(string glyph, string title, TextBlock count)
    {
        var row = new Grid { ColumnSpacing = 16, Padding = new Thickness(0, 10, 0, 10) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(new FontIcon { Glyph = glyph, FontSize = 20, VerticalAlignment = VerticalAlignment.Center });
        var text = new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(text, 1);
        row.Children.Add(text);
        count.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(count, 2);
        row.Children.Add(count);
        return row;
    }

    private void DevicesSized(object sender, SizeChangedEventArgs e)
    {
        var wide = e.NewSize.Width >= 600;
        if (wide == wideDevices)
        {
            return;
        }

        wideDevices = wide;
        gridShown = "";
        devicePageShown = "";
        Render();
    }

    private bool scanning;

    /// Runs the search animation while Add device is open on the Devices page, and stops it otherwise.
    /// The rings have to be on screen first: starting them earlier, or pulling them out of the tree
    /// afterwards, is the fail-fast that follows a device moving to waiting.
    private void SyncScan(bool? open = null)
    {
        var want = (open ?? addExpander.IsExpanded) && mode == "devices";
        if (scanStory is null)
        {
            return;
        }

        if (!want)
        {
            if (scanArmed)
            {
                scanMark.Loaded -= ScanMarkLoaded;
                scanArmed = false;
            }

            if (scanning)
            {
                scanning = false;
                scanStory.Stop();
            }

            return;
        }

        if (scanning)
        {
            return;
        }

        if (!scanMark.IsLoaded)
        {
            if (scanArmed)
            {
                return;
            }

            scanArmed = true;
            scanMark.Loaded += ScanMarkLoaded;
            return;
        }

        scanning = true;
        scanStory.Begin();
    }

    private void ScanMarkLoaded(object sender, RoutedEventArgs e)
    {
        scanMark.Loaded -= ScanMarkLoaded;
        scanArmed = false;
        SyncScan();
    }

    private void RenderDevicesHome()
    {
        if (!devicesBuilt)
        {
            BuildDevicesHome();
        }

        RenderThisPc();
        RenderMyDevicesGrid();
        RenderAddDevice();
        RenderBlocked();
    }

    private DeviceFacts LocalFacts()
    {
        if (localFacts is null || DateTimeOffset.Now - localFactsRead > TimeSpan.FromSeconds(30))
        {
            localFacts = DeviceFacts.Read();
            localFactsRead = DateTimeOffset.Now;
        }

        return localFacts;
    }

    /// This PC: the name, the model and Windows, and the battery at the right, or "On power".
    private void RenderThisPc()
    {
        var facts = LocalFacts();
        var key = $"{model.DeviceName}|{facts.Model}|{facts.SystemName}|{facts.Percent}|{facts.State}";
        if (key == thisPcShown)
        {
            return;
        }

        thisPcShown = key;
        var tile = Tile(DevicePlatform.Windows, 52, null, true);
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        text.Children.Add(new TextBlock { Text = model.DeviceName, Style = (Style)Application.Current.Resources["SubtitleTextBlockStyle"], TextTrimming = TextTrimming.CharacterEllipsis });
        text.Children.Add(Small(string.Join(" · ", new[] { L.T("This PC"), facts.Model, facts.SystemName }.Where(part => part.Length > 0))));
        var row = new Grid { ColumnSpacing = 16 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(tile);
        Grid.SetColumn(text, 1);
        row.Children.Add(text);
        var battery = BatteryView(facts.Percent, facts.State, true, false);
        Grid.SetColumn(battery, 2);
        row.Children.Add(battery);
        thisPcCard.Child = row;
        thisPcCard.Style = RowStyle();
        thisPcCard.Padding = new Thickness(16);
    }

    /// Your devices in two columns (one in a narrow window): the platform tile with the online dot, the
    /// name, "Online · LAN · BLE" or "Offline", a short battery bar, and a chevron. A click opens its page.
    private void RenderMyDevicesGrid()
    {
        var list = Candidates("share");
        var key = (wideDevices ? "w" : "n") + string.Join("|", list.Select(device =>
            $"{device.DeviceId}{device.DeviceName}{IsIPad(device)}{device.Online}{string.Join(",", Reach(device))}{model.DetailOf(device.DeviceId)?.Percent}{model.DetailOf(device.DeviceId)?.State}"));
        myDevicesEmpty.Visibility = list.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (key == gridShown)
        {
            return;
        }

        gridShown = key;
        myDevicesGrid.Children.Clear();
        myDevicesGrid.RowDefinitions.Clear();
        myDevicesGrid.ColumnDefinitions.Clear();
        var columns = wideDevices ? 2 : 1;
        for (var column = 0; column < columns; column++)
        {
            myDevicesGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        }

        for (var index = 0; index < list.Count; index++)
        {
            if (index % columns == 0)
            {
                myDevicesGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            }

            var card = DeviceCardButton(list[index]);
            Grid.SetRow(card, index / columns);
            Grid.SetColumn(card, index % columns);
            myDevicesGrid.Children.Add(card);
        }

        UiText.Translate(myDevicesGrid);
    }

    private Button DeviceCardButton(NearbyDevice device)
    {
        var name = new TextBlock
        {
            Text = device.DeviceName,
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        text.Children.Add(name);
        text.Children.Add(StatusLine(device, false));
        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(Tile(device.Platform, 40, device.Online, false, isIPad: IsIPad(device)));
        Grid.SetColumn(text, 1);
        row.Children.Add(text);
        var detail = model.DetailOf(device.DeviceId);
        var battery = BatteryView(detail is { Percent: >= 0 } ? detail.Percent : null, detail?.State ?? "", !IsPhone(device.Platform) && detail is not null, true);
        Grid.SetColumn(battery, 2);
        row.Children.Add(battery);
        var chevron = new FontIcon { Glyph = "", FontSize = 12, VerticalAlignment = VerticalAlignment.Center, Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush") };
        Grid.SetColumn(chevron, 3);
        row.Children.Add(chevron);
        var button = new Button
        {
            Content = row,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(14, 12, 14, 12),
            CornerRadius = new CornerRadius(6),
            Background = ThemeBrush.Get("CardBackgroundFillColorDefaultBrush"),
            BorderBrush = ThemeBrush.Get("CardStrokeColorDefaultBrush"),
            MinHeight = 64,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, device.DeviceName);
        var id = device.DeviceId;
        button.Click += (_, _) => OpenDevicePage(id);
        return button;
    }

    /// An iPad announces `phone-client`; its saved details say iPadOS too.
    private bool IsIPad(NearbyDevice device) => device.Platform == DevicePlatform.Ios
        && (device.IsIPad || model.DetailOf(device.DeviceId)?.SystemName.StartsWith("iPadOS", StringComparison.OrdinalIgnoreCase) == true);

    private bool IsIPad(TrustedDeviceRecord record) => record.Platform == DevicePlatform.Ios
        && (model.Devices.Any(device => device.DeviceId == record.DeviceId && IsIPad(device))
            || model.DetailOf(record.DeviceId)?.SystemName.StartsWith("iPadOS", StringComparison.OrdinalIgnoreCase) == true);

    private void OpenDevicePage(Guid id)
    {
        section = "devices";
        openDevice = id;
        devicePageShown = "";
        Render();
    }

    /// "● Online · LAN · BLE" or "● Offline"; on a device's page also what the device is doing.
    private StackPanel StatusLine(NearbyDevice device, bool withPresence)
    {
        var parts = new List<string> { L.T(device.Online ? "Online" : "Offline") };
        if (device.Online)
        {
            parts.AddRange(Reach(device));
            if (withPresence && hub.Presence.Label(device.DeviceId) is { Length: > 0 } presence)
            {
                parts.Add(L.T(presence));
            }
        }

        var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        line.Children.Add(new Ellipse
        {
            Width = 8,
            Height = 8,
            VerticalAlignment = VerticalAlignment.Center,
            Fill = device.Online ? OnlineBrush : ThemeBrush.Get("TextFillColorTertiaryBrush"),
        });
        var text = Small(string.Join(" · ", parts));
        text.TextWrapping = TextWrapping.NoWrap;
        text.TextTrimming = TextTrimming.CharacterEllipsis;
        line.Children.Add(text);
        return line;
    }

    /// The platform mark: a glyph on a soft circle, with a green dot while the device is online.
    /// <paramref name="pending"/> makes the dot orange for a device that waits for confirmation, as on the phones.
    private static Grid Tile(DevicePlatform platform, double size, bool? online, bool accent, bool pending = false, bool isIPad = false)
    {
        var tile = new Grid { Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center };
        // The platform's colour, as the Mac tiles: an iPhone in blue and an Android phone in green tell apart at a glance.
        tile.Children.Add(new Ellipse
        {
            Fill = accent
                ? ThemeBrush.Get("AccentFillColorDefaultBrush")
                : PlatformLook.BrushFor(platform),
            Opacity = accent ? 0.16 : online == false ? 0.55 : 1,
        });
        tile.Children.Add(new FontIcon
        {
            Glyph = PlatformLook.Glyph(platform, isIPad),
            FontSize = Math.Round(size / 2.2),
            Foreground = accent ? ThemeBrush.Get("AccentTextFillColorPrimaryBrush") : WhiteBrush,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        });
        if (online is bool on)
        {
            tile.Children.Add(new Ellipse
            {
                Width = size / 4,
                Height = size / 4,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Bottom,
                Fill = !on ? ThemeBrush.Get("TextFillColorTertiaryBrush") : pending ? PendingBrush : OnlineBrush,
                Stroke = ThemeBrush.Get("CardBackgroundFillColorDefaultBrush"),
                StrokeThickness = 2,
            });
        }

        return tile;
    }

    static SolidColorBrush? pendingBrush;
    static SolidColorBrush PendingBrush => pendingBrush ??= new SolidColorBrush(Windows.UI.Color.FromArgb(255, 255, 149, 0));

    static SolidColorBrush? whiteBrush;
    static SolidColorBrush WhiteBrush => whiteBrush ??= new SolidColorBrush(Microsoft.UI.Colors.White);

    /// The battery: a short bar and the percent, or a plug for a computer on power. Nothing when unknown.
    /// <paramref name="plug"/> draws the plug for a device with no battery; <paramref name="compact"/> keeps it small for a card.
    private static FrameworkElement BatteryView(int? percent, string state, bool plug, bool compact)
    {
        var secondary = ThemeBrush.Get("TextFillColorSecondaryBrush");
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        if (state is "charging" or "full" or "unplugged" && percent is int level)
        {
            var tint = WindowsBattery.Low(percent, state)
                ? ThemeBrush.Get("SystemFillColorCriticalBrush")
                : state == "charging"
                    ? ThemeBrush.Get("SystemFillColorSuccessBrush")
                    : ThemeBrush.Get("TextFillColorPrimaryBrush");
            var width = compact ? 26.0 : 32.0;
            var bar = new Grid { Width = width, Height = compact ? 11 : 13, VerticalAlignment = VerticalAlignment.Center };
            bar.Children.Add(new Border { BorderBrush = secondary, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(3) });
            bar.Children.Add(new Border
            {
                Background = tint,
                CornerRadius = new CornerRadius(1.5),
                Margin = new Thickness(2),
                HorizontalAlignment = HorizontalAlignment.Left,
                Width = Math.Max(1, (width - 4) * Math.Clamp(level, 0, 100) / 100.0),
            });
            panel.Children.Add(bar);
            panel.Children.Add(new TextBlock
            {
                Text = $"{level}%",
                Style = (Style)Application.Current.Resources[compact ? "CaptionTextBlockStyle" : "BodyStrongTextBlockStyle"],
                Foreground = tint,
                VerticalAlignment = VerticalAlignment.Center,
            });
            ToolTipService.SetToolTip(panel, L.T(WindowsBattery.StateName(state)));
        }
        else if (plug)
        {
            panel.Children.Add(new FontIcon { Glyph = "", FontSize = compact ? 14 : 16, Foreground = secondary, VerticalAlignment = VerticalAlignment.Center });
            if (!compact)
            {
                panel.Children.Add(new TextBlock { Text = L.T("On power"), Foreground = secondary, VerticalAlignment = VerticalAlignment.Center });
            }
            else
            {
                ToolTipService.SetToolTip(panel, L.T("On power"));
            }
        }

        return panel;
    }

    /// Add device: the live search, and each device on this network that still waits for confirmation.
    /// It opens by itself when a device starts waiting.
    private void RenderAddDevice()
    {
        var waiting = model.Devices
            .Where(item => item.Trust == TrustState.Unknown && item.Online)
            .OrderBy(item => item.DeviceName, StringComparer.CurrentCultureIgnoreCase)
            .ToArray();
        addCount.Text = waiting.Length > 0 ? waiting.Length.ToString() : "";
        var expand = waiting.Length > 0 && waitingShown == 0;
        waitingShown = waiting.Length;
        var key = string.Join("|", waiting.Select(item => $"{item.DeviceId}{item.DeviceName}{IsIPad(item)}{item.CanSendFiles}{item.CanConfirm}{string.Join(",", Reach(item))}")) + model.Trusting + model.StatusMessage;
        if (key != addShown)
        {
            addShown = key;
            EnsureAddSearch();
            for (var index = addList.Children.Count - 1; index >= 1; index--)
            {
                addList.Children.RemoveAt(index);
            }

            if (waiting.Length == 0)
            {
                addList.Children.Add(Small("A device shows up here when Nexus is open on it."));
            }

            foreach (var item in waiting)
            {
                var confirm = new Button
                {
                    Content = model.Trusting == item.DeviceId ? "Waiting" : "Confirm",
                    Style = (Style)Application.Current.Resources["AccentButtonStyle"],
                    IsEnabled = (item.CanSendFiles || item.CanTryDirect || item.CanConfirm) && model.Trusting is null,
                };
                var id = item.DeviceId;
                confirm.Click += (_, _) => model.TrustDevice(id);
                var caption = string.Join(" · ", Reach(item).Prepend(PlatformName(item.Platform, IsIPad(item))));
                addList.Children.Add(PlainRow(Tile(item.Platform, 32, item.Online, false, pending: true, isIPad: IsIPad(item)), item.DeviceName, caption, confirm));
            }

            if (model.StatusMessage.Length > 0 && (model.Trusting is not null || waiting.Length > 0))
            {
                var note = Small(model.StatusMessage);
                addList.Children.Add(note);
            }

            UiText.Translate(addList);
        }

        // After the row is in the tree. Opening the expander starts the rings, and doing that
        // before the row exists starts them on a mark that the rebuild then pulls out.
        if (expand)
        {
            addExpander.IsExpanded = true;
        }
    }

    /// The pulsing search line is built once and left in place, so a refresh of the waiting
    /// devices does not reparent the rings the storyboard is animating.
    private void EnsureAddSearch()
    {
        if (addSearch is not null)
        {
            return;
        }

        addSearch = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Margin = new Thickness(0, 0, 0, 8) };
        addSearch.Children.Add(scanMark);
        addSearch.Children.Add(new TextBlock
        {
            Text = "Looking for new devices on this network…",
            VerticalAlignment = VerticalAlignment.Center,
            TextWrapping = TextWrapping.WrapWholeWords,
            Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush"),
        });
        addList.Children.Add(addSearch);
    }

    /// Blocked: the count in the header, and Unblock for each one.
    private void RenderBlocked()
    {
        var blocked = model.Trusted
            .Where(record => record.State == TrustState.Blocked)
            .OrderBy(record => record.DeviceName, StringComparer.CurrentCultureIgnoreCase)
            .ToArray();
        blockedCount.Text = blocked.Length.ToString();
        var key = string.Join("|", blocked.Select(record => $"{record.DeviceId}{record.DeviceName}{IsIPad(record)}"));
        if (key == blockedShown)
        {
            return;
        }

        blockedShown = key;
        blockedList.Children.Clear();
        if (blocked.Length == 0)
        {
            blockedList.Children.Add(Small("Blocked devices stay off the other pages."));
        }

        foreach (var record in blocked)
        {
            var id = record.DeviceId;
            var unblock = new Button { Content = "Unblock" };
            unblock.Click += (_, _) => model.RemoveTrusted(id);
            var name = string.IsNullOrWhiteSpace(record.DeviceName) ? L.T("Blocked device") : record.DeviceName;
            blockedList.Children.Add(PlainRow(Tile(record.Platform, 32, null, false, isIPad: IsIPad(record)), name, PlatformName(record.Platform, IsIPad(record)), unblock));
        }

        UiText.Translate(blockedList);
    }

    /// A row inside an expander: a mark, a title and a caption, and a button at the right.
    private static Grid PlainRow(FrameworkElement mark, string title, string caption, FrameworkElement action)
    {
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        text.Children.Add(new TextBlock { Text = title, TextTrimming = TextTrimming.CharacterEllipsis });
        if (caption.Length > 0)
        {
            text.Children.Add(Small(caption));
        }

        var row = new Grid { ColumnSpacing = 12, Padding = new Thickness(4, 6, 0, 6) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(mark);
        Grid.SetColumn(text, 1);
        row.Children.Add(text);
        action.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(action, 2);
        row.Children.Add(action);
        return row;
    }

    // The page of one device

    private void RenderDevicePage()
    {
        if (openDevice is not Guid id || model.Devices.FirstOrDefault(item => item.DeviceId == id) is not { } device)
        {
            return;
        }

        var detail = model.DetailOf(id);
        var showDirect = device.Trust == TrustState.Trusted && device.CanTryDirect;
        var directEnabled = showDirect && model.Trusting is null;
        var quality = model.QualityOf(id);
        var key = $"{id}{device.DeviceName}{IsIPad(device)}{device.Online}{string.Join(",", Reach(device))}{hub.Presence.Label(id)}{detail?.Model}{detail?.SystemName}{detail?.Percent}{detail?.State}{wideDevices}{showDirect}{directEnabled}";
        if (key == devicePageShown)
        {
            UpdateFindTile(device);
            UpdateConnectionQuality(id, device, quality);
            return;
        }

        devicePageShown = key;
        DevicePagePanel.Children.Clear();
        var phoneDevice = IsPhone(device.Platform);

        // The header: the big tile, "model · system", the status, and the battery at the right.
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 4 };
        var facts = string.Join(" · ", new[] { detail?.Model ?? "", detail?.SystemName ?? "" }.Where(part => part.Length > 0));
        text.Children.Add(Small(facts.Length > 0 ? facts : PlatformName(device.Platform, IsIPad(device))));
        text.Children.Add(StatusLine(device, true));
        var header = new Grid { ColumnSpacing = 16, Margin = new Thickness(0, 0, 0, 12) };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(Tile(device.Platform, 64, device.Online, false, isIPad: IsIPad(device)));
        Grid.SetColumn(text, 1);
        header.Children.Add(text);
        var battery = BatteryView(detail is { Percent: >= 0 } ? detail.Percent : null, detail?.State ?? "", !phoneDevice && detail is not null, false);
        Grid.SetColumn(battery, 2);
        header.Children.Add(battery);
        DevicePagePanel.Children.Add(header);

        if (showDirect)
        {
            var connectDirect = new Button
            {
                Content = L.T("Nexus Direct"),
                IsEnabled = directEnabled,
                Margin = new Thickness(0, 0, 0, 12),
            };
            connectDirect.Click += (_, _) => model.ConnectDirect(id);
            DevicePagePanel.Children.Add(connectDirect);
        }

        var connectionText = new StackPanel { Spacing = 2 };
        qualityText = new TextBlock();
        qualityResumeText = Small("");
        qualityResumeText.Visibility = Visibility.Collapsed;
        qualityErrorText = new TextBlock
        {
            Text = L.T("Could not measure the connection."),
            Foreground = ThemeBrush.Get("SystemFillColorCriticalBrush"),
            TextWrapping = TextWrapping.WrapWholeWords,
            Visibility = Visibility.Collapsed,
        };
        connectionText.Children.Add(qualityText);
        connectionText.Children.Add(qualityResumeText);
        connectionText.Children.Add(qualityErrorText);
        var qualityRow = new Grid { ColumnSpacing = 12, Margin = new Thickness(0, 0, 0, 12) };
        qualityRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        qualityRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        qualityRow.Children.Add(connectionText);
        qualityButton = new Button { VerticalAlignment = VerticalAlignment.Top };
        qualityButton.Click += (_, _) => model.MeasureQuality(id);
        Grid.SetColumn(qualityButton, 1);
        qualityRow.Children.Add(qualityButton);
        DevicePagePanel.Children.Add(GroupTitle("Connection"));
        DevicePagePanel.Children.Add(qualityRow);

        // Tiles of the same size, all in one row in a wide window (two per row when narrow);
        // they wait while the device is offline. Find is filled in by UpdateFindTile below,
        // and again in place when it rings or stops.
        var tiles = new List<(string Glyph, string Name, Action Act, bool Ready)>
        {
            ("", "Find", () => ToggleFind(id), FindReady(device)),
        };
        AddShortcut("files", "", "Files");
        if (phoneDevice)
        {
            AddShortcut("sound", "\uE767", "Sound");
            AddShortcut("camera", "", "Camera");
            AddShortcut("microphone", "", "Microphone");
        }
        else
        {
            AddShortcut("desktop", "", "Screen");
            AddShortcut("pointer", "", "Pointer");
        }

        void AddShortcut(string page, string glyph, string title)
        {
            if (shell.Destination(page) is not null)
            {
                tiles.Add((glyph, title, () => Go(page, id), device.Online));
            }
        }

        var columns = wideDevices ? tiles.Count : Math.Min(2, tiles.Count);
        var grid = new Grid { ColumnSpacing = 8, RowSpacing = 8 };
        for (var column = 0; column < columns; column++)
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        }

        for (var index = 0; index < tiles.Count; index++)
        {
            if (index % columns == 0)
            {
                grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            }

            var (glyph, name, act, ready) = tiles[index];
            var content = new StackPanel { Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center };
            content.Children.Add(new FontIcon { Glyph = glyph, FontSize = 22, Foreground = ThemeBrush.Get("AccentTextFillColorPrimaryBrush") });
            var label = new TextBlock { Text = name, HorizontalAlignment = HorizontalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
            content.Children.Add(label);
            var button = new Button
            {
                Content = content,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(8, 14, 8, 12),
                CornerRadius = new CornerRadius(6),
                Background = ThemeBrush.Get("CardBackgroundFillColorDefaultBrush"),
                BorderBrush = ThemeBrush.Get("CardStrokeColorDefaultBrush"),
                IsEnabled = ready,
            };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, name);
            button.Click += (_, _) => act();
            if (index == 0)
            {
                findTile = button;
                findTileName = label;
            }

            Grid.SetRow(button, index / columns);
            Grid.SetColumn(button, index % columns);
            grid.Children.Add(button);
        }

        DevicePagePanel.Children.Add(grid);
        if (!device.Online)
        {
            var note = Small(L.F("These work again when {0} is back on the network.", device.DeviceName));
            note.Margin = new Thickness(2, 6, 0, 0);
            DevicePagePanel.Children.Add(note);
        }

        // Permissions this PC checks for the device on its own side.
        DevicePagePanel.Children.Add(GroupTitle("Permissions"));
        DevicePagePanel.Children.Add(PermissionRow(id, DevicePermissions.Kind.Clipboard, "", "Shared clipboard", ""));
        if (phoneDevice)
        {
            DevicePagePanel.Children.Add(PermissionRow(id, DevicePermissions.Kind.Remote, "\uE8EA", "Remote: control this PC", "Lock, sleep, volume, tracks, phone mouse and keyboard"));
            DevicePagePanel.Children.Add(PermissionRow(id, DevicePermissions.Kind.Calls, "\uE717", "Calls", "Show and control calls from this phone."));
            DevicePagePanel.Children.Add(PermissionRow(id, DevicePermissions.Kind.Messages, "\uE8BD", "Messages", "Read and send messages through this phone."));
            DevicePagePanel.Children.Add(PermissionRow(id, DevicePermissions.Kind.Notifications, "", "Notifications on this PC",
                device.Platform == DevicePlatform.Ios ? "They come over Bluetooth, as to an accessory." : ""));
        }
        else
        {
            DevicePagePanel.Children.Add(PermissionRow(id, DevicePermissions.Kind.Pointer, "", "Shared pointer", "The pointer and keyboard go to this computer and come from it"));
            DevicePagePanel.Children.Add(PermissionRow(id, DevicePermissions.Kind.Links, "", "Open links from this device", "Off, its links go to the clipboard"));
        }

        // Remove and the red Block at the bottom right.
        var remove = new Button { Content = "Remove" };
        remove.Click += (_, _) => RemoveDevice(id);
        var block = new Button { Content = "Block", Foreground = ThemeBrush.Get("SystemFillColorCriticalBrush") };
        block.Click += (_, _) => _ = BlockDeviceAsync(id, device.DeviceName);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 20, 0, 4) };
        buttons.Children.Add(remove);
        buttons.Children.Add(block);
        DevicePagePanel.Children.Add(buttons);
        var hint = Small("Remove forgets the device: it can be added again. Block also keeps it from coming back.");
        hint.HorizontalAlignment = HorizontalAlignment.Right;
        hint.TextAlignment = TextAlignment.Right;
        DevicePagePanel.Children.Add(hint);
        UiText.Translate(DevicePagePanel);
        UpdateFindTile(device);
        UpdateConnectionQuality(id, device, quality);
    }

    /// Route and latency are updated in place so checking the connection does not rebuild the page and flash its switches.
    private void UpdateConnectionQuality(Guid id, NearbyDevice device, NexusConnectionQuality? quality)
    {
        if (qualityText is null || qualityResumeText is null || qualityErrorText is null || qualityButton is null)
        {
            return;
        }

        var link = quality is null ? L.T("Not connected")
            : quality.Direct || quality.Route == NexusClient.DirectRoute.Connected ? L.T("Nexus Direct")
            : quality.Route == NexusClient.DirectRoute.Lan ? L.T("LAN")
            : L.T("Not connected");
        var summary = quality is not null && quality.RttMs >= 0 ? $"{link} · {L.F("{0} ms", quality.RttMs)}" : link;
        if (qualityText.Text != summary)
        {
            qualityText.Text = summary;
        }

        var resumes = quality?.Resumes ?? 0;
        qualityResumeText.Visibility = resumes > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (resumes > 0)
        {
            var text = L.F("Resumed transfers: {0}", resumes);
            if (qualityResumeText.Text != text)
            {
                qualityResumeText.Text = text;
            }
        }

        qualityErrorText.Visibility = model.QualityFailedFor == id ? Visibility.Visible : Visibility.Collapsed;
        var checking = model.QualityChecking;
        var label = L.T(checking ? "Checking…" : "Check connection");
        if (qualityButton.Content as string != label)
        {
            qualityButton.Content = label;
        }
        qualityButton.IsEnabled = device.Online && !checking;
    }

    /// Find or Stop Sound, and whether the device can be rung now, without touching the rest of the page.
    private void UpdateFindTile(NearbyDevice device)
    {
        if (findTile is null || findTileName is null)
        {
            return;
        }

        var name = ringing.ContainsKey(device.DeviceId) ? "Stop Sound" : "Find";
        var text = L.T(name);
        if (findTileName.Text != text)
        {
            findTileName.Text = text;
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(findTile, name);
        }

        var ready = FindReady(device);
        if (findTile.IsEnabled != ready)
        {
            findTile.IsEnabled = ready;
        }
    }

    private bool FindReady(NearbyDevice device) => device.Online || model.FindPeers.Any(peer => peer.Id == device.DeviceId);

    private Border PermissionRow(Guid id, DevicePermissions.Kind kind, string glyph, string title, string caption)
    {
        var toggle = RowSwitch(title, hub.Permissions.Allows(kind, id));
        toggle.Toggled += (_, _) =>
        {
            if (hub.Permissions.Allows(kind, id) != toggle.IsOn)
            {
                hub.SetPermission(kind, id, toggle.IsOn);
            }
        };
        return SettingRow(title, caption, toggle, glyph);
    }

    /// Find on a device's page: the first press rings the device, the second stops it. The tile comes back
    /// by itself after 20 seconds, as the ring stops there by then.
    private void ToggleFind(Guid id)
    {
        if (ringing.Remove(id, out var running))
        {
            running.Stop();
            model.StopFind(id);
        }
        else
        {
            model.PlayFind(id);
            var timer = DispatcherQueue.CreateTimer();
            timer.Interval = TimeSpan.FromSeconds(20);
            timer.IsRepeating = false;
            timer.Tick += (_, _) =>
            {
                ringing.Remove(id);
                Render();
            };
            ringing[id] = timer;
            timer.Start();
        }

        Render();
    }

    /// The device stopped the sound on its side: Stop Sound goes back to Find.
    private void FindAnswered(Guid id)
    {
        if (ringing.Remove(id, out var running))
        {
            running.Stop();
            Render();
        }
    }

    private void RemoveDevice(Guid id)
    {
        model.RemoveTrusted(id);
        hub.ForgetPermissions(id);
        openDevice = null;
        Render();
    }

    private async Task BlockDeviceAsync(Guid id, string name)
    {
        var dialog = new ContentDialog
        {
            Title = L.F("Block {0}?", name),
            Content = L.T("It disappears from every page and cannot connect again until you unblock it."),
            PrimaryButtonText = L.T("Block"),
            CloseButtonText = L.T("Cancel"),
            DefaultButton = ContentDialogButton.Close,
            XamlRoot = Content.XamlRoot,
        };
        if (await ShowOneAsync(dialog) != ContentDialogResult.Primary)
        {
            return;
        }

        model.Block(id);
        hub.ForgetPermissions(id);
        openDevice = null;
        Render();
    }
}
